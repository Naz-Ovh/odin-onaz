#+build !js
// Tests for canvas.copy_rect_pixels covering aligned, unaligned, large
// (>8 MiB) copies, same-buffer overlaps, and clipped/bad rects.
package canvas

import "core:testing"

@(private)
copy_rect_scalar :: proc(src, dst: []u32, sstride, dstride: int, sr, dr: Rect) {
	w := min(sr.w, dr.w)
	h := min(sr.h, dr.h)
	same := raw_data(src) == raw_data(dst)
	reverse := same && dr.y > sr.y
	for step in 0 ..< int(h) {
		row := int(h) - 1 - step if reverse else step
		so := (int(sr.y) + row) * sstride + int(sr.x)
		do_off := (int(dr.y) + row) * dstride + int(dr.x)
		if same && dr.y == sr.y && dr.x > sr.x {
			for x := int(w) - 1; x >= 0; x -= 1 {
				dst[do_off + x] = src[so + x]
			}
		} else {
			for x in 0 ..< int(w) {
				dst[do_off + x] = src[so + x]
			}
		}
	}
}

@(private)
fill_pattern :: proc(buf: []u32, seed: u32) {
	for &p, i in buf {
		x := u32(i) ~ seed
		x = (x ~ (x >> 16)) * 0x45d9f3b
		p = x | 0xff000000
	}
}

@(test)
test_copy_rect_pixels_small_and_overlap :: proc(t: ^testing.T) {
	W :: 64
	H :: 48
	src := make([]u32, W * H)
	defer delete(src)
	dst := make([]u32, W * H)
	defer delete(dst)
	ref := make([]u32, W * H)
	defer delete(ref)
	fill_pattern(src, 0x12345678)
	fill_pattern(dst, 0x9abcdef0)
	copy(ref, dst)

	cs := canvas_make(src, W, H, W)
	cd := canvas_make(dst, W, H, W)

	// Cross-buffer aligned and unaligned copies.
	cases := [][2]Rect{
		{{0, 0, 32, 24}, {0, 0, 32, 24}},
		{{3, 5, 29, 17}, {7, 9, 29, 17}},
		{{1, 0, 37, 13}, {5, 11, 37, 13}},
	}
	for tc in cases {
		copy_rect_pixels(&cs, &cd, tc[0], tc[1])
		copy_rect_scalar(src, ref, W, W, tc[0], tc[1])
		for i in 0 ..< len(dst) {
			if dst[i] != ref[i] {
				testing.expectf(t, false, "cross-buffer mismatch at %d", i)
				return
			}
		}
	}

	// Same-buffer overlaps: down, up, right, left, diagonal.
	overlaps := [][2]Rect{
		{{4, 4, 40, 24}, {4, 10, 40, 24}},
		{{4, 10, 40, 24}, {4, 4, 40, 24}},
		{{4, 8, 40, 12}, {9, 8, 40, 12}},
		{{9, 8, 40, 12}, {4, 8, 40, 12}},
		{{2, 2, 36, 20}, {7, 9, 36, 20}},
		{{7, 9, 36, 20}, {2, 2, 36, 20}},
	}
	for tc in overlaps {
		fill_pattern(dst, 0x55aa1133)
		copy(ref, dst)
		c := canvas_make(dst, W, H, W)
		copy_rect_pixels(&c, &c, tc[0], tc[1])
		copy_rect_scalar(ref, ref, W, W, tc[0], tc[1])
		for i in 0 ..< len(dst) {
			if dst[i] != ref[i] {
				testing.expectf(t, false, "overlap mismatch %v->%v at %d", tc[0], tc[1], i)
				return
			}
		}
	}

	// Out-of-bounds / empty rects must be ignored safely.
	copy(ref, dst)
	copy_rect_pixels(&cs, &cd, {-1, 0, 10, 10}, {0, 0, 10, 10})
	copy_rect_pixels(&cs, &cd, {0, 0, 10, 10}, {W, 0, 10, 10})
	copy_rect_pixels(&cs, &cd, {0, 0, 0, 10}, {0, 0, 0, 10})
	copy_rect_pixels(nil, &cd, {0, 0, 10, 10}, {0, 0, 10, 10})
	for i in 0 ..< len(dst) {
		if dst[i] != ref[i] {
			testing.expectf(t, false, "bad-rect mutated pixel %d", i)
			return
		}
	}
}

@(test)
test_copy_rect_pixels_large :: proc(t: ^testing.T) {
	// > 8 MiB to exercise large full-width and unaligned copies.
	W :: 1920
	H :: 1200
	total := W * H // ~9.2 MB
	src := make([]u32, total)
	defer delete(src)
	dst := make([]u32, total)
	defer delete(dst)
	fill_pattern(src, 0x01020304)
	fill_pattern(dst, 0xfedcba98)

	cs := canvas_make(src, W, H, W)
	cd := canvas_make(dst, W, H, W)

	// Full-width contiguous block fast path.
	sr_full := Rect{0, 10, W, 1140}
	dr_full := Rect{0, 40, W, 1140}
	copy_rect_pixels(&cs, &cd, sr_full, dr_full)
	for row in 0 ..< int(sr_full.h) {
		so := (int(sr_full.y) + row) * W
		do_off := (int(dr_full.y) + row) * W
		for col in 0 ..< W {
			if dst[do_off + col] != src[so + col] {
				testing.expectf(t, false, "contiguous mismatch at row=%d col=%d", row, col)
				return
			}
		}
	}

	// Unaligned src & dst widths (exercises row-by-row mem.copy path).
	fill_pattern(dst, 0xfedcba98)
	sr := Rect{3, 5, 1913, 1188}
	dr := Rect{7, 9, 1913, 1188}
	copy_rect_pixels(&cs, &cd, sr, dr)
	for row in 0 ..< int(sr.h) {
		so := (int(sr.y) + row) * W + int(sr.x)
		do_off := (int(dr.y) + row) * W + int(dr.x)
		for col in 0 ..< int(sr.w) {
			if dst[do_off + col] != src[so + col] {
				testing.expectf(t, false, "large cross-buffer mismatch at row=%d col=%d", row, col)
				return
			}
		}
	}

	// Same-buffer vertical down shift (reverse row order).
	fill_pattern(dst, 0x33445566)
	ref := make([]u32, total)
	defer delete(ref)
	copy(ref, dst)
	c := canvas_make(dst, W, H, W)
	sr2 := Rect{1, 2, 1917, 1150}
	dr2 := Rect{1, 42, 1917, 1150}
	copy_rect_pixels(&c, &c, sr2, dr2)
	copy_rect_scalar(ref, ref, W, W, sr2, dr2)
	for i in 0 ..< total {
		if dst[i] != ref[i] {
			testing.expectf(t, false, "large overlap down mismatch at %d", i)
			return
		}
	}

	// Same-buffer vertical up shift (forward row order).
	fill_pattern(dst, 0x778899aa)
	copy(ref, dst)
	copy_rect_pixels(&c, &c, dr2, sr2)
	copy_rect_scalar(ref, ref, W, W, dr2, sr2)
	for i in 0 ..< total {
		if dst[i] != ref[i] {
			testing.expectf(t, false, "large overlap up mismatch at %d", i)
			return
		}
	}
}
