#+build linux

package platform

import "core:sys/linux"
import "core:testing"
import "onaz:platform/linux/wayland"

// Wire builders for scripted text-input-v3 events. The caller
// keeps the Message alive while the handler runs (event arg
// views point into it), exactly like the connection input buffer.
build_ime_preedit :: proc(m: ^wayland.Message, text: string, cb, ce: i32) {
	wayland.message_begin(m, 99, wayland.ZWP_TEXT_INPUT_V3_EVENT_PREEDIT_STRING)
	wayland.put_string(m, text)
	wayland.put_int(m, cb)
	wayland.put_int(m, ce)
}

build_ime_commit :: proc(m: ^wayland.Message, text: string) {
	wayland.message_begin(m, 99, wayland.ZWP_TEXT_INPUT_V3_EVENT_COMMIT_STRING)
	wayland.put_string(m, text)
}

build_ime_done :: proc(m: ^wayland.Message, serial: u32) {
	wayland.message_begin(m, 99, wayland.ZWP_TEXT_INPUT_V3_EVENT_DONE)
	wayland.put_uint(m, serial)
}

build_ime_delete :: proc(m: ^wayland.Message, before, after: u32) {
	wayland.message_begin(m, 99, wayland.ZWP_TEXT_INPUT_V3_EVENT_DELETE_SURROUNDING_TEXT)
	wayland.put_uint(m, before)
	wayland.put_uint(m, after)
}

