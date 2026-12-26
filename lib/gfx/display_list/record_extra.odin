// Recording procedures for line icons, images, text and custom draws.
package display_list

import "core:math"
import "core:mem"
import "onaz:gfx/canvas"

@(private)
local_bounds_from_f32 :: proc(minx, miny, maxx, maxy: f32) -> (rect: canvas.Rect, sentinel: bool) {
	if math_bad_f32(minx) || math_bad_f32(miny) ||
	   math_bad_f32(maxx) || math_bad_f32(maxy) {
		return {0, 0, -1, -1}, true
	}
	lo_x := math.floor(f64(minx))
	lo_y := math.floor(f64(miny))
	hi_x := math.ceil(f64(maxx))
	hi_y := math.ceil(f64(maxy))
	imin := f64(min(i32))
	imax := f64(max(i32))
	if hi_x - lo_x > imax - imin || hi_y - lo_y > imax - imin {
		return {0, 0, -1, -1}, true
	}
	lo_x = clamp(lo_x, imin, imax)
	lo_y = clamp(lo_y, imin, imax)
	hi_x = clamp(hi_x, imin, imax)
	hi_y = clamp(hi_y, imin, imax)
	if hi_x <= lo_x || hi_y <= lo_y {
		return {0, 0, 0, 0}, false
	}
	return {i32(lo_x), i32(lo_y), i32(hi_x - lo_x), i32(hi_y - lo_y)}, false
}

@(private)
line_icon_local_bounds :: proc(
	subpaths: []canvas.Path_Subpath,
	x, y: i32,
	k, stroke: f32,
) -> (local: canvas.Rect, sentinel: bool) {
	has := false
	minx, miny, maxx, maxy: f32
	bad := false
	for sp in subpaths {
		for pt in sp.points {
			lx := f32(x) + pt[0] * k
			ly := f32(y) + pt[1] * k
			if math_bad_f32(lx) || math_bad_f32(ly) {
				bad = true
				break
			}
			if !has {
				minx, maxx = lx, lx
				miny, maxy = ly, ly
				has = true
			} else {
				minx = min(minx, lx)
				maxx = max(maxx, lx)
				miny = min(miny, ly)
				maxy = max(maxy, ly)
			}
		}
		if bad {
			break
		}
	}
	if bad || !has || math_bad_f32(k) || math_bad_f32(stroke * k) {
		return {0, 0, -1, -1}, true
	}
	pad := stroke * k / 2 + 1
	return local_bounds_from_f32(
		minx - pad, miny - pad, maxx + pad, maxy + pad)
}

@(private)
encode_line_icon_payload :: proc(payload: []u8, subpaths: []canvas.Path_Subpath) {
	pw := rec_writer_slice(payload)
	for sp in subpaths {
		flags := u32(len(sp.points))
		if sp.closed {
			flags |= 0x80000000
		}
		w_u32(&pw, flags)
	}
	for sp in subpaths {
		for pt in sp.points {
			w_f32(&pw, pt[0])
			w_f32(&pw, pt[1])
		}
	}
}

// draw_line_icon records an app stroked icon, scaled like ui.draw_app_icon.
draw_line_icon :: proc(
	l: ^List,
	subpaths: []canvas.Path_Subpath,
	x, y, size: i32,
	design_size, stroke_width: f32,
	color: canvas.Color,
) {
	if l == nil || !l.active || l.record_failed {
		return
	}
	if size <= 0 || len(subpaths) == 0 || u32(color) >> 24 == 0 {
		return
	}
	design := design_size if design_size > 0 else f32(DEFAULT_DESIGN_SIZE)
	stroke := stroke_width if stroke_width > 0 else f32(DEFAULT_STROKE_WIDTH)
	k := f32(size) / design
	total_points := 0
	for sp in subpaths {
		if len(sp.points) > 0x7fffffff || len(sp.points) > max(int) - total_points {
			l.record_failed = true
			return
		}
		total_points += len(sp.points)
	}
	if total_points == 0 {
		return
	}
	sub_count := len(subpaths)
	payload_len_i64 := i64(sub_count) * 4 + i64(total_points) * 8
	if payload_len_i64 > i64(max(u32)) || payload_len_i64 > i64(max(int)) {
		l.record_failed = true
		return
	}
	payload_len := int(payload_len_i64)
	lx := sat_sub(x, l.offset[0]) if l.input_shifted else x
	ly := sat_sub(y, l.offset[1]) if l.input_shifted else y
	local, sentinel := line_icon_local_bounds(subpaths, lx, ly, k, stroke)
	visible := l.clip if sentinel else shift_rect_clip(local, l.offset, l.clip)
	if rect_empty(visible) {
		return
	}
	buf: [RECORD_MAX]u8 = ---
	w := rec_writer_stack(&buf)
	ho := begin_record(l, .Line_Icon, &w)
	if l.record_failed || l.clip.w <= 0 {
		return
	}
	w_rect(&w, local)
	w_i32(&w, lx)
	w_i32(&w, ly)
	w_i32(&w, size)
	w_f32(&w, design)
	w_f32(&w, stroke)
	w_u32(&w, u32(color))
	w_u32(&w, u32(sub_count))
	w_u32(&w, u32(total_points))
	w_u32(&w, u32(payload_len))
	prefix_len := w.pos
	payload, ok := prepare_data(l, &w, prefix_len, ho, l.offset, payload_len)
	if !ok {
		l.record_failed = true
		return
	}
	encode_line_icon_payload(payload, subpaths)
	if !finalize_data(l, &w, prefix_len, payload) {
		l.record_failed = true
	}
}

