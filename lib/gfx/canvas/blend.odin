// Blend modes, global alpha and the shared per-pixel composite
// path for onaz:gfx/canvas (C5).
//
// Non-default painting funnels through composite_pixel: it
// scales the premultiplied source by coverage, the canvas
// clip-mask coverage and the global alpha, then combines it
// with the destination using the canvas blend mode. In the
// default state (Source_Over, alpha 255, no mask, no layer)
// hot loops keep their inline legacy arithmetic instead, which
// is bit-for-bit the same result without the per-pixel call.
package canvas

// Blend_Mode selects how a painted source combines with the
// destination. The zero value is Source_Over (Porter-Duff over),
// so a zero Canvas composites exactly as the legacy code did.
// Plus is the W3C "plus" (additive) mode.
Blend_Mode :: enum {
	Source_Over,
	Source,
	Clear,
	Multiply,
	Screen,
	Overlay,
	Darken,
	Lighten,
	Plus,
	Difference,
	Destination_In,
	Destination_Out,
}

// canvas_blend_mode returns the current blend mode.
canvas_blend_mode :: proc(c: ^Canvas) -> Blend_Mode {
	if c == nil {
		return .Source_Over
	}
	return c.blend_mode
}

// canvas_set_blend_mode replaces the current blend mode.
canvas_set_blend_mode :: proc(c: ^Canvas, mode: Blend_Mode) {
	if c == nil {
		return
	}
	c.blend_mode = mode
}

// canvas_global_alpha returns the global alpha multiplier in
// 0..255. A canvas whose alpha was never set reads as 255.
canvas_global_alpha :: proc(c: ^Canvas) -> u8 {
	if c == nil || !c.global_alpha_set {
		return 255
	}
	return c.global_alpha
}

// canvas_set_global_alpha sets the multiplier applied to every
// painted source (coverage stays independent: the effective
// coverage is coverage * clip * alpha / 255^2).
canvas_set_global_alpha :: proc(c: ^Canvas, alpha: u8) {
	if c == nil {
		return
	}
	c.global_alpha = alpha
	c.global_alpha_set = true
}

// canvas_reset_global_alpha restores full-strength painting.
canvas_reset_global_alpha :: proc(c: ^Canvas) {
	canvas_set_global_alpha(c, 255)
}

// canvas_compositing_is_default reports the legacy state:
// Source_Over, full global alpha, no clip mask and no open
// layer. Hot loops (blits, fill_rect, rasterizer spans) check
// it once per call and run their inline legacy loops when it
// holds; only non-default state takes composite_pixel per pixel.
canvas_compositing_is_default :: proc(c: ^Canvas) -> bool {
	if c == nil {
		return true
	}
	return c.blend_mode == .Source_Over && canvas_global_alpha(c) == 255 && c.clip_mask == nil && c.layer_depth == 0
}

// clip_mask_coverage returns the 0..255 clip-mask coverage at a
// device pixel, or 255 when no (usable) mask is installed. The
// mask is packed canvas-sized: index y*width+x.
clip_mask_coverage :: proc(c: ^Canvas, x, y: i32) -> u32 {
	if c == nil || c.clip_mask == nil {
		return 255
	}
	if c.width <= 0 || c.height <= 0 {
		return 255
	}
	index := i64(y) * i64(c.width) + i64(x)
	if index < 0 || index >= i64(len(c.clip_mask)) {
		return 255
	}
	return u32(c.clip_mask[int(index)])
}

// blend_unpremultiply converts one premultiplied channel to a
// 0..1 non-premultiplied value (0 when alpha is 0).
@(private)
blend_unpremultiply :: proc(channel, alpha: u32) -> f32 {
	if alpha == 0 {
		return 0
	}
	return f32(channel) / f32(alpha)
}

// blend_separable_component evaluates one W3C separable blend
// function B(cb, cs) on non-premultiplied 0..1 channels.
@(private)
blend_separable_component :: proc(mode: Blend_Mode, cb, cs: f32) -> f32 {
	switch mode {
	case .Multiply:
		return cb * cs
	case .Screen:
		return cb + cs - cb * cs
	case .Overlay:
		if cb <= 0.5 {
			return 2 * cb * cs
		}
		return 1 - 2 * (1 - cb) * (1 - cs)
	case .Darken:
		return min(cb, cs)
	case .Lighten:
		return max(cb, cs)
	case .Difference:
		return abs(cb - cs)
	case .Source_Over, .Source, .Clear, .Plus, .Destination_In, .Destination_Out:
		return cs
	}
	return cs
}

// blend_composite combines premultiplied destination and source
// (source already scaled by the effective coverage factor) under
// mode. factor is that effective coverage in 0..255; the
// Porter-Duff modes that ignore the source colour (Clear,
// Destination_In/Out) use it directly, so a fully transparent
// source still clears/erases where the shape covers.
@(private)
blend_composite :: proc(dst, src: u32, mode: Blend_Mode, factor_in: u32) -> u32 {
	factor := min(factor_in, 255)
	switch mode {
	case .Clear:
		return scale(dst, 255 - factor)
	case .Destination_In:
		return scale(dst, factor)
	case .Destination_Out:
		return scale(dst, 255 - factor)
	case .Source:
		return src
	case .Source_Over:
		return over(dst, src)
	case .Plus:
		result: u32
		for shift in ([4]u32{24, 16, 8, 0}) {
			sum := ((src >> shift) & 255) + ((dst >> shift) & 255)
			result |= min(sum, 255) << shift
		}
		return result
	case .Multiply, .Screen, .Overlay, .Darken, .Lighten, .Difference:
		sa := f32(src >> 24) / 255
		da := f32(dst >> 24) / 255
		out_alpha := u32(clamp(sa + da - sa * da, 0, 1) * 255 + 0.5)
		result := out_alpha << 24
		for shift in ([3]u32{16, 8, 0}) {
			cs := clamp(blend_unpremultiply((src >> shift) & 255, src >> 24), 0, 1)
			cb := clamp(blend_unpremultiply((dst >> shift) & 255, dst >> 24), 0, 1)
			b := blend_separable_component(mode, cb, cs)
			co := sa * (1 - da) * cs + sa * da * b + (1 - sa) * da * cb
			result |= u32(clamp(co, 0, 1) * 255 + 0.5) << shift
		}
		return result
	}
	return src
}

