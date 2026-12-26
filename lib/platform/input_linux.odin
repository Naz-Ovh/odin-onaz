package platform

import "core:sys/linux"
import "onaz:platform/linux/wayland"
import "onaz:platform/linux/xkb"

// Bounded delivery queue, pointer and keyboard wire handling,
// key repeat and wheel accumulation. wait_events pauses reading the
// socket while at least QUEUE_PAUSE entries are queued, so a key press
// or pointer-up burst always fits and is never lost. Text owns a fixed
// slot per queue entry (copied to the per-platform scratch at batch
// build, events_linux.odin); pointer moves coalesce at the queue tail.

QUEUE_CAP :: 64
QUEUE_PAUSE :: 32
TEXT_CAP :: 1024

Queue_Entry :: struct {
	ev:        Event,
	text:      [TEXT_CAP]byte,
	text_len:  int,
	drop_slot: int,
	path_count: int,
}

@(private, require_results)
queue_push :: proc(b: ^Linux_Backend, ev: Event) -> bool {
	if b.queue_count >= QUEUE_CAP {
		return false
	}
	idx := (b.queue_head + b.queue_count) % QUEUE_CAP
	b.queue[idx].ev = ev
	b.queue[idx].text_len = 0
	b.queue[idx].path_count = 0
	b.queue_count += 1
	return true
}

@(private, require_results)
queue_push_text :: proc(b: ^Linux_Backend, window: Window_Handle, text: string) -> bool {
	if b.queue_count >= QUEUE_CAP {
		return false
	}
	idx := (b.queue_head + b.queue_count) % QUEUE_CAP
	entry := &b.queue[idx]
	n := min(len(text), TEXT_CAP)
	copy(entry.text[:], transmute([]byte)text[:n])
	entry.text_len = n
	entry.ev = Event(Text_Input{window = window, text = string(entry.text[:n])})
	b.queue_count += 1
	return true
}

// queue_push_ime_preedit stores an Ime_Preedit event, copying
// its text (may be capped at TEXT_CAP) into the entry slot.
// The backend's own IME buffers are the same cap, so IME text
// is never truncated twice.
@(private, require_results)
queue_push_ime_preedit :: proc(b: ^Linux_Backend, window: Window_Handle, text: string, cursor_begin, cursor_end: i32) -> bool {
	if b.queue_count >= QUEUE_CAP {
		return false
	}
	idx := (b.queue_head + b.queue_count) % QUEUE_CAP
	entry := &b.queue[idx]
	n := min(len(text), TEXT_CAP)
	copy(entry.text[:], transmute([]byte)text[:n])
	entry.text_len = n
	entry.ev = Event(Ime_Preedit{window = window, text = string(entry.text[:n]), cursor_begin = cursor_begin, cursor_end = cursor_end})
	b.queue_count += 1
	return true
}

// queue_push_ime_commit stores an Ime_Commit event the same way.
@(private, require_results)
queue_push_ime_commit :: proc(b: ^Linux_Backend, window: Window_Handle, text: string) -> bool {
	if b.queue_count >= QUEUE_CAP {
		return false
	}
	idx := (b.queue_head + b.queue_count) % QUEUE_CAP
	entry := &b.queue[idx]
	n := min(len(text), TEXT_CAP)
	copy(entry.text[:], transmute([]byte)text[:n])
	entry.text_len = n
	entry.ev = Event(Ime_Commit{window = window, text = string(entry.text[:n])})
	b.queue_count += 1
	return true
}

// queue_push_key stores a Key event, copying its text (may be
// empty) into the entry's text slot.
@(private, require_results)
queue_push_key :: proc(b: ^Linux_Backend, ev: Key, text: string) -> bool {
	if b.queue_count >= QUEUE_CAP {
		return false
	}
	idx := (b.queue_head + b.queue_count) % QUEUE_CAP
	entry := &b.queue[idx]
	n := min(len(text), TEXT_CAP)
	copy(entry.text[:], transmute([]byte)text[:n])
	entry.text_len = n
	out := ev
	out.text = string(entry.text[:n])
	entry.ev = Event(out)
	b.queue_count += 1
	return true
}

@(private, require_results)
queue_push_move :: proc(b: ^Linux_Backend, move: Pointer_Move) -> bool {
	if b.queue_count > 0 {
		tail := &b.queue[(b.queue_head + b.queue_count - 1) % QUEUE_CAP]
		if tail_ev, is_move := tail.ev.(Pointer_Move); is_move && tail_ev.window == move.window {
			tail.ev = Event(move)
			return true
		}
	}
	return queue_push(b, Event(move))
}

