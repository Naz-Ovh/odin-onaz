// Adapted from opaste (clipboard-manager/src/render/canvas.odin); see README.md.
package canvas

import "core:math"

// Color is a premultiplied ARGB pixel.
Color :: distinct u32
// Rect describes a pixel rectangle.
Rect :: struct {
	x, y, w, h: i32,
}
// Canvas describes a pixel buffer and its clip.
Canvas :: struct {
	pixels:                []u32,
	width, height, stride: i32,
	clip:                  Rect,
}

// canvas_make wraps a caller-owned pixel buffer.
canvas_make :: proc(pixels: []u32, width, height, stride: i32) -> Canvas {
	assert(width >= 0 && height >= 0 && stride >= width)
	assert(i64(len(pixels)) >= i64(stride) * i64(height))
	return Canvas{pixels, width, height, stride, {0, 0, width, height}}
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
	for y in r.y ..< r.y + r.h {
		row := c.pixels[int(y) * int(c.stride) + int(r.x):][:int(r.w)]
		for &pixel in row {
			pixel = u32(color)
		}
	}
}

// fill_rect composites a rectangle into the clip.
fill_rect :: proc(c: ^Canvas, r: Rect, color: Color) {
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
	if r.w <= 0 || r.h <= 0 || u32(color) >> 24 == 0 {
		return
	}
	rad := clamp(radius, 0, min(r.w, r.h) / 2)
	if rad == 0 {
		fill_rect(c, r, color)
		return
	}
	fill_rect(c, {r.x, r.y + rad, r.w, r.h - 2 * rad}, color)
	fill_rect(c, {r.x + rad, r.y, r.w - 2 * rad, rad}, color)
	fill_rect(c, {r.x + rad, r.y + r.h - rad, r.w - 2 * rad, rad}, color)
	bounds := intersect(intersect(r, c.clip), {0, 0, c.width, c.height})
	if bounds.w == 0 || bounds.h == 0 {
		return
	}
	for y in bounds.y ..< bounds.y + bounds.h {
		ly := y - r.y
		if ly >= rad && ly < r.h - rad {
			continue
		}
		cy := f32(rad)
		if ly >= r.h - rad {
			cy = f32(r.h - rad)
		}
		row := c.pixels[int(y) * int(c.stride) + int(bounds.x):][:int(bounds.w)]
		for &pixel, i in row {
			lx := bounds.x + i32(i) - r.x
			if lx >= rad && lx < r.w - rad {
				continue
			}
			cx := f32(rad)
			if lx >= r.w - rad {
				cx = f32(r.w - rad)
			}
			dx, dy := f32(lx) + 0.5 - cx, f32(ly) + 0.5 - cy
			coverage := clamp(f32(rad) + 0.5 - math.sqrt(dx * dx + dy * dy), 0, 1)
			cov := u32(coverage * 255 + 0.5)
			if cov > 0 {
				pixel = over(pixel, scale(u32(color), cov))
			}
		}
	}
}
