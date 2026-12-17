// Adapted from opaste (clipboard-manager/src/text/shape_linux.odin); see README.md.
package text

import "onaz:gfx/canvas"
import "core:c"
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
Shaped_Glyph :: struct {
	font:                        int,
	id, cluster:                 u32,
	advance, x_offset, y_offset: i32,
}

// shape appends shaped runs after replacing ASCII controls with spaces.
// The caller owns 'out' (allocated with 'allocator', default the
// temp batch) on success and on failure alike, and deletes it.
@(private, require_results)
shape_fresh :: proc(e: ^Engine, text: string, allocator := context.temp_allocator) -> (out: [dynamic]Shaped_Glyph, err: Error) {
	out = make([dynamic]Shaped_Glyph, allocator)
	if len(text) == 0 {
		return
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
		next: rune
		if pos + size < len(s) {
			next, _ = utf8.decode_rune_in_string(s[pos + size:])
		}
		font := choose_font(e, r, next, previous)
		if previous >= 0 && font != previous {
			err = shape_run(e, s, start, pos, previous, &out)
			if err != nil {
				return
			}
			start = pos
		}
		previous = font
		pos += size
	}
	if previous >= 0 {
		err = shape_run(e, s, start, pos, previous, &out)
	}
	return
}
// shape_borrowed returns the shaped run for text as a borrowed
// slice into engine-owned cache storage (never delete it; see
// shape_cache.odin for the lifetime). On a miss it shapes fresh
// and stores a copy in the cache.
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
		// Not cached (overlong run or allocation failure):
		// lend the temp-owned fresh run until the caller's
		// temp batch resets.
		return fresh[:], nil
	}
	delete(fresh)
	return stored, nil
}

// shape is the owning entry point: cache hits are copied into a
// fresh caller-owned dynamic (allocated with allocator);
// misses shape fresh exactly as before and populate the cache.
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

