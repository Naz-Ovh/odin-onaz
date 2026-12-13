#+build windows
package platform

import "core:testing"

// Pure-logic tests for the Windows backend conversions. These run
// only where convert_windows.odin builds (Windows target); the
// OS calls themselves are covered by the owner test in the
// report (just playground button on Windows).

@(test)
test_win_dpi_math :: proc(t: ^testing.T) {
	testing.expect(t, dpi_to_permille(96) == 1000, "96 dpi is 1x")
	testing.expect(t, dpi_to_permille(144) == 1500, "144 dpi is 1.5x")
	testing.expect(t, dpi_to_permille(120) == 1250, "120 dpi is 1.25x")
	testing.expect(t, dpi_to_permille(192) == 2000, "192 dpi is 2x")
	testing.expect(t, dpi_to_permille(0) == PERMILLE_1X, "zero dpi falls back to 1x")
	testing.expect(t, logical_to_physical(800, 96) == 800, "identity at 96")
	testing.expect(t, logical_to_physical(800, 144) == 1200, "800 logical at 150 percent")
	testing.expect(t, logical_to_physical(101, 120) == 126, "rounds to nearest at 125 percent")
	testing.expect(t, logical_to_physical(0, 144) == 0, "unset axis passes through")
	testing.expect(t, logical_to_physical(100, 0) == 100, "zero dpi means 96")
	testing.expect(t, physical_to_logical(1200, 144) == 800, "inverse at 150 percent")
	testing.expect(t, physical_to_logical(126, 120) == 101, "inverse rounding at 125 percent")
	testing.expect(t, physical_to_logical(0, 144) == 0, "zero physical passes through")
	testing.expect(t, resize_edge_px(96) == 8, "8px band at 96 dpi")
	testing.expect(t, resize_edge_px(192) == 16, "band scales with dpi")
	testing.expect(t, resize_edge_px(144) == 12, "band at 150 percent")
}

@(test)
test_win_clamp_and_fixed :: proc(t: ^testing.T) {
	w, h := clamp_initial_size(800, 600, 0, 0, 0, 0)
	testing.expect(t, w == 800 && h == 600, "unclamped size kept")
	w2, h2 := clamp_initial_size(100, 100, 320, 200, 0, 0)
	testing.expect(t, w2 == 320 && h2 == 200, "minimums win")
	w3, h3 := clamp_initial_size(2000, 2000, 0, 0, 1024, 768)
	testing.expect(t, w3 == 1024 && h3 == 768, "maximums win")
	testing.expect(t, is_fixed_size(640, 480, 640, 480), "equal min max is fixed")
	testing.expect(t, !is_fixed_size(640, 480, 641, 480), "max above min is not fixed")
	testing.expect(t, !is_fixed_size(0, 0, 0, 0), "unset limits are not fixed")
}

