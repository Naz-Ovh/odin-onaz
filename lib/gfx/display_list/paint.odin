// Painting recorded commands into a canvas for a set of rectangles.
package display_list

import "base:builtin"
import "core:mem"
import "core:slice"
import "onaz:gfx/canvas"

@(private)
shift_rect :: proc(r: canvas.Rect, offset: [2]i32) -> canvas.Rect {
	return {
		sat_add(r.x, offset[0]),
		sat_add(r.y, offset[1]),
		r.w,
		r.h,
	}
}

@(private)
line_icon_counts :: proc(rec: []u8) -> (subs, points: int) {
	if len(rec) < 69 {
		return 0, 0
	}
	r := rec_reader(rec)
	r.pos = 57
	return int(r_u32(&r)), int(r_u32(&r))
}

@(private)
prepare_paint :: proc(l: ^List) -> (max_points, max_subpaths: int, ok: bool) {
	f := &l.current
	for i in 0 ..< frame_count(f) {
		rec := frame_record(f, i)
		if len(rec) < 17 {
			continue
		}
		switch kind_of(rec) {
		case .Stroke_Polyline:
			dlen := record_data_len(rec)
			max_points = max(max_points, int(dlen) / 8)
		case .Line_Icon:
			subs, pts := line_icon_counts(rec)
			max_subpaths = max(max_subpaths, subs)
			max_points = max(max_points, pts)
		case .Clear, .Fill_Rect, .Fill_RRect, .Fill_RRect_Corners,
			.Stroke_RRect, .Stroke_RRect_Corners, .Fill_Circle, .Stroke_Circle,
			.Stroke_Line, .Fill_Triangle, .Icon, .Image, .Text, .Custom, .Shadow:
		}
	}
	if max_points > 0 {
		if !ensure_capacity(&l.scratch_points, max_points) {
			return 0, 0, false
		}
		if err := non_zero_resize(&l.scratch_points, max_points); err != nil {
			return 0, 0, false
		}
	} else {
		builtin.clear(&l.scratch_points)
	}
	if max_subpaths > 0 {
		if !ensure_capacity(&l.scratch_subpaths, max_subpaths) {
			return 0, 0, false
		}
		if err := non_zero_resize(&l.scratch_subpaths, max_subpaths); err != nil {
			return 0, 0, false
		}
	} else {
		builtin.clear(&l.scratch_subpaths)
	}
	return max_points, max_subpaths, true
}

@(private)
paint_line_icon_cmd :: proc(
	c: ^canvas.Canvas,
	subs: []canvas.Path_Subpath,
	x, y, size: i32,
	design, stroke: f32,
	color: canvas.Color,
) {
	if !canvas.canvas_push_transform(c) {
		return
	}
	defer {
		_ = canvas.canvas_pop_transform(c)
	}
	k := f32(size) / design
	canvas.canvas_concat_transform(c, canvas.transform_multiply(
		canvas.transform_translate(f32(x), f32(y)),
		canvas.transform_scale(k, k)))
	style := canvas.stroke_style_make(stroke, .Round, .Round, 4)
	canvas.stroke_path_paint(c, subs, style, canvas.paint_solid(color))
}

