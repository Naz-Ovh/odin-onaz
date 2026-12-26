#+build !js
// Random scene model: Ops of every kind, balanced markers and mutations.
package display_list

import "base:builtin"
import "onaz:gfx/canvas"

RANDOM_W :: 48
RANDOM_H :: 36
RANDOM_FRAMES :: 2500
MAX_POLY_POINTS :: 6
MAX_SUB_PATHS :: 2
MAX_SUB_POINTS :: 5
MAX_TEXT_LEN :: 12
IMAGE_SIDE :: 8

@(private)
Test_Rng :: struct {
	s: u64,
}

@(private)
rng_next :: proc(r: ^Test_Rng) -> u64 {
	x := r.s
	x ~= x << 13
	x ~= x >> 7
	x ~= x << 17
	r.s = x
	return x
}

@(private)
rng_int :: proc(r: ^Test_Rng, n: int) -> int {
	if n <= 0 {
		return 0
	}
	return int(rng_next(r) % u64(n))
}

@(private)
rng_f32 :: proc(r: ^Test_Rng, lo, hi: f32) -> f32 {
	v := f32(rng_next(r) & 0xffff) / f32(0xffff)
	return lo + (hi - lo) * v
}

@(private)
rng_color :: proc(r: ^Test_Rng) -> canvas.Color {
	a := [4]u8{0, 80, 160, 255}
	alpha := a[rng_int(r, 4)]
	return canvas.rgba(
		u8(rng_int(r, 256)),
		u8(rng_int(r, 256)),
		u8(rng_int(r, 256)),
		alpha,
	)
}

@(private)
Op_Kind :: enum {
	Clear,
	Fill_Rect,
	Fill_RRect,
	Fill_RRect_Corners,
	Stroke_RRect,
	Stroke_RRect_Corners,
	Fill_Circle,
	Stroke_Circle,
	Stroke_Line,
	Stroke_Polyline,
	Fill_Triangle,
	Draw_Icon,
	Line_Icon,
	Blit,
	Blit_Rounded,
	Text,
	Custom,
	Push_Clip,
	Pop_Clip,
	Push_Layer,
	Pop_Layer,
}

@(private)
Op :: struct {
	kind:        Op_Kind,
	rect:        canvas.Rect,
	rect2:       canvas.Rect,
	color:       canvas.Color,
	radii:       canvas.Corner_Radii,
	radius:      i32,
	line_width:  i32,
	f:           [6]f32,
	version:     u64,
	icon:        canvas.Icon,
	image_idx:   int,
	mode:        canvas.Sample_Mode,
	points:      [MAX_POLY_POINTS][2]f32,
	point_count: int,
	closed:      bool,
	x, y, size:  i32,
	design:      f32,
	stroke:      f32,
	subs_n:      int,
	sub_counts:  [MAX_SUB_PATHS]int,
	sub_closed:  [MAX_SUB_PATHS]bool,
	sub_pts:     [MAX_SUB_PATHS][MAX_SUB_POINTS][2]f32,
	text_len:    int,
	text_buf:    [MAX_TEXT_LEN]u8,
	font:        u64,
	key:         u64,
	offset:      [2]i32,
}

@(private)
is_marker :: proc(k: Op_Kind) -> bool {
	return k == .Push_Clip || k == .Pop_Clip || k == .Push_Layer || k == .Pop_Layer
}

@(private)
random_rect :: proc(r: ^Test_Rng) -> canvas.Rect {
	x := i32(rng_int(r, RANDOM_W + 8)) - 4
	y := i32(rng_int(r, RANDOM_H + 8)) - 4
	w := i32(rng_int(r, 20)) - 2
	h := i32(rng_int(r, 16)) - 2
	return {x, y, w, h}
}

@(private)
randomize_rect_op :: proc(op: ^Op, kind: Op_Kind, r: ^Test_Rng) {
	op.rect = random_rect(r)
	op.color = rng_color(r)
	op.radius = i32(rng_int(r, 10))
	op.line_width = i32(rng_int(r, 4))
	op.radii = canvas.Corner_Radii{
		i32(rng_int(r, 8)), i32(rng_int(r, 8)),
		i32(rng_int(r, 8)), i32(rng_int(r, 8)),
	}
	if kind == .Push_Clip {
		op.kind = kind
	}
}

