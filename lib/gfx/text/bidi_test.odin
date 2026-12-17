package text

import "core:testing"

// expect_bidi_levels resolves text and compares levels per rune.
@(private)
expect_bidi_levels :: proc(t: ^testing.T, text: string, dir: Paragraph_Direction, want: []u8) {
	out: [256]u8
	para: [256]u8
	n, err := resolve_bidi_into(text, dir, out[:], para[:])
	testing.expect_value(t, err, Text_Error.None)
	testing.expect_value(t, n, len(want))
	for i in 0 ..< len(want) {
		testing.expect_value(t, out[i], want[i])
	}
}

@(test)
test_bidi_classes_and_scripts :: proc(t: ^testing.T) {
	testing.expect_value(t, bidi_class('a'), Bidi_Class.L)
	testing.expect_value(t, bidi_class('א'), Bidi_Class.R)
	testing.expect_value(t, bidi_class('ا'), Bidi_Class.AL)
	testing.expect_value(t, bidi_class('1'), Bidi_Class.EN)
	testing.expect_value(t, bidi_class('١'), Bidi_Class.AN)
	testing.expect_value(t, bidi_class(' '), Bidi_Class.WS)
	testing.expect_value(t, bidi_class('\n'), Bidi_Class.B)
	testing.expect_value(t, bidi_class(0x2067), Bidi_Class.RLI)
	testing.expect_value(t, bidi_class(0x202B), Bidi_Class.RLE)
	testing.expect_value(t, script_of('a'), Text_Script.Latin)
	testing.expect_value(t, script_of('ا'), Text_Script.Arabic)
	testing.expect_value(t, script_of('א'), Text_Script.Hebrew)
	testing.expect_value(t, script_of('ব'), Text_Script.Bengali)
	testing.expect_value(t, script_of('1'), Text_Script.Common)
	testing.expect_value(t, script_tag(.Arabic), u32(0x41726162))
	testing.expect_value(t, script_tag(.Bengali), u32(0x42656E67))
	testing.expect_value(t, mirrored_rune('('), rune(')'))
	testing.expect_value(t, mirrored_rune(')'), rune('('))
	testing.expect_value(t, mirrored_rune('a'), rune(0))
}

@(test)
test_bidi_pure_ltr_and_bengali :: proc(t: ^testing.T) {
	expect_bidi_levels(t, "abc 123", .Auto, []u8{0, 0, 0, 0, 0, 0, 0})
	expect_bidi_levels(t, "বাংলা", .Auto, []u8{0, 0, 0, 0, 0})
	// Explicit LTR makes Arabic letters level 2 (L in odd embedding).
	expect_bidi_levels(t, "ابج", .RTL, []u8{1, 1, 1})
}

@(test)
test_bidi_pure_arabic_reversed :: proc(t: ^testing.T) {
	text := "ابج"
	out: [8]u8
	n, err := resolve_bidi_into(text, .Auto, out[:], nil)
	testing.expect_value(t, err, Text_Error.None)
	testing.expect_value(t, n, 3)
	visual: [3]int
	vc, verr := bidi_visual_order(out[:n], visual[:])
	testing.expect_value(t, verr, Text_Error.None)
	testing.expect_value(t, vc, 3)
	for v, i in ([3]int{2, 1, 0}) { testing.expect_value(t, visual[i], v) }
}

@(test)
test_bidi_mixed_ltr_arabic_numbers :: proc(t: ^testing.T) {
	// UAX #9 example pattern: LTR paragraph, Arabic run, European
	// numbers (EN after AL became AN, level 2) staying LTR-ordered.
	text := "abc ابج 123 def"
	expect_bidi_levels(t, text, .Auto, []u8{0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 0, 0, 0, 0})
	out: [32]u8
	n, _ := resolve_bidi_into(text, .Auto, out[:], nil)
	visual: [32]int
	_, verr := bidi_visual_order(out[:n], visual[:])
	testing.expect_value(t, verr, Text_Error.None)
	// Visual: abc, space, 123, space, Arabic reversed, space, def
	// (the space after Arabic resolved R, so it travels with the
	// Arabic segment and the numbers sit to its left).
	for v, i in ([15]int{0, 1, 2, 3, 8, 9, 10, 7, 6, 5, 4, 11, 12, 13, 14}) { testing.expect_value(t, visual[i], v) }
}

