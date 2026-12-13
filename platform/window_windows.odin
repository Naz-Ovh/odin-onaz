package platform

import "base:runtime"
import win "core:sys/windows"

// Windows backend state and lifecycle: platform_init/destroy,
// window_open/close/info, the bounded event queue and scratch
// text storage the batch is built from. Message translation is
// in wndproc_windows.odin, presenting in present_windows.odin,
// setters and clipboard in ops_windows.odin, and the blocking
// wait loop in events_windows.odin. Like Linux, connection
// state (here: class registration and the wake event) is ready
// before the first window, but wait_events/wake report
// Unsupported until the first successful window_open, mirroring
// the Linux pre-connect behaviour.
//
// Threading: Win32 windows and their message queue belong to
// the thread that created them. Create and pump windows on one
// thread (the usual app main thread); wake() is the only proc
// documented for other threads, via the wake event handle.

WIN_MAX_WINDOWS :: 8
WIN_QUEUE_CAP :: 64
WIN_SCRATCH_CAP :: 16384
WIN_MAX_DROP_PATHS :: 16
WIN_MAX_BATCH_PATHS :: 32
WIN_IME_COMP_CAP :: 512

// Windows_Backend is the per-Platform backend behind
// Platform.backend. The zero value is valid; platform_init
// fills the allocator, DPI awareness, class name and wake
// event.
Windows_Backend :: struct {
	allocator: runtime.Allocator,
	ready: bool,
	class_registered: bool,
	class_atom: win.ATOM,
	class_name: [48]u16,
	class_name_len: int,
	instance: win.HINSTANCE,
	wake_event: win.HANDLE,
	owner_thread: win.DWORD,
	next_serial: u32,
	waits:        External_Waits,
	wait_handles: [EXT_MAX_WAITS]win.HANDLE,
	queue: [WIN_QUEUE_CAP]Event,
	queue_head: int,
	queue_count: int,
	batch: [WIN_QUEUE_CAP]Event,
	batch_paths: [WIN_MAX_BATCH_PATHS]string,
	batch_paths_used: int,
	scratch: [WIN_SCRATCH_CAP]byte,
	scratch_used: int,
	windows: [WIN_MAX_WINDOWS]Windows_Window,
	cursors: [14]win.HCURSOR,
	cursor_loaded: [14]bool,
	drop_name_buf: [1024]u16,
	drop_path_sets: [8][WIN_MAX_DROP_PATHS]string,
	drop_path_head: int,
}

// Windows_Window is one open window slot. A closed slot keeps
// only its generation, so a stale handle never matches again.
Windows_Window :: struct {
	occupied: bool,
	generation: u32,
	handle: Window_Handle,
	hwnd: win.HWND,
	titlebar: Titlebar,
	resizable: bool,
	option_resizable: bool,
	fixed: bool,
	min_w: i32,
	min_h: i32,
	max_w: i32,
	max_h: i32,
	logical_w: i32,
	logical_h: i32,
	phys_w: i32,
	phys_h: i32,
	dpi: u32,
	scale_permille: i32,
	state: bit_set[Window_State],
	configured: bool,
	in_dpi_change: bool,
	focused: bool,
	pointer_inside: bool,
	destroying: bool,
	close_delivered: bool,
	frame_wanted: bool,
	cursor_want: Cursor_Kind,
	drag_rect: Rect,
	drag_valid: bool,
	ime_rect: Rect,
	want_text_input: bool,
	ime_active: bool,
	ime_comp_buf: [WIN_IME_COMP_CAP]u16,
	ime_result_buf: [WIN_IME_COMP_CAP]u16,
	ime_preedit_applied: bool,
	fullscreen: bool,
	fs_saved_rect: win.RECT,
	fs_saved_style: win.LONG_PTR,
	char_state: Char_State,
	held_count: i32,
	draw_active: bool,
	draw_fresh: bool,
	// dib_painted is false until a present shows the DIB's whole
	// content, so the next acquire can ask for a full redraw.
	dib_painted: bool,
	mem_dc: win.HDC,
	dib: win.HBITMAP,
	dib_bits: rawptr,
	dib_w: i32,
	dib_h: i32,
}