// Scripted text-input-v3 wire sequences -> contract events. The
// fake backend has one window with IME active; events stage as
// pending and apply on done, in protocol order.
@(test)
test_ime_event_sequence_preedit_commit :: proc(t: ^testing.T) {
	b: Linux_Backend
	fake_backend_focus(&b)
	h := fake_window(&b, 0, 10)
	b.text_input = 99
	b.ti_window = 0
	b.ti_commit_count = 3
	b.windows[0].ime_active = true
	b.windows[0].want_text_input = true

	m: wayland.Message
	build_ime_preedit(&m, "kon", 1, 3)
	ev := make_event(&m, 99, wayland.ZWP_TEXT_INPUT_V3_EVENT_PREEDIT_STRING)
	testing.expect(t, ime_event(&b, &ev), "preedit parses")
	_, early := queue_pop(&b)
	testing.expect(t, !early, "pending preedit emits nothing before done")

	build_ime_done(&m, 3)
	ev_done := make_event(&m, 99, wayland.ZWP_TEXT_INPUT_V3_EVENT_DONE)
	testing.expect(t, ime_event(&b, &ev_done), "done parses")
	ev1, ok1 := queue_pop(&b)
	pre, is_pre := ev1.(Ime_Preedit)
	testing.expect(t, ok1 && is_pre && pre.window == h && pre.text == "kon" && pre.cursor_begin == 1 && pre.cursor_end == 3, "preedit applied on done")
	testing.expect(t, b.ti_serial_mismatches == 0 && b.ti_last_done_serial == 3, "done serial matched commit count")

	build_ime_commit(&m, "kon")
	ev_com := make_event(&m, 99, wayland.ZWP_TEXT_INPUT_V3_EVENT_COMMIT_STRING)
	testing.expect(t, ime_event(&b, &ev_com), "commit parses")
	build_ime_done(&m, 3)
	ev_done2 := make_event(&m, 99, wayland.ZWP_TEXT_INPUT_V3_EVENT_DONE)
	testing.expect(t, ime_event(&b, &ev_done2), "done parses")
	ev_a, oka := queue_pop(&b)
	clear, is_clear := ev_a.(Ime_Preedit)
	testing.expect(t, oka && is_clear && clear.window == h && clear.text == "" && clear.cursor_begin == -1 && clear.cursor_end == -1, "old preedit cleared before commit")
	ev_b, okb := queue_pop(&b)
	com, is_com := ev_b.(Ime_Commit)
	testing.expect(t, okb && is_com && com.window == h && com.text == "kon", "commit applied after clear")

	// delete_surrounding_text: no contract event exists, so the
	// deletion is dropped and counted, and nothing is emitted.
	build_ime_delete(&m, 2, 3)
	ev_del := make_event(&m, 99, wayland.ZWP_TEXT_INPUT_V3_EVENT_DELETE_SURROUNDING_TEXT)
	testing.expect(t, ime_event(&b, &ev_del), "delete parses")
	build_ime_done(&m, 3)
	ev_done3 := make_event(&m, 99, wayland.ZWP_TEXT_INPUT_V3_EVENT_DONE)
	testing.expect(t, ime_event(&b, &ev_done3), "done parses")
	_, after_del := queue_pop(&b)
	testing.expect(t, !after_del, "delete emits no contract event")
	testing.expect(t, b.ti_dropped_deletes == 1 && b.ti_dropped_bytes == 5, "dropped deletion counted")

	// A mismatched done serial still applies (per protocol) and
	// is counted.
	build_ime_preedit(&m, "a", 1, 1)
	ev_p2 := make_event(&m, 99, wayland.ZWP_TEXT_INPUT_V3_EVENT_PREEDIT_STRING)
	testing.expect(t, ime_event(&b, &ev_p2), "preedit parses")
	build_ime_done(&m, 99)
	ev_done4 := make_event(&m, 99, wayland.ZWP_TEXT_INPUT_V3_EVENT_DONE)
	testing.expect(t, ime_event(&b, &ev_done4), "mismatched done parses")
	ev_c, okc := queue_pop(&b)
	pre_c, is_pre_c := ev_c.(Ime_Preedit)
	testing.expect(t, okc && is_pre_c && pre_c.text == "a", "mismatched done still applies")
	testing.expect(t, b.ti_serial_mismatches == 1 && b.ti_last_done_serial == 99, "mismatch counted")

	// A fresh preedit with no commit/delete replaces directly,
	// with no empty clear in between.
	build_ime_preedit(&m, "ab", 2, 2)
	ev_p3 := make_event(&m, 99, wayland.ZWP_TEXT_INPUT_V3_EVENT_PREEDIT_STRING)
	testing.expect(t, ime_event(&b, &ev_p3), "preedit parses")
	build_ime_done(&m, 3)
	ev_done5 := make_event(&m, 99, wayland.ZWP_TEXT_INPUT_V3_EVENT_DONE)
	testing.expect(t, ime_event(&b, &ev_done5), "done parses")
	ev_d, okd := queue_pop(&b)
	pre_d, is_pre_d := ev_d.(Ime_Preedit)
	testing.expect(t, okd && is_pre_d && pre_d.text == "ab" && pre_d.cursor_begin == 2, "preedit replaced")
	_, extra := queue_pop(&b)
	testing.expect(t, !extra, "no clear emitted on replace")

	// Split commit_string events append into one commit.
	build_ime_commit(&m, "he")
	ev_c1 := make_event(&m, 99, wayland.ZWP_TEXT_INPUT_V3_EVENT_COMMIT_STRING)
	testing.expect(t, ime_event(&b, &ev_c1), "commit part 1")
	build_ime_commit(&m, "llo")
	ev_c2 := make_event(&m, 99, wayland.ZWP_TEXT_INPUT_V3_EVENT_COMMIT_STRING)
	testing.expect(t, ime_event(&b, &ev_c2), "commit part 2")
	build_ime_done(&m, 3)
	ev_done6 := make_event(&m, 99, wayland.ZWP_TEXT_INPUT_V3_EVENT_DONE)
	testing.expect(t, ime_event(&b, &ev_done6), "done parses")
	ev_e, oke := queue_pop(&b)
	clear_e, is_clear_e := ev_e.(Ime_Preedit)
	testing.expect(t, oke && is_clear_e && clear_e.text == "", "preedit cleared before split commit")
	ev_f, okf := queue_pop(&b)
	com_f, is_com_f := ev_f.(Ime_Commit)
	testing.expect(t, okf && is_com_f && com_f.text == "hello", "split commits appended")
}