@(test)
test_win_key_code_for_vk :: proc(t: ^testing.T) {
	testing.expect(t, key_code_for_vk(0x41) == .A, "VK_A")
	testing.expect(t, key_code_for_vk(0x5A) == .Z, "VK_Z")
	testing.expect(t, key_code_for_vk(0x35) == .Digit_5, "VK_5")
	testing.expect(t, key_code_for_vk(0x60) == .Digit_0, "numpad 0 maps to digit")
	testing.expect(t, key_code_for_vk(0x69) == .Digit_9, "numpad 9 maps to digit")
	testing.expect(t, key_code_for_vk(0x70) == .F1, "VK_F1")
	testing.expect(t, key_code_for_vk(0x7B) == .F12, "VK_F12")
	testing.expect(t, key_code_for_vk(0x1B) == .Escape, "VK_ESCAPE")
	testing.expect(t, key_code_for_vk(0x0D) == .Enter, "VK_RETURN")
	testing.expect(t, key_code_for_vk(0x20) == .Space, "VK_SPACE")
	testing.expect(t, key_code_for_vk(0x09) == .Tab, "VK_TAB")
	testing.expect(t, key_code_for_vk(0x08) == .Backspace, "VK_BACK")
	testing.expect(t, key_code_for_vk(0x2E) == .Delete, "VK_DELETE")
	testing.expect(t, key_code_for_vk(0x24) == .Home, "VK_HOME")
	testing.expect(t, key_code_for_vk(0x21) == .Page_Up, "VK_PRIOR")
	testing.expect(t, key_code_for_vk(0x25) == .Left, "VK_LEFT")
	testing.expect(t, key_code_for_vk(0x28) == .Down, "VK_DOWN")
	testing.expect(t, key_code_for_vk(0x10) == .Shift, "VK_SHIFT")
	testing.expect(t, key_code_for_vk(0x11) == .Ctrl, "VK_CONTROL")
	testing.expect(t, key_code_for_vk(0x12) == .Alt, "VK_MENU")
	testing.expect(t, key_code_for_vk(0x5B) == .Meta, "VK_LWIN")
	testing.expect(t, key_code_for_vk(0x5C) == .Meta, "VK_RWIN")
	testing.expect(t, key_code_for_vk(0x14) == .Caps_Lock, "VK_CAPITAL")
	testing.expect(t, key_code_for_vk(0x90) == .Num_Lock, "VK_NUMLOCK")
	testing.expect(t, key_code_for_vk(0x2C) == .Print_Screen, "VK_SNAPSHOT")
	testing.expect(t, key_code_for_vk(0x5D) == .Menu, "VK_APPS")
	testing.expect(t, key_code_for_vk(0xBC) == .Comma, "VK_OEM_COMMA")
	testing.expect(t, key_code_for_vk(0xBE) == .Period, "VK_OEM_PERIOD")
	testing.expect(t, key_code_for_vk(0xBF) == .Slash, "VK_OEM_2")
	testing.expect(t, key_code_for_vk(0xDC) == .Backslash, "VK_OEM_5")
	testing.expect(t, key_code_for_vk(0xBA) == .Semicolon, "VK_OEM_1")
	testing.expect(t, key_code_for_vk(0xDE) == .Apostrophe, "VK_OEM_7")
	testing.expect(t, key_code_for_vk(0xDB) == .Bracket_Left, "VK_OEM_4")
	testing.expect(t, key_code_for_vk(0xDD) == .Bracket_Right, "VK_OEM_6")
	testing.expect(t, key_code_for_vk(0xBD) == .Minus, "VK_OEM_MINUS")
	testing.expect(t, key_code_for_vk(0xBB) == .Equal, "VK_OEM_PLUS")
	testing.expect(t, key_code_for_vk(0xC0) == .Grave, "VK_OEM_3")
	testing.expect(t, key_code_for_vk(0x00) == .Unknown, "zero vk unknown")
	testing.expect(t, key_code_for_vk(0xFF) == .Unknown, "unassigned vk unknown")
	testing.expect(t, key_code_for_vk(0x40) == .Unknown, "below VK_A not a letter")
	testing.expect(t, key_code_for_vk(0x3A) == .Unknown, "above VK_9 not a digit")
}

@(test)
test_win_modifiers_and_held :: proc(t: ^testing.T) {
	mods := modifiers_from_keys(true, false, true, false)
	testing.expect(t, mods == Modifiers{.Shift, .Alt}, "shift and alt pack")
	testing.expect(t, modifiers_from_keys(false, false, false, false) == Modifiers{}, "no keys no mods")
	held := held_buttons_from_wparam(0x0001 | 0x0010)
	testing.expect(t, held == Held_Buttons{.Left, .Middle}, "left and middle held")
	testing.expect(t, held_buttons_from_wparam(0x0020) == Held_Buttons{}, "xbutton hold not in held set")
}