@(private)
paint_rect_shapes :: proc(c: ^canvas.Canvas, rec: []u8, kind: Kind, offset: [2]i32) {
	r := rec_reader(rec)
	r.pos = 1
	_ = r_rect(&r)
	switch kind {
	case .Clear:
		canvas.clear(c, canvas.Color(r_u32(&r)))
	case .Fill_Rect:
		rect := shift_rect(r_rect(&r), offset)
		color := canvas.Color(r_u32(&r))
		canvas.fill_rect(c, rect, color)
	case .Fill_RRect:
		rect := shift_rect(r_rect(&r), offset)
		radius := r_i32(&r)
		color := canvas.Color(r_u32(&r))
		canvas.fill_rounded_rect(c, rect, radius, color)
	case .Fill_RRect_Corners:
		rect := shift_rect(r_rect(&r), offset)
		radii := canvas.Corner_Radii{r_i32(&r), r_i32(&r), r_i32(&r), r_i32(&r)}
		color := canvas.Color(r_u32(&r))
		canvas.fill_rounded_rect_corners(c, rect, radii, color)
	case .Stroke_RRect:
		rect := shift_rect(r_rect(&r), offset)
		radius := r_i32(&r)
		width := r_i32(&r)
		color := canvas.Color(r_u32(&r))
		canvas.stroke_rounded_rect(c, rect, radius, width, color)
	case .Stroke_RRect_Corners:
		rect := shift_rect(r_rect(&r), offset)
		radii := canvas.Corner_Radii{r_i32(&r), r_i32(&r), r_i32(&r), r_i32(&r)}
		width := r_i32(&r)
		color := canvas.Color(r_u32(&r))
		canvas.stroke_rounded_rect_corners(c, rect, radii, width, color)
	case .Fill_Circle, .Stroke_Circle, .Stroke_Line, .Stroke_Polyline,
		.Fill_Triangle, .Icon, .Line_Icon, .Image, .Text, .Custom, .Shadow:
	}
}

@(private)
paint_float_shapes :: proc(
	f: ^Frame,
	c: ^canvas.Canvas,
	rec: []u8,
	kind: Kind,
	offset: [2]i32,
	points_buf: [][2]f32,
) {
	r := rec_reader(rec)
	r.pos = 1
	_ = r_rect(&r)
	switch kind {
	case .Fill_Circle:
		cx := f32_shift(r_f32(&r), offset[0])
		cy := f32_shift(r_f32(&r), offset[1])
		radius := r_f32(&r)
		color := canvas.Color(r_u32(&r))
		canvas.fill_circle(c, cx, cy, radius, color)
	case .Stroke_Circle:
		cx := f32_shift(r_f32(&r), offset[0])
		cy := f32_shift(r_f32(&r), offset[1])
		radius := r_f32(&r)
		width := r_f32(&r)
		color := canvas.Color(r_u32(&r))
		canvas.stroke_circle(c, cx, cy, radius, width, color)
	case .Stroke_Line:
		x0 := f32_shift(r_f32(&r), offset[0])
		y0 := f32_shift(r_f32(&r), offset[1])
		x1 := f32_shift(r_f32(&r), offset[0])
		y1 := f32_shift(r_f32(&r), offset[1])
		width := r_f32(&r)
		color := canvas.Color(r_u32(&r))
		canvas.stroke_line(c, x0, y0, x1, y1, width, color)
	case .Stroke_Polyline:
		width := r_f32(&r)
		color := canvas.Color(r_u32(&r))
		closed := r_u8(&r) != 0
		dlen := int(r_u32(&r))
		data := record_data_slice(f, rec)
		count := dlen / 8
		if data == nil || len(data) < dlen || count > len(points_buf) {
			return
		}
		for i in 0 ..< count {
			x, y: f32
			mem.copy(&x, &data[i * 8], 4)
			mem.copy(&y, &data[i * 8 + 4], 4)
			points_buf[i] = {f32_shift(x, offset[0]), f32_shift(y, offset[1])}
		}
		canvas.stroke_polyline(c, points_buf[:count], width, color, closed)
	case .Fill_Triangle:
		a := [2]f32{f32_shift(r_f32(&r), offset[0]), f32_shift(r_f32(&r), offset[1])}
		b := [2]f32{f32_shift(r_f32(&r), offset[0]), f32_shift(r_f32(&r), offset[1])}
		p := [2]f32{f32_shift(r_f32(&r), offset[0]), f32_shift(r_f32(&r), offset[1])}
		color := canvas.Color(r_u32(&r))
		canvas.fill_triangle(c, a, b, p, color)
	case .Clear, .Fill_Rect, .Fill_RRect, .Fill_RRect_Corners,
		.Stroke_RRect, .Stroke_RRect_Corners, .Icon, .Line_Icon,
		.Image, .Text, .Custom, .Shadow:
	}
}

