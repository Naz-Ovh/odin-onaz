// Clipping beyond rectangles for onaz:gfx/canvas (C5): a clip
// stack whose mask levels are 8-bit coverage masks intersected
// with the level below, plus the legacy rectangle fast path.
//
// Effective clip = canvas rect clip (c.clip, the legacy path)
// intersected with the active mask when one is installed. With
// no mask installed every proc behaves exactly as before.
//
// Masks are caller-owned, packed canvas-sized (index
// y*width+x, length at least width*height), and supplied at
// setup or push time: painting never allocates. Pushing a mask
// consumes the caller's buffer as the new active level
// (intersection writes into it in place); the previous level's
// buffer is kept on the canvas stack and becomes active again
// on pop, so every pushed buffer must stay valid while pushed.
// A zero Canvas has no mask and an empty stack.
package canvas

// CLIP_STACK_MAX bounds nested clip pushes (mask and rect).
CLIP_STACK_MAX :: 32

// Clip_Saved is one stack frame: the mask and rect clip that a
// push replaced.
Clip_Saved :: struct {
	mask: []u8,
	rect: Rect,
}

// canvas_clip_mask returns the active clip mask (nil = rect only).
canvas_clip_mask :: proc(c: ^Canvas) -> []u8 {
	if c == nil {
		return nil
	}
	return c.clip_mask
}

// clip_mask_usable reports whether mask can serve as a
// canvas-sized packed clip mask for c.
@(private)
clip_mask_usable :: proc(c: ^Canvas, mask: []u8) -> bool {
	if c == nil || c.width <= 0 || c.height <= 0 {
		return false
	}
	return i64(len(mask)) >= i64(c.width) * i64(c.height)
}

// canvas_set_clip_mask installs a caller-filled coverage mask as
// the base clip level (stack cleared). False leaves state
// untouched. The mask is borrowed: keep it valid, and keep its
// contents stable, while installed.
@(require_results)
canvas_set_clip_mask :: proc(c: ^Canvas, mask: []u8) -> bool {
	if !clip_mask_usable(c, mask) {
		return false
	}
	c.clip_mask = mask
	c.clip_depth = 0
	return true
}

// canvas_clear_clip_mask removes the mask and the whole stack,
// leaving the rectangle clip in effect.
canvas_clear_clip_mask :: proc(c: ^Canvas) {
	if c == nil {
		return
	}
	c.clip_mask = nil
	c.clip_depth = 0
}

// canvas_clip_reset restores the full clip: whole-canvas rect,
// no mask, empty stack.
canvas_clip_reset :: proc(c: ^Canvas) {
	if c == nil {
		return
	}
	reset_clip(c)
	c.clip_mask = nil
	c.clip_depth = 0
}

// canvas_clip_depth returns the current clip stack depth.
canvas_clip_depth :: proc(c: ^Canvas) -> int {
	if c == nil {
		return 0
	}
	return c.clip_depth
}

// clip_push_mask pushes a caller coverage mask: the new active
// mask is the intersection (per-pixel coverage product, rounded
// via div255) of the previous active mask (or all-255 when none)
// with mask, written into mask itself. False on a bad mask or a
// full stack (no state change).
@(require_results)
canvas_push_clip_mask :: proc(c: ^Canvas, mask: []u8) -> bool {
	if !clip_mask_usable(c, mask) || c.clip_depth >= CLIP_STACK_MAX {
		return false
	}
	count := int(c.width) * int(c.height)
	if c.clip_mask != nil {
		prev := c.clip_mask
		for i in 0 ..< count {
			mask[i] = u8(div255(u32(mask[i]) * u32(prev[i])))
		}
	}
	c.clip_saved[c.clip_depth] = Clip_Saved{mask = c.clip_mask, rect = c.clip}
	c.clip_depth += 1
	c.clip_mask = mask
	return true
}

