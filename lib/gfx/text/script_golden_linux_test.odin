#+build linux
#+private
package text

import "core:strings"
import "core:testing"
import "core:unicode/utf8"

// T5 golden tests over real shaping. Every test loads the
// engine and checks font coverage first; when the HarfBuzz /
// FreeType / fontconfig libraries or a needed font are absent
// (or no single loaded font covers a string), the test returns
// and skips cleanly instead of failing. Golden data is glyph
// counts, glyph ids/clusters and run order, never pixels.

// golden_load loads an engine for a golden test, reporting
// false (skip) when the libraries are unavailable.
@(private)
golden_load :: proc(e: ^Engine) -> bool {
	return load(e) == nil
}

// golden_covers reports whether some loaded slot covers every
// rune of s (marks included; ZWJ/VS16 are covered by most fonts).
@(private)
golden_covers :: proc(e: ^Engine, s: string) -> bool {
	for r in s {
		found := false
		for i in 0 ..< len(e.fonts) {
			if font_covers(e, i, r) {
				found = true
				break
			}
		}
		if !found {
			return false
		}
	}
	return true
}

// golden_same_font_covers reports whether one single slot covers
// every rune of s (so shaping does not split fonts mid-string).
@(private)
golden_same_font_covers :: proc(e: ^Engine, s: string) -> bool {
	for i in 0 ..< len(e.fonts) {
		all := true
		for r in s {
			if !font_covers(e, i, r) {
				all = false
				break
			}
		}
		if all {
			return true
		}
	}
	return false
}

// golden_boundary_forbidden reports whether byte offset off
// falls strictly inside the conjunct/ZWJ sequence at the given
// rune offsets (before a virama/ZWJ or right after it).
@(private)
golden_boundary_forbidden :: proc(off: int, cuts: []int) -> bool {
	for c in cuts {
		if off == c {
			return true
		}
	}
	return false
}

// test_golden_bangla_conjuncts: "sha" (ka-virama-"ssa") and
// "stra" (sa-virama-ta-virama-ra) shape to fewer glyphs than
// code points (golden: 1 and 2), stay one grapheme cluster each,
// and a wrap never lands between a virama and its consonant.
@(test)
test_golden_bangla_conjuncts :: proc(t: ^testing.T) {
	e: Engine
	if !golden_load(&e) {
		return
	}
	defer unload(&e)
	ks := "\u0995\u09cd\u09b7"
	stra := "\u09b8\u09cd\u09a4\u09cd\u09b0"
	if !golden_same_font_covers(&e, ks) || !golden_same_font_covers(&e, stra) {
		return
	}
	g1, err1 := shape(&e, ks)
	testing.expect_value(t, err1, nil)
	defer delete(g1)
	testing.expect_value(t, utf8.rune_count_in_string(ks), 3)
	testing.expect_value(t, len(g1), 1)
	if len(g1) == 1 {
		testing.expect_value(t, g1[0].cluster, u32(0))
	}
	g2, err2 := shape(&e, stra)
	testing.expect_value(t, err2, nil)
	defer delete(g2)
	testing.expect_value(t, utf8.rune_count_in_string(stra), 5)
	testing.expect_value(t, len(g2), 2)
	if len(g1) == 1 && len(g2) == 2 {
		testing.expect_value(t, g2[0].font, g2[1].font)
		testing.expect_value(t, g2[0].cluster, u32(0))
		testing.expect_value(t, g2[1].cluster, u32(6))
	}

	parts := [3]string{ks, " ", stra}
	text := strings.concatenate(parts[:])
	defer delete(text)
	lay, lerr := layout_paragraph(&e, text, {})
	testing.expect_value(t, lerr, nil)
	if lerr != nil {
		return
	}
	defer delete_paragraph_layout(&lay)
	testing.expect_value(t, len(lay.clusters), 3)
	if len(lay.clusters) == 3 {
		testing.expect_value(t, lay.clusters[0].end - lay.clusters[0].start, 9)
		testing.expect_value(t, lay.clusters[2].end - lay.clusters[2].start, 15)
	}
	if len(lay.lines) != 1 {
		return
	}
	wrapped_w := lay.lines[0].width - 1
	wrapped, werr := layout_paragraph(&e, text, {max_width = wrapped_w})
	testing.expect_value(t, werr, nil)
	if werr != nil {
		return
	}
	defer delete_paragraph_layout(&wrapped)
	testing.expect_value(t, len(wrapped.lines), 2)
	// Forbidden line boundaries: at a virama (byte 3, 13, 19) or
	// immediately after one (6, 16, 22) inside either conjunct.
	cuts := [6]int{3, 6, 13, 16, 19, 22}
	for line in wrapped.lines {
		testing.expect(t, !golden_boundary_forbidden(line.start, cuts[:]))
		testing.expect(t, !golden_boundary_forbidden(line.end, cuts[:]))
	}
}