@(private)
paint_icon_command :: proc(c: ^canvas.Canvas, rec: []u8, offset: [2]i32) {
	r := rec_reader(rec)
	r.pos = 1
	_ = r_rect(&r)
	icon := canvas.Icon(r_u8(&r))
	x := sat_add(r_i32(&r), offset[0])
	y := sat_add(r_i32(&r), offset[1])
	size := r_i32(&r)
	color := canvas.Color(r_u32(&r))
	canvas.draw_icon(c, icon, x, y, size, color)
}

@(private)
paint_line_icon_command :: proc(
	f: ^Frame,
	c: ^canvas.Canvas,
	rec: []u8,
	offset: [2]i32,
	points_buf: [][2]f32,
	subs_buf: []canvas.Path_Subpath,
) {
	r := rec_reader(rec)
	r.pos = 1
	_ = r_rect(&r)
	_ = r_rect(&r)
	x := sat_add(r_i32(&r), offset[0])
	y := sat_add(r_i32(&r), offset[1])
	size := r_i32(&r)
	design := r_f32(&r)
	stroke := r_f32(&r)
	color := canvas.Color(r_u32(&r))
	sub_count := int(r_u32(&r))
	point_count := int(r_u32(&r))
	dlen := int(r_u32(&r))
	data := record_data_slice(f, rec)
	desc_bytes := sub_count * 4
	if data == nil || len(data) < dlen || dlen < desc_bytes ||
	   sub_count > len(subs_buf) || point_count > len(points_buf) {
		return
	}
	if desc_bytes + point_count * 8 > dlen {
		return
	}
	point_cursor := 0
	for si in 0 ..< sub_count {
		flags: u32
		mem.copy(&flags, &data[si * 4], 4)
		count := int(flags & 0x7fffffff)
		closed := flags & 0x80000000 != 0
		if count > point_count - point_cursor {
			return
		}
		start := point_cursor
		for j in 0 ..< count {
			off := desc_bytes + (point_cursor + j) * 8
			px, py: f32
			mem.copy(&px, &data[off], 4)
			mem.copy(&py, &data[off + 4], 4)
			points_buf[point_cursor + j] = {px, py}
		}
		point_cursor += count
		subs_buf[si] = canvas.Path_Subpath{
			points = points_buf[start:point_cursor],
			closed = closed,
		}
	}
	paint_line_icon_cmd(c, subs_buf[:sub_count], x, y, size, design, stroke, color)
}

@(private)
paint_image_command :: proc(c: ^canvas.Canvas, rec: []u8, offset: [2]i32) {
	r := rec_reader(rec)
	r.pos = 1
	_ = r_rect(&r)
	dst := r_rect(&r)
	src_rect := r_rect(&r)
	radii := canvas.Corner_Radii{r_i32(&r), r_i32(&r), r_i32(&r), r_i32(&r)}
	src_w := r_i32(&r)
	src_h := r_i32(&r)
	src_stride := r_i32(&r)
	mode := canvas.Sample_Mode(r_u8(&r))
	rounded := r_u8(&r) != 0
	_ = r_u64(&r) // version (already in equality/hash)
	ptr_u := r_u64(&r)
	src_len := record_image_src_len(rec)
	if ptr_u == 0 || src_w <= 0 || src_h <= 0 || src_stride < src_w ||
	   src_rect.w <= 0 || src_rect.h <= 0 {
		return
	}
	needed := i64(src_stride) * i64(src_h)
	if needed <= 0 || needed > i64(max(int)) || u64(needed) > src_len {
		return
	}
	src := slice.from_ptr((^u32)(rawptr(uintptr(ptr_u))), int(needed))
	dst_s := shift_rect(dst, offset)
	if rounded {
		canvas.blit_scaled_rounded(c, dst_s, radii, src, src_w, src_h, src_stride, src_rect, mode)
	} else {
		canvas.blit_scaled(c, dst_s, src, src_w, src_h, src_stride, src_rect, mode)
	}
}

