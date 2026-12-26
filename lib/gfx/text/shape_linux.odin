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
	font:                        i32,
	id, cluster:                 u32,
	advance, x_offset, y_offset: i32,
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
		next: rune
		if pos + size < len(s) {
			next, _ = utf8.decode_rune_in_string(s[pos + size:])
		}
		if r >= RTL_FIRST && rune_is_rtl(r) && utf8.valid_string(s) {
			clear(out)
			return shape_bidi(e, s, out)
		}
		font := choose_font(e, r, next, previous)
		if previous >= 0 && font != previous {
			err := shape_run(e, s, start, pos, previous, out)
			if err != nil {
				return err
			}
			start = pos
		}
		previous = font
		pos += size
	}
	if previous >= 0 {
		return shape_run(e, s, start, pos, previous, out)
	}
	return nil
}

// shape_run shapes an entire font run with surrounding UTF-8 context.
@(private, require_results)
shape_run :: proc(
	e: ^Engine,
	line: string,
	start, end, font_index: int,
	out: ^[dynamic]Shaped_Glyph,
	direction: u32 = 0, // 0 = let HarfBuzz guess from the script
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
	if direction != 0 {
		e.hb.hb_buffer_set_direction(e.buffer, direction)
	}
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
			i32(font_index),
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
// shape_segment shapes one font run of a resolved bidi direction.
@(private, require_results)
shape_segment :: proc(e: ^Engine, s: string, start, end, font_index: int, rtl: bool, out: ^[dynamic]Shaped_Glyph) -> Error {
	return shape_run(e, s, start, end, font_index, out, HB_DIRECTION_RTL if rtl else HB_DIRECTION_LTR)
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
