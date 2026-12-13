package host

import "core:sys/linux"
import "onaz:ui"
import "onaz:platform/linux/wayland"
import "onaz:platform/linux/xkb"

// Bounded delivery queue. next() pauses reading the socket while
// at least QUEUE_PAUSE entries are queued, so a key press or
// pointer-up burst (at most a handful of entries per wire event)
// always fits and is never lost. Text owns a fixed slot per queue
// entry, so queued text events never overwrite each other.
QUEUE_CAP :: 64
QUEUE_PAUSE :: 32
TEXT_CAP :: 64

Queue_Entry :: struct {
	ev:       Event,
	text:     [TEXT_CAP]byte,
	text_len: int,
}

@(private, require_results)
queue_push :: proc(h: ^Host, ev: Event) -> bool {
	if h.queue_count >= QUEUE_CAP {
		return false
	}
	idx := (h.queue_head + h.queue_count) % QUEUE_CAP
	h.queue[idx].ev = ev
	h.queue[idx].text_len = 0
	h.queue_count += 1
	return true
}

@(private, require_results)
queue_push_input :: proc(h: ^Host, input: ui.Event) -> bool {
	return queue_push(h, Event{kind = .Input, input = input})
}

@(private, require_results)
queue_push_text :: proc(h: ^Host, text: string) -> bool {
	if h.queue_count >= QUEUE_CAP {
		return false
	}
	idx := (h.queue_head + h.queue_count) % QUEUE_CAP
	entry := &h.queue[idx]
	n := min(len(text), TEXT_CAP)
	copy(entry.text[:], transmute([]byte)text[:n])
	entry.text_len = n
	entry.ev = Event{kind = .Input, input = ui.Text_Input{bytes = entry.text[:n]}}
	h.queue_count += 1
	return true
}

@(private, require_results)
queue_push_move :: proc(h: ^Host, move: ui.Pointer_Move) -> bool {
	if h.queue_count > 0 {
		tail := &h.queue[(h.queue_head + h.queue_count - 1) % QUEUE_CAP]
		if _, is_move := tail.ev.input.(ui.Pointer_Move); is_move {
			tail.ev.input = move
			return true
		}
	}
	return queue_push_input(h, move)
}

@(private, require_results)
queue_pop :: proc(h: ^Host) -> (Event, bool) {
	if h.queue_count == 0 {
		return {}, false
	}
	ev := h.queue[h.queue_head].ev
	h.queue_head = (h.queue_head + 1) % QUEUE_CAP
	h.queue_count -= 1
	return ev, true
}

@(private, require_results)
buttons_mask :: proc(h: ^Host) -> i32 {
	mask: i32 = 0
	for i in 0 ..< h.held_count {
		if btn, known := ui_button_for_linux(h.held_buttons[i]); known {
			mask |= i32(1) << uint(btn - 1)
		}
	}
	return mask
}

@(private)
note_button_held :: proc(h: ^Host, code: u32, pressed: bool) {
	for i in 0 ..< h.held_count {
		if h.held_buttons[i] == code {
			if !pressed {
				h.held_count -= 1
				h.held_buttons[i] = h.held_buttons[h.held_count]
				h.held_buttons[h.held_count] = 0
			}
			return
		}
	}
	if pressed && h.held_count < len(h.held_buttons) {
		h.held_buttons[h.held_count] = code
		h.held_count += 1
	}
}

@(private)
flush_wheel :: proc(h: ^Host) {
	dx := wheel_rows(&h.wheel_acc_x, h.axis_x)
	dy := wheel_rows(&h.wheel_acc_y, h.axis_y)
	h.axis_x = 0
	h.axis_y = 0
	if dx != 0 || dy != 0 {
		_ = queue_push_input(h, ui.Pointer_Wheel{
			x = h.pointer_x, y = h.pointer_y,
			dx = dx * WHEEL_PIXELS_PER_ROW, dy = dy * WHEEL_PIXELS_PER_ROW,
		})
	}
}

