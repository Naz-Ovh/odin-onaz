// Recording procedures for the canvas shape primitives.
package display_list

import "core:math"
import "onaz:gfx/canvas"

@(private)
begin_record :: #force_inline proc(l: ^List, kind: Kind, w: ^Rec_Writer) -> (has_offset: bool) {
	if l == nil || !l.active || l.record_failed {
		return false
	}
	has_offset = l.layer_depth > 0
	flags := u8(kind)
	if has_offset {
		flags |= FLAG_OFFSET
	}
	clip_to_write := l.clip
	if has_offset && l.has_local_clip {
		flags |= FLAG_LOCAL_CLIP
		clip_to_write = l.local_clip
	}
	w_u8(w, flags)
	w_rect(w, clip_to_write)
	return has_offset
}

@(private)
finish_simple :: #force_inline proc(l: ^List, w: ^Rec_Writer, prefix_len: int, has_offset: bool) -> bool {
	if !commit_generic(l, w, prefix_len, has_offset, l.offset) {
		l.record_failed = true
		return false
	}
	return true
}

// clear records canvas.clear; it replaces the clipped pixels.
clear :: proc(l: ^List, color: canvas.Color) {
	if l == nil || !l.active || l.record_failed || rect_empty(l.clip) {
		return
	}
	w, ho, ok := start_in_place_record(l, .Clear, 4)
	if !ok {
		return
	}
	w_u32(&w, u32(color))
	if !finish_in_place_record(l, &w, w.pos, ho) {
		l.record_failed = true
	}
}

// fill_rect records canvas.fill_rect.
fill_rect :: #force_inline proc(l: ^List, r: canvas.Rect, color: canvas.Color) {
	if l == nil || !l.active || l.record_failed {
		return
	}
	if r.w <= 0 || r.h <= 0 || u32(color) >> 24 == 0 {
		return
	}
	lr := to_local_rect(l, r)
	visible := shift_rect_clip(lr, l.offset, l.clip)
	if rect_empty(visible) {
		return
	}
	w, ho, ok := start_in_place_record(l, .Fill_Rect, 20)
	if !ok {
		return
	}
	w_rect(&w, lr)
	w_u32(&w, u32(color))
	if !finish_in_place_record(l, &w, w.pos, ho) {
		l.record_failed = true
	}
}

// fill_rounded_rect records canvas.fill_rounded_rect.
fill_rounded_rect :: proc(l: ^List, r: canvas.Rect, radius: i32, color: canvas.Color) {
	if l == nil || !l.active || l.record_failed {
		return
	}
	if r.w <= 0 || r.h <= 0 || u32(color) >> 24 == 0 {
		return
	}
	lr := to_local_rect(l, r)
	if rect_empty(shift_rect_clip(lr, l.offset, l.clip)) {
		return
	}
	w, ho, ok := start_in_place_record(l, .Fill_RRect, 24)
	if !ok {
		return
	}
	w_rect(&w, lr)
	w_i32(&w, radius)
	w_u32(&w, u32(color))
	if !finish_in_place_record(l, &w, w.pos, ho) {
		l.record_failed = true
	}
}

// fill_rounded_rect_corners records canvas.fill_rounded_rect_corners.
fill_rounded_rect_corners :: proc(l: ^List, r: canvas.Rect, radii: canvas.Corner_Radii, color: canvas.Color) {
	if l == nil || !l.active || l.record_failed {
		return
	}
	if r.w <= 0 || r.h <= 0 || u32(color) >> 24 == 0 {
		return
	}
	lr := to_local_rect(l, r)
	if rect_empty(shift_rect_clip(lr, l.offset, l.clip)) {
		return
	}
	w, ho, ok := start_in_place_record(l, .Fill_RRect_Corners, 36)
	if !ok {
		return
	}
	w_rect(&w, lr)
	w_i32(&w, radii.tl)
	w_i32(&w, radii.tr)
	w_i32(&w, radii.br)
	w_i32(&w, radii.bl)
	w_u32(&w, u32(color))
	if !finish_in_place_record(l, &w, w.pos, ho) {
		l.record_failed = true
	}
}

