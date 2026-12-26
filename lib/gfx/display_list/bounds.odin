// Command bounds, exact command equality, and opaque-coverage queries
// used by changed and paint.
package display_list

import "core:math"
import "core:mem"
import "onaz:gfx/canvas"

@(private)
rect_empty :: #force_inline proc(r: canvas.Rect) -> bool {
	return r.w <= 0 || r.h <= 0
}

@(private)
rect_contains :: #force_inline proc(outer, inner: canvas.Rect) -> bool {
	if rect_empty(outer) || rect_empty(inner) {
		return false
	}
	return inner.x >= outer.x && inner.y >= outer.y &&
		i64(inner.x) + i64(inner.w) <= i64(outer.x) + i64(outer.w) &&
		i64(inner.y) + i64(inner.h) <= i64(outer.y) + i64(outer.h)
}

@(private)
rects_intersect :: #force_inline proc(a, b: canvas.Rect) -> bool {
	if rect_empty(a) || rect_empty(b) {
		return false
	}
	x0 := max(i64(a.x), i64(b.x))
	y0 := max(i64(a.y), i64(b.y))
	x1 := min(i64(a.x) + i64(a.w), i64(b.x) + i64(b.w))
	y1 := min(i64(a.y) + i64(a.h), i64(b.y) + i64(b.h))
	return x1 > x0 && y1 > y0
}

// shift_rect_clip translates r by offset and intersects it with clip.
@(private)
shift_rect_clip :: #force_inline proc(r: canvas.Rect, offset: [2]i32, clip: canvas.Rect) -> canvas.Rect {
	if rect_empty(r) || rect_empty(clip) {
		return {}
	}
	x0 := i64(r.x) + i64(offset[0])
	y0 := i64(r.y) + i64(offset[1])
	x1 := x0 + i64(r.w)
	y1 := y0 + i64(r.h)
	cx0 := max(x0, i64(clip.x))
	cy0 := max(y0, i64(clip.y))
	cx1 := min(x1, i64(clip.x) + i64(clip.w))
	cy1 := min(y1, i64(clip.y) + i64(clip.h))
	if cx1 <= cx0 || cy1 <= cy0 {
		return {}
	}
	return {i32(cx0), i32(cy0), i32(cx1 - cx0), i32(cy1 - cy0)}
}

// shape_bounds_clip converts float bounds to a clipped pixel rect;
// non-finite geometry conservatively covers the whole clip.
@(private)
shape_bounds_clip :: proc(clip: canvas.Rect, x0, y0, x1, y1: f32) -> canvas.Rect {
	if rect_empty(clip) {
		return {}
	}
	if math.is_nan(x0) || math.is_nan(y0) || math.is_nan(x1) || math.is_nan(y1) ||
	   math.is_inf(x0) || math.is_inf(y0) || math.is_inf(x1) || math.is_inf(y1) {
		return clip
	}
	cl := f64(clip.x)
	ct := f64(clip.y)
	cr := f64(clip.x) + f64(clip.w)
	cb := f64(clip.y) + f64(clip.h)
	left := clamp(math.floor(f64(x0)), cl, cr)
	top := clamp(math.floor(f64(y0)), ct, cb)
	right := clamp(math.ceil(f64(x1)), cl, cr)
	bottom := clamp(math.ceil(f64(y1)), ct, cb)
	l := i32(left)
	t := i32(top)
	r := i32(right)
	b := i32(bottom)
	return {l, t, max(0, r - l), max(0, b - t)}
}

@(private)
f32_shift :: proc(v: f32, offset: i32) -> f32 {
	return v + f32(offset)
}

// read_clip returns the final clip rectangle stored in a command.
@(private)
record_clip :: proc(rec: []u8) -> canvas.Rect {
	if len(rec) < 17 {
		return {}
	}
	r := rec_reader(rec[1:17])
	return r_rect(&r)
}