@(private, require_results)
set_repeat :: proc(h: ^Host, enabled: bool) -> bool {
	if !h.timer_open {
		return true
	}
	spec: linux.ITimer_Spec
	if enabled && h.repeat_rate > 0 {
		delay := max(h.repeat_delay, 1)
		interval := max(1000 / h.repeat_rate, 1)
		spec.value = {uint(delay / 1000), uint(delay % 1000) * 1000000}
		spec.interval = {uint(interval / 1000), uint(interval % 1000) * 1000000}
	}
	h.repeating = enabled && h.repeat_rate > 0
	return linux.timerfd_settime(h.timer, {}, &spec, nil) == nil
}

@(private)
emit_key :: proc(h: ^Host, sym: u32, pressed: bool, text: string, repeat: bool) {
	mods := xkb.modifiers(&h.xkb)
	code, shift := key_code_for(sym, mods)
	if code != .None && (!repeat || repeat_emits_key(sym)) {
		_ = queue_push_input(h, ui.Key{
			code = code, down = pressed, shift = shift,
			ctrl = .Ctrl in mods, alt = .Alt in mods,
		})
	}
	// Space is both a Key (button activation in the core) and
	// text (insertion in a text field); the core ignores each
	// where it does not apply, so it is never duplicated.
	if pressed && should_emit_text(sym, mods, text) {
		_ = queue_push_text(h, text)
	}
}

@(private, require_results)
read_repeat :: proc(h: ^Host) -> bool {
	buf: [8]u8
	n, e := linux.read(h.timer, buf[:])
	if e != nil && e != .EAGAIN {
		return false
	}
	if n == 8 && h.repeating {
		sym, text := xkb.key(&h.xkb, h.repeat_key, h.key_buf[:])
		emit_key(h, sym, true, text, true)
	}
	return true
}

// fallback_decorations is true when no server-side decoration
// object is active: no manager/object, or a mode other than
// server-side reported back.
@(private, require_results)
fallback_decorations :: proc(h: ^Host) -> bool {
	return custom_titlebar(h)
}

@(private, require_results)
canvas_size :: proc(h: ^Host) -> (i32, i32) {
	entry := current_entry(h)
	if entry != nil {
		return entry.pixel_width, entry.pixel_height
	}
	return pixel_for_fixed(h.width * 256, h.scale), pixel_for_fixed(h.height * 256, h.scale)
}

@(private, require_results)
request_move_gesture :: proc(h: ^Host, serial: u32) -> bool {
	if h.toplevel == 0 || h.seat == 0 || serial == 0 {
		return false
	}
	m: wayland.Message
	build_move_message(&m, h.toplevel, h.seat, serial)
	if wayland.send(&h.conn, &m) != nil {
		return false
	}
	return wayland.flush(&h.conn) == nil
}

@(private, require_results)
request_resize_gesture :: proc(h: ^Host, serial: u32, edges: u32) -> bool {
	if h.toplevel == 0 || h.seat == 0 || serial == 0 || edges == 0 {
		return false
	}
	m: wayland.Message
	build_resize_message(&m, h.toplevel, h.seat, serial, edges)
	if wayland.send(&h.conn, &m) != nil {
		return false
	}
	return wayland.flush(&h.conn) == nil
}