// stroke_rounded_rect records canvas.stroke_rounded_rect.
stroke_rounded_rect :: proc(l: ^List, r: canvas.Rect, radius, width: i32, color: canvas.Color) {
	if l == nil || !l.active || l.record_failed {
		return
	}
	if r.w <= 0 || r.h <= 0 || width <= 0 || u32(color) >> 24 == 0 {
		return
	}
	lr := to_local_rect(l, r)
	if rect_empty(shift_rect_clip(lr, l.offset, l.clip)) {
		return
	}
	w, ho, ok := start_in_place_record(l, .Stroke_RRect, 28)
	if !ok {
		return
	}
	w_rect(&w, lr)
	w_i32(&w, radius)
	w_i32(&w, width)
	w_u32(&w, u32(color))
	if !finish_in_place_record(l, &w, w.pos, ho) {
		l.record_failed = true
	}
}

// stroke_rounded_rect_corners records canvas.stroke_rounded_rect_corners.
stroke_rounded_rect_corners :: proc(l: ^List, r: canvas.Rect, radii: canvas.Corner_Radii, width: i32, color: canvas.Color) {
	if l == nil || !l.active || l.record_failed {
		return
	}
	if r.w <= 0 || r.h <= 0 || width <= 0 || u32(color) >> 24 == 0 {
		return
	}
	lr := to_local_rect(l, r)
	if rect_empty(shift_rect_clip(lr, l.offset, l.clip)) {
		return
	}
	w, ho, ok := start_in_place_record(l, .Stroke_RRect_Corners, 40)
	if !ok {
		return
	}
	w_rect(&w, lr)
	w_i32(&w, radii.tl)
	w_i32(&w, radii.tr)
	w_i32(&w, radii.br)
	w_i32(&w, radii.bl)
	w_i32(&w, width)
	w_u32(&w, u32(color))
	if !finish_in_place_record(l, &w, w.pos, ho) {
		l.record_failed = true
	}
}

// fill_circle records canvas.fill_circle.
fill_circle :: proc(l: ^List, cx, cy, radius: f32, color: canvas.Color) {
	if l == nil || !l.active || l.record_failed {
		return
	}
	if radius <= 0 || u32(color) >> 24 == 0 {
		return
	}
	lc := to_local_pt(l, {cx, cy})
	scx := f32_shift(lc[0], l.offset[0])
	scy := f32_shift(lc[1], l.offset[1])
	pad := radius + 1
	if rect_empty(shape_bounds_clip(l.clip, scx - pad, scy - pad, scx + pad, scy + pad)) {
		return
	}
	w, ho, ok := start_in_place_record(l, .Fill_Circle, 16)
	if !ok {
		return
	}
	w_f32(&w, lc[0])
	w_f32(&w, lc[1])
	w_f32(&w, radius)
	w_u32(&w, u32(color))
	if !finish_in_place_record(l, &w, w.pos, ho) {
		l.record_failed = true
	}
}

// stroke_circle records canvas.stroke_circle.
stroke_circle :: proc(l: ^List, cx, cy, radius, width: f32, color: canvas.Color) {
	if l == nil || !l.active || l.record_failed {
		return
	}
	if radius < 0 || width <= 0 || u32(color) >> 24 == 0 {
		return
	}
	lc := to_local_pt(l, {cx, cy})
	scx := f32_shift(lc[0], l.offset[0])
	scy := f32_shift(lc[1], l.offset[1])
	pad := radius + width / 2 + 1
	if rect_empty(shape_bounds_clip(l.clip, scx - pad, scy - pad, scx + pad, scy + pad)) {
		return
	}
	w, ho, ok := start_in_place_record(l, .Stroke_Circle, 20)
	if !ok {
		return
	}
	w_f32(&w, lc[0])
	w_f32(&w, lc[1])
	w_f32(&w, radius)
	w_f32(&w, width)
	w_u32(&w, u32(color))
	if !finish_in_place_record(l, &w, w.pos, ho) {
		l.record_failed = true
	}
}

