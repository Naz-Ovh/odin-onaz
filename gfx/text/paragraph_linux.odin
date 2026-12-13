#+build linux
package text

import "core:unicode"
import "core:unicode/utf8"

// hb_direction_t values used by hb_buffer_set_direction.
HB_DIRECTION_LTR :: u32(4)
HB_DIRECTION_RTL :: u32(5)

// shape_paragraph is the Linux backend for layout_paragraph. It
// resolves bidi levels and scripts with the portable resolver,
// itemizes grapheme clusters by (effective script, direction,
// font), shapes each itemized run with HarfBuzz with explicit
// segment script/direction (hb_buffer_guess_segment_properties
// only where no script applies, e.g. emoji clusters), and reports
// grapheme clusters tiling the text with per-cluster advances.
// Hard-break runes are their own grapheme cluster (CR LF pairs
// stay together) with zero advance. Returned slices are allocated
// with allocator; the caller deletes them with the same allocator.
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
	ss := string(s)
	graphemes, _, _ := utf8.grapheme_count(ss)
	cl := make([]Cluster, graphemes, allocator) or_return
	ad, ad_err := make([]i32, graphemes, allocator)
	if ad_err != nil {
		delete(cl, allocator)
		return nil, nil, {}, ad_err
	}
	clusters, advances = cl, ad
	it := utf8.decode_grapheme_iterator_make(ss)
	idx := 0
	for seg, g in utf8.decode_grapheme_iterate(&it) {
		if idx >= graphemes {
			break
		}
		clusters[idx] = Cluster {
			start = g.byte_index,
			end = g.byte_index + len(seg),
		}
		idx += 1
	}
	// Bidi + script itemization over the sanitized text (same rune
	// count and byte offsets as the original). Temp slices.
	eff_scripts, cluster_levels, ierr := setup_itemization(text, ss, clusters)
	if ierr != nil {
		delete(cl, allocator)
		delete(ad, allocator)
		return nil, nil, {}, ierr
	}
	defer delete(eff_scripts, context.temp_allocator)
	defer delete(cluster_levels, context.temp_allocator)
	glyphs := make([dynamic]Abs_Glyph, context.temp_allocator)
	defer delete(glyphs)
	if gerr := shape_itemized(e, ss, clusters, eff_scripts, cluster_levels, &glyphs); gerr != nil {
		delete(cl, allocator)
		delete(ad, allocator)
		return nil, nil, {}, gerr
	}
	raw := make([]i32, graphemes, context.temp_allocator) or_return
	defer delete(raw, context.temp_allocator)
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

// setup_itemization resolves bidi levels and effective scripts
// for clusters, writing script/bidi_level onto them. Returned
// slices are temp-allocator scratch the caller deletes.
@(private, require_results)
setup_itemization :: proc(text, ss: string, clusters: []Cluster) -> ([]Text_Script, []u8, Error) {
	n_runes := utf8.rune_count_in_string(ss)
	rune_levels, rl_err := make([]u8, n_runes, context.temp_allocator)
	if rl_err != nil {
		return nil, nil, rl_err
	}
	defer delete(rune_levels, context.temp_allocator)
	rune_para, rp_err := make([]u8, n_runes, context.temp_allocator)
	if rp_err != nil {
		return nil, nil, rp_err
	}
	defer delete(rune_para, context.temp_allocator)
	if _, rerr := resolve_bidi_into(ss, .Auto, rune_levels, rune_para); rerr != nil {
		return nil, nil, rerr
	}
	cluster_levels, cl_err := make([]u8, len(clusters), context.temp_allocator)
	if cl_err != nil {
		return nil, nil, cl_err
	}
	cluster_para, cp_err := make([]u8, len(clusters), context.temp_allocator)
	if cp_err != nil {
		delete(cluster_levels, context.temp_allocator)
		return nil, nil, cp_err
	}
	defer delete(cluster_para, context.temp_allocator)
	cluster_bidi_from_runes(text, clusters, rune_levels, rune_para, cluster_levels, cluster_para)
	for i in 0 ..< len(clusters) {
		clusters[i].bidi_level = cluster_levels[i]
	}
	eff_scripts, es_err := make([]Text_Script, len(clusters), context.temp_allocator)
	if es_err != nil {
		delete(cluster_levels, context.temp_allocator)
		return nil, nil, es_err
	}
	compute_cluster_scripts(ss, clusters, eff_scripts)
	for i in 0 ..< len(clusters) {
		clusters[i].script = Script_Id(u32(eff_scripts[i]))
	}
	return eff_scripts, cluster_levels, nil
}