@(private)
update_capabilities :: proc(h: ^Host, caps: u32) -> bool {
	h.seat_caps = caps
	if caps & SEAT_CAPABILITY_KEYBOARD != 0 && h.keyboard == 0 {
		id, ok := create_child(h, h.seat, WL_SEAT_REQUEST_GET_KEYBOARD, 0, false)
		if !ok {
			return false
		}
		h.keyboard = id
	} else if caps & SEAT_CAPABILITY_KEYBOARD == 0 && h.keyboard != 0 {
		if h.seat_version >= 3 {
			_ = request_empty(h, h.keyboard, WL_KEYBOARD_REQUEST_RELEASE)
		}
		h.keyboard = 0
		_ = set_repeat(h, false)
		if h.kbd_focus {
			h.kbd_focus = false
			_ = queue_push_input(h, ui.Window_Focus{gained = false})
		}
	}
	if caps & SEAT_CAPABILITY_POINTER != 0 && h.pointer == 0 {
		id, ok := create_child(h, h.seat, WL_SEAT_REQUEST_GET_POINTER, 0, false)
		if !ok {
			return false
		}
		h.pointer = id
	} else if caps & SEAT_CAPABILITY_POINTER == 0 && h.pointer != 0 {
		destroy_cursor_device(h)
		h.enter_serial = 0
		h.drag_pending = false
		h.drag_active = false
		h.drag_serial = 0
		h.gesture_button = 0
		h.has_last_click = false
		was_inside := h.pointer_inside
		h.held_count = 0
		h.pointer_inside = false
		if h.seat_version >= 3 {
			_ = request_empty(h, h.pointer, WL_POINTER_REQUEST_RELEASE)
		}
		h.pointer = 0
		if was_inside {
			_ = queue_push_input(h, ui.Cancel{})
		}
	}
	return true
}

@(private)
drag_press_begin :: proc(h: ^Host, serial: u32, time_ms: u32) {
	h.drag_pending = true
	h.drag_active = false
	h.drag_serial = serial
	h.drag_press_x = h.pointer_x
	h.drag_press_y = h.pointer_y
	h.drag_press_time = time_ms
	h.gesture_button = BUTTON_LEFT
}

@(private, require_results)
drag_should_start :: proc(h: ^Host) -> bool {
	if !h.drag_pending {
		return false
	}
	return drag_threshold_passed(h.pointer_x - h.drag_press_x, h.pointer_y - h.drag_press_y)
}

// drag_release ends a pending/active titlebar drag. A stationary
// press commits as a click candidate for double-click; an
// activated drag clears it. True when a drag was in progress.
@(private, require_results)
drag_release :: proc(h: ^Host) -> bool {
	was_pending := h.drag_pending
	was_active := h.drag_active
	if was_pending {
		h.has_last_click = true
		h.last_click_time = h.drag_press_time
		h.last_click_x = h.drag_press_x
		h.last_click_y = h.drag_press_y
	}
	if was_active {
		h.has_last_click = false
	}
	h.drag_pending = false
	h.drag_active = false
	h.drag_serial = 0
	return was_pending || was_active
}

// drag_on_motion consumes pending/active drag motion so it never
// queues to the UI. Apply the desktop's cursor policy before
// requesting a move with the original press serial.
@(private, require_results)
drag_on_motion :: proc(h: ^Host) -> (handled: bool, ok: bool) {
	if h.drag_active {
		return true, true
	}
	if !h.drag_pending {
		return false, true
	}
	if !drag_should_start(h) {
		return true, true
	}
	h.drag_active = true
	h.drag_pending = false
	h.has_last_click = false
	if !apply_effective_cursor(h) {
		return true, false
	}
	return true, request_move_gesture(h, h.drag_serial)
}

