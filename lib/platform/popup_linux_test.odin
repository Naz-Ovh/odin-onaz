#+build linux

package platform

import "core:testing"
import "onaz:platform/linux/wayland"

@(test)
test_popup_positioner_values :: proc(t: ^testing.T) {
	testing.expect_value(t, popup_anchor_value(.None), u32(0))
	testing.expect_value(t, popup_anchor_value(.Bottom), u32(2))
	testing.expect_value(t, popup_anchor_value(.Top_Right), u32(7))
	testing.expect_value(t, popup_anchor_value(.Bottom_Right), u32(8))
	testing.expect_value(t, popup_gravity_value(.None), u32(0))
	testing.expect_value(t, popup_gravity_value(.South_East), u32(8))
	testing.expect_value(t, popup_gravity_value(.North_West), u32(5))
	testing.expect_value(t, popup_gravity_value(.South), u32(2))
	testing.expect_value(t, popup_constraint_mask({}), u32(0))
	testing.expect_value(t, popup_constraint_mask({.Flip_X, .Slide_Y}), u32(wayland.POSITIONER_CONSTRAINT_FLIP_X | wayland.POSITIONER_CONSTRAINT_SLIDE_Y))
	testing.expect_value(t, popup_constraint_mask({.Slide_X, .Slide_Y, .Flip_X, .Flip_Y}), u32(0x1 | 0x2 | 0x4 | 0x8))
}

@(test)
test_popup_origin_math :: proc(t: ^testing.T) {
	x, y := popup_origin({100, 100, 50, 20}, 40, 30, .Bottom, .South, {}, 800, 600)
	testing.expect(t, x == 105 && y == 120, "south of bottom-centre anchor")
	x2, y2 := popup_origin({100, 100, 50, 20}, 40, 30, .Bottom_Right, .North_West, {}, 800, 600)
	testing.expect(t, x2 == 110 && y2 == 90, "north-west of bottom-right corner")
	x3, y3 := popup_origin({10, 10, 0, 0}, 20, 10, .Top_Left, .None, {}, 800, 600)
	testing.expect(t, x3 == 0 && y3 == 5, "no gravity centres on the anchor point")
	x4, y4 := popup_origin({180, 0, 20, 10}, 50, 10, .Right, .East, {.Flip_X}, 200, 100)
	testing.expect(t, x4 == 150 && y4 == 0, "flip_x mirrors east gravity to west at the right edge")
	x5, y5 := popup_origin({0, 90, 10, 10}, 10, 40, .Bottom, .South, {.Flip_Y}, 100, 100)
	testing.expect(t, x5 == 0 && y5 == 60, "flip_y mirrors south gravity to north at the bottom edge")
	x6, y6 := popup_origin({90, 0, 0, 0}, 30, 10, .Top_Left, .South_East, {.Slide_X}, 100, 50)
	testing.expect(t, x6 == 70 && y6 == 0, "slide_x clamps inside the parent")
	x7, y7 := popup_origin({180, 0, 20, 10}, 50, 10, .Right, .East, {}, 200, 100)
	testing.expect(t, x7 == 200 && y7 == 0, "without flip the raw gravity origin is returned")
}

@(test)
test_popup_wire_messages :: proc(t: ^testing.T) {
	m: wayland.Message
	build_get_popup_message(&m, 21, 31, 41, 22)
	_ = wayland.message_finish(&m)
	obj, opcode, size, err := wayland.decode_header(m.buf[:m.len])
	testing.expect(t, err == .None && obj == 21 && opcode == wayland.XDG_SURFACE_REQUEST_GET_POPUP && size == 20, "get_popup header")
	r := wayland.Arg_Reader{body = m.buf[8:m.len]}
	popup_id, e1 := wayland.read_new_id(&r)
	parent, e2 := wayland.read_object(&r)
	pos, e3 := wayland.read_object(&r)
	testing.expect(t, e1 == .None && e2 == .None && e3 == .None, "get_popup args decode")
	testing.expect_value(t, popup_id, u32(31))
	testing.expect_value(t, parent, u32(22))
	testing.expect_value(t, pos, u32(41))

	m2: wayland.Message
	build_popup_grab_message(&m2, 31, 9, 777)
	_ = wayland.message_finish(&m2)
	obj2, opcode2, size2, err2 := wayland.decode_header(m2.buf[:m2.len])
	testing.expect(t, err2 == .None && obj2 == 31 && opcode2 == wayland.XDG_POPUP_REQUEST_GRAB && size2 == 16, "grab header")
	r2 := wayland.Arg_Reader{body = m2.buf[8:m2.len]}
	seat, f1 := wayland.read_object(&r2)
	serial, f2 := wayland.read_uint(&r2)
	testing.expect(t, f1 == .None && f2 == .None, "grab args decode")
	testing.expect_value(t, seat, u32(9))
	testing.expect_value(t, serial, u32(777))
}
