package platform

import "onaz:platform/linux/wayland"

// Seat capability management and the backend-owned custom
// titlebar gestures. A left press inside the drag region is
// swallowed by the backend: motion past ~3 physical pixels
// starts the xdg move with the original press serial (from the
// press handler, never a later redraw), a stationary release
// commits a click candidate, and a second press inside the
// double-click window toggles maximize. Edge presses start the
// resize immediately. All gesture state is per window.

@(private, require_results)
request_move_gesture :: proc(b: ^Linux_Backend, w: ^Linux_Window, serial: u32) -> bool {
	if w.toplevel == 0 || b.seat == 0 || serial == 0 {
		return false
	}
	m: wayland.Message
	build_move_message(&m, w.toplevel, b.seat, serial)
	if wayland.send(&b.conn, &m) != nil {
		return false
	}
	return wayland.flush(&b.conn) == nil
}

@(private, require_results)
request_resize_gesture :: proc(b: ^Linux_Backend, w: ^Linux_Window, serial: u32, edges: Resize_Edges) -> bool {
	mask := edges_to_mask(edges)
	if w.toplevel == 0 || b.seat == 0 || serial == 0 || mask == 0 {
		return false
	}
	m: wayland.Message
	build_resize_message(&m, w.toplevel, b.seat, serial, mask)
	if wayland.send(&b.conn, &m) != nil {
		return false
	}
	return wayland.flush(&b.conn) == nil
}

@(private)
update_capabilities :: proc(b: ^Linux_Backend, caps: u32) -> bool {
	b.seat_caps = caps
	if caps & SEAT_CAPABILITY_KEYBOARD != 0 && b.keyboard == 0 {
		id, ok := create_child(b, b.seat, WL_SEAT_REQUEST_GET_KEYBOARD, 0, false)
		if !ok {
			return false
		}
		b.keyboard = id
	} else if caps & SEAT_CAPABILITY_KEYBOARD == 0 && b.keyboard != 0 {
		if b.seat_version >= 3 {
			_ = request_empty(b, b.keyboard, WL_KEYBOARD_REQUEST_RELEASE)
		}
		b.keyboard = 0
		_ = set_repeat(b, false)
		b.repeat_window = -1
		if b.keyboard_focus >= 0 {
			w := &b.windows[b.keyboard_focus]
			had := w.kbd_focused
			w.kbd_focused = false
			b.keyboard_focus = -1
			if had {
				_ = queue_push(b, Event(Focus_Changed{window = w.handle, gained = false}))
			}
		}
	}
	if caps & SEAT_CAPABILITY_POINTER != 0 && b.pointer == 0 {
		id, ok := create_child(b, b.seat, WL_SEAT_REQUEST_GET_POINTER, 0, false)
		if !ok {
			return false
		}
		b.pointer = id
	} else if caps & SEAT_CAPABILITY_POINTER == 0 && b.pointer != 0 {
		destroy_cursor_device(b)
		if b.gesture_swipe != 0 {
			_ = request_empty(b, b.gesture_swipe, wayland.ZWP_POINTER_GESTURE_SWIPE_V1_REQUEST_DESTROY)
			b.gesture_swipe = 0
			b.swipe_active = false
			b.swipe_window = -1
		}
		if b.gesture_pinch != 0 {
			_ = request_empty(b, b.gesture_pinch, wayland.ZWP_POINTER_GESTURE_PINCH_V1_REQUEST_DESTROY)
			b.gesture_pinch = 0
			b.pinch_active = false
			b.pinch_window = -1
		}
		if b.pointer_focus >= 0 {
			w := &b.windows[b.pointer_focus]
			was_inside := w.pointer_inside
			w.enter_serial = 0
			w.drag_pending = false
			w.drag_active = false
			w.drag_serial = 0
			w.gesture_button = 0
			w.has_last_click = false
			w.held_count = 0
			w.pointer_inside = false
			handle := w.handle
			b.pointer_focus = -1
			if was_inside {
				_ = queue_push(b, Event(Pointer_Leave{window = handle}))
			}
		}
		invalidate_cursor_cache(b)
		if b.seat_version >= 3 {
			_ = request_empty(b, b.pointer, WL_POINTER_REQUEST_RELEASE)
		}
		b.pointer = 0
	}
	if caps & SEAT_CAPABILITY_TOUCH != 0 && b.touch == 0 {
		id, ok := create_child(b, b.seat, WL_SEAT_REQUEST_GET_TOUCH, 0, false)
		if !ok {
			return false
		}
		b.touch = id
	} else if caps & SEAT_CAPABILITY_TOUCH == 0 && b.touch != 0 {
		touch_cancel_local(b)
		if b.seat_version >= 3 {
			_ = request_empty(b, b.touch, wayland.WL_TOUCH_REQUEST_RELEASE)
		}
		b.touch = 0
	}
	if !ensure_pointer_gestures(b) {
		return false
	}
	if b.data_manager != 0 && b.data_device == 0 && !ensure_data_device(b) {
		return false
	}
	return true
}

@(private)
drag_press_begin :: proc(w: ^Linux_Window, serial: u32, time_ms: u32) {
	w.drag_pending = true
	w.drag_active = false
	w.drag_serial = serial
	w.drag_press_x = w.pointer_x
	w.drag_press_y = w.pointer_y
	w.drag_press_time = time_ms
	w.gesture_button = BUTTON_LEFT
}

@(private, require_results)
drag_should_start :: proc(w: ^Linux_Window) -> bool {
	if !w.drag_pending {
		return false
	}
	return drag_threshold_passed(w.pointer_x - w.drag_press_x, w.pointer_y - w.drag_press_y)
}

// drag_release ends a pending/active titlebar drag. A stationary
// press commits as a click candidate for double-click; an
// activated drag clears it. True when a drag was in progress.
@(private, require_results)
drag_release :: proc(w: ^Linux_Window) -> bool {
	was_pending := w.drag_pending
	was_active := w.drag_active
	if was_pending {
		w.has_last_click = true
		w.last_click_time = w.drag_press_time
		w.last_click_x = w.drag_press_x
		w.last_click_y = w.drag_press_y
	}
	if was_active {
		w.has_last_click = false
	}
	w.drag_pending = false
	w.drag_active = false
	w.drag_serial = 0
	return was_pending || was_active
}

// drag_on_motion consumes pending/active drag motion so it never
// queues as Pointer_Move. Past the threshold it applies the
// desktop's cursor policy, then requests the move with the
// original press serial.
@(private, require_results)
drag_on_motion :: proc(b: ^Linux_Backend, w: ^Linux_Window) -> (handled: bool, ok: bool) {
	if w.drag_active {
		return true, true
	}
	if !w.drag_pending {
		return false, true
	}
	if !drag_should_start(w) {
		return true, true
	}
	w.drag_active = true
	w.drag_pending = false
	w.has_last_click = false
	if !apply_effective_cursor(b, w) {
		return true, false
	}
	return true, request_move_gesture(b, w, w.drag_serial)
}
