package text

import cffi "core:c"

import "onaz:gfx/canvas"

import CF "core:sys/darwin/CoreFoundation"
import CG "core:sys/darwin/CoreGraphics"
import CT "core:sys/darwin/CoreText"
import "core:unicode/utf8"

// One-line shaping/drawing and glyph rasterization on
// CoreText, mirroring shape_windows.odin: advances and
// offsets are kept in 26.6-style fixed point at the run
// pixel size, the glyph cache is bounded by
// GLYPH_CACHE_MAX, and grayscale coverage comes from
// rasterizing single glyphs with CTFontDrawGlyphs into a
// CGBitmapContext (white on transparent black, alpha read
// back as coverage) through canvas.blend_mask. Colour
// glyphs (colour-table faces) draw natively into the
// bitmap context and composite as premultiplied pixels,
// falling back to monochrome when the face has bitmap
// strikes CoreText will not render into a bitmap context.

// GLYPH_CACHE_MAX bounds cached glyphs; the whole cache
// flushes at the cap.
GLYPH_CACHE_MAX :: 4096

// Glyph_Key identifies a rasterized glyph by font and
// pixel size.
Glyph_Key :: struct {
	font:   int,
	id:     u32,
	px:     i32,
	weight: i16,
}

// Glyph describes pixels stored in the engine's flat
// buffers.
Glyph :: struct {
	left, top, w, h: i32,
	color:           bool,
	offset:          int,
}

// Shaped_Glyph records a glyph and its run position.
// advance/x/y offsets are 26.6-style fixed point.
Shaped_Glyph :: struct {
	font:                        int,
	id, cluster:                 u32,
	advance, x_offset, y_offset: i32,
}

// raster_ctx_pixels returns (or grows) the scratch colour
// pixel buffer used while rasterizing one glyph.
@(private)
rast_pixels :: proc(e: ^Engine, n: int) -> []u32 {
	for len(e.color_pixels) < n {
		append(&e.color_pixels, 0)
	}
	return e.color_pixels[:n]
}