@(private, require_results)
hwnd_is_valid :: proc "contextless" (h: win.HWND) -> bool {
	return cast(rawptr)h != nil
}

@(private, require_results)
handle_is_valid :: proc "contextless" (h: win.HANDLE) -> bool {
	return cast(rawptr)h != nil
}

@(private, require_results)
backend_of :: proc(p: ^Platform) -> ^Windows_Backend {
	if p == nil {
		return nil
	}
	return cast(^Windows_Backend)p.backend
}

@(private, require_results)
window_lookup :: proc(b: ^Windows_Backend, h: Window_Handle) -> (int, bool) {
	if b == nil || h == 0 {
		return -1, false
	}
	slot, ok := window_handle_slot(h)
	if !ok || slot >= WIN_MAX_WINDOWS {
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
lookup_window :: proc(p: ^Platform, h: Window_Handle) -> (b: ^Windows_Backend, idx: int, err: Error) {
	b = backend_of(p)
	if b == nil {
		return nil, -1, Platform_Error.Bad_Input
	}
	found, ok := window_lookup(b, h)
	if !ok {
		return b, -1, Platform_Error.Bad_Handle
	}
	return b, found, nil
}

@(private, require_results)
window_from_hwnd :: proc "contextless" (b: ^Windows_Backend, hwnd: win.HWND) -> int {
	if b == nil || !hwnd_is_valid(hwnd) {
		return -1
	}
	for i in 0 ..< WIN_MAX_WINDOWS {
		w := &b.windows[i]
		if w.occupied && w.hwnd == hwnd {
			return i
		}
	}
	return -1
}

@(private, require_results)
next_serial :: proc "contextless" (b: ^Windows_Backend) -> u32 {
	b.next_serial += 1
	if b.next_serial == 0 {
		b.next_serial = 1
	}
	return b.next_serial
}

// queue_push appends one event to the bounded ring. Pointer
// moves and geometry events coalesce at the tail (a drag or
// resize burst must not starve real input). Returns false when
// the ring is full; the caller in wait_events stops pumping so
// the OS queue keeps the rest.
@(private, require_results)
queue_push :: proc "contextless" (b: ^Windows_Backend, ev: Event) -> bool {
	if b.queue_count >= WIN_QUEUE_CAP {
		return false
	}
	if b.queue_count > 0 {
		tail := &b.queue[(b.queue_head + b.queue_count - 1) % WIN_QUEUE_CAP]
		#partial switch e in ev {
		case Pointer_Move:
			if tail_ev, is_move := tail^.(Pointer_Move); is_move && tail_ev.window == e.window {
				tail^ = ev
				return true
			}
		case Configure:
			if tail_ev, is_cfg := tail^.(Configure); is_cfg && tail_ev.window == e.window {
				tail^ = ev
				return true
			}
		case Scale_Changed:
			if tail_ev, is_scale := tail^.(Scale_Changed); is_scale && tail_ev.window == e.window {
				tail^ = ev
				return true
			}
			if tail_ev, is_cfg := tail^.(Configure); is_cfg && tail_ev.window == e.window {
				tail^ = ev
				return true
			}
		case:
		}
	}
	idx := (b.queue_head + b.queue_count) % WIN_QUEUE_CAP
	b.queue[idx] = ev
	b.queue_count += 1
	return true
}

// queue_push_wake coalesces wake calls into one queued Wake.
@(private)
queue_push_wake :: proc "contextless" (b: ^Windows_Backend) {
	for i in 0 ..< b.queue_count {
		entry := &b.queue[(b.queue_head + i) % WIN_QUEUE_CAP]
		if _, is_wake := entry.(Wake); is_wake {
			return
		}
	}
	_ = queue_push(b, Event(Wake{}))
}

// purge_window_events drops queued events for a closing window.
@(private)
purge_window_events :: proc "contextless" (b: ^Windows_Backend, h: Window_Handle) {
	kept: [WIN_QUEUE_CAP]Event
	n := 0
	for i in 0 ..< b.queue_count {
		ev := b.queue[(b.queue_head + i) % WIN_QUEUE_CAP]
		drop := false
		switch e in ev {
		case Configure:
			drop = e.window == h
		case Scale_Changed:
			drop = e.window == h
		case Frame:
			drop = e.window == h
		case Pointer_Enter:
			drop = e.window == h
		case Pointer_Leave:
			drop = e.window == h
		case Pointer_Move:
			drop = e.window == h
		case Pointer_Button:
			drop = e.window == h
		case Pointer_Wheel:
			drop = e.window == h
		case Key:
			drop = e.window == h
		case Text_Input:
			drop = e.window == h
		case Ime_Preedit:
			drop = e.window == h
		case Ime_Commit:
			drop = e.window == h
		case Focus_Changed:
			drop = e.window == h
		case Close_Request:
			drop = e.window == h
		case File_Drop:
			drop = e.window == h
		case Clipboard_Data:
			drop = e.window == h
		case Wake:
			drop = false
		case External_Ready:
			drop = false
		case:
			drop = false
		}
		if !drop {
			kept[n] = ev
			n += 1
		}
	}
	for i in 0 ..< WIN_QUEUE_CAP {
		b.queue[i] = nil
	}
	for i in 0 ..< n {
		b.queue[i] = kept[i]
	}
	b.queue_head = 0
	b.queue_count = n
}

// scratch_copy appends s to the batch scratch arena (truncated
// at the cap) and returns the stored string. Texts stay valid
// until a later wait_events resets the arena.
@(private, require_results)
scratch_copy :: proc "contextless" (b: ^Windows_Backend, s: string) -> string {
	room := WIN_SCRATCH_CAP - b.scratch_used
	n := min(len(s), room)
	start := b.scratch_used
	if n > 0 {
		copy(b.scratch[start:], transmute([]byte)s[:n])
		b.scratch_used += n
	}
	return string(b.scratch[start:][:n])
}

@(private, require_results)
scratch_utf16 :: proc "contextless" (b: ^Windows_Backend, src: []u16) -> string {
	tmp: [1024]byte
	n := utf16_to_utf8(tmp[:], src)
	return scratch_copy(b, string(tmp[:n]))
}

@(private, require_results)
load_cursor_for :: proc "contextless" (b: ^Windows_Backend, kind: Cursor_Kind) -> win.HCURSOR {
	idx := int(kind)
	if idx < 0 || idx >= len(b.cursors) {
		return {}
	}
	if !b.cursor_loaded[idx] {
		b.cursor_loaded[idx] = true
		res := win.MAKEINTRESOURCEW(int(cursor_resource_id(kind)))
		name := cast(win.LPCWSTR)res
		b.cursors[idx] = win.LoadCursorW(nil, name)
	}
	if cast(rawptr)b.cursors[idx] == nil && kind != .Default {
		return load_cursor_for(b, .Default)
	}
	return b.cursors[idx]
}

// apply_cursor sets the effective cursor now: edge resize
// kinds win over the wanted kind in custom titlebar mode while
// the pointer is over a resize edge.
@(private)
apply_cursor :: proc "contextless" (b: ^Windows_Backend, w: ^Windows_Window) {
	kind := w.cursor_want
	if w.titlebar == .Custom && hwnd_is_valid(w.hwnd) {
		pt: win.POINT
		if win.GetCursorPos(&pt) != false && win.ScreenToClient(w.hwnd, &pt) != false {
			hit := hit_test_client(pt.x, pt.y, w.phys_w, w.phys_h, w.drag_rect, w.drag_valid, resize_edge_px(w.dpi), w.resizable && !w.fixed, .Maximized in w.state)
			if edge_kind, is_edge := hit_code_cursor_kind(hit); is_edge {
				kind = edge_kind
			}
		}
	}
	cursor := load_cursor_for(b, kind)
	if cast(rawptr)cursor != nil {
		_ = win.SetCursor(cursor)
	}
}

// update_geometry_cache refreshes cached logical/physical
// size, DPI, permille and state from the live window. Returns
// true when logical size, scale or state changed.
@(private, require_results)
update_geometry_cache :: proc "contextless" (w: ^Windows_Window) -> bool {
	if !hwnd_is_valid(w.hwnd) {
		return false
	}
	rect: win.RECT
	if win.GetClientRect(w.hwnd, &rect) != false {
		pw := rect.right - rect.left
		ph := rect.bottom - rect.top
		if pw > 0 && ph > 0 {
			w.phys_w = pw
			w.phys_h = ph
		}
	}
	if dpi_new := win.GetDpiForWindow(w.hwnd); dpi_new > 0 {
		w.dpi = dpi_new
	}
	if w.dpi == 0 {
		w.dpi = 96
	}
	if w.phys_w > 0 && w.phys_h > 0 {
		w.logical_w = physical_to_logical(w.phys_w, w.dpi)
		w.logical_h = physical_to_logical(w.phys_h, w.dpi)
	}
	new_permille := dpi_to_permille(w.dpi)
	new_state: bit_set[Window_State]
	if win.IsZoomed(w.hwnd) != false {
		new_state += {.Maximized}
	}
	if win.IsIconic(w.hwnd) != false {
		new_state += {.Minimized}
	}
	if w.fullscreen {
		new_state += {.Fullscreen}
	}
	changed := new_permille != w.scale_permille || new_state != w.state
	w.scale_permille = new_permille
	w.state = new_state
	return changed
}

// emit_configure queues the current cached geometry as
// Configure. Geometry comparison lives in the callers
// (WM_SIZE / WM_DPICHANGED / open), which decide Configure
// versus Scale_Changed; this only packages the event.
@(private)
emit_configure :: proc "contextless" (b: ^Windows_Backend, w: ^Windows_Window) {
	_ = queue_push(b, Event(Configure{
		window = w.handle,
		logical_w = w.logical_w,
		logical_h = w.logical_h,
		physical_w = w.phys_w,
		physical_h = w.phys_h,
		scale_permille = w.scale_permille,
		state = w.state,
	}))
}

@(private)
emit_scale_changed :: proc "contextless" (b: ^Windows_Backend, w: ^Windows_Window) {
	_ = queue_push(b, Event(Scale_Changed{
		window = w.handle,
		logical_w = w.logical_w,
		logical_h = w.logical_h,
		physical_w = w.phys_w,
		physical_h = w.phys_h,
		scale_permille = w.scale_permille,
	}))
}

// sync_on_size is the WM_SIZE geometry path: refresh the cache
// and emit Configure when the window was never configured, the
// logical size changed, the scale changed, the state changed,
// or the physical size changed. During a DPI change the
// WM_DPICHANGED handler owns emission (Scale_Changed versus
// Configure), so this only refreshes the cache.
@(private)
sync_on_size :: proc "contextless" (b: ^Windows_Backend, w: ^Windows_Window) {
	old_logical_w := w.logical_w
	old_logical_h := w.logical_h
	old_phys_w := w.phys_w
	old_phys_h := w.phys_h
	was_configured := w.configured
	changed := update_geometry_cache(w)
	w.configured = true
	if w.in_dpi_change {
		return
	}
	if !was_configured || changed || w.logical_w != old_logical_w || w.logical_h != old_logical_h || w.phys_w != old_phys_w || w.phys_h != old_phys_h {
		emit_configure(b, w)
	}
}

// wide_copy converts a title to a null-terminated wide string
// in the temp allocator. The caller passes it straight to
// CreateWindowExW/SetWindowTextW, which copy it synchronously.
@(private, require_results)
wide_copy :: proc(title: string) -> (win.LPCWSTR, bool) {
	buf := make([]u16, len(title) + 1, context.temp_allocator)
	if buf == nil {
		return nil, false
	}
	n := utf8_to_utf16(buf, title)
	buf[n] = 0
	return cast(win.LPCWSTR)raw_data(buf), true
}

@(private, require_results)
ensure_class_registered :: proc(b: ^Windows_Backend) -> bool {
	if b.class_registered {
		return true
	}
	inst := win.GetModuleHandleW(nil)
	b.instance = cast(win.HINSTANCE)inst
	class_name := cast(win.LPCWSTR)raw_data(b.class_name[:])
	arrow := cast(win.LPCWSTR)win.MAKEINTRESOURCEW(int(cursor_resource_id(.Default)))
	wc: win.WNDCLASSEXW
	wc.cbSize = win.UINT(size_of(win.WNDCLASSEXW))
	wc.style = win.CS_HREDRAW | win.CS_VREDRAW | win.CS_DBLCLKS
	wc.lpfnWndProc = wnd_proc
	wc.hInstance = b.instance
	wc.hCursor = win.LoadCursorW(nil, arrow)
	if brush := win.GetSysColorBrush(win.COLOR_WINDOW); cast(rawptr)brush != nil {
		wc.hbrBackground = brush
	}
	wc.lpszClassName = class_name
	atom := win.RegisterClassExW(&wc)
	if atom == 0 {
		return false
	}
	b.class_atom = atom
	b.class_registered = true
	return true
}

// platform_init allocates a Platform and its Windows backend,
// sets per-monitor DPI awareness v2 for the process (best
// effort: an app that already set awareness keeps it), and
// creates the manual-reset wake event. No window is created.
@(require_results)
platform_init :: proc(allocator := context.allocator) -> (^Platform, Error) {
	p, perr := new(Platform, allocator)
	if perr != nil {
		return nil, perr
	}
	b, berr := new(Windows_Backend, allocator)
	if berr != nil {
		free(p, allocator)
		return nil, berr
	}
	b.allocator = allocator
	b.owner_thread = win.GetCurrentThreadId()
	b.class_name_len = format_class_name(b.class_name[:], cast(uintptr)cast(rawptr)b)
	_ = win.SetProcessDpiAwarenessContext(win.DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2)
	b.wake_event = win.CreateEventW(nil, true, false, nil)
	p.allocator = allocator
	p.backend = b
	return p, nil
}

// platform_destroy closes every open window, unregisters the
// window class, closes the wake event and frees the Platform
// and backend. Nil is a no-op; callers close windows first.
platform_destroy :: proc(p: ^Platform) {
	if p == nil {
		return
	}
	b := backend_of(p)
	alloc := p.allocator
	if b != nil {
		for i in 0 ..< WIN_MAX_WINDOWS {
			if b.windows[i].occupied {
				close_window_os(b, i)
			}
		}
		if b.class_registered {
			_ = win.UnregisterClassW(cast(win.LPCWSTR)raw_data(b.class_name[:]), b.instance)
			b.class_registered = false
		}
		if handle_is_valid(b.wake_event) {
			_ = win.CloseHandle(b.wake_event)
			b.wake_event = {}
		}
		free(b, alloc)
	}
	free(p, alloc)
}

// close_window_os destroys one window's OS resources and
// resets its slot, keeping the generation for the next open.
@(private)
close_window_os :: proc(b: ^Windows_Backend, idx: int) {
	if b == nil || idx < 0 || idx >= WIN_MAX_WINDOWS {
		return
	}
	w := &b.windows[idx]
	if !w.occupied {
		return
	}
	w.destroying = true
	hwnd := w.hwnd
	if hwnd_is_valid(hwnd) {
		_ = win.RemoveClipboardFormatListener(hwnd)
		_ = win.DestroyWindow(hwnd)
	}
	destroy_dib(w)
	if cast(rawptr)w.mem_dc != nil {
		_ = win.DeleteDC(w.mem_dc)
		w.mem_dc = {}
	}
	gen := w.generation
	handle := w.handle
	w^ = {}
	w.generation = gen
	_ = handle
}

// Create_Params is passed as lpParam to CreateWindowExW so
// WM_NCCREATE (before GWLP_USERDATA is set) can find the slot.
@(private)
Create_Params :: struct {
	backend: ^Windows_Backend,
	idx: int,
}

// window_open registers the class on first use, sizes the
// window rect for the system DPI, and creates the window. The
// first Configure is queued during creation (WM_SIZE) and
// delivered by the next wait_events; present before it reports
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
	b := backend_of(p)
	if b == nil {
		return 0, Platform_Error.Bad_Input
	}
	idx := -1
	for i in 0 ..< WIN_MAX_WINDOWS {
		if !b.windows[i].occupied {
			idx = i
			break
		}
	}
	if idx < 0 {
		return 0, Platform_Error.Os_Failed
	}
	if !ensure_class_registered(b) {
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
	w.min_w = opts.min_w
	w.min_h = opts.min_h
	w.max_w = opts.max_w
	w.max_h = opts.max_h
	w.titlebar = opts.titlebar
	w.fixed = is_fixed_size(opts.min_w, opts.min_h, opts.max_w, opts.max_h)
	w.option_resizable = opts.resizable
	w.resizable = opts.resizable && !w.fixed
	w.cursor_want = .Default
	w.dpi = win.GetDpiForSystem()
	if w.dpi == 0 {
		w.dpi = 96
	}
	w.scale_permille = dpi_to_permille(w.dpi)
	init_w, init_h := clamp_initial_size(logical_w, logical_h, opts.min_w, opts.min_h, opts.max_w, opts.max_h)
	phys_w := logical_to_physical(init_w, w.dpi)
	phys_h := logical_to_physical(init_h, w.dpi)
	style := window_style_for(opts.resizable, w.fixed)
	rect := win.RECT{left = 0, top = 0, right = phys_w, bottom = phys_h}
	_ = win.AdjustWindowRectExForDpi(&rect, win.DWORD(style), false, 0, win.UINT(w.dpi))
	win_w := rect.right - rect.left
	win_h := rect.bottom - rect.top
	if win_w <= 0 || win_h <= 0 {
		win_w = phys_w
		win_h = phys_h
	}
	title_wide, wide_ok := wide_copy(title)
	if !wide_ok {
		w^ = {}
		w.generation = gen
		return 0, Platform_Error.Os_Failed
	}
	w.occupied = true
	params := Create_Params{backend = b, idx = idx}
	class_name := cast(win.LPCWSTR)raw_data(b.class_name[:])
	hwnd := win.CreateWindowExW(0, class_name, title_wide, win.DWORD(style), win.CW_USEDEFAULT, win.CW_USEDEFAULT, win.INT(win_w), win.INT(win_h), nil, nil, b.instance, cast(rawptr)&params)
	if !hwnd_is_valid(hwnd) {
		w^ = {}
		w.generation = gen
		return 0, Platform_Error.Os_Failed
	}
	w.hwnd = hwnd
	win.DragAcceptFiles(hwnd, true)
	_ = win.AddClipboardFormatListener(hwnd)
	if !w.configured {
		_ = update_geometry_cache(w)
		w.configured = true
		emit_configure(b, w)
	}
	b.ready = true
	return w.handle, nil
}

// window_close destroys the window. Zero/stale handles and nil
// Platform are no-ops. The slot generation advances so stale
// handles never match again.
window_close :: proc(p: ^Platform, h: Window_Handle) {
	if p == nil || h == 0 {
		return
	}
	b := backend_of(p)
	idx, ok := window_lookup(b, h)
	if !ok {
		return
	}
	purge_window_events(b, h)
	gen := b.windows[idx].generation + 1
	if gen > 0xFFFF {
		gen = 1
	}
	close_window_os(b, idx)
	b.windows[idx].generation = gen
}

// window_info reports the latest synced logical/physical size,
// scale, maximized/minimized state, custom-titlebar mode and
// keyboard focus.
@(require_results)
window_info :: proc(p: ^Platform, h: Window_Handle) -> (Window_Info, Error) {
	if err := check_window(p, h); err != nil {
		return {}, err
	}
	b, idx, lerr := lookup_window(p, h)
	if lerr != nil {
		return {}, lerr
	}
	w := &b.windows[idx]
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
