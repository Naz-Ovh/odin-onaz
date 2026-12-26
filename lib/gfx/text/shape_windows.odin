#+build windows
// One-line shaping/drawing and glyph rasterization on
// DirectWrite, mirroring shape_linux.odin: advances and
// offsets are kept in 26.6-style fixed point at the run
// pixel size, the glyph cache is bounded by
// GLYPH_CACHE_MAX, and grayscale coverage comes from
// IDWriteGlyphRunAnalysis with the OUTLINE rendering
// mode (ClearType off, ALIASED_1x1 texture) through
// canvas.blend_mask. Color glyphs go through
// raster_color_windows.odin and fall back to monochrome
// there when a font has bitmap strikes instead of COLR.
package text

import "onaz:gfx/canvas"

import win "core:sys/windows"
import "core:slice"
import "core:unicode/utf8"

// GLYPH_CACHE_MAX bounds cached glyphs; the whole cache flushes at the cap.
GLYPH_CACHE_MAX :: 4096

// Glyph_Key identifies a rasterized glyph by font and pixel size.
Glyph_Key :: struct {
	font:   int,
	id:     u32,
	px:     i32,
	weight: i16,
}
// Glyph describes pixels stored in the engine's flat buffers.
Glyph :: struct {
	left, top, w, h: i32,
	color:           bool,
	offset:          int,
}
// Shaped_Glyph records a glyph and its run position.
// advance/x/y offsets are 26.6-style fixed point.
Shaped_Glyph :: struct {
	font:                        i32,
	id, cluster:                 u32,
	advance, x_offset, y_offset: i32,
}

// dw_glyph_advance_dip returns a glyph's design advance
// scaled to px DIPs (0 when the face cannot answer).
@(private)
dw_glyph_advance_dip :: proc(face: ^Dw_Font_Face, id: u16, px: i32) -> f32 {
	m: Dw_Glyph_Metrics
	gid := id
	hr := face.vtbl.get_design_glyph_metrics(face, &gid, 1, &m, dw_bool(false))
	if !dw_hr_ok(hr) {
		return 0
	}
	fm: Dw_Font_Metrics
	face.vtbl.get_metrics(face, &fm)
	if fm.design_units_per_em == 0 {
		return 0
	}
	return f32(m.advance_width) * f32(px) / f32(fm.design_units_per_em)
}

// dw_analysis_for_run creates a grayscale glyph analysis
// for a run (OUTLINE mode: outline coverage, no ClearType
// pixel geometry) and returns it (caller releases).
@(private, require_results)
dw_analysis_for_run :: proc(e: ^Engine, run: ^Dw_Glyph_Run) -> (^Dw_Glyph_Run_Analysis, Error) {
	analysis: ^Dw_Glyph_Run_Analysis
	hr := e.factory.vtbl.create_glyph_run_analysis(
		e.factory, run, 1.0, nil, DW_RENDERING_MODE_OUTLINE, DW_MEASURING_MODE_NATURAL, 0, 0, &analysis,
	)
	if !dw_hr_ok(hr) || analysis == nil {
		return nil, Text_Error.Face_Failed
	}
	return analysis, nil
}

// dw_rasterize_mono rasterizes one glyph at px into the
// engine gray buffer and fills g (left/top relative to
// the baseline origin; top is positive up).
@(private, require_results)
dw_rasterize_mono :: proc(e: ^Engine, face: ^Dw_Font_Face, id: u16, px: i32, g: ^Glyph) -> Error {
	indices := [1]u16{id}
	adv := dw_glyph_advance_dip(face, id, px)
	advances := [1]f32{adv}
	run := Dw_Glyph_Run {
		font_face = face, font_em_size = f32(px), glyph_count = 1,
		glyph_indices = raw_data(indices[:]), glyph_advances = raw_data(advances[:]),
		glyph_offsets = nil, is_sideways = dw_bool(false), bidi_level = 0,
	}
	analysis, aerr := dw_analysis_for_run(e, &run)
	if aerr != nil {
		return aerr
	}
	defer dw_release(analysis)
	rect: win.RECT
	if !dw_hr_ok(analysis.vtbl.get_alpha_texture_bounds(analysis, DW_TEXTURE_ALIASED_1X1, &rect)) {
		return Text_Error.Face_Failed
	}
	w := i64(rect.right) - i64(rect.left)
	h := i64(rect.bottom) - i64(rect.top)
	g.left = i32(rect.left)
	g.top = i32(-i64(rect.top))
	if w <= 0 || h <= 0 {
		g.w, g.h = 0, 0
		return nil
	}
	if w > 1024 || h > 1024 || w * h > 4194304 {
		return Text_Error.Face_Failed
	}
	n := int(w) * int(h)
	// Grow the gray buffer with zeroes, then fill in place.
	start := len(e.gray)
	for i := 0; i < n; i += 1 {
		append(&e.gray, 0) or_return
	}
	buf := e.gray[start:][:n]
	hr := analysis.vtbl.create_alpha_texture(analysis, DW_TEXTURE_ALIASED_1X1, &rect, raw_data(buf), u32(n))
	if !dw_hr_ok(hr) {
		return Text_Error.Face_Failed
	}
	g.w, g.h = i32(w), i32(h)
	g.offset = start
	g.color = false
	return nil
}

