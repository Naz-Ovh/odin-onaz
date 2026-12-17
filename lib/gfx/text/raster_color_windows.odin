#+build windows
// Color glyph rasterization through
// IDWriteFactory2.TranslateColorGlyphRun (COLR/CPAL
// layers). Layers are rasterized as grayscale OUTLINE
// analyses, tinted by their palette color into
// premultiplied ARGB pixels, and composited over each
// other into the engine color buffer (canvas.blend_bitmap
// consumes that form at draw time). Fonts with bitmap
// strikes (sbix/CBDT tables) are not handled here: the
// caller falls back to monochrome, as documented in the
// README. Every failure also falls back the same way, so
// a color run can degrade but never breaks drawing.
package text

import win "core:sys/windows"

// dw_div255 divides a channel product by 255 with
// rounding (the canvas package formula).
@(private)
dw_div255 :: proc(x: u32) -> u32 {
	x2 := x + 128
	return (x2 + (x2 >> 8)) >> 8
}

// dw_over_premult composites premultiplied src over dst
// (the canvas over formula, local copy).
@(private)
dw_over_premult :: proc(dst, src: u32) -> u32 {
	inv := 255 - (src >> 24)
	a := (src >> 24) + dw_div255((dst>>24)*inv)
	r := ((src >> 16) & 255) + dw_div255(((dst >> 16) & 255) * inv)
	g := ((src >> 8) & 255) + dw_div255(((dst >> 8) & 255) * inv)
	b := (src & 255) + dw_div255((dst & 255) * inv)
	return a << 24 | r << 16 | g << 8 | b
}

// dw_channel255 clamps a normalized color channel to a
// byte (NaN becomes 0).
@(private)
dw_channel255 :: proc(v: f32) -> u32 {
	if v != v {
		return 0
	}
	if v <= 0 {
		return 0
	}
	if v >= 1 {
		return 255
	}
	return u32(v*255.0 + 0.5)
}

// dw_face_has_bitmap_table reports sbix/CBDT strikes,
// which TranslateColorGlyphRun cannot rasterize through
// glyph analyses (they need a bitmap render target).
@(private)
dw_face_has_bitmap_table :: proc(face: ^Dw_Font_Face) -> bool {
	for tag in ([2]u32{dw_tag('s', 'b', 'i', 'x'), dw_tag('C', 'B', 'D', 'T')}) {
		data: rawptr
		size: u32
		ctx: rawptr
		exists: win.BOOL
		hr := face.vtbl.try_get_font_table(face, tag, &data, &size, &ctx, &exists)
		if dw_hr_ok(hr) && exists != win.BOOL(false) {
			if ctx != nil {
				face.vtbl.release_font_table(face, ctx)
			}
			return true
		}
	}
	return false
}

// Dw_Color_Layer is one translated color layer pending
// compositing: its analysis, bounds relative to the
// layer baseline origin, and palette color.
Dw_Color_Layer :: struct {
	analysis: ^Dw_Glyph_Run_Analysis,
	rect:     win.RECT,
	color:    Dw_Color_F,
	origin_x: i32,
	origin_y: i32,
}

