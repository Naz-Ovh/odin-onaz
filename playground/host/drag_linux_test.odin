#+build linux

package host

import "core:testing"

@(test)
test_move_cursor_desktop_list :: proc(t: ^testing.T) {
	testing.expect(t, desktop_owns_move_cursor("ubuntu:GNOME"))
	testing.expect(t, desktop_owns_move_cursor("GNOME:GNOME-Classic"))
	testing.expect(t, !desktop_owns_move_cursor("KDE"))
	testing.expect(t, !desktop_owns_move_cursor("NOTGNOME"))
	testing.expect(t, !desktop_owns_move_cursor(""))
}

@(test)
test_drag_threshold_state_machine :: proc(t: ^testing.T) {
	h: Host
	h.pointer_x = 50
	h.pointer_y = 20
	drag_press_begin(&h, 42, 1000)
	testing.expect(t, h.drag_pending && !h.drag_active, "press is pending only")
	testing.expect_value(t, h.drag_serial, u32(42))
	testing.expect_value(t, h.gesture_button, u32(BUTTON_LEFT))
	h.pointer_x = 53
	testing.expect(t, !drag_should_start(&h), "3px does not start drag")
	h.pointer_x = 54
	testing.expect(t, drag_should_start(&h), "4px starts drag")
	h.drag_active = true
	h.drag_pending = false
	was := drag_release(&h)
	testing.expect(t, was && !h.drag_active && !h.has_last_click, "activated drag release clears click")
	drag_press_begin(&h, 43, 2000)
	was2 := drag_release(&h)
	testing.expect(t, was2 && h.has_last_click, "stationary release commits click")
	testing.expect_value(t, h.last_click_time, u32(2000))
	testing.expect(t, double_click_at(&h, 2400, h.last_click_x, h.last_click_y), "second click within 500ms")
	testing.expect(t, !double_click_at(&h, 2601, h.last_click_x, h.last_click_y), "second click after 500ms")
	testing.expect(t, !drag_release(&h), "release with no drag is false")
}
