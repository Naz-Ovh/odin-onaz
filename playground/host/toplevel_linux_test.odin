#+build linux

package host

import "core:testing"
import "onaz:gfx/canvas"
import "onaz:platform/linux/wayland"

@(test)
test_toplevel_wire_messages :: proc(t: ^testing.T) {
	m: wayland.Message
	build_move_message(&m, 11, 9, 777)
	_ = wayland.message_finish(&m)
	obj, opcode, size, err := wayland.decode_header(m.buf[:m.len])
	testing.expect(t, err == .None && obj == 11 && opcode == 5 && size == 16, "move header")
	r := wayland.Arg_Reader{body = m.buf[8:m.len]}
	seat, e1 := wayland.read_object(&r)
	serial, e2 := wayland.read_uint(&r)
	testing.expect(t, e1 == .None && e2 == .None && seat == 9 && serial == 777, "move args seat+serial")

	m2: wayland.Message
	build_resize_message(&m2, 11, 9, 778, EDGE_TOP | EDGE_LEFT)
	_ = wayland.message_finish(&m2)
	obj2, opcode2, size2, err2 := wayland.decode_header(m2.buf[:m2.len])
	testing.expect(t, err2 == .None && obj2 == 11 && opcode2 == 6 && size2 == 20, "resize header")
	r2 := wayland.Arg_Reader{body = m2.buf[8:m2.len]}
	seat2, f1 := wayland.read_object(&r2)
	serial2, f2 := wayland.read_uint(&r2)
	edges, f3 := wayland.read_uint(&r2)
	testing.expect(t, f1 == .None && f2 == .None && f3 == .None, "resize args decode")
	testing.expect_value(t, seat2, u32(9))
	testing.expect_value(t, serial2, u32(778))
	testing.expect_value(t, edges, u32(EDGE_TOP | EDGE_LEFT))

	m3: wayland.Message
	build_set_mode_message(&m3, 13, DECORATION_MODE_CLIENT_SIDE)
	_ = wayland.message_finish(&m3)
	obj3, opcode3, _, err3 := wayland.decode_header(m3.buf[:m3.len])
	testing.expect(t, err3 == .None && obj3 == 13 && opcode3 == 1, "set_mode header opcode1")
	r3 := wayland.Arg_Reader{body = m3.buf[8:m3.len]}
	mode, e3 := wayland.read_uint(&r3)
	testing.expect(t, e3 == .None && mode == DECORATION_MODE_CLIENT_SIDE, "set_mode arg")

	m4: wayland.Message
	build_pair_message(&m4, 11, XDG_TOPLEVEL_REQUEST_SET_MAX_SIZE, 800, 600)
	_ = wayland.message_finish(&m4)
	_, opcode4, _, err4 := wayland.decode_header(m4.buf[:m4.len])
	testing.expect(t, err4 == .None && opcode4 == 7, "set_max_size opcode7")
}

@(test)
test_custom_titlebar_negotiation :: proc(t: ^testing.T) {
	h: Host
	testing.expect(t, !custom_titlebar(&h), "zero host not custom")
	h.opened = true
	testing.expect(t, custom_titlebar(&h), "no decoration object is custom")
	h.decoration = 5
	h.decoration_mode = DECORATION_MODE_SERVER_SIDE
	testing.expect(t, !custom_titlebar(&h), "server mode is native")
	h.decoration_mode = DECORATION_MODE_CLIENT_SIDE
	testing.expect(t, custom_titlebar(&h), "client mode is custom")
	h.decoration_mode = 0
	testing.expect(t, custom_titlebar(&h), "none mode is custom")
}

@(test)
test_window_control_guards :: proc(t: ^testing.T) {
	h: Host
	testing.expect(t, !toggle_maximize(&h), "zero toggle declines")
	testing.expect(t, !minimize(&h), "zero minimize declines")
	testing.expect(t, !maximized(&h), "zero maximized false")
	h.opened = true
	h.toplevel = 11
	h.resizable = false
	testing.expect(t, !toggle_maximize(&h), "fixed toggle declines")
	h.resizable = true
	h.maximized = true
	testing.expect(t, maximized(&h), "maximized reports configure state")
	h2: Host
	h2.opened = true
	testing.expect(t, !minimize(&h2), "minimize needs a toplevel")
	set_drag_region(&h, {5, 6, -10, 40})
	testing.expect_value(t, h.drag_rect.w, i32(0))
	testing.expect_value(t, h.drag_rect.h, i32(40))
	set_drag_region(&h, {0, 0, 300, 36})
	testing.expect_value(t, h.drag_rect, canvas.Rect{0, 0, 300, 36})
}
