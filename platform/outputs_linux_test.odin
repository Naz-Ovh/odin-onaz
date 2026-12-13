#+build linux

package platform

import "core:testing"
import "onaz:platform/linux/wayland"

// Synthetic wire-event helpers shared by the Linux handler
// tests: build a request-shaped Message, then present its body
// as an incoming event for the handler under test.
make_event :: proc(m: ^wayland.Message, object: u32, opcode: u16) -> wayland.Event {
	_ = wayland.message_finish(m)
	return {object = object, opcode = opcode, args = {body = m.buf[8:m.len]}}
}

fake_window :: proc(b: ^Linux_Backend, idx: int, surface: u32) -> Window_Handle {
	w := &b.windows[idx]
	w^ = {}
	w.occupied = true
	w.surface = surface
	w.scale = SCALE120_1X
	w.pending_scale = SCALE120_1X
	w.current_idx = -1
	w.parent_idx = -1
	w.handle = make_window_handle(1, u32(idx))
	return w.handle
}

fake_backend_focus :: proc(b: ^Linux_Backend) {
	b.pointer_focus = -1
	b.keyboard_focus = -1
	b.ti_window = -1
	b.touch_window = -1
	b.swipe_window = -1
	b.pinch_window = -1
}

// Output scale selection rules (A5 precedence): fractional scale
// wins over preferred_buffer_scale, which wins over the output
// integer scale, which wins over staying put. Bogus candidates
// never win.
@(test)
test_effective_scale120_rules :: proc(t: ^testing.T) {
	testing.expect_value(t, effective_scale120(true, 180, true, 240, 2, 120), u32(180))
	testing.expect_value(t, effective_scale120(true, 180, false, 0, 0, 120), u32(180))
	testing.expect_value(t, effective_scale120(false, 0, true, 240, 1, 120), u32(240))
	testing.expect_value(t, effective_scale120(false, 0, false, 0, 2, 120), u32(240))
	testing.expect_value(t, effective_scale120(false, 0, false, 0, 1, 240), u32(120))
	testing.expect_value(t, effective_scale120(false, 0, false, 0, 0, 150), u32(150))
	testing.expect_value(t, effective_scale120(false, 0, false, 0, 0, 0), u32(120))
	testing.expect_value(t, effective_scale120(true, 9999, true, 240, 1, 120), u32(240))
	testing.expect_value(t, effective_scale120(true, 0, true, 9999, 3, 120), u32(360))
	testing.expect_value(t, effective_scale120(false, 0, true, 0, 0, 120), u32(120))
	testing.expect_value(t, effective_scale120(false, 0, false, 0, 99, 120), u32(120))
}

@(test)
test_output_event_tracking :: proc(t: ^testing.T) {
	b: Linux_Backend
	fake_backend_focus(&b)
	entry := &b.outputs[0]
	entry^ = {occupied = true, object = 42, global_name = 7, version = 4, scale = 1}

	m: wayland.Message
	wayland.message_begin(&m, 42, wayland.WL_OUTPUT_EVENT_GEOMETRY)
	wayland.put_int(&m, 1920)
	wayland.put_int(&m, 0)
	wayland.put_int(&m, 597)
	wayland.put_int(&m, 336)
	wayland.put_int(&m, 2)
	wayland.put_string(&m, "ACME")
	wayland.put_string(&m, "Big Panel")
	wayland.put_int(&m, 0)
	ev := make_event(&m, 42, wayland.WL_OUTPUT_EVENT_GEOMETRY)
	testing.expect(t, output_event(&b, entry, &ev), "geometry parses")
	testing.expect(t, entry.x == 1920 && entry.y == 0, "logical position tracked")

	m2: wayland.Message
	wayland.message_begin(&m2, 42, wayland.WL_OUTPUT_EVENT_MODE)
	wayland.put_uint(&m2, wayland.WL_OUTPUT_MODE_CURRENT)
	wayland.put_int(&m2, 3840)
	wayland.put_int(&m2, 2160)
	wayland.put_int(&m2, 60000)
	ev2 := make_event(&m2, 42, wayland.WL_OUTPUT_EVENT_MODE)
	testing.expect(t, output_event(&b, entry, &ev2), "mode parses")
	testing.expect(t, entry.mode_w == 3840 && entry.mode_h == 2160, "current mode tracked")

	m3: wayland.Message
	wayland.message_begin(&m3, 42, wayland.WL_OUTPUT_EVENT_NAME)
	wayland.put_string(&m3, "HDMI-A-1")
	ev3 := make_event(&m3, 42, wayland.WL_OUTPUT_EVENT_NAME)
	testing.expect(t, output_event(&b, entry, &ev3), "name parses")
	testing.expect(t, entry.name_len == 8 && string(entry.name[:entry.name_len]) == "HDMI-A-1", "name tracked")

	m4: wayland.Message
	wayland.message_begin(&m4, 42, wayland.WL_OUTPUT_EVENT_SCALE)
	wayland.put_int(&m4, 2)
	ev4 := make_event(&m4, 42, wayland.WL_OUTPUT_EVENT_SCALE)
	testing.expect(t, output_event(&b, entry, &ev4), "scale parses")
	testing.expect_value(t, entry.scale, i32(2))

	m5: wayland.Message
	wayland.message_begin(&m5, 42, wayland.WL_OUTPUT_EVENT_SCALE)
	wayland.put_int(&m5, 99)
	ev5 := make_event(&m5, 42, wayland.WL_OUTPUT_EVENT_SCALE)
	testing.expect(t, output_event(&b, entry, &ev5), "bogus scale ignored, not fatal")
	testing.expect_value(t, entry.scale, i32(2))
}

