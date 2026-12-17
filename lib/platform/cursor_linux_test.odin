#+build linux

package platform

import "core:testing"
import "onaz:platform/linux/wayland"

@(test)
test_set_shape_message_wire :: proc(t: ^testing.T) {
	m: wayland.Message
	build_set_shape_message(&m, 42, 777, SHAPE_POINTER)
	_ = wayland.message_finish(&m)
	obj, opcode, size, err := wayland.decode_header(m.buf[:m.len])
	testing.expect(t, err == .None, "header decodes")
	testing.expect_value(t, obj, u32(42))
	testing.expect_value(t, opcode, u16(1))
	testing.expect_value(t, size, 16)
	r := wayland.Arg_Reader{body = m.buf[8:m.len]}
	serial, e1 := wayland.read_uint(&r)
	shape, e2 := wayland.read_uint(&r)
	testing.expect(t, e1 == .None && e2 == .None, "args decode")
	testing.expect_value(t, serial, u32(777))
	testing.expect_value(t, shape, u32(SHAPE_POINTER))
}

@(test)
test_cursor_dedupe_and_reentry :: proc(t: ^testing.T) {
	b: Linux_Backend
	w: Linux_Window
	testing.expect(t, !cursor_needs_send(&b, SHAPE_POINTER, 0), "serial 0 never sends")
	testing.expect(t, cursor_needs_send(&b, SHAPE_POINTER, 99), "first send needed")
	b.cursor_sent_valid = true
	b.cursor_shape_sent = SHAPE_POINTER
	b.cursor_serial_sent = 99
	testing.expect(t, !cursor_needs_send(&b, SHAPE_POINTER, 99), "same shape+serial deduped")
	testing.expect(t, cursor_needs_send(&b, SHAPE_TEXT, 99), "shape change sends")
	testing.expect(t, cursor_needs_send(&b, SHAPE_POINTER, 100), "reentry new serial sends")
	w.enter_serial = 99
	note_pointer_leave(&b, &w)
	testing.expect_value(t, w.enter_serial, u32(0))
	testing.expect(t, !b.cursor_sent_valid, "leave invalidates cache")
	testing.expect(t, cursor_needs_send(&b, SHAPE_POINTER, 100), "after leave resends")
	testing.expect_value(t, fallback_slot(SHAPE_POINTER), 1)
	testing.expect_value(t, fallback_slot(SHAPE_DEFAULT), 0)
	testing.expect_value(t, fallback_slot(SHAPE_NW_RESIZE), 9)
	testing.expect_value(t, fallback_slot(SHAPE_COL_RESIZE), 12)
	testing.expect_value(t, fallback_slot(SHAPE_ROW_RESIZE), 13)
	testing.expect_value(t, fallback_shape(12), u32(SHAPE_COL_RESIZE))
	testing.expect_value(t, fallback_shape(13), u32(SHAPE_ROW_RESIZE))
}
