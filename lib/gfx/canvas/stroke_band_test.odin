// Banded stroke/fill loops (PF1): each optimized proc is compared
// byte-for-byte against a verbatim copy of its previous full-scan
// implementation (the ref_* procs below) over many sizes, radii,
// widths, offsets, clips, blend modes and transforms. The bench at
// the bottom times the reference against the current proc.
#+build !js
#+private
package canvas

import "core:fmt"
import "core:math"
import "core:testing"
import "core:time"

// ---- reference copies of the previous full-rectangle scans ----

ref_stroke_rounded_rect_corners :: proc(c: ^Canvas, r: Rect, radii: Corner_Radii, width: i32, color: Color) {
	if r.w <= 0 || r.h <= 0 || width <= 0 || u32(color) >> 24 == 0 {
		return
	}
	corners := clamped_corners(r, radii)
	bounds := shape_bounds(
		c,
		f32(r.x) - 1,
		f32(r.y) - 1,
		f32(r.x) + f32(r.w) + 1,
		f32(r.y) + f32(r.h) + 1,
	)
	for y in bounds.y ..< bounds.y + bounds.h {
		for x in bounds.x ..< bounds.x + bounds.w {
			sd := corners_sd(f32(x) + 0.5, f32(y) + 0.5, r, corners)
			coverage := clamp(0.5 - sd, 0, 1) - clamp(0.5 - (sd + f32(width)), 0, 1)
			shape_blend(c, x, y, color, coverage)
		}
	}
}

ref_stroke_polyline :: proc(c: ^Canvas, points: [][2]f32, width: f32, color: Color, closed := false) {
	if len(points) < 2 || width <= 0 || u32(color) >> 24 == 0 {
		return
	}
	x0, y0, x1, y1 := points[0][0], points[0][1], points[0][0], points[0][1]
	for p in points[1:] {
		x0, y0 = min(x0, p[0]), min(y0, p[1])
		x1, y1 = max(x1, p[0]), max(y1, p[1])
	}
	pad := width / 2 + 1
	bounds := shape_bounds(c, x0 - pad, y0 - pad, x1 + pad, y1 + pad)
	for y in bounds.y ..< bounds.y + bounds.h {
		for x in bounds.x ..< bounds.x + bounds.w {
			distance := segment_distance(f32(x) + 0.5, f32(y) + 0.5, points[0], points[1])
			for i in 1 ..< len(points) - 1 {
				distance = min(
					distance,
					segment_distance(f32(x) + 0.5, f32(y) + 0.5, points[i], points[i + 1]),
				)
			}
			if closed {
				distance = min(
					distance,
					segment_distance(
						f32(x) + 0.5,
						f32(y) + 0.5,
						points[len(points) - 1],
						points[0],
					),
				)
			}
			shape_blend(c, x, y, color, 0.5 - (distance - width / 2))
		}
	}
}

ref_stroke_circle :: proc(c: ^Canvas, cx, cy, radius, width: f32, color: Color) {
	if radius < 0 || width <= 0 || u32(color) >> 24 == 0 {
		return
	}
	pad := radius + width / 2 + 1
	bounds := shape_bounds(c, cx - pad, cy - pad, cx + pad, cy + pad)
	for y in bounds.y ..< bounds.y + bounds.h {
		for x in bounds.x ..< bounds.x + bounds.w {
			dx, dy := f32(x) + 0.5 - cx, f32(y) + 0.5 - cy
			sd := abs(math.sqrt(dx * dx + dy * dy) - radius) - width / 2
			shape_blend(c, x, y, color, 0.5 - sd)
		}
	}
}

ref_fill_circle :: proc(c: ^Canvas, cx, cy, radius: f32, color: Color) {
	if radius <= 0 || u32(color) >> 24 == 0 {
		return
	}
	if c != nil && !transform_is_identity(canvas_current_transform(c)) {
		pts: [64][2]f32
		for i in 0 ..< len(pts) {
			angle := f32(math.TAU) * f32(i) / f32(len(pts))
			pts[i] = {cx + radius * math.cos(angle), cy + radius * math.sin(angle)}
		}
		fill_path_rule(c, []Path_Subpath{{points = pts[:], closed = true}}, color, .Nonzero)
		return
	}
	pad := radius + 1
	bounds := shape_bounds(c, cx - pad, cy - pad, cx + pad, cy + pad)
	for y in bounds.y ..< bounds.y + bounds.h {
		for x in bounds.x ..< bounds.x + bounds.w {
			dx, dy := f32(x) + 0.5 - cx, f32(y) + 0.5 - cy
			shape_blend(c, x, y, color, 0.5 - (math.sqrt(dx * dx + dy * dy) - radius))
		}
	}
}

