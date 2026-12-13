package platform

import "base:intrinsics"
import "base:runtime"
import cffi "core:c"

import CF "core:sys/darwin/CoreFoundation"
import NS "core:sys/darwin/Foundation"
import ObjC "core:sys/darwin/ObjectiveC"
import posix "core:sys/posix"
import AppKit "vendor:darwin/AppKit"

// macOS backend state and lifecycle: platform_init/destroy,
// window_open/close/info, the bounded event queue and scratch
// text storage the batch is built from. Event translation
// from the NSView subclass lives in view_darwin.odin,
// presenting in present_darwin.odin, setters and clipboard
// in ops_darwin.odin, IME (NSTextInputClient) in
// ime_darwin.odin, the blocking wait loop in
// events_darwin.odin and external fds in
// external_darwin.odin. Like Linux and Windows, connection
// state (here: NSApplication, the subclassed view class and
// the wake pipe + its CFSocket) needs no window first, but
// wait_events/wake report Unsupported until the first
// successful window_open or external registration, mirroring
// the other backends.
//
// Threading: AppKit windows belong to the thread that
// created them (the main thread). Create and pump windows
// on one thread; wake() is the only proc documented for
// other threads, via the wake pipe byte.

DARWIN_MAX_WINDOWS :: 8
DARWIN_QUEUE_CAP :: 64
DARWIN_SCRATCH_CAP :: 16384
DARWIN_MAX_DROP_PATHS :: 16
DARWIN_MAX_BATCH_PATHS :: 32
DARWIN_IME_COMP_CAP :: 512
DARWIN_DRAG_THRESHOLD_PX :: 3

// Darwin_Backend is the per-Platform backend behind
// Platform.backend. The zero value is valid; platform_init
// fills the allocator, view class name and wake pipe.
Darwin_Backend :: struct {
	allocator:    runtime.Allocator,
	ready:        bool,
	app:          ^AppKit.Application,
	pool:         NS.id,
	view_class:   ObjC.Class,
	view_cls_name: [48]byte,
	view_cls_len: int,
	next_serial:  u32,
	wake_r:       posix.FD,
	wake_w:       posix.FD,
	wake_socket:  CF.SocketRef,
	wake_source:  CF.RunLoopSourceRef,
	waits:        External_Waits,
	wait_sockets: [EXT_MAX_WAITS]CF.SocketRef,
	wait_sources: [EXT_MAX_WAITS]CF.RunLoopSourceRef,
	wait_fds:     [EXT_MAX_WAITS]posix.FD,
	queue:        [DARWIN_QUEUE_CAP]Event,
	queue_head:   int,
	queue_count:  int,
	batch:        [DARWIN_QUEUE_CAP]Event,
	batch_paths:  [DARWIN_MAX_BATCH_PATHS]string,
	batch_paths_used: int,
	scratch:      [DARWIN_SCRATCH_CAP]byte,
	scratch_used: int,
	windows:      [DARWIN_MAX_WINDOWS]Darwin_Window,
	drop_path_sets: [8][DARWIN_MAX_DROP_PATHS]string,
	drop_path_head: int,
	last_clipboard_change: NS.Integer,
}

// Darwin_Window is one open window slot. A closed slot keeps
// only its generation, so a stale handle never matches again.
Darwin_Window :: struct {
	occupied:   bool,
	generation: u32,
	handle:     Window_Handle,
	window:     ^AppKit.Window,
	view:       ^AppKit.View,
	delegate:   ^AppKit.WindowDelegate,
	delegate_template: AppKit.WindowDelegateTemplate,
	titlebar:   Titlebar,
	resizable:  bool,
	option_resizable: bool,
	fixed:      bool,
	min_w:      i32,
	min_h:      i32,
	max_w:      i32,
	max_h:      i32,
	logical_w:  i32,
	logical_h:  i32,
	phys_w:     i32,
	phys_h:     i32,
	factor:     f64,
	scale_permille: i32,
	state:      bit_set[Window_State],
	configured: bool,
	focused:    bool,
	pointer_inside: bool,
	destroying: bool,
	close_delivered: bool,
	frame_wanted: bool,
	cursor_want: Cursor_Kind,
	drag_rect:  Rect,
	drag_valid: bool,
	ime_rect:   Rect,
	want_text_input: bool,
	ime_active: bool,
	ime_preedit_applied: bool,
	ime_comp_buf:   [DARWIN_IME_COMP_CAP]u16,
	ime_result_buf: [DARWIN_IME_COMP_CAP]u16,
	ime_cursor_units: int,
	fullscreen: bool,
	fullscreen_saved_frame: NS.Rect,
	held_count: i32,
	draw_active: bool,
	draw_fresh: bool,
	draw_painted: bool,
	back_pixels: []u32,
	back_w:     i32,
	back_h:     i32,
	press_event: ^AppKit.Event,
	press_x:    i32,
	press_y:    i32,
	press_serial: u32,
	click_candidate: bool,
	tracking_area: ^AppKit.TrackingArea,
	drag_pending: bool,
	drag_started: bool,
	resize_edge_kind: Cursor_Kind,
	resize_edge_active: bool,
}