// dw_rasterize_color rasterizes one glyph of a color
// font. handled=false means the caller should use the
// monochrome path (bitmap strikes, no Factory2, or any
// translation failure); handled=true with a non-nil err
// is a hard failure (allocation).
@(private, require_results)
dw_rasterize_color :: proc(e: ^Engine, slot: int, face: ^Dw_Font_Face, id: u16, px: i32, g: ^Glyph) -> (handled: bool, err: Error) {
	_ = slot
	if dw_face_has_bitmap_table(face) {
		return false, nil
	}
	if !dw_ensure_factory2(e) || e.factory2 == nil {
		return false, nil
	}
	indices := [1]u16{id}
	adv := dw_glyph_advance_dip(face, id, px)
	advances := [1]f32{adv}
	run := Dw_Glyph_Run {
		font_face = face, font_em_size = f32(px), glyph_count = 1,
		glyph_indices = raw_data(indices[:]), glyph_advances = raw_data(advances[:]),
		glyph_offsets = nil, is_sideways = dw_bool(false), bidi_level = 0,
	}
	descr := Dw_Glyph_Run_Description {
		locale_name = nil, str = nil, string_length = 0, cluster_map = nil, text_position = 0,
	}
	layers_enum: ^Dw_Color_Glyph_Run_Enumerator
	hr := e.factory2.vtbl.translate_color_glyph_run(
		e.factory2, 0, 0, &run, &descr, DW_MEASURING_MODE_NATURAL, nil,
		DW_PALETTE_DEFAULT_INDEX, &layers_enum,
	)
	if !dw_hr_ok(hr) || layers_enum == nil {
		return false, nil
	}
	defer dw_release(layers_enum)
	pending := make([dynamic]Dw_Color_Layer, context.temp_allocator)
	defer {
		for &layer in pending {
			dw_release(layer.analysis)
		}
		delete(pending)
	}
	for len(pending) < 64 {
		has: win.BOOL
		if !dw_hr_ok(layers_enum.vtbl.move_next(layers_enum, &has)) || has == win.BOOL(false) {
			break
		}
		layer_run: ^Dw_Color_Glyph_Run
		if !dw_hr_ok(layers_enum.vtbl.get_current_run(layers_enum, &layer_run)) || layer_run == nil {
			break
		}
		// A zero-alpha color marks a bitmap-font run,
		// which the monochrome fallback draws instead.
		if layer_run.run_color.a == 0 {
			return false, nil
		}
		// Copy the layer glyph arrays: the enumerator may
		// reuse its buffers on the next MoveNext, and the
		// analysis may retain the pointers. Copies live on
		// the temp allocator (freed with the frame batch).
		gc := int(layer_run.glyph_run.glyph_count)
		if gc < 0 || gc > 1024 || layer_run.glyph_run.glyph_indices == nil {
			return false, nil
		}
		layer_glyph_run := layer_run.glyph_run
		indices_copy, ic_err := make([]u16, gc, context.temp_allocator)
		if ic_err != nil {
			return true, ic_err
		}
		for i in 0 ..< gc {
			indices_copy[i] = layer_run.glyph_run.glyph_indices[i]
		}
		layer_glyph_run.glyph_indices = raw_data(indices_copy)
		if layer_run.glyph_run.glyph_advances != nil {
			adv_copy, ac_err := make([]f32, gc, context.temp_allocator)
			if ac_err != nil {
				return true, ac_err
			}
			for i in 0 ..< gc {
				adv_copy[i] = layer_run.glyph_run.glyph_advances[i]
			}
			layer_glyph_run.glyph_advances = raw_data(adv_copy)
		}
		if layer_run.glyph_run.glyph_offsets != nil {
			off_copy, oc_err := make([]Dw_Glyph_Offset, gc, context.temp_allocator)
			if oc_err != nil {
				return true, oc_err
			}
			for i in 0 ..< gc {
				off_copy[i] = layer_run.glyph_run.glyph_offsets[i]
			}
			layer_glyph_run.glyph_offsets = raw_data(off_copy)
		}
		analysis, aerr := dw_analysis_for_run(e, &layer_glyph_run)
		if aerr != nil {
			return false, nil
		}
		rect: win.RECT
		if !dw_hr_ok(analysis.vtbl.get_alpha_texture_bounds(analysis, DW_TEXTURE_ALIASED_1X1, &rect)) {
			dw_release(analysis)
			return false, nil
		}
		pending_layer := Dw_Color_Layer {
			analysis = analysis, rect = rect, color = layer_run.run_color,
			origin_x = dw_round_px(layer_run.baseline_origin_x),
			origin_y = dw_round_px(layer_run.baseline_origin_y),
		}
		append(&pending, pending_layer) or_return
	}
	if len(pending) == 0 {
		return false, nil
	}
	// Union of layer bounds shifted by layer origins.
	left := i64(pending[0].rect.left) + i64(pending[0].origin_x)
	top := i64(pending[0].rect.top) + i64(pending[0].origin_y)
	right := i64(pending[0].rect.right) + i64(pending[0].origin_x)
	bottom := i64(pending[0].rect.bottom) + i64(pending[0].origin_y)
	for layer in pending[1:] {
		l := i64(layer.rect.left) + i64(layer.origin_x)
		t := i64(layer.rect.top) + i64(layer.origin_y)
		r := i64(layer.rect.right) + i64(layer.origin_x)
		b := i64(layer.rect.bottom) + i64(layer.origin_y)
		if l < left {
			left = l
		}
		if t < top {
			top = t
		}
		if r > right {
			right = r
		}
		if b > bottom {
			bottom = b
		}
	}
	w := right - left
	h := bottom - top
	if w <= 0 || h <= 0 || w > 1024 || h > 1024 || w * h > 4194304 {
		return false, nil
	}
	dst, derr := make([]u32, int(w) * int(h), e.allocator)
	if derr != nil {
		return true, derr
	}
	defer delete(dst, e.allocator)
	for layer in pending {
		lw := i64(layer.rect.right) - i64(layer.rect.left)
		lh := i64(layer.rect.bottom) - i64(layer.rect.top)
		if lw <= 0 || lh <= 0 {
			continue
		}
		lbuf, lerr := make([]u8, int(lw) * int(lh), e.allocator)
		if lerr != nil {
			return true, lerr
		}
		rect := layer.rect
		lhr := layer.analysis.vtbl.create_alpha_texture(layer.analysis, DW_TEXTURE_ALIASED_1X1, &rect, raw_data(lbuf), u32(len(lbuf)))
		if !dw_hr_ok(lhr) {
			delete(lbuf, e.allocator)
			return false, nil
		}
		cr := dw_channel255(layer.color.r)
		cg := dw_channel255(layer.color.g)
		cb := dw_channel255(layer.color.b)
		ca := dw_channel255(layer.color.a)
		off_x := int(i64(layer.rect.left) + i64(layer.origin_x) - left)
		off_y := int(i64(layer.rect.top) + i64(layer.origin_y) - top)
		for y in 0 ..< int(lh) {
			for x in 0 ..< int(lw) {
				cov := u32(lbuf[y * int(lw) + x])
				if cov == 0 {
					continue
				}
				a := dw_div255(cov * ca)
				src := a << 24 |
					dw_div255(cr * a) << 16 |
					dw_div255(cg * a) << 8 |
					dw_div255(cb * a)
				di := (off_y + y) * int(w) + off_x + x
				dst[di] = dw_over_premult(dst[di], src)
			}
		}
		delete(lbuf, e.allocator)
	}
	g.left = i32(left)
	g.top = i32(-top)
	g.w, g.h = i32(w), i32(h)
	g.color = true
	g.offset = len(e.color_pixels)
	append(&e.color_pixels, ..dst) or_return
	return true, nil
}
