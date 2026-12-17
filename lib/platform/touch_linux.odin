package platform

import "onaz:platform/linux/wayland"
import "onaz:platform/linux/xkb"

// Touch and pointer gestures (A7): wl_touch events are mapped to
// pointer events for the primary touch point so a UI works on a
// touch screen with no touch-specific contract: down emits
// Pointer_Move (position) then a pressed Pointer_Button{Left}
// carrying the down serial, motion emits Pointer_Move with Left
// held, up emits the released Pointer_Button{Left}, and cancel
// emits the same release (finalizing the point) with the down
// serial. Secondary touch points are ignored entirely. Frame
// events are no-ops: events are already queued as they arrive and
// tail moves coalesce like pointer motion; shape/orientation are
// parsed and ignored (the contract has no use for them).
//
// A primary touch follows the same custom-titlebar gestures as a
// mouse press: an edge touch starts the resize at once and a
// touch in the drag region is swallowed until motion past the
// threshold starts the xdg move (a stationary release commits a
// click candidate, a second touch toggles maximize). Gesture
// touches emit no Pointer_Button, mirroring the mouse path.
//
// Pointer gestures (zwp_pointer_gestures_v1): swipe updates map
// to precise Pointer_Wheel events (fixed surface-local deltas
// converted to physical pixels) for the begin surface; pinch
// updates are parsed and ignored (the contract has no zoom or
// rotation event, and mapping pinch motion to wheel would be
// wrong); hold gestures are never created.

@(private)
touch_clear :: proc(b: ^Linux_Backend) {
	b.touch_active = false
	b.touch_gesture = false
	b.touch_window = -1
	b.touch_id = 0
	b.touch_serial = 0
}

// touch_cancel_local forgets the primary point without emitting
// (the touch device went away with the seat capability).
@(private)
touch_cancel_local :: proc(b: ^Linux_Backend) {
	touch_clear(b)
}

@(private, require_results)
touch_down_event :: proc(b: ^Linux_Backend, ev: ^wayland.Event) -> bool {
	serial, ok1 := arg_uint(ev)
	time_ms, ok2 := arg_uint(ev)
	surface_obj, ok3 := arg_object(ev)
	id, ok4 := arg_int(ev)
	x, ok5 := arg_int(ev)
	y, ok6 := arg_int(ev)
	if !ok1 || !ok2 || !ok3 || !ok4 || !ok5 || !ok6 {
		return false
	}
	if b.touch_active {
		return true
	}
	idx := window_idx_for_surface(b, surface_obj)
	if idx < 0 {
		return true
	}
	w := &b.windows[idx]
	b.touch_active = true
	b.touch_id = id
	b.touch_window = idx
	b.touch_serial = serial
	b.touch_gesture = false
	if serial != 0 {
		b.last_serial = serial
	}
	w.pointer_x = pixel_for_fixed(x, w.scale)
	w.pointer_y = pixel_for_fixed(y, w.scale)
	w.pointer_inside = true
	b.pointer_focus = idx
	mods := platform_modifiers_for(xkb.modifiers(&b.xkb))
	if serial != 0 && window_custom_titlebar(w) {
		cw, ch := canvas_size(w)
		edges: Resize_Edges
		if w.resizable {
			edges = resize_edges_for_point(w.pointer_x, w.pointer_y, cw, ch, w.maximized)
		}
		if card(edges) > 0 {
			w.gesture_button = BUTTON_LEFT
			b.touch_gesture = true
			return request_resize_gesture(b, w, serial, edges)
		}
		if point_in_rect(w.drag_rect, w.pointer_x, w.pointer_y) {
			if w.resizable && double_click_at(w, time_ms, w.pointer_x, w.pointer_y) {
				w.has_last_click = false
				if !send_toggle_maximize(b, w) {
					return false
				}
				w.gesture_button = BUTTON_LEFT
				b.touch_gesture = true
				return true
			}
			drag_press_begin(w, serial, time_ms)
			if !apply_effective_cursor(b, w) {
				return false
			}
			b.touch_gesture = true
			return true
		}
		w.has_last_click = false
	}
	note_button_held(w, BUTTON_LEFT, true)
	_ = queue_push_move(b, Pointer_Move{
		window = w.handle, x = w.pointer_x, y = w.pointer_y,
		buttons = buttons_mask(w), mods = mods, time_ms = u64(time_ms),
	})
	return push_pointer_button(b, w, .Left, true, mods, serial, time_ms)
}

