package platform

import "onaz:platform/linux/wayland"

// Window operations of the Linux backend: present, frame request,
// title/size setters, minimize/maximize, cursor, drag region, IME
// area, move/resize gestures and (in clipboard_linux.odin)
// the wl_data_device clipboard and drag-and-drop.
// window_present copies the caller-owned premultiplied ARGB
// buffer into a free shm pool buffer and commits it (full damage
// when damage is nil/empty, else one clipped damage_buffer per
// rect). The buffer size must equal the physical size from the
// latest Configure. It blocks only while no pool buffer is free,
// pumping release events (which queue for the next wait_events).
@(require_results)
window_present :: proc(p: ^Platform, h: Window_Handle, buf: Pixel_Buffer, damage: []Rect) -> Error {
	if err := check_window(p, h); err != nil {
		return err
	}
	if err := check_pixel_buffer(buf); err != nil {
		return err
	}
	b, idx, lerr := lookup_window(p, h)
	if lerr != nil {
		return lerr
	}
	return present_pixels(b, idx, buf, damage)
}

// window_request_frame asks for one Frame delivery, paced by the
// wl_surface frame callback created at the next present.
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

// window_set_title sends xdg_toplevel.set_title and flushes.
@(require_results)
window_set_title :: proc(p: ^Platform, h: Window_Handle, title: string) -> Error {
	if err := check_window(p, h); err != nil {
		return err
	}
	b, idx, lerr := lookup_window(p, h)
	if lerr != nil {
		return lerr
	}
	w := &b.windows[idx]
	if w.toplevel == 0 {
		return Platform_Error.Os_Failed
	}
	m: wayland.Message
	wayland.message_begin(&m, w.toplevel, XDG_TOPLEVEL_REQUEST_SET_TITLE)
	wayland.put_string(&m, title)
	if send_toplevel_message(b, &m) != true {
		return Platform_Error.Os_Failed
	}
	return nil
}

// window_set_size cannot be honoured on Wayland: xdg-shell has no
// request to set a toplevel size (the compositor alone decides;
// the initial size is the window_open logical size). Linux
// returns Unsupported after validation, so callers can fall back
// to opening at the wanted size. The result would otherwise
// arrive back as Configure.
@(require_results)
window_set_size :: proc(p: ^Platform, h: Window_Handle, logical_w, logical_h: i32) -> Error {
	if err := check_window(p, h); err != nil {
		return err
	}
	if err := check_logical_size(logical_w, logical_h); err != nil {
		return err
	}
	_, _, lerr := lookup_window(p, h)
	if lerr != nil {
		return lerr
	}
	return Platform_Error.Unsupported
}

// window_set_min_size sends xdg_toplevel.set_min_size (a 0 axis
// clears that minimum) and flushes.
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
	refresh_fixed(w)
	if w.toplevel != 0 && request_pair(b, w.toplevel, XDG_TOPLEVEL_REQUEST_SET_MIN_SIZE, min_w, min_h) && wayland.flush(&b.conn) == nil {
		return nil
	}
	return Platform_Error.Os_Failed
}

// window_set_max_size sends xdg_toplevel.set_max_size (a 0 axis
// clears that maximum) and flushes.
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
	refresh_fixed(w)
	if w.toplevel != 0 && request_pair(b, w.toplevel, XDG_TOPLEVEL_REQUEST_SET_MAX_SIZE, max_w, max_h) && wayland.flush(&b.conn) == nil {
		return nil
	}
	return Platform_Error.Os_Failed
}

// window_minimize sends xdg_toplevel.set_minimized and flushes.
@(require_results)
window_minimize :: proc(p: ^Platform, h: Window_Handle) -> Error {
	if err := check_window(p, h); err != nil {
		return err
	}
	b, idx, lerr := lookup_window(p, h)
	if lerr != nil {
		return lerr
	}
	if !send_minimize(b, &b.windows[idx]) {
		return Platform_Error.Os_Failed
	}
	return nil
}

