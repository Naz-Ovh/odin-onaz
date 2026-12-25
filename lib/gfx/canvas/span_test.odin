// Span kernels and rectangle/copy paths against the legacy scalar loops.
#+build !js
#+private
package canvas

import "core:testing"

@(private)
span_ref_div255 :: proc(x: u32) -> u32 {
	x2 := x + 128
	return (x2 + (x2 >> 8)) >> 8
}

@(private)
span_ref_over :: proc(dst, src: u32) -> u32 {
	inv := 255 - (src >> 24)
	a := (src >> 24) + span_ref_div255((dst >> 24) * inv)
	r := ((src >> 16) & 255) + span_ref_div255(((dst >> 16) & 255) * inv)
	g := ((src >> 8) & 255) + span_ref_div255(((dst >> 8) & 255) * inv)
	b := (src & 255) + span_ref_div255((dst & 255) * inv)
	return a << 24 | r << 16 | g << 8 | b
}

@(private)
span_ref_scale :: proc(color, cov: u32) -> u32 {
	return(
		span_ref_div255((color >> 24) * cov) << 24 |
		span_ref_div255(((color >> 16) & 255) * cov) << 16 |
		span_ref_div255(((color >> 8) & 255) * cov) << 8 |
		span_ref_div255((color & 255) * cov) \
	)
}

@(private)
span_rng_next :: proc(state: ^u32) -> u32 {
	x := state^
	x ~= x << 13
	x ~= x >> 17
	x ~= x << 5
	state^ = x
	return x
}

@(private)
span_check_same :: proc(t: ^testing.T, got, want: []u32, label: string) {
	for i in 0 ..< len(got) {
		if got[i] != want[i] {
			testing.expectf(t, false, "%s: pixel %d got 0x%08x want 0x%08x", label, i, got[i], want[i])
			return
		}
	}
	testing.expect_value(t, len(got), len(want))
}

@(private)
span_ref_fill_rect :: proc(pixels: []u32, width, height, stride: i32, clip, r: Rect, color: u32) {
	a := color >> 24
	if a == 0 {
		return
	}
	bounds := intersect(intersect(r, clip), {0, 0, width, height})
	for y in bounds.y ..< bounds.y + bounds.h {
		for x in bounds.x ..< bounds.x + bounds.w {
			index := int(y) * int(stride) + int(x)
			if a == 255 {
				pixels[index] = color
			} else {
				pixels[index] = span_ref_over(pixels[index], color)
			}
		}
	}
}

@(private)
span_ref_clear :: proc(pixels: []u32, width, height, stride: i32, clip: Rect, color: u32) {
	bounds := intersect(clip, {0, 0, width, height})
	for y in bounds.y ..< bounds.y + bounds.h {
		for x in bounds.x ..< bounds.x + bounds.w {
			pixels[int(y) * int(stride) + int(x)] = color
		}
	}
}

@(private)
span_ref_blend_bitmap :: proc(pixels: []u32, width, height, stride: i32, clip: Rect, x, y, w, h: i32, src: []u32, src_stride: i32) {
	bounds := intersect(intersect({x, y, w, h}, clip), {0, 0, width, height})
	for py in bounds.y ..< bounds.y + bounds.h {
		for px in bounds.x ..< bounds.x + bounds.w {
			di := int(py) * int(stride) + int(px)
			si := int(py - y) * int(src_stride) + int(px - x)
			s := src[si]
			a := s >> 24
			if a == 255 {
				pixels[di] = s
			} else if a != 0 {
				pixels[di] = span_ref_over(pixels[di], s)
			}
		}
	}
}

