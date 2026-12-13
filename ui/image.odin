// image: caller-owned bitmap widget painted with
// canvas.blit_scaled_rounded. The pixel buffer is borrowed, never
// copied or retained past frame_end (like staged strings): it
// must stay valid until the frame that staged it has painted.
// In-place pixel edits with identical metadata are invisible to
// damage tracking; call context_damage_all after mutating the
// buffer behind an unchanged view. Zero allocation throughout.
package ui

import "onaz:gfx/canvas"

// Image_Fit selects how the source maps into the widget rect.
// The zero value is Contain, so a bare Image_Opts{} letterboxes.
Image_Fit :: enum {
	Contain,
	Cover,
	Fill,
	None,
}

// Image_View is a borrowed premultiplied ARGB32 pixel buffer.
// stride is in pixels; 0 means stride == width. A view whose
// dimensions, stride or backing length do not fit paints the
// placeholder box instead of blitting (never a panic).
Image_View :: struct {
	pixels: []u32,
	width:  i32,
	height: i32,
	stride: i32,
}

// Image_Opts sizes and styles an image. width/height are logical
// pixels; <= 0 on an axis uses the natural image dimension on
// that axis (0 for an invalid view). rounding/corners follow
// Button_Rounding exactly, except Full uses min(w, h) / 2 so a
// square image becomes a circle. bordered adds a crisp 1px
// theme.border stroke (the placeholder always draws it when
// sized). alt is the accessible name, stored like icon_button's
// tooltip text; it is never painted.
Image_Opts :: struct {
	a11y_name: string,
	a11y_description: string,
	width:    i32,
	height:   i32,
	fit:      Image_Fit,
	sample:   canvas.Sample_Mode,
	rounding: Button_Rounding,
	corners:  canvas.Corner_Radii, // logical px; used when rounding == .Custom
	bordered: bool,
	alt:      string,
	hidden:   bool,
	grow:     i32,
	align:    Align,
}

// image_eff_stride resolves a view stride (0 = width).
image_eff_stride :: proc(width: i32, stride: i32) -> i32 {
	if stride == 0 {
		return width
	}
	return stride
}

// image_view_valid reports whether the buffer can be sampled:
// positive dimensions, stride covering one row, and enough
// pixels for stride * height (i64 product, overflow-proof).
image_view_valid :: proc(pixels: []u32, width: i32, height: i32, stride: i32) -> bool {
	eff := image_eff_stride(width, stride)
	if width <= 0 || height <= 0 || eff < width {
		return false
	}
	return i64(len(pixels)) >= i64(eff) * i64(height)
}

// image_pixels_changed compares buffer identity (data + length),
// never contents: a same-sized reallocation or a different
// buffer at the same address with a new length still damages.
image_pixels_changed :: proc(n: ^Node, img: Image_View) -> bool {
	if len(img.pixels) != len(n.c_img_pixels) {
		return true
	}
	if len(img.pixels) == 0 {
		return false
	}
	return rawptr(&img.pixels[0]) != rawptr(&n.c_img_pixels[0])
}

// image stages a borrowed bitmap. Non-focusable and never
// interactive, like separator/spacer. A rolled-back frame keeps
// the committed view, fit and options untouched.
@(require_results)
image :: proc(ctx: ^Context, id: string, img: Image_View, opts: Image_Opts = {}) -> Error {
	idx, rerr := resolve(ctx, id, .Image)
	if rerr != nil {
		return rerr
	}
	n := &ctx.nodes[idx]
	a11y_stage_override(ctx, idx, opts.a11y_name, opts.a11y_description, false)
	verr := set_props(ctx, n, "", opts.alt, false, !opts.hidden, opts.grow, opts.align)
	if verr != nil {
		return verr
	}
	if image_pixels_changed(n, img) || img.width != n.c_img_w || img.height != n.c_img_h ||
		img.stride != n.c_img_stride || opts.fit != n.c_img_fit || opts.sample != n.c_sample ||
		opts.width != n.c_img_opt_w || opts.height != n.c_img_opt_h ||
		opts.rounding != n.c_rounding || opts.corners != n.c_corners || opts.bordered != n.c_bordered {
		n.prop_changed = true
	}
	n.s_img_pixels = img.pixels
	n.s_img_w = img.width
	n.s_img_h = img.height
	n.s_img_stride = img.stride
	n.s_img_fit = opts.fit
	n.s_sample = opts.sample
	n.s_img_opt_w = opts.width
	n.s_img_opt_h = opts.height
	n.s_rounding = opts.rounding
	n.s_corners = opts.corners
	n.s_bordered = opts.bordered
	return nil
}

// image_logical_size resolves one axis: an explicit positive
// size wins, otherwise the natural dimension (0 when invalid).
image_logical_size :: proc(opt: i32, natural: i32) -> i32 {
	if opt > 0 {
		return opt
	}
	return max(0, natural)
}