@(private, require_results)
queue_pop :: proc(b: ^Linux_Backend) -> (Event, bool) {
	if b.queue_count == 0 {
		return nil, false
	}
	ev := b.queue[b.queue_head].ev
	b.queue_head = (b.queue_head + 1) % QUEUE_CAP
	b.queue_count -= 1
	return ev, true
}

@(private, require_results)
buttons_mask :: proc(w: ^Linux_Window) -> Held_Buttons {
	result: Held_Buttons
	for i in 0 ..< w.held_count {
		switch w.held_buttons[i] {
		case BUTTON_LEFT:
			result += {.Left}
		case BUTTON_MIDDLE:
			result += {.Middle}
		case BUTTON_RIGHT:
			result += {.Right}
		case:
		}
	}
	return result
}

@(private)
note_button_held :: proc(w: ^Linux_Window, code: u32, pressed: bool) {
	for i in 0 ..< w.held_count {
		if w.held_buttons[i] == code {
			if !pressed {
				w.held_count -= 1
				w.held_buttons[i] = w.held_buttons[w.held_count]
				w.held_buttons[w.held_count] = 0
			}
			return
		}
	}
	if pressed && w.held_count < len(w.held_buttons) {
		w.held_buttons[w.held_count] = code
		w.held_count += 1
	}
}

@(private)
reset_axis_frame :: proc(w: ^Linux_Window) {
	w.axis_x = 0
	w.axis_y = 0
	w.axis_v120_x = 0
	w.axis_v120_y = 0
	w.axis_v120_seen = false
	w.axis_source = 0
	w.axis_source_seen = false
}

@(private)
flush_wheel :: proc(b: ^Linux_Backend, w: ^Linux_Window) {
	dx, dy, dx_120, dy_120, precise, emit := wheel_flush_compute(
		&w.wheel_acc_x, &w.wheel_acc_y,
		w.axis_x, w.axis_y,
		w.axis_v120_x, w.axis_v120_y, w.axis_v120_seen,
		w.axis_source, w.axis_source_seen,
		w.scale,
	)
	reset_axis_frame(w)
	if emit {
		_ = queue_push(b, Event(Pointer_Wheel{
			window = w.handle, x = w.pointer_x, y = w.pointer_y,
			dx = dx, dy = dy,
			dx_120 = dx_120, dy_120 = dy_120,
			mods = platform_modifiers_for(xkb.modifiers(&b.xkb)),
			precise = precise, time_ms = u64(w.axis_time),
		}))
	}
}

@(private, require_results)
set_repeat :: proc(b: ^Linux_Backend, enabled: bool) -> bool {
	if !b.timer_open {
		return true
	}
	spec: linux.ITimer_Spec
	if enabled && b.repeat_rate > 0 {
		delay := max(b.repeat_delay, 1)
		interval := max(1000 / b.repeat_rate, 1)
		spec.value = {uint(delay / 1000), uint(delay % 1000) * 1000000}
		spec.interval = {uint(interval / 1000), uint(interval % 1000) * 1000000}
	}
	b.repeating = enabled && b.repeat_rate > 0
	return linux.timerfd_settime(b.timer, {}, &spec, nil) == nil
}

// emit_key queues the portable Key event for one xkb keysym and,
// for plain typed text, the matching Text_Input right after it
// (Key.text carries the same text). While IME is enabled on
// the window, typed is suppressed entirely: text arrives as
// Ime_Commit instead (contract). Repeat ticks follow the host
// rules: space repeats as text only, Tab/Shift-Tab never repeat
// a Key. Keys with no keysym (no keymap yet) emit nothing.
@(private)
emit_key :: proc(b: ^Linux_Backend, w: ^Linux_Window, raw: u32, serial: u32, time_ms: u32, pressed: bool, repeat: bool, sym: u32, text: string) {
	if sym == 0 {
		return
	}
	mods := xkb.modifiers(&b.xkb)
	code, out_mods := key_code_for(sym, mods)
	typed := text if pressed && should_emit_text(sym, mods, text) && !w.ime_active else ""
	if !repeat || repeat_emits_key(sym) {
		_ = queue_push_key(b, Key{
			window = w.handle, code = code, raw = raw, pressed = pressed,
			repeat = repeat, mods = out_mods, serial = Keyboard_Serial(serial),
			time_ms = u64(time_ms),
		}, typed)
	}
	if len(typed) > 0 {
		_ = queue_push_text(b, w.handle, typed)
	}
}

