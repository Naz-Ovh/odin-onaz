package text

import "core:testing"
import "core:unicode/utf8"

// Fake shaper data for layout_into: grapheme clusters at a fixed
// advance per cluster, built here so layout is tested on every OS
// without any backend glyphs. Backend-shaped clusters are the
// caller's job; this mirrors their tiling contract.
@(private)
fake_metrics :: proc() -> Paragraph_Metrics {
	return {ellipsis_w = 10, ascent = 8, descent = 2, line_height = 10}
}

@(private)
fake_data :: proc(text: string, clusters: []Cluster, advances: []i32, w: i32) -> ([]Cluster, []i32) {
	idx := 0
	it := utf8.decode_grapheme_iterator_make(text)
	for seg, g in utf8.decode_grapheme_iterate(&it) {
		clusters[idx] = Cluster{g.byte_index, g.byte_index + len(seg), Script_Id(1), 0, Font_Id(1)}
		advances[idx] = w
		idx += 1
	}
	return clusters[:idx], advances[:idx]
}

@(test)
test_paragraph_newline_splits :: proc(t: ^testing.T) {
	text := "ab\ncd\n"
	cs: [8]Cluster
	ad: [8]i32
	clusters, advances := fake_data(text, cs[:], ad[:], 10)
	lines: [4]Line
	runs: [4]Positioned_Run
	lc, rc, err := layout_into(text, clusters, advances, fake_metrics(), {}, lines[:], runs[:])
	testing.expect_value(t, err, Text_Error.None)
	testing.expect_value(t, lc, 3)
	testing.expect_value(t, rc, 2)
	if err != nil || lc != 3 {
		return
	}
	testing.expect_value(t, text[lines[0].start:lines[0].end], "ab")
	testing.expect_value(t, text[lines[1].start:lines[1].end], "cd")
	testing.expect_value(t, lines[2].start, len(text))
	testing.expect_value(t, lines[2].end, len(text))
	testing.expect_value(t, lines[0].width, i32(20))
	testing.expect_value(t, lines[0].baseline_y, i32(8))
	testing.expect_value(t, lines[1].baseline_y, i32(18))
	testing.expect_value(t, lines[2].baseline_y, i32(28))
	testing.expect_value(t, lines[0].run_count, 1)
	testing.expect_value(t, lines[2].run_count, 0)
}

@(test)
test_paragraph_wrap_at_spaces :: proc(t: ^testing.T) {
	text := "aa bb cc"
	cs: [8]Cluster
	ad: [8]i32
	clusters, advances := fake_data(text, cs[:], ad[:], 10)
	lines: [4]Line
	runs: [4]Positioned_Run
	lc, _, err := layout_into(text, clusters, advances, fake_metrics(), {max_width = 50}, lines[:], runs[:])
	testing.expect_value(t, err, Text_Error.None)
	testing.expect_value(t, lc, 2)
	if err != nil || lc != 2 {
		return
	}
	// Exactly-full first line: trailing space excluded from width.
	testing.expect_value(t, text[lines[0].start:lines[0].end], "aa bb")
	testing.expect_value(t, lines[0].width, i32(50))
	testing.expect_value(t, text[lines[1].start:lines[1].end], "cc")
	testing.expect_value(t, lines[1].start, 6)
}

@(test)
test_paragraph_long_word_breaks_between_clusters :: proc(t: ^testing.T) {
	text := "abcdef"
	cs: [6]Cluster
	ad: [6]i32
	clusters, advances := fake_data(text, cs[:], ad[:], 10)
	lines: [4]Line
	runs: [4]Positioned_Run
	lc, _, err := layout_into(text, clusters, advances, fake_metrics(), {max_width = 35}, lines[:], runs[:])
	testing.expect_value(t, err, Text_Error.None)
	testing.expect_value(t, lc, 2)
	if err != nil || lc != 2 {
		return
	}
	testing.expect_value(t, text[lines[0].start:lines[0].end], "abc")
	testing.expect_value(t, text[lines[1].start:lines[1].end], "def")
}