@(test)
test_win_lparam_and_wheel :: proc(t: ^testing.T) {
	x, y := lparam_xy(0xFFFE_0005)
	testing.expect(t, x == 5 && y == -2, "signed coord halves")
	x2, y2 := lparam_xy(0x012C_FFFB)
	testing.expect(t, x2 == -5 && y2 == 300, "negative x positive y")
	testing.expect(t, wheel_delta_from_wparam(0x0078_0000) == 120, "one detent up")
	testing.expect(t, wheel_delta_from_wparam(0xFF88_0000) == -120, "one detent down")
	testing.expect(t, wheel_is_precise(120) == false, "full detent not precise")
	testing.expect(t, wheel_is_precise(-240) == false, "two detents not precise")
	testing.expect(t, wheel_is_precise(30) == true, "partial detent precise")
	testing.expect(t, wheel_is_precise(-30) == true, "negative partial precise")
	testing.expect(t, wheel_is_precise(0) == false, "zero not precise")
}

@(test)
test_win_hit_test_client :: proc(t: ^testing.T) {
	drag := Rect{0, 0, 180, 40}
	testing.expect(t, hit_test_client(4, 4, 800, 600, drag, true, 8, true, false) == 13, "top-left corner")
	testing.expect(t, hit_test_client(796, 4, 800, 600, drag, true, 8, true, false) == 14, "top-right corner")
	testing.expect(t, hit_test_client(4, 596, 800, 600, drag, true, 8, true, false) == 16, "bottom-left corner")
	testing.expect(t, hit_test_client(796, 596, 800, 600, drag, true, 8, true, false) == 17, "bottom-right corner")
	testing.expect(t, hit_test_client(4, 300, 800, 600, drag, true, 8, true, false) == 10, "left edge")
	testing.expect(t, hit_test_client(400, 596, 800, 600, drag, true, 8, true, false) == 15, "bottom edge")
	testing.expect(t, hit_test_client(100, 20, 800, 600, drag, true, 8, true, false) == 2, "drag rect is caption")
	testing.expect(t, hit_test_client(100, 20, 800, 600, drag, false, 8, true, false) == 1, "no drag rect is client")
	testing.expect(t, hit_test_client(400, 300, 800, 600, drag, true, 8, true, false) == 1, "center is client")
	testing.expect(t, hit_test_client(4, 4, 800, 600, drag, true, 8, true, true) == 2, "maximized has no resize edges")
	testing.expect(t, hit_test_client(4, 300, 800, 600, drag, true, 8, false, false) == 1, "non-resizable has no edges")
	testing.expect(t, hit_test_client(4, 4, 800, 600, drag, true, 0, true, false) == 2, "zero edge band falls to caption")
}

@(test)
test_win_edges_and_cursors :: proc(t: ^testing.T) {
	testing.expect(t, edges_to_hit_code({.Left}) == 10, "left edge code")
	testing.expect(t, edges_to_hit_code({.Top}) == 12, "top edge code")
	testing.expect(t, edges_to_hit_code({.Top, .Left}) == 13, "top-left code")
	testing.expect(t, edges_to_hit_code({.Bottom, .Right}) == 17, "bottom-right code")
	testing.expect(t, edges_to_hit_code({}) == 0, "no edges nowhere")
	kind, ok := hit_code_cursor_kind(13)
	testing.expect(t, ok && kind == .Resize_NW, "corner cursor")
	kind2, ok2 := hit_code_cursor_kind(10)
	testing.expect(t, ok2 && kind2 == .Resize_W, "left cursor")
	_, ok3 := hit_code_cursor_kind(2)
	testing.expect(t, !ok3, "caption has no edge cursor")
	testing.expect(t, cursor_resource_ids(.Default) == 32512, "arrow resource")
	testing.expect(t, cursor_resource_ids(.Pointer) == 32649, "hand resource")
	testing.expect(t, cursor_resource_ids(.Text) == 32513, "ibeam resource")
	testing.expect(t, cursor_resource_ids(.Grabbing) == 32646, "sizeall resource")
	testing.expect(t, cursor_resource_ids(.Col_Resize) == cursor_resource_ids(.Resize_E), "column resize is sizewe")
	testing.expect(t, cursor_resource_ids(.Resize_NW) != cursor_resource_ids(.Resize_NE), "diagonals differ")
}

