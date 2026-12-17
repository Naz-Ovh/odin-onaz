package text

import "core:testing"

// Headless tests for the pure darwin text conversions
// (darwin_convert.odin): no OS calls, run on every OS.

@(test)
test_darwin_fixed_rounding :: proc(t: ^testing.T) {
	testing.expect(t, round_fixed_26_6(0) == 0, "zero")
	testing.expect(t, round_fixed_26_6(1.0) == 64, "one point")
	testing.expect(t, round_fixed_26_6(1.5) == 96, "1.5 points")
	testing.expect(t, round_fixed_26_6(0.01) == 1, "tiny rounds up")
	testing.expect(t, round_fixed_26_6(-0.5) == -32, "negative")
	testing.expect(t, float_of_fixed_26_6(64) == 1.0, "inverse")
	testing.expect(t, advance_sum(64) == 1, "64 -> 1px")
	testing.expect(t, advance_sum(96) == 2, "96 -> 2px (1.5 rounds up)")
	testing.expect(t, advance_sum(0) == 0, "0 -> 0px")
}

@(test)
test_darwin_utf16_map :: proc(t: ^testing.T) {
	s := "a😀β"
	units := utf16_units_for_text(s)
	testing.expect(t, units == 4, "a + emoji(2) + beta = 4 units")
	dst := make([]u16, units, context.temp_allocator)
	defer delete(dst, context.temp_allocator)
	offs := make([]i32, units, context.temp_allocator)
	defer delete(offs, context.temp_allocator)
	n := utf8_to_utf16_map(dst, offs, s)
	testing.expect(t, n == 4, "wrote 4 units")
	testing.expect(t, dst[0] == 'a' && dst[3] == 0x03B2, "unit values")
	testing.expect(t, dst[1] == 0xD83D && dst[2] == 0xDE00, "surrogate pair")
	testing.expect(t, offs[0] == 0 && offs[1] == 1 && offs[2] == 1 && offs[3] == 5, "byte offsets (trail shares lead)")
	testing.expect(t, byte_offset_for_unit(offs, 0, len(s)) == 0, "unit 0")
	testing.expect(t, byte_offset_for_unit(offs, 2, len(s)) == 1, "trail unit -> lead byte")
	testing.expect(t, byte_offset_for_unit(offs, 3, len(s)) == 5, "beta byte")
	testing.expect(t, byte_offset_for_unit(offs, 4, len(s)) == len(s), "end unit -> len")
	testing.expect(t, byte_offset_for_unit(offs, 99, len(s)) == len(s), "past end clamps")
	// Empty.
	testing.expect(t, utf16_units_for_text("") == 0, "empty")
	// Invalid byte becomes one FFFD unit.
	testing.expect(t, utf16_to_utf8_darwin([]byte{}, []u16{0xD83D}) == 0, "lone surrogate, no room")
}

@(test)
test_darwin_style_score :: proc(t: ^testing.T) {
	testing.expect(t, style_score_darwin(400, false, 400, false) == 0, "exact match")
	testing.expect(t, style_score_darwin(700, false, 400, false) == 300, "weight distance")
	testing.expect(t, style_score_darwin(400, true, 400, false) == 1000, "italic mismatch")
	testing.expect(t, style_score_darwin(0, false, 0, false) == 0, "defaults both 400")
	testing.expect(t, style_score_darwin(900, true, 900, true) == 0, "heavy italic exact")
}
