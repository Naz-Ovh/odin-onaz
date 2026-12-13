package platform

import win "core:sys/windows"
import "core:unicode/utf8"

// Window procedure: translates Win32 messages into contract
// events queued for the next wait_events batch. Runs only on
// the owner thread (during wait_events pumping and synchronous
// API sends), allocates nothing, and writes event texts into
// the backend scratch arena. Custom titlebars are frameless:
// WM_NCCALCSIZE keeps the client over the whole window and
// WM_NCHITTEST returns caption/resize hits from the drag rect
// and DPI-scaled edge band, so DefWindowProc runs the modal
// move/size loops. Native titlebars keep default handling.

@(private, require_results)
message_time_ms :: proc "contextless" () -> u64 {
	t := GetMessageTime()
	if t != 0 {
		return u64(t)
	}
	return u64(GetTickCount64())
}

@(private, require_results)
key_is_down :: proc "contextless" (vk: win.UINT) -> bool {
	return u16(win.GetKeyState(win.INT(vk))) & 0x8000 != 0
}

@(private, require_results)
modifiers_now :: proc "contextless" () -> Modifiers {
	shift := key_is_down(win.VK_SHIFT)
	ctrl := key_is_down(win.VK_CONTROL)
	alt := key_is_down(win.VK_MENU)
	meta := key_is_down(win.VK_LWIN) || key_is_down(win.VK_RWIN)
	return modifiers_from_keys(shift, ctrl, alt, meta)
}

@(private, require_results)
scratch_rune :: proc "contextless" (b: ^Windows_Backend, r: rune) -> string {
	tmp, n := utf8.encode_rune(r)
	return scratch_copy(b, string(tmp[:n]))
}

@(private, require_results)
window_and_backend :: proc "contextless" (hwnd: win.HWND) -> (b: ^Windows_Backend, w: ^Windows_Window) {
	userdata := win.GetWindowLongPtrW(hwnd, win.GWLP_USERDATA)
	if userdata == 0 {
		return nil, nil
	}
	b = cast(^Windows_Backend)cast(rawptr)uintptr(userdata)
	idx := window_from_hwnd(b, hwnd)
	if idx < 0 {
		return b, nil
	}
	return b, &b.windows[idx]
}

@(private, require_results)
handle_nc_create :: proc "contextless" (hwnd: win.HWND, l_param: win.LPARAM) -> win.LRESULT {
	if l_param == 0 {
		return 0
	}
	cs := cast(^win.CREATESTRUCTW)cast(rawptr)uintptr(l_param)
	params := cast(^Create_Params)cs.lpCreateParams
	if params == nil || params.backend == nil || params.idx < 0 || params.idx >= WIN_MAX_WINDOWS {
		return 0
	}
	b := params.backend
	_ = win.SetWindowLongPtrW(hwnd, win.GWLP_USERDATA, win.LONG_PTR(cast(uintptr)cast(rawptr)b))
	w := &b.windows[params.idx]
	w.hwnd = hwnd
	return 1
}

@(private, require_results)
handle_getminmaxinfo :: proc "contextless" (hwnd: win.HWND, w: ^Windows_Window, l_param: win.LPARAM) -> win.LRESULT {
	result := win.DefWindowProcW(hwnd, win.WM_GETMINMAXINFO, 0, l_param)
	if l_param == 0 {
		return result
	}
	info := cast(^win.MINMAXINFO)cast(rawptr)uintptr(l_param)
	dpi := w.dpi
	if dpi == 0 {
		dpi = win.GetDpiForWindow(hwnd)
	}
	if dpi == 0 {
		dpi = 96
	}
	if w.min_w > 0 {
		info.ptMinTrackSize.x = win.LONG(logical_to_physical(w.min_w, dpi))
	}
	if w.min_h > 0 {
		info.ptMinTrackSize.y = win.LONG(logical_to_physical(w.min_h, dpi))
	}
	if w.max_w > 0 {
		info.ptMaxTrackSize.x = win.LONG(logical_to_physical(w.max_w, dpi))
	}
	if w.max_h > 0 {
		info.ptMaxTrackSize.y = win.LONG(logical_to_physical(w.max_h, dpi))
	}
	if w.titlebar == .Custom {
		frame_x := win.GetSystemMetricsForDpi(win.SM_CXSIZEFRAME, win.UINT(dpi)) + win.GetSystemMetricsForDpi(win.SM_CXPADDEDBORDER, win.UINT(dpi))
		frame_y := win.GetSystemMetricsForDpi(win.SM_CYSIZEFRAME, win.UINT(dpi)) + win.GetSystemMetricsForDpi(win.SM_CXPADDEDBORDER, win.UINT(dpi))
		info.ptMaxPosition.x -= win.LONG(frame_x)
		info.ptMaxPosition.y -= win.LONG(frame_y)
		info.ptMaxSize.x += win.LONG(2 * frame_x)
		info.ptMaxSize.y += win.LONG(2 * frame_y)
	}
	return result
}