@(test)
test_win_surrogate_join :: proc(t: ^testing.T) {
	state: Char_State
	r1, ok1 := char_feed(&state, 0xD83D)
	testing.expect(t, !ok1 && r1 == 0, "high surrogate held")
	r2, ok2 := char_feed(&state, 0xDE00)
	testing.expect(t, ok2 && r2 == 0x1F600, "pair joins to emoji rune")
	r3, ok3 := char_feed(&state, 0x0061)
	testing.expect(t, ok3 && r3 == 'a', "plain unit passes through")
	r4, ok4 := char_feed(&state, 0xDE00)
	testing.expect(t, !ok4 && r4 == 0, "lone low surrogate dropped")
	_, _ = char_feed(&state, 0xD83D)
	r5, ok5 := char_feed(&state, 0x0062)
	testing.expect(t, ok5 && r5 == 'b', "unpaired high dropped, next unit kept")
	testing.expect(t, char_is_text_rune('x'), "printable is text")
	testing.expect(t, !char_is_text_rune(0x0D), "enter code is not text")
	testing.expect(t, !char_is_text_rune(0x01), "ctrl chord code is not text")
	testing.expect(t, !char_is_text_rune(0x7F), "delete code is not text")
}

@(test)
test_win_utf16_conversions :: proc(t: ^testing.T) {
	src16 := [4]u16{0x0061, 0xD83D, 0xDE00, 0x00E9}
	dst: [16]byte
	n := utf16_to_utf8(dst[:], src16[:])
	testing.expect(t, n == 1 + 4 + 2, "utf16 byte length")
	expected := [7]byte{0x61, 0xF0, 0x9F, 0x98, 0x80, 0xC3, 0xA9}
	testing.expect(t, string(dst[:n]) == string(expected[:]), "utf16 decodes pair and accent")
	small: [3]byte
	n2 := utf16_to_utf8(small[:], src16[:])
	testing.expect(t, n2 == 1, "truncation stops before whole rune")
	lone := [2]u16{0xD83D, 0x0062}
	dst2: [8]byte
	n3 := utf16_to_utf8(dst2[:], lone[:])
	testing.expect(t, n3 == 4, "unpaired surrogate is replacement width")
	back: [8]u16
	emoji_src := [5]byte{'a', 0xF0, 0x9F, 0x98, 0x80}
	m := utf8_to_utf16(back[:], string(emoji_src[:]))
	testing.expect(t, m == 3 && back[0] == 0x0061 && back[1] == 0xD83D && back[2] == 0xDE00, "utf8 encodes surrogate pair")
	tiny: [1]u16
	m2 := utf8_to_utf16(tiny[:], string(emoji_src[1:]))
	testing.expect(t, m2 == 0, "pair needs two units")
	testing.expect(t, utf16_utf8_len(src16[:]) == 7, "length helper matches decoder")
}

@(test)
test_win_format_class_name :: proc(t: ^testing.T) {
	buf: [48]u16
	n := format_class_name(buf[:], 0x1A2B)
	name := buf[:n]
	testing.expect(t, n == len("OnazWindow.1a2b"), "class name length")
	testing.expect(t, buf[n] == 0, "null terminated")
	buf2: [48]u16
	n2 := format_class_name(buf2[:], 0x1A2C)
	testing.expect(t, n2 == n && buf2[11] == u16('1') && buf2[n2 - 1] == u16('c'), "different seed different name")
	testing.expect(t, name[0] == u16('O') && name[10] == u16('.'), "prefix shape")
}

@(test)
test_win_backend_validation_preopen :: proc(t: ^testing.T) {
	p, err := platform_init()
	testing.expect(t, err == nil && p != nil, "platform_init")
	defer platform_destroy(p)
	_, werr := wait_events(p, 0)
	testing.expect(t, werr == Error(Platform_Error.Unsupported), "wait before first open unsupported")
	testing.expect(t, wake(p) == Error(Platform_Error.Unsupported), "wake before first open unsupported")
	_, oerr := window_open(p, "x", 0, 10)
	testing.expect(t, oerr == Error(Platform_Error.Bad_Input), "zero width rejected before os")
}
