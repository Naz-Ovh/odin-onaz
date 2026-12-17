package filedialog

// Native file and folder pickers: one request handle, one result.
//
// A caller starts a pick with dialogs_start and gets a Handle
// back immediately on Linux (xdg-desktop-portal is async) and
// Windows (the dialog runs on a dedicated STA worker thread);
// on macOS the panel is modal, so dialogs_start returns only
// after the panel closes with the result already complete.
// Either way the result is collected the same way: dialogs_poll
// (after a wake) or the blocking convenience dialogs_wait, then
// dialogs_take. Cancel is a Status, never an Error.
//
// Waking the host event loop: when a Dialogs is bound to an
// onaz:platform Platform (dialogs_init), Linux registers the
// portal D-Bus socket with platform.external_wait_register
// under EXTERNAL_TOKEN, so the portal Response signal arrives
// as platform.External_Ready{token == EXTERNAL_TOKEN} in the
// normal wait_events batch; Windows and macOS completion call
// platform.wake, arriving as platform.Wake. The host drains
// with dialogs_poll after either event. A nil Platform is
// fine: dialogs_wait / dialogs_poll still work.
//
// Ownership: every path in a Result is cloned with the Dialogs
// allocator and owned by the Result until result_destroy. The
// Request passed to dialogs_start is borrowed only for the
// call; backends clone what they retain (the Windows worker
// clones the whole request). Dialogs allocator must be
// thread-safe on Windows (the default heap allocator is).
//
// Parenting: onaz:platform exposes no native-window accessor
// (Window_Handle is an opaque tagged u32, platform/window.odin),
// so this package cannot resolve a Window_Handle to an HWND,
// wl_surface or NSWindow. Request.window records the caller's
// window for correlation; actual parenting uses
// Request.parent_native (HWND as uintptr on Windows, NSWindow*
// as uintptr on macOS) or Request.parent_portal (the xdg
// portal parent handle string on Linux, e.g. from
// xdg-foreign) when the caller has one from native code.
// Empty parent = unparented dialog on every OS.

import "base:runtime"
import "core:strings"
import "core:sync"

import plat "onaz:platform"

// EXTERNAL_TOKEN is echoed in platform.External_Ready for the
// Linux portal socket registration.
EXTERNAL_TOKEN :: u64(0x0FA17D1A106)

// MAX_PENDING bounds simultaneously open dialogs per Dialogs.
MAX_PENDING :: 4

// Kind selects the dialog shape.
Kind :: enum {
	Open_File,
	Open_Folder,
	Save_File,
}

// Filter is one name-filter entry. extensions are bare
// extensions ("zip"), dotted (".zip"), globs ("*.zip") or "*"
// for all files; normalized_extension reads every form.
Filter :: struct {
	label:      string,
	extensions: []string,
}

// Request is one pick. The zero value is an unparented
// single-file open with no filters. start_folder is a
// filesystem path ("" = the OS default). suggested_name is
// the save dialog's initial file name (a bare name, no path
// separators). filters apply to Open_File and Save_File.
Request :: struct {
	kind:           Kind,
	title:          string,
	filters:        []Filter,
	allow_multiple: bool,
	start_folder:   string,
	suggested_name: string,
	window:         plat.Window_Handle,
	parent_native:  uintptr,
	parent_portal:  string,
}

// Status is the outcome state of one handle. Pending is the
// zero value so a fresh Result is valid before completion.
Status :: enum {
	Pending,
	Picked,
	Cancelled,
	Failed,
}

// Result is a completed pick. paths are owned strings under
// allocator (the Dialogs allocator); release with
// result_destroy. error_text is an owned human-readable
// detail, set only when status is Failed.
Result :: struct {
	status:     Status,
	paths:      []string,
	error_text: string,
	allocator:  runtime.Allocator,
}

// Dialog_Error is this package's failure vocabulary, wrapped
// in the shared Error union like onaz:platform does.
Dialog_Error :: enum {
	None,
	Unsupported,
	Bad_Input,
	Os_Failed,
	Limit_Reached,
	Bus_Failed,
}

