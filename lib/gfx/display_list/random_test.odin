#+build !js
// Randomised incremental-paint equivalence test: mutate every command
// kind with clips, layers and cancelled frames; compare incremental paint
// with a fresh direct canvas render every frame.
package display_list

import "core:mem"
import "core:testing"
import "onaz:gfx/canvas"

@(private)
render_test_text :: proc(_: rawptr, c: ^canvas.Canvas, x, baseline: i32, str: string, color: canvas.Color, max_w: i32, font: u64) {
	if max_w <= 0 {
		return
	}
	limit := min(i32(len(str) * 4), max_w)
	for i in 0 ..< len(str) {
		gx := x + i32(i * 4)
		if gx >= x + limit {
			break
		}
		h := 5 + i32((int(str[i]) + int(font & 7)) % 5)
		canvas.fill_rect(c, {gx, baseline - h, 3, h}, color)
	}
	// A tall mark outside the nominal advance but inside caller bounds.
	canvas.fill_rect(c, {x + 1, baseline - 12, 1, 4}, color)
}

@(private)
render_test_custom :: proc(user: rawptr, c: ^canvas.Canvas, rect: canvas.Rect) {
	op := (^Op)(user)
	color := canvas.rgba(
		u8((op.version * 37) & 0xff),
		u8((op.version * 73 + 20) & 0xff),
		u8((op.version * 19 + 80) & 0xff),
		255,
	)
	canvas.fill_rect(c, rect, color)
	inner := canvas.intersect(rect, {rect.x + 2, rect.y + 2, rect.w - 4, rect.h - 4})
	if inner.w > 0 && inner.h > 0 {
		canvas.fill_rect(c, inner, canvas.rgba(255, 255, 255, 200))
	}
}

@(private)
Ref_Renderer :: struct {
	clip_stack:  [MAX_DEPTH]canvas.Rect,
	clip_depth:  int,
	clip:        canvas.Rect,
	offs_stack:  [MAX_DEPTH][2]i32,
	offs_depth:  int,
	offset:      [2]i32,
}

@(private)
ref_render_shapes :: proc(c: ^canvas.Canvas, op: ^Op, off: [2]i32) {
	switch op.kind {
	case .Clear:
		canvas.clear(c, op.color)
	case .Fill_Rect:
		canvas.fill_rect(c, shifted(op.rect, off), op.color)
	case .Fill_RRect:
		canvas.fill_rounded_rect(c, shifted(op.rect, off), op.radius, op.color)
	case .Fill_RRect_Corners:
		canvas.fill_rounded_rect_corners(c, shifted(op.rect, off), op.radii, op.color)
	case .Stroke_RRect:
		canvas.stroke_rounded_rect(c, shifted(op.rect, off), op.radius, op.line_width, op.color)
	case .Stroke_RRect_Corners:
		canvas.stroke_rounded_rect_corners(c, shifted(op.rect, off), op.radii, op.line_width, op.color)
	case .Fill_Circle:
		canvas.fill_circle(c, op.f[0] + f32(off[0]), op.f[1] + f32(off[1]), op.f[2], op.color)
	case .Stroke_Circle:
		canvas.stroke_circle(c, op.f[0] + f32(off[0]), op.f[1] + f32(off[1]), op.f[2], op.f[3], op.color)
	case .Stroke_Line:
		canvas.stroke_line(c,
			op.f[0] + f32(off[0]), op.f[1] + f32(off[1]),
			op.f[2] + f32(off[0]), op.f[3] + f32(off[1]), op.f[4], op.color)
	case .Stroke_Polyline:
		pts: [MAX_POLY_POINTS][2]f32
		for i in 0 ..< op.point_count {
			pts[i] = {op.points[i][0] + f32(off[0]), op.points[i][1] + f32(off[1])}
		}
		canvas.stroke_polyline(c, pts[:op.point_count], op.f[4], op.color, op.closed)
	case .Fill_Triangle:
		canvas.fill_triangle(c,
			{op.f[0] + f32(off[0]), op.f[1] + f32(off[1])},
			{op.f[2] + f32(off[0]), op.f[3] + f32(off[1])},
			{op.f[4] + f32(off[0]), op.f[5] + f32(off[1])}, op.color)
	case .Draw_Icon:
		canvas.draw_icon(c, op.icon, op.x + off[0], op.y + off[1], op.size, op.color)
	case .Line_Icon:
		ref_line_icon(c, op, off)
	case .Blit, .Blit_Rounded, .Text, .Custom, .Push_Clip, .Pop_Clip,
		.Push_Layer, .Pop_Layer:
	}
}

