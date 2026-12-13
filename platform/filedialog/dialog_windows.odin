package filedialog

// Windows backend: IFileOpenDialog / IFileSaveDialog via COM
// (core:sys/windows already binds the IFile* vtables, ole32
// CoCreateInstance and shell32 SHCreateItemFromParsingName;
// only CLSID/IID parsing lives here). The dialog runs on a
// dedicated STA worker thread (core:thread) so dialogs_start
// never blocks the caller's event loop: the worker completes
// the slot, signals the state event, and calls
// platform.wake when a Platform is bound, so the host drains
// via dialogs_poll after a Wake. dialogs_wait blocks on the
// completion event. The dialog has no parent unless
// Request.parent_native carries an HWND (onaz:platform
// exposes no native accessor to get one from).

import "base:runtime"
import "core:strings"
import "core:thread"

import plat "onaz:platform"
import win "core:sys/windows"

// RPC_E_CHANGED_MODE: CoInitializeEx on a thread already
// initised another apartment model; the dialog can still run.
WINDOWS_RPC_E_CHANGED_MODE :: win.HRESULT(-2147417851)

// Windows_State is the backend state behind Dialogs.state.
Windows_State :: struct {
	event:   win.HANDLE,
	threads: [MAX_PENDING]^thread.Thread,
}

// Windows_Job is one worker-thread unit. String/slice clones
// of the request live here until the worker finishes.
Windows_Job :: struct {
	d:         ^Dialogs,
	slot:      int,
	handle:    Handle,
	allocator: runtime.Allocator,
	owner:      ^plat.Platform,
	kind:      Kind,
	title:     string,
	filters:   []Filter,
	multiple:  bool,
	folder:    string,
	name:      string,
	parent:    uintptr,
}

backend_init :: proc(d: ^Dialogs) -> Error {
	st := new(Windows_State, d.allocator)
	if st == nil {
		return runtime.Allocator_Error.Out_Of_Memory
	}
	st.event = win.CreateEventW(nil, false, false, nil)
	if cast(rawptr)st.event == nil {
		free(st, d.allocator)
		return Dialog_Error.Os_Failed
	}
	d.state = st
	return Dialog_Error.None
}

backend_destroy :: proc(d: ^Dialogs) {
	st := cast(^Windows_State)d.state
	if st == nil {
		return
	}
	for th in st.threads {
		if th != nil {
			thread.join(th)
			thread.destroy(th)
		}
	}
	_ = win.CloseHandle(st.event)
	free(st, d.allocator)
	d.state = nil
}

backend_start :: proc(d: ^Dialogs, slot: int, req: Request) -> Error {
	job := new(Windows_Job, d.allocator)
	if job == nil {
		return runtime.Allocator_Error.Out_Of_Memory
	}
	job.d = d
	job.slot = slot
	job.handle = d.slots[slot].id
	job.allocator = d.allocator
	job.owner = d.owner
	job.kind = req.kind
	job.multiple = req.allow_multiple
	job.parent = req.parent_native
	job.title = clone_or_empty(req.title, d.allocator)
	job.folder = clone_or_empty(req.start_folder, d.allocator)
	job.name = clone_or_empty(req.suggested_name, d.allocator)
	job.filters = clone_filters(req.filters, d.allocator)
	st := cast(^Windows_State)d.state
	if st == nil {
		free_job(job)
		return Dialog_Error.Os_Failed
	}
	th := thread.create(windows_worker)
	if th == nil {
		free_job(job)
		return Dialog_Error.Os_Failed
	}
	th.data = rawptr(job)
	st.threads[slot] = th
	thread.start(th)
	return Dialog_Error.None
}

clone_or_empty :: proc(s: string, a: runtime.Allocator) -> string {
	if len(s) == 0 {
		return ""
	}
	c, _ := strings.clone(s, a)
	return c
}

clone_filters :: proc(fs: []Filter, a: runtime.Allocator) -> []Filter {
	if len(fs) == 0 {
		return nil
	}
	out := make([]Filter, len(fs), a)
	for f, i in fs {
		out[i].label = clone_or_empty(f.label, a)
		if len(f.extensions) > 0 {
			exts := make([]string, len(f.extensions), a)
			for e, j in f.extensions {
				exts[j] = clone_or_empty(e, a)
			}
			out[i].extensions = exts
		}
	}
	return out
}

