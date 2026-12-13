#+build linux
package text

import "base:runtime"

import "core:unicode/utf8"

// shape_paragraph_styled is the Linux backend for
// layout_paragraph_styled. With a nil span list it is the plain
// backend (uniform default style); otherwise it resolves each
// grapheme cluster's style, shapes itemized runs at their span
// pixel size and weight, and reports per-cluster styles and
// metrics alongside clusters/advances. Returned slices are
// allocated with allocator; the caller deletes them with the
// same allocator. styles/cluster_metrics are nil unless spans
// was given.
@(private, require_results)
shape_paragraph_styled :: proc(
	e: ^Engine,
	text: string,
	spans: []Styled_Span,
	allocator := context.temp_allocator,
) -> (clusters: []Cluster, advances: []i32, pm: Paragraph_Metrics, styles: []Text_Style, cluster_metrics: []Paragraph_Metrics, err: Error) {
	return shape_paragraph_impl(e, text, spans, allocator)
}

// face_metrics reads one slot's metrics at a style's size and
// weight, returning zeroes when the face cannot be prepared.
@(private)
face_metrics :: proc(e: ^Engine, slot: int, style: Text_Style) -> Paragraph_Metrics {
	m: Paragraph_Metrics
	if slot < 0 || slot >= len(e.fonts) {
		return m
	}
	if !ensure_font_px(e, slot, int(style.size_px)) || !ensure_var_weight(e, slot, style.weight) {
		return m
	}
	face := e.fonts[slot].face
	if face == nil || face.size == nil {
		return m
	}
	fm := face.size.metrics
	m.ascent = i32((fm.ascender + 63) >> 6)
	m.descent = i32((-fm.descender + 63) >> 6)
	m.line_height = i32((fm.height + 63) >> 6)
	return m
}

// sanitized_copy returns a temp copy of text with control bytes
// (except newline/carriage-return/tab) blanked to spaces, the
// same byte length and offsets. The caller deletes the buffer.
@(private, require_results)
sanitized_copy :: proc(text: string) -> (string, []u8, Error) {
	s, merr := make([]u8, len(text), context.temp_allocator)
	if merr != nil {
		return "", nil, merr
	}
	copy(s, transmute([]u8)text)
	for &b in s {
		if (b < 0x20 && b != '\n' && b != '\r' && b != '\t') || b == 0x7f {
			b = ' '
		}
	}
	return string(s), s, nil
}

// alloc_shaping_arrays allocates clusters/advances (and, when
// styled, styles/metrics) with allocator, freeing partial work
// on failure.
@(private, require_results)
alloc_shaping_arrays :: proc(allocator: runtime.Allocator, n: int, styled: bool) -> (cl: []Cluster, ad: []i32, st: []Text_Style, cm: []Paragraph_Metrics, err: Error) {
	cl = make([]Cluster, n, allocator) or_return
	ad2, ad_err := make([]i32, n, allocator)
	if ad_err != nil {
		delete(cl, allocator)
		return nil, nil, nil, nil, ad_err
	}
	ad = ad2
	if !styled {
		return cl, ad, nil, nil, nil
	}
	st2, st_err := make([]Text_Style, n, allocator)
	if st_err != nil {
		delete(cl, allocator)
		delete(ad, allocator)
		return nil, nil, nil, nil, st_err
	}
	st = st2
	cm2, cm_err := make([]Paragraph_Metrics, n, allocator)
	if cm_err != nil {
		delete(cl, allocator)
		delete(ad, allocator)
		delete(st, allocator)
		return nil, nil, nil, nil, cm_err
	}
	cm = cm2
	return cl, ad, st, cm, nil
}

// fill_grapheme_clusters writes grapheme spans (and resolved
// styles when styles is given) onto clusters.
@(private)
fill_grapheme_clusters :: proc(ss: string, clusters: []Cluster, styles: []Text_Style, spans: []Styled_Span, engine_px: i32) {
	it := utf8.decode_grapheme_iterator_make(ss)
	idx := 0
	for seg, g in utf8.decode_grapheme_iterate(&it) {
		if idx >= len(clusters) {
			break
		}
		clusters[idx] = Cluster {
			start = g.byte_index,
			end = g.byte_index + len(seg),
		}
		if styles != nil {
			styles[idx] = resolved_style(style_at_offset(spans, g.byte_index), engine_px)
		}
		idx += 1
	}
}

// apply_glyph_advances sums shaped glyph advances per cluster
// (device pixels, hard breaks zero) and stamps each cluster's
// chosen slot as its font id.
@(private, require_results)
apply_glyph_advances :: proc(text: string, clusters: []Cluster, advances: []i32, slots: []int, glyphs: []Abs_Glyph) -> Error {
	raw := make([]i32, len(clusters), context.temp_allocator) or_return
	defer delete(raw, context.temp_allocator)
	for g in glyphs {
		ci := cluster_index_at(clusters, g.cluster)
		if ci >= 0 {
			raw[ci] += g.advance
		}
	}
	for i in 0 ..< len(clusters) {
		if cluster_is_hard_break(text, clusters[i]) {
			advances[i] = 0
		} else {
			advances[i] = (raw[i] + 32) >> 6
		}
		if slots[i] >= 0 {
			clusters[i].font = Font_Id(slots[i])
		}
	}
	return nil
}