// measure_image_node gives the resolved logical size (scaled to
// device px) as both preferred and minimum, like other leaves.
measure_image_node :: proc(ctx: ^Context, n: ^Node) {
	nat_w: i32
	nat_h: i32
	if image_view_valid(n.s_img_pixels, n.s_img_w, n.s_img_h, n.s_img_stride) {
		nat_w = n.s_img_w
		nat_h = n.s_img_h
	}
	n.pref_w = scale_px(ctx, image_logical_size(n.s_img_opt_w, nat_w))
	n.pref_h = scale_px(ctx, image_logical_size(n.s_img_opt_h, nat_h))
	n.min_w = n.pref_w
	n.min_h = n.pref_h
}

// image_corners resolves device-px radii for the widget rect:
// Default is the theme radius, Custom the scaled corners, and
// Full is min(w, h) / 2 (circular on a square rect, unlike the
// button pill which keys on height alone).
image_corners :: proc(ctx: ^Context, n: ^Node, rect: canvas.Rect) -> canvas.Corner_Radii {
	switch n.c_rounding {
	case .Default:
		return canvas.corners_all(scale_px(ctx, ctx.theme.radius))
	case .Full:
		return canvas.corners_all(max(0, min(rect.w, rect.h) / 2))
	case .Custom:
		return scaled_corners(ctx, n.c_corners)
	}
	return {}
}

// image_round_div is nearest rounding division for positive
// operands; every product passed in fits i64 (two i32 factors).
image_round_div :: proc(num: i64, den: i64) -> i64 {
	return (num + den / 2) / den
}

// image_fit_rects computes the blit destination and source crop
// for the committed view. Caller guarantees a valid view and a
// non-empty rect, so no division by zero is reachable. All
// aspect math is i64 cross-multiplication, never float.
image_fit_rects :: proc(ctx: ^Context, n: ^Node, rect: canvas.Rect) -> (dst: canvas.Rect, src: canvas.Rect) {
	sw := i64(n.c_img_w)
	sh := i64(n.c_img_h)
	rw := i64(rect.w)
	switch n.c_img_fit {
	case .Fill:
		return rect, {0, 0, n.c_img_w, n.c_img_h}
	case .Contain:
		dw: i64
		dh: i64
		if rw * sh <= i64(rect.h) * sw {
			dw = rw
			dh = clamp(image_round_div(rw * sh, sw), 1, i64(rect.h))
		} else {
			dh = i64(rect.h)
			dw = clamp(image_round_div(i64(rect.h) * sw, sh), 1, rw)
		}
		dx := sat_i32(i64(rect.x) + (rw - dw) / 2)
		dy := sat_i32(i64(rect.y) + (i64(rect.h) - dh) / 2)
		return {dx, dy, i32(dw), i32(dh)}, {0, 0, n.c_img_w, n.c_img_h}
	case .Cover:
		cw: i64
		ch: i64
		if rw * sh >= i64(rect.h) * sw {
			cw = sw
			ch = clamp(image_round_div(sw * i64(rect.h), rw), 1, sh)
		} else {
			ch = sh
			cw = clamp(image_round_div(sh * rw, i64(rect.h)), 1, sw)
		}
		sx := i32((sw - cw) / 2)
		sy := i32((sh - ch) / 2)
		return rect, {sx, sy, i32(cw), i32(ch)}
	case .None:
		// 1:1 at the frame scale: the natural size, ignoring the
		// explicit widget size (that sizes the rect, not the image).
		dw := scale_px(ctx, n.c_img_w)
		dh := scale_px(ctx, n.c_img_h)
		dx := sat_i32(i64(rect.x) + (rw - i64(dw)) / 2)
		dy := sat_i32(i64(rect.y) + (i64(rect.h) - i64(dh)) / 2)
		return {dx, dy, dw, dh}, {0, 0, n.c_img_w, n.c_img_h}
	}
	return rect, {0, 0, n.c_img_w, n.c_img_h}
}

// paint_image blits the fitted source through the rounded mask
// clipped to the widget rect (a None image larger than the rect
// crops cleanly at the rect edge, never bleeding outside it, so
// partial repaint matches a full repaint). An invalid view
// paints the muted placeholder: surface fill plus a crisp 1px
// border, always bordered when sized. A valid image draws its
// border only when opts.bordered (painted after the blit, over
// the image edge, clipped to the rect like paint_border_corners).
paint_image :: proc(ctx: ^Context, n: ^Node) {
	rect := n.c_rect
	if !rect_area(rect) {
		return
	}
	c := &ctx.surface
	corners := image_corners(ctx, n, rect)
	valid := image_view_valid(n.c_img_pixels, n.c_img_w, n.c_img_h, n.c_img_stride)
	if !valid {
		canvas.fill_rounded_rect_corners(c, rect, corners, ctx.theme.surface)
	} else {
		dst, src := image_fit_rects(ctx, n, rect)
		saved_clip := c.clip
		c.clip = rect_inter(saved_clip, rect)
		canvas.blit_scaled_rounded(c, dst, corners, n.c_img_pixels, n.c_img_w, n.c_img_h,
			image_eff_stride(n.c_img_w, n.c_img_stride), src, n.c_sample)
		c.clip = saved_clip
	}
	if n.c_bordered || !valid {
		saved_clip := c.clip
		c.clip = rect_inter(saved_clip, rect)
		canvas.stroke_rounded_rect_corners(c, rect, corners, max(1, scale_px(ctx, 1)), ctx.theme.border)
		c.clip = saved_clip
	}
}