@(test)
test_bidi_numbers_inside_rtl :: proc(t: ^testing.T) {
	// RTL paragraph: digits keep their LTR order at visual left.
	text := "ابج 123"
	expect_bidi_levels(t, text, .Auto, []u8{1, 1, 1, 1, 2, 2, 2})
	out: [16]u8
	n, _ := resolve_bidi_into(text, .Auto, out[:], nil)
	visual: [16]int
	_, verr := bidi_visual_order(out[:n], visual[:])
	testing.expect_value(t, verr, Text_Error.None)
	for v, i in ([7]int{4, 5, 6, 3, 2, 1, 0}) { testing.expect_value(t, visual[i], v) }
}

@(test)
test_bidi_embedded_rle_lre :: proc(t: ^testing.T) {
	// LRE pushes the least greater even level (2 from 0) and RLE
	// the least greater odd (1, then L implicit +1): both leave
	// the letters at level 2. X9 runes take the preceding level.
	expect_bidi_levels(t, "\u202Aabc\u202C", .LTR, []u8{0, 2, 2, 2, 2})
	expect_bidi_levels(t, "\u202Babc\u202C", .LTR, []u8{0, 2, 2, 2, 2})
}

@(test)
test_bidi_isolates :: proc(t: ^testing.T) {
	// RLI isolate in an LTR paragraph.
	expect_bidi_levels(t, "abc \u2067ابج\u2069 def", .Auto, []u8{0, 0, 0, 0, 0, 1, 1, 1, 0, 0, 0, 0, 0})
	// FSI resolving to RLI from its content; initiator/PDI at 0.
	expect_bidi_levels(t, "\u2068ابج\u2069", .Auto, []u8{0, 1, 1, 1, 0})
	// FSI resolving to LRI (Latin content inside Arabic paragraph).
	expect_bidi_levels(t, "ابج \u2068abc\u2069 ابج", .Auto, []u8{1, 1, 1, 1, 1, 2, 2, 2, 1, 1, 1, 1, 1})
}

@(test)
test_bidi_paragraphs_split_at_b :: proc(t: ^testing.T) {
	// Second paragraph starts fresh: Arabic first strong -> RTL.
	expect_bidi_levels(t, "abc\nابج", .Auto, []u8{0, 0, 0, 0, 1, 1, 1})
	para: [16]u8
	out: [16]u8
	_, err := resolve_bidi_into("abc\nابج\ndef", .Auto, out[:], para[:])
	testing.expect_value(t, err, Text_Error.None)
	testing.expect_value(t, para[4], u8(1))
	testing.expect_value(t, para[8], u8(0))
}

@(test)
test_bidi_counts_and_validation :: proc(t: ^testing.T) {
	out: [2]u8
	n, err := resolve_bidi_into("abc", .Auto, out[:], nil)
	testing.expect_value(t, err, Text_Error.Buffer_Too_Small)
	testing.expect_value(t, n, 3)
	testing.expect_value(t, out[0], u8(0))
	bad_bytes := [3]u8{'a', 0xFF, 'b'}
	bad := string(bad_bytes[:])
	n, err = resolve_bidi_into(bad, .Auto, out[:], nil)
	testing.expect_value(t, err, Text_Error.Invalid_Utf8)
	testing.expect_value(t, n, 0)
	// Allocating convenience agrees and is caller-freed.
	levels, lerr := bidi_levels("ابج", .Auto)
	testing.expect_value(t, lerr, nil)
	if lerr == nil {
		defer delete(levels)
		for v, i in ([3]u8{1, 1, 1}) { testing.expect_value(t, levels[i], v) }
	}
}