ref_fill_triangle :: proc(c: ^Canvas, a, b, p: [2]f32, color: Color) {
	if u32(color) >> 24 == 0 {
		return
	}
	if c != nil && !transform_is_identity(canvas_current_transform(c)) {
		pts := [3][2]f32{a, b, p}
		fill_path_rule(c, []Path_Subpath{{points = pts[:], closed = true}}, color, .Nonzero)
		return
	}
	area := (b[0] - a[0]) * (p[1] - a[1]) - (b[1] - a[1]) * (p[0] - a[0])
	if area == 0 {
		return
	}
	bounds := shape_bounds(
		c,
		min(a[0], b[0], p[0]) - 1,
		min(a[1], b[1], p[1]) - 1,
		max(a[0], b[0], p[0]) + 1,
		max(a[1], b[1], p[1]) + 1,
	)
	vertices := [3][2]f32{a, b, p}
	for y in bounds.y ..< bounds.y + bounds.h {
		for x in bounds.x ..< bounds.x + bounds.w {
			px, py := f32(x) + 0.5, f32(y) + 0.5
			distance := segment_distance(px, py, a, b)
			inside := true
			for i in 0 ..< 3 {
				v, w := vertices[i], vertices[(i + 1) % 3]
				distance = min(distance, segment_distance(px, py, v, w))
				cross := (w[0] - v[0]) * (py - v[1]) - (w[1] - v[1]) * (px - v[0])
				if cross * area < 0 {
					inside = false
				}
			}
			if inside {
				distance = -distance
			}
			shape_blend(c, x, y, color, 0.5 - distance)
		}
	}
}

// ---- shared comparison harness ----

// band_pattern fills a buffer with a deterministic non-uniform
// opaque background so double-painting a pixel changes its value.
band_pattern :: proc(pixels: []u32) {
	for i in 0 ..< len(pixels) {
		pixels[i] = 0xff000000 | u32(i % 251) << 16 | u32((i * 7) % 241) << 8 | u32((i * 13) % 239)
	}
}

// band_setup applies the scenario indexed by n to a fresh canvas:
// n%7 picks blend/alpha/transform/mask state, (n/7)%5 the clip
// (plain, inset, negative-origin, one pushed rect, two nested).
band_setup :: proc(c: ^Canvas, n: i32, mask: []u8) {
	switch n % 7 {
	case 1:
		canvas_set_blend_mode(c, .Plus)
	case 2:
		canvas_set_blend_mode(c, .Multiply)
	case 3:
		canvas_set_global_alpha(c, 90)
	case 4:
		canvas_translate(c, 3, 2)
		canvas_scale(c, 1.5, 0.75)
	case 5:
		for i in 0 ..< len(mask) {
			mask[i] = u8((i * 37 + 11) % 256)
		}
		_ = canvas_set_clip_mask(c, mask)
	case 6:
		canvas_set_blend_mode(c, .Destination_Out)
		canvas_set_global_alpha(c, 200)
	}
	switch (n / 7) % 5 {
	case 1:
		set_clip(c, {1, 1, max(0, c.width - 2), max(0, c.height - 2)})
	case 2:
		set_clip(c, {-2, c.height / 3, c.width, c.height / 2 + 1})
	case 3:
		_ = canvas_push_clip_rect(c, {c.width / 4, 1, max(0, c.width / 2), max(0, c.height - 2)})
	case 4:
		_ = canvas_push_clip_rect(c, {0, 0, max(0, c.width - 3), max(0, c.height - 3)})
		_ = canvas_push_clip_rect(c, {2, 2, max(0, c.width / 2), max(0, c.height / 2)})
	}
}

// band_equal reports byte-for-byte equality, printing the first
// differing index.
band_equal :: proc(a, b: []u32) -> bool {
	if len(a) != len(b) {
		fmt.eprintf("band: length %d vs %d\n", len(a), len(b))
		return false
	}
	for i in 0 ..< len(a) {
		if a[i] != b[i] {
			fmt.eprintf("band: first diff at %d: %08x vs %08x\n", i, a[i], b[i])
			return false
		}
	}
	return true
}

band_color :: proc(n: i32) -> Color {
	colors := [4]Color{0xffffffff, rgba(255, 64, 32, 128), 0xffff0000, rgba(16, 224, 255, 77)}
	return colors[int(n % 4)]
}

