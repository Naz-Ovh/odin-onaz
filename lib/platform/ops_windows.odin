package platform

import win "core:sys/windows"

// Window operations: frame request, title/size/limits, minimize
// and maximize, cursor, drag region, IME area, move/resize modal
// gestures and the CF_UNICODETEXT clipboard. Validation order
// mirrors the Linux backend: shared checks first, then handle
// lookup, then the OS call.

// window_request_frame asks for one Frame delivery at the next
// wait_events (deliverable immediately once configured; Win32
// has no compositor frame callback to pace against).
@(require_results)
window_request_frame :: proc(p: ^Platform, h: Window_Handle) -> Error {
	if err := check_window(p, h); err != nil {
		return err
	}
	b, idx, lerr := lookup_window(p, h)
	if lerr != nil {
		return lerr
	}
	b.windows[idx].frame_wanted = true
	return nil
}

// window_set_title sets the window text with SetWindowTextW.
@(require_results)
window_set_title :: proc(p: ^Platform, h: Window_Handle, title: string) -> Error {
	if err := check_window(p, h); err != nil {
		return err
	}
	b, idx, lerr := lookup_window(p, h)
	if lerr != nil {
		return lerr
	}
	wide, ok := wide_copy(title)
	if !ok {
		return Platform_Error.Os_Failed
	}
	if win.SetWindowTextW(b.windows[idx].hwnd, wide) == false {
		return Platform_Error.Os_Failed
	}
	return nil
}

// window_set_size resizes the window (supported on Windows,
// unlike xdg-shell). The logical size is scaled by the window
// DPI, the frame is added with AdjustWindowRectExForDpi, and
// the result arrives back as Configure through WM_SIZE.
@(require_results)
window_set_size :: proc(p: ^Platform, h: Window_Handle, logical_w, logical_h: i32) -> Error {
	if err := check_window(p, h); err != nil {
		return err
	}
	if err := check_logical_size(logical_w, logical_h); err != nil {
		return err
	}
	b, idx, lerr := lookup_window(p, h)
	if lerr != nil {
		return lerr
	}
	w := &b.windows[idx]
	dpi := w.dpi
	if dpi == 0 {
		dpi = win.GetDpiForWindow(w.hwnd)
	}
	if dpi == 0 {
		dpi = 96
	}
	phys_w := logical_to_physical(logical_w, dpi)
	phys_h := logical_to_physical(logical_h, dpi)
	style := win.GetWindowLongPtrW(w.hwnd, win.GWL_STYLE)
	rect := win.RECT{left = 0, top = 0, right = win.LONG(phys_w), bottom = win.LONG(phys_h)}
	_ = win.AdjustWindowRectExForDpi(&rect, win.DWORD(style), false, 0, win.UINT(dpi))
	new_w := rect.right - rect.left
	new_h := rect.bottom - rect.top
	if new_w <= 0 || new_h <= 0 {
		return Platform_Error.Os_Failed
	}
	if win.SetWindowPos(w.hwnd, nil, 0, 0, win.INT(new_w), win.INT(new_h), win.SWP_NOMOVE | win.SWP_NOZORDER | win.SWP_NOACTIVATE) == false {
		return Platform_Error.Os_Failed
	}
	return nil
}

@(private)
apply_size_limits :: proc(b: ^Windows_Backend, w: ^Windows_Window) -> Error {
	w.fixed = is_fixed_size(w.min_w, w.min_h, w.max_w, w.max_h)
	w.resizable = w.option_resizable && !w.fixed
	if win.SetWindowPos(w.hwnd, nil, 0, 0, 0, 0, win.SWP_NOSIZE | win.SWP_NOMOVE | win.SWP_NOZORDER | win.SWP_FRAMECHANGED) == false {
		return Platform_Error.Os_Failed
	}
	return nil
}

// window_set_min_size records a logical-pixel minimum (0 clears
// the axis) and refreshes the frame so WM_GETMINMAXINFO picks
// it up on the next resize.
@(require_results)
window_set_min_size :: proc(p: ^Platform, h: Window_Handle, min_w, min_h: i32) -> Error {
	if err := check_window(p, h); err != nil {
		return err
	}
	if err := check_size_limit(min_w, min_h); err != nil {
		return err
	}
	b, idx, lerr := lookup_window(p, h)
	if lerr != nil {
		return lerr
	}
	w := &b.windows[idx]
	w.min_w = min_w
	w.min_h = min_h
	return apply_size_limits(b, w)
}