@(private, require_results)
handle_nchittest :: proc "contextless" (hwnd: win.HWND, b: ^Windows_Backend, w: ^Windows_Window, l_param: win.LPARAM) -> win.LRESULT {
	_ = b
	pt: win.POINT
	pt.x, pt.y = lparam_xy(u32(l_param))
	if win.ScreenToClient(hwnd, &pt) == false {
		return win.LRESULT(win.HTNOWHERE)
	}
	hit := hit_test_client(pt.x, pt.y, w.phys_w, w.phys_h, w.drag_rect, w.drag_valid, resize_edge_px(w.dpi), w.resizable, .Maximized in w.state)
	return win.LRESULT(hit)
}

@(private)
handle_dpi_changed :: proc "contextless" (hwnd: win.HWND, b: ^Windows_Backend, w: ^Windows_Window, w_param: win.WPARAM, l_param: win.LPARAM) {
	old_logical_w := w.logical_w
	old_logical_h := w.logical_h
	old_scale := w.scale_permille
	was_configured := w.configured
	w.in_dpi_change = true
	if l_param != 0 {
		suggested := cast(^win.RECT)cast(rawptr)uintptr(l_param)
		sw := suggested.right - suggested.left
		sh := suggested.bottom - suggested.top
		if sw > 0 && sh > 0 {
			_ = win.SetWindowPos(hwnd, nil, win.INT(suggested.left), win.INT(suggested.top), win.INT(sw), win.INT(sh), win.SWP_NOZORDER | win.SWP_NOACTIVATE)
		}
	}
	w.in_dpi_change = false
	_ = update_geometry_cache(w)
	w.configured = true
	if !was_configured {
		emit_configure(b, w)
		return
	}
	if w.logical_w == old_logical_w && w.logical_h == old_logical_h {
		if w.scale_permille != old_scale {
			emit_scale_changed(b, w)
		}
		return
	}
	emit_configure(b, w)
}

@(private)
push_button :: proc "contextless" (b: ^Windows_Backend, w: ^Windows_Window, button: Mouse_Button, pressed: bool, x, y: i32, w_param: win.WPARAM) {
	_ = w_param
	_ = queue_push(b, Event(Pointer_Button{
		window = w.handle,
		button = button,
		x = x,
		y = y,
		pressed = pressed,
		mods = modifiers_now(),
		serial = Button_Serial(next_serial(b)),
		time_ms = message_time_ms(),
	}))
}

@(private)
note_button_capture :: proc "contextless" (hwnd: win.HWND, w: ^Windows_Window, pressed: bool, is_dblclk: bool) {
	if pressed {
		if !is_dblclk {
			w.held_count += 1
		}
		if win.GetCapture() != hwnd {
			_ = win.SetCapture(hwnd)
		}
		return
	}
	if w.held_count > 0 {
		w.held_count -= 1
	}
	if w.held_count == 0 {
		_ = win.ReleaseCapture()
	}
}

// handle_client_button covers the LBUTTON/RBUTTON/MBUTTON
// down/up/dblclk family. Dblclk arrives between down and up and
// is delivered as an extra press (with a fresh serial); the
// capture count does not increment for it.
@(private)
handle_client_button :: proc "contextless" (b: ^Windows_Backend, w: ^Windows_Window, button: Mouse_Button, msg: win.UINT, w_param: win.WPARAM, l_param: win.LPARAM) {
	x, y := lparam_xy(u32(l_param))
	pressed := msg == win.WM_LBUTTONDOWN || msg == win.WM_RBUTTONDOWN || msg == win.WM_MBUTTONDOWN || msg == win.WM_LBUTTONDBLCLK || msg == win.WM_RBUTTONDBLCLK || msg == win.WM_MBUTTONDBLCLK
	is_dblclk := msg == win.WM_LBUTTONDBLCLK || msg == win.WM_RBUTTONDBLCLK || msg == win.WM_MBUTTONDBLCLK
	note_button_capture(w.hwnd, w, pressed, is_dblclk)
	push_button(b, w, button, pressed, x, y, w_param)
}