@(private, require_results)
pointer_button_event :: proc(h: ^Host, ev: ^wayland.Event) -> bool {
	serial, ok1 := arg_uint(ev)
	time_ms, ok2 := arg_uint(ev)
	button, ok3 := arg_uint(ev)
	state, ok4 := arg_uint(ev)
	if !ok1 || !ok2 || !ok3 || !ok4 {
		return false
	}
	pressed := state == INPUT_STATE_PRESSED
	ui_button, known := ui_button_for_linux(button)
	if !known {
		return true
	}
	note_button_held(h, button, pressed)
	// Middle/right clicks forward to the UI as buttons 2/3 and
	// never start titlebar drag, resize or double-click gestures.
	if ui_button != 1 {
		if pressed {
			return queue_push_input(h, ui.Pointer_Down{x = h.pointer_x, y = h.pointer_y, button = ui_button, serial = serial})
		}
		return queue_push_input(h, ui.Pointer_Up{x = h.pointer_x, y = h.pointer_y, button = ui_button, serial = serial})
	}
	if pressed {
		if serial != 0 && custom_titlebar(h) {
			cw, ch := canvas_size(h)
			mask: u32 = 0
			if h.resizable {
				mask = resize_edge_mask(h.pointer_x, h.pointer_y, cw, ch, h.maximized)
			}
			if mask != 0 {
				h.gesture_button = button
				return request_resize_gesture(h, serial, mask)
			}
			if point_in_rect(h.drag_rect, h.pointer_x, h.pointer_y) {
				if h.resizable && double_click_at(h, time_ms, h.pointer_x, h.pointer_y) {
					h.has_last_click = false
					if !toggle_maximize(h) {
						return false
					}
					h.gesture_button = button
					return true
				}
				drag_press_begin(h, serial, time_ms)
				if !apply_effective_cursor(h) {
					return false
				}
				return true
			} else {
				h.has_last_click = false
			}
		} else {
			h.has_last_click = false
		}
		return queue_push_input(h, ui.Pointer_Down{x = h.pointer_x, y = h.pointer_y, button = ui_button, serial = serial})
	}
	if h.gesture_button != 0 && button == h.gesture_button {
		_ = drag_release(h)
		h.gesture_button = 0
		if !apply_effective_cursor(h) {
			return false
		}
		return true
	}
	return queue_push_input(h, ui.Pointer_Up{x = h.pointer_x, y = h.pointer_y, button = ui_button, serial = serial})
}

@(private, require_results)
pointer_event :: proc(h: ^Host, ev: ^wayland.Event) -> bool {
	switch ev.opcode {
	case WL_POINTER_EVENT_ENTER:
		serial, ok1 := arg_uint(ev)
		surface_obj, ok2 := arg_object(ev)
		x, ok3 := arg_int(ev)
		y, ok4 := arg_int(ev)
		if !ok1 || !ok2 || !ok3 || !ok4 {
			return false
		}
		if surface_obj != h.surface {
			return true
		}
		h.enter_serial = serial
		h.pointer_inside = true
		h.pointer_x = pixel_for_fixed(x, h.scale)
		h.pointer_y = pixel_for_fixed(y, h.scale)
		if !apply_effective_cursor(h) {
			return false
		}
		return queue_push_move(h, ui.Pointer_Move{x = h.pointer_x, y = h.pointer_y, buttons = buttons_mask(h)})
	case WL_POINTER_EVENT_LEAVE:
		_, ok1 := arg_uint(ev)
		_, ok2 := arg_object(ev)
		if !ok1 || !ok2 {
			return false
		}
		was_inside := h.pointer_inside
		h.held_count = 0
		h.pointer_inside = false
		note_pointer_leave(h)
		h.gesture_button = 0
		h.drag_pending = false
		h.drag_active = false
		h.drag_serial = 0
		h.axis_x = 0
		h.axis_y = 0
		if was_inside {
			// Cancel, never a synthesized Pointer_Up: an up at the
			// leave point could wrongly activate the pressed node.
			// Move off-surface first so hover clears too.
			_ = queue_push_input(h, ui.Pointer_Move{x = -100, y = -100, buttons = 0})
			_ = queue_push_input(h, ui.Cancel{})
		}
		return true
	case WL_POINTER_EVENT_MOTION:
		_, ok1 := arg_uint(ev)
		x, ok2 := arg_int(ev)
		y, ok3 := arg_int(ev)
		if !ok1 || !ok2 || !ok3 || !h.pointer_inside {
			return ok1 && ok2 && ok3
		}
		h.pointer_x = pixel_for_fixed(x, h.scale)
		h.pointer_y = pixel_for_fixed(y, h.scale)
		handled, dok := drag_on_motion(h)
		if !dok {
			return false
		}
		if handled {
			return true
		}
		return queue_push_move(h, ui.Pointer_Move{x = h.pointer_x, y = h.pointer_y, buttons = buttons_mask(h)})
	case WL_POINTER_EVENT_BUTTON:
		return pointer_button_event(h, ev)
	case WL_POINTER_EVENT_AXIS:
		_, ok1 := arg_uint(ev)
		axis, ok2 := arg_uint(ev)
		value, ok3 := arg_int(ev)
		if !ok1 || !ok2 || !ok3 {
			return false
		}
		if axis == POINTER_AXIS_VERTICAL {
			h.axis_y += f64(value) / 256.0
		} else if axis == POINTER_AXIS_HORIZONTAL {
			h.axis_x += f64(value) / 256.0
		}
		if h.seat_version < 5 {
			flush_wheel(h)
		}
		return true
	case WL_POINTER_EVENT_FRAME:
		flush_wheel(h)
		return true
	case:
		return true
	}
}