// ct_rasterize_glyph rasterizes one glyph at px into the
// engine buffers and fills g (left/top relative to the
// baseline origin; top is positive up). Mono glyphs store
// A8 coverage in e.gray; colour glyphs store premultiplied
// ARGB in e.color_pixels.
@(private, require_results)
ct_rasterize_glyph :: proc(e: ^Engine, face: CT.FontRef, id: u16, px: i32, color_face: bool, g: ^Glyph) -> Error {
	if face == nil || px <= 0 {
		return Text_Error.Face_Failed
	}
	// Glyph bounds at px for the bitmap size.
	gid := CG.Glyph(id)
	_ = CT.FontGetBoundingRectsForGlyphs(face, .Horizontal, &gid, nil, 1)
	// Bitmap sized from the glyph's own bounding rect.
	rects: [1]CG.Rect
	union_rect := CT.FontGetBoundingRectsForGlyphs(face, .Horizontal, &gid, &rects[0], 1)
	r := rects[0]
	if union_rect.size.width > 0 {
		r = union_rect
	}
	x0 := i32(r.origin.x - 1.0)
	y0 := i32(r.origin.y - 1.0)
	w := i32(r.size.width + 2.0 + 0.999)
	h := i32(r.size.height + 2.0 + 0.999)
	if w <= 0 || h <= 0 {
		// Empty glyph (space): zero-size cache entry.
		g.left, g.top, g.w, g.h = 0, 0, 0, 0
		g.color = false
		return nil
	}
	if w > 1024 || h > 1024 || i64(w)*i64(h) > 4194304 {
		return Text_Error.Face_Failed
	}
	cap_px := int(w) * int(h)
	space := CG.ColorSpaceCreateDeviceRGB()
	if space == nil {
		return Text_Error.Face_Failed
	}
	defer CG.ColorSpaceRelease(space)
	// Premultiplied ARGB bitmap (matches colour readback;
	// mono coverage reads the alpha channel).
	if color_face {
		pixels := rast_pixels(e, cap_px)
		ctx := CG.BitmapContextCreate(raw_data(pixels), cffi.size_t(w), cffi.size_t(h), 8, cffi.size_t(w*4), space, CG_BitmapInfo_PremultipliedARGB())
		if ctx == nil {
			return Text_Error.Face_Failed
		}
		defer cg_context_release(ctx)
		CG.ContextSetFillColorSpace(ctx, space)
		CG.ContextTranslateCTM(ctx, CG.Float(-f64(x0)), CG.Float(-f64(y0)))
		pos := CG.Point{0, 0}
		CT.FontDrawGlyphs(face, &gid, &pos, 1, ctx)
		g.left = x0
		g.top = i32(y0) + h - 1
		// top is distance from baseline to bitmap top in
		// canvas (y-down) terms: bitmap row 0 is the top.
		g.top = -(i32(r.origin.y) + i32(r.size.height))
		g.w, g.h = w, h
		g.color = true
		start := len(e.color_pixels)
		_ = start
		g.offset = 0
		// Colour pixels live at the scratch head; copy to
		// cache-owned tail so the next rasterize cannot
		// clobber (cache flush clears both buffers).
		for i in 0 ..< cap_px {
			append(&e.color_pixels, pixels[i]) or_return
		}
		g.offset = len(e.color_pixels) - cap_px
		return nil
	}
	// Monochrome: grayscale bitmap, read alpha as coverage.
	gray := make([]u8, cap_px*4, context.temp_allocator)
	if gray == nil {
		return Text_Error.Face_Failed
	}
	defer delete(gray, context.temp_allocator)
	ctx := CG.BitmapContextCreate(raw_data(gray), cffi.size_t(w), cffi.size_t(h), 8, cffi.size_t(w*4), space, CG_BitmapInfo_PremultipliedARGB())
	if ctx == nil {
		return Text_Error.Face_Failed
	}
	defer cg_context_release(ctx)
	CG.ContextSetFillColorSpace(ctx, space)
	// White fill: glyph shapes draw in white, coverage is
	// the premultiplied alpha.
	CG.ContextSetRGBFillColor(ctx, 1, 1, 1, 1)
	CG.ContextFillRect(ctx, CG.Rect{{0, 0}, {CG.Float(w), CG.Float(h)}})
	CG.ContextTranslateCTM(ctx, CG.Float(-f64(x0)), CG.Float(-f64(y0)))
	pos := CG.Point{0, 0}
	CT.FontDrawGlyphs(face, &gid, &pos, 1, ctx)
	start := len(e.gray)
	for i in 0 ..< cap_px {
		append(&e.gray, gray[i*4+3]) or_return
	}
	g.left = x0
	g.top = -(i32(r.origin.y) + i32(r.size.height))
	g.w, g.h = w, h
	g.offset = start
	g.color = false
	return nil
}

// CG_BitmapInfo_PremultipliedARGB is
// kCGBitmapByteOrder32Little | kCGImageAlphaPremultipliedFirst
// (<CoreGraphics/CGImage.h>).
@(private, require_results)
CG_BitmapInfo_PremultipliedARGB :: proc "contextless" () -> CG.BitmapInfo {
	return CG.BitmapInfo(0x2000 | 2)
}

// rasterize loads and caches a glyph bitmap (monochrome
// coverage, or premultiplied colour pixels for
// colour-table glyphs when the colour path handles it).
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
		if cerr := ct_rasterize_glyph(e, face, id, px, true, &g); cerr != nil {
			// Colour failed (bitmap strikes): monochrome.
			g = {}
		} else {
			_, insert_err := map_insert(&e.cache, key, g)
			if insert_err != nil {
				return {}, insert_err
			}
			return g, nil
		}
	}
	if merr := ct_rasterize_glyph(e, face, id, px, false, &g); merr != nil {
		return {}, merr
	}
	_, insert_err := map_insert(&e.cache, key, g)
	if insert_err != nil {
		return {}, insert_err
	}
	return g, nil
}