// window_toggle_maximize flips the maximized state from the
// latest Configure. A fixed-size window (min == max on both
// axes) declines with Unsupported and sends nothing.
@(require_results)
window_toggle_maximize :: proc(p: ^Platform, h: Window_Handle) -> Error {
	if err := check_window(p, h); err != nil {
		return err
	}
	b, idx, lerr := lookup_window(p, h)
	if lerr != nil {
		return lerr
	}
	if !send_toggle_maximize(b, &b.windows[idx]) {
		return Platform_Error.Unsupported
	}
	return nil
}

// window_fullscreen asks the compositor to fullscreen the
// window on its current output, or unset fullscreen. The
// result arrives back as Configure carrying the new size and
// the Fullscreen state bit. Popups have no toplevel to
// fullscreen and report Unsupported.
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
	if w.toplevel == 0 {
		return Platform_Error.Unsupported
	}
	if !send_fullscreen(b, w, on) {
		return Platform_Error.Os_Failed
	}
	return nil
}

// window_set_cursor records the wanted cursor kind for the
// window and applies it now when the pointer is inside it
// (native cursor-shape where offered, drawn shm fallback
// otherwise; edge/grabbing overrides win in custom mode).
@(require_results)
window_set_cursor :: proc(p: ^Platform, h: Window_Handle, kind: Cursor_Kind) -> Error {
	if err := check_window(p, h); err != nil {
		return err
	}
	b, idx, lerr := lookup_window(p, h)
	if lerr != nil {
		return lerr
	}
	b.windows[idx].cursor_want = kind
	if b.pointer_focus == idx {
		if !apply_effective_cursor(b, &b.windows[idx]) {
			return Platform_Error.Os_Failed
		}
	}
	return nil
}

// window_set_drag_region sets the custom-titlebar drag rectangle
// in physical pixels. An empty rect disables the region. Presses
// inside it start the backend-owned titlebar drag (threshold
// then xdg move); see input_linux.odin.
@(require_results)
window_set_drag_region :: proc(p: ^Platform, h: Window_Handle, rect: Rect) -> Error {
	if err := check_window(p, h); err != nil {
		return err
	}
	if err := check_rect(rect); err != nil {
		return err
	}
	_, idx, lerr := lookup_window(p, h)
	if lerr != nil {
		return lerr
	}
	b := backend_of(p)
	b.windows[idx].drag_rect = rect
	return nil
}

// window_set_ime_area records the physical-pixel IME caret area
// and, when IME is active on the window, stages it as the
// text-input cursor rectangle and commits (see ime_linux.odin).
@(require_results)
window_set_ime_area :: proc(p: ^Platform, h: Window_Handle, rect: Rect) -> Error {
	if err := check_window(p, h); err != nil {
		return err
	}
	if err := check_rect(rect); err != nil {
		return err
	}
	_, idx, lerr := lookup_window(p, h)
	if lerr != nil {
		return lerr
	}
	b := backend_of(p)
	b.windows[idx].ime_rect = rect
	if b.windows[idx].ime_active {
		if !ime_send_cursor_rectangle(b, idx) || !ime_send_commit(b) || wayland.flush(&b.conn) != nil {
			return Platform_Error.Os_Failed
		}
	}
	return nil
}

// window_start_move sends xdg_toplevel.move with the press
// serial (seat object + serial) and flushes. The backend title
// drag uses the same request internally from the press handler.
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
	if !request_move_gesture(b, &b.windows[idx], u32(serial)) {
		return Platform_Error.Os_Failed
	}
	return nil
}

// window_start_resize sends xdg_toplevel.resize with the press
// serial and the edge set, and flushes.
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
	if !request_resize_gesture(b, &b.windows[idx], u32(serial), edges) {
		return Platform_Error.Os_Failed
	}
	return nil
}

// clipboard_get / clipboard_set live in clipboard_linux.odin
// (wl_data_device, task A3).

