package host

import "core:testing"
import "onaz:ui"
import "onaz:platform/linux/xkb"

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
test_key_mapping_ctrl_a :: proc(t: ^testing.T) {
	code, _ := key_code_for(0x61, {.Ctrl})
	testing.expect_value(t, code, ui.Key_Code.A)
	code2, _ := key_code_for(0x41, {.Ctrl})
	testing.expect_value(t, code2, ui.Key_Code.A)
	code3, shift3 := key_code_for(0x61, {.Ctrl, .Shift})
	testing.expect_value(t, code3, ui.Key_Code.A)
	testing.expect(t, shift3, "ctrl+shift+a keeps shift")
	code4, _ := key_code_for(0x61, {})
	testing.expect_value(t, code4, ui.Key_Code.None)
	code5, _ := key_code_for(0x41, {.Shift})
	testing.expect_value(t, code5, ui.Key_Code.None)
	testing.expect(t, !should_emit_text(0x61, {.Ctrl}, "a"), "ctrl+a text suppressed")
	testing.expect(t, !should_emit_text(0x41, {.Ctrl, .Shift}, "A"), "ctrl+shift+a text suppressed")
	testing.expect(t, should_emit_text(0x61, {}, "a"), "plain a still emits text")
	testing.expect(t, should_emit_text(0x41, {.Shift}, "A"), "shift+A still emits text")
	testing.expect(t, !should_emit_text(xkb.KEY_BACKSPACE, {}, ""), "backspace emits no text")
}

@(test)
test_key_mapping_ctrl_cxv :: proc(t: ^testing.T) {
	pairs := [3][2]u32{{0x63, 0x43}, {0x78, 0x58}, {0x76, 0x56}}
	codes := [3]ui.Key_Code{.C, .X, .V}
	for i in 0..<3 {
		for sym in pairs[i] {
			code, _ := key_code_for(sym, {.Ctrl})
			testing.expect_value(t, code, codes[i])
			plain, _ := key_code_for(sym, {})
			testing.expect_value(t, plain, ui.Key_Code.None)
			shifted, _ := key_code_for(sym, {.Shift})
			testing.expect_value(t, shifted, ui.Key_Code.None)
			testing.expect(t, !should_emit_text(sym, {.Ctrl}, "x"), "ctrl letter text suppressed")
		}
	}
	code, shift := key_code_for(0x63, {.Ctrl, .Shift})
	testing.expect_value(t, code, ui.Key_Code.C)
	testing.expect(t, shift, "ctrl+shift+c keeps shift")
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
test_ui_button_for_linux :: proc(t: ^testing.T) {
	left, lok := ui_button_for_linux(0x110)
	testing.expect(t, lok, "left button known")
	testing.expect_value(t, left, i32(1))
	right, rok := ui_button_for_linux(0x111)
	testing.expect(t, rok, "right button known")
	testing.expect_value(t, right, i32(3))
	middle, mok := ui_button_for_linux(0x112)
	testing.expect(t, mok, "middle button known")
	testing.expect_value(t, middle, i32(2))
	_, uok := ui_button_for_linux(0x113)
	testing.expect(t, !uok, "side button unknown")
	_, zok := ui_button_for_linux(0)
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
test_title_and_edges :: proc(t: ^testing.T) {
	testing.expect(t, in_title_region(0, 0), "origin in title")
	testing.expect(t, in_title_region(179, 39), "title far corner")
	testing.expect(t, !in_title_region(180, 0), "past title width")
	testing.expect(t, !in_title_region(0, 40), "below title height")
	testing.expect_value(t, resize_edge_mask(30, 30, 640, 480, false), u32(0))
	testing.expect_value(t, resize_edge_mask(0, 0, 640, 480, false), u32(EDGE_TOP | EDGE_LEFT))
	testing.expect_value(t, resize_edge_mask(639, 479, 640, 480, false), u32(EDGE_BOTTOM | EDGE_RIGHT))
	testing.expect_value(t, resize_edge_mask(622, 466, 640, 480, false), u32(EDGE_BOTTOM | EDGE_RIGHT))
	testing.expect_value(t, resize_edge_mask(622, 466, 640, 480, true), u32(0))
	testing.expect_value(t, resize_edge_mask(640, 479, 640, 480, false), u32(0))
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
@(test)
test_cursor_shape_mapping :: proc(t: ^testing.T) {
	testing.expect_value(t, native_shape_for_kind(.Default), u32(SHAPE_DEFAULT))
	testing.expect_value(t, native_shape_for_kind(.Pointer), u32(SHAPE_POINTER))
	testing.expect_value(t, native_shape_for_kind(.Text), u32(SHAPE_TEXT))
	testing.expect_value(t, native_shape_for_kind(.Col_Resize), u32(SHAPE_COL_RESIZE))
	testing.expect_value(t, native_shape_for_kind(.Row_Resize), u32(SHAPE_ROW_RESIZE))
	testing.expect_value(t, SHAPE_COL_RESIZE, u32(30))
	testing.expect_value(t, SHAPE_ROW_RESIZE, u32(31))
	testing.expect_value(t, effective_shape(.Col_Resize, 0, false, true), u32(SHAPE_COL_RESIZE))
	testing.expect_value(t, effective_shape(.Row_Resize, 0, false, false), u32(SHAPE_ROW_RESIZE))
	testing.expect_value(t, shape_for_edge_mask(EDGE_TOP | EDGE_LEFT), u32(SHAPE_NW_RESIZE))
	testing.expect_value(t, shape_for_edge_mask(EDGE_BOTTOM), u32(SHAPE_S_RESIZE))
	testing.expect_value(t, effective_shape(.Text, EDGE_RIGHT, false, true), u32(SHAPE_E_RESIZE))
	testing.expect_value(t, effective_shape(.Text, 0, true, true), u32(SHAPE_GRABBING))
	testing.expect_value(t, effective_shape(.Text, EDGE_RIGHT, true, false), u32(SHAPE_TEXT))
	testing.expect_value(t, effective_shape(.Pointer, 0, false, true), u32(SHAPE_POINTER))
}
@(test)
test_window_options_and_rect :: proc(t: ^testing.T) {
	zero: Window_Options
	testing.expect_value(t, zero.titlebar, Titlebar.Custom)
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
test_next_timeout_zero_host_and_timer_kind :: proc(t: ^testing.T) {
	h: Host
	timeouts := [3]i32{-1, 0, 250}
	for timeout_ms in timeouts {
		_, ok := next_timeout(&h, timeout_ms)
		testing.expect(t, !ok, "zero host next_timeout must fail")
	}
	ev := Event{kind = .Timer}
	testing.expect(t, ev.kind == .Timer && ev.kind != .Input && ev.kind != .Frame && ev.kind != .Quit, "Timer is its own event kind")
}