free_filters :: proc(fs: []Filter, a: runtime.Allocator) {
	for f in fs {
		if len(f.label) > 0 {
			delete(f.label, a)
		}
		for e in f.extensions {
			if len(e) > 0 {
				delete(e, a)
			}
		}
		if len(fs) > 0 {
			delete(f.extensions, a)
		}
	}
	if len(fs) > 0 {
		delete(fs, a)
	}
}

free_job :: proc(job: ^Windows_Job) {
	a := job.allocator
	if len(job.title) > 0 {
		delete(job.title, a)
	}
	if len(job.folder) > 0 {
		delete(job.folder, a)
	}
	if len(job.name) > 0 {
		delete(job.name, a)
	}
	free_filters(job.filters, a)
	free(job, a)
}

// windows_worker is the STA thread proc: init COM, show the
// dialog, publish the result, signal, uninitialise.
windows_worker :: proc(t: ^thread.Thread) {
	job := cast(^Windows_Job)t.data
	context.allocator = job.allocator
	hr_init := win.CoInitializeEx(nil, .APARTMENTTHREADED)
	ok_init := hr_init == win.S_OK || hr_init == win.S_FALSE || hr_init == WINDOWS_RPC_E_CHANGED_MODE
	status, paths, detail := show_windows_dialog(job)
	complete_slot(job.d, job.slot, status, paths, detail)
	st := cast(^Windows_State)job.d.state
	if st != nil {
		_ = win.SetEvent(st.event)
	}
	if job.owner != nil {
		_ = plat.wake(job.owner)
	}
	if ok_init {
		win.CoUninitialize()
	}
	free_job(job)
}

backend_poll :: proc(d: ^Dialogs) {
	reap_windows_threads(d)
}

// reap_windows_threads destroys worker Thread objects the
// UI thread has seen finish (a worker cannot destroy its
// own handle: core:thread destroy joins first).
reap_windows_threads :: proc(d: ^Dialogs) {
	st := cast(^Windows_State)d.state
	if st == nil {
		return
	}
	for i in 0 ..< MAX_PENDING {
		th := st.threads[i]
		if th != nil && thread.is_done(th) {
			thread.destroy(th)
			st.threads[i] = nil
		}
	}
}

backend_cancel :: proc(d: ^Dialogs, slot: int) -> bool {
	_ = d
	_ = slot
	return false
}

// backend_wait blocks on the completion event until the
// handle completes or the timeout lapses.
backend_wait :: proc(d: ^Dialogs, h: Handle, timeout_ms: i32) -> bool {
	st := cast(^Windows_State)d.state
	if st == nil {
		return false
	}
	for {
		reap_windows_threads(d)
		s, found := dialogs_status(d, h)
		if found && s != .Pending {
			return true
		}
		if !found {
			return false
		}
		ms := win.DWORD(max(timeout_ms, 0))
		if timeout_ms < 0 {
			ms = win.INFINITE
		}
		r := win.WaitForSingleObject(st.event, ms)
		if r == win.WAIT_TIMEOUT {
			s2, f2 := dialogs_status(d, h)
			return f2 && s2 != .Pending
		}
		// Signalled: loop to re-check this handle (another
		// dialog may have completed first).
	}
}

wide_z :: proc(s: string, a: runtime.Allocator) -> []u16 {
	units := utf8_to_utf16_units(s, a)
	out := make([]u16, len(units) + 1, a)
	copy(out, units)
	if len(units) > 0 {
		delete(units, a)
	}
	return out
}

guid_from_string :: proc(s: string, a: runtime.Allocator) -> (win.GUID, bool) {
	w := wide_z(s, a)
	defer delete(w, a)
	g: win.GUID
	hr := win.CLSIDFromString(cast(win.LPOLESTR)raw_data(w), &g)
	if win.FAILED(hr) {
		return {}, false
	}
	return g, true
}

release_com :: proc(p: rawptr) {
	if p == nil {
		return
	}
	u := cast(^win.IUnknown)p
	_ = u._iunknown_vtable.Release(u)
}

wide_to_utf8 :: proc(units: []u16, a: runtime.Allocator) -> string {
	b := strings.builder_make(a)
	defer {
		s := strings.to_string(b)
		strings.builder_destroy(&b)
		_ = s
	}
	n := 0
	for n < len(units) && units[n] != 0 {
		n += 1
	}
	i := 0
	for i < n {
		u := units[i]
		r := rune(u)
		i += 1
		if u >= 0xD800 && u <= 0xDBFF && i < n {
			lo := units[i]
			if lo >= 0xDC00 && lo <= 0xDFFF {
				r = 0x10000 + ((rune(u) - 0xD800) << 10) + (rune(lo) - 0xDC00)
				i += 1
			}
		}
		_ = strings.write_rune(&b, r)
	}
	out, _ := strings.clone(strings.to_string(b), a)
	return out
}