// layer_visible_for_command returns the innermost layer visible rect
// containing command index, or the full frame rect if none.
@(private)
layer_visible_for_command :: proc(f: ^Frame, index: int) -> canvas.Rect {
	idx := u32(index)
	best := canvas.Rect{0, 0, f.width, f.height}
	best_depth: u8 = 0
	for layer in f.layers {
		if idx >= layer.cmd_start && idx < layer.cmd_end && layer.depth >= best_depth {
			best = layer.visible
			best_depth = layer.depth
		}
	}
	return best
}

// resolve_record_clip converts a stored local clip to device space when
// FLAG_LOCAL_CLIP is set; otherwise bytes 1..17 are already device space.
@(private)
resolve_record_clip :: #force_inline proc(f: ^Frame, index: int, rec: []u8, stored_clip: canvas.Rect, offset: [2]i32) -> canvas.Rect {
	if !has_local_clip_of(rec) {
		return stored_clip
	}
	return shift_rect_clip(stored_clip, offset, layer_visible_for_command(f, index))
}

// command_bounds_clip returns the command's visible device bounds and
// its resolved final device clip rectangle.
@(private)
command_bounds_clip :: proc(f: ^Frame, index: int) -> (bounds: canvas.Rect, clip: canvas.Rect) {
	rec := frame_record(f, index)
	if len(rec) < 17 {
		return {}, {}
	}
	kind := kind_of(rec)
	offset := record_offset(rec)
	r := rec_reader(rec)
	r.pos = 1
	clip = resolve_record_clip(f, index, rec, r_rect(&r), offset)
	switch kind {
	case .Clear:
		return clip, clip
	case .Fill_Rect, .Fill_RRect, .Fill_RRect_Corners, .Stroke_RRect, .Stroke_RRect_Corners:
		rect := r_rect(&r)
		return shift_rect_clip(rect, offset, clip), clip
	case .Fill_Circle:
		cx := f32_shift(r_f32(&r), offset[0])
		cy := f32_shift(r_f32(&r), offset[1])
		rad := r_f32(&r)
		_ = r_u32(&r)
		pad := rad + 1
		return shape_bounds_clip(clip, cx - pad, cy - pad, cx + pad, cy + pad), clip
	case .Stroke_Circle:
		cx := f32_shift(r_f32(&r), offset[0])
		cy := f32_shift(r_f32(&r), offset[1])
		rad := r_f32(&r)
		width := r_f32(&r)
		_ = r_u32(&r)
		pad := rad + width / 2 + 1
		return shape_bounds_clip(clip, cx - pad, cy - pad, cx + pad, cy + pad), clip
	case .Stroke_Line:
		x0 := f32_shift(r_f32(&r), offset[0])
		y0 := f32_shift(r_f32(&r), offset[1])
		x1 := f32_shift(r_f32(&r), offset[0])
		y1 := f32_shift(r_f32(&r), offset[1])
		width := r_f32(&r)
		_ = r_u32(&r)
		pad := width / 2 + 1
		return shape_bounds_clip(clip,
			min(x0, x1) - pad, min(y0, y1) - pad,
			max(x0, x1) + pad, max(y0, y1) + pad), clip
	case .Stroke_Polyline:
		width := r_f32(&r)
		_ = r_u32(&r)
		_ = r_u8(&r)
		dlen := r_u32(&r)
		data := record_data_slice(f, rec)
		return polyline_bounds(data, dlen, width, offset, clip), clip
	case .Fill_Triangle:
		ax := f32_shift(r_f32(&r), offset[0])
		ay := f32_shift(r_f32(&r), offset[1])
		bx := f32_shift(r_f32(&r), offset[0])
		by := f32_shift(r_f32(&r), offset[1])
		px := f32_shift(r_f32(&r), offset[0])
		py := f32_shift(r_f32(&r), offset[1])
		_ = r_u32(&r)
		return shape_bounds_clip(clip,
			min(ax, min(bx, px)) - 1, min(ay, min(by, py)) - 1,
			max(ax, max(bx, px)) + 1, max(ay, max(by, py)) + 1), clip
	case .Icon:
		_ = r_u8(&r)
		x := sat_add(r_i32(&r), offset[0])
		y := sat_add(r_i32(&r), offset[1])
		size := r_i32(&r)
		_ = r_u32(&r)
		side := sat_i32(i64(size) + 4)
		box := canvas.Rect{sat_add(x, -2), sat_add(y, -2), side, side}
		return shift_rect_clip(box, {}, clip), clip
	case .Line_Icon:
		box := r_rect(&r)
		if box.w == -1 && box.h == -1 {
			return clip, clip
		}
		return shift_rect_clip(box, offset, clip), clip
	case .Image:
		dst := r_rect(&r)
		return shift_rect_clip(dst, offset, clip), clip
	case .Shadow:
		rect := r_rect(&r)
		_ = r_i32(&r)
		blur := r_i32(&r)
		dx, dy := r_i32(&r), r_i32(&r)
		return shift_rect_clip(shadow_box(rect, blur, dx, dy), offset, clip), clip
	case .Text, .Custom:
		box := r_rect(&r)
		return shift_rect_clip(box, offset, clip), clip
	}
	return clip, clip
}