// window_set_max_size records a logical-pixel maximum (0 clears
// the axis); see window_set_min_size.
@(require_results)
window_set_max_size :: proc(p: ^Platform, h: Window_Handle, max_w, max_h: i32) -> Error {
	if err := check_window(p, h); err != nil {
		return err
	}
	if err := check_size_limit(max_w, max_h); err != nil {
		return err
	}
	b, idx, lerr := lookup_window(p, h)
	if lerr != nil {
		return lerr
	}
	w := &b.windows[idx]
	w.max_w = max_w
	w.max_h = max_h
	return apply_size_limits(b, w)
}

// window_minimize minimizes the window.
@(require_results)
window_minimize :: proc(p: ^Platform, h: Window_Handle) -> Error {
	if err := check_window(p, h); err != nil {
		return err
	}
	b, idx, lerr := lookup_window(p, h)
	if lerr != nil {
		return lerr
	}
	_ = win.ShowWindow(b.windows[idx].hwnd, win.SW_MINIMIZE)
	return nil
}

// window_toggle_maximize flips maximized state. A fixed-size
// window (min == max on both axes) declines with Unsupported,
// mirroring Linux.
@(require_results)
window_toggle_maximize :: proc(p: ^Platform, h: Window_Handle) -> Error {
	if err := check_window(p, h); err != nil {
		return err
	}
	b, idx, lerr := lookup_window(p, h)
	if lerr != nil {
		return lerr
	}
	w := &b.windows[idx]
	if w.fixed {
		return Platform_Error.Unsupported
	}
	if win.IsZoomed(w.hwnd) != false {
		_ = win.ShowWindow(w.hwnd, win.SW_RESTORE)
	} else {
		_ = win.ShowWindow(w.hwnd, win.SW_MAXIMIZE)
	}
	return nil
}

// window_set_cursor records the wanted kind and applies it now
// when the pointer is inside (edge overrides win in custom
// mode; WM_SETCURSOR reapplies on every move).
@(require_results)
window_set_cursor :: proc(p: ^Platform, h: Window_Handle, kind: Cursor_Kind) -> Error {
	if err := check_window(p, h); err != nil {
		return err
	}
	b, idx, lerr := lookup_window(p, h)
	if lerr != nil {
		return lerr
	}
	w := &b.windows[idx]
	w.cursor_want = kind
	if w.pointer_inside {
		apply_cursor(b, w)
	}
	return nil
}

// window_set_drag_region sets the custom-titlebar drag
// rectangle in physical pixels. An empty rect disables it.
// WM_NCHITTEST turns presses inside into caption drags.
@(require_results)
window_set_drag_region :: proc(p: ^Platform, h: Window_Handle, rect: Rect) -> Error {
	if err := check_window(p, h); err != nil {
		return err
	}
	if err := check_rect(rect); err != nil {
		return err
	}
	b, idx, lerr := lookup_window(p, h)
	if lerr != nil {
		return lerr
	}
	w := &b.windows[idx]
	w.drag_rect = rect
	w.drag_valid = rect.w > 0 && rect.h > 0
	return nil
}

// window_set_fullscreen makes the window borderless and
// monitor-sized (on), or restores the saved frame rect and
// style (off). The placement is saved on the way in; WM_SIZE
// delivers the new geometry as Configure with the Fullscreen
// state bit set while fullscreen. Already in the wanted state
// is a no-op success.
@(require_results)
window_set_fullscreen :: proc(p: ^Platform, h: Window_Handle, on: bool) -> Error {
	if err := check_window(p, h); err != nil {
		return err
	}
	b, idx, lerr := lookup_window(p, h)
	if lerr != nil {
		return lerr
	}
	w := &b.windows[idx]
	if !hwnd_is_valid(w.hwnd) {
		return Platform_Error.Os_Failed
	}
	if on {
		if w.fullscreen {
			return nil
		}
		mon := win.MonitorFromWindow(w.hwnd, .MONITOR_DEFAULTTONEAREST)
		if cast(rawptr)mon == nil {
			return Platform_Error.Os_Failed
		}
		mi: win.MONITORINFO
		mi.cbSize = win.DWORD(size_of(win.MONITORINFO))
		if win.GetMonitorInfoW(mon, &mi) == false {
			return Platform_Error.Os_Failed
		}
		_ = win.GetWindowRect(w.hwnd, &w.fs_saved_rect)
		w.fs_saved_style = win.GetWindowLongPtrW(w.hwnd, win.GWL_STYLE)
		_ = win.SetWindowLongPtrW(w.hwnd, win.GWL_STYLE, win.LONG_PTR(win.WS_POPUP) | win.LONG_PTR(win.WS_VISIBLE))
		rc := mi.rcMonitor
		wdt := rc.right - rc.left
		hgt := rc.bottom - rc.top
		flags := win.UINT(win.SWP_FRAMECHANGED | win.SWP_NOOWNERZORDER | win.SWP_SHOWWINDOW)
		if win.SetWindowPos(w.hwnd, {}, win.INT(rc.left), win.INT(rc.top), win.INT(wdt), win.INT(hgt), flags) == false {
			_ = win.SetWindowLongPtrW(w.hwnd, win.GWL_STYLE, w.fs_saved_style)
			return Platform_Error.Os_Failed
		}
		w.fullscreen = true
		return nil
	}
	if !w.fullscreen {
		return nil
	}
	_ = win.SetWindowLongPtrW(w.hwnd, win.GWL_STYLE, w.fs_saved_style)
	rc := w.fs_saved_rect
	wdt := rc.right - rc.left
	hgt := rc.bottom - rc.top
	if wdt <= 0 || hgt <= 0 {
		wdt = w.phys_w
		hgt = w.phys_h
		rc.left = 0
		rc.top = 0
	}
	flags := win.UINT(win.SWP_FRAMECHANGED | win.SWP_NOOWNERZORDER | win.SWP_SHOWWINDOW)
	if win.SetWindowPos(w.hwnd, {}, win.INT(rc.left), win.INT(rc.top), win.INT(wdt), win.INT(hgt), flags) == false {
		return Platform_Error.Os_Failed
	}
	w.fullscreen = false
	return nil
}