// test_span_kernels_widths_alignments compares the span wrappers
// against scalar reference loops for widths 0..80 at 16 pixel alignments.
@(test)
test_span_kernels_widths_alignments :: proc(t: ^testing.T) {
	state: u32 = 0x1234567
	MAGIC :: u32(0xdeadbeef)
	backs: [2][16 + 80 + 16]u32
	for align in 0 ..< 16 {
		for w in 0 ..= 80 {
			color := span_rng_next(&state)
			// Use valid premultiplied and arbitrary colours across iterations.
			if (align + w) & 1 == 0 {
				color = u32(rgba(u8(span_rng_next(&state)), u8(span_rng_next(&state)), u8(span_rng_next(&state)), u8(span_rng_next(&state))))
			}
			// solid fill
			for i in 0 ..< len(backs[0]) {
				backs[0][i] = MAGIC + u32(i)
				backs[1][i] = MAGIC + u32(i)
			}
			got := backs[0][align:][:w]
			want := backs[1][align:][:w]
			span_fill_solid(got, color)
			for &pixel in want {
				pixel = color
			}
			span_check_same(t, backs[0][:], backs[1][:], "solid guards/active")
			// translucent const fill
			for i in 0 ..< len(backs[0]) {
				backs[0][i] = span_rng_next(&state)
				backs[1][i] = backs[0][i]
			}
			span_fill_over(got, color)
			for &pixel in want {
				pixel = span_ref_over(pixel, color)
			}
			span_check_same(t, backs[0][:], backs[1][:], "over const guards/active")
			// per-pixel translucent blend
			for i in 0 ..< len(backs[0]) {
				backs[0][i] = span_rng_next(&state)
				backs[1][i] = backs[0][i]
			}
			src_buf: [16 + 80 + 16]u32
			for &pixel in src_buf {
				pixel = span_rng_next(&state)
			}
			src_slice := src_buf[align:][:w]
			span_blend_over(got, src_slice)
			for i in 0 ..< w {
				dst := want[i]
				s := src_slice[i]
				a := s >> 24
				if a == 255 {
					want[i] = s
				} else if a != 0 {
					want[i] = span_ref_over(dst, s)
				}
			}
			span_check_same(t, backs[0][:], backs[1][:], "blend over guards/active")
		}
	}
}

// test_span_all_alphas checks every alpha 0..255 against the scalar
// over/scale arithmetic with random colours and destinations.
@(test)
test_span_all_alphas :: proc(t: ^testing.T) {
	state: u32 = 0x9e3779b9
	for alpha in 0 ..= 255 {
		color := (u32(alpha) << 24) | (span_rng_next(&state) & 0x00ffffff)
		dst: [81]u32
		want: [81]u32
		for i in 0 ..< 81 {
			dst[i] = span_rng_next(&state)
			want[i] = dst[i]
		}
		span_fill_over(dst[:], color)
		for &pixel in want {
			pixel = span_ref_over(pixel, color)
		}
		span_check_same(t, dst[:], want[:], "all alphas const over")
		src: [81]u32
		for i in 0 ..< 81 {
			src[i] = (u32(alpha) << 24) | (span_rng_next(&state) & 0x00ffffff)
		}
		for i in 0 ..< 81 {
			dst[i] = span_rng_next(&state)
			want[i] = dst[i]
		}
		span_blend_over(dst[:], src[:])
		for i in 0 ..< 81 {
			a := src[i] >> 24
			if a == 255 {
				want[i] = src[i]
			} else if a != 0 {
				want[i] = span_ref_over(want[i], src[i])
			}
		}
		span_check_same(t, dst[:], want[:], "all alphas blend over")
		if (alpha & 3) == 0 {
			s := span_ref_scale(color, u32(alpha))
			testing.expect_value(t, s, scale(color, u32(alpha)))
		}
	}
}