@(private)
paint_text_command :: proc(
	f: ^Frame,
	c: ^canvas.Canvas,
	rec: []u8,
	offset: [2]i32,
	text_proc: Text_Proc,
	text_user: rawptr,
) {
	r := rec_reader(rec)
	r.pos = 1
	_ = r_rect(&r)
	_ = r_rect(&r)
	x := sat_add(r_i32(&r), offset[0])
	baseline := sat_add(r_i32(&r), offset[1])
	color := canvas.Color(r_u32(&r))
	max_w := r_i32(&r)
	font := r_u64(&r)
	dlen := int(r_u32(&r))
	data := record_data_slice(f, rec)
	if data == nil || len(data) < dlen {
		return
	}
	if text_proc != nil {
		text_proc(text_user, c, x, baseline, string(data[:dlen]), color, max_w, font)
	}
}

@(private)
paint_custom_command :: proc(c: ^canvas.Canvas, rec: []u8, offset: [2]i32) {
	r := rec_reader(rec)
	r.pos = 1
	_ = r_rect(&r)
	bounds := r_rect(&r)
	_ = r_u64(&r) // version
	draw_u := r_u64(&r)
	user_u := r_u64(&r)
	draw := cast(Custom_Proc)rawptr(uintptr(draw_u))
	user := rawptr(uintptr(user_u))
	if draw != nil {
		draw(user, c, shift_rect(bounds, offset))
	}
}

@(private)
paint_shadow_command :: proc(c: ^canvas.Canvas, rec: []u8, offset: [2]i32) {
	r := rec_reader(rec)
	r.pos = 1
	_ = r_rect(&r)
	rect := shift_rect(r_rect(&r), offset)
	radius, blur := r_i32(&r), r_i32(&r)
	dx, dy := r_i32(&r), r_i32(&r)
	canvas.fill_shadow(c, rect, radius, blur, dx, dy, canvas.Color(r_u32(&r)))
}

@(private)
paint_command :: proc(
	l: ^List,
	c: ^canvas.Canvas,
	rec: []u8,
	points_buf: [][2]f32,
	subs_buf: []canvas.Path_Subpath,
	text_proc: Text_Proc,
	text_user: rawptr,
) {
	offset := record_offset(rec)
	kind := kind_of(rec)
	switch kind {
	case .Clear, .Fill_Rect, .Fill_RRect, .Fill_RRect_Corners,
		.Stroke_RRect, .Stroke_RRect_Corners:
		paint_rect_shapes(c, rec, kind, offset)
	case .Fill_Circle, .Stroke_Circle, .Stroke_Line, .Stroke_Polyline,
		.Fill_Triangle:
		paint_float_shapes(&l.current, c, rec, kind, offset, points_buf)
	case .Icon:
		paint_icon_command(c, rec, offset)
	case .Line_Icon:
		paint_line_icon_command(&l.current, c, rec, offset, points_buf, subs_buf)
	case .Image:
		paint_image_command(c, rec, offset)
	case .Text:
		paint_text_command(&l.current, c, rec, offset, text_proc, text_user)
	case .Custom:
		paint_custom_command(c, rec, offset)
	case .Shadow:
		paint_shadow_command(c, rec, offset)
	}
}

