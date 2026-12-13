// Adapted from opaste (clipboard-manager/src/render/canvas.odin); see README.md.
package canvas

// Color is a premultiplied ARGB pixel.
Color :: distinct u32
// Rect describes a pixel rectangle.
Rect :: struct {
	x, y, w, h: i32,
}
// Canvas describes a pixel buffer and its clip. The first five
// fields are the original layout; everything after clip is added
// state for transforms (C1), the scanline rasterizer (C2),
// damage reporting, blend/alpha state and the clip-mask stack
// (C5; see blend.odin/clip.odin). All of it is zero-value valid:
// blend zero is Source_Over, an unset alpha reads as 255,
// a nil mask is rect-only. canvas_make sets the identity transform;
// scratch_cells and damage stay nil-unless-set (see raster.odin).
Canvas :: struct {
	pixels:                []u32,
	width, height, stride: i32,
	clip:                  Rect,
	transform:             Affine,
	transform_stack:       [TRANSFORM_STACK_MAX]Affine,
	transform_depth:       int,
	transform_set:         bool,
	damage:                ^Damage,
	scratch_cells:         []Raster_Cell,
	blend_mode:             Blend_Mode,
	global_alpha:         u8,
	global_alpha_set:     bool,
	clip_mask:            []u8,
	clip_saved:           [CLIP_STACK_MAX]Clip_Saved,
	clip_depth:           int,
	layer_saved:          [LAYER_STACK_MAX]Layer_Saved,
	layer_depth:          int,
}

// canvas_make wraps a caller-owned pixel buffer.
canvas_make :: proc(pixels: []u32, width, height, stride: i32) -> Canvas {
	assert(width >= 0 && height >= 0 && stride >= width)
	assert(i64(len(pixels)) >= i64(stride) * i64(height))
	return Canvas{
		pixels = pixels, width = width, height = height, stride = stride,
		clip = {0, 0, width, height},
		transform = AFFINE_IDENTITY, transform_set = true,
	}
}

// div255 divides a channel product by 255 with rounding.
@(private)
div255 :: proc(x: u32) -> u32 {
	x2 := x + 128
	return (x2 + (x2 >> 8)) >> 8
}

// rgba constructs a premultiplied color.
rgba :: proc(r, g, b, a: u8) -> Color {
	return Color(
		u32(a) << 24 |
		div255(u32(r) * u32(a)) << 16 |
		div255(u32(g) * u32(a)) << 8 |
		div255(u32(b) * u32(a)),
	)
}

// over composites a premultiplied source over a destination.
@(private)
over :: proc(dst, src: u32) -> u32 {
	inv := 255 - (src >> 24)
	a := (src >> 24) + div255((dst >> 24) * inv)
	r := ((src >> 16) & 255) + div255(((dst >> 16) & 255) * inv)
	g := ((src >> 8) & 255) + div255(((dst >> 8) & 255) * inv)
	b := (src & 255) + div255((dst & 255) * inv)
	return a << 24 | r << 16 | g << 8 | b
}

// scale multiplies all premultiplied channels by coverage.
@(private)
scale :: proc(color, cov: u32) -> u32 {
	return(
		div255((color >> 24) * cov) << 24 |
		div255(((color >> 16) & 255) * cov) << 16 |
		div255(((color >> 8) & 255) * cov) << 8 |
		div255((color & 255) * cov) \
	)
}

// intersect returns the intersection of two rectangles.
intersect :: proc(a, b: Rect) -> Rect {
	x0 := max(i64(a.x), i64(b.x))
	y0 := max(i64(a.y), i64(b.y))
	x1 := min(i64(a.x) + i64(max(a.w, 0)), i64(b.x) + i64(max(b.w, 0)))
	y1 := min(i64(a.y) + i64(max(a.h, 0)), i64(b.y) + i64(max(b.h, 0)))
	return {i32(x0), i32(y0), i32(max(0, x1 - x0)), i32(max(0, y1 - y0))}
}

// set_clip replaces the clip with a rectangle bounded by the canvas.
set_clip :: proc(c: ^Canvas, r: Rect) {
	c.clip = intersect(r, {0, 0, c.width, c.height})
}

// reset_clip restores the whole-canvas clip.
reset_clip :: proc(c: ^Canvas) {
	c.clip = {0, 0, c.width, c.height}
}

// clear replaces clipped pixels without blending.
clear :: proc(c: ^Canvas, color: Color) {
	r := intersect(c.clip, {0, 0, c.width, c.height})
	if r.w == 0 || r.h == 0 {
		return
	}
	if c.clip_mask != nil {
		for y in r.y ..< r.y + r.h {
			for x in r.x ..< r.x + r.w {
				cov := clip_mask_coverage(c, x, y)
				if cov == 0 {
					continue
				}
				index := int(y) * int(c.stride) + int(x)
				c.pixels[index] = over(scale(c.pixels[index], 255 - cov), scale(u32(color), cov))
			}
		}
		return
	}
	for y in r.y ..< r.y + r.h {
		row := c.pixels[int(y) * int(c.stride) + int(r.x):][:int(r.w)]
		for &pixel in row {
			pixel = u32(color)
		}
	}
}

// fill_rect composites a rectangle into the clip. With a
// non-identity canvas transform the rectangle is a user-space quad
// and fills through the scanline rasterizer; with the identity
// transform it is the exact legacy fast path.
fill_rect :: proc(c: ^Canvas, r: Rect, color: Color) {
	if c != nil && !transform_is_identity(canvas_current_transform(c)) {
		x0, y0 := f32(r.x), f32(r.y)
		x1, y1 := f32(r.x) + f32(r.w), f32(r.y) + f32(r.h)
		pts := [4][2]f32{{x0, y0}, {x1, y0}, {x1, y1}, {x0, y1}}
		fill_path_rule(c, []Path_Subpath{{points = pts[:], closed = true}}, color, .Nonzero)
		return
	}
	if !canvas_compositing_is_default(c) {
		fill_rect_paint(c, r, paint_solid(color))
		return
	}
	src := u32(color)
	a := src >> 24
	if a == 0 {
		return
	}
	bounds := intersect(intersect(r, c.clip), {0, 0, c.width, c.height})
	if bounds.w == 0 || bounds.h == 0 {
		return
	}
	for y in bounds.y ..< bounds.y + bounds.h {
		row := c.pixels[int(y) * int(c.stride) + int(bounds.x):][:int(bounds.w)]
		for &pixel in row {
			if a == 255 {
				pixel = src
			} else {
				pixel = over(pixel, src)
			}
		}
	}
}

// fill_rounded_rect composites a rectangle with antialiased circular corners.
fill_rounded_rect :: proc(c: ^Canvas, r: Rect, radius: i32, color: Color) {
	fill_rounded_rect_corners(c, r, corners_all(radius), color)
}