// window_set_text_input records whether the window wants
// IMM32 IME while it holds text focus, mirroring Linux
// (ime_linux.odin): enabling positions the composition and
// candidate windows at the caret rect (window_set_ime_area)
// so the first candidate list anchors correctly; the
// composition itself starts at the next
// WM_IME_STARTCOMPOSITION. Disabling clears the want and any
// applied preedit tracking; an in-flight composition still
// finishes through its normal commit/end path. While IME is
// active, typed text for this window arrives as
// Ime_Preedit/Ime_Commit instead of Text_Input.
@(require_results)
window_set_text_input :: proc(p: ^Platform, h: Window_Handle, enabled: bool) -> Error {
	if err := check_window(p, h); err != nil {
		return err
	}
	b, idx, lerr := lookup_window(p, h)
	if lerr != nil {
		return lerr
	}
	w := &b.windows[idx]
	w.want_text_input = enabled
	if enabled {
		_ = ime_ensure_positioned(w)
		return nil
	}
	w.ime_preedit_applied = false
	return nil
}

// window_set_ime_area records the physical-pixel IME caret
// area (the text-input rectangle). While a composition is
// active the new rect is applied to the IMM context at once
// (ImmSetCompositionWindow/ImmSetCandidateWindow) so the
// candidate list follows the caret mid-composition; outside
// a composition it takes effect at the next
// WM_IME_STARTCOMPOSITION / WM_IME_COMPOSITION.
@(require_results)
window_set_ime_area :: proc(p: ^Platform, h: Window_Handle, rect: Rect) -> Error {
	if err := check_window(p, h); err != nil {
		return err
	}
	if err := check_rect(rect); err != nil {
		return err
	}
	b, idx, lerr := lookup_window(p, h)
	if lerr != nil {
		return lerr
	}
	w := &b.windows[idx]
	w.ime_rect = rect
	if w.ime_active {
		_ = ime_ensure_positioned(w)
	}
	return nil
}

// window_start_move enters the modal move loop. The serial is
// validated (nonzero press serial) as on Linux; Win32 starts
// the loop from the current mouse state, so this must be
// called on the owner thread while the press is still held.
// Messages dispatched during the loop queue for the next batch.
@(require_results)
window_start_move :: proc(p: ^Platform, h: Window_Handle, serial: Button_Serial) -> Error {
	if err := check_window(p, h); err != nil {
		return err
	}
	if serial == 0 {
		return Platform_Error.Bad_Input
	}
	b, idx, lerr := lookup_window(p, h)
	if lerr != nil {
		return lerr
	}
	w := &b.windows[idx]
	_ = win.ReleaseCapture()
	w.held_count = 0
	_ = win.SendMessageW(w.hwnd, win.WM_NCLBUTTONDOWN, win.WPARAM(win.HTCAPTION), 0)
	return nil
}

// window_start_resize enters the modal sizing loop for the
// edge set, the direct analogue of the WM_NCHITTEST edge hits.
@(require_results)
window_start_resize :: proc(p: ^Platform, h: Window_Handle, serial: Button_Serial, edges: Resize_Edges) -> Error {
	if err := check_window(p, h); err != nil {
		return err
	}
	if serial == 0 || card(edges) == 0 {
		return Platform_Error.Bad_Input
	}
	b, idx, lerr := lookup_window(p, h)
	if lerr != nil {
		return lerr
	}
	w := &b.windows[idx]
	pt: win.POINT
	_ = win.GetCursorPos(&pt)
	_ = win.ReleaseCapture()
	w.held_count = 0
	hit := edges_to_hit_code(edges)
	_ = win.SendMessageW(w.hwnd, win.WM_NCLBUTTONDOWN, win.WPARAM(hit), win.MAKELPARAM(int(pt.x), int(pt.y)))
	return nil
}