// subtract_rects subtracts cut from every live rect in buf[0:count].
@(private)
subtract_rect_list :: proc(buf: []canvas.Rect, count: ^int, cut: canvas.Rect) -> bool {
	if rect_empty(cut) {
		return true
	}
	n := count^
	i := 0
	for i < n {
		cur := buf[i]
		inter := canvas.intersect(cur, cut)
		if rect_empty(inter) {
			i += 1
			continue
		}
		// Remove cur by shifting tail down? Swap last in after emitting pieces.
		n -= 1
		buf[i] = buf[n]
		cx1 := sat_add(cur.x, cur.w)
		cy1 := sat_add(cur.y, cur.h)
		ix1 := sat_add(inter.x, inter.w)
		iy1 := sat_add(inter.y, inter.h)
		pieces: [4]canvas.Rect
		np := 0
		if inter.y > cur.y {
			pieces[np] = {cur.x, cur.y, cur.w, inter.y - cur.y}
			np += 1
		}
		if iy1 < cy1 {
			pieces[np] = {cur.x, iy1, cur.w, cy1 - iy1}
			np += 1
		}
		if inter.x > cur.x {
			pieces[np] = {cur.x, inter.y, inter.x - cur.x, inter.h}
			np += 1
		}
		if ix1 < cx1 {
			pieces[np] = {ix1, inter.y, cx1 - ix1, inter.h}
			np += 1
		}
		if n + np > len(buf) {
			return false
		}
		for p in 0 ..< np {
			buf[n] = pieces[p]
			n += 1
		}
	}
	count^ = n
	return true
}

@(private)
valid_prev_canvas :: proc(prev, dst: ^canvas.Canvas) -> bool {
	if prev == nil || prev.width != dst.width || prev.height != dst.height {
		return false
	}
	if prev.width <= 0 || prev.height <= 0 || prev.stride < prev.width {
		return false
	}
	need := i64(prev.stride) * i64(prev.height)
	return need > 0 && need <= i64(len(prev.pixels))
}

@(private)
build_blit_paint_rects :: proc(
	l: ^List,
	has_clean_prev: bool,
	extra_stale: []canvas.Rect,
	out_buf: ^[256]canvas.Rect,
) -> (out: []canvas.Rect, ok: bool) {
	d: canvas.Damage
	if canvas.damage_init(&d, out_buf[:], l.current.width, l.current.height) != .None {
		return nil, false
	}
	bad := false
	for r in canvas.damage_rects(&l.paint_damage) {
		add_paint_rect(&d, r, &bad)
	}
	for sr in extra_stale {
		if rect_empty(sr) {
			continue
		}
		if has_clean_prev {
			rem: [64]canvas.Rect
			rem[0] = sr
			rem_n := 1
			sub_ok := true
			for bi in 0 ..< l.blit_count {
				if !subtract_rect_list(rem[:], &rem_n, l.blits[bi].dst_rect) {
					sub_ok = false
					break
				}
			}
			if !sub_ok {
				return nil, false
			}
			for ri in 0 ..< rem_n {
				add_paint_rect(&d, rem[ri], &bad)
			}
		} else {
			add_paint_rect(&d, sr, &bad)
		}
	}
	if bad || d.full {
		return nil, false
	}
	return canvas.damage_rects(&d), true
}

@(private)
paint_regions :: proc(
	l: ^List,
	c: ^canvas.Canvas,
	rects: []canvas.Rect,
	saved_clip: canvas.Rect,
	points_buf: [][2]f32,
	subs_buf: []canvas.Path_Subpath,
	draw_text: Text_Proc,
	text_user: rawptr,
) -> bool {
	f := &l.current
	compositing_default := canvas.canvas_compositing_is_default(c)
	touched := false
	for rect in rects {
		region := canvas.intersect(rect, saved_clip)
		region = canvas.intersect(region, {0, 0, c.width, c.height})
		if rect_empty(region) {
			continue
		}
		touched = true
		start := 0
		covered := false
		if compositing_default {
			for i := frame_count(f) - 1; i >= 0; i -= 1 {
				if command_opaque_covers(f, i, region) {
					start = i
					covered = true
					break
				}
			}
		}
		if !covered {
			// Fresh full paint starts from transparent zero; reset the
			// damage rectangle so incremental painting matches it.
			c.clip = region
			canvas.clear(c, canvas.Color(0))
		}
		for i in start ..< frame_count(f) {
			bounds, _ := command_bounds_clip(f, i)
			if !rects_intersect(bounds, region) {
				continue
			}
			clip := canvas.intersect(bounds, region)
			if rect_empty(clip) {
				continue
			}
			c.clip = clip
			rec := frame_record(f, i)
			if len(rec) == 0 {
				continue
			}
			paint_command(l, c, rec, points_buf, subs_buf, draw_text, text_user)
		}
	}
	return touched
}