// composite_pixel paints one premultiplied source pixel with a
// 0..255 coverage factor: clip-mask coverage and the global
// alpha multiply the factor, then the blend mode combines the
// result with the destination. True when the pixel was visited
// (used for conservative damage bounds).
@(private)
composite_pixel :: proc(c: ^Canvas, x, y: i32, src: u32, cov: u32) -> bool {
	if c == nil || x < 0 || y < 0 || x >= c.width || y >= c.height {
		return false
	}
	index := int(y) * int(c.stride) + int(x)
	if index < 0 || index >= len(c.pixels) {
		return false
	}
	factor := min(cov, 255)
	factor = div255(factor * clip_mask_coverage(c, x, y))
	factor = div255(factor * u32(canvas_global_alpha(c)))
	if factor == 0 {
		return false
	}
	src_eff := src
	if factor != 255 {
		src_eff = scale(src, factor)
	}
	c.pixels[index] = blend_composite(c.pixels[index], src_eff, canvas_blend_mode(c), factor)
	return true
}


// ---- alpha layers (save-layer) ----

// LAYER_STACK_MAX bounds nested save-layer depth.
LAYER_STACK_MAX :: 8

// Layer_Saved is one save-layer frame: the destination pixel
// slice plus the scalar drawing state at push time (transform
// stack and clip stack entries below the saved depths are left
// in place in the canvas arrays, so pushes inside the layer do
// not disturb the saved frames).
Layer_Saved :: struct {
	pixels:           []u32,
	transform:        Affine,
	transform_set:    bool,
	transform_depth:  int,
	clip:             Rect,
	clip_mask:        []u8,
	clip_depth:       int,
	blend_mode:       Blend_Mode,
	global_alpha:     u8,
	global_alpha_set: bool,
	alpha:            u8,
}

// canvas_layer_depth returns the save-layer nesting depth.
canvas_layer_depth :: proc(c: ^Canvas) -> int {
	if c == nil {
		return 0
	}
	return c.layer_depth
}

// canvas_save_layer begins an alpha layer: drawing is redirected
// into the caller-owned layer_pixels buffer (zeroed here, must
// hold at least stride*height pixels) over a transparent black
// base, with the current drawing state inherited. False on a
// bad buffer or a full layer stack (no state change).
@(require_results)
canvas_save_layer :: proc(c: ^Canvas, layer_pixels: []u32, alpha: u8) -> bool {
	if c == nil || c.width <= 0 || c.height <= 0 || c.stride < c.width {
		return false
	}
	need := i64(c.stride) * i64(c.height)
	if i64(len(layer_pixels)) < need || i64(len(c.pixels)) < need {
		return false
	}
	if c.layer_depth >= LAYER_STACK_MAX {
		return false
	}
	saved := Layer_Saved{
		pixels = c.pixels, transform = canvas_current_transform(c),
		transform_set = c.transform_set, transform_depth = c.transform_depth,
		clip = c.clip, clip_mask = c.clip_mask, clip_depth = c.clip_depth,
		blend_mode = c.blend_mode, global_alpha = c.global_alpha,
		global_alpha_set = c.global_alpha_set, alpha = alpha,
	}
	c.layer_saved[c.layer_depth] = saved
	c.layer_depth += 1
	for i in 0 ..< int(need) {
		layer_pixels[i] = 0
	}
	c.pixels = layer_pixels
	return true
}

// canvas_restore_layer ends the innermost layer: its pixels are
// composited over the saved destination with the layer alpha
// and the blend mode saved at push time, then the saved
// drawing state is restored. False when no layer is open.
@(require_results)
canvas_restore_layer :: proc(c: ^Canvas) -> bool {
	if c == nil || c.layer_depth <= 0 {
		return false
	}
	c.layer_depth -= 1
	saved := c.layer_saved[c.layer_depth]
	layer := c.pixels
	c.pixels = saved.pixels
	c.transform = saved.transform
	c.transform_set = saved.transform_set
	c.transform_depth = saved.transform_depth
	c.clip = saved.clip
	c.clip_mask = saved.clip_mask
	c.clip_depth = saved.clip_depth
	c.blend_mode = saved.blend_mode
	c.global_alpha = saved.global_alpha
	c.global_alpha_set = saved.global_alpha_set
	painted: Raster_Painted
	for y in 0 ..< c.height {
		for x in 0 ..< c.width {
			index := int(y) * int(c.stride) + int(x)
			src := layer[index]
			scaled := src
			if saved.alpha != 255 {
				scaled = scale(src, u32(saved.alpha))
			}
			c.pixels[index] = blend_composite(c.pixels[index], scaled, saved.blend_mode, u32(saved.alpha))
			if src != 0 {
				raster_paint_include(&painted, x, y)
			}
		}
	}
	raster_report_damage(c, painted)
	return true
}

// canvas_push_layer / canvas_pop_layer alias the save/restore
// layer procs.
canvas_push_layer :: canvas_save_layer
canvas_pop_layer :: canvas_restore_layer