// compute_cluster_scripts fills eff_scripts per cluster: the first
// non-common script in the cluster, with Common/Inherited
// clusters inheriting the previous script (leading ones the next).
// Emoji clusters keep Unknown so shaping falls back to guessing.
@(private)
compute_cluster_scripts :: proc(ss: string, clusters: []Cluster, eff_scripts: []Text_Script) {
	emoji, em_err := make([]bool, len(clusters), context.temp_allocator)
	if em_err != nil {
		return
	}
	defer delete(emoji, context.temp_allocator)
	for c, ci in clusters {
		raw: Text_Script = .Unknown
		first := true
		for pos := c.start; pos < c.end; {
			r, size := utf8.decode_rune_in_string(ss[pos:])
			if first && unicode.is_emoji_extended_pictographic(r) {
				emoji[ci] = true
			}
			first = false
			if raw == .Unknown {
				raw = script_of(r)
			}
			if is_common_script(raw) && !is_common_script(script_of(r)) {
				raw = script_of(r)
			}
			pos += size
		}
		if emoji[ci] {
			raw = .Unknown
		}
		eff_scripts[ci] = raw
	}
	prev: Text_Script = .Unknown
	for ci in 0 ..< len(clusters) {
		raw := eff_scripts[ci]
		if (raw == .Common || raw == .Inherited) && prev != .Unknown {
			eff_scripts[ci] = prev
		} else if raw != .Common && raw != .Inherited && raw != .Unknown {
			prev = raw
		}
	}
	next: Text_Script = .Unknown
	for ci := len(clusters) - 1; ci >= 0; ci -= 1 {
		raw := eff_scripts[ci]
		if raw == .Common || raw == .Inherited || raw == .Unknown {
			if next != .Unknown && !emoji[ci] && raw != .Unknown {
				eff_scripts[ci] = next
			}
		} else {
			next = raw
		}
	}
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

// shape_itemized shapes s cluster-by-cluster runs sharing one
// (effective script, direction parity, font) triple. Boundaries
// fall only between clusters, so shaping clusters never split.
@(private, require_results)
shape_itemized :: proc(
	e: ^Engine,
	s: string,
	clusters: []Cluster,
	scripts: []Text_Script,
	levels: []u8,
	out: ^[dynamic]Abs_Glyph,
) -> Error {
	start := 0
	seg_font := -1
	seg_script: Text_Script
	seg_rtl := false
	previous := -1
	for c, ci in clusters {
		first_r, _ := utf8.decode_rune_in_string(s[c.start:c.end])
		next_r: rune
		if ci + 1 < len(clusters) {
			next_r, _ = utf8.decode_rune_in_string(s[clusters[ci + 1].start:clusters[ci + 1].end])
		}
		font := choose_font(e, first_r, next_r, previous)
		rtl := levels[ci] % 2 == 1
		if seg_font >= 0 && (font != seg_font || rtl != seg_rtl || scripts[ci] != seg_script) {
			if err := shape_run_abs(e, s, start, c.start, seg_font, seg_script, seg_rtl, out); err != nil {
				return err
			}
			start = c.start
			seg_font = font
			seg_script = scripts[ci]
			seg_rtl = rtl
		}
		if seg_font < 0 {
			seg_font = font
			seg_script = scripts[ci]
			seg_rtl = rtl
			start = c.start
		}
		previous = font
	}
	if seg_font >= 0 {
		return shape_run_abs(e, s, start, len(s), seg_font, seg_script, seg_rtl, out)
	}
	return nil
}

// shape_run_abs shapes one itemized run. The substring pointer is
// passed to HarfBuzz at item offset 0 so glyph clusters are
// run-relative and adding the run start is unambiguous. Script and
// direction are set explicitly when the itemizer resolved a
// script; otherwise segment properties are guessed as before.
@(private, require_results)
shape_run_abs :: proc(
	e: ^Engine,
	line: string,
	start, end, font_index: int,
	script: Text_Script,
	rtl: bool,
	out: ^[dynamic]Abs_Glyph,
) -> Error {
	if !open_font(e, font_index) {
		return Text_Error.Face_Failed
	}
	font := &e.fonts[font_index]
	sub := line[start:end]
	e.hb.hb_buffer_clear_contents(e.buffer)
	e.hb.hb_buffer_add_utf8(e.buffer, raw_data(sub), i32(len(sub)), 0, i32(len(sub)))
	if script != .Unknown && e.hb.hb_buffer_set_script != nil && e.hb.hb_buffer_set_direction != nil {
		e.hb.hb_buffer_set_script(e.buffer, script_tag(script))
		e.hb.hb_buffer_set_direction(e.buffer, HB_DIRECTION_RTL if rtl else HB_DIRECTION_LTR)
	} else {
		e.hb.hb_buffer_guess_segment_properties(e.buffer)
	}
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