// stroke_line records canvas.stroke_line.
stroke_line :: proc(l: ^List, x0, y0, x1, y1, width: f32, color: canvas.Color) {
	if l == nil || !l.active || l.record_failed {
		return
	}
	if width <= 0 || u32(color) >> 24 == 0 {
		return
	}
	p0 := to_local_pt(l, {x0, y0})
	p1 := to_local_pt(l, {x1, y1})
	sx0 := f32_shift(p0[0], l.offset[0])
	sy0 := f32_shift(p0[1], l.offset[1])
	sx1 := f32_shift(p1[0], l.offset[0])
	sy1 := f32_shift(p1[1], l.offset[1])
	pad := width / 2 + 1
	if rect_empty(shape_bounds_clip(l.clip,
		min(sx0, sx1) - pad, min(sy0, sy1) - pad,
		max(sx0, sx1) + pad, max(sy0, sy1) + pad)) {
		return
	}
	w, ho, ok := start_in_place_record(l, .Stroke_Line, 24)
	if !ok {
		return
	}
	w_f32(&w, p0[0])
	w_f32(&w, p0[1])
	w_f32(&w, p1[0])
	w_f32(&w, p1[1])
	w_f32(&w, width)
	w_u32(&w, u32(color))
	if !finish_in_place_record(l, &w, w.pos, ho) {
		l.record_failed = true
	}
}

// stroke_polyline records canvas.stroke_polyline with copied points.
stroke_polyline :: proc(l: ^List, points: [][2]f32, width: f32, color: canvas.Color, closed := false) {
	if l == nil || !l.active || l.record_failed {
		return
	}
	if len(points) < 2 || width <= 0 || u32(color) >> 24 == 0 {
		return
	}
	count := len(points)
	if count > max(int) / 8 || u64(count) * 8 > u64(max(u32)) {
		l.record_failed = true
		return
	}
	// Bounds in device space before committing anything.
	has := false
	minx, miny, maxx, maxy: f32
	nonfinite := false
	for p in points {
		lp := to_local_pt(l, p)
		x := f32_shift(lp[0], l.offset[0])
		y := f32_shift(lp[1], l.offset[1])
		if math_is_bad(x) || math_is_bad(y) {
			nonfinite = true
			break
		}
		if !has {
			minx, maxx = x, x
			miny, maxy = y, y
			has = true
		} else {
			minx = min(minx, x)
			maxx = max(maxx, x)
			miny = min(miny, y)
			maxy = max(maxy, y)
		}
	}
	bounds: canvas.Rect
	if nonfinite {
		bounds = l.clip
	} else if !has {
		return
	} else {
		pad := width / 2 + 1
		bounds = shape_bounds_clip(l.clip,
			minx - pad, miny - pad, maxx + pad, maxy + pad)
	}
	if rect_empty(bounds) {
		return
	}
	payload_len := count * 8
	buf: [RECORD_MAX]u8 = ---
	w := rec_writer_stack(&buf)
	ho := begin_record(l, .Stroke_Polyline, &w)
	if l.record_failed || l.clip.w <= 0 {
		return
	}
	w_f32(&w, width)
	w_u32(&w, u32(color))
	w_u8(&w, 1 if closed else 0)
	w_u32(&w, u32(payload_len))
	prefix_len := w.pos
	payload, ok := prepare_data(l, &w, prefix_len, ho, l.offset, payload_len)
	if !ok {
		l.record_failed = true
		return
	}
	pw := rec_writer_slice(payload)
	for p in points {
		lp := to_local_pt(l, p)
		w_f32(&pw, lp[0])
		w_f32(&pw, lp[1])
	}
	if !finalize_data(l, &w, prefix_len, payload) {
		l.record_failed = true
	}
}