// rasterize loads and caches a glyph bitmap (monochrome
// coverage, or premultiplied color pixels for COLR
// layers when the color path handles the glyph).
@(private, require_results)
rasterize :: proc(e: ^Engine, key: Glyph_Key) -> (g: Glyph, err: Error) {
	if cached, ok := e.cache[key]; ok {
		return cached, nil
	}
	if len(e.cache) >= GLYPH_CACHE_MAX {
		clear(&e.cache)
		clear(&e.gray)
		clear(&e.color_pixels)
	}
	if key.font < 0 || key.font >= len(e.fonts) {
		return {}, Text_Error.Face_Failed
	}
	face := e.fonts[key.font].face
	if face == nil {
		return {}, Text_Error.Face_Failed
	}
	px := key.px if key.px > 0 else e.px
	id := u16(key.id)
	if e.fonts[key.font].color {
		handled, color_err := dw_rasterize_color(e, key.font, face, id, px, &g)
		if handled {
			if color_err != nil {
				return {}, color_err
			}
			_, insert_err := map_insert(&e.cache, key, g)
			if insert_err != nil {
				return {}, insert_err
			}
			return g, nil
		}
		// Bitmap-strike or translate failure: monochrome.
	}
	if merr := dw_rasterize_mono(e, face, id, px, &g); merr != nil {
		return {}, merr
	}
	_, insert_err := map_insert(&e.cache, key, g)
	if insert_err != nil {
		return {}, insert_err
	}
	return g, nil
}

// shape_fresh_into appends shaped runs after replacing ASCII controls with spaces into out, reusing engine scratch buffers.
@(private, require_results)
shape_fresh_into :: proc(e: ^Engine, text: string, out: ^[dynamic]Shaped_Glyph) -> Error {
	if len(text) == 0 {
		return nil
	}
	if merr := resize(&e.shape_line, len(text)); merr != nil {
		return merr
	}
	copy(e.shape_line[:], transmute([]u8)text)
	for &b in e.shape_line {
		if b < 0x20 || b == 0x7f {
			b = ' '
		}
	}
	s := string(e.shape_line[:])
	start, pos, previous := 0, 0, -1
	for pos < len(s) {
		r, size := utf8.decode_rune_in_string(s[pos:])
		if size <= 0 {
			size = 1
		}
		next: rune
		if pos + size < len(s) {
			next, _ = utf8.decode_rune_in_string(s[pos + size:])
		}
		if r >= RTL_FIRST && rune_is_rtl(r) && utf8.valid_string(s) {
			clear(out)
			return shape_bidi(e, s, out)
		}
		font := choose_font(e, r, next, previous)
		if font < 0 {
			return Text_Error.Face_Failed
		}
		if previous >= 0 && font != previous {
			if serr := shape_run(e, s, start, pos, previous, false, out); serr != nil {
				return serr
			}
			start = pos
		}
		previous = font
		pos += size
	}
	if previous >= 0 {
		return shape_run(e, s, start, pos, previous, false, out)
	}
	return nil
}

// shape_run shapes one font run of the one-line path by guessing its script/direction.
@(private, require_results)
shape_run :: proc(e: ^Engine, line: string, start, end, font_index: int, rtl: bool, out: ^[dynamic]Shaped_Glyph) -> Error {
	abs := &e.shape_abs
	clear(abs)
	sub := line[start:end]
	script := dw_guess_script(sub)
	weight := font_home_weight(e.fonts[font_index])
	if err := dw_shape_run(e, line, start, end, font_index, script, rtl, e.px, weight, abs); err != nil {
		return err
	}
	for g in abs^ {
		append(out, Shaped_Glyph{font = i32(g.font), id = u32(g.id), cluster = u32(g.cluster), advance = g.advance, x_offset = g.x_offset, y_offset = g.y_offset}) or_return
	}
	return nil
}