@(private, require_results)
screen_to_client_xy :: proc "contextless" (hwnd: win.HWND, l_param: win.LPARAM) -> (i32, i32) {
	pt: win.POINT
	pt.x, pt.y = lparam_xy(u32(l_param))
	if win.ScreenToClient(hwnd, &pt) == false {
		return pt.x, pt.y
	}
	return pt.x, pt.y
}

@(private)
handle_pointer_move :: proc "contextless" (b: ^Windows_Backend, w: ^Windows_Window, w_param: win.WPARAM, l_param: win.LPARAM) {
	x, y := lparam_xy(u32(l_param))
	inside_now := w.phys_w <= 0 || (x >= 0 && y >= 0 && x < w.phys_w && y < w.phys_h)
	if !w.pointer_inside && inside_now {
		w.pointer_inside = true
		track: win.TRACKMOUSEEVENT
		track.cbSize = win.DWORD(size_of(win.TRACKMOUSEEVENT))
		track.dwFlags = win.TME_LEAVE
		track.hwndTrack = w.hwnd
		_ = win.TrackMouseEvent(&track)
		_ = queue_push(b, Event(Pointer_Enter{
			window = w.handle,
			x = x,
			y = y,
			buttons = held_buttons_from_wparam(u32(w_param)),
			mods = modifiers_now(),
			serial = Enter_Serial(next_serial(b)),
			time_ms = message_time_ms(),
		}))
		return
	}
	_ = queue_push(b, Event(Pointer_Move{
		window = w.handle,
		x = x,
		y = y,
		buttons = held_buttons_from_wparam(u32(w_param)),
		mods = modifiers_now(),
		time_ms = message_time_ms(),
	}))
}

@(private)
handle_wheel :: proc "contextless" (b: ^Windows_Backend, w: ^Windows_Window, w_param: win.WPARAM, l_param: win.LPARAM, horizontal: bool) {
	x, y := screen_to_client_xy(w.hwnd, l_param)
	delta := wheel_delta_from_wparam(u32(w_param))
	if delta == 0 {
		return
	}
	ev := Pointer_Wheel{
		window = w.handle,
		x = x,
		y = y,
		mods = modifiers_now(),
		precise = wheel_is_precise(delta),
		time_ms = message_time_ms(),
	}
	if horizontal {
		ev.dx = delta
	} else {
		ev.dy = delta
	}
	_ = queue_push(b, Event(ev))
}

@(private)
handle_key :: proc "contextless" (b: ^Windows_Backend, w: ^Windows_Window, w_param: win.WPARAM, l_param: win.LPARAM, pressed: bool) {
	repeat := pressed && (u32(l_param) & 0x4000_0000) != 0
	_ = queue_push(b, Event(Key{
		window = w.handle,
		code = key_code_for_vk(u32(w_param)),
		raw = u32(w_param),
		pressed = pressed,
		repeat = repeat,
		mods = modifiers_now(),
		text = "",
		serial = Keyboard_Serial(next_serial(b)),
		time_ms = message_time_ms(),
	}))
}

@(private)
handle_char :: proc "contextless" (b: ^Windows_Backend, w: ^Windows_Window, w_param: win.WPARAM) {
	// While an IME composition is active the IME owns the
	// keystrokes: its result arrives as Ime_Commit, never as
	// WM_CHAR text (mirrors Linux suppression under IME).
	if w.ime_active {
		return
	}
	r, complete := char_feed(&w.char_state, u16(w_param))
	if !complete || !char_is_text_rune(r) {
		return
	}
	text := scratch_rune(b, r)
	if len(text) == 0 {
		return
	}
	_ = queue_push(b, Event(Text_Input{window = w.handle, text = text}))
}

// handle_unichar delivers one WM_UNICHAR code point (full
// rune in wParam, unlike WM_CHAR UTF-16 units) as Text_Input
// outside a composition. The lParam == 0xFFFF (UNICODE_NOCHAR)
// query probe delivers nothing.
@(private)
handle_unichar :: proc "contextless" (b: ^Windows_Backend, w: ^Windows_Window, w_param: win.WPARAM, l_param: win.LPARAM) {
	if l_param == 0xFFFF {
		return
	}
	if w.ime_active {
		return
	}
	r := rune(w_param)
	if !char_is_text_rune(r) {
		return
	}
	text := scratch_rune(b, r)
	if len(text) == 0 {
		return
	}
	_ = queue_push(b, Event(Text_Input{window = w.handle, text = text}))
}