// A surface enter on a 2x output moves an unconfigured window to
// the output scale; a fractional scale then wins over the output
// and is not displaced by later output scale changes.
@(test)
test_surface_enter_output_scale :: proc(t: ^testing.T) {
	b: Linux_Backend
	fake_backend_focus(&b)
	h := fake_window(&b, 0, 10)
	entry := &b.outputs[0]
	entry^ = {occupied = true, object = 42, global_name = 7, version = 4, scale = 2}
	w := &b.windows[0]

	m: wayland.Message
	wayland.message_begin(&m, 10, WL_SURFACE_EVENT_ENTER)
	wayland.put_object(&m, 42)
	ev := make_event(&m, 10, WL_SURFACE_EVENT_ENTER)
	testing.expect(t, handle_surface_wire(&b, 0, &ev), "surface enter handled")
	testing.expect(t, w.output_obj == 42, "current output recorded")
	testing.expect_value(t, w.scale, u32(240))
	testing.expect(t, b.queue_count == 0, "unconfigured scale switch queues nothing")

	w.fractional_seen = true
	w.fractional_scale = 180
	testing.expect(t, refresh_window_scale(&b, w), "fractional refresh")
	testing.expect_value(t, w.scale, u32(180))

	m2: wayland.Message
	wayland.message_begin(&m2, 42, wayland.WL_OUTPUT_EVENT_SCALE)
	wayland.put_int(&m2, 1)
	ev2 := make_event(&m2, 42, wayland.WL_OUTPUT_EVENT_SCALE)
	testing.expect(t, output_event(&b, entry, &ev2), "output scale change handled")
	testing.expect_value(t, w.scale, u32(180))
	testing.expect_value(t, w.handle, h)
}

@(test)
test_output_remove_by_name :: proc(t: ^testing.T) {
	b: Linux_Backend
	fake_backend_focus(&b)
	_ = fake_window(&b, 0, 10)
	b.windows[0].output_obj = 42
	b.outputs[0] = {occupied = true, object = 42, global_name = 7, version = 4, scale = 2}
	testing.expect(t, output_remove_by_name(&b, 7), "remove handled")
	testing.expect(t, !b.outputs[0].occupied, "slot cleared")
	testing.expect(t, b.windows[0].output_obj == 0, "window loses current output")
	testing.expect(t, output_remove_by_name(&b, 99), "unknown name is a no-op")
}