@(private, require_results)
backend_of_darwin :: proc(p: ^Platform) -> ^Darwin_Backend {
	if p == nil {
		return nil
	}
	return cast(^Darwin_Backend)p.backend
}

@(private, require_results)
window_lookup_darwin :: proc(b: ^Darwin_Backend, h: Window_Handle) -> (int, bool) {
	if b == nil || h == 0 {
		return -1, false
	}
	slot, ok := window_handle_slot(h)
	if !ok || slot >= DARWIN_MAX_WINDOWS {
		return -1, false
	}
	idx := int(slot)
	w := &b.windows[idx]
	if !w.occupied || w.handle != h {
		return -1, false
	}
	return idx, true
}

@(private, require_results)
lookup_window_darwin :: proc(p: ^Platform, h: Window_Handle) -> (b: ^Darwin_Backend, idx: int, err: Error) {
	b = backend_of_darwin(p)
	if b == nil {
		return nil, -1, Platform_Error.Bad_Input
	}
	found, ok := window_lookup_darwin(b, h)
	if !ok {
		return b, -1, Platform_Error.Bad_Handle
	}
	return b, found, nil
}

@(private, require_results)
window_from_ns :: proc "contextless" (b: ^Darwin_Backend, win: ^AppKit.Window) -> int {
	if b == nil || win == nil {
		return -1
	}
	for i in 0 ..< DARWIN_MAX_WINDOWS {
		w := &b.windows[i]
		if w.occupied && w.window == win {
			return i
		}
	}
	return -1
}

@(private, require_results)
window_from_view :: proc "contextless" (b: ^Darwin_Backend, view: ^AppKit.View) -> int {
	if b == nil || view == nil {
		return -1
	}
	for i in 0 ..< DARWIN_MAX_WINDOWS {
		w := &b.windows[i]
		if w.occupied && w.view == view {
			return i
		}
	}
	return -1
}

@(private, require_results)
next_serial_darwin :: proc "contextless" (b: ^Darwin_Backend) -> u32 {
	b.next_serial += 1
	if b.next_serial == 0 {
		b.next_serial = 1
	}
	return b.next_serial
}

// wake_byte is the one byte wake() writes to the pipe.
WAKE_BYTE :: byte(1)

// wake_socket_callback drains the wake pipe and queues one
// Wake. Runs on the run-loop (owner) thread, like every
// other backend callback, so it touches the queue lock-free.
@(private)
wake_socket_callback :: proc "c" (socket: CF.SocketRef, type: CF.SocketCallBackType, address: CF.DataRef, data: rawptr, info: rawptr) {
	_ = socket
	_ = type
	_ = address
	_ = data
	b := cast(^Darwin_Backend)info
	if b == nil {
		return
	}
	buf: [64]byte
	_ = posix.read(b.wake_r, raw_data(buf[:]), cffi.size_t(len(buf)))
	queue_push_wake_darwin(b)
}

// ensure_view_class registers the OnazDarwinView NSView
// subclass once per process (class names are process-global;
// the name carries the backend pointer only for the first
// Platform, later Platforms find the class already
// registered and reuse it - see view_darwin.odin register
// guard). Returns false on failure.
@(private, require_results)
ensure_view_class :: proc(b: ^Darwin_Backend) -> bool {
	if b.view_class != nil {
		return true
	}
	name := darwin_view_class_name(b)
	cls := ObjC.objc_getClass(name)
	if cls == nil {
		cls = darwin_register_view_class(name)
		if cls == nil {
			return false
		}
	}
	b.view_class = cls
	return true
}