@(test)
test_paragraph_bengali_cluster_never_split :: proc(t: ^testing.T) {
	// Two indivisible Bengali clusters plus a Latin tail: the wrap
	// must fall between clusters, never inside one.
	text := "বাংলাx"
	end_a := len("বাং")
	end_b := len("বাংলা")
	clusters := [3]Cluster {
		{0, end_a, Script_Id(1), 0, Font_Id(1)},
		{end_a, end_b, Script_Id(1), 0, Font_Id(1)},
		{end_b, len(text), Script_Id(2), 0, Font_Id(1)},
	}
	advances := [3]i32{30, 30, 10}
	lines: [3]Line
	runs: [4]Positioned_Run
	lc, _, err := layout_into(text, clusters[:], advances[:], fake_metrics(), {max_width = 45}, lines[:], runs[:])
	testing.expect_value(t, err, Text_Error.None)
	testing.expect_value(t, lc, 2)
	if err != nil || lc != 2 {
		return
	}
	testing.expect_value(t, lines[0].end, end_a)
	testing.expect_value(t, lines[0].width, i32(30))
	testing.expect_value(t, lines[1].width, i32(40))
	testing.expect_value(t, text[lines[1].start:lines[1].end], "লাx")

	// A single cluster wider than max_width is emitted alone,
	// overflowing, rather than being split.
	one := text[:end_a]
	lc, _, err = layout_into(one, clusters[:1], advances[:1], fake_metrics(), {max_width = 10}, lines[:], runs[:])
	testing.expect_value(t, err, Text_Error.None)
	testing.expect_value(t, lc, 1)
	if err == nil && lc == 1 {
		testing.expect_value(t, lines[0].width, i32(30))
		testing.expect_value(t, lines[0].end, end_a)
	}
	// A single cluster wider than max_width is emitted alone.
	lc, _, err = layout_into(text, clusters[:1], advances[:1], fake_metrics(), {max_width = 10}, lines[:], runs[:])
	// clusters[:1] no longer tiles text, so this must be Bad_Span.
	testing.expect_value(t, err, Text_Error.Bad_Span)
	testing.expect_value(t, lc, 0)
}

@(test)
test_paragraph_cjk_breaks_between_ideographs :: proc(t: ^testing.T) {
	text := "漢字漢字"
	cs: [4]Cluster
	ad: [4]i32
	clusters, advances := fake_data(text, cs[:], ad[:], 10)
	lines: [3]Line
	runs: [4]Positioned_Run
	lc, _, err := layout_into(text, clusters, advances, fake_metrics(), {max_width = 25}, lines[:], runs[:])
	testing.expect_value(t, err, Text_Error.None)
	testing.expect_value(t, lc, 2)
	if err != nil || lc != 2 {
		return
	}
	testing.expect_value(t, lines[0].end, 6)
	testing.expect_value(t, lines[1].start, 6)
	testing.expect_value(t, text[lines[0].start:lines[0].end], "漢字")
	testing.expect_value(t, text[lines[1].start:lines[1].end], "漢字")
}

@(test)
test_paragraph_ellipsis_last_line :: proc(t: ^testing.T) {
	text := "aa bb cc dd"
	cs: [12]Cluster
	ad: [12]i32
	clusters, advances := fake_data(text, cs[:], ad[:], 10)
	lines: [3]Line
	runs: [6]Positioned_Run
	opts := Paragraph_Opts{max_width = 50, max_lines = 1, ellipsis = true}
	lc, _, err := layout_into(text, clusters, advances, fake_metrics(), opts, lines[:], runs[:])
	testing.expect_value(t, err, Text_Error.None)
	testing.expect_value(t, lc, 1)
	if err != nil || lc != 1 {
		return
	}
	testing.expect(t, lines[0].ellipsized)
	testing.expect_value(t, text[lines[0].start:lines[0].end], "aa")
	testing.expect_value(t, lines[0].width, i32(30)) // "aa" + ellipsis_w

	// Ellipsis wider than the line: empty ellipsized line.
	m := fake_metrics()
	m.ellipsis_w = 60
	lc, _, err = layout_into(text, clusters, advances, m, opts, lines[:], runs[:])
	testing.expect_value(t, err, Text_Error.None)
	testing.expect_value(t, lc, 1)
	if err != nil || lc != 1 {
		return
	}
	testing.expect(t, lines[0].ellipsized)
	testing.expect_value(t, lines[0].width, i32(0))
	testing.expect_value(t, lines[0].start, lines[0].end)
}

@(test)
test_paragraph_alignment_offsets :: proc(t: ^testing.T) {
	text := "a\nbb"
	cs: [4]Cluster
	ad: [4]i32
	clusters, advances := fake_data(text, cs[:], ad[:], 10)
	lines: [3]Line
	runs: [4]Positioned_Run
	lc, _, err := layout_into(text, clusters, advances, fake_metrics(), {max_width = 40, align = .Center}, lines[:], runs[:])
	testing.expect_value(t, err, Text_Error.None)
	testing.expect_value(t, lc, 2)
	if err != nil || lc != 2 {
		return
	}
	testing.expect_value(t, lines[0].x, i32(15))
	testing.expect_value(t, lines[1].x, i32(10))
	if len(runs) > 0 {
		testing.expect_value(t, runs[0].x, i32(15))
	}
	_, _, err = layout_into(text, clusters, advances, fake_metrics(), {max_width = 40, align = .End}, lines[:], runs[:])
	testing.expect_value(t, err, Text_Error.None)
	testing.expect_value(t, lines[0].x, i32(30))
	testing.expect_value(t, lines[1].x, i32(20))
}