@(private)
handle_paint :: proc "contextless" (hwnd: win.HWND, w: ^Windows_Window) {
	ps: win.PAINTSTRUCT
	hdc := win.BeginPaint(hwnd, &ps)
	if cast(rawptr)hdc == nil {
		return
	}
	if is_dib_ready(w) {
		pw := ps.rcPaint.right - ps.rcPaint.left
		ph := ps.rcPaint.bottom - ps.rcPaint.top
		if pw > 0 && ph > 0 {
			_ = win.BitBlt(hdc, ps.rcPaint.left, ps.rcPaint.top, pw, ph, w.mem_dc, ps.rcPaint.left, ps.rcPaint.top, win.SRCCOPY)
		}
	} else {
		brush := win.GetSysColorBrush(win.COLOR_WINDOW)
		if cast(rawptr)brush != nil {
			_ = win.FillRect(hdc, &ps.rcPaint, brush)
		}
	}
	_ = win.EndPaint(hwnd, &ps)
}

// handle_drop_files converts one WM_DROPFILES batch. Paths are
// capped (16 per drop, 1023 wide units per path); strings land
// in the scratch arena and headers in a ring slot so the event
// survives until the batch is built.
@(private)
handle_drop_files :: proc "contextless" (b: ^Windows_Backend, w: ^Windows_Window, w_param: win.WPARAM, l_param: win.LPARAM) {
	drop := cast(win.HDROP)cast(rawptr)uintptr(w_param)
	pt: win.POINT
	_ = win.DragQueryPoint(drop, &pt)
	_ = l_param
	total := win.DragQueryFileW(drop, 0xFFFF_FFFF, nil, 0)
	collected: [WIN_MAX_DROP_PATHS]string
	count := 0
	for i: win.UINT = 0; i < total && count < WIN_MAX_DROP_PATHS; i += 1 {
		need := win.DragQueryFileW(drop, i, nil, 0)
		if need == 0 {
			continue
		}
		cap_units := win.UINT(len(b.drop_name_buf))
		want := need + 1
		if want > cap_units {
			want = cap_units
		}
		wide_dst := cast(win.LPWSTR)raw_data(b.drop_name_buf[:])
		got := win.DragQueryFileW(drop, i, wide_dst, want)
		n := int(got)
		if n > len(b.drop_name_buf) {
			n = len(b.drop_name_buf)
		}
		collected[count] = scratch_utf16(b, b.drop_name_buf[:n])
		count += 1
	}
	win.DragFinish(drop)
	if count == 0 {
		return
	}
	slot := b.drop_path_head % len(b.drop_path_sets)
	b.drop_path_head += 1
	for i in 0 ..< count {
		b.drop_path_sets[slot][i] = collected[i]
	}
	_ = queue_push(b, Event(File_Drop{window = w.handle, x = pt.x, y = pt.y, paths = b.drop_path_sets[slot][:count]}))
}

wnd_proc :: proc "system" (hwnd: win.HWND, msg: win.UINT, w_param: win.WPARAM, l_param: win.LPARAM) -> win.LRESULT {
	return wnd_proc_dispatch(hwnd, msg, w_param, l_param)
}