shell_item_path :: proc(item: ^win.IShellItem, a: runtime.Allocator) -> (string, bool) {
	pw: win.LPWSTR
	hr := item.Vtbl.GetDisplayName(item, .FILESYSPATH, &pw)
	if win.FAILED(hr) || cast(rawptr)pw == nil {
		return "", false
	}
	defer win.CoTaskMemFree(cast(rawptr)pw)
	// Length is unknown; walk to the NUL terminator:
	n := 0
	p := cast([^]u16)cast(rawptr)pw
	for p[n] != 0 {
		n += 1
	}
	s := wide_to_utf8(p[:n], a)
	return s, len(s) > 0
}

set_start_folder :: proc(dlg: ^win.IFileDialog, folder: string, a: runtime.Allocator) {
	if len(folder) == 0 {
		return
	}
	iid, ok := guid_from_string("{43826D1E-E718-42EE-BC55-A1E261C94A9B}", a)
	if !ok {
		return
	}
	w := wide_z(folder, a)
	defer delete(w, a)
	raw: rawptr
	hr := win.SHCreateItemFromParsingName(cast(win.PCWSTR)raw_data(w), nil, &iid, &raw)
	if win.FAILED(hr) || raw == nil {
		return
	}
	item := cast(^win.IShellItem)raw
	defer release_com(raw)
	_ = dlg.Vtbl.SetFolder(dlg, item)
}

set_windows_filters :: proc(dlg: ^win.IFileDialog, filters: []Filter, a: runtime.Allocator) -> bool {
	if len(filters) == 0 {
		return true
	}
	specs := make([]win.COMDLG_FILTERSPEC, len(filters), a)
	keep_name := make([][]u16, len(filters), a)
	keep_spec := make([][]u16, len(filters), a)
	defer {
		for s in keep_name {
			delete(s, a)
		}
		for s in keep_spec {
			delete(s, a)
		}
		delete(keep_name, a)
		delete(keep_spec, a)
		delete(specs, a)
	}
	for f, i in filters {
		name, spec := filter_spec_text(f, a)
		keep_name[i] = wide_z(name, a)
		keep_spec[i] = wide_z(spec, a)
		delete(name, a)
		delete(spec, a)
		specs[i] = {pszName = cast(win.LPCWSTR)raw_data(keep_name[i]), pszSpec = cast(win.LPCWSTR)raw_data(keep_spec[i])}
	}
	hr := dlg.Vtbl.SetFileTypes(dlg, win.UINT(len(filters)), raw_data(specs))
	return !win.FAILED(hr)
}

show_windows_dialog :: proc(job: ^Windows_Job) -> (Status, []string, string) {
	a := job.allocator
	is_save := job.kind == .Save_File
	clsid_s := "{DC1C5A9C-E88A-4DDE-A5A1-60F8BAF86E84}"
	iid_s := "{D57C7288-D4FD-4439-BB84-61B00C8C44F1}"
	if is_save {
		clsid_s = "{C0B32540-6560-49D8-AAD3-1B9664C4B258}"
		iid_s = "{C0B32540-6560-49D8-AAD3-1B9664C4B258}"
	}
	clsid, ok1 := guid_from_string(clsid_s, a)
	iid, ok2 := guid_from_string(iid_s, a)
	if !ok1 || !ok2 {
		return .Failed, nil, "bad dialog GUID"
	}
	raw: rawptr
	hr := win.CoCreateInstance(&clsid, nil, win.CLSCTX_INPROC_SERVER, &iid, &raw)
	if win.FAILED(hr) || raw == nil {
		return .Failed, nil, "CoCreateInstance failed"
	}
	defer release_com(raw)
	dlg := cast(^win.IFileDialog)raw
	configure_windows_dialog(dlg, job)
	owner: win.HWND
	if job.parent != 0 {
		owner = cast(win.HWND)rawptr(job.parent)
	}
	hr_show := dlg.Vtbl.Show(cast(^win.IModalWindow)dlg, owner)
	if hr_show == win.HRESULT_FROM_WIN32(1223) {
		return .Cancelled, nil, ""
	}
	if win.FAILED(hr_show) {
		return .Failed, nil, "dialog Show failed"
	}
	if is_save {
		return collect_windows_single(cast(^win.IFileSaveDialog)raw, a)
	}
	if job.multiple {
		return collect_windows_multi(cast(^win.IFileOpenDialog)raw, a)
	}
	return collect_windows_single(cast(^win.IFileOpenDialog)raw, a)
}