@(test)
test_paragraph_counts_and_validation :: proc(t: ^testing.T) {
	text := "ab\ncd"
	cs: [6]Cluster
	ad: [6]i32
	clusters, advances := fake_data(text, cs[:], ad[:], 10)
	sentinel := Line{-99, -99, -99, -99, -99, -99, -99, false, -99, -99}
	lines: [2]Line
	lines[0] = sentinel
	runs: [2]Positioned_Run
	lc, rc, err := layout_into(text, clusters, advances, fake_metrics(), {}, lines[:1], runs[:])
	testing.expect_value(t, err, Text_Error.Buffer_Too_Small)
	testing.expect_value(t, lc, 2)
	testing.expect_value(t, rc, 2)
	testing.expect_value(t, lines[0], sentinel)

	lc, rc, err = layout_into(text, clusters, advances, fake_metrics(), {}, nil, nil)
	testing.expect_value(t, err, Text_Error.Buffer_Too_Small)
	testing.expect_value(t, lc, 2)
	testing.expect_value(t, rc, 2)

	// Advances length mismatch and bad options precede any sizing.
	_, _, err = layout_into(text, clusters, advances[:2], fake_metrics(), {}, lines[:], runs[:])
	testing.expect_value(t, err, Text_Error.Bad_Advance)
	_, _, err = layout_into(text, clusters, advances, fake_metrics(), {max_lines = -1}, nil, nil)
	testing.expect_value(t, err, Text_Error.Bad_Options)
	gap := [2]Cluster{{0, 1, Script_Id(1), 0, Font_Id(1)}, {3, 5, Script_Id(1), 0, Font_Id(1)}}
	_, _, err = layout_into(text[:5], gap[:], advances[:2], fake_metrics(), {}, nil, nil)
	testing.expect_value(t, err, Text_Error.Bad_Span)
	bad := [1]Cluster{{0, 4, Script_Id(1), 0, Font_Id(1)}}
	adv1 := [1]i32{10}
	trunc := "বাংলা"
	_, _, err = layout_into(trunc[:4], bad[:], adv1[:], fake_metrics(), {}, nil, nil)
	testing.expect_value(t, err, Text_Error.Invalid_Utf8)
}

@(test)
test_paragraph_run_segments_positioned :: proc(t: ^testing.T) {
	text := "ab"
	cs: [2]Cluster
	ad: [2]i32
	clusters, advances := fake_data(text, cs[:], ad[:], 10)
	clusters[1].font = Font_Id(2)
	lines: [2]Line
	runs: [2]Positioned_Run
	lc, rc, err := layout_into(text, clusters, advances, fake_metrics(), {}, lines[:], runs[:])
	testing.expect_value(t, err, Text_Error.None)
	testing.expect_value(t, lc, 1)
	testing.expect_value(t, rc, 2)
	if err != nil {
		return
	}
	testing.expect_value(t, runs[0].x, i32(0))
	testing.expect_value(t, runs[1].x, i32(10))
	testing.expect_value(t, runs[1].run.font, Font_Id(2))
	testing.expect_value(t, runs[1].run.start, 1)
	testing.expect_value(t, runs[1].line, 0)
}

@(test)
test_break_classes_subset :: proc(t: ^testing.T) {
	testing.expect_value(t, break_class('a'), Break_Class.Other)
	testing.expect_value(t, break_class(' '), Break_Class.Space)
	testing.expect_value(t, break_class(rune(10)), Break_Class.Mandatory_Break)
	testing.expect_value(t, break_class(0x200D), Break_Class.ZWJ)
	testing.expect_value(t, break_class(0x0301), Break_Class.Extend)
	testing.expect_value(t, break_class('漢'), Break_Class.Ideographic)
	testing.expect_value(t, break_class(0x09CD), Break_Class.Extend) // Bengali virama linker
	testing.expect_value(t, break_class(0x1F1E6), Break_Class.Regional_Indicator)
	testing.expect_value(t, break_class('5'), Break_Class.Numeric)
}

@(test)
test_paragraph_unloaded_engine_errors :: proc(t: ^testing.T) {
	e: Engine
	lay, err := layout_paragraph(&e, "hi", {})
	testing.expect(t, err != nil)
	delete_paragraph_layout(&lay)
}

@(test)
test_round_advances_carries_the_remainder :: proc(t: ^testing.T) {
	text := "aaaaaaaaaa\naaaaaaaaaa"
	cs: [24]Cluster
	ad: [24]i32
	clusters, advances := fake_data(text, cs[:], ad[:], 0)
	raw: [24]i32
	for _, i in clusters {
		raw[i] = 7 * 64 + 28 // 7.44 pixels
	}
	round_advances(text, clusters, raw[:], advances)
	testing.expect_value(t, advances[10], i32(0)) // the hard break
	for first in 0 ..< 10 {
		sum: i32
		for i in first ..< 10 {
			sum += advances[i]
			exact := (raw[0] * i32(i - first + 1) + 32) >> 6
			testing.expectf(t, abs(sum - exact) <= 1, "clusters %v to %v take %v px instead of %v", first, i, sum, exact)
			testing.expect_value(t, advances[11 + i], advances[i]) // a new line starts over
		}
	}
}