@(private)
polyline_bounds :: proc(data: []u8, dlen: u32, width: f32, offset: [2]i32, clip: canvas.Rect) -> canvas.Rect {
	if len(data) < int(dlen) || dlen < 16 {
		return {}
	}
	count := int(dlen) / 8
	has := false
	minx, miny, maxx, maxy: f32
	for i in 0 ..< count {
		x, y: f32
		mem.copy(&x, &data[i * 8], 4)
		mem.copy(&y, &data[i * 8 + 4], 4)
		x = f32_shift(x, offset[0])
		y = f32_shift(y, offset[1])
		if math.is_nan(x) || math.is_nan(y) || math.is_inf(x) || math.is_inf(y) {
			return clip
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
	if !has {
		return {}
	}
	pad := width / 2 + 1
	return shape_bounds_clip(clip,
		minx - pad, miny - pad,
		maxx + pad, maxy + pad)
}

// commands_equal_content compares command identity without the trailing
// layer offset; equal local clips still match across scroll frames.
// #no_bounds_check avoids ThinLTO emitting indirect bounds-check calls on
// this measured hot path; ia/ib, pa/pb, and ra/rb lengths are checked here.
@(private)
commands_equal_content :: proc(fa: ^Frame, ia: int, fb: ^Frame, ib: int) -> bool #no_bounds_check {
	if ia < 0 || ib < 0 || ia >= len(fa.hashes) || ib >= len(fb.hashes) {
		return false
	}
	if fa.hashes[ia] != fb.hashes[ib] {
		return false
	}
	ra := frame_record(fa, ia)
	rb := frame_record(fb, ib)
	if len(ra) == 0 || len(rb) == 0 {
		return false
	}
	pa := prefix_len_of(ra)
	pb := prefix_len_of(rb)
	if pa <= 0 || pa != pb || pa > len(ra) || pb > len(rb) {
		return false
	}
	if mem.compare(ra[:pa], rb[:pb]) != 0 {
		return false
	}
	if is_data_kind(kind_of(ra)) {
		da := record_data_slice(fa, ra)
		db := record_data_slice(fb, rb)
		if len(da) != len(db) || mem.compare(da, db) != 0 {
			return false
		}
	}
	return true
}

// commands_equal reports exact pixel-command equality; hash match is
// followed by byte comparisons so a collision cannot hide a change.
// #no_bounds_check avoids ThinLTO emitting indirect bounds-check calls on
// this measured hot path; ia/ib, pa/pb, and ra/rb lengths are checked here.
@(private)
commands_equal :: proc(fa: ^Frame, ia: int, fb: ^Frame, ib: int) -> bool #no_bounds_check {
	if ia < 0 || ib < 0 || ia >= len(fa.hashes) || ib >= len(fb.hashes) {
		return false
	}
	if fa.hashes[ia] != fb.hashes[ib] {
		return false
	}
	ra := frame_record(fa, ia)
	rb := frame_record(fb, ib)
	if len(ra) == 0 || len(rb) == 0 {
		return false
	}
	pa := prefix_len_of(ra)
	pb := prefix_len_of(rb)
	if pa <= 0 || pa != pb || pa > len(ra) || pb > len(rb) {
		return false
	}
	if mem.compare(ra[:pa], rb[:pb]) != 0 {
		return false
	}
	if has_offset_of(ra) {
		if len(ra) < 8 || len(rb) < 8 || mem.compare(ra[len(ra) - 8:], rb[len(rb) - 8:]) != 0 {
			return false
		}
	}
	if is_data_kind(kind_of(ra)) {
		da := record_data_slice(fa, ra)
		db := record_data_slice(fb, rb)
		if len(da) != len(db) || mem.compare(da, db) != 0 {
			return false
		}
	}
	return true
}