@(private, require_results)
keyboard_event :: proc(h: ^Host, ev: ^wayland.Event) -> bool {
	switch ev.opcode {
	case WL_KEYBOARD_EVENT_KEYMAP:
		format, ok1 := arg_uint(ev)
		size, ok2 := arg_uint(ev)
		if !ok1 || !ok2 {
			return false
		}
		fd, fe := wayland.take_fd(&h.conn)
		if fe != nil {
			return false
		}
		if format == KEYMAP_FORMAT_XKB_V1 {
			return xkb.set_keymap_fd(&h.xkb, fd, size) == nil
		}
		_ = linux.close(fd)
		return true
	case WL_KEYBOARD_EVENT_ENTER:
		_, ok1 := arg_uint(ev)
		surface_obj, ok2 := arg_object(ev)
		_, aerr := wayland.read_array(&ev.args)
		if !ok1 || !ok2 || aerr != .None || surface_obj != h.surface {
			return ok1 && ok2 && aerr == .None
		}
		h.kbd_focus = true
		return queue_push_input(h, ui.Window_Focus{gained = true})
	case WL_KEYBOARD_EVENT_LEAVE:
		_, ok1 := arg_uint(ev)
		_, ok2 := arg_object(ev)
		if !ok1 || !ok2 {
			return false
		}
		had := h.kbd_focus
		h.kbd_focus = false
		if !set_repeat(h, false) {
			return false
		}
		if had {
			return queue_push_input(h, ui.Window_Focus{gained = false})
		}
		return true
	case WL_KEYBOARD_EVENT_KEY:
		_, ok1 := arg_uint(ev)
		_, ok2 := arg_uint(ev)
		code, ok3 := arg_uint(ev)
		state, ok4 := arg_uint(ev)
		if !ok1 || !ok2 || !ok3 || !ok4 {
			return false
		}
		pressed := state == INPUT_STATE_PRESSED
		sym, text := xkb.key(&h.xkb, code, h.key_buf[:])
		emit_key(h, sym, pressed, text, false)
		if pressed {
			if sym != xkb.KEY_RETURN && sym != xkb.KEY_KP_ENTER && sym != xkb.KEY_ESCAPE && sym != xkb.KEY_TAB && sym != xkb.KEY_ISO_LEFT_TAB {
				h.repeat_key = code
				return set_repeat(h, true)
			}
		} else if h.repeating && code == h.repeat_key {
			return set_repeat(h, false)
		}
		return true
	case WL_KEYBOARD_EVENT_MODIFIERS:
		_, ok1 := arg_uint(ev)
		depressed, ok2 := arg_uint(ev)
		latched, ok3 := arg_uint(ev)
		locked, ok4 := arg_uint(ev)
		group, ok5 := arg_uint(ev)
		if !ok1 || !ok2 || !ok3 || !ok4 || !ok5 {
			return false
		}
		xkb.update_mods(&h.xkb, depressed, latched, locked, group)
		return true
	case WL_KEYBOARD_EVENT_REPEAT_INFO:
		rate, ok1 := arg_int(ev)
		delay, ok2 := arg_int(ev)
		if !ok1 || !ok2 {
			return false
		}
		h.repeat_rate = max(rate, 0)
		h.repeat_delay = max(delay, 0)
		if h.repeating {
			return set_repeat(h, true)
		}
		return true
	case:
		return true
	}
}