@(private)
randomize_round_op :: proc(op: ^Op, kind: Op_Kind, r: ^Test_Rng) {
	op.f[0] = rng_f32(r, -4, RANDOM_W + 4)
	op.f[1] = rng_f32(r, -4, RANDOM_H + 4)
	switch kind {
	case .Fill_Circle:
		op.f[2] = rng_f32(r, 0, 14)
	case .Stroke_Circle:
		op.f[2] = rng_f32(r, 0, 12)
		op.f[3] = rng_f32(r, 0, 4)
	case .Stroke_Line:
		op.f[2] = rng_f32(r, -4, RANDOM_W + 4)
		op.f[3] = rng_f32(r, -4, RANDOM_H + 4)
		op.f[4] = rng_f32(r, 0, 4)
	case .Clear, .Fill_Rect, .Fill_RRect, .Fill_RRect_Corners,
		.Stroke_RRect, .Stroke_RRect_Corners, .Stroke_Polyline,
		.Fill_Triangle, .Draw_Icon, .Line_Icon, .Blit, .Blit_Rounded,
		.Text, .Custom, .Push_Clip, .Push_Layer, .Pop_Clip, .Pop_Layer:
	}
	op.color = rng_color(r)
}

@(private)
randomize_shape_extra :: proc(op: ^Op, kind: Op_Kind, r: ^Test_Rng) {
	switch kind {
	case .Stroke_Polyline:
		op.point_count = 2 + rng_int(r, MAX_POLY_POINTS - 1)
		for i in 0 ..< op.point_count {
			op.points[i] = {rng_f32(r, -2, RANDOM_W + 2), rng_f32(r, -2, RANDOM_H + 2)}
		}
		op.f[4] = rng_f32(r, 0, 3)
		op.closed = rng_int(r, 2) == 0
		op.color = rng_color(r)
	case .Fill_Triangle:
		for i in 0 ..< 6 {
			op.f[i] = rng_f32(r, -4, RANDOM_W + 4) if i % 2 == 0 else rng_f32(r, -4, RANDOM_H + 4)
		}
		op.color = rng_color(r)
	case .Draw_Icon:
		op.icon = canvas.Icon(rng_int(r, 11))
		op.x = i32(rng_int(r, RANDOM_W - 12))
		op.y = i32(rng_int(r, RANDOM_H - 12))
		op.size = i32(rng_int(r, 26)) - 4
		op.color = rng_color(r)
	case .Line_Icon:
		op.x = i32(rng_int(r, RANDOM_W - 14))
		op.y = i32(rng_int(r, RANDOM_H - 14))
		op.size = i32(rng_int(r, 28)) - 4
		op.design = f32(rng_int(r, 30)) * 0.5
		op.stroke = f32(rng_int(r, 6)) * 0.5
		op.color = rng_color(r)
		op.subs_n = 1 + rng_int(r, MAX_SUB_PATHS)
		for s in 0 ..< op.subs_n {
			op.sub_counts[s] = 1 + rng_int(r, MAX_SUB_POINTS)
			op.sub_closed[s] = rng_int(r, 2) == 0
			for j in 0 ..< op.sub_counts[s] {
				op.sub_pts[s][j] = {f32(rng_int(r, 28)), f32(rng_int(r, 28))}
			}
		}
	case .Clear, .Fill_Rect, .Fill_RRect, .Fill_RRect_Corners,
		.Stroke_RRect, .Stroke_RRect_Corners, .Fill_Circle, .Stroke_Circle,
		.Stroke_Line, .Blit, .Blit_Rounded, .Text, .Custom, .Push_Clip,
		.Push_Layer, .Pop_Clip, .Pop_Layer:
	}
}

