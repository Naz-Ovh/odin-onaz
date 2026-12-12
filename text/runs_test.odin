package text

import "core:testing"
import "core:unicode/utf8"

@(private)
offset_after_runes :: proc(text: string, count: int) -> int {
	pos := 0
	for _ in 0 ..< count {
		_, size := utf8.decode_rune_in_string(text[pos:])
		pos += size
	}
	return pos
}

@(private)
append_text :: proc(buf: []u8, used: int, piece: string) -> int {
	return used + copy(buf[used:], piece)
}

@(private)
next_rand :: proc(state: ^u32) -> u32 {
	state^ = state^ * 1664525 + 1013904223
	return state^ >> 16
}

// Bangla syllables: each backend cluster keeps its marks with its base,
// and equal-tagged consecutive clusters merge into one run.
@(test)
test_bangla_clusters_one_run :: proc(t: ^testing.T) {
	text := "বাংলা"
	split := offset_after_runes(text, 3)
	clusters := [2]Cluster {
		{0, split, Script_Id(1), 0, Font_Id(1)},
		{split, len(text), Script_Id(1), 0, Font_Id(1)},
	}
	out: [2]Run
	count, err := build_runs(clusters[:], text, out[:])
	testing.expect_value(t, err, Text_Error.None)
	testing.expect_value(t, count, 1)
	if err == nil {
		testing.expect_value(t, out[0], Run{0, len(text), 0, 2, Script_Id(1), 0, Font_Id(1)})
		testing.expect_value(t, text[out[0].start:out[0].end], text)
	}
}

// Emoji sequences arrive as single backend clusters and stay whole.
@(test)
test_emoji_single_cluster_runs :: proc(t: ^testing.T) {
	for text in ([3]string{"👩‍💻", "❤️", "1️⃣"}) {
		clusters := [1]Cluster{{0, len(text), Script_Id(2), 0, Font_Id(9)}}
		out: [1]Run
		count, err := build_runs(clusters[:], text, out[:])
		testing.expect_value(t, err, Text_Error.None)
		testing.expect_value(t, count, 1)
		if err == nil {
			testing.expect_value(t, out[0].end, len(text))
			testing.expect_value(t, out[0].cluster_count, 1)
		}
	}
}

// Mixed RTL/LTR: runs split on script/level (same font throughout) and
// stay in logical order; visual reordering is not done here.
@(test)
test_mixed_rtl_ltr_logical_runs :: proc(t: ^testing.T) {
	text := "abc אבג def"
	clusters: [11]Cluster
	for i in 0 ..< 11 {
		hebrew := i >= 4 && i <= 6
		script := Script_Id(2) if hebrew else Script_Id(1)
		level: u8 = 1 if hebrew else 0
		clusters[i] = Cluster{offset_after_runes(text, i), offset_after_runes(text, i + 1), script, level, Font_Id(1)}
	}
	out: [3]Run
	count, err := build_runs(clusters[:], text, out[:])
	testing.expect_value(t, err, Text_Error.None)
	testing.expect_value(t, count, 3)
	if err != nil {
		return
	}
	testing.expect_value(t, text[out[0].start:out[0].end], "abc ")
	testing.expect_value(t, text[out[1].start:out[1].end], "אבג")
	testing.expect_value(t, text[out[2].start:out[2].end], " def")
	testing.expect_value(t, out[0].bidi_level, u8(0))
	testing.expect_value(t, out[1].bidi_level, u8(1))
	testing.expect_value(t, out[2].bidi_level, u8(0))
	testing.expect_value(t, out[0].cluster_count, 4)
	testing.expect_value(t, out[1].cluster_count, 3)
	testing.expect_value(t, out[2].cluster_count, 4)
}

// A font change alone splits a run, even with equal script and level.
@(test)
test_font_change_splits_run :: proc(t: ^testing.T) {
	clusters := [2]Cluster {
		{0, 1, Script_Id(1), 0, Font_Id(1)},
		{1, 2, Script_Id(1), 0, Font_Id(2)},
	}
	out: [2]Run
	count, err := build_runs(clusters[:], "ab", out[:])
	testing.expect_value(t, err, Text_Error.None)
	testing.expect_value(t, count, 2)
}

// Malformed UTF-8 is rejected; a validly encoded U+FFFD is accepted as
// an ordinary rune (no replacement happens in this package).
@(test)
test_malformed_and_replacement_char :: proc(t: ^testing.T) {
	out: [3]Run
	bad := "aÿb"
	bad_clusters := [3]Cluster {
		{0, 1, Script_Id(1), 0, Font_Id(1)},
		{1, 2, Script_Id(1), 0, Font_Id(1)},
		{2, 3, Script_Id(1), 0, Font_Id(1)},
	}
	count, err := build_runs(bad_clusters[:], bad, out[:])
	testing.expect_value(t, err, Text_Error.Invalid_Utf8)
	testing.expect_value(t, count, 0)

	// Validation precedes the size check: even a nil out reports it.
	count, err = build_runs(bad_clusters[:], bad, nil)
	testing.expect_value(t, err, Text_Error.Invalid_Utf8)
	testing.expect_value(t, count, 0)

	// Truncated multi-byte sequence inside a cluster.
	full := "বাংলা"
	trunc_clusters := [1]Cluster{{0, 4, Script_Id(1), 0, Font_Id(1)}}
	count, err = build_runs(trunc_clusters[:], full[:4], out[:])
	testing.expect_value(t, err, Text_Error.Invalid_Utf8)
	testing.expect_value(t, count, 0)

	good := "a�b"
	good_clusters := [3]Cluster {
		{0, 1, Script_Id(1), 0, Font_Id(1)},
		{1, 4, Script_Id(1), 0, Font_Id(1)},
		{4, 5, Script_Id(1), 0, Font_Id(1)},
	}
	count, err = build_runs(good_clusters[:], good, out[:])
	testing.expect_value(t, err, Text_Error.None)
	testing.expect_value(t, count, 1)
}