// Enter/leave routing plus enable-on-focus, over a socketpair so
// the connection flush succeeds headless. Manager/seat ids are
// faked; object creation goes through the real create_child.
@(test)
test_ime_enter_leave_and_enable :: proc(t: ^testing.T) {
	b: Linux_Backend
	fake_backend_focus(&b)
	_ = fake_window(&b, 0, 10)
	h1 := fake_window(&b, 1, 11)
	_ = h1

	pair: [2]linux.Fd
	testing.expect(t, linux.socketpair(.UNIX, .STREAM, .HOPOPT, &pair) == nil, "socketpair")
	defer _ = linux.close(pair[0])
	defer _ = linux.close(pair[1])
	b.conn.fd = pair[0]
	b.conn.open = true
	b.conn.next_id = 2
	b.conn.free_ids = make([dynamic]u32)
	defer delete(b.conn.free_ids)

	b.seat = 9
	b.text_input_manager = 55
	b.keyboard_focus = 1
	b.windows[1].want_text_input = true

	m: wayland.Message
	wayland.message_begin(&m, 99, wayland.ZWP_TEXT_INPUT_V3_EVENT_ENTER)
	wayland.put_object(&m, 11)
	ev := make_event(&m, 99, wayland.ZWP_TEXT_INPUT_V3_EVENT_ENTER)
	testing.expect(t, ime_event(&b, &ev), "enter handled")
	testing.expect(t, b.text_input != 0, "text-input object created on enable")
	testing.expect(t, b.windows[1].ime_active, "window 1 IME active after enter on focus")
	testing.expect(t, b.ti_window == 1, "text-input focus window recorded")
	testing.expect(t, b.ti_commit_count == 1, "enable committed once")

	m2: wayland.Message
	wayland.message_begin(&m2, 99, wayland.ZWP_TEXT_INPUT_V3_EVENT_LEAVE)
	wayland.put_object(&m2, 11)
	ev2 := make_event(&m2, 99, wayland.ZWP_TEXT_INPUT_V3_EVENT_LEAVE)
	testing.expect(t, ime_event(&b, &ev2), "leave handled")
	testing.expect(t, b.ti_window == -1 && !b.windows[1].ime_active, "leave clears IME state")
}

@(test)
test_ime_rect_logical_conversion :: proc(t: ^testing.T) {
	r := ime_rect_logical({120, 240, 120, 60}, 240)
	testing.expect(t, r.x == 60 && r.y == 120 && r.w == 60 && r.h == 30, "2x physical to logical")
	r1 := ime_rect_logical({10, 20, 30, 40}, 120)
	testing.expect(t, r1.x == 10 && r1.y == 20 && r1.w == 30 && r1.h == 40, "1x identity")
	r0 := ime_rect_logical({10, 20, 30, 40}, 0)
	testing.expect(t, r0.x == 10 && r0.w == 30, "bogus scale falls back to 1x")
	neg := ime_rect_logical({-240, 0, 120, 120}, 240)
	testing.expect(t, neg.x == -120 && neg.w == 60, "negative origin converts")
}

@(test)
test_cursor_rectangle_message_wire :: proc(t: ^testing.T) {
	m: wayland.Message
	build_cursor_rectangle_message(&m, 99, 60, 120, 60, 30)
	_ = wayland.message_finish(&m)
	obj, opcode, size, err := wayland.decode_header(m.buf[:m.len])
	testing.expect(t, err == .None && obj == 99 && opcode == wayland.ZWP_TEXT_INPUT_V3_REQUEST_SET_CURSOR_RECTANGLE && size == 24, "cursor rectangle header")
	r := wayland.Arg_Reader{body = m.buf[8:m.len]}
	x, e1 := wayland.read_int(&r)
	y, e2 := wayland.read_int(&r)
	w, e3 := wayland.read_int(&r)
	h, e4 := wayland.read_int(&r)
	testing.expect(t, e1 == .None && e2 == .None && e3 == .None && e4 == .None, "cursor rectangle args decode")
	testing.expect(t, x == 60 && y == 120 && w == 60 && h == 30, "cursor rectangle args")
}