// ct_shape_run shapes sub text at one slot with explicit
// size and appends Abs_Glyph-shaped records (font slot,
// absolute byte cluster, glyph id, 26.6 advance/offsets)
// via CTLine runs. UTF-16 string indexes map back to
// UTF-8 bytes through byte_of_unit (built by the caller
// over the same sub). RTL runs: CoreText positions are
// already visual; x offsets flip like DirectWrite.
@(private, require_results)
ct_shape_text :: proc(
	e: ^Engine,
	sub: string,
	slot: int,
	size_px: i32,
	rtl: bool,
	out: ^[dynamic]Shaped_Glyph,
	byte_base: int,
) -> Error {
	_ = rtl // CTLine positions are visual for both dirs.
	if slot < 0 || slot >= len(e.fonts) {
		return Text_Error.Face_Failed
	}
	px := size_px if size_px > 0 else e.px
	if px <= 0 {
		return Text_Error.Face_Failed
	}
	if len(sub) == 0 {
		return nil
	}
	face := e.fonts[slot].face
	if face == nil {
		return Text_Error.Face_Failed
	}
	// Size the face for this run (copy at px).
	sized := CT.FontCreateCopyWithSymbolicTraits(face, CG.Float(px), nil, {}, {})
	use_face := face
	if sized != nil {
		defer ct_font_release(sized)
		use_face = sized
	}
	attr := attributed_string_with_font(sub, use_face)
	if attr == nil {
		return Text_Error.Shape_Failed
	}
	defer cf_release(attr)
	line := CT.LineCreateWithAttributedString(attr)
	if line == nil {
		return Text_Error.Shape_Failed
	}
	defer ct_line_release(line)
	runs := CT.LineGetGlyphRuns(line)
	if runs == nil {
		return nil
	}
	// UTF-8 byte map for the run text.
	units_total := utf16_units_for_text(sub)
	byte_of_unit, berr := make([]i32, units_total + 1, context.temp_allocator)
	if berr != nil {
		return berr
	}
	defer delete(byte_of_unit, context.temp_allocator)
	units_buf, uerr := make([]u16, units_total, context.temp_allocator)
	if uerr != nil {
		return uerr
	}
	defer delete(units_buf, context.temp_allocator)
	_ = utf8_to_utf16_map(units_buf, byte_of_unit, sub)
	return ct_shape_runs(e, sub, slot, use_face, runs, byte_of_unit, byte_base, out)
}

// ct_shape_runs walks CTLine runs appending shaped glyphs.
@(private, require_results)
ct_shape_runs :: proc(
	e: ^Engine,
	sub: string,
	slot: int,
	use_face: CT.FontRef,
	runs: CF.ArrayRef,
	byte_of_unit: []i32,
	byte_base: int,
	out: ^[dynamic]Shaped_Glyph,
) -> Error {
	_ = e
	n_runs := int(CF.ArrayGetCount(runs))
	for ri in 0 ..< n_runs {
		run := cast(CT.RunRef)CF.ArrayGetValueAtIndex(runs, CF.Index(ri))
		if run == nil {
			continue
		}
		run_font := ct_run_font(run)
		own_font := false
		if run_font == nil {
			run_font = use_face
		} else if run_font != use_face {
			own_font = true
		}
		if own_font {
			defer ct_font_release(run_font)
		}
		glyphs := ct_run_glyphs(run)
		positions := ct_run_positions(run)
		advances := ct_run_advances(run)
		indices := ct_run_indices(run)
		defer delete(glyphs, context.temp_allocator)
		defer delete(positions, context.temp_allocator)
		defer delete(advances, context.temp_allocator)
		defer delete(indices, context.temp_allocator)
		for gi in 0 ..< len(glyphs) {
			unit := 0
			if gi < len(indices) {
				unit = int(indices[gi])
			}
			byte_off := byte_offset_for_unit(byte_of_unit, unit, len(sub))
			adv := round_fixed_26_6(f64(advances[gi].width))
			if adv < 0 {
				adv = 0
			}
			x_off := round_fixed_26_6(f64(positions[gi].x))
			y_off := round_fixed_26_6(f64(positions[gi].y))
			append(out, Shaped_Glyph{
				font = slot,
				id = u32(glyphs[gi]),
				cluster = u32(byte_base + byte_off),
				advance = adv,
				x_offset = x_off,
				y_offset = y_off,
			}) or_return
		}
	}
	return nil
}

