package platform

import "core:testing"

// Headless tests for the pure darwin conversions
// (darwin_convert.odin): no OS calls, run on every OS.

@(test)
test_darwin_scale_math :: proc(t: ^testing.T) {
	testing.expect(t, permille_of_factor(1.0) == 1000, "1x permille")
	testing.expect(t, permille_of_factor(2.0) == 2000, "2x permille")
	testing.expect(t, permille_of_factor(0.0) == 1000, "zero clamps to 1x")
	testing.expect(t, permille_of_factor(0.49) == 1000, "sub-half clamps")
	testing.expect(t, permille_of_factor(1.5) == 1500, "1.5x permille")
	testing.expect(t, factor_of_permille(1000) == 1.0, "1000 -> 1.0")
	testing.expect(t, factor_of_permille(2000) == 2.0, "2000 -> 2.0")
	testing.expect(t, factor_of_permille(0) == 1.0, "0 clamps to 1.0")
	testing.expect(t, logical_to_physical_darwin(100, 2.0) == 200, "100 @2x")
	testing.expect(t, logical_to_physical_darwin(101, 1.5) == 152, "101 @1.5x rounds")
	testing.expect(t, logical_to_physical_darwin(0, 2.0) == 0, "unset passes through")
	testing.expect(t, physical_to_logical_darwin(200, 2.0) == 100, "200 @2x back")
	testing.expect(t, physical_to_logical_darwin(152, 1.5) == 101, "152 @1.5x back")
	w, h := clamp_initial_size_darwin(800, 600, 100, 100, 0, 0)
	testing.expect(t, w == 800 && h == 600, "clamp keeps size")
	w, h = clamp_initial_size_darwin(50, 50, 100, 120, 0, 0)
	testing.expect(t, w == 100 && h == 120, "clamp raises to min")
	w, h = clamp_initial_size_darwin(5000, 5000, 0, 0, 900, 700)
	testing.expect(t, w == 900 && h == 700, "clamp lowers to max")
	testing.expect(t, is_fixed_size_darwin(10, 10, 10, 10), "fixed when min==max")
	testing.expect(t, !is_fixed_size_darwin(10, 10, 20, 10), "not fixed when open")
}

@(test)
test_darwin_key_mapping :: proc(t: ^testing.T) {
	testing.expect(t, key_code_for_kvk(0x00) == .A, "kVK_ANSI_A")
	testing.expect(t, key_code_for_kvk(0x06) == .Z, "kVK_ANSI_Z")
	testing.expect(t, key_code_for_kvk(0x1D) == .Digit_0, "kVK_ANSI_0")
	testing.expect(t, key_code_for_kvk(0x5C) == .Digit_9, "keypad 9")
	testing.expect(t, key_code_for_kvk(0x24) == .Enter, "return")
	testing.expect(t, key_code_for_kvk(0x4C) == .Enter, "keypad enter")
	testing.expect(t, key_code_for_kvk(0x33) == .Backspace, "delete/backspace")
	testing.expect(t, key_code_for_kvk(0x75) == .Delete, "forward delete")
	testing.expect(t, key_code_for_kvk(0x35) == .Escape, "escape")
	testing.expect(t, key_code_for_kvk(0x31) == .Space, "space")
	testing.expect(t, key_code_for_kvk(0x30) == .Tab, "tab")
	testing.expect(t, key_code_for_kvk(0x7B) == .Left, "left arrow")
	testing.expect(t, key_code_for_kvk(0x7A) == .F1, "F1")
	testing.expect(t, key_code_for_kvk(0x71) == .F12, "F12")
	testing.expect(t, key_code_for_kvk(0x38) == .Shift, "shift")
	testing.expect(t, key_code_for_kvk(0x3C) == .Shift, "right shift")
	testing.expect(t, key_code_for_kvk(0x3A) == .Alt, "option")
	testing.expect(t, key_code_for_kvk(0x3D) == .Alt, "right option")
	testing.expect(t, key_code_for_kvk(0x37) == .Meta, "command")
	testing.expect(t, key_code_for_kvk(0x3B) == .Ctrl, "control")
	testing.expect(t, key_code_for_kvk(0x39) == .Caps_Lock, "caps lock")
	testing.expect(t, key_code_for_kvk(0x2B) == .Comma, "comma")
	testing.expect(t, key_code_for_kvk(0x32) == .Grave, "grave")
	testing.expect(t, key_code_for_kvk(0xFFFF) == .Unknown, "unmapped")
	testing.expect(t, key_code_for_kvk(0x6B) == .Unknown, "keypad comma unmapped")
}