// test_fill_rect_clear_guard_clips compares fill_rect and clear with
// reference loops across random clips, strides and guard pixels.
@(test)
test_fill_rect_clear_guard_clips :: proc(t: ^testing.T) {
	state: u32 = 0xa5a5f00d
	GUARD :: u32(0xdeadbeef)
	for iter in 0 ..< 160 {
		width := i32(span_rng_next(&state) % 25)
		height := i32(span_rng_next(&state) % 25)
		stride := width + i32(span_rng_next(&state) % 7)
		buf_a := make([]u32, int(stride) * int(height) + 16)
		defer delete(buf_a)
		buf_b := make([]u32, len(buf_a))
		defer delete(buf_b)
		for i in 0 ..< len(buf_a) {
			buf_a[i] = GUARD
			buf_b[i] = GUARD
		}
		canvas_pixels := buf_a[8:][:int(stride) * int(height)]
		ref_pixels := buf_b[8:][:int(stride) * int(height)]
		for i in 0 ..< len(canvas_pixels) {
			p := span_rng_next(&state)
			canvas_pixels[i] = p
			ref_pixels[i] = p
		}
		c := canvas_make(canvas_pixels, width, height, stride)
		cx := i32(span_rng_next(&state) % 30) - 5
		cy := i32(span_rng_next(&state) % 30) - 5
		cw := i32(span_rng_next(&state) % 30) - 4
		ch := i32(span_rng_next(&state) % 30) - 4
		clip := Rect{cx, cy, cw, ch}
		set_clip(&c, clip)
		effective_clip := c.clip
		rx := i32(span_rng_next(&state) % 30) - 5
		ry := i32(span_rng_next(&state) % 30) - 5
		rw := i32(span_rng_next(&state) % 30) - 4
		rh := i32(span_rng_next(&state) % 30) - 4
		color := span_rng_next(&state)
		if iter & 1 == 0 {
			color = u32(rgba(u8(span_rng_next(&state)), u8(span_rng_next(&state)), u8(span_rng_next(&state)), u8(span_rng_next(&state))))
		}
		if iter % 3 == 0 {
			// clear ignores source alpha and writes the raw colour
			clear(&c, Color(color))
			span_ref_clear(ref_pixels, width, height, stride, effective_clip, color)
		} else {
			fill_rect(&c, {rx, ry, rw, rh}, Color(color))
			span_ref_fill_rect(ref_pixels, width, height, stride, effective_clip, {rx, ry, rw, rh}, color)
		}
		span_check_same(t, buf_a[:], buf_b[:], "fill/clear guards+clip")
		for i in 0 ..< 8 {
			testing.expect_value(t, buf_a[i], GUARD)
		}
		for i in len(buf_a) - 8 ..< len(buf_a) {
			testing.expect_value(t, buf_a[i], GUARD)
		}
	}
}

// test_fill_rect_widths_alignments checks the rectangle path for every
// width 0..80 and all 16 x alignments against the reference loop.
@(test)
test_fill_rect_widths_alignments :: proc(t: ^testing.T) {
	state: u32 = 0xfeedbeef
	GUARD :: u32(0xabcdef01)
	W :: 96
	H :: 3
	STRIDE :: 100
	for align in 0 ..< 16 {
		for w in 0 ..= 80 {
			buf_a: [STRIDE * H + 4]u32
			buf_b: [STRIDE * H + 4]u32
			for i in 0 ..< len(buf_a) {
				buf_a[i] = GUARD
				buf_b[i] = GUARD
			}
			for y in 0 ..< H {
				for x in 0 ..< W {
					p := span_rng_next(&state)
					buf_a[y * STRIDE + x] = p
					buf_b[y * STRIDE + x] = p
				}
			}
			ca := canvas_make(buf_a[:], W, H, STRIDE)
			color := u32(rgba(u8(span_rng_next(&state)), u8(span_rng_next(&state)), u8(span_rng_next(&state)), u8(span_rng_next(&state))))
			if (align + w) & 1 == 0 {
				color |= 0xff000000
			}
			clip := Rect{i32(align), 0, i32(w), H}
			fill_rect(&ca, clip, Color(color))
			span_ref_fill_rect(buf_b[:], W, H, STRIDE, ca.clip, clip, color)
			span_check_same(t, buf_a[:], buf_b[:], "fill_rect widths/align")
			testing.expect_value(t, buf_a[STRIDE * H], GUARD)
		}
	}
}

// test_nondefault_paths_still_slow verifies clip mask, global alpha,
// blend mode and transform choices still route away from the spans.
@(test)
test_nondefault_paths_still_slow :: proc(t: ^testing.T) {
	pixels: [64]u32
	c := canvas_make(pixels[:], 8, 8, 8)
	clear(&c, Color(0xff0000ff))
	// clip mask: half the row masked out must stay untouched
	mask: [64]u8
	for y in 0 ..< 8 {
		for x in 0 ..< 8 {
			mask[y * 8 + x] = 0 if x < 4 else 255
		}
	}
	c.clip_mask = mask[:]
	fill_rect(&c, {0, 0, 8, 8}, Color(0xffff0000))
	testing.expect_value(t, pixels[0], u32(0xff0000ff))
	testing.expect_value(t, pixels[7], u32(0xffff0000))
	c.clip_mask = nil
	// global alpha 0 paints nothing
	clear(&c, Color(0xff0000ff))
	canvas_set_global_alpha(&c, 0)
	fill_rect(&c, {0, 0, 8, 8}, Color(0xffff0000))
	testing.expect_value(t, pixels[0], u32(0xff0000ff))
	canvas_reset_global_alpha(&c)
	// Clear blend mode clears the rectangle
	canvas_set_blend_mode(&c, .Clear)
	fill_rect(&c, {2, 2, 4, 4}, Color(0xffff0000))
	testing.expect_value(t, pixels[3 * 8 + 3], u32(0))
	testing.expect_value(t, pixels[0], u32(0xff0000ff))
	canvas_set_blend_mode(&c, .Source_Over)
	// Transform routes fill_rect through the rasterizer
	clear(&c, Color(0xff000000))
	canvas_translate(&c, 2, 1)
	fill_rect(&c, {0, 0, 2, 2}, Color(0xffffffff))
	testing.expect_value(t, pixels[1 * 8 + 2], u32(0xffffffff))
	testing.expect_value(t, pixels[0], u32(0xff000000))
}