@(private)
frame_exact_equal :: proc(a, b: ^Frame) -> bool {
	if a.width != b.width || a.height != b.height {
		return false
	}
	if len(a.offsets) != len(b.offsets) {
		return false
	}
	if len(a.commands) != len(b.commands) ||
	   mem.compare(a.commands[:], b.commands[:]) != 0 {
		return false
	}
	if len(a.data) != len(b.data) || mem.compare(a.data[:], b.data[:]) != 0 {
		return false
	}
	if len(a.layers) != len(b.layers) {
		return false
	}
	for i in 0 ..< len(a.layers) {
		la := a.layers[i]
		lb := b.layers[i]
		if la.key != lb.key || la.offset != lb.offset ||
		   la.visible.x != lb.visible.x || la.visible.y != lb.visible.y ||
		   la.visible.w != lb.visible.w || la.visible.h != lb.visible.h {
			return false
		}
	}
	return true
}

// command_opaque_covers reports whether command index fully and
// opaquely covers region (already inside its clip).
@(private)
command_opaque_covers :: proc(f: ^Frame, index: int, region: canvas.Rect) -> bool {
	rec := frame_record(f, index)
	if len(rec) < 17 {
		return false
	}
	kind := kind_of(rec)
	if kind != .Clear && kind != .Fill_Rect && kind != .Fill_RRect &&
	   kind != .Fill_RRect_Corners {
		return false
	}
	offset := record_offset(rec)
	r := rec_reader(rec)
	r.pos = 1
	clip := resolve_record_clip(f, index, rec, r_rect(&r), offset)
	if !rect_contains(clip, region) {
		return false
	}
	switch kind {
	case .Clear:
		color := r_u32(&r)
		return color >> 24 == 255
	case .Fill_Rect:
		rect := shift_rect_clip(r_rect(&r), offset, clip)
		color := r_u32(&r)
		return color >> 24 == 255 && rect_contains(rect, region)
	case .Fill_RRect:
		rect := shift_rect_clip(r_rect(&r), offset, clip)
		radius := r_i32(&r)
		color := r_u32(&r)
		return radius <= 0 && color >> 24 == 255 && rect_contains(rect, region)
	case .Fill_RRect_Corners:
		rect := shift_rect_clip(r_rect(&r), offset, clip)
		tl := r_i32(&r)
		tr := r_i32(&r)
		br := r_i32(&r)
		bl := r_i32(&r)
		color := r_u32(&r)
		if color >> 24 != 255 || tl > 0 || tr > 0 || br > 0 || bl > 0 {
			return false
		}
		return rect_contains(rect, region)
	case .Stroke_RRect, .Stroke_RRect_Corners, .Fill_Circle, .Stroke_Circle,
		.Stroke_Line, .Stroke_Polyline, .Fill_Triangle, .Icon, .Line_Icon,
		.Image, .Text, .Custom, .Shadow:
		return false
	}
	return false
}