band_rand :: proc(state: ^u32, limit: i32) -> i32 {
	state^ = state^ * 1664525 + 1013904223
	return i32((state^ >> 16) % u32(limit))
}

// test_stroke_band_exhaustive compares the banded rounded-rect
// stroke against the old full scan: all widths/heights 1..60 with
// uniform radii across the structured sweep, per-corner radii on a
// size grid, and a pseudo-random sweep over every dimension.
@(test)
test_stroke_band_exhaustive :: proc(t: ^testing.T) {
	pa: [4624]u32
	pb: [4624]u32
	mask: [4624]u8
	case_id: i32
	offsets := [5]i32{-3, -1, 0, 1, 3}
	for w in i32(1) ..= i32(60) {
		for h in ([9]i32{1, 2, 3, 4, 7, 12, 20, 33, 60}) {
			rads := [6]i32{0, 1, (w + h) / 4, min(w, h) / 2, min(w, h) / 2 + 2, 9999}
			for rad in rads {
				for width in ([4]i32{1, 2, 4, 12}) {
					cw, ch := w + 6, h + 6
					ox := offsets[int(case_id % 5)]
					oy := offsets[int((case_id / 5) % 5)]
					ca := canvas_make(pa[:int(cw * ch)], cw, ch, cw)
					cb := canvas_make(pb[:int(cw * ch)], cw, ch, cw)
					band_pattern(pa[:int(cw * ch)])
					band_pattern(pb[:int(cw * ch)])
					band_setup(&ca, case_id, mask[:int(cw * ch)])
					band_setup(&cb, case_id, mask[:int(cw * ch)])
					color := band_color(case_id / 3)
					r := Rect{ox, oy, w, h}
					ref_stroke_rounded_rect_corners(&ca, r, corners_all(rad), width, color)
					stroke_rounded_rect_corners(&cb, r, corners_all(rad), width, color)
					if !band_equal(pa[:int(cw * ch)], pb[:int(cw * ch)]) {
						fmt.eprintf("band case %d: r=%v rad=%d width=%d color=%08x\n", case_id, r, rad, width, u32(color))
						testing.expect(t, false, "banded stroke differs (structured)")
						return
					}
					case_id += 1
				}
			}
		}
	}
	for w in ([9]i32{1, 2, 3, 5, 8, 13, 21, 34, 60}) {
		for h in ([9]i32{1, 2, 3, 5, 8, 13, 21, 34, 60}) {
			radii_sets := [5]Corner_Radii{
				{0, 0, 0, 0},
				{3, 0, 5, 1},
				{w, 1, h / 2, 2},
				{9999, 2, 3, 1},
				{min(w, h) / 2 + 3, 0, min(w, h), 4},
			}
			for radii in radii_sets {
				for width in ([4]i32{1, 2, 5, 12}) {
					cw, ch := w + 6, h + 6
					ox := offsets[int(case_id % 5)]
					oy := offsets[int((case_id / 5) % 5)]
					ca := canvas_make(pa[:int(cw * ch)], cw, ch, cw)
					cb := canvas_make(pb[:int(cw * ch)], cw, ch, cw)
					band_pattern(pa[:int(cw * ch)])
					band_pattern(pb[:int(cw * ch)])
					band_setup(&ca, case_id, mask[:int(cw * ch)])
					band_setup(&cb, case_id, mask[:int(cw * ch)])
					color := band_color(case_id / 3)
					r := Rect{ox, oy, w, h}
					ref_stroke_rounded_rect_corners(&ca, r, radii, width, color)
					stroke_rounded_rect_corners(&cb, r, radii, width, color)
					if !band_equal(pa[:int(cw * ch)], pb[:int(cw * ch)]) {
						fmt.eprintf("band corners case %d: r=%v radii=%v width=%d\n", case_id, r, radii, width)
						testing.expect(t, false, "banded stroke differs (per-corner)")
						return
					}
					case_id += 1
				}
			}
		}
	}
	state: u32 = 0x2545f491
	for iter in 0 ..< 3000 {
		w := 1 + band_rand(&state, 60)
		h := 1 + band_rand(&state, 60)
		radii := Corner_Radii{band_rand(&state, max(w, h) + 6), band_rand(&state, max(w, h) + 6), band_rand(&state, max(w, h) + 6), band_rand(&state, max(w, h) + 6)}
		if iter % 101 == 0 {
			radii.tl = 9999
		}
		width := 1 + band_rand(&state, 12)
		ox := band_rand(&state, 9) - 4
		oy := band_rand(&state, 9) - 4
		cw, ch := w + 8, h + 8
		ca := canvas_make(pa[:int(cw * ch)], cw, ch, cw)
		cb := canvas_make(pb[:int(cw * ch)], cw, ch, cw)
		band_pattern(pa[:int(cw * ch)])
		band_pattern(pb[:int(cw * ch)])
		band_setup(&ca, case_id, mask[:int(cw * ch)])
		band_setup(&cb, case_id, mask[:int(cw * ch)])
		color := band_color(case_id / 3)
		r := Rect{ox, oy, w, h}
		ref_stroke_rounded_rect_corners(&ca, r, radii, width, color)
		stroke_rounded_rect_corners(&cb, r, radii, width, color)
		if !band_equal(pa[:int(cw * ch)], pb[:int(cw * ch)]) {
			fmt.eprintf("band random iter %d: r=%v radii=%v width=%d setup=%d\n", iter, r, radii, width, case_id)
			testing.expect(t, false, "banded stroke differs (random)")
			return
		}
		case_id += 1
	}
}