@(private, require_results)
touch_release_primary :: proc(b: ^Linux_Backend, serial: u32, time_ms: u32) -> bool {
	idx := b.touch_window
	if idx < 0 || idx >= MAX_WINDOWS || !b.windows[idx].occupied {
		touch_clear(b)
		return true
	}
	w := &b.windows[idx]
	mods := platform_modifiers_for(xkb.modifiers(&b.xkb))
	if b.touch_gesture || w.gesture_button == BUTTON_LEFT {
		_ = drag_release(w)
		w.gesture_button = 0
		touch_clear(b)
		return apply_effective_cursor(b, w)
	}
	note_button_held(w, BUTTON_LEFT, false)
	touch_clear(b)
	return push_pointer_button(b, w, .Left, false, mods, serial, time_ms)
}

@(private, require_results)
touch_event :: proc(b: ^Linux_Backend, ev: ^wayland.Event) -> bool {
	switch ev.opcode {
	case wayland.WL_TOUCH_EVENT_DOWN:
		return touch_down_event(b, ev)
	case wayland.WL_TOUCH_EVENT_MOTION:
		time_ms, ok1 := arg_uint(ev)
		id, ok2 := arg_int(ev)
		x, ok3 := arg_int(ev)
		y, ok4 := arg_int(ev)
		if !ok1 || !ok2 || !ok3 || !ok4 {
			return false
		}
		if !b.touch_active || id != b.touch_id {
			return true
		}
		idx := b.touch_window
		if idx < 0 || idx >= MAX_WINDOWS || !b.windows[idx].occupied {
			return true
		}
		w := &b.windows[idx]
		w.pointer_x = pixel_for_fixed(x, w.scale)
		w.pointer_y = pixel_for_fixed(y, w.scale)
		handled, dok := drag_on_motion(b, w)
		if !dok {
			return false
		}
		if handled {
			return true
		}
		return queue_push_move(b, Pointer_Move{
			window = w.handle, x = w.pointer_x, y = w.pointer_y,
			buttons = buttons_mask(w), mods = platform_modifiers_for(xkb.modifiers(&b.xkb)),
			time_ms = u64(time_ms),
		})
	case wayland.WL_TOUCH_EVENT_UP:
		serial, ok1 := arg_uint(ev)
		time_ms, ok2 := arg_uint(ev)
		id, ok3 := arg_int(ev)
		if !ok1 || !ok2 || !ok3 {
			return false
		}
		if !b.touch_active || id != b.touch_id {
			return true
		}
		return touch_release_primary(b, serial, time_ms)
	case wayland.WL_TOUCH_EVENT_CANCEL:
		if !b.touch_active {
			return true
		}
		return touch_release_primary(b, b.touch_serial, 0)
	case wayland.WL_TOUCH_EVENT_FRAME:
		return true
	case wayland.WL_TOUCH_EVENT_SHAPE:
		_, ok1 := arg_int(ev)
		_, ok2 := arg_int(ev)
		_, ok3 := arg_int(ev)
		return ok1 && ok2 && ok3
	case wayland.WL_TOUCH_EVENT_ORIENTATION:
		_, ok1 := arg_int(ev)
		_, ok2 := arg_int(ev)
		return ok1 && ok2
	case:
		return true
	}
}

// gesture_begin_window resolves the surface of a gesture begin
// event to a window index (-1 when unknown).
@(private, require_results)
gesture_begin_window :: proc(b: ^Linux_Backend, ev: ^wayland.Event) -> (idx: int, ok: bool) {
	_, ok1 := arg_uint(ev)
	_, ok2 := arg_uint(ev)
	surface_obj, ok3 := arg_object(ev)
	_, ok4 := arg_uint(ev)
	if !ok1 || !ok2 || !ok3 || !ok4 {
		return -1, false
	}
	return window_idx_for_surface(b, surface_obj), true
}

