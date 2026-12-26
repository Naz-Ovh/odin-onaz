package text

import "core:unicode"
import "core:unicode/utf8"

// Paragraph shaping on CoreText, mirroring
// paragraph_windows.odin: the portable itemizer resolves
// bidi levels and effective scripts, clusters sharing
// (script, direction parity, font, style) shape as one
// CTLine, and glyph advances are summed back per grapheme
// cluster. Hard-break runes stay their own cluster at zero
// advance (handled by the styled impl file).

// Abs_Glyph is a shaped glyph with its absolute byte
// cluster offset. advance/x/y offsets are 26.6-style fixed
// point at the run pixel size.
Abs_Glyph :: struct {
	font:     int,
	cluster:  int,
	id:       u16,
	advance:  i32,
	x_offset: i32,
	y_offset: i32,
}

// ct_shape_run shapes line[start:end] at one slot and
// appends Abs_Glyphs with absolute byte cluster offsets.
@(private, require_results)
ct_shape_run :: proc(
	e: ^Engine,
	line: string,
	start, end, slot: int,
	script: Text_Script,
	rtl: bool,
	size_px: i32,
	weight: i16,
	out: ^[dynamic]Abs_Glyph,
) -> Error {
	_ = script // CoreText shapes scripts itself; the
	// portable itemizer already segmented by script.
	_ = weight // the slot face encodes its weight.
	tmp := make([dynamic]Shaped_Glyph, context.temp_allocator)
	defer delete(tmp)
	if err := ct_shape_text(e, line[start:end], slot, size_px, rtl, &tmp, start); err != nil {
		return err
	}
	for g in tmp {
		append(out, Abs_Glyph{
			font = int(g.font),
			cluster = int(g.cluster),
			id = u16(g.id),
			advance = g.advance,
			x_offset = g.x_offset,
			y_offset = g.y_offset,
		}) or_return
	}
	return nil
}

// shape_paragraph is the CoreText backend for
// layout_paragraph. The implementation (shared with the
// styled entry point) lives in
// paragraph_styled_darwin.odin.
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
// them (same portable logic as the other backends).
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
// neighbour, emoji clusters left Unknown (mirrors the
// other backends).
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
		if ci+1 < len(clusters) {
			next_r, _ = utf8.decode_rune_in_string(s[clusters[ci+1].start:clusters[ci+1].end])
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
		rtl := levels[ci]%2 == 1
		style_split := styles != nil && !styles_equal(st, seg_style)
		if seg_font >= 0 && (font != seg_font || rtl != seg_rtl || scripts[ci] != seg_script || style_split) {
			if err := ct_shape_run(e, s, start, c.start, seg_font, seg_script, seg_rtl, seg_style.size_px, seg_style.weight, out); err != nil {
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
		return ct_shape_run(e, s, start, len(s), seg_font, seg_script, seg_rtl, seg_style.size_px, seg_style.weight, out)
	}
	return nil
}