// shape_segment shapes one font run of a resolved bidi direction.
// DirectWrite returns right-to-left glyphs in logical order, so they
// are turned around: the one-line pen only moves to the right.
@(private, require_results)
shape_segment :: proc(e: ^Engine, s: string, start, end, font_index: int, rtl: bool, out: ^[dynamic]Shaped_Glyph) -> Error {
	first := len(out)
	shape_run(e, s, start, end, font_index, rtl, out) or_return
	if rtl {
		slice.reverse(out[first:])
	}
	return nil
}

// draw shapes and paints a line, truncating at cluster boundaries if necessary (ellipsized with U+2026).
@(require_results)
draw :: proc(
	e: ^Engine,
	c: ^canvas.Canvas,
	x, baseline: i32,
	text: string,
	color: canvas.Color,
	max_width: i32,
) -> (
	width: i32,
	err: Error,
) {
	if !e.loaded {
		return 0, Text_Error.Shape_Failed
	}
	line, shape_err := shape_borrowed(e, text)
	if shape_err != nil {
		return 0, shape_err
	}
	defer shape_release(e, &line)
	glyphs := line.glyphs
	total := line.advance
	ellipsis: []Shaped_Glyph
	eb: Shape_Borrow
	eerr: Error
	have_eb := false
	defer if have_eb {
		shape_release(e, &eb)
	}
	limit := len(glyphs)
	if (total + 32) >> 6 > max_width {
		eb, eerr = shape_borrowed(e, "…")
		if eerr != nil {
			return 0, eerr
		}
		have_eb = true
		ellipsis = eb.glyphs
		ell_width := eb.advance
		if (ell_width + 32) >> 6 > max_width {
			return 0, nil
		}
		if text_is_rtl(text) {
			return draw_rtl_ellipsized(e, c, x, baseline, glyphs, ellipsis, ell_width, color, max_width)
		}
		pen: i32
		limit = 0
		for limit < len(glyphs) {
			end := limit + 1
			cluster_width := glyphs[limit].advance
			for end < len(glyphs) &&
			    glyphs[end].font == glyphs[limit].font &&
			    glyphs[end].cluster == glyphs[limit].cluster {
				cluster_width += glyphs[end].advance
				end += 1
			}
			if (pen + cluster_width + ell_width + 32) >> 6 > max_width {
				break
			}
			pen += cluster_width
			limit = end
		}
	}
	pen: i32
	for g in glyphs[:limit] {
		err = draw_glyph(e, c, x, baseline, pen, g, color, e.px, font_home_weight(e.fonts[int(g.font)]))
		if err != nil {
			return 0, err
		}
		pen += g.advance
	}
	for g in ellipsis {
		err = draw_glyph(e, c, x, baseline, pen, g, color, e.px, font_home_weight(e.fonts[int(g.font)]))
		if err != nil {
			return 0, err
		}
		pen += g.advance
	}
	return (pen + 32) >> 6, nil
}

// draw_glyph composites one cached glyph at its shaped
// position (canvas blend honours the canvas clip).
@(private, require_results)
draw_glyph :: proc(
	e: ^Engine,
	c: ^canvas.Canvas,
	x, baseline, pen: i32,
	shaped: Shaped_Glyph,
	color: canvas.Color,
	px: i32,
	weight: i16,
) -> Error {
	g := rasterize(e, {int(shaped.font), shaped.id, px, weight}) or_return
	if g.w == 0 || g.h == 0 {
		return nil
	}
	gx := x + ((pen + shaped.x_offset + 32) >> 6) + g.left
	py := baseline - ((shaped.y_offset + 32) >> 6) - g.top
	n := int(g.w) * int(g.h)
	if g.color {
		pixels := e.color_pixels[g.offset:][:n]
		// A faded or disabled text colour fades colour glyphs with it.
		if alpha := u8(u32(color) >> 24); alpha == 255 {
			canvas.blend_bitmap(c, gx, py, pixels, g.w, g.h, g.w)
		} else {
			canvas.blend_bitmap_faded(c, gx, py, pixels, g.w, g.h, g.w, alpha)
		}
	} else {
		canvas.blend_mask(c, gx, py, e.gray[g.offset:][:n], g.w, g.h, g.w, color)
	}
	return nil
}