@(private, require_results)
read_repeat :: proc(b: ^Linux_Backend) -> bool {
	buf: [8]u8
	n, e := linux.read(b.timer, buf[:])
	if e != nil && e != .EAGAIN {
		return false
	}
	if n == 8 && b.repeating && b.repeat_window >= 0 && b.repeat_window < MAX_WINDOWS {
		w := &b.windows[b.repeat_window]
		if w.occupied {
			sym, text := xkb.key(&b.xkb, b.repeat_key, b.key_buf[:])
			emit_key(b, w, b.repeat_key, 0, 0, true, true, sym, text)
		}
	}
	return true
}

// canvas_size is the current physical pixel size: the pool size
// when one exists, else the scaled logical size.
@(private, require_results)
canvas_size :: proc(w: ^Linux_Window) -> (i32, i32) {
	if entry := current_entry(w); entry != nil {
		return entry.pixel_width, entry.pixel_height
	}
	return physical_size_for(w.width, w.height, w.scale)
}

@(private, require_results)
push_pointer_button :: proc(b: ^Linux_Backend, w: ^Linux_Window, button: Mouse_Button, pressed: bool, mods: Modifiers, serial: u32, time_ms: u32) -> bool {
	return queue_push(b, Event(Pointer_Button{
		window = w.handle, button = button, x = w.pointer_x, y = w.pointer_y,
		pressed = pressed, mods = mods, serial = Button_Serial(serial), time_ms = u64(time_ms),
	}))
}

@(private, require_results)
pointer_button_event :: proc(b: ^Linux_Backend, w: ^Linux_Window, ev: ^wayland.Event) -> bool {
	serial, ok1 := arg_uint(ev)
	time_ms, ok2 := arg_uint(ev)
	button, ok3 := arg_uint(ev)
	state, ok4 := arg_uint(ev)
	if !ok1 || !ok2 || !ok3 || !ok4 {
		return false
	}
	b.last_serial = serial
	pressed := state == INPUT_STATE_PRESSED
	plat_button, known := mouse_button_for_linux(button)
	if !known {
		return true
	}
	note_button_held(w, button, pressed)
	mods := platform_modifiers_for(xkb.modifiers(&b.xkb))
	// Non-primary buttons forward as Pointer_Button and never
	// start titlebar drag, resize or double-click gestures.
	if plat_button != .Left {
		return push_pointer_button(b, w, plat_button, pressed, mods, serial, time_ms)
	}
	if pressed {
		if serial != 0 && window_custom_titlebar(w) {
			cw, ch := canvas_size(w)
			edges: Resize_Edges
			if w.resizable {
				edges = resize_edges_for_point(w.pointer_x, w.pointer_y, cw, ch, w.maximized)
			}
			if card(edges) > 0 {
				w.gesture_button = button
				return request_resize_gesture(b, w, serial, edges)
			}
			if point_in_rect(w.drag_rect, w.pointer_x, w.pointer_y) {
				if w.resizable && double_click_at(w, time_ms, w.pointer_x, w.pointer_y) {
					w.has_last_click = false
					if !send_toggle_maximize(b, w) {
						return false
					}
					w.gesture_button = button
					return true
				}
				drag_press_begin(w, serial, time_ms)
				if !apply_effective_cursor(b, w) {
					return false
				}
				return true
			} else {
				w.has_last_click = false
			}
		} else {
			w.has_last_click = false
		}
		return push_pointer_button(b, w, plat_button, pressed, mods, serial, time_ms)
	}
	if w.gesture_button != 0 && button == w.gesture_button {
		_ = drag_release(w)
		w.gesture_button = 0
		if !apply_effective_cursor(b, w) {
			return false
		}
		return true
	}
	return push_pointer_button(b, w, plat_button, pressed, mods, serial, time_ms)
}

@(private, require_results)
pointer_enter_event :: proc(b: ^Linux_Backend, ev: ^wayland.Event) -> bool {
	serial, ok1 := arg_uint(ev)
	surface_obj, ok2 := arg_object(ev)
	x, ok3 := arg_int(ev)
	y, ok4 := arg_int(ev)
	if !ok1 || !ok2 || !ok3 || !ok4 {
		return false
	}
	idx := window_idx_for_surface(b, surface_obj)
	if idx < 0 {
		return true
	}
	w := &b.windows[idx]
	b.pointer_focus = idx
	b.last_serial = serial
	w.enter_serial = serial
	w.pointer_inside = true
	w.pointer_x = pixel_for_fixed(x, w.scale)
	w.pointer_y = pixel_for_fixed(y, w.scale)
	if !apply_effective_cursor(b, w) {
		return false
	}
	return queue_push_move(b, Pointer_Move{
		window = w.handle, x = w.pointer_x, y = w.pointer_y,
		buttons = buttons_mask(w), mods = platform_modifiers_for(xkb.modifiers(&b.xkb)),
	})
}