// test_golden_arabic_joining: a letter's initial joining form
// has a different glyph id than its isolated form; shaping
// returns glyphs in visual (right-to-left) cluster order and
// the laid-out run is level 1 with the Arabic script.
@(test)
test_golden_arabic_joining :: proc(t: ^testing.T) {
	e: Engine
	if !golden_load(&e) {
		return
	}
	defer unload(&e)
	beh := "\u0628"
	behbeh := "\u0628\u0628"
	abc := "\u0627\u0628\u062c"
	if !golden_same_font_covers(&e, abc) {
		return
	}
	iso, ierr := shape(&e, beh)
	testing.expect_value(t, ierr, nil)
	defer delete(iso)
	joined, jerr := shape(&e, behbeh)
	testing.expect_value(t, jerr, nil)
	defer delete(joined)
	testing.expect_value(t, len(iso), 1)
	testing.expect_value(t, len(joined), 2)
	if len(iso) == 1 && len(joined) == 2 {
		testing.expect_value(t, joined[0].font, iso[0].font)
		testing.expect(t, joined[0].id != iso[0].id)
		testing.expect_value(t, joined[0].cluster, u32(2))
		testing.expect_value(t, joined[1].cluster, u32(0))
	}
	tri, terr := shape(&e, abc)
	testing.expect_value(t, terr, nil)
	defer delete(tri)
	testing.expect_value(t, len(tri), 3)
	if len(tri) == 3 {
		testing.expect_value(t, tri[0].cluster, u32(4))
		testing.expect_value(t, tri[1].cluster, u32(2))
		testing.expect_value(t, tri[2].cluster, u32(0))
	}

	lay, lerr := layout_paragraph(&e, abc, {})
	testing.expect_value(t, lerr, nil)
	if lerr != nil {
		return
	}
	defer delete_paragraph_layout(&lay)
	testing.expect_value(t, len(lay.runs), 1)
	if len(lay.runs) == 1 {
		testing.expect_value(t, lay.runs[0].level, u8(1))
		testing.expect_value(t, lay.runs[0].run.script, Script_Id(u32(Text_Script.Arabic)))
	}
}

// test_golden_mixed_visual_order: English + Arabic + numbers in
// one line come out in UAX #9 visual order (golden run texts
// and levels recorded from the reference behavior).
@(test)
test_golden_mixed_visual_order :: proc(t: ^testing.T) {
	e: Engine
	if !golden_load(&e) {
		return
	}
	defer unload(&e)
	text := "abc \u0627\u0628\u062c 123 def"
	if !golden_covers(&e, text) {
		return
	}
	lay, err := layout_paragraph(&e, text, {})
	testing.expect_value(t, err, nil)
	if err != nil {
		return
	}
	defer delete_paragraph_layout(&lay)
	expected_texts := [6]string{"abc ", "123", " ", "\u0627\u0628\u062c", " ", "def"}
	expected_levels := [6]u8{0, 2, 1, 1, 0, 0}
	testing.expect_value(t, len(lay.runs), 6)
	if len(lay.runs) != 6 {
		return
	}
	for exp, i in expected_texts {
		r := lay.runs[i]
		testing.expect_value(t, text[r.run.start:r.run.end], exp)
		testing.expect_value(t, r.level, expected_levels[i])
	}
}

// test_golden_emoji_zwj_cluster: a ZWJ emoji sequence is one
// glyph, one layout cluster, and a wrap never splits it.
@(test)
test_golden_emoji_zwj_cluster :: proc(t: ^testing.T) {
	e: Engine
	if !golden_load(&e) {
		return
	}
	defer unload(&e)
	seq := "\U0001f469\u200d\U0001f4bb"
	if !golden_covers(&e, seq) {
		return
	}
	glyphs, err := shape(&e, seq)
	testing.expect_value(t, err, nil)
	defer delete(glyphs)
	testing.expect_value(t, utf8.rune_count_in_string(seq), 3)
	testing.expect_value(t, len(glyphs), 1)
	if len(glyphs) == 1 {
		testing.expect_value(t, glyphs[0].cluster, u32(0))
	}

	lay, lerr := layout_paragraph(&e, seq, {})
	testing.expect_value(t, lerr, nil)
	if lerr != nil {
		return
	}
	defer delete_paragraph_layout(&lay)
	testing.expect_value(t, len(lay.clusters), 1)
	if len(lay.clusters) == 1 {
		testing.expect_value(t, lay.clusters[0].start, 0)
		testing.expect_value(t, lay.clusters[0].end, len(seq))
	}

	parts := [3]string{"a ", seq, " b"}
	text := strings.concatenate(parts[:])
	defer delete(text)
	full, ferr := layout_paragraph(&e, text, {})
	testing.expect_value(t, ferr, nil)
	if ferr != nil {
		return
	}
	defer delete_paragraph_layout(&full)
	testing.expect_value(t, len(full.clusters), 5)
	if len(full.lines) != 1 {
		return
	}
	wrapped, werr := layout_paragraph(&e, text, {max_width = full.lines[0].width - 1})
	testing.expect_value(t, werr, nil)
	if werr != nil {
		return
	}
	defer delete_paragraph_layout(&wrapped)
	testing.expect_value(t, len(wrapped.lines), 2)
	// The emoji starts at byte 2: cuts after the first emoji
	// (6) and after the ZWJ (9) are inside the sequence.
	cuts := [2]int{6, 9}
	for line in wrapped.lines {
		testing.expect(t, !golden_boundary_forbidden(line.start, cuts[:]))
		testing.expect(t, !golden_boundary_forbidden(line.end, cuts[:]))
	}
	for cl in wrapped.clusters {
		testing.expect(t, !(cl.start > 2 && cl.start < 13))
	}
}