// Spans must tile the text: gaps, overlaps, reorder, empty or
// out-of-range spans and a trailing gap are all Bad_Span.
@(test)
test_bad_spans :: proc(t: ^testing.T) {
	out: [2]Run
	cases := [5][]Cluster {
		{{0, 1, 1, 0, 1}, {2, 3, 1, 0, 1}},
		{{0, 2, 1, 0, 1}, {1, 3, 1, 0, 1}},
		{{0, 0, 1, 0, 1}},
		{{0, 4, 1, 0, 1}},
		{{0, 1, 1, 0, 1}},
	}
	for c in cases {
		count, err := build_runs(c, "abc", out[:])
		testing.expect_value(t, err, Text_Error.Bad_Span)
		testing.expect_value(t, count, 0)
	}
	count, err := build_runs(nil, "abc", out[:])
	testing.expect_value(t, err, Text_Error.Bad_Span)
	testing.expect_value(t, count, 0)
	count, err = build_runs(nil, "", out[:])
	testing.expect_value(t, err, Text_Error.None)
	testing.expect_value(t, count, 0)
	neg := [1]Cluster{{-1, 1, Script_Id(1), 0, Font_Id(1)}}
	count, err = build_runs(neg[:], "a", out[:])
	testing.expect_value(t, err, Text_Error.Bad_Span)
	testing.expect_value(t, count, 0)
}

// A short out returns the required count and writes nothing.
@(test)
test_short_output_required_count :: proc(t: ^testing.T) {
	clusters := [3]Cluster {
		{0, 1, Script_Id(1), 0, Font_Id(1)},
		{1, 3, Script_Id(2), 1, Font_Id(1)},
		{3, 4, Script_Id(1), 0, Font_Id(1)},
	}
	text := "aאb"
	sentinel := Run{-1, -1, -1, -1, Script_Id(99), 9, Font_Id(99)}
	out: [3]Run
	for &r in out {
		r = sentinel
	}
	count, err := build_runs(clusters[:], text, out[:1])
	testing.expect_value(t, err, Text_Error.Buffer_Too_Small)
	testing.expect_value(t, count, 3)
	testing.expect_value(t, out[0], sentinel)

	count, err = build_runs(clusters[:], text, nil)
	testing.expect_value(t, err, Text_Error.Buffer_Too_Small)
	testing.expect_value(t, count, 3)

	count, err = build_runs(clusters[:], text, out[:])
	testing.expect_value(t, err, Text_Error.None)
	testing.expect_value(t, count, 3)
}

// Deterministic property test: random valid tilings (fixed-seed LCG)
// must match a naive reference grouping and tile the text exactly.
@(test)
test_property_matches_reference :: proc(t: ^testing.T) {
	pieces := [6]string{"a", " ", "ব", "া", "א", "👩"}
	scripts := [3]Script_Id{0, 1, 2}
	state: u32 = 0x1234_5678
	for _ in 0 ..< 200 {
		buf: [128]u8
		used := 0
		store: [32]Cluster
		nclusters := 0
		npices := 1 + int(next_rand(&state) % 12)
		for _ in 0 ..< npices {
			piece := pieces[int(next_rand(&state) % u32(len(pieces)))]
			start := used
			used = append_text(buf[:], used, piece)
			script := scripts[int(next_rand(&state) % u32(len(scripts)))]
			level := u8(next_rand(&state) % 2)
			font := Font_Id(next_rand(&state) % 2)
			if nclusters > 0 && next_rand(&state) % 3 == 0 {
				store[nclusters - 1].end = used
			} else {
				store[nclusters] = Cluster{start, used, script, level, font}
				nclusters += 1
			}
		}
		text := string(buf[:used])
		clusters := store[:nclusters]
		expected_store: [32]Run
		nexpected := 0
		for c, i in clusters {
			if i == 0 || c.script != clusters[i - 1].script || c.bidi_level != clusters[i - 1].bidi_level || c.font != clusters[i - 1].font {
				expected_store[nexpected] = Run{c.start, c.end, i, 1, c.script, c.bidi_level, c.font}
				nexpected += 1
			} else {
				expected_store[nexpected - 1].end = c.end
				expected_store[nexpected - 1].cluster_count += 1
			}
		}
		out_store: [32]Run
		count, err := build_runs(clusters, text, out_store[:])
		testing.expect_value(t, err, Text_Error.None)
		testing.expect_value(t, count, nexpected)
		if err != nil {
			continue
		}
		pos := 0
		for i in 0 ..< nexpected {
			testing.expect_value(t, out_store[i], expected_store[i])
			testing.expect_value(t, out_store[i].start, pos)
			testing.expect(t, utf8.valid_string(text[out_store[i].start:out_store[i].end]))
			pos = out_store[i].end
		}
		testing.expect_value(t, pos, len(text))
	}
}