@(private)
record_image :: proc(
	l: ^List,
	dst: canvas.Rect,
	radii: canvas.Corner_Radii,
	rounded: bool,
	src_pixels: []u32,
	src_w, src_h, src_stride: i32,
	src_rect: canvas.Rect,
	mode: canvas.Sample_Mode,
	version: u64,
) {
	if l == nil || !l.active || l.record_failed {
		return
	}
	if dst.w <= 0 || dst.h <= 0 || src_w <= 0 || src_h <= 0 ||
	   src_stride < src_w || src_rect.w <= 0 || src_rect.h <= 0 {
		return
	}
	needed := i64(src_stride) * i64(src_h)
	if needed <= 0 || i64(len(src_pixels)) < needed {
		return
	}
	ldst := to_local_rect(l, dst)
	if rect_empty(shift_rect_clip(ldst, l.offset, l.clip)) {
		return
	}
	buf: [RECORD_MAX]u8 = ---
	w := rec_writer_stack(&buf)
	ho := begin_record(l, .Image, &w)
	if l.record_failed || l.clip.w <= 0 {
		return
	}
	w_rect(&w, ldst)
	w_rect(&w, src_rect)
	w_i32(&w, radii.tl)
	w_i32(&w, radii.tr)
	w_i32(&w, radii.br)
	w_i32(&w, radii.bl)
	w_i32(&w, src_w)
	w_i32(&w, src_h)
	w_i32(&w, src_stride)
	w_u8(&w, u8(mode))
	w_u8(&w, 1 if rounded else 0)
	w_u64(&w, version)
	w_u64(&w, u64(uintptr(raw_data(src_pixels))))
	prefix_len := w.pos
	w_u64(&w, u64(len(src_pixels)))
	if !finish_simple(l, &w, prefix_len, ho) {
		return
	}
}

// blit_scaled records canvas.blit_scaled; version identifies image content.
blit_scaled :: proc(
	l: ^List,
	dst: canvas.Rect,
	src_pixels: []u32,
	src_w, src_h, src_stride: i32,
	src_rect: canvas.Rect,
	mode: canvas.Sample_Mode = .Bilinear,
	version: u64 = 0,
) {
	record_image(l, dst, {}, false, src_pixels, src_w, src_h, src_stride, src_rect, mode, version)
}

// blit_scaled_rounded records canvas.blit_scaled_rounded.
blit_scaled_rounded :: proc(
	l: ^List,
	dst: canvas.Rect,
	radii: canvas.Corner_Radii,
	src_pixels: []u32,
	src_w, src_h, src_stride: i32,
	src_rect: canvas.Rect,
	mode: canvas.Sample_Mode = .Bilinear,
	version: u64 = 0,
) {
	record_image(l, dst, radii, true, src_pixels, src_w, src_h, src_stride, src_rect, mode, version)
}

// text records a text command with an owned copy of str and caller bounds.
text :: proc(
	l: ^List,
	bounds: canvas.Rect,
	x, baseline: i32,
	str: string,
	color: canvas.Color,
	max_w: i32,
	font: u64,
) {
	if l == nil || !l.active || l.record_failed {
		return
	}
	lbounds := to_local_rect(l, bounds)
	if rect_empty(lbounds) || rect_empty(shift_rect_clip(lbounds, l.offset, l.clip)) {
		return
	}
	if u64(len(str)) > u64(max(u32)) {
		l.record_failed = true
		return
	}
	lx := sat_sub(x, l.offset[0]) if l.input_shifted else x
	lb := sat_sub(baseline, l.offset[1]) if l.input_shifted else baseline
	buf: [RECORD_MAX]u8 = ---
	w := rec_writer_stack(&buf)
	ho := begin_record(l, .Text, &w)
	if l.record_failed || l.clip.w <= 0 {
		return
	}
	w_rect(&w, lbounds)
	w_i32(&w, lx)
	w_i32(&w, lb)
	w_u32(&w, u32(color))
	w_i32(&w, max_w)
	w_u64(&w, font)
	w_u32(&w, u32(len(str)))
	prefix_len := w.pos
	payload, ok := prepare_data(l, &w, prefix_len, ho, l.offset, len(str))
	if !ok {
		l.record_failed = true
		return
	}
	if len(str) > 0 {
		mem.copy(raw_data(payload), raw_data(str), len(str))
	}
	if !finalize_data(l, &w, prefix_len, payload) {
		l.record_failed = true
	}
}

// custom records an app callback with its local rectangle and version.
custom :: proc(
	l: ^List,
	bounds: canvas.Rect,
	version: u64,
	draw: Custom_Proc,
	user: rawptr,
) {
	if l == nil || !l.active || l.record_failed || draw == nil {
		return
	}
	lbounds := to_local_rect(l, bounds)
	if rect_empty(lbounds) || rect_empty(shift_rect_clip(lbounds, l.offset, l.clip)) {
		return
	}
	buf: [RECORD_MAX]u8 = ---
	w := rec_writer_stack(&buf)
	ho := begin_record(l, .Custom, &w)
	if l.record_failed || l.clip.w <= 0 {
		return
	}
	w_rect(&w, lbounds)
	w_u64(&w, version)
	w_u64(&w, u64(uintptr(rawptr(draw))))
	w_u64(&w, u64(uintptr(user)))
	_ = finish_simple(l, &w, w.pos, ho)
}

@(private)
math_bad_f32 :: proc(v: f32) -> bool {
	return math.is_nan(v) || math.is_inf(v)
}