// Subset of BidiCharacterTest.txt (Unicode 17 test file shipped
// with go-text/typesetting; classes used here are unchanged in
// Unicode 16 tables): fields are code points, paragraph direction
// (0/1/2 mapped to LTR/RTL/Auto), resolved levels and L2 visual
// order. Cases with X9 'x' levels are excluded.
@(test)
test_bidi_character_subset :: proc(t: ^testing.T) {
	Case :: struct {
		text:   string,
		dir:    Paragraph_Direction,
		levels: []u8,
		visual: []int,
	}
	cases := []Case{
		{"אב(גד[&ef].)gh", .LTR, {1, 1, 0, 1, 1, 0, 0, 0, 0, 0, 0, 0, 0, 0}, {1, 0, 2, 4, 3, 5, 6, 7, 8, 9, 10, 11, 12, 13}},
		{"אב(גד[&ef].)gh", .RTL, {1, 1, 1, 1, 1, 1, 1, 2, 2, 1, 1, 1, 2, 2}, {12, 13, 11, 10, 9, 7, 8, 6, 5, 4, 3, 2, 1, 0}},
		{"abc (def ابج) אבג", .LTR, {0, 0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 0, 0, 1, 1, 1}, {0, 1, 2, 3, 4, 5, 6, 7, 8, 11, 10, 9, 12, 13, 16, 15, 14}},
		{"abc (def ابج) אבג", .RTL, {2, 2, 2, 1, 1, 2, 2, 2, 1, 1, 1, 1, 1, 1, 1, 1, 1}, {16, 15, 14, 13, 12, 11, 10, 9, 8, 5, 6, 7, 4, 3, 0, 1, 2}},
		{"a(b⁧אf⁩ה)ו", .LTR, {0, 0, 0, 0, 1, 2, 0, 1, 0, 1}, {0, 1, 2, 3, 5, 4, 6, 7, 8, 9}},
		{"a(b[c⁨א⁩d]e)f", .LTR, {0, 0, 0, 0, 0, 0, 1, 0, 0, 0, 0, 0, 0}, {0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12}},
		{"(אا) 1-2", .RTL, {1, 1, 1, 1, 1, 2, 1, 2}, {7, 6, 5, 4, 3, 2, 1, 0}},
		{"⁦))١(ا)", .RTL, {1, 2, 2, 4, 3, 3, 3}, {1, 2, 6, 5, 4, 3, 0}},
	}
	for c in cases {
		out: [64]u8
		n, err := resolve_bidi_into(c.text, c.dir, out[:], nil)
		testing.expect_value(t, err, Text_Error.None)
		testing.expect_value(t, n, len(c.levels))
		for i in 0 ..< len(c.levels) {
			testing.expect_value(t, out[i], c.levels[i])
		}
		visual: [64]int
		vc, verr := bidi_visual_order(out[:n], visual[:])
		testing.expect_value(t, verr, Text_Error.None)
		testing.expect_value(t, vc, len(c.visual))
		for i in 0 ..< len(c.visual) {
			testing.expect_value(t, visual[i], c.visual[i])
		}
	}
}

@(test)
test_bidi_long_text_temp_workspace :: proc(t: ^testing.T) {
	// Over BIDI_STACK_RUNES: exercises the temp-scratch path.
	buf: [1200]u8
	used := 0
	for _ in 0 ..< 300 {
		used += copy(buf[used:], "اب")
	}
	text := string(buf[:used])
	levels, err := bidi_levels(text, .Auto)
	testing.expect_value(t, err, nil)
	if err == nil {
		defer delete(levels)
		// 300 repetitions of a 2-letter string: 600 runes.
		testing.expect(t, len(levels) == 600)
		for lev in levels {
			testing.expect_value(t, lev, u8(1))
		}
	}
}