// Error is the shared-nil result union of the fallible procs.
Error :: union #shared_nil {
	Dialog_Error,
	plat.Error,
	runtime.Allocator_Error,
}

// Handle identifies one started dialog inside one Dialogs.
// Zero is invalid.
Handle :: distinct u32

// Slot is one pending (or completed, not yet taken) dialog.
Slot :: struct {
	used:         bool,
	done:         bool,
	id:           Handle,
	kind:         Kind,
	request_path: string,
	serial:       u32,
	result:       Result,
}

// Dialogs owns the pending slots and the backend state.
// Obtain one with dialogs_init; the zero value is not usable.
Dialogs :: struct {
	allocator:       runtime.Allocator,
	owner:            ^plat.Platform,
	slots:           [MAX_PENDING]Slot,
	next_id:         u32,
	mu:              sync.Mutex,
	state:           rawptr,
	wake_id:         plat.External_Wait_Id,
	wake_registered: bool,
}

// dialogs_init binds d to plat (may be nil) under allocator
// and initialises the OS backend. plat is not owned.
@(require_results)
dialogs_init :: proc(d: ^Dialogs, p: ^plat.Platform, allocator := context.allocator) -> Error {
	if d == nil {
		return Dialog_Error.Bad_Input
	}
	d^ = {allocator = allocator, owner = p}
	return backend_init(d)
}

// dialogs_destroy releases backend state and every untaken
// result. Pending dialogs are abandoned: a portal request is
// closed best-effort on Linux, a Windows worker still running
// may complete into freed memory, so destroy only once every
// started dialog has completed or been cancelled. Nil-safe.
dialogs_destroy :: proc(d: ^Dialogs) {
	if d == nil {
		return
	}
	sync.lock(&d.mu)
	for i in 0 ..< MAX_PENDING {
		s := &d.slots[i]
		if !s.used {
			continue
		}
		if len(s.request_path) > 0 {
			delete(s.request_path, d.allocator)
		}
		if s.result.allocator.procedure != nil {
			result_destroy_unlocked(&s.result)
		}
	}
	backend_destroy(d)
	sync.unlock(&d.mu)
	d^ = {}
}

// dialogs_start begins req and returns its handle without
// waiting for the user (except on macOS, see the package
// comment). allocator is accepted for symmetry with the
// rest of onaz but ownership is pinned to the Dialogs
// allocator; results always use that allocator.
@(require_results)
dialogs_start :: proc(d: ^Dialogs, req: Request, allocator := context.allocator) -> (Handle, Error) {
	_ = allocator
	if d == nil {
		return 0, Dialog_Error.Bad_Input
	}
	if err := validate_request(req); err != nil {
		return 0, err
	}
	sync.lock(&d.mu)
	defer sync.unlock(&d.mu)
	idx := -1
	for i in 0 ..< MAX_PENDING {
		if !d.slots[i].used {
			idx = i
			break
		}
	}
	if idx < 0 {
		return 0, Dialog_Error.Limit_Reached
	}
	d.next_id += 1
	if d.next_id == 0 {
		d.next_id = 1
	}
	d.slots[idx] = {used = true, id = Handle(d.next_id), kind = req.kind}
	if err := backend_start(d, idx, req); err != nil {
		d.slots[idx] = {}
		return 0, err
	}
	return d.slots[idx].id, nil
}

// dialogs_poll pumps the backend once (the Linux portal
// socket) and returns how many started dialogs are complete
// and not yet taken. Call it after every wake.
@(require_results)
dialogs_poll :: proc(d: ^Dialogs) -> int {
	if d == nil {
		return 0
	}
	backend_poll(d)
	sync.lock(&d.mu)
	defer sync.unlock(&d.mu)
	return count_done_unlocked(d)
}

count_done_unlocked :: proc "contextless" (d: ^Dialogs) -> int {
	n := 0
	for i in 0 ..< MAX_PENDING {
		if d.slots[i].used && d.slots[i].done {
			n += 1
		}
	}
	return n
}