// test_blend_bitmap_mixed_guard compares mixed-alpha rows, clipping,
// strides, guards and overlapping buffers with the legacy loop.
@(test)
test_blend_bitmap_mixed_guard :: proc(t: ^testing.T) {
	state: u32 = 0x13579bdf
	GUARD :: u32(0x12345678)
	for iter in 0 ..< 120 {
		_ = iter
		width := i32(span_rng_next(&state) % 20)
		height := i32(span_rng_next(&state) % 20)
		stride := width + i32(span_rng_next(&state) % 5)
		buf_a := make([]u32, len = int(stride) * int(height) + 10)
		defer delete(buf_a)
		buf_b := make([]u32, len = len(buf_a))
		defer delete(buf_b)
		for i in 0 ..< len(buf_a) {
			buf_a[i] = GUARD
			buf_b[i] = GUARD
		}
		cp := buf_a[4:][:int(stride) * int(height)]
		rp := buf_b[4:][:int(stride) * int(height)]
		for i in 0 ..< len(cp) {
			p := span_rng_next(&state)
			cp[i] = p
			rp[i] = p
		}
		c := canvas_make(cp, width, height, stride)
		clip := Rect{i32(span_rng_next(&state) % 24) - 4, i32(span_rng_next(&state) % 24) - 4, i32(span_rng_next(&state) % 22) - 3, i32(span_rng_next(&state) % 22) - 3}
		set_clip(&c, clip)
		sw := i32(span_rng_next(&state) % 20)
		sh := i32(span_rng_next(&state) % 20)
		sstride := sw + i32(span_rng_next(&state) % 4)
		src := make([]u32, int(sstride) * int(sh))
		defer delete(src)
		for i in 0 ..< len(src) {
			p := span_rng_next(&state)
			switch i % 4 {
			case 0:
				p = p & 0x00ffffff
			case 1:
				p = 0xff000000 | p & 0x00ffffff
			}
			src[i] = p
		}
		sx := i32(span_rng_next(&state) % 20) - 4
		sy := i32(span_rng_next(&state) % 20) - 4
		blend_bitmap(&c, sx, sy, src, sw, sh, sstride)
		span_ref_blend_bitmap(rp, width, height, stride, c.clip, sx, sy, sw, sh, src, sstride)
		span_check_same(t, buf_a[:], buf_b[:], "blend_bitmap guards")
	}
	// Overlapping source and destination in one buffer.
	back_a: [128]u32
	back_b: [128]u32
	for i in 0 ..< 128 {
		back_a[i] = span_rng_next(&state)
		back_b[i] = back_a[i]
	}
	ca := canvas_make(back_a[:], 16, 8, 16)
	cb := canvas_make(back_b[:], 16, 8, 16)
	for offset in ([4]int{1, 4, 16, 20}) {
		// run from fresh copies each offset
		for i in 0 ..< 128 {
			back_a[i] = span_rng_next(&state)
			back_b[i] = back_a[i]
		}
		src_a := back_a[offset:][:64]
		src_b := back_b[offset:][:64]
		blend_bitmap(&ca, 0, 0, src_a, 8, 4, 8)
		span_ref_blend_bitmap(back_b[:], 16, 8, 16, cb.clip, 0, 0, 8, 4, src_b, 8)
		span_check_same(t, back_a[:], back_b[:], "blend_bitmap overlap")
	}
}

