#+build windows
// Pure-logic Windows backend tests: UTF-16 conversion,
// script codes, vtable slot offsets, premultiplied
// compositing, and zero-engine safety. None of these
// create a DirectWrite factory, so they run anywhere
// Windows binaries run; the COM paths themselves are
// compile-checked here and exercised on a real Windows
// machine through the playground (see README).
package text

import "core:testing"

// test_dw_utf16_roundtrip checks units, the byte map,
// and the round trip for BMP and astral text.
@(test)
test_dw_utf16_roundtrip :: proc(t: ^testing.T) {
	s := "aé😀বাংলা"
	units, byte_of_unit, err := dw_utf8_to_utf16_map(s, context.temp_allocator)
	testing.expect(t, err == nil)
	defer delete(units, context.temp_allocator)
	defer delete(byte_of_unit, context.temp_allocator)
	// a(1) é(1) 😀(2 units) + 6 Bangla units.
	testing.expect_value(t, len(byte_of_unit), len(units) + 1)
	testing.expect_value(t, byte_of_unit[0], i32(0))
	testing.expect_value(t, byte_of_unit[1], i32(1))
	testing.expect_value(t, byte_of_unit[2], i32(3))
	testing.expect_value(t, byte_of_unit[3], i32(3))
	testing.expect_value(t, byte_of_unit[4], i32(7))
	testing.expect_value(t, byte_of_unit[len(units)], i32(len(s)))
	back, berr := dw_utf16_to_utf8(units, context.temp_allocator)
	testing.expect(t, berr == nil)
	defer delete(back, context.temp_allocator)
	testing.expect_value(t, back, s)
}

// test_dw_utf16_invalid checks lossy decode of bad bytes
// and lone surrogates.
@(test)
test_dw_utf16_invalid :: proc(t: ^testing.T) {
	raw := []byte{0xff, 0x61}
	units, err := dw_utf8_to_utf16(string(raw), context.temp_allocator)
	testing.expect(t, err == nil)
	defer delete(units, context.temp_allocator)
	testing.expect_value(t, len(units), 2)
	testing.expect_value(t, units[0], u16(0xfffd))
	testing.expect_value(t, units[1], u16('a'))
	lone := []u16{0xd800, 0x61, 0xdc00}
	s, serr := dw_utf16_to_utf8(lone, context.temp_allocator)
	testing.expect(t, serr == nil)
	defer delete(s, context.temp_allocator)
	testing.expect_value(t, s, "�a�")
}

// test_dw_script_codes pins the DirectWrite script index
// mapping for the scripts the owner exercises.
@(test)
test_dw_script_codes :: proc(t: ^testing.T) {
	testing.expect_value(t, dw_script_code(.Latin), u16(49))
	testing.expect_value(t, dw_script_code(.Arabic), u16(3))
	testing.expect_value(t, dw_script_code(.Bengali), u16(9))
	testing.expect_value(t, dw_script_code(.Hebrew), u16(36))
	testing.expect_value(t, dw_script_code(.Devanagari), u16(24))
	testing.expect_value(t, dw_script_code(.Common), u16(1))
	testing.expect_value(t, dw_script_code(.Inherited), u16(2))
	testing.expect_value(t, dw_script_code(.Unknown), u16(1))
}

// test_dw_vtable_offsets pins the COM slot indexes the
// padding in ffi_windows.odin depends on.
@(test)
test_dw_vtable_offsets :: proc(t: ^testing.T) {
	ptr := uintptr(size_of(rawptr))
	testing.expect_value(t, offset_of(Dw_Factory5_Vtbl, create_in_memory_font_file_loader), 44 * ptr)
	testing.expect_value(t, offset_of(Dw_Factory2_Vtbl, translate_color_glyph_run), 28 * ptr)
	testing.expect_value(t, offset_of(Dw_Factory2_Vtbl, get_system_font_fallback), 26 * ptr)
	testing.expect_value(t, offset_of(Dw_Font_Face2_Vtbl, is_color_font), 30 * ptr)
	testing.expect_value(t, offset_of(Dw_Font_Face3_Vtbl, get_weight), 37 * ptr)
	testing.expect_value(t, offset_of(Dw_Font_Face3_Vtbl, get_style), 39 * ptr)
	testing.expect_value(t, offset_of(Dw_Font_Face3_Vtbl, get_family_names), 40 * ptr)
	testing.expect_value(t, offset_of(Dw_Factory_Vtbl, create_glyph_run_analysis), 23 * ptr)
	testing.expect_value(t, offset_of(Dw_Factory_Vtbl, create_text_analyzer), 21 * ptr)
}

// test_dw_premult_and_rounding checks the color helpers.
@(test)
test_dw_premult_and_rounding :: proc(t: ^testing.T) {
	testing.expect_value(t, dw_over_premult(0xff0000ff, 0xffff0000), u32(0xffff0000))
	testing.expect_value(t, dw_over_premult(0xff112233, 0x00000000), u32(0xff112233))
	testing.expect_value(t, dw_over_premult(0x00000000, 0x80800000), u32(0x80800000))
	testing.expect_value(t, dw_round_fixed(1.5), i32(96))
	testing.expect_value(t, dw_round_fixed(-1.5), i32(-96))
	testing.expect_value(t, dw_round_fixed(0.0078), i32(0))
	testing.expect_value(t, dw_round_px(1.6), i32(2))
	testing.expect_value(t, dw_tag('s', 'b', 'i', 'x'), u32(0x78696273))
}

// test_dw_guess checks one-line script/direction guesses.
@(test)
test_dw_guess :: proc(t: ^testing.T) {
	testing.expect(t, !dw_guess_rtl("abc"))
	testing.expect(t, !dw_guess_rtl("বাংলা"))
	testing.expect(t, dw_guess_rtl("العربية"))
	testing.expect_value(t, dw_guess_script("বাংলা test"), Text_Script.Bengali)
	testing.expect_value(t, dw_guess_script("test العربية"), Text_Script.Latin)
	testing.expect_value(t, dw_guess_script("123"), Text_Script.Unknown)
}

// test_dw_zero_engine checks the valid zero value needs
// no factory and fails cleanly.
@(test)
test_dw_zero_engine :: proc(t: ^testing.T) {
	e: Engine
	unload(&e)
	unload(&e)
	a, d, h := metrics(&e)
	testing.expect(t, a == 0 && d == 0 && h == 0)
	_, err := measure(&e, "hello")
	testing.expect(t, err != nil)
	testing.expect(t, set_pixel_size(&e, 16) != nil)
	_, rerr := register_font_file(&e, "X", "x.ttf")
	testing.expect(t, rerr != nil)
}