// ct_run_font reads kCTFontAttributeName from a run's
// attributes (retained; caller may release when it is not
// the run's base font).
@(private, require_results)
ct_run_font :: proc(run: CT.RunRef) -> CT.FontRef {
	if run == nil {
		return nil
	}
	attrs := CT.RunGetAttributes(run)
	if attrs == nil {
		return nil
	}
	v := CF.DictionaryGetValue(attrs, cast(rawptr)CT.kFontAttributeName)
	if v == nil {
		return nil
	}
	if CF.Retain(v) == nil {
		return nil
	}
	return cast(CT.FontRef)v
}

@(private, require_results)
ct_run_glyphs :: proc(run: CT.RunRef) -> []CG.Glyph {
	n := run_glyph_count(run)
	if n <= 0 {
		return nil
	}
	buf, err := make([]CG.Glyph, n, context.temp_allocator)
	if err != nil {
		return nil
	}
	CT.RunGetGlyphs(run, CF.Range{0, CF.Index(n)}, raw_data(buf))
	return buf
}

@(private, require_results)
ct_run_positions :: proc(run: CT.RunRef) -> []CG.Point {
	n := run_glyph_count(run)
	if n <= 0 {
		return nil
	}
	buf, err := make([]CG.Point, n, context.temp_allocator)
	if err != nil {
		return nil
	}
	CT.RunGetPositions(run, CF.Range{0, CF.Index(n)}, raw_data(buf))
	return buf
}

@(private, require_results)
ct_run_advances :: proc(run: CT.RunRef) -> []CG.Size {
	n := run_glyph_count(run)
	if n <= 0 {
		return nil
	}
	buf, err := make([]CG.Size, n, context.temp_allocator)
	if err != nil {
		return nil
	}
	CT.RunGetAdvances(run, CF.Range{0, CF.Index(n)}, raw_data(buf))
	return buf
}

@(private, require_results)
ct_run_indices :: proc(run: CT.RunRef) -> []CF.Index {
	n := run_glyph_count(run)
	if n <= 0 {
		return nil
	}
	buf, err := make([]CF.Index, n, context.temp_allocator)
	if err != nil {
		return nil
	}
	CT.RunGetStringIndices(run, CF.Range{0, CF.Index(n)}, raw_data(buf))
	return buf
}

// shape_fresh appends shaped runs after replacing ASCII
// controls with spaces (mirrors the one-line path on the
// other backends: script/direction guessed per font run
// by CoreText itself).
@(private, require_results)
shape_fresh :: proc(e: ^Engine, text: string, allocator := context.temp_allocator) -> (out: [dynamic]Shaped_Glyph, err: Error) {
	out = make([dynamic]Shaped_Glyph, allocator)
	if len(text) == 0 {
		return out, nil
	}
	line := make([]u8, len(text), context.temp_allocator) or_return
	defer delete(line, context.temp_allocator)
	copy(line, transmute([]u8)text)
	for &b in line {
		if b < 0x20 || b == 0x7f {
			b = ' '
		}
	}
	s := string(line)
	start, pos, previous := 0, 0, -1
	for pos < len(s) {
		r, size := utf8.decode_rune_in_string(s[pos:])
		if size <= 0 {
			size = 1
		}
		next: rune
		if pos+size < len(s) {
			next, _ = utf8.decode_rune_in_string(s[pos+size:])
		}
		font := choose_font(e, r, next, previous)
		if font < 0 {
			return out, Text_Error.Face_Failed
		}
		if previous >= 0 && font != previous {
			if serr := ct_shape_text(e, s[start:pos], previous, e.px, false, &out, start); serr != nil {
				return out, serr
			}
			start = pos
		}
		previous = font
		pos += size
	}
	if previous >= 0 {
		err = ct_shape_text(e, s[start:pos], previous, e.px, false, &out, start)
	}
	// Cluster offsets are relative to their run start in
	// ct_shape_text via byte_base; runs already carry
	// absolute byte offsets.
	return out, err
}