// run_scroll_blits keeps eff_buf (4 KiB) off paint_with_prev's stack frame
// so non-scroll paints do not pay stack-zeroing overhead.
@(private)
run_scroll_blits :: #force_no_inline proc(
	l: ^List,
	c: ^canvas.Canvas,
	prev: ^canvas.Canvas,
	saved_clip: canvas.Rect,
	extra_stale: []canvas.Rect,
	points_buf: [][2]f32,
	subs_buf: []canvas.Path_Subpath,
	draw_text: Text_Proc,
	text_user: rawptr,
) -> (handled: bool, touched: bool) {
	eff_buf: [256]canvas.Rect
	has_prev := valid_prev_canvas(prev, c)
	distinct_prev := has_prev && raw_data(prev.pixels) != raw_data(c.pixels)
	eff, eff_ok := build_blit_paint_rects(l, distinct_prev, extra_stale, &eff_buf)
	if !eff_ok {
		return false, false
	}
	src := prev if has_prev else c
	for bi in 0 ..< l.blit_count {
		b := l.blits[bi]
		canvas.copy_rect_pixels(src, c, b.src_rect, b.dst_rect)
	}
	_ = paint_regions(l, c, eff, saved_clip, points_buf, subs_buf, draw_text, text_user)
	return true, true
}

// paint_with_prev draws the recorded frame inside rects, executing any
// planned scroll blits from prev (or in-place on c when prev is nil).
paint_with_prev :: proc(
	l: ^List,
	c: ^canvas.Canvas,
	prev: ^canvas.Canvas,
	rects: []canvas.Rect,
	draw_text: Text_Proc = nil,
	text_user: rawptr = nil,
	extra_stale: []canvas.Rect = nil,
	force_full := false,
) -> Error {
	if l == nil || !l.initialized || !l.active {
		return .Not_Recording
	}
	if c == nil {
		return .Bad_Input
	}
	if l.record_failed {
		l.paint_failed = true
		return .Out_Of_Memory
	}
	if len(rects) == 0 {
		return .None
	}
	max_points, _, ok := prepare_paint(l)
	if !ok {
		l.paint_failed = true
		return .Out_Of_Memory
	}
	points_buf := l.scratch_points[:max_points]
	subs_buf := l.scratch_subpaths[:]
	saved_clip := c.clip
	saved_transform := canvas.canvas_current_transform(c)
	canvas.canvas_set_transform(c, canvas.transform_identity())
	defer {
		c.clip = saved_clip
		canvas.canvas_set_transform(c, saved_transform)
	}
	if !force_full && l.has_blit_plan && l.blit_count > 0 &&
	   canvas.canvas_compositing_is_default(c) {
		if handled, touched := run_scroll_blits(l, c, prev, saved_clip, extra_stale, points_buf, subs_buf, draw_text, text_user); handled {
			if touched {
				l.painted_uncommitted = true
			}
			return .None
		}
	}
	if paint_regions(l, c, rects, saved_clip, points_buf, subs_buf, draw_text, text_user) {
		l.painted_uncommitted = true
	}
	return .None
}

// paint draws the recorded frame inside rects using draw_text for text
// commands; changed areas are painted over the existing picture.
paint :: proc(
	l: ^List,
	c: ^canvas.Canvas,
	rects: []canvas.Rect,
	draw_text: Text_Proc = nil,
	text_user: rawptr = nil,
) -> Error {
	return paint_with_prev(l, c, nil, rects, draw_text, text_user)
}