@(private)
ref_render_assets :: proc(
	c: ^canvas.Canvas,
	op: ^Op,
	oi: int,
	off: [2]i32,
	imgs: ^Test_Image_Set,
	all_ops: []Op,
) {
	switch op.kind {
	case .Blit, .Blit_Rounded:
		src := imgs.pixels[op.image_idx][:]
		dst := shifted(op.rect, off)
		if op.kind == .Blit_Rounded {
			canvas.blit_scaled_rounded(c, dst, op.radii, src, IMAGE_SIDE, IMAGE_SIDE, IMAGE_SIDE, op.rect2, op.mode)
		} else {
			canvas.blit_scaled(c, dst, src, IMAGE_SIDE, IMAGE_SIDE, IMAGE_SIDE, op.rect2, op.mode)
		}
	case .Text:
		render_test_text(nil, c, op.x + off[0], op.y + off[1], string(op.text_buf[:op.text_len]), op.color, op.line_width, op.font)
	case .Custom:
		render_test_custom(rawptr(&all_ops[oi]), c, shifted(op.rect, off))
	case .Clear, .Fill_Rect, .Fill_RRect, .Fill_RRect_Corners,
		.Stroke_RRect, .Stroke_RRect_Corners, .Fill_Circle, .Stroke_Circle,
		.Stroke_Line, .Stroke_Polyline, .Fill_Triangle, .Draw_Icon,
		.Line_Icon, .Push_Clip, .Pop_Clip, .Push_Layer, .Pop_Layer:
	}
}