// Two fake windows: keyboard enter/leave and pointer motion are
// routed by surface/focus to the right window (A5 multi-window
// audit). The cursor cache is pre-seeded so the pointer-enter
// path needs no compositor connection.
@(test)
test_two_window_focus_routing :: proc(t: ^testing.T) {
	b: Linux_Backend
	fake_backend_focus(&b)
	h0 := fake_window(&b, 0, 10)
	h1 := fake_window(&b, 1, 11)
	b.cursor_sent_valid = true
	b.cursor_shape_sent = SHAPE_DEFAULT
	b.cursor_serial_sent = 555

	keyboard_enter :: proc(b: ^Linux_Backend, surface: u32, serial: u32) -> bool {
		m: wayland.Message
		wayland.message_begin(&m, 5, WL_KEYBOARD_EVENT_ENTER)
		wayland.put_uint(&m, serial)
		wayland.put_object(&m, surface)
		wayland.put_array(&m, nil)
		ev := make_event(&m, 5, WL_KEYBOARD_EVENT_ENTER)
		return keyboard_enter_event(b, &ev)
	}

	testing.expect(t, keyboard_enter(&b, 10, 100), "keyboard enter window 0")
	testing.expect(t, b.keyboard_focus == 0 && b.windows[0].kbd_focused, "focus on window 0")
	ev, ok := queue_pop(&b)
	fc, is_fc := ev.(Focus_Changed)
	testing.expect(t, ok && is_fc && fc.window == h0 && fc.gained, "gained event for window 0")

	testing.expect(t, keyboard_enter(&b, 11, 101), "keyboard enter window 1")
	testing.expect(t, b.keyboard_focus == 1 && b.windows[1].kbd_focused && !b.windows[0].kbd_focused, "focus moves, stale flag cleared")
	ev_a, oka := queue_pop(&b)
	lost, is_lost := ev_a.(Focus_Changed)
	testing.expect(t, oka && is_lost && lost.window == h0 && !lost.gained, "lost event for window 0")
	ev_b, okb := queue_pop(&b)
	gained, is_gained := ev_b.(Focus_Changed)
	testing.expect(t, okb && is_gained && gained.window == h1 && gained.gained, "gained event for window 1")

	m: wayland.Message
	wayland.message_begin(&m, 6, WL_POINTER_EVENT_ENTER)
	wayland.put_uint(&m, 555)
	wayland.put_object(&m, 11)
	wayland.put_int(&m, 256)
	wayland.put_int(&m, 512)
	evp := make_event(&m, 6, WL_POINTER_EVENT_ENTER)
	testing.expect(t, pointer_enter_event(&b, &evp), "pointer enter window 1")
	testing.expect(t, b.pointer_focus == 1, "pointer focus on window 1")
	ev_m, okm := queue_pop(&b)
	mv, is_mv := ev_m.(Pointer_Move)
	testing.expect(t, okm && is_mv && mv.window == h1 && mv.x == 1 && mv.y == 2, "enter queues move for window 1")

	m2: wayland.Message
	wayland.message_begin(&m2, 6, WL_POINTER_EVENT_MOTION)
	wayland.put_uint(&m2, 10)
	wayland.put_int(&m2, 512)
	wayland.put_int(&m2, 768)
	evm := make_event(&m2, 6, WL_POINTER_EVENT_MOTION)
	testing.expect(t, pointer_event(&b, &evm), "pointer motion handled")
	ev_m2, okm2 := queue_pop(&b)
	mv2, is_mv2 := ev_m2.(Pointer_Move)
	testing.expect(t, okm2 && is_mv2 && mv2.window == h1 && mv2.x == 2 && mv2.y == 3, "motion routed to pointer-focus window")

	m3: wayland.Message
	wayland.message_begin(&m3, 6, WL_POINTER_EVENT_BUTTON)
	wayland.put_uint(&m3, 556)
	wayland.put_uint(&m3, 11)
	wayland.put_uint(&m3, BUTTON_RIGHT)
	wayland.put_uint(&m3, INPUT_STATE_PRESSED)
	evb := make_event(&m3, 6, WL_POINTER_EVENT_BUTTON)
	testing.expect(t, pointer_event(&b, &evb), "pointer button handled")
	ev_b2, okb2 := queue_pop(&b)
	btn, is_btn := ev_b2.(Pointer_Button)
	testing.expect(t, okb2 && is_btn && btn.window == h1 && btn.button == .Right && btn.pressed, "button routed to pointer-focus window")

	_, empty := queue_pop(&b)
	testing.expect(t, !empty, "queue drained")
	testing.expect_value(t, window_idx_for_surface(&b, 10), 0)
	testing.expect_value(t, window_idx_for_surface(&b, 11), 1)
	testing.expect_value(t, window_idx_for_surface(&b, 99), -1)
}