@(private, require_results)
pointer_leave_event :: proc(b: ^Linux_Backend, ev: ^wayland.Event) -> bool {
	_, ok1 := arg_uint(ev)
	surface_obj, ok2 := arg_object(ev)
	if !ok1 || !ok2 {
		return false
	}
	idx := window_idx_for_surface(b, surface_obj)
	if idx < 0 {
		idx = b.pointer_focus
	}
	if idx < 0 {
		return true
	}
	w := &b.windows[idx]
	was_inside := w.pointer_inside
	w.held_count = 0
	w.pointer_inside = false
	note_pointer_leave(b, w)
	w.gesture_button = 0
	w.drag_pending = false
	w.drag_active = false
	w.drag_serial = 0
	reset_axis_frame(w)
	if b.pointer_focus == idx {
		b.pointer_focus = -1
	}
	if was_inside {
		_ = queue_push(b, Event(Pointer_Leave{window = w.handle}))
	}
	return true
}

@(private, require_results)
pointer_event :: proc(b: ^Linux_Backend, ev: ^wayland.Event) -> bool {
	switch ev.opcode {
	case WL_POINTER_EVENT_ENTER:
		return pointer_enter_event(b, ev)
	case WL_POINTER_EVENT_LEAVE:
		return pointer_leave_event(b, ev)
	case WL_POINTER_EVENT_MOTION:
		time_ms, ok1 := arg_uint(ev)
		x, ok2 := arg_int(ev)
		y, ok3 := arg_int(ev)
		if !ok1 || !ok2 || !ok3 {
			return false
		}
		idx := b.pointer_focus
		if idx < 0 || !b.windows[idx].pointer_inside {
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
	case WL_POINTER_EVENT_BUTTON:
		idx := b.pointer_focus
		if idx < 0 {
			return true
		}
		return pointer_button_event(b, &b.windows[idx], ev)
	case WL_POINTER_EVENT_AXIS:
		time_ms, ok1 := arg_uint(ev)
		axis, ok2 := arg_uint(ev)
		value, ok3 := arg_int(ev)
		if !ok1 || !ok2 || !ok3 {
			return false
		}
		idx := b.pointer_focus
		if idx < 0 {
			return true
		}
		w := &b.windows[idx]
		if axis == POINTER_AXIS_VERTICAL {
			w.axis_y += f64(value) / 256.0
		} else if axis == POINTER_AXIS_HORIZONTAL {
			w.axis_x += f64(value) / 256.0
		}
		w.axis_time = time_ms
		if b.seat_version < 5 {
			flush_wheel(b, w)
		}
		return true
	case WL_POINTER_EVENT_FRAME:
		idx := b.pointer_focus
		if idx >= 0 {
			flush_wheel(b, &b.windows[idx])
		}
		return true
	case WL_POINTER_EVENT_AXIS_SOURCE:
		source, ok := arg_uint(ev)
		if !ok {
			return false
		}
		if idx := b.pointer_focus; idx >= 0 {
			b.windows[idx].axis_source = source
			b.windows[idx].axis_source_seen = true
		}
		return true
	case WL_POINTER_EVENT_AXIS_STOP:
		_, ok1 := arg_uint(ev)
		_, ok2 := arg_uint(ev)
		return ok1 && ok2
	case WL_POINTER_EVENT_AXIS_DISCRETE:
		_, ok1 := arg_uint(ev)
		_, ok2 := arg_int(ev)
		return ok1 && ok2
	case WL_POINTER_EVENT_AXIS_VALUE120:
		axis, ok1 := arg_uint(ev)
		value120, ok2 := arg_int(ev)
		if !ok1 || !ok2 {
			return false
		}
		if idx := b.pointer_focus; idx >= 0 {
			w := &b.windows[idx]
			if axis == POINTER_AXIS_VERTICAL {
				w.axis_v120_y += value120
				w.axis_v120_seen = true
			} else if axis == POINTER_AXIS_HORIZONTAL {
				w.axis_v120_x += value120
				w.axis_v120_seen = true
			}
		}
		return true
	case WL_POINTER_EVENT_AXIS_RELATIVE_DIRECTION:
		_, ok1 := arg_uint(ev)
		_, ok2 := arg_uint(ev)
		return ok1 && ok2
	case:
		return true
	}
}

@(private, require_results)
keyboard_keymap_event :: proc(b: ^Linux_Backend, ev: ^wayland.Event) -> bool {
	format, ok1 := arg_uint(ev)
	size, ok2 := arg_uint(ev)
	if !ok1 || !ok2 {
		return false
	}
	fd, fe := wayland.take_fd(&b.conn)
	if fe != nil {
		return false
	}
	if format == KEYMAP_FORMAT_XKB_V1 {
		return xkb.set_keymap_fd(&b.xkb, fd, size) == nil
	}
	_ = linux.close(fd)
	return true
}

@(private, require_results)
keyboard_enter_event :: proc(b: ^Linux_Backend, ev: ^wayland.Event) -> bool {
	serial, ok1 := arg_uint(ev)
	if ok1 && serial != 0 {
		b.last_serial = serial
	}
	surface_obj, ok2 := arg_object(ev)
	_, aerr := wayland.read_array(&ev.args)
	if !ok1 || !ok2 || aerr != .None {
		return false
	}
	idx := window_idx_for_surface(b, surface_obj)
	if idx < 0 {
		return true
	}
	b.keyboard_focus = idx
	w := &b.windows[idx]
	for i in 0 ..< MAX_WINDOWS {
		if i == idx {
			continue
		}
		other := &b.windows[i]
		if other.kbd_focused {
			other.kbd_focused = false
			_ = queue_push(b, Event(Focus_Changed{window = other.handle, gained = false}))
		}
		if other.ime_active && !ime_disable_window(b, i) {
			return false
		}
	}
	w.kbd_focused = true
	if !queue_push(b, Event(Focus_Changed{window = w.handle, gained = true})) {
		return false
	}
	if w.want_text_input && !w.ime_active {
		return ime_enable_window(b, idx)
	}
	return true
}

@(private, require_results)
keyboard_leave_event :: proc(b: ^Linux_Backend, ev: ^wayland.Event) -> bool {
	_, ok1 := arg_uint(ev)
	surface_obj, ok2 := arg_object(ev)
	if !ok1 || !ok2 {
		return false
	}
	idx := window_idx_for_surface(b, surface_obj)
	if idx < 0 {
		idx = b.keyboard_focus
	}
	if idx < 0 || idx != b.keyboard_focus {
		return true
	}
	w := &b.windows[idx]
	had := w.kbd_focused
	w.kbd_focused = false
	b.keyboard_focus = -1
	if b.repeat_window == idx {
		b.repeat_window = -1
	}
	if !set_repeat(b, false) {
		return false
	}
	if w.ime_active && !ime_disable_window(b, idx) {
		return false
	}
	if had {
		return queue_push(b, Event(Focus_Changed{window = w.handle, gained = false}))
	}
	return true
}

@(private, require_results)
keyboard_event :: proc(b: ^Linux_Backend, ev: ^wayland.Event) -> bool {
	switch ev.opcode {
	case WL_KEYBOARD_EVENT_KEYMAP:
		return keyboard_keymap_event(b, ev)
	case WL_KEYBOARD_EVENT_ENTER:
		return keyboard_enter_event(b, ev)
	case WL_KEYBOARD_EVENT_LEAVE:
		return keyboard_leave_event(b, ev)
	case WL_KEYBOARD_EVENT_KEY:
		serial, ok1 := arg_uint(ev)
		time_ms, ok2 := arg_uint(ev)
		code, ok3 := arg_uint(ev)
		state, ok4 := arg_uint(ev)
		if !ok1 || !ok2 || !ok3 || !ok4 {
			return false
		}
		idx := b.keyboard_focus
		if idx < 0 {
			return true
		}
		w := &b.windows[idx]
		pressed := state == INPUT_STATE_PRESSED
		sym, text := xkb.key(&b.xkb, code, b.key_buf[:])
		b.last_key_serial = serial
		emit_key(b, w, code, serial, time_ms, pressed, false, sym, text)
		if pressed {
			if sym != xkb.KEY_RETURN && sym != xkb.KEY_KP_ENTER && sym != xkb.KEY_ESCAPE && sym != xkb.KEY_TAB && sym != xkb.KEY_ISO_LEFT_TAB {
				b.repeat_key = code
				b.repeat_window = idx
				return set_repeat(b, true)
			}
		} else if b.repeating && code == b.repeat_key && b.repeat_window == idx {
			b.repeat_window = -1
			return set_repeat(b, false)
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
		xkb.update_mods(&b.xkb, depressed, latched, locked, group)
		return true
	case WL_KEYBOARD_EVENT_REPEAT_INFO:
		rate, ok1 := arg_int(ev)
		delay, ok2 := arg_int(ev)
		if !ok1 || !ok2 {
			return false
		}
		b.repeat_rate = max(rate, 0)
		b.repeat_delay = max(delay, 0)
		if b.repeating {
			return set_repeat(b, true)
		}
		return true
	case:
		return true
	}
}