// shape_run shapes an entire font run with surrounding UTF-8 context.
@(private, require_results)
shape_run :: proc(
	e: ^Engine,
	line: string,
	start, end, font_index: int,
	out: ^[dynamic]Shaped_Glyph,
) -> Error {
	if !open_font(e, font_index) {
		return Text_Error.Face_Failed
	}
	if !ensure_font_px(e, font_index, int(e.px)) || !ensure_var_weight(e, font_index, font_home_weight(e.fonts[font_index])) {
		return Text_Error.Face_Failed
	}
	font := &e.fonts[font_index]
	e.hb.hb_buffer_clear_contents(e.buffer)
	e.hb.hb_buffer_add_utf8(e.buffer, raw_data(line), i32(len(line)), u32(start), i32(end - start))
	e.hb.hb_buffer_guess_segment_properties(e.buffer)
	e.hb.hb_shape(font.hb, e.buffer, nil, 0)
	count: u32
	infos := e.hb.hb_buffer_get_glyph_infos(e.buffer, &count)
	positions := e.hb.hb_buffer_get_glyph_positions(e.buffer, &count)
	if count > 0 && (infos == nil || positions == nil) {
		return Text_Error.Shape_Failed
	}
	for i in 0 ..< int(count) {
		p := positions[i]
		g := Shaped_Glyph {
			font_index,
			infos[i].codepoint,
			infos[i].cluster,
			p.x_advance,
			p.x_offset,
			p.y_offset,
		}
		if font.color {
			g.advance = i32(i64(g.advance) * i64(e.px) / i64(font.strike_px))
			g.x_offset = i32(i64(g.x_offset) * i64(e.px) / i64(font.strike_px))
			g.y_offset = i32(i64(g.y_offset) * i64(e.px) / i64(font.strike_px))
		}
		append(out, g) or_return
	}
	return nil
}
// rasterize loads and caches a glyph bitmap.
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
	font := &e.fonts[key.font]
	if !font.color && !ensure_font_px(e, key.font, int(key.px)) {
		return {}, Text_Error.Face_Failed
	}
	want_w := key.weight if key.weight > 0 else font_home_weight(e.fonts[key.font])
	if !ensure_var_weight(e, key.font, want_w) {
		return {}, Text_Error.Face_Failed
	}
	flags: i32 = FT_LOAD_TARGET_LIGHT
	mode: c.int = FT_RENDER_MODE_LIGHT
	if font.color {
		flags |= FT_LOAD_COLOR
		mode = FT_RENDER_MODE_NORMAL
	}
	if e.ft.FT_Load_Glyph(font.face, key.id, flags) != 0 ||
	   e.ft.FT_Render_Glyph(font.face.glyph, mode) != 0 {
		return {}, Text_Error.Face_Failed
	}
	slot := font.face.glyph
	bitmap := slot.bitmap
	g.left, g.top = i32(slot.bitmap_left), i32(slot.bitmap_top)
	g.w, g.h = i32(bitmap.width), i32(bitmap.rows)
	if g.w > 0 && g.h > 0 {
		if bitmap.buffer == nil {
			return {}, Text_Error.Face_Failed
		}
		if bitmap.pixel_mode == FT_PIXEL_MODE_GRAY {
			g.offset = len(e.gray)
			for y in 0 ..< int(g.h) {
				row := y
				if bitmap.pitch < 0 {
					row = int(g.h) - 1 - y
				}
				for x in 0 ..< int(g.w) {
					append(&e.gray, bitmap.buffer[row * abs(int(bitmap.pitch)) + x]) or_return
				}
			}
		} else if bitmap.pixel_mode == FT_PIXEL_MODE_BGRA {
			g.color = true
			src := make([]u32, int(g.w) * int(g.h), e.allocator) or_return
			defer delete(src, e.allocator)
			for y in 0 ..< int(g.h) {
				row := y
				if bitmap.pitch < 0 {
					row = int(g.h) - 1 - y
				}
				for x in 0 ..< int(g.w) {
					i := row * abs(int(bitmap.pitch)) + x * 4
					src[y * int(g.w) + x] =
						u32(bitmap.buffer[i]) |
						u32(bitmap.buffer[i + 1]) << 8 |
						u32(bitmap.buffer[i + 2]) << 16 |
						u32(bitmap.buffer[i + 3]) << 24
				}
			}
			w, h :=
				max(1, i32(i64(g.w) * i64(key.px) / i64(font.strike_px))),
				max(1, i32(i64(g.h) * i64(key.px) / i64(font.strike_px)))
			dst := make([]u32, int(w) * int(h), e.allocator) or_return
			defer delete(dst, e.allocator)
			canvas.scale_bitmap(dst, w, h, src, g.w, g.h, g.w)
			g.w, g.h = w, h
			g.left = i32(i64(g.left) * i64(key.px) / i64(font.strike_px))
			g.top = i32(i64(g.top) * i64(key.px) / i64(font.strike_px))
			g.offset = len(e.color_pixels)
			append(&e.color_pixels, ..dst) or_return
		} else {
			return {}, Text_Error.Face_Failed
		}
	}
	_, insert_err := map_insert(&e.cache, key, g)
	if insert_err != nil {
		return {}, insert_err
	}
	return g, nil
}
// measure returns the advance of one shaped line in device pixels.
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
	return (pen + 32) >> 6, nil
}
// draw shapes and paints a line, truncating at cluster boundaries if necessary.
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
	if (total + 32) >> 6 > max_width {
		ellipsis, err = shape_borrowed(e, "…")
		if err != nil {
			return 0, err
		}
		ell_width: i32
		for g in ellipsis {
			ell_width += g.advance
		}
		if (ell_width + 32) >> 6 > max_width {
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
			if (pen + cluster_width + ell_width + 32) >> 6 > max_width {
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
	return (pen + 32) >> 6, nil
}
// draw_glyph composites one cached glyph at its shaped position.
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