// darwin_view_class_name formats "OnazDarwinView.<hex seed>"
// (seed = backend pointer, unique among live Platforms);
// the registered class is process-global so the seed only
// namespaces the first registration.
@(private, require_results)
darwin_view_class_name :: proc "contextless" (b: ^Darwin_Backend) -> cstring {
	// Written into backend-owned storage; the class name is
	// copied by the runtime at registration.
	prefix := "OnazDarwinView."
	n := 0
	for i in 0 ..< len(prefix) {
		if n >= len(b.view_cls_name) {
			break
		}
		b.view_cls_name[n] = prefix[i]
		n += 1
	}
	digits := "0123456789abcdef"
	tmp: [16]byte
	t := 0
	v := uintptr(cast(rawptr)b)
	if v == 0 {
		tmp[t] = '0'
		t += 1
	}
	for v > 0 {
		tmp[t] = digits[int(v & 0xF)]
		t += 1
		v >>= 4
	}
	for t > 0 {
		t -= 1
		if n >= len(b.view_cls_name) {
			break
		}
		b.view_cls_name[n] = tmp[t]
		n += 1
	}
	if n < len(b.view_cls_name) {
		b.view_cls_name[n] = 0
	} else if len(b.view_cls_name) > 0 {
		b.view_cls_name[len(b.view_cls_name)-1] = 0
	}
	b.view_cls_len = n
	return cstring(raw_data(b.view_cls_name[:]))
}

// platform_init allocates a Platform and its macOS backend,
// creates the shared NSApplication and the wake pipe. No
// window is created.
@(require_results)
platform_init :: proc(allocator := context.allocator) -> (^Platform, Error) {
	p, perr := new(Platform, allocator)
	if perr != nil {
		return nil, perr
	}
	b, berr := new(Darwin_Backend, allocator)
	if berr != nil {
		free(p, allocator)
		return nil, berr
	}
	b.allocator = allocator
	b.wake_r = -1
	b.wake_w = -1
	b.last_clipboard_change = -1
	if !ensure_app(b) {
		free(b, allocator)
		free(p, allocator)
		return nil, Platform_Error.Os_Failed
	}
	if !ensure_view_class(b) {
		free(b, allocator)
		free(p, allocator)
		return nil, Platform_Error.Os_Failed
	}
	if !ensure_wake_pipe(b) {
		free(b, allocator)
		free(p, allocator)
		return nil, Platform_Error.Os_Failed
	}
	darwin_live_add(b)
	p.allocator = allocator
	p.backend = b
	return p, nil
}

// platform_destroy closes every open window, removes the
// external-wait sockets and the wake source, closes the
// wake pipe and frees the Platform and backend. Nil is a
// no-op; callers close windows first.
platform_destroy :: proc(p: ^Platform) {
	if p == nil {
		return
	}
	b := backend_of_darwin(p)
	alloc := p.allocator
	if b != nil {
		for i in 0 ..< DARWIN_MAX_WINDOWS {
			if b.windows[i].occupied {
				close_window_os_darwin(b, i)
			}
		}
		for i in 0 ..< EXT_MAX_WAITS {
			if b.wait_sources[i] != nil {
				CF.RunLoopRemoveSource(CF.RunLoopGetCurrent(), b.wait_sources[i], runloop_default_mode())
				CF.Release(cast(CF.TypeRef)b.wait_sources[i])
				b.wait_sources[i] = nil
			}
			if b.wait_sockets[i] != nil {
				CF.Release(cast(CF.TypeRef)b.wait_sockets[i])
				b.wait_sockets[i] = nil
			}
			b.wait_fds[i] = -1
		}
		if b.wake_source != nil {
			CF.RunLoopRemoveSource(CF.RunLoopGetCurrent(), b.wake_source, runloop_default_mode())
			CF.Release(cast(CF.TypeRef)b.wake_source)
			b.wake_source = nil
		}
		if b.wake_socket != nil {
			CF.Release(cast(CF.TypeRef)b.wake_socket)
			b.wake_socket = nil
		}
		if b.wake_r >= 0 {
			_ = posix.close(b.wake_r)
			b.wake_r = -1
		}
		if b.wake_w >= 0 {
			_ = posix.close(b.wake_w)
			b.wake_w = -1
		}
		darwin_live_remove(b)
		free(b, alloc)
	}
	free(p, alloc)
}