// test_span_direct_kernels calls every 128-bit and AVX2 kernel directly
// against the scalar loops for widths 0..80 at all 16 alignments.
@(test)
test_span_direct_kernels :: proc(t: ^testing.T) {
	state: u32 = 0x42424242
	has_avx2 := span_cpu_has_avx2()
	for align in 0 ..< 16 {
		for w in 0 ..= 80 {
			color := span_rng_next(&state)
			got_buf: [16 + 80 + 16]u32
			want_buf: [16 + 80 + 16]u32
			src_buf: [16 + 80 + 16]u32
			for i in 0 ..< len(got_buf) {
				got_buf[i] = span_rng_next(&state)
				want_buf[i] = got_buf[i]
				src_buf[i] = span_rng_next(&state)
			}
			got := got_buf[align:][:w]
			want := want_buf[align:][:w]
			src := src_buf[align:][:w]
			// solid fill kernels
			for i in 0 ..< len(got_buf) {
				got_buf[i] = u32(i) * 0x9e3779b9
				want_buf[i] = got_buf[i]
			}
			fill_solid_vec4(got, color)
			for &pixel in want {
				pixel = color
			}
			span_check_same(t, got_buf[:], want_buf[:], "vec4 solid")
			if has_avx2 {
				when ODIN_ARCH == .amd64 {
					for i in 0 ..< len(got_buf) {
						got_buf[i] = u32(i) * 0x9e3779b9
						want_buf[i] = got_buf[i]
					}
					fill_solid_vec8(got, color)
					for &pixel in want {
						pixel = color
					}
					span_check_same(t, got_buf[:], want_buf[:], "vec8 solid")
				}
			}
			// non-temporal solid kernels
			for i in 0 ..< len(got_buf) {
				got_buf[i] = u32(i) * 0x85ebca6b
				want_buf[i] = got_buf[i]
			}
			fill_solid_stream_vec4(got, color)
			span_sfence()
			for &pixel in want {
				pixel = color
			}
			span_check_same(t, got_buf[:], want_buf[:], "stream vec4")
			if has_avx2 {
				when ODIN_ARCH == .amd64 {
					for i in 0 ..< len(got_buf) {
						got_buf[i] = u32(i) * 0x85ebca6b
						want_buf[i] = got_buf[i]
					}
					fill_solid_stream_vec8(got, color)
					span_sfence()
					for &pixel in want {
						pixel = color
					}
					span_check_same(t, got_buf[:], want_buf[:], "stream vec8")
				}
			}
			// constant translucent fill kernels
			for i in 0 ..< len(got_buf) {
				got_buf[i] = span_rng_next(&state)
				want_buf[i] = got_buf[i]
			}
			fill_over_const_vec4(got, color)
			for &pixel in want {
				pixel = span_ref_over(pixel, color)
			}
			span_check_same(t, got_buf[:], want_buf[:], "vec4 over")
			if has_avx2 {
				when ODIN_ARCH == .amd64 {
					for i in 0 ..< len(got_buf) {
						got_buf[i] = span_rng_next(&state)
						want_buf[i] = got_buf[i]
					}
					fill_over_const_vec8(got, color)
					for &pixel in want {
						pixel = span_ref_over(pixel, color)
					}
					span_check_same(t, got_buf[:], want_buf[:], "vec8 over")
				}
			}
			// per-pixel translucent blend kernels
			for i in 0 ..< len(got_buf) {
				got_buf[i] = span_rng_next(&state)
				want_buf[i] = got_buf[i]
			}
			blend_over_vec4(got, src)
			for i in 0 ..< w {
				a := src[i] >> 24
				if a == 255 {
					want[i] = src[i]
				} else if a != 0 {
					want[i] = span_ref_over(want[i], src[i])
				}
			}
			span_check_same(t, got_buf[:], want_buf[:], "vec4 blend")
			if has_avx2 {
				when ODIN_ARCH == .amd64 {
					for i in 0 ..< len(got_buf) {
						got_buf[i] = span_rng_next(&state)
						want_buf[i] = got_buf[i]
					}
					blend_over_vec8(got, src)
					for i in 0 ..< w {
						a := src[i] >> 24
						if a == 255 {
							want[i] = src[i]
						} else if a != 0 {
							want[i] = span_ref_over(want[i], src[i])
						}
					}
					span_check_same(t, got_buf[:], want_buf[:], "vec8 blend")
				}
			}
		}
	}
}