@(test)
test_darwin_modifiers_and_buttons :: proc(t: ^testing.T) {
	m := modifiers_from_modflags(true, false, true, false)
	testing.expect(t, .Shift in m && .Alt in m && !(.Ctrl in m) && !(.Meta in m), "shift+alt")
	m = modifiers_from_modflags(false, false, false, false)
	testing.expect(t, card(m) == 0, "no modifiers")
	h := held_buttons_from_mask(0b011)
	testing.expect(t, .Left in h && .Right in h && !(.Middle in h), "left+right held")
	h = held_buttons_from_mask(0b100)
	testing.expect(t, .Middle in h && card(h) == 1, "middle held")
	testing.expect(t, mouse_button_for_number(0) == .Left, "button 0")
	testing.expect(t, mouse_button_for_number(1) == .Right, "button 1")
	testing.expect(t, mouse_button_for_number(2) == .Middle, "button 2")
	testing.expect(t, mouse_button_for_number(3) == .Back, "button 3")
	testing.expect(t, mouse_button_for_number(4) == .Forward, "button 4")
	testing.expect(t, mouse_button_for_number(9) == .Other, "button 9 other")
}

@(test)
test_darwin_coordinate_flip :: proc(t: ^testing.T) {
	// 100x50 logical at 2x -> 200x100 physical.
	x, y := phys_point(0, 0, 100, 50, 2.0)
	testing.expect(t, x == 0 && y == 99, "bottom-left flips to last row")
	x, y = phys_point(99, 49, 100, 50, 2.0)
	testing.expect(t, x == 198 && y == 1, "top-right near origin")
	x, y = phys_point(50, 25, 100, 50, 1.0)
	testing.expect(t, x == 50 && y == 24, "center at 1x")
	// Out of bounds clamps.
	x, y = phys_point(-10, -10, 100, 50, 1.0)
	testing.expect(t, x == 0 && y == 49, "negative clamps")
	x, y = phys_point(1000, 1000, 100, 50, 1.0)
	testing.expect(t, x == 99 && y == 0, "overflow clamps")
	// Inverse Y for IME rects: physical top row -> largest AppKit y.
	testing.expect(t, appkit_y_for_physical(99, 50, 2.0) == 0.0, "last row -> y 0")
	testing.expect(t, appkit_y_for_physical(0, 50, 2.0) == 49.5, "first row -> top")
	testing.expect(t, flip_y(0, 50, 1.0) == 49, "flip_y at 1x")
}

@(test)
test_darwin_damage_clipping :: proc(t: ^testing.T) {
	r, ok := clip_damage_darwin({-5, -5, 20, 20}, 100, 100)
	testing.expect(t, ok && r.x == 0 && r.y == 0 && r.w == 15 && r.h == 15, "partial clip")
	_, ok2 := clip_damage_darwin({200, 200, 10, 10}, 100, 100)
	testing.expect(t, !ok2, "fully outside")
	_, ok3 := clip_damage_darwin({0, 0, 0, 10}, 100, 100)
	testing.expect(t, !ok3, "empty rect")
	testing.expect(t, damage_is_full_darwin(nil, 100, 100), "nil damage is full")
	testing.expect(t, damage_is_full_darwin([]Rect{{500, 500, 10, 10}}, 100, 100), "clipped-away is full")
	testing.expect(t, !damage_is_full_darwin([]Rect{{0, 0, 10, 10}}, 100, 100), "visible damage is partial")
}

@(test)
test_darwin_utf16_conversion :: proc(t: ^testing.T) {
	src := []u16{'a', 0xD83D, 0xDE00, 'b'} // a + 😀 + b
	dst: [16]byte
	n := utf16_to_utf8_darwin(dst[:], src)
	testing.expect(t, string(dst[:n]) == "a😀b", "surrogate pair joins")
	// Truncation stops before a whole rune.
	small: [2]byte
	n2 := utf16_to_utf8_darwin(small[:], src)
	testing.expect(t, n2 == 1 && small[0] == 'a', "truncates before emoji")
	// Unpaired surrogate becomes U+FFFD.
	bad := []u16{0xD83D, 'x'}
	n3 := utf16_to_utf8_darwin(dst[:], bad)
	testing.expect(t, string(dst[:n3]) == "�x", "lone surrogate replacement")
	// UTF-8 -> UTF-16.
	u16s: [8]u16
	m := utf8_to_utf16_darwin(u16s[:], "a😀b")
	testing.expect(t, m == 4 && u16s[1] == 0xD83D && u16s[2] == 0xDE00, "utf8 to utf16 pair")
	// Byte offsets: units a(0) D83D(1) DE00(4) b(5) end(6).
	offs: [5]i32
	utf16_utf8_byte_offsets(src, offs[:])
	testing.expect(t, offs[0] == 0 && offs[1] == 1 && offs[2] == 1 && offs[3] == 5 && offs[4] == 6, "byte offsets")
}

@(test)
test_darwin_cursor_edge_kinds :: proc(t: ^testing.T) {
	testing.expect(t, cursor_kind_is_edge(.Resize_N), "N is edge")
	testing.expect(t, cursor_kind_is_edge(.Resize_SE), "SE is edge")
	testing.expect(t, !cursor_kind_is_edge(.Default), "default not edge")
	testing.expect(t, !cursor_kind_is_edge(.Col_Resize), "col resize not edge")
}