// close_window_os_darwin destroys one window's OS resources
// and resets its slot, keeping the generation for the next
// open.
@(private)
close_window_os_darwin :: proc(b: ^Darwin_Backend, idx: int) {
	if b == nil || idx < 0 || idx >= DARWIN_MAX_WINDOWS {
		return
	}
	w := &b.windows[idx]
	if !w.occupied {
		return
	}
	w.destroying = true
	if w.press_event != nil {
		msg_send(nil, w.press_event, "release")
		w.press_event = nil
	}
	if w.tracking_area != nil {
		msg_send(nil, w.tracking_area, "release")
		w.tracking_area = nil
	}
	if w.window != nil {
		AppKit.Window_setDelegate(w.window, nil)
		AppKit.Window_close(w.window)
		w.window = nil
	}
	if w.view != nil {
		msg_send(nil, w.view, "release")
		w.view = nil
	}
	if w.delegate != nil {
		msg_send(nil, w.delegate, "release")
		w.delegate = nil
	}
	free_back_buffer(w)
	gen := w.generation
	w^ = {}
	w.generation = gen
}

// free_back_buffer releases the present/draw pixel buffer.
@(private)
free_back_buffer :: proc(w: ^Darwin_Window) {
	if len(w.back_pixels) > 0 {
		delete(w.back_pixels)
		w.back_pixels = nil
	}
	w.back_w = 0
	w.back_h = 0
	w.draw_painted = false
}

// window_open registers nothing process-global beyond the
// view subclass (done in platform_init), sizes the window
// from the logical size at the main screen's backing
// factor, and creates the NSWindow + content view. The
// first Configure is queued during creation and delivered
// by the next wait_events; present before it reports
// Not_Configured via the configured flag.
@(require_results)
window_open :: proc(p: ^Platform, title: string, logical_w, logical_h: i32, opts: Window_Options = {}, allocator := context.allocator) -> (Window_Handle, Error) {
	_ = allocator
	if err := check_platform(p); err != nil {
		return 0, err
	}
	if err := check_logical_size(logical_w, logical_h); err != nil {
		return 0, err
	}
	if err := check_options(opts); err != nil {
		return 0, err
	}
	b := backend_of_darwin(p)
	if b == nil {
		return 0, Platform_Error.Bad_Input
	}
	idx := -1
	for i in 0 ..< DARWIN_MAX_WINDOWS {
		if !b.windows[i].occupied {
			idx = i
			break
		}
	}
	if idx < 0 {
		return 0, Platform_Error.Os_Failed
	}
	if !ensure_app(b) || !ensure_view_class(b) {
		return 0, Platform_Error.Os_Failed
	}
	w := &b.windows[idx]
	gen := w.generation
	w^ = {}
	if gen == 0 {
		gen = 1
	}
	w.generation = gen
	w.handle = make_window_handle(gen, u32(idx))
	if w.handle == 0 {
		w^ = {}
		w.generation = gen
		return 0, Platform_Error.Os_Failed
	}
	init_w, init_h := clamp_initial_size_darwin(logical_w, logical_h, opts.min_w, opts.min_h, opts.max_w, opts.max_h)
	w.occupied = true
	if !darwin_create_window_os(b, w, opts, init_w, init_h) {
		w^ = {}
		w.generation = gen
		return 0, Platform_Error.Os_Failed
	}
	title_ns := nsstring_from_utf8(title, context.temp_allocator)
	if title_ns != nil {
		AppKit.Window_setTitle(w.window, title_ns)
	}
	_ = sync_geometry_darwin(w)
	w.configured = true
	emit_configure_darwin(b, w)
	AppKit.Window_makeKeyAndOrderFront(w.window, nil)
	b.ready = true
	b.last_clipboard_change = AppKit.Pasteboard_changeCount(AppKit.Pasteboard_generalPasteboard())
	return w.handle, nil
}