// canvas_push_clip_rect pushes the intersection of the current
// rectangle clip with r (the mask, if any, is unchanged and
// still applies). False when the stack is full.
@(require_results)
canvas_push_clip_rect :: proc(c: ^Canvas, r: Rect) -> bool {
	if c == nil || c.clip_depth >= CLIP_STACK_MAX {
		return false
	}
	c.clip_saved[c.clip_depth] = Clip_Saved{mask = c.clip_mask, rect = c.clip}
	c.clip_depth += 1
	c.clip = intersect(intersect(c.clip, r), {0, 0, c.width, c.height})
	return true
}

// canvas_pop_clip restores the mask and rect clip saved by the
// most recent push. False (no change) when the stack is empty.
@(require_results)
canvas_pop_clip :: proc(c: ^Canvas) -> bool {
	if c == nil || c.clip_depth <= 0 {
		return false
	}
	c.clip_depth -= 1
	saved := c.clip_saved[c.clip_depth]
	c.clip_mask = saved.mask
	c.clip = saved.rect
	return true
}

// clip_push_mask / clip_pop are short aliases matching the
// canvas_push/canvas_pop transform naming.
canvas_push_clip :: canvas_push_clip_mask
clip_pop :: canvas_pop_clip

// clip_rasterize_mask zeroes mask and rasterizes coverage into
// it (packed, canvas-sized) for an emit source over bounds.
@(private)
clip_clear_mask :: proc(c: ^Canvas, mask: []u8) {
	count := int(c.width) * int(c.height)
	for i in 0 ..< count {
		mask[i] = 0
	}
}

// canvas_clip_path pushes a path clip: subpaths (user space,
// current transform) are rasterized as coverage into the
// caller-supplied mask, which becomes the new active level
// intersected with the previous clip. False on a bad mask, a
// non-finite transform or a full stack.
@(require_results)
canvas_clip_path :: proc(c: ^Canvas, subpaths: []Path_Subpath, rule: Fill_Rule, mask: []u8) -> bool {
	if c == nil || !clip_mask_usable(c, mask) {
		return false
	}
	transform := canvas_current_transform(c)
	if !transform_is_finite(transform) {
		return false
	}
	clip_clear_mask(c, mask)
	bounds, has := subpaths_device_bounds(c, transform, subpaths, 1)
	if has && bounds.w > 0 && bounds.h > 0 {
		ctx := Raster_Paint_Ctx{paint = paint_solid(Color(0xffffffff)), mask = mask}
		src := Raster_Subpaths_Source{subpaths = subpaths, transform = transform}
		raster_fill(c, bounds, &ctx, rule, raster_emit_subpaths, &src)
	}
	return canvas_push_clip_mask(c, mask)
}

// canvas_clip_path_builder is canvas_clip_path for a
// Path_Builder, flattening curves to tolerance device pixels.
@(require_results)
canvas_clip_path_builder :: proc(c: ^Canvas, b: ^Path_Builder, rule: Fill_Rule, mask: []u8, tolerance: f32 = PATH_DEFAULT_TOLERANCE) -> bool {
	if c == nil || b == nil || !clip_mask_usable(c, mask) {
		return false
	}
	transform := canvas_current_transform(c)
	if !transform_is_finite(transform) {
		return false
	}
	clip_clear_mask(c, mask)
	lo, hi, ok := path_builder_bounds(b, transform)
	if ok {
		bounds := shape_bounds(c, lo[0] - 1, lo[1] - 1, hi[0] + 1, hi[1] + 1)
		if bounds.w > 0 && bounds.h > 0 {
			ctx := Raster_Paint_Ctx{paint = paint_solid(Color(0xffffffff)), mask = mask}
			src := Raster_Builder_Source{builder = b, transform = transform, tolerance = tolerance}
			raster_fill(c, bounds, &ctx, rule, raster_emit_builder, &src)
		}
	}
	return canvas_push_clip_mask(c, mask)
}

