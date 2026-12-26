#+build linux

package platform

import "core:testing"
import "onaz:platform/linux/xkb"

@(test)
test_key_mapping :: proc(t: ^testing.T) {
	code, mods := key_code_for(xkb.KEY_TAB, {})
	testing.expect_value(t, code, Key_Code.Tab)
	testing.expect(t, .Shift not_in mods, "plain tab has no shift")
	code2, mods2 := key_code_for(xkb.KEY_ISO_LEFT_TAB, {})
	testing.expect_value(t, code2, Key_Code.Tab)
	testing.expect(t, .Shift in mods2, "iso left tab forces shift")
	code3, _ := key_code_for(xkb.KEY_RETURN, {})
	testing.expect_value(t, code3, Key_Code.Enter)
	code4, _ := key_code_for(0x20, {})
	testing.expect_value(t, code4, Key_Code.Space)
	code5, _ := key_code_for(xkb.KEY_LEFT, {.Shift})
	testing.expect_value(t, code5, Key_Code.Left)
	code6, _ := key_code_for(0x61, {.Shift})
	testing.expect_value(t, code6, Key_Code.A)
}

@(test)
test_key_mapping_ctrl_letters :: proc(t: ^testing.T) {
	code, _ := key_code_for(0x61, {.Ctrl})
	testing.expect_value(t, code, Key_Code.A)
	code2, _ := key_code_for(0x41, {.Ctrl})
	testing.expect_value(t, code2, Key_Code.A)
	code3, mods3 := key_code_for(0x61, {.Ctrl, .Shift})
	testing.expect_value(t, code3, Key_Code.A)
	testing.expect(t, .Shift in mods3, "ctrl+shift+a keeps shift")
	testing.expect(t, !should_emit_text(0x61, {.Ctrl}, "a"), "ctrl+a text suppressed")
	testing.expect(t, !should_emit_text(0x41, {.Ctrl, .Shift}, "A"), "ctrl+shift+a text suppressed")
	testing.expect(t, should_emit_text(0x61, {}, "a"), "plain a still emits text")
	testing.expect(t, should_emit_text(0x41, {.Shift}, "A"), "shift+A still emits text")
	testing.expect(t, !should_emit_text(xkb.KEY_BACKSPACE, {}, ""), "backspace emits no text")
	pairs := [3][2]u32{{0x63, 0x43}, {0x78, 0x58}, {0x76, 0x56}}
	codes := [3]Key_Code{.C, .X, .V}
	for i in 0..<3 {
		for sym in pairs[i] {
			code4, _ := key_code_for(sym, {.Ctrl})
			testing.expect_value(t, code4, codes[i])
			plain, _ := key_code_for(sym, {})
			testing.expect_value(t, plain, codes[i])
			testing.expect(t, !should_emit_text(sym, {.Ctrl}, "x"), "ctrl letter text suppressed")
		}
	}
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
test_mouse_button_for_linux :: proc(t: ^testing.T) {
	left, lok := mouse_button_for_linux(0x110)
	testing.expect(t, lok, "left button known")
	testing.expect_value(t, left, Mouse_Button.Left)
	right, rok := mouse_button_for_linux(0x111)
	testing.expect(t, rok, "right button known")
	testing.expect_value(t, right, Mouse_Button.Right)
	middle, mok := mouse_button_for_linux(0x112)
	testing.expect(t, mok, "middle button known")
	testing.expect_value(t, middle, Mouse_Button.Middle)
	back, bok := mouse_button_for_linux(0x113)
	testing.expect(t, bok && back == .Back, "side button is Back")
	_, zok := mouse_button_for_linux(0)
	testing.expect(t, !zok, "zero button unknown")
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
test_scale_and_physical_size :: proc(t: ^testing.T) {
	testing.expect_value(t, scale_permille_for(120), i32(1000))
	testing.expect_value(t, scale_permille_for(150), i32(1250))
	testing.expect_value(t, scale_permille_for(240), i32(2000))
	testing.expect_value(t, scale_permille_for(0), PERMILLE_1X)
	pw, ph := physical_size_for(800, 600, 120)
	testing.expect_value(t, pw, i32(800))
	testing.expect_value(t, ph, i32(600))
	pw2, ph2 := physical_size_for(800, 600, 150)
	testing.expect_value(t, pw2, i32(1000))
	testing.expect_value(t, ph2, i32(750))
	pw3, _ := physical_size_for(800, 600, 0)
	testing.expect_value(t, pw3, i32(0))
}

@(test)
test_title_and_edges :: proc(t: ^testing.T) {
	testing.expect(t, in_title_region(0, 0), "origin in title")
	testing.expect(t, in_title_region(179, 39), "title far corner")
	testing.expect(t, !in_title_region(180, 0), "past title width")
	testing.expect(t, !in_title_region(0, 40), "below title height")
	testing.expect_value(t, resize_edge_mask(30, 30, 640, 480, false), u32(0))
	testing.expect_value(t, resize_edges_for_point(0, 0, 640, 480, false), Resize_Edges{.Top, .Left})
	testing.expect_value(t, resize_edges_for_point(639, 479, 640, 480, false), Resize_Edges{.Bottom, .Right})
	testing.expect_value(t, resize_edges_for_point(622, 466, 640, 480, false), Resize_Edges{.Bottom, .Right})
	testing.expect_value(t, resize_edge_mask(622, 466, 640, 480, true), u32(0))
	testing.expect_value(t, resize_edge_mask(640, 479, 640, 480, false), u32(0))
	testing.expect_value(t, resize_edges_for_point(320, 479, 640, 480, false), Resize_Edges{.Bottom})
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

@(test)
test_cursor_shape_mapping :: proc(t: ^testing.T) {
	testing.expect_value(t, native_shape_for_kind(.Default), u32(SHAPE_DEFAULT))
	testing.expect_value(t, native_shape_for_kind(.Pointer), u32(SHAPE_POINTER))
	testing.expect_value(t, native_shape_for_kind(.Text), u32(SHAPE_TEXT))
	testing.expect_value(t, native_shape_for_kind(.Col_Resize), u32(SHAPE_COL_RESIZE))
	testing.expect_value(t, native_shape_for_kind(.Row_Resize), u32(SHAPE_ROW_RESIZE))
	testing.expect_value(t, native_shape_for_kind(.Grabbing), u32(SHAPE_GRABBING))
	testing.expect_value(t, SHAPE_COL_RESIZE, u32(30))
	testing.expect_value(t, SHAPE_ROW_RESIZE, u32(31))
	testing.expect_value(t, effective_shape(.Col_Resize, {}, false, true), u32(SHAPE_COL_RESIZE))
	testing.expect_value(t, effective_shape(.Row_Resize, {}, false, false), u32(SHAPE_ROW_RESIZE))
	testing.expect_value(t, shape_for_edge_mask(EDGE_TOP | EDGE_LEFT), u32(SHAPE_NW_RESIZE))
	testing.expect_value(t, shape_for_edge_mask(EDGE_BOTTOM), u32(SHAPE_S_RESIZE))
	testing.expect_value(t, effective_shape(.Text, {.Right}, false, true), u32(SHAPE_E_RESIZE))
	testing.expect_value(t, effective_shape(.Text, {}, true, true), u32(SHAPE_GRABBING))
	testing.expect_value(t, effective_shape(.Text, {.Right}, true, false), u32(SHAPE_TEXT))
	testing.expect_value(t, effective_shape(.Pointer, {}, false, true), u32(SHAPE_POINTER))
}

@(test)
test_window_options_and_rect :: proc(t: ^testing.T) {
	testing.expect(t, point_in_rect({10, 20, 180, 40}, 10, 20), "rect origin inside")
	testing.expect(t, point_in_rect({10, 20, 180, 40}, 189, 59), "rect far corner inside")
	testing.expect(t, !point_in_rect({10, 20, 180, 40}, 190, 20), "past rect width")
	testing.expect(t, !point_in_rect({10, 20, 180, 40}, 10, 60), "past rect height")
	fw, fh := fixed_configure_size(1200, 900, 640, 480, 640, 420, false, 800, 600)
	testing.expect_value(t, fw, i32(800))
	testing.expect_value(t, fh, i32(600))
	rw, rh := fixed_configure_size(1200, 900, 640, 480, 640, 420, true, 800, 600)
	testing.expect_value(t, rw, i32(1200))
	testing.expect_value(t, rh, i32(900))
}

@(test)
test_drag_threshold :: proc(t: ^testing.T) {
	testing.expect(t, !drag_threshold_passed(0, 0), "no movement")
	testing.expect(t, !drag_threshold_passed(3, 0), "3px x stationary")
	testing.expect(t, !drag_threshold_passed(0, -3), "3px y stationary")
	testing.expect(t, drag_threshold_passed(4, 0), "4px x starts")
	testing.expect(t, drag_threshold_passed(0, -4), "4px y starts")
	testing.expect(t, drag_threshold_passed(-4, 3), "negative direction starts")
}

@(test)
test_wheel_value120_and_finger_fractions :: proc(t: ^testing.T) {
	acc_x, acc_y: f64
	total_dy, total_v120: i32
	for _ in 0 ..< 4 {
		_, dy, _, dy_120, precise, emit := wheel_flush_compute(
			&acc_x, &acc_y, 0, 3.75, 0, 30, true, POINTER_AXIS_SOURCE_WHEEL, true, 120,
		)
		testing.expect(t, emit && !precise, "value120 wheel emits non-precise")
		total_dy += dy
		total_v120 += dy_120
	}
	testing.expect_value(t, total_dy, i32(120))
	testing.expect_value(t, total_v120, i32(120))

	// Finger continuous source preserves sub-pixel remainder without snapping to 120.
	acc_x, acc_y = 0, 0
	_, dy1, _, _, p1, e1 := wheel_flush_compute(
		&acc_x, &acc_y, 0, 2.5, 0, 0, false, POINTER_AXIS_SOURCE_FINGER, true, 120,
	)
	_, dy2, _, _, p2, e2 := wheel_flush_compute(
		&acc_x, &acc_y, 0, 2.5, 0, 0, false, POINTER_AXIS_SOURCE_FINGER, true, 120,
	)
	testing.expect(t, e1 && p1 && e2 && p2, "finger emits precise")
	testing.expect_value(t, dy1 + dy2, i32(5))

	// Legacy axis without value120/source keeps wheel_rows accumulator.
	acc_x, acc_y = 0, 0
	_, ldy1, _, _, lp1, le1 := wheel_flush_compute(
		&acc_x, &acc_y, 0, 7.0, 0, 0, false, 0, false, 120,
	)
	_, ldy2, _, lv2, lp2, le2 := wheel_flush_compute(
		&acc_x, &acc_y, 0, 8.0, 0, 0, false, 0, false, 120,
	)
	testing.expect(t, !le1 && !lp1 && ldy1 == 0, "legacy partial accumulates")
	testing.expect(t, le2 && !lp2 && ldy2 == 120 && lv2 == 120, "legacy full detent emits")
}