@(private)
ref_shift_clip :: proc(clip, r: canvas.Rect, off: [2]i32) -> canvas.Rect {
	if r.w <= 0 || r.h <= 0 {
		return {}
	}
	x0 := i64(r.x) + i64(off[0])
	y0 := i64(r.y) + i64(off[1])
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

@(private)
ref_render :: proc(ops: []Op, c: ^canvas.Canvas, imgs: ^Test_Image_Set) {
	st: Ref_Renderer
	st.clip = {0, 0, c.width, c.height}
	canvas.canvas_set_transform(c, canvas.transform_identity())
	for &op, oi in ops {
		switch op.kind {
		case .Push_Clip:
			st.clip_stack[st.clip_depth] = st.clip
			st.clip_depth += 1
			st.clip = ref_shift_clip(st.clip, op.rect, st.offset)
		case .Pop_Clip:
			st.clip_depth -= 1
			st.clip = st.clip_stack[st.clip_depth]
		case .Push_Layer:
			st.clip_stack[st.clip_depth] = st.clip
			st.clip_depth += 1
			st.offs_stack[st.offs_depth] = st.offset
			st.offs_depth += 1
			st.clip = ref_shift_clip(st.clip, op.rect, st.offset)
			st.offset = {st.offset[0] + op.offset[0], st.offset[1] + op.offset[1]}
		case .Pop_Layer:
			st.clip_depth -= 1
			st.clip = st.clip_stack[st.clip_depth]
			st.offs_depth -= 1
			st.offset = st.offs_stack[st.offs_depth]
		case .Blit, .Blit_Rounded, .Text, .Custom:
			c.clip = st.clip
			ref_render_assets(c, &op, oi, st.offset, imgs, ops)
		case .Clear, .Fill_Rect, .Fill_RRect, .Fill_RRect_Corners,
			.Stroke_RRect, .Stroke_RRect_Corners, .Fill_Circle, .Stroke_Circle,
			.Stroke_Line, .Stroke_Polyline, .Fill_Triangle, .Draw_Icon,
			.Line_Icon:
			c.clip = st.clip
			ref_render_shapes(c, &op, st.offset)
		}
	}
}

@(private)
shifted :: proc(r: canvas.Rect, off: [2]i32) -> canvas.Rect {
	return {r.x + off[0], r.y + off[1], r.w, r.h}
}

@(private)
ref_line_icon :: proc(c: ^canvas.Canvas, op: ^Op, off: [2]i32) {
	if op.size <= 0 {
		return
	}
	if !canvas.canvas_push_transform(c) {
		return
	}
	defer {
		_ = canvas.canvas_pop_transform(c)
	}
	design := op.design if op.design > 0 else f32(DEFAULT_DESIGN_SIZE)
	stroke := op.stroke if op.stroke > 0 else f32(DEFAULT_STROKE_WIDTH)
	k := f32(op.size) / design
	canvas.canvas_concat_transform(c, canvas.transform_multiply(
		canvas.transform_translate(f32(op.x + off[0]), f32(op.y + off[1])),
		canvas.transform_scale(k, k)))
	subs: [MAX_SUB_PATHS]canvas.Path_Subpath
	for i in 0 ..< op.subs_n {
		subs[i] = canvas.Path_Subpath{
			points = op.sub_pts[i][:op.sub_counts[i]],
			closed = op.sub_closed[i],
		}
	}
	style := canvas.stroke_style_make(stroke, .Round, .Round, 4)
	canvas.stroke_path_paint(c, subs[:op.subs_n], style, canvas.paint_solid(op.color))
}

@(private)
record_ops :: proc(l: ^List, ops: []Op, imgs: ^Test_Image_Set) {
	for &op, i in ops {
		switch op.kind {
		case .Push_Clip:
			if !push_clip(l, op.rect) {}
		case .Pop_Clip:
			if !pop_clip(l) {}
		case .Push_Layer:
			if !push_layer(l, op.key, op.rect, op.offset) {}
		case .Pop_Layer:
			if !pop_layer(l) {}
		case .Clear:
			clear(l, op.color)
		case .Fill_Rect:
			fill_rect(l, op.rect, op.color)
		case .Fill_RRect:
			fill_rounded_rect(l, op.rect, op.radius, op.color)
		case .Fill_RRect_Corners:
			fill_rounded_rect_corners(l, op.rect, op.radii, op.color)
		case .Stroke_RRect:
			stroke_rounded_rect(l, op.rect, op.radius, op.line_width, op.color)
		case .Stroke_RRect_Corners:
			stroke_rounded_rect_corners(l, op.rect, op.radii, op.line_width, op.color)
		case .Fill_Circle:
			fill_circle(l, op.f[0], op.f[1], op.f[2], op.color)
		case .Stroke_Circle:
			stroke_circle(l, op.f[0], op.f[1], op.f[2], op.f[3], op.color)
		case .Stroke_Line:
			stroke_line(l, op.f[0], op.f[1], op.f[2], op.f[3], op.f[4], op.color)
		case .Stroke_Polyline:
			stroke_polyline(l, op.points[:op.point_count], op.f[4], op.color, op.closed)
		case .Fill_Triangle:
			fill_triangle(l, {op.f[0], op.f[1]}, {op.f[2], op.f[3]}, {op.f[4], op.f[5]}, op.color)
		case .Draw_Icon:
			draw_icon(l, op.icon, op.x, op.y, op.size, op.color)
		case .Line_Icon:
			subs: [MAX_SUB_PATHS]canvas.Path_Subpath
			for s in 0 ..< op.subs_n {
				subs[s] = canvas.Path_Subpath{
					points = op.sub_pts[s][:op.sub_counts[s]],
					closed = op.sub_closed[s],
				}
			}
			draw_line_icon(l, subs[:op.subs_n], op.x, op.y, op.size, op.design, op.stroke, op.color)
		case .Blit:
			blit_scaled(l, op.rect, imgs.pixels[op.image_idx][:], IMAGE_SIDE, IMAGE_SIDE, IMAGE_SIDE, op.rect2, op.mode, op.version)
		case .Blit_Rounded:
			blit_scaled_rounded(l, op.rect, op.radii, imgs.pixels[op.image_idx][:], IMAGE_SIDE, IMAGE_SIDE, IMAGE_SIDE, op.rect2, op.mode, op.version)
		case .Text:
			text(l, op.rect, op.x, op.y, string(op.text_buf[:op.text_len]), op.color, op.line_width, op.font)
		case .Custom:
			custom(l, op.rect, op.version, render_test_custom, rawptr(&ops[i]))
		}
	}
}

@(test)
test_random_incremental_equals_direct :: proc(t: ^testing.T) {
	W :: RANDOM_W
	H :: RANDOM_H
	list_pixels: [W * H]u32
	ref_pixels: [W * H]u32
	c := canvas.canvas_make(list_pixels[:], W, H, W)
	l: List
	init(&l)
	defer destroy(&l)
	imgs: Test_Image_Set
	image_init(&imgs)
	r := Test_Rng{s = 0x123456789abcdef}
	ops: [dynamic]Op
	defer delete(ops)
	build_scene(&ops, &r)
	store: [32]canvas.Rect
	d: canvas.Damage
	testing.expect_value(t, canvas.damage_init(&d, store[:], W, H), canvas.Damage_Error.None)
	for frame in 0 ..< RANDOM_FRAMES {
		mutate_scene(&ops, &r)
		begin(&l, W, H)
		record_ops(&l, ops[:], &imgs)
		testing.expect_value(t, canvas.damage_reset(&d), canvas.Damage_Error.None)
		if err := changed(&l, &d); err != Error.None {
			testing.expectf(t, false, "frame %d changed error %v", frame, err)
			return
		}
		if frame % 11 == 10 {
			// Cancelled frame: paint nothing and do not commit.
			testing.expect_value(t, canvas.damage_reset(&d), canvas.Damage_Error.None)
			continue
		}
		if err := paint(&l, &c, canvas.damage_rects(&d), render_test_text, nil); err != Error.None {
			testing.expectf(t, false, "frame %d paint error %v", frame, err)
			return
		}
		if frame % 17 != 13 {
			commit(&l)
		}
		for &p in ref_pixels {
			p = 0
		}
		ref_canvas := canvas.canvas_make(ref_pixels[:], W, H, W)
		ref_render(ops[:], &ref_canvas, &imgs)
		if mem.compare(mem.slice_to_bytes(list_pixels[:]), mem.slice_to_bytes(ref_pixels[:])) != 0 {
			for p, i in list_pixels {
				if p != ref_pixels[i] {
					testing.expectf(t, false, "frame %d pixel %d differs: list %08x direct %08x", frame, i, p, ref_pixels[i])
					return
				}
			}
		}
	}
}
