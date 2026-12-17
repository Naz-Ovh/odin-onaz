#+build linux

package platform

import "core:testing"
import "onaz:platform/linux/xkb"

@(test)
test_repeat_space_tab_and_text :: proc(t: ^testing.T) {
	b: Linux_Backend
	w: Linux_Window
	w.handle = make_window_handle(1, 0)
	testing.expect(t, !repeat_emits_key(0x20), "space repeat has no key")
	testing.expect(t, !repeat_emits_key(xkb.KEY_TAB), "tab repeat has no key")
	testing.expect(t, !repeat_emits_key(xkb.KEY_ISO_LEFT_TAB), "shift-tab repeat has no key")
	testing.expect(t, repeat_emits_key(xkb.KEY_BACKSPACE), "backspace repeats")
	testing.expect(t, repeat_emits_key(xkb.KEY_LEFT), "arrows repeat")
	emit_key(&b, &w, 30, 7, 100, true, false, 0x20, " ")
	testing.expect_value(t, b.queue_count, 2)
	ev1, _ := queue_pop(&b)
	k1, is_key := ev1.(Key)
	testing.expect(t, is_key && k1.code == .Space && k1.pressed && k1.text == " ", "initial space emits key with text")
	ev2, _ := queue_pop(&b)
	txt, is_text := ev2.(Text_Input)
	testing.expect(t, is_text && txt.text == " ", "initial space emits text")
	emit_key(&b, &w, 30, 0, 130, true, true, 0x20, " ")
	testing.expect_value(t, b.queue_count, 1)
	ev3, _ := queue_pop(&b)
	_, is_text3 := ev3.(Text_Input)
	testing.expect(t, is_text3, "repeated space is text only")
	emit_key(&b, &w, 15, 0, 160, true, true, xkb.KEY_TAB, "")
	emit_key(&b, &w, 15, 0, 160, true, true, xkb.KEY_ISO_LEFT_TAB, "")
	testing.expect_value(t, b.queue_count, 0)
	emit_key(&b, &w, 22, 0, 190, true, true, xkb.KEY_BACKSPACE, "")
	emit_key(&b, &w, 113, 0, 220, true, true, xkb.KEY_LEFT, "")
	testing.expect_value(t, b.queue_count, 2)
	_, _ = queue_pop(&b)
	_, _ = queue_pop(&b)
	_ = queue_push_move(&b, Pointer_Move{window = w.handle, x = 1, y = 2})
	_ = queue_push_move(&b, Pointer_Move{window = w.handle, x = 3, y = 4})
	testing.expect_value(t, b.queue_count, 1)
	ev4, _ := queue_pop(&b)
	mv, is_move := ev4.(Pointer_Move)
	testing.expect(t, is_move && mv.x == 3 && mv.y == 4, "moves coalesce to latest")
}

@(test)
test_emit_plain_a_key_and_text :: proc(t: ^testing.T) {
	b: Linux_Backend
	w: Linux_Window
	w.handle = make_window_handle(1, 0)
	emit_key(&b, &w, 38, 9, 100, true, false, 0x61, "a")
	testing.expect_value(t, b.queue_count, 2)
	ev, _ := queue_pop(&b)
	k, is_key := ev.(Key)
	testing.expect(t, is_key && k.code == .A && k.pressed && k.text == "a", "plain a emits platform Key A with text")
	ev2, _ := queue_pop(&b)
	txt, is_text := ev2.(Text_Input)
	testing.expect(t, is_text && txt.text == "a", "plain a emits text")
	emit_key(&b, &w, 38, 10, 200, true, false, 0x41, "A")
	_, _ = queue_pop(&b)
	ev3, _ := queue_pop(&b)
	txt2, is_text2 := ev3.(Text_Input)
	testing.expect(t, is_text2 && txt2.text == "A", "plain shift+A emits text only after its Key")
}