@(private)
randomize_asset_op :: proc(op: ^Op, kind: Op_Kind, r: ^Test_Rng) {
	switch kind {
	case .Blit, .Blit_Rounded:
		op.rect = random_rect(r)
		op.rect2 = {
			i32(rng_int(r, IMAGE_SIDE)),
			i32(rng_int(r, IMAGE_SIDE)),
			1 + i32(rng_int(r, IMAGE_SIDE)),
			1 + i32(rng_int(r, IMAGE_SIDE)),
		}
		op.radii = canvas.Corner_Radii{
			i32(rng_int(r, 8)), i32(rng_int(r, 8)),
			i32(rng_int(r, 8)), i32(rng_int(r, 8)),
		}
		op.image_idx = rng_int(r, 2)
		op.mode = canvas.Sample_Mode(rng_int(r, 2))
		op.version = u64(rng_int(r, 4))
	case .Text:
		op.x = i32(rng_int(r, RANDOM_W - 10))
		op.y = i32(rng_int(r, RANDOM_H - 10)) + 5
		op.rect = {op.x - 2, op.y - 14, 44, 24}
		op.color = rng_color(r)
		op.line_width = i32(rng_int(r, 30)) + 8
		op.text_len = rng_int(r, MAX_TEXT_LEN + 1)
		for i in 0 ..< op.text_len {
			op.text_buf[i] = u8('a' + rng_int(r, 26))
		}
		op.font = u64(rng_int(r, 1000))
	case .Custom:
		op.rect = random_rect(r)
		op.version += u64(rng_int(r, 1000)) + 1
		op.color = rng_color(r)
	case .Push_Layer:
		op.rect = random_rect(r)
		op.key = u64(rng_int(r, 4))
		op.offset = {i32(rng_int(r, 9)) - 4, i32(rng_int(r, 9)) - 4}
	case .Clear:
		op.color = rng_color(r)
	case .Pop_Clip, .Pop_Layer:
	case .Fill_Rect, .Fill_RRect, .Fill_RRect_Corners, .Stroke_RRect,
		.Stroke_RRect_Corners, .Push_Clip, .Fill_Circle, .Stroke_Circle,
		.Stroke_Line, .Stroke_Polyline, .Fill_Triangle, .Draw_Icon,
		.Line_Icon:
	}
}

@(private)
randomize_draw :: proc(op: ^Op, kind: Op_Kind, r: ^Test_Rng) {
	op.kind = kind
	switch kind {
	case .Clear, .Fill_Rect, .Fill_RRect, .Fill_RRect_Corners,
		.Stroke_RRect, .Stroke_RRect_Corners, .Push_Clip:
		switch kind {
		case .Clear:
			op.color = rng_color(r)
		case .Fill_Rect, .Fill_RRect, .Fill_RRect_Corners, .Stroke_RRect,
			.Stroke_RRect_Corners, .Push_Clip:
			randomize_rect_op(op, kind, r)
		case .Fill_Circle, .Stroke_Circle, .Stroke_Line, .Stroke_Polyline,
			.Fill_Triangle, .Draw_Icon, .Line_Icon, .Blit, .Blit_Rounded,
			.Text, .Custom, .Push_Layer, .Pop_Clip, .Pop_Layer:
		}
	case .Fill_Circle, .Stroke_Circle, .Stroke_Line:
		randomize_round_op(op, kind, r)
	case .Stroke_Polyline, .Fill_Triangle, .Draw_Icon, .Line_Icon:
		randomize_shape_extra(op, kind, r)
	case .Blit, .Blit_Rounded, .Text, .Custom, .Push_Layer, .Pop_Clip, .Pop_Layer:
		randomize_asset_op(op, kind, r)
	}
}

@(private)
make_draw_op :: proc(kind: Op_Kind, r: ^Test_Rng) -> Op {
	op: Op
	randomize_draw(&op, kind, r)
	return op
}

@(private)
draw_kind_at :: proc(r: ^Test_Rng) -> Op_Kind {
	k := rng_int(r, 17)
	return Op_Kind(k)
}

