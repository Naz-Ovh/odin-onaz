#+build linux

package platform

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
	w: Linux_Window
	w.pointer_x = 50
	w.pointer_y = 20
	drag_press_begin(&w, 42, 1000)
	testing.expect(t, w.drag_pending && !w.drag_active, "press is pending only")
	testing.expect_value(t, w.drag_serial, u32(42))
	testing.expect_value(t, w.gesture_button, u32(BUTTON_LEFT))
	w.pointer_x = 53
	testing.expect(t, !drag_should_start(&w), "3px does not start drag")
	w.pointer_x = 54
	testing.expect(t, drag_should_start(&w), "4px starts drag")
	w.drag_active = true
	w.drag_pending = false
	was := drag_release(&w)
	testing.expect(t, was && !w.drag_active && !w.has_last_click, "activated drag release clears click")
	drag_press_begin(&w, 43, 2000)
	was2 := drag_release(&w)
	testing.expect(t, was2 && w.has_last_click, "stationary release commits click")
	testing.expect_value(t, w.last_click_time, u32(2000))
	testing.expect(t, double_click_at(&w, 2400, w.last_click_x, w.last_click_y), "second click within 500ms")
	testing.expect(t, !double_click_at(&w, 2601, w.last_click_x, w.last_click_y), "second click after 500ms")
	testing.expect(t, !drag_release(&w), "release with no drag is false")
}
