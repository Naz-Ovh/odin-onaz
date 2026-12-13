// Dash interval walking for the C3 stroker: alternating
// on/off arclength intervals along a polyline. See
// stroke.odin and stroke_outline.odin.
package canvas

// ---- dash interval walker ----

// Stroke_Dash_Walk walks arclength intervals of the dash
// pattern along one polyline.
@(private)
Stroke_Dash_Walk :: struct {
	points:       [][2]f32,
	closed:       bool,
	total:        f32,
	norm:         ^Stroke_Norm,
	seg_idx:      int,
	seg_remain:   f32,
	pos:          f32,
	phase_idx:    int,
	phase_remain: f32,
	on:           bool,
	done:         bool,
}

@(private)
stroke_seg_length :: proc(points: [][2]f32, idx: int) -> f32 {
	n := len(points)
	_, length := stroke_dir(points[idx % n], points[(idx + 1) % n])
	return length
}

@(private)
stroke_dash_walk_init :: proc(walk: ^Stroke_Dash_Walk, points: [][2]f32, closed: bool, total: f32, norm: ^Stroke_Norm) {
	walk.points = points
	walk.closed = closed
	walk.total = total
	walk.norm = norm
	walk.seg_idx = 0
	walk.seg_remain = stroke_seg_length(points, 0) if len(points) >= 2 else 0
	walk.pos = 0
	walk.phase_idx = norm.start_idx
	walk.phase_remain = norm.start_remain
	walk.on = norm.start_idx % 2 == 0
	walk.done = total <= 0
}

@(private)
stroke_dash_advance_one :: proc(walk: ^Stroke_Dash_Walk) {
	if walk.done {
		return
	}
	n := len(walk.points)
	segment_count := n if walk.closed else n - 1
	if walk.seg_remain <= 1e-9 {
		walk.seg_idx += 1
		if walk.seg_idx >= segment_count {
			walk.done = true
			walk.pos = walk.total
			return
		}
		walk.seg_remain = stroke_seg_length(walk.points, walk.seg_idx)
		return
	}
	eps: f32 = 1e-9
	step := min(walk.phase_remain, walk.seg_remain)
	walk.pos += step
	walk.phase_remain -= step
	walk.seg_remain -= step
	if walk.seg_remain <= eps {
		walk.seg_idx += 1
		if walk.seg_idx >= segment_count {
			walk.done = true
			walk.pos = walk.total
			return
		}
		walk.seg_remain = stroke_seg_length(walk.points, walk.seg_idx)
	}
	if walk.phase_remain <= eps && !walk.done {
		walk.phase_idx = (walk.phase_idx + 1) % walk.norm.pattern_len
		walk.phase_remain = stroke_pattern_value(walk.norm.dash, walk.phase_idx)
		walk.on = walk.phase_idx % 2 == 0
	}
	if walk.pos >= walk.total - eps {
		walk.pos = walk.total
		walk.done = true
	}
}

// stroke_dash_next_interval returns the next on-interval.
@(private)
stroke_dash_next_interval :: proc(walk: ^Stroke_Dash_Walk) -> (f32, f32, bool) {
	for !walk.done {
		if walk.on {
			a := walk.pos
			for !walk.done && walk.on {
				stroke_dash_advance_one(walk)
			}
			if walk.pos > a {
				return a, walk.pos, true
			}
			continue
		}
		stroke_dash_advance_one(walk)
	}
	return 0, 0, false
}