@(private)
build_scene :: proc(ops: ^[dynamic]Op, r: ^Test_Rng) {
	builtin.clear(ops)
	n := 4 + rng_int(r, 8)
	for _ in 0 ..< n {
		if rng_int(r, 5) == 0 {
			layer := rng_int(r, 2) == 0
			op: Op
			if layer {
				randomize_draw(&op, .Push_Layer, r)
			} else {
				randomize_draw(&op, .Push_Clip, r)
			}
			append(ops, op)
		}
		append(ops, make_draw_op(draw_kind_at(r), r))
		if rng_int(r, 4) == 0 && len(ops) > 2 {
			// Close the most recent open marker when it exists.
			open := 0
			for op in ops {
				if op.kind == .Push_Clip || op.kind == .Push_Layer {
					open += 1
				} else if op.kind == .Pop_Clip || op.kind == .Pop_Layer {
					open -= 1
				}
			}
			if open > 0 {
				// Find whether the newest open marker was a layer by scanning.
				stack: [64]bool
				top := 0
				for op in ops {
					switch op.kind {
					case .Push_Clip:
						stack[top] = false
						top += 1
					case .Push_Layer:
						stack[top] = true
						top += 1
					case .Pop_Clip, .Pop_Layer:
						if top > 0 {
							top -= 1
						}
					case .Clear, .Fill_Rect, .Fill_RRect, .Fill_RRect_Corners,
						.Stroke_RRect, .Stroke_RRect_Corners, .Fill_Circle,
						.Stroke_Circle, .Stroke_Line, .Stroke_Polyline,
						.Fill_Triangle, .Draw_Icon, .Line_Icon, .Blit,
						.Blit_Rounded, .Text, .Custom:
					}
				}
				close_op: Op
				if top > 0 && stack[top - 1] {
					close_op.kind = .Pop_Layer
				} else {
					close_op.kind = .Pop_Clip
				}
				append(ops, close_op)
			}
		}
	}
	// Close remaining opens in reverse type order.
	stack: [64]bool
	top := 0
	for op in ops {
		switch op.kind {
		case .Push_Clip:
			stack[top] = false
			top += 1
		case .Push_Layer:
			stack[top] = true
			top += 1
		case .Pop_Clip, .Pop_Layer:
			if top > 0 {
				top -= 1
			}
		case .Clear, .Fill_Rect, .Fill_RRect, .Fill_RRect_Corners,
			.Stroke_RRect, .Stroke_RRect_Corners, .Fill_Circle,
			.Stroke_Circle, .Stroke_Line, .Stroke_Polyline,
			.Fill_Triangle, .Draw_Icon, .Line_Icon, .Blit,
			.Blit_Rounded, .Text, .Custom:
		}
	}
	for top > 0 {
		top -= 1
		op: Op
		op.kind = .Pop_Layer if stack[top] else .Pop_Clip
		append(ops, op)
	}
}

@(private)
draw_indices :: proc(ops: []Op, out: []int) -> int {
	n := 0
	for op, i in ops {
		if !is_marker(op.kind) {
			if n < len(out) {
				out[n] = i
			}
			n += 1
		}
	}
	return n
}