configure_windows_dialog :: proc(dlg: ^win.IFileDialog, job: ^Windows_Job) {
	a := job.allocator
	fos: win.FILEOPENDIALOGOPTIONS
	_ = dlg.Vtbl.GetOptions(dlg, &fos)
	want := fos
	switch job.kind {
	case .Open_Folder:
		want |= win.FOS_PICKFOLDERS | win.FOS_FORCEFILESYSTEM
	case .Open_File:
		want |= win.FOS_FORCEFILESYSTEM | win.FOS_FILEMUSTEXIST
		if job.multiple {
			want |= win.FOS_ALLOWMULTISELECT
		}
	case .Save_File:
		want |= win.FOS_OVERWRITEPROMPT | win.FOS_FORCEFILESYSTEM
	}
	_ = dlg.Vtbl.SetOptions(dlg, want)
	if len(job.title) > 0 {
		w := wide_z(job.title, a)
		_ = dlg.Vtbl.SetTitle(dlg, cast(win.LPCWSTR)raw_data(w))
		delete(w, a)
	}
	set_start_folder(dlg, job.folder, a)
	if job.kind == .Save_File && len(job.name) > 0 {
		w := wide_z(job.name, a)
		_ = dlg.Vtbl.SetFileName(dlg, cast(win.LPCWSTR)raw_data(w))
		delete(w, a)
	}
	if set_windows_filters(dlg, job.filters, a) && len(job.filters) > 0 {
		_ = dlg.Vtbl.SetFileTypeIndex(dlg, 1)
		if job.kind == .Save_File {
			set_default_extension(dlg, job.filters[0], a)
		}
	}
}

set_default_extension :: proc(dlg: ^win.IFileDialog, f: Filter, a: runtime.Allocator) {
	ext, ok := normalize_extension(first_extension(f), a)
	defer if ok && len(ext) > 0 {
		delete(ext, a)
	}
	if !ok || ext == "*" || len(ext) == 0 {
		return
	}
	w := wide_z(ext, a)
	_ = dlg.Vtbl.SetDefaultExtension(dlg, cast(win.LPCWSTR)raw_data(w))
	delete(w, a)
}

first_extension :: proc "contextless" (f: Filter) -> string {
	if len(f.extensions) == 0 {
		return ""
	}
	return f.extensions[0]
}

collect_windows_single :: proc(dlg_any: rawptr, a: runtime.Allocator) -> (Status, []string, string) {
	// IFileDialog::GetResult is common to open and save.
	dlg := cast(^win.IFileDialog)dlg_any
	raw_item: ^win.IShellItem
	hr := dlg.Vtbl.GetResult(dlg, &raw_item)
	if win.FAILED(hr) || raw_item == nil {
		return .Failed, nil, "no result item"
	}
	defer release_com(cast(rawptr)raw_item)
	p, ok := shell_item_path(raw_item, a)
	if !ok {
		return .Failed, nil, "result path unreadable"
	}
	paths := make([]string, 1, a)
	paths[0] = p
	return .Picked, paths, ""
}

collect_windows_multi :: proc(dlg: ^win.IFileOpenDialog, a: runtime.Allocator) -> (Status, []string, string) {
	arr: ^win.IShellItemArray
	hr := dlg.Vtbl.GetResults(dlg, &arr)
	if win.FAILED(hr) || arr == nil {
		return .Failed, nil, "no results"
	}
	defer release_com(cast(rawptr)arr)
	n: win.DWORD
	_ = arr.Vtbl.GetCount(arr, &n)
	out := make([dynamic]string, a)
	for idx in 0 ..< int(n) {
		item: ^win.IShellItem
		_ = arr.Vtbl.GetItemAt(arr, win.DWORD(idx), &item)
		if item == nil {
			continue
		}
		p, ok := shell_item_path(item, a)
		release_com(cast(rawptr)item)
		if ok {
			append(&out, p)
		}
	}
	if len(out) == 0 {
		return .Failed, nil, "no paths"
	}
	// dynamic buffer ownership moves to the result slice;
	// the caller frees it with delete(paths, allocator),
	// which matches the [dynamic] backing allocation.
	return .Picked, out[:], ""
}

