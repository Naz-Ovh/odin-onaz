package platform

// Procedural 32x32 cursor bitmaps for the shm fallback path.
// Every shape is drawn from simple geometry here; no theme
// assets or external files are involved.

@(private, require_results)
rect_in :: proc(x, y, rx, ry, rw, rh: i32) -> bool {
	return x >= rx && x < rx + rw && y >= ry && y < ry + rh
}

@(private, require_results)
tri_in :: proc(x, y, ax, ay, bx, by, cx, cy: i32) -> bool {
	d1 := (bx - ax) * (y - ay) - (by - ay) * (x - ax)
	d2 := (cx - bx) * (y - by) - (cy - by) * (x - bx)
	d3 := (ax - cx) * (y - cy) - (ay - cy) * (x - cx)
	has_neg := d1 < 0 || d2 < 0 || d3 < 0
	has_pos := d1 > 0 || d2 > 0 || d3 > 0
	return !(has_neg && has_pos)
}

@(private, require_results)
seg_in :: proc(x, y, ax, ay, bx, by: i32, half_width: f32) -> bool {
	px := f32(x) - f32(ax)
	py := f32(y) - f32(ay)
	dx := f32(bx - ax)
	dy := f32(by - ay)
	len2 := dx * dx + dy * dy
	t: f32 = 0
	if len2 > 0 {
		t = (px * dx + py * dy) / len2
	}
	if t < 0 {
		t = 0
	}
	if t > 1 {
		t = 1
	}
	ex := px - dx * t
	ey := py - dy * t
	return ex * ex + ey * ey <= half_width * half_width
}

@(private, require_results)
resize_inside :: proc(shape: u32, x, y: i32) -> bool {
	if shape == SHAPE_COL_RESIZE {
		return resize_inside(SHAPE_E_RESIZE, x, y) || resize_inside(SHAPE_W_RESIZE, x, y)
	}
	if shape == SHAPE_ROW_RESIZE {
		return resize_inside(SHAPE_N_RESIZE, x, y) || resize_inside(SHAPE_S_RESIZE, x, y)
	}
	dx: f32 = 0
	dy: f32 = 0
	switch shape {
	case SHAPE_N_RESIZE:
		dy = -1
	case SHAPE_S_RESIZE:
		dy = 1
	case SHAPE_E_RESIZE:
		dx = 1
	case SHAPE_W_RESIZE:
		dx = -1
	case SHAPE_NE_RESIZE:
		dx = 0.7071
		dy = -0.7071
	case SHAPE_NW_RESIZE:
		dx = -0.7071
		dy = -0.7071
	case SHAPE_SE_RESIZE:
		dx = 0.7071
		dy = 0.7071
	case SHAPE_SW_RESIZE:
		dx = -0.7071
		dy = 0.7071
	case:
		return false
	}
	rx := f32(x) + 0.5 - 16
	ry := f32(y) + 0.5 - 16
	u := rx * dx + ry * dy
	v := -rx * dy + ry * dx
	av := v
	if av < 0 {
		av = -av
	}
	au := u
	if au < 0 {
		au = -au
	}
	if au <= 9.5 && av <= 1.6 {
		return true
	}
	if u >= 5.5 && u <= 12 && av <= (12 - u) * 1.15 + 0.4 {
		return true
	}
	if u <= -5.5 && u >= -12 && av <= (12 + u) * 1.15 + 0.4 {
		return true
	}
	return false
}

@(private, require_results)
cursor_inside :: proc(shape: u32, x, y: i32) -> bool {
	switch shape {
	case SHAPE_POINTER:
		return rect_in(x, y, 9, 13, 13, 15) || rect_in(x, y, 9, 5, 3, 9) ||
			   rect_in(x, y, 13, 4, 3, 10) || rect_in(x, y, 17, 5, 3, 9) ||
			   rect_in(x, y, 21, 8, 3, 7) || rect_in(x, y, 4, 14, 6, 5)
	case SHAPE_TEXT:
		return rect_in(x, y, 10, 4, 12, 3) || rect_in(x, y, 14, 7, 4, 18) ||
			   rect_in(x, y, 10, 25, 12, 3)
	case SHAPE_GRABBING:
		return rect_in(x, y, 14, 7, 4, 18) || rect_in(x, y, 7, 14, 18, 4) ||
			   tri_in(x, y, 16, 2, 11, 9, 21, 9) || tri_in(x, y, 16, 30, 11, 23, 21, 23) ||
			   tri_in(x, y, 2, 16, 9, 11, 9, 21) || tri_in(x, y, 30, 16, 23, 11, 23, 21)
	case SHAPE_N_RESIZE, SHAPE_S_RESIZE, SHAPE_E_RESIZE, SHAPE_W_RESIZE,
		 SHAPE_NE_RESIZE, SHAPE_NW_RESIZE, SHAPE_SE_RESIZE, SHAPE_SW_RESIZE,
		 SHAPE_COL_RESIZE, SHAPE_ROW_RESIZE:
		return resize_inside(shape, x, y)
	case:
		return tri_in(x, y, 4, 2, 4, 14, 14, 2) || seg_in(x, y, 8, 8, 22, 22, 2.8)
	}
}

@(private)
draw_cursor_pixels :: proc(pixels: []u32, shape: u32) {
	for y in 0 ..< CURSOR_SIZE {
		for x in 0 ..< CURSOR_SIZE {
			idx := y * CURSOR_SIZE + x
			if !cursor_inside(shape, i32(x), i32(y)) {
				pixels[idx] = 0
				continue
			}
			edge := !cursor_inside(shape, i32(x - 1), i32(y)) || !cursor_inside(shape, i32(x + 1), i32(y)) ||
					!cursor_inside(shape, i32(x), i32(y - 1)) || !cursor_inside(shape, i32(x), i32(y + 1))
			pixels[idx] = 0xFF000000 if edge else 0xFFFFFFFF
		}
	}
}