@(private)
mutate_scene :: proc(ops: ^[dynamic]Op, r: ^Test_Rng) {
	if len(ops) == 0 {
		build_scene(ops, r)
		return
	}
	roll := rng_int(r, 13)
	draws_buf: [256]int
	ndraw := min(draw_indices(ops[:], draws_buf[:]), len(draws_buf))
	if roll == 0 && ndraw > 0 {
		idx := draws_buf[rng_int(r, ndraw)]
		op := &ops[idx]
		if op.kind == .Custom {
			op.version += u64(rng_int(r, 5)) + 1
			op.color = rng_color(r)
		} else {
			randomize_draw(op, op.kind, r)
		}
	} else if roll == 1 && len(ops) < 100 {
		idx := rng_int(r, len(ops) + 1)
		op := make_draw_op(draw_kind_at(r), r)
		inject_at(ops, idx, op)
	} else if roll == 2 && ndraw > 2 {
		idx := draws_buf[rng_int(r, ndraw)]
		ordered_remove(ops, idx)
	} else if roll == 3 && ndraw > 1 {
		idx := draws_buf[rng_int(r, ndraw)]
		op := ops[idx]
		ordered_remove(ops, idx)
		dest := rng_int(r, len(ops) + 1)
		inject_at(ops, dest, op)
	} else if roll == 4 && ndraw > 2 {
		// Move one command to the front.
		idx := draws_buf[rng_int(r, ndraw)]
		op := ops[idx]
		ordered_remove(ops, idx)
		inject_at(ops, 0, op)
	} else if roll == 5 && ndraw > 1 {
		a := draws_buf[rng_int(r, ndraw)]
		b := draws_buf[rng_int(r, ndraw)]
		if a != b {
			ops[a], ops[b] = ops[b], ops[a]
		}
	} else if roll == 6 && ndraw > 0 && len(ops) < 100 {
		idx := draws_buf[rng_int(r, ndraw)]
		op := ops[idx]
		inject_at(ops, rng_int(r, len(ops) + 1), op)
	} else if roll == 7 && len(ops) < 90 {
		// Insert a balanced clip/layer block around one new command.
		i := rng_int(r, len(ops) + 1)
		open_op, close_op: Op
		if rng_int(r, 2) == 0 {
			randomize_draw(&open_op, .Push_Layer, r)
			close_op.kind = .Pop_Layer
		} else {
			randomize_draw(&open_op, .Push_Clip, r)
			close_op.kind = .Pop_Clip
		}
		inner := make_draw_op(draw_kind_at(r), r)
		inject_at(ops, i, open_op)
		inject_at(ops, i + 1, inner)
		inject_at(ops, i + 2, close_op)
	} else if roll == 8 {
		mutate_marker(ops[:], r)
	} else if roll == 9 && len(ops) > 60 {
		build_scene(ops, r)
	} else if roll == 10 && ndraw > 2 {
		// Move one command to the end.
		idx := draws_buf[rng_int(r, ndraw)]
		op := ops[idx]
		ordered_remove(ops, idx)
		inject_at(ops, len(ops), op)
	} else if roll == 11 && ndraw > 2 {
		// Swap the first and last draw commands (a distant swap).
		a := draws_buf[0]
		b := draws_buf[ndraw - 1]
		ops[a], ops[b] = ops[b], ops[a]
	} else if roll == 12 && len(ops) < 100 {
		build_scene(ops, r)
	}
}

@(private)
mutate_marker :: proc(ops: []Op, r: ^Test_Rng) {
	// Mutate a marker's clip rect or layer offset.
	mcount := 0
	mpos_buf: [128]int
	for op, i in ops {
		if op.kind == .Push_Clip || op.kind == .Push_Layer {
			if mcount < len(mpos_buf) {
				mpos_buf[mcount] = i
			}
			mcount += 1
		}
	}
	if mcount == 0 {
		return
	}
	idx := mpos_buf[rng_int(r, min(mcount, len(mpos_buf)))]
	op := &ops[idx]
	if op.kind == .Push_Layer {
		op.offset = {i32(rng_int(r, 9)) - 4, i32(rng_int(r, 9)) - 4}
		if rng_int(r, 3) == 0 {
			op.key = u64(rng_int(r, 4))
		}
	} else {
		op.rect = random_rect(r)
	}
}

@(private)
inject_at :: proc(ops: ^[dynamic]Op, idx: int, op: Op) {
	append(ops, op)
	if idx < len(ops) - 1 {
		for i := len(ops) - 1; i > idx; i -= 1 {
			ops[i] = ops[i - 1]
		}
		ops[idx] = op
	}
}

@(private)
ordered_remove :: proc(ops: ^[dynamic]Op, idx: int) {
	for i in idx ..< len(ops) - 1 {
		ops[i] = ops[i + 1]
	}
	pop(ops)
}

@(private)
Test_Image_Set :: struct {
	pixels: [2][IMAGE_SIDE * IMAGE_SIDE]u32,
}

@(private)
image_init :: proc(imgs: ^Test_Image_Set) {
	for k in 0 ..< 2 {
		for y in 0 ..< IMAGE_SIDE {
			for x in 0 ..< IMAGE_SIDE {
				imgs.pixels[k][y * IMAGE_SIDE + x] = 0xff000000 |
					u32((x * 31 + k * 40) & 0xff) << 16 |
					u32((y * 47) & 0xff) << 8 |
					u32((x * y + k * 90) & 0xff)
			}
		}
	}
}