@(private, require_results)
wnd_proc_dispatch :: proc "contextless" (hwnd: win.HWND, msg: win.UINT, w_param: win.WPARAM, l_param: win.LPARAM) -> win.LRESULT {
	if msg == win.WM_NCCREATE {
		return handle_nc_create(hwnd, l_param)
	}
	b, w := window_and_backend(hwnd)
	if b == nil || w == nil {
		return win.DefWindowProcW(hwnd, msg, w_param, l_param)
	}
	switch msg {
	case win.WM_ERASEBKGND:
		return 1
	case win.WM_PAINT:
		handle_paint(hwnd, w)
		return 0
	case win.WM_SIZE:
		sync_on_size(b, w)
		return 0
	case win.WM_DPICHANGED:
		handle_dpi_changed(hwnd, b, w, w_param, l_param)
		return 0
	case win.WM_GETMINMAXINFO:
		return handle_getminmaxinfo(hwnd, w, l_param)
	case win.WM_NCCALCSIZE:
		if w.titlebar == .Custom && w_param != 0 {
			return 0
		}
		return win.DefWindowProcW(hwnd, msg, w_param, l_param)
	case win.WM_NCHITTEST:
		if w.titlebar == .Custom {
			return handle_nchittest(hwnd, b, w, l_param)
		}
		return win.DefWindowProcW(hwnd, msg, w_param, l_param)
	case win.WM_SETCURSOR:
		if w.titlebar == .Custom {
			apply_cursor(b, w)
			return 1
		}
		hit := win.GET_NCHITTEST_WPARAM(w_param)
		if hit == win.HTCLIENT {
			apply_cursor(b, w)
			return 1
		}
		return win.DefWindowProcW(hwnd, msg, w_param, l_param)
	case win.WM_MOUSEMOVE:
		handle_pointer_move(b, w, w_param, l_param)
		return 0
	case win.WM_MOUSELEAVE:
		w.pointer_inside = false
		_ = queue_push(b, Event(Pointer_Leave{window = w.handle}))
		return 0
	case win.WM_LBUTTONDOWN, win.WM_LBUTTONDBLCLK, win.WM_LBUTTONUP:
		handle_client_button(b, w, .Left, msg, w_param, l_param)
		return 0
	case win.WM_RBUTTONDOWN, win.WM_RBUTTONDBLCLK, win.WM_RBUTTONUP:
		handle_client_button(b, w, .Right, msg, w_param, l_param)
		return 0
	case win.WM_MBUTTONDOWN, win.WM_MBUTTONDBLCLK, win.WM_MBUTTONUP:
		handle_client_button(b, w, .Middle, msg, w_param, l_param)
		return 0
	case win.WM_XBUTTONDOWN, win.WM_XBUTTONUP:
		x, y := lparam_xy(u32(l_param))
		pressed := msg == win.WM_XBUTTONDOWN
		button: Mouse_Button = .Back
		if win.GET_XBUTTON_WPARAM(w_param) == win.XBUTTON2 {
			button = .Forward
		}
		note_button_capture(hwnd, w, pressed, false)
		push_button(b, w, button, pressed, x, y, w_param)
		return 1
	case win.WM_MOUSEWHEEL:
		handle_wheel(b, w, w_param, l_param, false)
		return 0
	case win.WM_MOUSEHWHEEL:
		handle_wheel(b, w, w_param, l_param, true)
		return 0
	case:
		return wnd_proc_dispatch_rest(hwnd, msg, w_param, l_param)
	}
}

@(private, require_results)
wnd_proc_dispatch_rest :: proc "contextless" (hwnd: win.HWND, msg: win.UINT, w_param: win.WPARAM, l_param: win.LPARAM) -> win.LRESULT {
	b, w := window_and_backend(hwnd)
	if b == nil || w == nil {
		return win.DefWindowProcW(hwnd, msg, w_param, l_param)
	}
	switch msg {
	case win.WM_KEYDOWN, win.WM_SYSKEYDOWN:
		handle_key(b, w, w_param, l_param, true)
		return 0
	case win.WM_KEYUP, win.WM_SYSKEYUP:
		handle_key(b, w, w_param, l_param, false)
		return 0
	case win.WM_CHAR:
		handle_char(b, w, w_param)
		return 0
	case win.WM_UNICHAR:
		handle_unichar(b, w, w_param, l_param)
		return 0
	case win.WM_IME_STARTCOMPOSITION:
		handle_ime_start(b, w)
		return 0
	case win.WM_IME_COMPOSITION:
		handle_ime_composition(b, w, w_param, l_param)
		return 0
	case win.WM_IME_ENDCOMPOSITION:
		handle_ime_end(b, w)
		return 0
	case win.WM_SETFOCUS:
		w.focused = true
		_ = queue_push(b, Event(Focus_Changed{window = w.handle, gained = true}))
		return 0
	case win.WM_KILLFOCUS:
		w.focused = false
		w.char_state.has_pending = false
		w.char_state.pending = 0
		w.ime_active = false
		w.ime_preedit_applied = false
		_ = queue_push(b, Event(Focus_Changed{window = w.handle, gained = false}))
		return 0
	case win.WM_CLOSE:
		if !w.close_delivered {
			w.close_delivered = true
			_ = queue_push(b, Event(Close_Request{window = w.handle}))
		}
		return 0
	case win.WM_DESTROY:
		destroy_dib(w)
		if !w.destroying && !w.close_delivered {
			w.close_delivered = true
			_ = queue_push(b, Event(Close_Request{window = w.handle}))
		}
		return 0
	case win.WM_CAPTURECHANGED:
		w.held_count = 0
		return 0
	case win.WM_ENTERSIZEMOVE:
		return 0
	case win.WM_EXITSIZEMOVE:
		sync_on_size(b, w)
		return 0
	case win.WM_DROPFILES:
		handle_drop_files(b, w, w_param, l_param)
		return 0
	case win.WM_CLIPBOARDUPDATE:
		_ = queue_push(b, Event(Clipboard_Data{window = w.handle}))
		return 0
	case:
		return win.DefWindowProcW(hwnd, msg, w_param, l_param)
	}
}