// test_circle_band compares banded circle stroke/fill against the
// old full-box scans over centres, radii and widths.
@(test)
test_circle_band :: proc(t: ^testing.T) {
	pa: [1024]u32
	pb: [1024]u32
	mask: [1024]u8
	case_id: i32
	centres := [5][2]f32{{0, 0}, {5.5, 5.25}, {-2, 10}, {16, 16}, {31.5, 31.5}}
	for centre in centres {
		for rad in ([8]f32{0, 0.25, 0.5, 0.75, 1.5, 4, 9.5, 20}) {
			for width in ([5]f32{0.5, 1, 2, 5, 12}) {
				ca := canvas_make(pa[:], 32, 32, 32)
				cb := canvas_make(pb[:], 32, 32, 32)
				band_pattern(pa[:])
				band_pattern(pb[:])
				band_setup(&ca, case_id, mask[:])
				band_setup(&cb, case_id, mask[:])
				color := band_color(case_id)
				ref_stroke_circle(&ca, centre[0], centre[1], rad, width, color)
				stroke_circle(&cb, centre[0], centre[1], rad, width, color)
				if !band_equal(pa[:], pb[:]) {
					fmt.eprintf("band stroke_circle c=%v rad=%d width=%d setup=%d\n", centre, rad, width, case_id)
					testing.expect(t, false, "banded stroke_circle differs")
					return
				}
				case_id += 1
				band_pattern(pa[:])
				band_pattern(pb[:])
				band_setup(&ca, case_id, mask[:])
				band_setup(&cb, case_id, mask[:])
				color = band_color(case_id)
				ref_fill_circle(&ca, centre[0], centre[1], rad, color)
				fill_circle(&cb, centre[0], centre[1], rad, color)
				if !band_equal(pa[:], pb[:]) {
					fmt.eprintf("band fill_circle c=%v rad=%d setup=%d\n", centre, rad, case_id)
					testing.expect(t, false, "banded fill_circle differs")
					return
				}
				case_id += 1
			}
		}
	}
}

// test_polyline_band compares the banded polyline stroker against
// the old bounding-box scan.
@(test)
test_polyline_band :: proc(t: ^testing.T) {
	pa: [1296]u32
	pb: [1296]u32
	mask: [1296]u8
	p0 := [2][2]f32{{2, 5}, {28, 5}}
	p1 := [2][2]f32{{5, 2}, {5, 28}}
	p2 := [2][2]f32{{-3, -3}, {35, 20}}
	p3 := [3][2]f32{{3, 3}, {3, 25}, {26, 25}}
	p4 := [5][2]f32{{2, 18}, {10, 4}, {18, 18}, {26, 4}, {34, 18}}
	p5 := [2][2]f32{{12, 12}, {12, 12}}
	p6 := [3][2]f32{{4, 4}, {30, 6}, {8, 28}}
	p7 := [2][2]f32{{8.25, 30.5}, {30.75, 3.25}}
	case_id: i32
	for ci in 0 ..< 8 {
		pts: [][2]f32
		closed := false
		switch ci {
		case 0:
			pts = p0[:]
		case 1:
			pts = p1[:]
		case 2:
			pts = p2[:]
		case 3:
			pts = p3[:]
		case 4:
			pts = p4[:]
		case 5:
			pts = p5[:]
		case 6:
			pts = p6[:]
			closed = true
		case 7:
			pts = p7[:]
		}
		for width in ([5]f32{0.5, 1, 2, 3.5, 9}) {
			ca := canvas_make(pa[:], 36, 36, 36)
			cb := canvas_make(pb[:], 36, 36, 36)
			band_pattern(pa[:])
			band_pattern(pb[:])
			band_setup(&ca, case_id, mask[:])
			band_setup(&cb, case_id, mask[:])
			color := band_color(case_id)
			ref_stroke_polyline(&ca, pts, width, color, closed)
			stroke_polyline(&cb, pts, width, color, closed)
			if !band_equal(pa[:], pb[:]) {
				fmt.eprintf("band polyline ci=%d width=%d closed=%v setup=%d\n", ci, width, closed, case_id)
				testing.expect(t, false, "banded stroke_polyline differs")
				return
			}
			case_id += 1
		}
	}
}