// dialogs_take hands the completed result for h to the
// caller (ownership of its strings moves to the Result).
// ok is false when h is unknown or still pending. Release
// the result with result_destroy.
@(require_results)
dialogs_take :: proc(d: ^Dialogs, h: Handle) -> (Result, bool) {
	if d == nil || h == 0 {
		return {}, false
	}
	sync.lock(&d.mu)
	defer sync.unlock(&d.mu)
	for i in 0 ..< MAX_PENDING {
		s := &d.slots[i]
		if s.used && s.id == h && s.done {
			res := s.result
			if len(s.request_path) > 0 {
				delete(s.request_path, d.allocator)
			}
			s^ = {}
			return res, true
		}
	}
	return {}, false
}

// dialogs_status reports the state of h; ok is false when h
// is unknown (never started, or already taken).
@(require_results)
dialogs_status :: proc(d: ^Dialogs, h: Handle) -> (Status, bool) {
	if d == nil || h == 0 {
		return .Pending, false
	}
	sync.lock(&d.mu)
	defer sync.unlock(&d.mu)
	for i in 0 ..< MAX_PENDING {
		s := &d.slots[i]
		if s.used && s.id == h {
			if !s.done {
				return .Pending, true
			}
			return s.result.status, true
		}
	}
	return .Pending, false
}

// dialogs_cancel asks the OS to close the dialog for h.
// Supported on Linux (portal Request.Close). Windows runs
// its dialog on a worker thread whose COM object cannot be
// marshalled to the UI thread safely here, and macOS runs
// modally inside dialogs_start, so both return false.
@(require_results)
dialogs_cancel :: proc(d: ^Dialogs, h: Handle) -> bool {
	if d == nil || h == 0 {
		return false
	}
	sync.lock(&d.mu)
	defer sync.unlock(&d.mu)
	for i in 0 ..< MAX_PENDING {
		s := &d.slots[i]
		if s.used && s.id == h && !s.done {
			return backend_cancel(d, i)
		}
	}
	return false
}

// dialogs_wait blocks until h completes, timeout_ms elapses
// (-1 forever, 0 = one non-blocking pump), and returns the
// result. This is the convenience path for hosts without a
// platform loop; hosts with one should register the wake
// (see the package comment) and use dialogs_poll instead.
// The wait itself blocks in the OS wait (D-Bus poll on
// Linux, the completion event on Windows, the run loop on
// macOS), never a sleep loop.
@(require_results)
dialogs_wait :: proc(d: ^Dialogs, h: Handle, timeout_ms: i32) -> (Result, bool) {
	if d == nil || h == 0 {
		return {}, false
	}
	if backend_wait(d, h, timeout_ms) {
		return dialogs_take(d, h)
	}
	st, known := dialogs_status(d, h)
	if known && st != .Pending {
		return dialogs_take(d, h)
	}
	return {}, false
}

// result_destroy frees every string owned by r under its
// allocator and zeroes r. Safe on a zero Result.
result_destroy :: proc(r: ^Result) {
	if r == nil || r.allocator.procedure == nil {
		return
	}
	result_destroy_unlocked(r)
}

result_destroy_unlocked :: proc(r: ^Result) {
	a := r.allocator
	for p in r.paths {
		if len(p) > 0 {
			delete(p, a)
		}
	}
	if len(r.paths) > 0 {
		delete(r.paths, a)
	}
	if len(r.error_text) > 0 {
		delete(r.error_text, a)
	}
	r^ = {}
}

// complete_slot publishes a finished result into slot idx.
// paths and error_text must already be owned under
// d.allocator (or empty); ownership moves to the slot.
// A completion for a slot already taken is dropped and its
// strings freed here, so a late worker never leaks.
complete_slot :: proc(d: ^Dialogs, idx: int, status: Status, paths: []string, error_text: string) {
	if d == nil || idx < 0 || idx >= MAX_PENDING {
		free_owned(d, paths, error_text)
		return
	}
	sync.lock(&d.mu)
	defer sync.unlock(&d.mu)
	s := &d.slots[idx]
	if !s.used || s.done {
		free_owned(d, paths, error_text)
		return
	}
	s.done = true
	s.result = {status = status, paths = paths, error_text = error_text, allocator = d.allocator}
}