// compute_cluster_metrics fills per-cluster metrics at each
// cluster's own size/weight; consecutive clusters sharing
// slot+size+weight reuse one read. Hard breaks take pm.
@(private)
compute_cluster_metrics :: proc(e: ^Engine, text: string, clusters: []Cluster, slots: []int, styles: []Text_Style, cm: []Paragraph_Metrics, pm: Paragraph_Metrics) {
	last_slot := -1
	last_size: i32 = -1
	last_weight: i16 = -1
	last_m := pm
	for i in 0 ..< len(clusters) {
		if cluster_is_hard_break(text, clusters[i]) {
			cm[i] = pm
			continue
		}
		style := styles[i]
		if slots[i] != last_slot || style.size_px != last_size || style.weight != last_weight {
			last_m = face_metrics(e, slots[i], style)
			last_slot = slots[i]
			last_size = style.size_px
			last_weight = style.weight
		}
		cm[i] = last_m
	}
}

// restore_engine_faces returns the shared faces to the engine
// pixel size and each slot's home weight, so the one-line
// measure/draw path sees its expected state after shaping.
@(private)
restore_engine_faces :: proc(e: ^Engine) {
	for &font, i in e.fonts {
		if !font.opened {
			continue
		}
		if !font.color {
			_ = ensure_font_px(e, i, int(e.px))
		}
		_ = ensure_var_weight(e, i, font_home_weight(font))
	}
}

// shape_paragraph_impl is the shared implementation behind
// shape_paragraph (plain) and shape_paragraph_styled. It
// resolves bidi levels and scripts with the portable resolver,
// itemizes grapheme clusters by (effective script, direction,
// font, style), shapes each run with HarfBuzz at the run's
// pixel size/weight, and reports grapheme clusters tiling the
// text with per-cluster advances (and, when styled, per-cluster
// resolved styles and metrics). Hard-break runes are their own
// grapheme cluster (CR LF pairs stay together) at zero advance.
@(private, require_results)
shape_paragraph_impl :: proc(
	e: ^Engine,
	text: string,
	spans: []Styled_Span,
	allocator := context.temp_allocator,
) -> (clusters: []Cluster, advances: []i32, pm: Paragraph_Metrics, styles: []Text_Style, cluster_metrics: []Paragraph_Metrics, err: Error) {
	if !e.loaded {
		return nil, nil, {}, nil, nil, Text_Error.Shape_Failed
	}
	styled := spans != nil
	a, d, h := metrics(e)
	pm = {ascent = a, descent = d, line_height = h}
	ellipsis, eerr := shape_borrowed(e, "\u2026")
	if eerr != nil {
		return nil, nil, {}, nil, nil, eerr
	}
	ell_raw: i32
	for g in ellipsis {
		ell_raw += g.advance
	}
	pm.ellipsis_w = (ell_raw + 32) >> 6
	if !styled {
		if cl, ad, cpm, hit := para_shape_cache_get(e, text, allocator); hit {
			return cl, ad, cpm, nil, nil, nil
		}
	}
	if len(text) == 0 {
		if styled {
			ec := make([]Cluster, 0, allocator) or_return
			return ec, nil, pm, nil, nil, nil
		}
		return nil, nil, pm, nil, nil, nil
	}
	ss, sbuf, serr := sanitized_copy(text)
	if serr != nil {
		return nil, nil, {}, nil, nil, serr
	}
	defer delete(sbuf, context.temp_allocator)
	graphemes, _, _ := utf8.grapheme_count(ss)
	cl, ad, st, cm, aerr := alloc_shaping_arrays(allocator, graphemes, styled)
	if aerr != nil {
		return nil, nil, {}, nil, nil, aerr
	}
	clusters, advances, styles, cluster_metrics = cl, ad, st, cm
	fill_grapheme_clusters(ss, clusters, st, spans, e.px)
	eff_scripts, cluster_levels, ierr := setup_itemization(text, ss, clusters)
	if ierr != nil {
		delete(cl, allocator)
		delete(ad, allocator)
		delete(st, allocator)
		delete(cm, allocator)
		return nil, nil, {}, nil, nil, ierr
	}
	defer delete(eff_scripts, context.temp_allocator)
	defer delete(cluster_levels, context.temp_allocator)
	slots, slots_err := make([]int, graphemes, context.temp_allocator)
	if slots_err != nil {
		delete(cl, allocator)
		delete(ad, allocator)
		delete(st, allocator)
		delete(cm, allocator)
		return nil, nil, {}, nil, nil, slots_err
	}
	defer delete(slots, context.temp_allocator)
	glyphs := make([dynamic]Abs_Glyph, context.temp_allocator)
	defer delete(glyphs)
	if gerr := shape_itemized(e, ss, clusters, eff_scripts, cluster_levels, st, slots, &glyphs); gerr != nil {
		delete(cl, allocator)
		delete(ad, allocator)
		delete(st, allocator)
		delete(cm, allocator)
		return nil, nil, {}, nil, nil, gerr
	}
	if aerr2 := apply_glyph_advances(text, clusters, advances, slots, glyphs[:]); aerr2 != nil {
		delete(cl, allocator)
		delete(ad, allocator)
		delete(st, allocator)
		delete(cm, allocator)
		return nil, nil, {}, nil, nil, aerr2
	}
	if styled {
		compute_cluster_metrics(e, text, clusters, slots, st, cm, pm)
	}
	if !styled {
		para_shape_cache_put(e, text, clusters, advances, pm)
	}
	restore_engine_faces(e)
	return clusters, advances, pm, styles, cluster_metrics, nil
}
