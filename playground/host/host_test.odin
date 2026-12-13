package host

import "core:testing"
import "onaz:ui"
import "onaz:xkb"

@(test)
test_zero_host_safe :: proc(t: ^testing.T) {
	h: Host
	close(&h)
	request_frame(&h)
	_, ok := next(&h)
	testing.expect(t, !ok, "zero host next must fail")
	_, bok := begin(&h)
	testing.expect(t, !bok, "zero host begin must fail")
	testing.expect(t, !present(&h), "zero host present must fail")
}

@(test)
test_key_mapping :: proc(t: ^testing.T) {
	code, shift := key_code_for(xkb.KEY_TAB, {})
	testing.expect_value(t, code, ui.Key_Code.Tab)
	testing.expect(t, !shift, "plain tab has no shift")
	code2, shift2 := key_code_for(xkb.KEY_ISO_LEFT_TAB, {})
	testing.expect_value(t, code2, ui.Key_Code.Tab)
	testing.expect(t, shift2, "iso left tab forces shift")
	code3, _ := key_code_for(xkb.KEY_RETURN, {})
	testing.expect_value(t, code3, ui.Key_Code.Enter)
	code4, _ := key_code_for(0x20, {})
	testing.expect_value(t, code4, ui.Key_Code.Space)
	code5, _ := key_code_for(xkb.KEY_LEFT, {.Shift})
	testing.expect_value(t, code5, ui.Key_Code.Left)
	code6, shift6 := key_code_for(0x61, {.Shift})
	testing.expect_value(t, code6, ui.Key_Code.None)
	testing.expect(t, shift6, "modifier passes through")
}

@(test)
test_text_syms :: proc(t: ^testing.T) {
	testing.expect(t, is_text_sym(0x20), "space is text")
	testing.expect(t, is_text_sym(0x61), "letter is text")
	testing.expect(t, !is_text_sym(xkb.KEY_RETURN), "return is not text")
	testing.expect(t, !is_text_sym(xkb.KEY_TAB), "tab is not text")
	testing.expect(t, !is_text_sym(xkb.KEY_BACKSPACE), "backspace is not text")
}

@(test)
test_pixel_conversion :: proc(t: ^testing.T) {
	testing.expect_value(t, pixel_for_fixed(256, 120), i32(1))
	testing.expect_value(t, pixel_for_fixed(256, 240), i32(2))
	testing.expect_value(t, pixel_for_fixed(128, 120), i32(1))
	testing.expect_value(t, pixel_for_fixed(-256, 120), i32(-1))
	testing.expect_value(t, pixel_for_fixed(256, 0), i32(1))
}

@(test)
test_title_and_edges :: proc(t: ^testing.T) {
	testing.expect(t, in_title_region(0, 0), "origin in title")
	testing.expect(t, in_title_region(179, 39), "title far corner")
	testing.expect(t, !in_title_region(180, 0), "past title width")
	testing.expect(t, !in_title_region(0, 40), "below title height")
	testing.expect_value(t, resize_edge_mask(30, 30, 640, 480, false), u32(0))
	testing.expect_value(t, resize_edge_mask(0, 0, 640, 480, false), u32(EDGE_TOP | EDGE_LEFT))
	testing.expect_value(t, resize_edge_mask(639, 479, 640, 480, false), u32(EDGE_BOTTOM | EDGE_RIGHT))
	testing.expect_value(t, resize_edge_mask(320, 479, 640, 480, false), u32(EDGE_BOTTOM))
	testing.expect_value(t, resize_edge_mask(0, 0, 640, 480, true), u32(0))
}

@(test)
test_clamp_and_wheel :: proc(t: ^testing.T) {
	w, h := clamp_configure_size(0, 0, 960, 640, 320, 200)
	testing.expect_value(t, w, i32(960))
	testing.expect_value(t, h, i32(640))
	w2, h2 := clamp_configure_size(100, 100, 960, 640, 320, 200)
	testing.expect_value(t, w2, i32(320))
	testing.expect_value(t, h2, i32(200))
	acc: f64
	testing.expect_value(t, wheel_rows(&acc, 7.0), i32(0))
	testing.expect_value(t, wheel_rows(&acc, 10.0), i32(1))
}