// shape_borrowed returns the shaped run for text as a
// borrowed slice into engine-owned cache storage.
@(private, require_results)
shape_borrowed :: proc(e: ^Engine, text: string) -> ([]Shaped_Glyph, Error) {
	e.shape_fonts = len(e.fonts)
	if glyphs, hit := shape_cache_get(e, text); hit {
		return glyphs, nil
	}
	fresh, serr := shape_fresh(e, text)
	if serr != nil {
		delete(fresh)
		return nil, serr
	}
	stored := shape_cache_put(e, text, fresh[:])
	if stored == nil {
		return fresh[:], nil
	}
	delete(fresh)
	return stored, nil
}

// shape is the owning entry point (cache hits copied).
@(private, require_results)
shape :: proc(e: ^Engine, text: string, allocator := context.temp_allocator) -> (out: [dynamic]Shaped_Glyph, err: Error) {
	e.shape_fonts = len(e.fonts)
	if glyphs, hit := shape_cache_get(e, text); hit {
		out = make([dynamic]Shaped_Glyph, allocator)
		append(&out, ..glyphs)
		return out, nil
	}
	out, err = shape_fresh(e, text, allocator)
	if err == nil {
		_ = shape_cache_put(e, text, out[:])
	}
	return out, err
}

// measure returns the advance of one shaped line in
// device pixels.
@(require_results)
measure :: proc(e: ^Engine, text: string) -> (width: i32, err: Error) {
	if !e.loaded {
		return 0, Text_Error.Shape_Failed
	}
	glyphs, shape_err := shape_borrowed(e, text)
	if shape_err != nil {
		return 0, shape_err
	}
	pen: i32
	for g in glyphs {
		pen += g.advance
	}
	return advance_sum(pen), nil
}

// draw shapes and paints a line, truncating at cluster
// boundaries if necessary (ellipsized with U+2026).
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
	glyphs, shape_err := shape_borrowed(e, text)
	if shape_err != nil {
		return 0, shape_err
	}
	total: i32
	for g in glyphs {
		total += g.advance
	}
	ellipsis: []Shaped_Glyph
	limit := len(glyphs)
	if advance_sum(total) > max_width {
		ellipsis, err = shape_borrowed(e, "…")
		if err != nil {
			return 0, err
		}
		ell_width: i32
		for g in ellipsis {
			ell_width += g.advance
		}
		if advance_sum(ell_width) > max_width {
			return 0, nil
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
			if advance_sum(pen+cluster_width+ell_width) > max_width {
				break
			}
			pen += cluster_width
			limit = end
		}
	}
	pen: i32
	for g in glyphs[:limit] {
		err = draw_glyph(e, c, x, baseline, pen, g, color, e.px, font_home_weight(e.fonts[g.font]))
		if err != nil {
			return 0, err
		}
		pen += g.advance
	}
	for g in ellipsis {
		err = draw_glyph(e, c, x, baseline, pen, g, color, e.px, font_home_weight(e.fonts[g.font]))
		if err != nil {
			return 0, err
		}
		pen += g.advance
	}
	return advance_sum(pen), nil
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
	g := rasterize(e, {shaped.font, shaped.id, px, weight}) or_return
	if g.w == 0 || g.h == 0 {
		return nil
	}
	gx := x + ((pen + shaped.x_offset + 32) >> 6) + g.left
	py := baseline - ((shaped.y_offset + 32) >> 6) - g.top
	n := int(g.w) * int(g.h)
	if g.color {
		canvas.blend_bitmap(c, gx, py, e.color_pixels[g.offset:][:n], g.w, g.h, g.w)
	} else {
		canvas.blend_mask(c, gx, py, e.gray[g.offset:][:n], g.w, g.h, g.w, color)
	}
	return nil
}
