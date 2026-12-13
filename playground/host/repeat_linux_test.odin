#+build linux

package host

import "core:testing"
import "onaz:ui"
import "onaz:platform/linux/xkb"

@(test)
test_repeat_space_tab_and_text :: proc(t: ^testing.T) {
	h: Host
	testing.expect(t, !repeat_emits_key(0x20), "space repeat has no key")
	testing.expect(t, !repeat_emits_key(xkb.KEY_TAB), "tab repeat has no key")
	testing.expect(t, !repeat_emits_key(xkb.KEY_ISO_LEFT_TAB), "shift-tab repeat has no key")
	testing.expect(t, repeat_emits_key(xkb.KEY_BACKSPACE), "backspace repeats")
	testing.expect(t, repeat_emits_key(xkb.KEY_LEFT), "arrows repeat")
	emit_key(&h, 0x20, true, " ", false)
	testing.expect_value(t, h.queue_count, 2)
	ev1, _ := queue_pop(&h)
	k1, is_key := ev1.input.(ui.Key)
	testing.expect(t, is_key && k1.code == .Space && k1.down, "initial space emits key")
	ev2, _ := queue_pop(&h)
	txt, is_text := ev2.input.(ui.Text_Input)
	testing.expect(t, is_text && string(txt.bytes) == " ", "initial space emits text")
	emit_key(&h, 0x20, true, " ", true)
	testing.expect_value(t, h.queue_count, 1)
	ev3, _ := queue_pop(&h)
	_, is_text3 := ev3.input.(ui.Text_Input)
	testing.expect(t, is_text3, "repeated space is text only")
	emit_key(&h, xkb.KEY_TAB, true, "", true)
	emit_key(&h, xkb.KEY_ISO_LEFT_TAB, true, "", true)
	testing.expect_value(t, h.queue_count, 0)
	emit_key(&h, xkb.KEY_BACKSPACE, true, "", true)
	emit_key(&h, xkb.KEY_LEFT, true, "", true)
	testing.expect_value(t, h.queue_count, 2)
	_, _ = queue_pop(&h)
	_, _ = queue_pop(&h)
	_ = queue_push_move(&h, ui.Pointer_Move{x = 1, y = 2})
	_ = queue_push_move(&h, ui.Pointer_Move{x = 3, y = 4})
	testing.expect_value(t, h.queue_count, 1)
	ev4, _ := queue_pop(&h)
	mv, is_move := ev4.input.(ui.Pointer_Move)
	testing.expect(t, is_move && mv.x == 3 && mv.y == 4, "moves coalesce to latest")
}

@(test)
test_emit_plain_a_is_text_only :: proc(t: ^testing.T) {
	h: Host
	emit_key(&h, 0x61, true, "a", false)
	testing.expect_value(t, h.queue_count, 1)
	ev, _ := queue_pop(&h)
	txt, is_text := ev.input.(ui.Text_Input)
	testing.expect(t, is_text && string(txt.bytes) == "a", "plain a emits text only, no key")
	emit_key(&h, 0x41, true, "A", false)
	testing.expect_value(t, h.queue_count, 1)
	ev2, _ := queue_pop(&h)
	txt2, is_text2 := ev2.input.(ui.Text_Input)
	testing.expect(t, is_text2 && string(txt2.bytes) == "A", "plain shift+A emits text only")
}