// clipboard_get copies at most len(buf) bytes of CF_UNICODETEXT
// as contract UTF-8 (whole runes only): CRLF and lone CR become
// LF (clipboard_utf16_to_utf8, ime_convert.odin). No text on
// the clipboard is (0, nil).
@(require_results)
clipboard_get :: proc(p: ^Platform, h: Window_Handle, buf: []u8) -> (int, Error) {
	if err := check_window(p, h); err != nil {
		return 0, err
	}
	if len(buf) == 0 {
		return 0, Platform_Error.Bad_Input
	}
	b, idx, lerr := lookup_window(p, h)
	if lerr != nil {
		return 0, lerr
	}
	hwnd := b.windows[idx].hwnd
	if win.OpenClipboard(hwnd) == false {
		return 0, Platform_Error.Os_Failed
	}
	defer win.CloseClipboard()
	if win.IsClipboardFormatAvailable(win.CF_UNICODETEXT) == false {
		return 0, nil
	}
	data := win.GetClipboardData(win.CF_UNICODETEXT)
	if cast(rawptr)data == nil {
		return 0, nil
	}
	hmem := cast(win.HGLOBAL)data
	locked := win.GlobalLock(hmem)
	if locked == nil {
		return 0, Platform_Error.Os_Failed
	}
	size := win.GlobalSize(hmem)
	units := int(size) / 2
	all := cast([^]u16)locked
	count := 0
	for count < units && all[count] != 0 {
		count += 1
	}
	n := clipboard_utf16_to_utf8(buf, all[:count])
	_ = win.GlobalUnlock(hmem)
	return n, nil
}

// clipboard_set replaces the clipboard with CF_UNICODETEXT:
// contract LF becomes CRLF (utf8_to_utf16_crlf,
// ime_convert.odin; an existing CRLF is not doubled), capped
// at 1 MiB of UTF-16 like the Linux backend. Ownership of the
// global block passes to the OS on success; on failure it is
// freed here.
@(require_results)
clipboard_set :: proc(p: ^Platform, h: Window_Handle, text: string) -> Error {
	if err := check_window(p, h); err != nil {
		return err
	}
	if len(text) > 1024 * 1024 {
		return Platform_Error.Bad_Input
	}
	b, idx, lerr := lookup_window(p, h)
	if lerr != nil {
		return lerr
	}
	n := utf8_clipboard_utf16_len(text)
	tmp := make([]u16, n + 1, context.temp_allocator)
	if tmp == nil {
		return Platform_Error.Os_Failed
	}
	m := utf8_to_utf16_crlf(tmp, text)
	tmp[m] = 0
	n = m
	hmem_raw := win.GlobalAlloc(win.GMEM_MOVEABLE, win.SIZE_T((n + 1) * 2))
	if hmem_raw == nil {
		return Platform_Error.Os_Failed
	}
	hmem := cast(win.HGLOBAL)hmem_raw
	locked := win.GlobalLock(hmem)
	if locked == nil {
		_ = win.GlobalFree(hmem_raw)
		return Platform_Error.Os_Failed
	}
	dst := cast([^]u16)locked
	copy(dst[:n + 1], tmp[:n + 1])
	_ = win.GlobalUnlock(hmem)
	hwnd := b.windows[idx].hwnd
	if win.OpenClipboard(hwnd) == false {
		_ = win.GlobalFree(hmem_raw)
		return Platform_Error.Os_Failed
	}
	_ = win.EmptyClipboard()
	handle := cast(win.HANDLE)hmem_raw
	given := win.SetClipboardData(win.CF_UNICODETEXT, handle)
	_ = win.CloseClipboard()
	if cast(rawptr)given == nil {
		_ = win.GlobalFree(hmem_raw)
		return Platform_Error.Os_Failed
	}
	return nil
}

// window_open_popup is not implemented on Windows yet: it
// validates the parent handle and options, looks the parent
// up, then returns Unsupported (the Linux xdg_popup backend
// is the reference implementation for the contract).
@(require_results)
window_open_popup :: proc(p: ^Platform, parent: Window_Handle, logical_w, logical_h: i32, opts: Popup_Options, allocator := context.allocator) -> (Window_Handle, Error) {
	_ = allocator
	if err := check_window(p, parent); err != nil {
		return 0, err
	}
	if err := check_logical_size(logical_w, logical_h); err != nil {
		return 0, err
	}
	if err := check_popup_options(opts); err != nil {
		return 0, err
	}
	if _, _, lerr := lookup_window(p, parent); lerr != nil {
		return 0, lerr
	}
	return 0, Platform_Error.Unsupported
}
