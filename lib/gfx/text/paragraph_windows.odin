#+build windows
// Paragraph shaping on DirectWrite, mirroring
// paragraph_linux.odin: the portable itemizer resolves
// bidi levels and effective scripts, clusters sharing
// (script, direction parity, font, style) shape as one
// DirectWrite run through IDWriteTextAnalyzer
// GetGlyphs/GetGlyphPlacements at the run em size, and
// glyph advances are summed back per grapheme cluster.
// Hard-break runes stay their own cluster at zero
// advance (handled by the styled impl file).
package text

import "core:unicode"
import "core:unicode/utf8"

// Abs_Glyph is a shaped glyph with its absolute byte
// cluster offset. advance/x/y offsets are 26.6-style
// fixed point at the run pixel size (x_offset already
// flipped into visual coordinates for RTL runs).
Abs_Glyph :: struct {
	font:    int,
	cluster: int,
	id:      u16,
	advance: i32,
	x_offset: i32,
	y_offset: i32,
}

// dw_shape_run shapes line[start:end] at one slot with
// explicit script/direction and appends Abs_Glyphs with
// absolute byte cluster offsets (start + run-local). It
// converts the run to UTF-16 once, shapes with
// GetGlyphs (retrying with a larger buffer when DW
// reports more glyphs than fit), then places with
// GetGlyphPlacements at em size = size_px DIPs.
@(private, require_results)
dw_shape_run :: proc(
	e: ^Engine,
	line: string,
	start, end, slot: int,
	script: Text_Script,
	rtl: bool,
	size_px: i32,
	weight: i16,
	out: ^[dynamic]Abs_Glyph,
) -> Error {
	_ = weight // the slot face already encodes the weight
	if slot < 0 || slot >= len(e.fonts) {
		return Text_Error.Face_Failed
	}
	face := e.fonts[slot].face
	if face == nil {
		return Text_Error.Face_Failed
	}
	if err := dw_ensure_analyzer(e); err != nil {
		return err
	}
	px := size_px if size_px > 0 else e.px
	if px <= 0 {
		return Text_Error.Face_Failed
	}
	sub := line[start:end]
	if len(sub) == 0 {
		return nil
	}
	units, byte_of_unit, conv_err := dw_utf8_to_utf16_map(sub, context.temp_allocator)
	if conv_err != nil {
		return conv_err
	}
	defer delete(units, context.temp_allocator)
	defer delete(byte_of_unit, context.temp_allocator)
	n16 := len(units)
	if n16 == 0 {
		return nil
	}
	analysis := Dw_Script_Analysis{script = dw_script_code(script), shapes = DW_SCRIPT_SHAPES_DEFAULT}
	max_glyphs := n16*2 + 16
	glyph_indices: []u16
	cluster_map: []u16
	text_props: []u16
	glyph_props: []u16
	actual: u32
	// GetGlyphs retry loop: grow the glyph buffers when
	// DW says the run expands past our first estimate.
	for attempt := 0; attempt < 4; attempt += 1 {
		gi, gi_err := make([]u16, max_glyphs, context.temp_allocator)
		if gi_err != nil {
			return gi_err
		}
		cm, cm_err := make([]u16, n16, context.temp_allocator)
		if cm_err != nil {
			delete(gi, context.temp_allocator)
			return cm_err
		}
		tp, tp_err := make([]u16, n16, context.temp_allocator)
		if tp_err != nil {
			delete(gi, context.temp_allocator)
			delete(cm, context.temp_allocator)
			return tp_err
		}
		gp, gp_err := make([]u16, max_glyphs, context.temp_allocator)
		if gp_err != nil {
			delete(gi, context.temp_allocator)
			delete(cm, context.temp_allocator)
			delete(tp, context.temp_allocator)
			return gp_err
		}
		glyph_indices, cluster_map, text_props, glyph_props = gi, cm, tp, gp
		actual = 0
		ghr := e.analyzer.vtbl.get_glyphs(
			e.analyzer, raw_data(units), u32(n16), face, dw_bool(false), dw_bool(rtl),
			&analysis, nil, nil, nil, nil, 0, u32(max_glyphs),
			raw_data(cluster_map), raw_data(text_props), raw_data(glyph_indices), raw_data(glyph_props), &actual,
		)
		if dw_hr_ok(ghr) {
			break
		}
		delete(gi, context.temp_allocator)
		delete(cm, context.temp_allocator)
		delete(tp, context.temp_allocator)
		delete(gp, context.temp_allocator)
		glyph_indices, cluster_map, text_props, glyph_props = nil, nil, nil, nil
		// Grow only when DW names a sane larger count.
		if actual <= u32(max_glyphs) || i64(actual) > i64(max_glyphs) * 4 + 1024 || attempt == 3 {
			return Text_Error.Shape_Failed
		}
		max_glyphs = int(actual)
	}
	if glyph_indices == nil {
		return Text_Error.Shape_Failed
	}
	defer delete(glyph_indices, context.temp_allocator)
	defer delete(cluster_map, context.temp_allocator)
	defer delete(text_props, context.temp_allocator)
	defer delete(glyph_props, context.temp_allocator)
	glyph_count := int(actual)
	if glyph_count < 0 || glyph_count > max_glyphs {
		return Text_Error.Shape_Failed
	}
	if glyph_count == 0 {
		return nil
	}
	advances, adv_err := make([]f32, glyph_count, context.temp_allocator)
	if adv_err != nil {
		return adv_err
	}
	defer delete(advances, context.temp_allocator)
	offsets, off_err := make([]Dw_Glyph_Offset, glyph_count, context.temp_allocator)
	if off_err != nil {
		return off_err
	}
	defer delete(offsets, context.temp_allocator)
	phr := e.analyzer.vtbl.get_glyph_placements(
		e.analyzer, raw_data(units), raw_data(cluster_map), raw_data(text_props), u32(n16),
		raw_data(glyph_indices), raw_data(glyph_props), u32(glyph_count), face, f32(px),
		dw_bool(false), dw_bool(rtl), &analysis, nil, nil, nil, 0,
		raw_data(advances), raw_data(offsets),
	)
	if !dw_hr_ok(phr) {
		return Text_Error.Shape_Failed
	}
	// Invert cluster_map (text unit -> glyph) to the
	// first text unit of each glyph; glyphs DW inserted
	// without a text anchor keep the previous glyph's
	// unit so their advance lands in the same cluster.
	glyph_text, gt_err := make([]i32, glyph_count, context.temp_allocator)
	if gt_err != nil {
		return gt_err
	}
	defer delete(glyph_text, context.temp_allocator)
	for i in 0 ..< glyph_count {
		glyph_text[i] = -1
	}
	for t in 0 ..< n16 {
		gi := int(cluster_map[t])
		if gi >= 0 && gi < glyph_count && glyph_text[gi] < 0 {
			glyph_text[gi] = i32(t)
		}
	}
	last_text: i32 = 0
	for i in 0 ..< glyph_count {
		if glyph_text[i] >= 0 {
			last_text = glyph_text[i]
		}
		byte_off := i32(0)
		if int(last_text) < len(byte_of_unit) {
			byte_off = byte_of_unit[int(last_text)]
		}
		adv := dw_round_fixed(advances[i])
		if adv < 0 {
			adv = 0
		}
		x_off := dw_round_fixed(offsets[i].advance_offset)
		if rtl {
			// DW advance offsets are in inline
			// direction; our pen moves visually.
			x_off = -x_off
		}
		y_off := dw_round_fixed(offsets[i].ascender_offset)
		append(out, Abs_Glyph{font = slot, cluster = start + int(byte_off), id = glyph_indices[i], advance = adv, x_offset = x_off, y_offset = y_off}) or_return
	}
	return nil
}