@(private, require_results)
gesture_event :: proc(b: ^Linux_Backend, ev: ^wayland.Event) -> bool {
	if b.gesture_swipe != 0 && ev.object == b.gesture_swipe {
		switch ev.opcode {
		case wayland.ZWP_POINTER_GESTURE_SWIPE_V1_EVENT_BEGIN:
			idx, ok := gesture_begin_window(b, ev)
			if !ok {
				return false
			}
			b.swipe_window = idx
			b.swipe_active = idx >= 0
			return true
		case wayland.ZWP_POINTER_GESTURE_SWIPE_V1_EVENT_UPDATE:
			time_ms, ok1 := arg_uint(ev)
			dx, ok2 := arg_int(ev)
			dy, ok3 := arg_int(ev)
			if !ok1 || !ok2 || !ok3 {
				return false
			}
			if !b.swipe_active || b.swipe_window < 0 || b.swipe_window >= MAX_WINDOWS {
				return true
			}
			w := &b.windows[b.swipe_window]
			if !w.occupied {
				return true
			}
			px := pixel_for_fixed(dx, w.scale)
			py := pixel_for_fixed(dy, w.scale)
			if px == 0 && py == 0 {
				return true
			}
			return queue_push(b, Event(Pointer_Wheel{
				window = w.handle, x = w.pointer_x, y = w.pointer_y,
				dx = px, dy = py, mods = platform_modifiers_for(xkb.modifiers(&b.xkb)),
				precise = true, time_ms = u64(time_ms),
			}))
		case wayland.ZWP_POINTER_GESTURE_SWIPE_V1_EVENT_END:
			b.swipe_active = false
			b.swipe_window = -1
			return true
		case:
			return true
		}
	}
	if b.gesture_pinch != 0 && ev.object == b.gesture_pinch {
		switch ev.opcode {
		case wayland.ZWP_POINTER_GESTURE_PINCH_V1_EVENT_BEGIN:
			idx, ok := gesture_begin_window(b, ev)
			if !ok {
				return false
			}
			b.pinch_window = idx
			b.pinch_active = idx >= 0
			return true
		case wayland.ZWP_POINTER_GESTURE_PINCH_V1_EVENT_UPDATE:
			_, ok1 := arg_uint(ev)
			_, ok2 := arg_int(ev)
			_, ok3 := arg_int(ev)
			_, ok4 := arg_int(ev)
			_, ok5 := arg_int(ev)
			return ok1 && ok2 && ok3 && ok4 && ok5
		case wayland.ZWP_POINTER_GESTURE_PINCH_V1_EVENT_END:
			b.pinch_active = false
			b.pinch_window = -1
			return true
		case:
			return true
		}
	}
	return true
}

// ensure_pointer_gestures creates the swipe and pinch objects
// for the seat pointer once the manager and pointer exist.
// Called from update_capabilities; destroys matching objects on
// pointer removal happen there too.
@(private, require_results)
ensure_pointer_gestures :: proc(b: ^Linux_Backend) -> bool {
	if b.pointer_gestures == 0 || b.pointer == 0 {
		return true
	}
	if b.gesture_swipe == 0 {
		id, ok := create_child(b, b.pointer_gestures, wayland.ZWP_POINTER_GESTURES_V1_REQUEST_GET_SWIPE_GESTURE, b.pointer, true)
		if !ok {
			return false
		}
		b.gesture_swipe = id
	}
	if b.gesture_pinch == 0 {
		id, ok := create_child(b, b.pointer_gestures, wayland.ZWP_POINTER_GESTURES_V1_REQUEST_GET_PINCH_GESTURE, b.pointer, true)
		if !ok {
			return false
		}
		b.gesture_pinch = id
	}
	return true
}