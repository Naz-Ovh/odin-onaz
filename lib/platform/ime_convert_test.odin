package platform

import "core:testing"

// Portable tests for the Windows IMM32 pure logic
// (ime_convert.odin). No build tag: these run on every OS,
// including headless Linux, so the composition planning,
// cursor mapping and clipboard CRLF conversion are covered
// without a Windows machine. The IMM32 calls themselves
// (ime_windows.odin) are owner-tested on Windows (README).

@(test)
test_ime_plan_ordering :: proc(t: ^testing.T) {
	// Bare preedit update with an applied preedit replaces
	// directly: no clear in between (Linux done semantics).
	p1 := ime_plan_for(true, false, true, false)
	testing.expect(t, !p1.clear_preedit && !p1.has_commit && p1.has_preedit, "preedit replaces directly")
	// Commit clears the old preedit first, then commits.
	p2 := ime_plan_for(true, true, false, false)
	testing.expect(t, p2.clear_preedit && p2.has_commit && !p2.has_preedit, "commit clears first")
	// First preedit of a composition: nothing to clear.
	p3 := ime_plan_for(false, false, true, false)
	testing.expect(t, !p3.clear_preedit && p3.has_preedit, "first preedit no clear")
	// End of composition clears a shown preedit.
	p4 := ime_plan_for(true, false, false, true)
	testing.expect(t, p4.clear_preedit && !p4.has_commit && !p4.has_preedit, "end clears preedit")
	// End with result text: clear then commit, never preedit.
	p5 := ime_plan_for(true, true, true, true)
	testing.expect(t, p5.clear_preedit && p5.has_commit && !p5.has_preedit, "end commit no preedit")
	// Result arriving with a continuing composition (some
	// IMEs): clear, commit, then show the new preedit.
	p6 := ime_plan_for(true, true, true, false)
	testing.expect(t, p6.clear_preedit && p6.has_commit && p6.has_preedit, "commit then new preedit")
	// Empty update with nothing applied is a no-op plan.
	p7 := ime_plan_for(false, false, false, false)
	testing.expect(t, !p7.clear_preedit && !p7.has_commit && !p7.has_preedit, "empty update no-op")
}

@(test)
test_composition_cursor_offsets :: proc(t: ^testing.T) {
	// "kon" preedit, caret after 'o' (GCS_CURSORPOS=2):
	// begin=2, end spans 'n' = 3.
	src := [3]u16{'k', 'o', 'n'}
	b, e := composition_cursor_byte_offsets(src[:], 2)
	testing.expect(t, b == 2 && e == 3, "ascii caret mid")
	// Caret at end: begin == end == text length.
	b2, e2 := composition_cursor_byte_offsets(src[:], 3)
	testing.expect(t, b2 == 3 && e2 == 3, "ascii caret at end")
	// Caret at start spans the first character.
	b3, e3 := composition_cursor_byte_offsets(src[:], 0)
	testing.expect(t, b3 == 0 && e3 == 1, "ascii caret at start")
	// Multi-byte: "a" + U+00E9 (2 bytes) + "b", caret after
	// the accented char (unit 2) -> byte 3, end spans 'b'.
	src2 := [3]u16{0x0061, 0x00E9, 0x0062}
	b4, e4 := composition_cursor_byte_offsets(src2[:], 2)
	testing.expect(t, b4 == 3 && e4 == 4, "two-byte rune before caret")
	// Surrogate pair (emoji, 4 UTF-8 bytes): caret after the
	// pair (unit 2) -> byte offset past the whole rune.
	src3 := [3]u16{0x0061, 0xD83D, 0xDE00}
	b5, e5 := composition_cursor_byte_offsets(src3[:], 3)
	testing.expect(t, b5 == 5 && e5 == 5, "emoji pair before caret at end")
	// Caret on the trail surrogate backs up to the lead:
	// unit 1 is the high surrogate of the pair at units 1..2,
	// caret positioned there spans the whole emoji.
	b6, e6 := composition_cursor_byte_offsets(src3[:], 2)
	testing.expect(t, b6 == 1 && e6 == 5, "trail caret backs up to lead")
	// Caret past the end clamps.
	b7, e7 := composition_cursor_byte_offsets(src[:], 99)
	testing.expect(t, b7 == 3 && e7 == 3, "past-end cursor clamps")
	// Empty composition: valid zero position (the caller
	// emits -1/-1 only for the clear event).
	b8, e8 := composition_cursor_byte_offsets(nil, 0)
	testing.expect(t, b8 == 0 && e8 == 0, "empty composition zero")
	// Bangla: U+09CD + U+09AF? Use a 3-byte sequence:
	// U+0995 (3 bytes) U+09CD (3 bytes), caret at end.
	src4 := [2]u16{0x0995, 0x09CD}
	b9, e9 := composition_cursor_byte_offsets(src4[:], 2)
	testing.expect(t, b9 == 6 && e9 == 6, "bangla three-byte offsets")
}

@(test)
test_clipboard_crlf_conversion :: proc(t: ^testing.T) {
	// Inbound: CRLF collapses to LF, lone CR becomes LF.
	src := [7]u16{'a', 0x0D, 0x0A, 'b', 0x0D, 'c', 0x0A}
	dst: [16]byte
	n := clipboard_utf16_to_utf8(dst[:], src[:])
	testing.expect(t, n == 6, "CRLF collapses to one LF")
	testing.expect(t, string(dst[:n]) == "a\nb\nc\n", "CRLF and lone CR become LF")
	// Outbound: LF expands to CRLF.
	dst16: [16]u16
	m := utf8_to_utf16_crlf(dst16[:], "a\nb\nc\n")
	testing.expect(t, m == 9, "LF expands to CRLF pair")
	testing.expect(t, dst16[0] == 'a' && dst16[1] == 0x0D && dst16[2] == 0x0A && dst16[3] == 'b', "CRLF written")
	testing.expect(t, utf8_clipboard_utf16_len("a\nb\nc\n") == 9, "length helper agrees")
	// Existing CRLF is not doubled.
	m2 := utf8_to_utf16_crlf(dst16[:], "a\r\nb")
	testing.expect(t, m2 == 4 && dst16[1] == 0x0D && dst16[2] == 0x0A, "existing CRLF kept single")
	testing.expect(t, utf8_clipboard_utf16_len("a\r\nb") == 4, "CRLF length helper")
	// Lone CR outbound becomes CRLF.
	m3 := utf8_to_utf16_crlf(dst16[:], "a\rb")
	testing.expect(t, m3 == 4 && dst16[1] == 0x0D && dst16[2] == 0x0A, "lone CR becomes CRLF")
	// Emoji survives both directions (surrogate pair).
	em := [5]byte{'a', 0xF0, 0x9F, 0x98, 0x80}
	m4 := utf8_to_utf16_crlf(dst16[:], string(em[:]))
	testing.expect(t, m4 == 3 && dst16[1] == 0xD83D && dst16[2] == 0xDE00, "emoji pair outbound")
	dst2: [16]byte
	n2 := clipboard_utf16_to_utf8(dst2[:], dst16[:m4])
	testing.expect(t, n2 == 5 && string(dst2[:n2]) == string(em[:]), "emoji round trip")
	// Truncation never splits a rune.
	small: [2]byte
	n3 := clipboard_utf16_to_utf8(small[:], src[:])
	testing.expect(t, n3 == 2, "inbound truncation stops whole")
}
