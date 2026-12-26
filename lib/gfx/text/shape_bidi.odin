#+build linux, windows, darwin
// One-line right-to-left and mixed text: font runs split at bidi level
// changes, shaped in their direction and joined in visual order.
package text

import "core:unicode/utf8"
import "onaz:gfx/canvas"

// RTL_FIRST is the lowest right-to-left code point; anything below it is
// skipped with one compare.
@(private)
RTL_FIRST :: rune(0x0590)

// rune_is_rtl reports a code point that can put text right-to-left:
// the Hebrew and Arabic blocks and the direction controls.
@(private, require_results)
rune_is_rtl :: proc(r: rune) -> bool {
	// Indic and most other scripts leave after two compares.
	if r <= 0x08ff {
		return r >= RTL_FIRST
	}
	if r < 0x200f {
		return false
	}
	switch r {
	case 0xfb1d ..= 0xfdff, 0xfe70 ..= 0xfeff, 0x10800 ..= 0x10fff, 0x1e800 ..= 0x1efff:
		return true
	case 0x200f, 0x202b, 0x202e, 0x2067:
		return true
	}
	return false
}

// text_is_rtl reports the paragraph direction: that of the first strong
// character (UAX #9 rules P2 and P3).
@(private, require_results)
text_is_rtl :: proc(s: string) -> bool {
	for r in s {
		switch r {
		case 'a' ..= 'z', 'A' ..= 'Z':
			return false // most lines: no table lookup
		case 0x0900 ..= 0x1fff:
			return false // Indic, Thai and other left-to-right scripts
		}
		#partial switch bidi_class(r) {
		case .L:
			return false
		case .R, .AL:
			return true
		}
	}
	return false
}

// Bidi_Segment is a run of one font and one embedding level.
@(private)
Bidi_Segment :: struct {
	start, end, font: i32,
}

// BIDI_LINE_BYTES is the longest line shape_bidi handles without the heap.
@(private)
BIDI_LINE_BYTES :: 256

// shape_bidi appends the shaped line s to out in visual order. A line has no
// more runes or segments than bytes, which sizes every array.
@(private, require_results)
shape_bidi :: proc(e: ^Engine, s: string, out: ^[dynamic]Shaped_Glyph) -> Error {
	if len(s) <= BIDI_LINE_BYTES {
		rune_levels, levels: [BIDI_LINE_BYTES]u8 = ---, ---
		segments: [BIDI_LINE_BYTES]Bidi_Segment = ---
		order: [BIDI_LINE_BYTES]int = ---
		return shape_bidi_in(e, s, rune_levels[:], levels[:], segments[:], order[:], out)
	}
	bytes := make([]u8, 2 * len(s), e.allocator) or_return
	defer delete(bytes, e.allocator)
	segments := make([]Bidi_Segment, len(s), e.allocator) or_return
	defer delete(segments, e.allocator)
	order := make([]int, len(s), e.allocator) or_return
	defer delete(order, e.allocator)
	return shape_bidi_in(e, s, bytes[:len(s)], bytes[len(s):], segments, order, out)
}

// shape_bidi_in is shape_bidi over scratch arrays of len(s) entries or more.
@(private, require_results)
shape_bidi_in :: proc(
	e: ^Engine,
	s: string,
	rune_levels, levels: []u8,
	segments: []Bidi_Segment,
	order: []int,
	out: ^[dynamic]Shaped_Glyph,
) -> Error {
	if _, berr := resolve_bidi_into(s, .Auto, rune_levels, nil); berr != nil {
		return berr
	}
	previous, index, count := -1, 0, 0
	for pos := 0; pos < len(s); index += 1 {
		r, size := utf8.decode_rune_in_string(s[pos:])
		font := previous
		// A space stays with the text before it (every text font has one),
		// so the words of one script shape as one run.
		if r != ' ' || previous < 0 || e.fonts[previous].color {
			next: rune
			if pos + size < len(s) {
				next, _ = utf8.decode_rune_in_string(s[pos + size:])
			}
			font = choose_font(e, r, next, previous)
		}
		if font < 0 {
			return Text_Error.Face_Failed
		}
		if font != previous || levels[count - 1] != rune_levels[index] {
			segments[count] = {i32(pos), i32(pos), i32(font)}
			levels[count] = rune_levels[index]
			count += 1
		}
		pos += size
		segments[count - 1].end = i32(pos)
		previous = font
	}
	if _, oerr := bidi_visual_order(levels[:count], order); oerr != nil {
		return oerr
	}
	for i in order[:count] {
		seg := segments[i]
		shape_segment(e, s, int(seg.start), int(seg.end), int(seg.font), levels[i] % 2 == 1, out) or_return
	}
	return nil
}

// draw_rtl_ellipsized paints a right-to-left line that does not fit: the
// ellipsis on the left, then as many whole clusters from the right (the
// start of the text) as max_width holds.
@(private, require_results)
draw_rtl_ellipsized :: proc(
	e: ^Engine,
	c: ^canvas.Canvas,
	x, baseline: i32,
	glyphs, ellipsis: []Shaped_Glyph,
	ellipsis_advance: i32,
	color: canvas.Color,
	max_width: i32,
) -> (width: i32, err: Error) {
	kept: i32
	first := len(glyphs)
	for first > 0 {
		begin := first - 1
		cluster_width := glyphs[begin].advance
		for begin > 0 && glyphs[begin - 1].font == glyphs[begin].font && glyphs[begin - 1].cluster == glyphs[begin].cluster {
			begin -= 1
			cluster_width += glyphs[begin].advance
		}
		if (kept + cluster_width + ellipsis_advance + 32) >> 6 > max_width {
			break
		}
		kept += cluster_width
		first = begin
	}
	pen: i32
	for run in ([2][]Shaped_Glyph{ellipsis, glyphs[first:]}) {
		for g in run {
			draw_glyph(e, c, x, baseline, pen, g, color, e.px, font_home_weight(e.fonts[int(g.font)])) or_return
			pen += g.advance
		}
	}
	return (pen + 32) >> 6, nil
}