// test_triangle_band compares the banded triangle fill against the
// old bounding-box scan.
@(test)
test_triangle_band :: proc(t: ^testing.T) {
	pa: [1024]u32
	pb: [1024]u32
	mask: [1024]u8
	case_id: i32
	for ci in 0 ..< 10 {
		verts: [3][2]f32
		switch ci {
		case 0:
			verts = {{1, 1}, {28, 1}, {1, 28}}
		case 1:
			verts = {{28, 28}, {2, 28}, {28, 2}}
		case 2:
			verts = {{16, 2}, {30, 30}, {2, 30}}
		case 3:
			verts = {{-5, 0}, {40, 8}, {10, 40}}
		case 4:
			verts = {{5, 5}, {12, 5}, {5, 12}}
		case 5:
			verts = {{2, 16}, {30, 16}, {16, 17}}
		case 6:
			verts = {{2, 2}, {9, 9}, {18, 18}}
		case 7:
			verts = {{0.5, 0.5}, {31.5, 0.5}, {0.5, 31.5}}
		case 8:
			verts = {{10, 30}, {30, 10}, {12, 12}}
		case 9:
			verts = {{20, 20}, {20, 20}, {20, 20}}
		}
		for rep in i32(0) ..< i32(3) {
			ca := canvas_make(pa[:], 32, 32, 32)
			cb := canvas_make(pb[:], 32, 32, 32)
			band_pattern(pa[:])
			band_pattern(pb[:])
			band_setup(&ca, case_id, mask[:])
			band_setup(&cb, case_id, mask[:])
			color := band_color(case_id + rep)
			ref_fill_triangle(&ca, verts[0], verts[1], verts[2], color)
			fill_triangle(&cb, verts[0], verts[1], verts[2], color)
			if !band_equal(pa[:], pb[:]) {
				fmt.eprintf("band triangle ci=%d setup=%d\n", ci, case_id)
				testing.expect(t, false, "banded fill_triangle differs")
				return
			}
			case_id += 1
		}
	}
}

band_time_stroke :: proc(c: ^Canvas, use_ref: bool, r: Rect, radii: Corner_Radii, width: i32, color: Color, iters: i32) -> time.Duration {
	sw: time.Stopwatch
	time.stopwatch_start(&sw)
	for _ in 0 ..< iters {
		if use_ref {
			ref_stroke_rounded_rect_corners(c, r, radii, width, color)
		} else {
			stroke_rounded_rect_corners(c, r, radii, width, color)
		}
	}
	time.stopwatch_stop(&sw)
	return time.stopwatch_duration(sw)
}

// test_stroke_band_bench times a 400x200 rounded border at widths
// 1 and 2 and a focus-outline-like 2px stroke, reference first.
@(test)
test_stroke_band_bench :: proc(t: ^testing.T) {
	pixels := make([]u32, 400 * 200)
	defer delete(pixels)
	c := canvas_make(pixels, 400, 200, 400)
	band_pattern(pixels)
	configs := [3]struct {
		label: string,
		r:     Rect,
		rad:   i32,
		width: i32,
	}{
		{"border-w1", {0, 0, 400, 200}, 8, 1},
		{"border-w2", {0, 0, 400, 200}, 8, 2},
		{"focus-w2", {2, 2, 396, 196}, 10, 2},
	}
	for cfg in configs {
		old_dur := band_time_stroke(&c, true, cfg.r, corners_all(cfg.rad), cfg.width, 0xffffffff, 120)
		new_dur := band_time_stroke(&c, false, cfg.r, corners_all(cfg.rad), cfg.width, 0xffffffff, 400)
		fmt.eprintf("BENCH stroke_band %s: ref %d ns/op, new %d ns/op\n", cfg.label, i64(old_dur) / 120, i64(new_dur) / 400)
		testing.expect(t, new_dur < time.Second * 5, "banded stroke too slow")
	}
}