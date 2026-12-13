#+build linux
package text

import "core:unicode/utf8"

// shape_paragraph is the Linux backend for layout_paragraph. It
// shapes the whole text with HarfBuzz (font runs split exactly like
// the one-line shape path, but newlines are preserved here instead
// of blanked) and reports grapheme clusters tiling the text with
// per-cluster device-pixel advances. Hard-break runes are their own
// grapheme cluster (CR LF pairs stay together) with zero advance.
// Returned slices are allocated with allocator; the caller deletes
// them with the same allocator.
@(private, require_results)
shape_paragraph :: proc(
	e: ^Engine,
	text: string,
	allocator := context.temp_allocator,
) -> (clusters: []Cluster, advances: []i32, pm: Paragraph_Metrics, err: Error) {
	if !e.loaded {
		return nil, nil, {}, Text_Error.Shape_Failed
	}
	a, d, h := metrics(e)
	pm = {ascent = a, descent = d, line_height = h}
	ellipsis, eerr := shape(e, "…")
	defer delete(ellipsis)
	if eerr != nil {
		return nil, nil, {}, eerr
	}
	ell_raw: i32
	for g in ellipsis {
		ell_raw += g.advance
	}
	pm.ellipsis_w = (ell_raw + 32) >> 6
	if len(text) == 0 {
		return nil, nil, pm, nil
	}
	// Sanitized copy: same byte length/offsets, controls other than
	// newline/carriage-return/tab blanked exactly like shape().
	s := make([]u8, len(text), context.temp_allocator) or_return
	defer delete(s, context.temp_allocator)
	copy(s, transmute([]u8)text)
	for &b in s {
		if (b < 0x20 && b != '\n' && b != '\r' && b != '\t') || b == 0x7f {
			b = ' '
		}
	}
	glyphs := make([dynamic]Abs_Glyph, context.temp_allocator)
	defer delete(glyphs)
	if gerr := shape_abs_all(e, string(s), &glyphs); gerr != nil {
		return nil, nil, {}, gerr
	}
	graphemes, _, _ := utf8.grapheme_count(string(s))
	cl := make([]Cluster, graphemes, allocator) or_return
	ad, ad_err := make([]i32, graphemes, allocator)
	if ad_err != nil {
		delete(cl, allocator)
		return nil, nil, {}, ad_err
	}
	clusters, advances = cl, ad
	raw := make([]i32, graphemes, context.temp_allocator) or_return
	defer delete(raw, context.temp_allocator)
	it := utf8.decode_grapheme_iterator_make(string(s))
	idx := 0
	for seg, g in utf8.decode_grapheme_iterate(&it) {
		if idx >= graphemes {
			break
		}
		clusters[idx] = Cluster {
			start = g.byte_index,
			end = g.byte_index + len(seg),
			script = 0,
			bidi_level = 0,
			font = 0,
		}
		idx += 1
	}
	for g in glyphs {
		ci := cluster_index_at(clusters, g.cluster)
		if ci < 0 {
			continue
		}
		raw[ci] += g.advance
		if clusters[ci].font == 0 {
			clusters[ci].font = Font_Id(g.font + 1)
		}
	}
	for i in 0 ..< graphemes {
		if cluster_is_hard_break(text, clusters[i]) {
			advances[i] = 0
		} else {
			advances[i] = (raw[i] + 32) >> 6
		}
		if clusters[i].font > 0 {
			clusters[i].font -= 1
		}
	}
	return clusters, advances, pm, nil
}

// Abs_Glyph is a shaped glyph with its absolute byte cluster offset.
@(private)
Abs_Glyph :: struct {
	font:    int,
	cluster: int,
	advance: i32, // 26.6 fixed point, converted by the caller
}

// cluster_index_at finds the cluster containing byte offset off, or
// -1 when off is outside every cluster (defensive; glyph clusters
// from HarfBuzz always land on a boundary of some grapheme here).
@(private)
cluster_index_at :: proc(clusters: []Cluster, off: int) -> int {
	lo, hi := 0, len(clusters)
	for lo < hi {
		mid := (lo + hi) / 2
		if off < clusters[mid].start {
			hi = mid
		} else if off >= clusters[mid].end {
			lo = mid + 1
		} else {
			return mid
		}
	}
	return -1
}

// shape_abs_all splits s into font runs like shape() and appends
// absolute-cluster glyphs. The substring pointer is passed to
// HarfBuzz at item offset 0 so glyph clusters are run-relative and
// adding the run start is unambiguous.
@(private, require_results)
shape_abs_all :: proc(e: ^Engine, s: string, out: ^[dynamic]Abs_Glyph) -> Error {
	start, pos, previous := 0, 0, -1
	for pos < len(s) {
		r, size := utf8.decode_rune_in_string(s[pos:])
		next: rune
		if pos + size < len(s) {
			next, _ = utf8.decode_rune_in_string(s[pos + size:])
		}
		font := choose_font(e, r, next, previous)
		if previous >= 0 && font != previous {
			if err := shape_run_abs(e, s, start, pos, previous, out); err != nil {
				return err
			}
			start = pos
		}
		previous = font
		pos += size
	}
	if previous >= 0 {
		return shape_run_abs(e, s, start, pos, previous, out)
	}
	return nil
}

@(private, require_results)
shape_run_abs :: proc(
	e: ^Engine,
	line: string,
	start, end, font_index: int,
	out: ^[dynamic]Abs_Glyph,
) -> Error {
	if !open_font(e, font_index) {
		return Text_Error.Face_Failed
	}
	font := &e.fonts[font_index]
	sub := line[start:end]
	e.hb.hb_buffer_clear_contents(e.buffer)
	e.hb.hb_buffer_add_utf8(e.buffer, raw_data(sub), i32(len(sub)), 0, i32(len(sub)))
	e.hb.hb_buffer_guess_segment_properties(e.buffer)
	e.hb.hb_shape(font.hb, e.buffer, nil, 0)
	count: u32
	infos := e.hb.hb_buffer_get_glyph_infos(e.buffer, &count)
	positions := e.hb.hb_buffer_get_glyph_positions(e.buffer, &count)
	if count > 0 && (infos == nil || positions == nil) {
		return Text_Error.Shape_Failed
	}
	for i in 0 ..< int(count) {
		adv := positions[i].x_advance
		if font.color && font.strike_px > 0 {
			adv = i32(i64(adv) * i64(e.px) / i64(font.strike_px))
		}
		append(out, Abs_Glyph{font = font_index, cluster = start + int(infos[i].cluster), advance = adv}) or_return
	}
	return nil
}