// shape_paragraph is the Windows backend for
// layout_paragraph. The implementation (shared with the
// styled entry point) lives in
// paragraph_styled_windows.odin.
@(private, require_results)
shape_paragraph :: proc(
	e: ^Engine,
	text: string,
	allocator := context.temp_allocator,
) -> (clusters: []Cluster, advances: []i32, pm: Paragraph_Metrics, err: Error) {
	c2, a2, m2, _, _, serr := shape_paragraph_impl(e, text, nil, allocator)
	return c2, a2, m2, serr
}

// setup_itemization resolves bidi levels and effective
// scripts for clusters, writing script/bidi_level onto
// them (same portable logic as the Linux backend).
// Returned slices are temp-allocator scratch.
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

// compute_cluster_scripts fills eff_scripts per cluster:
// first non-common script, Common/Inherited inheriting a
// neighbour, emoji clusters left Unknown (mirrors Linux).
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
			if size <= 0 {
				size = 1
			}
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

// cluster_index_at finds the cluster containing byte
// offset off, or -1 when outside every cluster.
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

// shape_itemized shapes cluster runs sharing one
// (effective script, direction parity, font, style)
// triple. Boundaries fall only between clusters.
@(private, require_results)
shape_itemized :: proc(
	e: ^Engine,
	s: string,
	clusters: []Cluster,
	scripts: []Text_Script,
	levels: []u8,
	styles: []Text_Style,
	slots: []int,
	out: ^[dynamic]Abs_Glyph,
) -> Error {
	start := 0
	seg_font := -1
	seg_script: Text_Script
	seg_rtl := false
	seg_style: Text_Style
	previous := -1
	for c, ci in clusters {
		first_r, _ := utf8.decode_rune_in_string(s[c.start:c.end])
		next_r: rune
		if ci + 1 < len(clusters) {
			next_r, _ = utf8.decode_rune_in_string(s[clusters[ci + 1].start:clusters[ci + 1].end])
		}
		st: Text_Style
		font := choose_font(e, first_r, next_r, previous)
		if styles != nil {
			st = styles[ci]
			font = choose_font_styled(e, first_r, next_r, previous, st)
		}
		if font < 0 {
			return Text_Error.Face_Failed
		}
		if slots != nil {
			slots[ci] = font
		}
		rtl := levels[ci] % 2 == 1
		style_split := styles != nil && !styles_equal(st, seg_style)
		if seg_font >= 0 && (font != seg_font || rtl != seg_rtl || scripts[ci] != seg_script || style_split) {
			if err := dw_shape_run(e, s, start, c.start, seg_font, seg_script, seg_rtl, seg_style.size_px, seg_style.weight, out); err != nil {
				return err
			}
			start = c.start
			seg_font = font
			seg_script = scripts[ci]
			seg_rtl = rtl
			seg_style = st
		}
		if seg_font < 0 {
			seg_font = font
			seg_script = scripts[ci]
			seg_rtl = rtl
			seg_style = st
			start = c.start
		}
		previous = font
	}
	if seg_font >= 0 {
		return dw_shape_run(e, s, start, len(s), seg_font, seg_script, seg_rtl, seg_style.size_px, seg_style.weight, out)
	}
	return nil
}