// darwin_create_window_os allocates the NSWindow, applies
// options (limits, custom titlebar), installs the subclass
// content view and the window delegate. w.occupied is set
// by the caller; on failure w.window may be set and the
// caller resets the slot (the NSWindow is closed here).
@(private, require_results)
darwin_create_window_os :: proc(b: ^Darwin_Backend, w: ^Darwin_Window, opts: Window_Options, init_w, init_h: i32) -> bool {
	w.min_w = opts.min_w
	w.min_h = opts.min_h
	w.max_w = opts.max_w
	w.max_h = opts.max_h
	w.titlebar = opts.titlebar
	w.fixed = is_fixed_size_darwin(opts.min_w, opts.min_h, opts.max_w, opts.max_h)
	w.option_resizable = opts.resizable
	w.resizable = opts.resizable && !w.fixed
	w.cursor_want = .Default
	content := NS.Rect{{0, 0}, {f64(init_w), f64(init_h)}}
	mask := style_mask_for_darwin(opts, w.fixed)
	w.occupied = true
	win := msg_send(^AppKit.Window, cast(^NS.Object)intrinsics.objc_find_class("NSWindow"), "alloc")
	if win == nil {
		return false
	}
	win = AppKit.Window_initWithContentRect_styleMask_backing_defer(win, content, mask, .Buffered, false)
	if win == nil {
		return false
	}
	w.window = win
	AppKit.Window_setReleasedWhenClosed(win, false)
	AppKit.Window_center(win)
	if opts.min_w > 0 || opts.min_h > 0 {
		AppKit.Window_setContentMinSize(win, NS.Size{f64(max(opts.min_w, 1)), f64(max(opts.min_h, 1))})
	}
	if opts.max_w > 0 || opts.max_h > 0 {
		max_w := opts.max_w
		if max_w <= 0 {
			max_w = init_w
		}
		max_h := opts.max_h
		if max_h <= 0 {
			max_h = init_h
		}
		AppKit.Window_setContentMaxSize(win, NS.Size{f64(max_w), f64(max_h)})
	}
	if opts.titlebar == .Custom {
		AppKit.Window_setTitlebarAppearsTransparent(win, true)
		AppKit.Window_setMovableByWindowBackground(win, false)
	}
	// Content view (subclass instance) + delegate.
	view := darwin_alloc_view(b, w)
	if view == nil {
		AppKit.Window_close(win)
		return false
	}
	w.view = view
	AppKit.Window_setContentView(win, view)
	darwin_setup_view(b, w)
	if !darwin_install_delegate(b, w) {
		AppKit.Window_close(win)
		msg_send(nil, view, "release")
		return false
	}
	return true
}

// window_close destroys the window. Zero/stale handles and
// nil Platform are no-ops. The slot generation advances so
// stale handles never match again.
window_close :: proc(p: ^Platform, h: Window_Handle) {
	if p == nil || h == 0 {
		return
	}
	b := backend_of_darwin(p)
	idx, ok := window_lookup_darwin(b, h)
	if !ok {
		return
	}
	purge_window_events_darwin(b, h)
	gen := b.windows[idx].generation + 1
	if gen > 0xFFFF {
		gen = 1
	}
	close_window_os_darwin(b, idx)
	b.windows[idx].generation = gen
}

// window_info reports the latest synced logical/physical
// size, scale, maximized/minimized state, custom-titlebar
// mode and keyboard focus.
@(require_results)
window_info :: proc(p: ^Platform, h: Window_Handle) -> (Window_Info, Error) {
	if err := check_window(p, h); err != nil {
		return {}, err
	}
	b, idx, lerr := lookup_window_darwin(p, h)
	if lerr != nil {
		return {}, lerr
	}
	w := &b.windows[idx]
	_ = sync_geometry_darwin(w)
	info: Window_Info
	info.logical_w = w.logical_w
	info.logical_h = w.logical_h
	info.physical_w = w.phys_w
	info.physical_h = w.phys_h
	info.scale_permille = w.scale_permille
	info.state = w.state
	info.custom_titlebar = w.titlebar == .Custom
	info.focused = w.focused
	_ = b
	return info, nil
}

// nsstring_from_utf8 copies s into a new NSString (temp
// allocator storage for the string only; NSString copies
// the bytes). Returns nil on allocation failure.
@(private, require_results)
nsstring_from_utf8 :: proc(s: string, allocator := context.allocator) -> ^NS.String {
	if len(s) == 0 {
		return cast(^NS.String)msg_send(^NS.Object, cast(^NS.Object)intrinsics.objc_find_class("NSString"), "alloc")
	}
	bytes := make([]byte, len(s)+1, allocator)
	if bytes == nil {
		return nil
	}
	copy(bytes, transmute([]byte)s)
	bytes[len(s)] = 0
	out := cast(^NS.String)msg_send(^NS.Object, cast(^NS.Object)intrinsics.objc_find_class("NSString"), "alloc")
	if out == nil {
		return nil
	}
	out = cast(^NS.String)NS.String_initWithCString(out, cstring(raw_data(bytes)))
	return out
}