free_owned :: proc(d: ^Dialogs, paths: []string, error_text: string) {
	r := Result{paths = paths, error_text = error_text, allocator = d.allocator}
	result_destroy_unlocked(&r)
}

// slot_index finds the slot holding h (-1 when unknown).
// Caller must hold d.mu where the platform requires it; the
// Linux backend is single-threaded and calls this unlocked
// from its own poll, the Windows worker never looks slots up.
@(private, require_results)
slot_index :: proc(d: ^Dialogs, h: Handle) -> int {
	for i in 0 ..< MAX_PENDING {
		if d.slots[i].used && d.slots[i].id == h {
			return i
		}
	}
	return -1
}

// validate_request checks req without touching the OS.
@(require_results)
validate_request :: proc(req: Request) -> Error {
	switch req.kind {
	case .Open_File, .Open_Folder, .Save_File:
	case:
		return Dialog_Error.Bad_Input
	}
	if strings.contains_any(req.suggested_name, "/\\") {
		return Dialog_Error.Bad_Input
	}
	for f in req.filters {
		if len(f.extensions) == 0 {
			return Dialog_Error.Bad_Input
		}
		for ext in f.extensions {
			_, ok := normalize_extension(ext, context.temp_allocator)
			if !ok {
				return Dialog_Error.Bad_Input
			}
		}
	}
	return Dialog_Error.None
}

// normalize_extension strips "*.", "*." and "." prefixes and
// lower-cases ASCII. "*" normalizes to "*". ok is false for
// an empty result or characters outside [A-Za-z0-9_-] (plus
// the "*" wildcard itself), which no backend accepts.
@(require_results)
normalize_extension :: proc(ext: string, allocator := context.allocator) -> (string, bool) {
	s := ext
	if s == "*" {
		clone, err := strings.clone(s, allocator)
		return clone, err == nil
	}
	if strings.has_prefix(s, "*.") {
		s = s[2:]
	} else if strings.has_prefix(s, ".") {
		s = s[1:]
	} else if strings.has_prefix(s, "*") {
		return "", false
	}
	if len(s) == 0 || len(s) > 32 {
		return "", false
	}
	b := make([]u8, len(s), allocator)
	if b == nil {
		return "", false
	}
	for c, i in transmute([]u8)s {
		switch {
		case c >= 'a' && c <= 'z', c >= '0' && c <= '9', c == '-', c == '_':
			b[i] = c
		case c >= 'A' && c <= 'Z':
			b[i] = c + 32
		case:
			delete(b, allocator)
			return "", false
		}
	}
	return string(b), true
}

// filter_patterns renders one filter as glob patterns:
// "*.zip" per extension, or "*" for the wildcard.
@(require_results)
filter_patterns :: proc(f: Filter, allocator := context.allocator) -> []string {
	out := make([dynamic]string, allocator)
	for ext in f.extensions {
		n, ok := normalize_extension(ext, allocator)
		if !ok {
			continue
		}
		if n == "*" {
			p, _ := strings.clone("*", allocator)
			append(&out, p)
		} else {
			append(&out, strings.concatenate({"*.", n}, allocator))
		}
		if len(n) > 0 {
			delete(n, allocator)
		}
	}
	return out[:]
}

// filter_spec_text renders one filter as a (display name,
// spec) pair in the Windows COMDLG_FILTERSPEC forms:
// name "Label (*.zip;*.rar)", spec "*.zip;*.rar". An empty
// label falls back to the spec itself. Both strings are
// owned under allocator.
@(require_results)
filter_spec_text :: proc(f: Filter, allocator := context.allocator) -> (name: string, spec: string) {
	patterns := filter_patterns(f, allocator)
	defer {
		for p in patterns {
			delete(p, allocator)
		}
		delete(patterns, allocator)
	}
	joined := strings.join(patterns, ";", allocator)
	label := f.label
	if len(label) == 0 {
		label = joined
	}
	name = strings.concatenate({label, " (", joined, ")"}, allocator)
	spec = joined
	return name, spec
}

