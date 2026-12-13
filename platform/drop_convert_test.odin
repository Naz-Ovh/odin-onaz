package platform

import "core:testing"

// Pure-logic tests for drop_convert.odin: cursor resource ids,
// checked UTF-16 path conversion and the maximized hit-test inset.
// No build tag: these run headlessly on Linux (the gate's
// `odin test platform`) as well as Windows - nothing here calls an
// OS proc.

@(test)
test_cursor_resource_ids_all_kinds :: proc(t: ^testing.T) {
	// Every Cursor_Kind the contract has (window.odin) maps to its
	// stock IDC_* resource id; axis and diagonal aliases share.
	testing.expect(t, cursor_resource_ids(.Default) == 32512, "Default is IDC_ARROW")
	testing.expect(t, cursor_resource_ids(.Pointer) == 32649, "Pointer is IDC_HAND")
	testing.expect(t, cursor_resource_ids(.Text) == 32513, "Text is IDC_IBEAM")
	testing.expect(t, cursor_resource_ids(.Grabbing) == 32646, "Grabbing is IDC_SIZEALL")
	testing.expect(t, cursor_resource_ids(.Col_Resize) == 32644, "Col_Resize is IDC_SIZEWE")
	testing.expect(t, cursor_resource_ids(.Row_Resize) == 32645, "Row_Resize is IDC_SIZENS")
	testing.expect(t, cursor_resource_ids(.Resize_N) == 32645, "Resize_N is IDC_SIZENS")
	testing.expect(t, cursor_resource_ids(.Resize_S) == 32645, "Resize_S is IDC_SIZENS")
	testing.expect(t, cursor_resource_ids(.Resize_E) == 32644, "Resize_E is IDC_SIZEWE")
	testing.expect(t, cursor_resource_ids(.Resize_W) == 32644, "Resize_W is IDC_SIZEWE")
	testing.expect(t, cursor_resource_ids(.Resize_NE) == 32643, "Resize_NE is IDC_SIZENESW")
	testing.expect(t, cursor_resource_ids(.Resize_NW) == 32642, "Resize_NW is IDC_SIZENWSE")
	testing.expect(t, cursor_resource_ids(.Resize_SE) == 32642, "Resize_SE is IDC_SIZENWSE")
	testing.expect(t, cursor_resource_ids(.Resize_SW) == 32643, "Resize_SW is IDC_SIZENESW")
	// Diagonals differ from each other; axes differ from diagonals.
	testing.expect(t, cursor_resource_ids(.Resize_NW) != cursor_resource_ids(.Resize_NE), "NW and NE diagonals differ")
	testing.expect(t, cursor_resource_ids(.Resize_E) != cursor_resource_ids(.Resize_N), "axis cursors differ")
	// All 14 kinds are covered (no zero id anywhere).
	for kind in Cursor_Kind {
		testing.expect(t, cursor_resource_ids(kind) != 0, "every kind has a nonzero id")
	}
	// Out-of-range casts fall back to the arrow, never zero.
	testing.expect(t, cursor_resource_ids(Cursor_Kind(99)) == 32512, "cast fallback is arrow")
}

@(test)
test_drop_utf16_to_utf8_paths :: proc(t: ^testing.T) {
	// ASCII path.
	ascii := [4]u16{'a', '.', 'b', 'c'}
	dst: [16]byte
	n := drop_utf16_to_utf8(dst[:], ascii[:])
	testing.expect(t, n == 4 && string(dst[:n]) == "a.bc", "ascii path converts")
	// Surrogate pair (emoji in a file name) + accented char.
	mixed := [5]u16{'x', 0xD83D, 0xDE00, 0x00E9, 'y'}
	n2 := drop_utf16_to_utf8(dst[:], mixed[:])
	testing.expect(t, n2 == 1 + 4 + 2 + 1, "pair and accent byte length")
	expected := [8]byte{'x', 0xF0, 0x9F, 0x98, 0x80, 0xC3, 0xA9, 'y'}
	testing.expect(t, string(dst[:n2]) == string(expected[:]), "pair decodes to 4-byte rune")
	// Empty dst writes nothing; empty src writes nothing.
	testing.expect(t, drop_utf16_to_utf8(dst[:0], ascii[:]) == 0, "empty dst")
	testing.expect(t, drop_utf16_to_utf8(dst[:], ascii[:0]) == 0, "empty src")
	// Unpaired surrogate becomes U+FFFD (3 bytes), next unit kept.
	lone := [2]u16{0xD83D, 'b'}
	n3 := drop_utf16_to_utf8(dst[:], lone[:])
	testing.expect(t, n3 == 3 + 1 && dst[0] == 0xEF && dst[3] == 'b', "unpaired surrogate is replacement")
	testing.expect(t, drop_path_utf16_len(mixed[:]) == 8, "length helper matches decoder")
	testing.expect(t, drop_path_utf16_len(lone[:]) == 4, "length helper counts replacement")
}