@(test)
test_layout_bidi_visual_runs :: proc(t: ^testing.T) {
	text := "abc ابج 123 def"
	cs: [16]Cluster
	ad: [16]i32
	clusters, advances := fake_data(text, cs[:], ad[:], 10)
	lines: [2]Line
	runs: [8]Positioned_Run
	lc, rc, err := layout_into(text, clusters, advances, fake_metrics(), {}, lines[:], runs[:])
	testing.expect_value(t, err, Text_Error.None)
	testing.expect_value(t, lc, 1)
	testing.expect_value(t, rc, 4)
	if err != nil || rc != 4 {
		return
	}
	// Visual order: LTR run, digits (level 2), Arabic+space (1), LTR tail.
	testing.expect_value(t, text[runs[0].run.start:runs[0].run.end], "abc ")
	testing.expect_value(t, runs[0].level, u8(0))
	testing.expect_value(t, runs[0].x, i32(0))
	testing.expect_value(t, text[runs[1].run.start:runs[1].run.end], "123")
	testing.expect_value(t, runs[1].level, u8(2))
	testing.expect_value(t, runs[1].x, i32(40))
	testing.expect_value(t, text[runs[2].run.start:runs[2].run.end], "ابج ")
	testing.expect_value(t, runs[2].level, u8(1))
	testing.expect_value(t, runs[2].x, i32(70))
	testing.expect_value(t, text[runs[3].run.start:runs[3].run.end], " def")
	testing.expect_value(t, runs[3].level, u8(0))
	testing.expect_value(t, runs[3].x, i32(110))
}

@(test)
test_layout_bidi_wrapped_rtl_per_line :: proc(t: ^testing.T) {
	text := "ابج 123 ابج"
	cs: [16]Cluster
	ad: [16]i32
	clusters, advances := fake_data(text, cs[:], ad[:], 10)
	lines: [3]Line
	runs: [6]Positioned_Run
	opts := Paragraph_Opts{max_width = 70}
	lc, rc, err := layout_into(text, clusters, advances, fake_metrics(), opts, lines[:], runs[:])
	testing.expect_value(t, err, Text_Error.None)
	testing.expect_value(t, lc, 2)
	if err != nil || lc != 2 {
		return
	}
	// Line 1 reorders on its own: digits left of the Arabic run.
	testing.expect_value(t, lines[0].run_count, 2)
	testing.expect_value(t, text[runs[0].run.start:runs[0].run.end], "123")
	testing.expect_value(t, runs[0].level, u8(2))
	testing.expect_value(t, runs[0].x, i32(0))
	testing.expect_value(t, text[runs[1].run.start:runs[1].run.end], "ابج ")
	testing.expect_value(t, runs[1].level, u8(1))
	testing.expect_value(t, runs[1].x, i32(30))
	// RTL Start alignment: short line 2 sits at the right edge.
	testing.expect_value(t, lines[1].x, i32(40))
	testing.expect_value(t, runs[2].x, i32(40))
	testing.expect_value(t, runs[2].level, u8(1))
	_ = rc
}

@(test)
test_layout_bidi_isolate_runs :: proc(t: ^testing.T) {
	text := "abc \u2067ابج\u2069 def"
	cs: [20]Cluster
	ad: [20]i32
	clusters, advances := fake_data(text, cs[:], ad[:], 10)
	lines: [2]Line
	runs: [6]Positioned_Run
	lc, rc, err := layout_into(text, clusters, advances, fake_metrics(), {}, lines[:], runs[:])
	testing.expect_value(t, err, Text_Error.None)
	testing.expect_value(t, lc, 1)
	testing.expect_value(t, rc, 3)
	if err != nil || rc != 3 {
		return
	}
	testing.expect_value(t, runs[1].level, u8(1))
	testing.expect_value(t, text[runs[1].run.start:runs[1].run.end], "ابج")
}