// fill_triangle records canvas.fill_triangle.
fill_triangle :: proc(l: ^List, a, b, p: [2]f32, color: canvas.Color) {
	if l == nil || !l.active || l.record_failed {
		return
	}
	if u32(color) >> 24 == 0 {
		return
	}
	la := to_local_pt(l, a)
	lb := to_local_pt(l, b)
	lp := to_local_pt(l, p)
	ax := f32_shift(la[0], l.offset[0])
	ay := f32_shift(la[1], l.offset[1])
	bx := f32_shift(lb[0], l.offset[0])
	by := f32_shift(lb[1], l.offset[1])
	px := f32_shift(lp[0], l.offset[0])
	py := f32_shift(lp[1], l.offset[1])
	if rect_empty(shape_bounds_clip(l.clip,
		min(ax, min(bx, px)) - 1, min(ay, min(by, py)) - 1,
		max(ax, max(bx, px)) + 1, max(ay, max(by, py)) + 1)) {
		return
	}
	w, ho, ok := start_in_place_record(l, .Fill_Triangle, 28)
	if !ok {
		return
	}
	w_f32(&w, la[0])
	w_f32(&w, la[1])
	w_f32(&w, lb[0])
	w_f32(&w, lb[1])
	w_f32(&w, lp[0])
	w_f32(&w, lp[1])
	w_u32(&w, u32(color))
	if !finish_in_place_record(l, &w, w.pos, ho) {
		l.record_failed = true
	}
}

// draw_icon records canvas.draw_icon.
draw_icon :: proc(l: ^List, icon: canvas.Icon, x, y, size: i32, color: canvas.Color) {
	if l == nil || !l.active || l.record_failed {
		return
	}
	if size <= 0 || u32(color) >> 24 == 0 {
		return
	}
	lx := sat_sub(x, l.offset[0]) if l.input_shifted else x
	ly := sat_sub(y, l.offset[1]) if l.input_shifted else y
	sx := sat_add(lx, l.offset[0])
	sy := sat_add(ly, l.offset[1])
	side := sat_i32(i64(size) + 4)
	box := canvas.Rect{sat_add(sx, -2), sat_add(sy, -2), side, side}
	if rect_empty(shift_rect_clip(box, {}, l.clip)) {
		return
	}
	w, ho, ok := start_in_place_record(l, .Icon, 17)
	if !ok {
		return
	}
	w_u8(&w, u8(icon))
	w_i32(&w, lx)
	w_i32(&w, ly)
	w_i32(&w, size)
	w_u32(&w, u32(color))
	if !finish_in_place_record(l, &w, w.pos, ho) {
		l.record_failed = true
	}
}

@(private)
math_is_bad :: proc(v: f32) -> bool {
	return math.is_nan(v) || math.is_inf(v)
}

// fill_shadow records canvas.fill_shadow without spread.
fill_shadow :: proc(l: ^List, r: canvas.Rect, radius, blur, offset_x, offset_y: i32, color: canvas.Color) {
	if l == nil || !l.active || l.record_failed {
		return
	}
	if r.w <= 0 || r.h <= 0 || u32(color) >> 24 == 0 {
		return
	}
	lr := to_local_rect(l, r)
	box := shadow_box(lr, blur, offset_x, offset_y)
	if rect_empty(shift_rect_clip(box, l.offset, l.clip)) {
		return
	}
	w, ho, ok := start_in_place_record(l, .Shadow, 36)
	if !ok {
		return
	}
	w_rect(&w, lr)
	w_i32(&w, radius)
	w_i32(&w, blur)
	w_i32(&w, offset_x)
	w_i32(&w, offset_y)
	w_u32(&w, u32(color))
	if !finish_in_place_record(l, &w, w.pos, ho) {
		l.record_failed = true
	}
}

// shadow_box is every pixel canvas.fill_shadow can touch: the shifted
// rect grown by 3 sigma (sigma is half the blur), within canvas's reach.
@(private)
shadow_box :: proc(r: canvas.Rect, blur, offset_x, offset_y: i32) -> canvas.Rect {
	reach: i32 = 0
	if blur > 0 {
		reach = i32(clamp((i64(blur) * 3 + 1) / 2, 1, canvas.SHADOW_MAX_REACH))
	}
	return {
		sat_add(r.x, sat_add(offset_x, -reach)),
		sat_add(r.y, sat_add(offset_y, -reach)),
		sat_add(r.w, 2 * reach),
		sat_add(r.h, 2 * reach),
	}
}