@(test)
test_drop_utf16_truncation_whole_runes :: proc(t: ^testing.T) {
	// Truncation stops before a rune that does not fit: never a
	// partial UTF-8 sequence in the output.
	mixed := [5]u16{'x', 0xD83D, 0xDE00, 0x00E9, 'y'}
	small: [3]byte
	n := drop_utf16_to_utf8(small[:], mixed[:])
	testing.expect(t, n == 1 && small[0] == 'x', "stops before the 4-byte rune")
	tight: [5]byte
	n2 := drop_utf16_to_utf8(tight[:], mixed[:])
	testing.expect(t, n2 == 5 && tight[4] == 0x80, "4-byte rune fits whole, accent stops")
	// Exactly-full buffer.
	exact: [8]byte
	n3 := drop_utf16_to_utf8(exact[:], mixed[:])
	testing.expect(t, n3 == 8, "exact fit writes all")
}

@(test)
test_drop_paths_batch_truncation :: proc(t: ^testing.T) {
	p1 := [3]u16{'a', 'b', 'c'}
	p2 := [3]u16{'d', 'e', 'f'}
	p3 := [3]u16{'g', 'h', 'i'}
	srcs := [][]u16{p1[:], p2[:], p3[:]}
	// Full fit: 9 bytes, all three paths in order.
	dst: [16]byte
	n := drop_paths_utf16_to_utf8(dst[:], srcs)
	testing.expect(t, n == 9 && string(dst[:n]) == "abcdefghi", "batch fits whole")
	// Buffer fills mid-second-path: prefix kept whole-rune, third
	// path gets nothing (offsets after the cut stay zero).
	small: [4]byte
	n2 := drop_paths_utf16_to_utf8(small[:], srcs)
	testing.expect(t, n2 == 4 && string(small[:n2]) == "abcd", "strict prefix, no partial path")
	// Zero-length buffer: nothing written, no panic.
	testing.expect(t, drop_paths_utf16_to_utf8(dst[:0], srcs) == 0, "zero dst")
	// Empty batch.
	testing.expect(t, drop_paths_utf16_to_utf8(dst[:], srcs[:0]) == 0, "empty batch")
}

@(test)
test_hit_offset_for_maximized :: proc(t: ^testing.T) {
	ox, oy := hit_offset_for_maximized(false, 8, 8)
	testing.expect(t, ox == 0 && oy == 0, "non-maximized has no inset")
	ox2, oy2 := hit_offset_for_maximized(true, 8, 8)
	testing.expect(t, ox2 == 8 && oy2 == 8, "maximized insets by the frame")
	ox3, oy3 := hit_offset_for_maximized(true, 0, 0)
	testing.expect(t, ox3 == 0 && oy3 == 0, "zero frame insets nothing")
}

@(test)
test_nccalcsize_client_rect :: proc(t: ^testing.T) {
	r := Rect{0, 0, 1920, 1080}
	testing.expect(t, nccalcsize_client_rect(r, false, 8, 8) == r, "non-maximized unchanged")
	inset := nccalcsize_client_rect(r, true, 8, 8)
	testing.expect(t, inset.x == 8 && inset.y == 8 && inset.w == 1904 && inset.h == 1064, "maximized insets all sides")
	// Negative frame clamps to zero; inset never below 0-size.
	clamped := nccalcsize_client_rect(r, true, -4, -4)
	testing.expect(t, clamped == r, "negative frame clamps")
	tiny := nccalcsize_client_rect(Rect{0, 0, 10, 10}, true, 8, 8)
	testing.expect(t, tiny.w == 0 && tiny.h == 0, "inset clamps at zero size")
}

@(test)
test_hit_code_for_screen_point_maximized :: proc(t: ^testing.T) {
	drag := Rect{0, 0, 180, 40}
	// Non-maximized: plain hit_test_client (8px edge band).
	testing.expect(t, hit_code_for_screen_point(4, 4, 800, 600, drag, true, 8, true, false, 8, 8) == 13, "top-left corner")
	testing.expect(t, hit_code_for_screen_point(100, 20, 800, 600, drag, true, 8, true, false, 8, 8) == 2, "drag rect is caption")
	// Maximized: the 8px frame inset shifts the test point left/up
	// by the frame, so a point in the 1-frame sliver outside the
	// client area tests at negative client coords - outside the
	// drag rect, hence client (the same policy a non-maximized
	// point outside the drag rect gets). No resize edges while
	// maximized (the policy suppresses them).
	testing.expect(t, hit_code_for_screen_point(4, 4, 800, 600, drag, true, 8, true, true, 8, 8) == 1, "frame sliver tests outside drag rect")
	testing.expect(t, hit_code_for_screen_point(100, 20, 800, 600, drag, true, 8, true, true, 8, 8) == 2, "caption inside frame inset")
	testing.expect(t, hit_code_for_screen_point(12, 12, 800, 600, drag, true, 8, true, false, 8, 8) == 2, "non-maximized caption at same point")
	testing.expect(t, hit_code_for_screen_point(400, 300, 800, 600, drag, true, 8, true, true, 8, 8) == 1, "center is client when maximized")
}
