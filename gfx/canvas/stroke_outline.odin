// Stroke outline generation for onaz:gfx/canvas (C3): run
// sequences, dash intervals, open/closed outline walks and
// the raster/bounds emit contexts. See stroke.odin.
package canvas

import "core:math"

// ---- outline emitter and run sequences ----

// Stroke_Emit_Proc receives one outline edge a->b (user space).
Stroke_Emit_Proc :: proc(user: rawptr, a, b: [2]f32)

@(private)
Stroke_Emitter :: struct {
	emit:  Stroke_Emit_Proc,
	user:  rawptr,
	prev:  [2]f32,
	first: [2]f32,
	has:   bool,
}

@(private)
stroke_emitter_point :: proc(em: ^Stroke_Emitter, p: [2]f32) {
	if !em.has {
		em.first = p
		em.prev = p
		em.has = true
		return
	}
	em.emit(em.user, em.prev, p)
	em.prev = p
}

@(private)
stroke_emitter_close :: proc(em: ^Stroke_Emitter) {
	if em.has {
		em.emit(em.user, em.prev, em.first)
	}
	em.has = false
	em.prev = {}
	em.first = {}
}

// stroke_path_length sums polyline segment lengths (closing
// segment included when closed).
@(private)
stroke_path_length :: proc(points: [][2]f32, closed: bool) -> f32 {
	n := len(points)
	if n < 2 {
		return 0
	}
	segments := n if closed else n - 1
	total: f32
	for i in 0 ..< segments {
		_, length := stroke_dir(points[i], points[(i + 1) % n])
		total += length
	}
	return total
}

// stroke_point_at returns the point at unwrapped arclength s
// along a polyline (wrapping when closed).
@(private)
stroke_point_at :: proc(points: [][2]f32, closed: bool, total, s: f32) -> [2]f32 {
	n := len(points)
	if n == 0 {
		return {}
	}
	if total <= 0 || !path_value_finite(total) {
		return points[0]
	}
	pos := s
	if closed {
		pos -= total * math.floor(pos / total)
		if pos < 0 || pos >= total {
			pos = 0
		}
	}
	if pos <= 0 {
		return points[0]
	}
	segments := n if closed else n - 1
	acc: f32
	for i in 0 ..< segments {
		a := points[i]
		b := points[(i + 1) % n]
		_, length := stroke_dir(a, b)
		if length <= 0 {
			continue
		}
		if pos <= acc + length {
			t := (pos - acc) / length
			return a + (b - a) * t
		}
		acc += length
	}
	if closed {
		return points[0]
	}
	return points[n - 1]
}

// Stroke_Seq iterates one dash/solid run ([a,b] in arclength)
// forward or in reverse, yielding interpolated ends and then
// interior vertices in order. O(n) per point, allocation-free.
@(private)
Stroke_Seq :: struct {
	points:  [][2]f32,
	closed:  bool,
	total:   f32,
	a, b:    f32,
	reverse: bool,
	last_s:  f32,
	started: bool,
	done:    bool,
}

@(private)
stroke_seq_make :: proc(points: [][2]f32, closed: bool, total, a, b: f32, reverse: bool) -> Stroke_Seq {
	return Stroke_Seq{points = points, closed = closed, total = total, a = a, b = b, reverse = reverse}
}

@(private)
stroke_seq_next :: proc(seq: ^Stroke_Seq) -> ([2]f32, bool) {
	if seq.done || len(seq.points) == 0 {
		return {}, false
	}
	if !seq.started {
		seq.started = true
		seq.last_s = seq.b if seq.reverse else seq.a
		return stroke_point_at(seq.points, seq.closed, seq.total, seq.last_s), true
	}
	eps: f32 = 0.00001
	found := false
	best_s: f32
	best_pt: [2]f32
	acc: f32
	for i in 0 ..< len(seq.points) {
		if i > 0 {
			_, length := stroke_dir(seq.points[i - 1], seq.points[i])
			acc += length
		}
		occurrences := 2 if seq.closed else 1
		for occ in 0 ..< occurrences {
			cand := acc + f32(occ) * seq.total
			inside := false
			if seq.reverse {
				inside = cand < seq.last_s - eps && cand > seq.a + eps
			} else {
				inside = cand > seq.last_s + eps && cand < seq.b - eps
			}
			if inside && (!found || (seq.reverse && cand > best_s) || (!seq.reverse && cand < best_s)) {
				found = true
				best_s = cand
				best_pt = seq.points[i]
			}
		}
	}
	if found {
		seq.last_s = best_s
		return best_pt, true
	}
	seq.done = true
	end_s := seq.a if seq.reverse else seq.b
	return stroke_point_at(seq.points, seq.closed, seq.total, end_s), true
}

// ---- open run outline ----

@(private)
Stroke_Open :: struct {
	em:        ^Stroke_Emitter,
	norm:      ^Stroke_Norm,
	start_pt:  [2]f32,
	curr:      [2]f32,
	dir_in:    [2]f32,
	first_dir: [2]f32,
	last_pt:   [2]f32,
	has_curr:  bool,
	has_prev:  bool,
}

@(private)
stroke_open_feed :: proc(st: ^Stroke_Open, p: [2]f32) {
	if !st.has_curr {
		st.curr = p
		st.start_pt = p
		st.has_curr = true
		return
	}
	if !st.has_prev {
		d, _ := stroke_dir(st.curr, p)
		if d == {} {
			return
		}
		st.first_dir = d
		pt := stroke_side_point(st.curr, d, 1, st.norm.half)
		if st.norm.cap == .Square {
			pt -= d * st.norm.half
		}
		stroke_emitter_point(st.em, pt)
		st.curr = p
		st.has_prev = true
		st.dir_in = d
		return
	}
	d_out, _ := stroke_dir(st.curr, p)
	if d_out == {} {
		return
	}
	buf: [24][2]f32
	count := stroke_join_points(st.curr, st.dir_in, d_out, 1, st.norm.half, st.norm, &buf)
	for i in 0 ..< count {
		stroke_emitter_point(st.em, buf[i])
	}
	st.curr = p
	st.dir_in = d_out
}

@(private)
stroke_open_finish_left :: proc(st: ^Stroke_Open) {
	if !st.has_curr || !st.has_prev {
		return
	}
	st.last_pt = st.curr
	pt := stroke_side_point(st.curr, st.dir_in, 1, st.norm.half)
	if st.norm.cap == .Square {
		pt += st.dir_in * st.norm.half
	}
	stroke_emitter_point(st.em, pt)
}

@(private)
stroke_open_end_cap :: proc(st: ^Stroke_Open) {
	switch st.norm.cap {
	case .Butt:
		stroke_emitter_point(st.em, stroke_side_point(st.last_pt, st.dir_in, -1, st.norm.half))
	case .Square:
		pt := stroke_side_point(st.last_pt, st.dir_in, -1, st.norm.half)
		pt += st.dir_in * st.norm.half
		stroke_emitter_point(st.em, pt)
	case .Round:
		n := stroke_perp(st.dir_in)
		a0 := math.atan2(n[1], n[0])
		for i in 1 ..= 12 {
			angle := a0 - f32(math.PI) * f32(i) / 12
			stroke_emitter_point(st.em, st.last_pt + st.norm.half * [2]f32{math.cos(angle), math.sin(angle)})
		}
	}
}

@(private)
stroke_open_right :: proc(st: ^Stroke_Open, points: [][2]f32, closed: bool, total, a, b: f32) {
	seq := stroke_seq_make(points, closed, total, a, b, true)
	first, ok := stroke_seq_next(&seq)
	if !ok {
		return
	}
	curr := first
	dir_in: [2]f32
	has_dir := false
	for {
		p, nok := stroke_seq_next(&seq)
		if !nok {
			break
		}
		if !has_dir {
			d, _ := stroke_dir(curr, p)
			if d == {} {
				continue
			}
			dir_in = d
			curr = p
			has_dir = true
			continue
		}
		d_out, _ := stroke_dir(curr, p)
		if d_out == {} {
			continue
		}
		buf: [24][2]f32
		count := stroke_join_points(curr, dir_in, d_out, 1, st.norm.half, st.norm, &buf)
		for i in 0 ..< count {
			stroke_emitter_point(st.em, buf[i])
		}
		curr = p
		dir_in = d_out
	}
	if !has_dir {
		return
	}
	pt := stroke_side_point(curr, dir_in, 1, st.norm.half)
	if st.norm.cap == .Square {
		pt += dir_in * st.norm.half
	}
	stroke_emitter_point(st.em, pt)
}

@(private)
stroke_open_start_cap :: proc(st: ^Stroke_Open) {
	if st.norm.cap != .Round {
		return
	}
	rvec := -stroke_perp(st.first_dir)
	a0 := math.atan2(rvec[1], rvec[0])
	for i in 1 ..< 12 {
		angle := a0 - f32(math.PI) * f32(i) / 12
		stroke_emitter_point(st.em, st.start_pt + st.norm.half * [2]f32{math.cos(angle), math.sin(angle)})
	}
}

// stroke_outline_open_run outlines one open run ([a,b] in
// arclength) as a single closed polygon.
@(private)
stroke_outline_open_run :: proc(em: ^Stroke_Emitter, norm: ^Stroke_Norm, points: [][2]f32, closed: bool, total, a, b: f32) {
	if b <= a {
		return
	}
	st := Stroke_Open{em = em, norm = norm}
	seq := stroke_seq_make(points, closed, total, a, b, false)
	for {
		p, ok := stroke_seq_next(&seq)
		if !ok {
			break
		}
		stroke_open_feed(&st, p)
	}
	stroke_open_finish_left(&st)
	if !st.has_prev {
		return
	}
	stroke_open_end_cap(&st)
	stroke_open_right(&st, points, closed, total, a, b)
	stroke_open_start_cap(&st)
	stroke_emitter_close(em)
}

// stroke_outline_closed_loop outlines a solid closed path as
// two opposite-winding loops (outer ring, inner hole).
@(private)
stroke_outline_closed_loop :: proc(em: ^Stroke_Emitter, norm: ^Stroke_Norm, points: [][2]f32) {
	n := len(points)
	for i in 0 ..< n {
		v := points[i]
		prev_pt := points[(i - 1 + n) % n]
		next_pt := points[(i + 1) % n]
		d_in, _ := stroke_dir(prev_pt, v)
		d_out, _ := stroke_dir(v, next_pt)
		if d_in == {} || d_out == {} {
			continue
		}
		buf: [24][2]f32
		count := stroke_join_points(v, d_in, d_out, 1, norm.half, norm, &buf)
		for j in 0 ..< count {
			stroke_emitter_point(em, buf[j])
		}
	}
	stroke_emitter_close(em)
	// Reversed traversal: its perp side is the original
	// opposite side, wound the other way.
	for i in 0 ..< n {
		v := points[(n - i) % n]
		prev_pt := points[(n - (i - 1 + n) % n) % n]
		next_pt := points[(n - ((i + 1) % n)) % n]
		d_in, _ := stroke_dir(prev_pt, v)
		d_out, _ := stroke_dir(v, next_pt)
		if d_in == {} || d_out == {} {
			continue
		}
		buf: [24][2]f32
		count := stroke_join_points(v, d_in, d_out, 1, norm.half, norm, &buf)
		for j in 0 ..< count {
			stroke_emitter_point(em, buf[j])
		}
	}
	stroke_emitter_close(em)
}

// stroke_outline_dot draws a zero-length subpath.
@(private)
stroke_outline_dot :: proc(em: ^Stroke_Emitter, norm: ^Stroke_Norm, centre: [2]f32) {
	switch norm.cap {
	case .Butt:
		return
	case .Square:
		h := norm.half
		stroke_emitter_point(em, centre + [2]f32{-h, -h})
		stroke_emitter_point(em, centre + [2]f32{h, -h})
		stroke_emitter_point(em, centre + [2]f32{h, h})
		stroke_emitter_point(em, centre + [2]f32{-h, h})
		stroke_emitter_close(em)
	case .Round:
		steps := 16
		for i in 0 ..< steps {
			angle := f32(math.TAU) * f32(i) / f32(steps)
			stroke_emitter_point(em, centre + norm.half * [2]f32{math.cos(angle), math.sin(angle)})
		}
		stroke_emitter_close(em)
	}
}

// stroke_closed_dash_runs outlines dashed runs of a closed
// path, merging a run that crosses the seam point.
@(private)
stroke_closed_dash_runs :: proc(em: ^Stroke_Emitter, norm: ^Stroke_Norm, points: [][2]f32, total: f32) {
	eps: f32 = 0.0001
	walk: Stroke_Dash_Walk
	stroke_dash_walk_init(&walk, points, true, total, norm)
	first_a, first_b, last_a, last_b: f32
	count := 0
	for {
		a, b, ok := stroke_dash_next_interval(&walk)
		if !ok {
			break
		}
		if count == 0 {
			first_a = a
			first_b = b
		}
		last_a = a
		last_b = b
		count += 1
	}
	if count == 0 {
		return
	}
	on_before_end, boundary_end := stroke_dash_phase_before(norm, total)
	_, boundary_start := stroke_dash_phase_before(norm, 0)
	on_start := norm.start_idx % 2 == 0
	merged := on_start && on_before_end && !boundary_start && !boundary_end &&
		first_a <= eps && last_b >= total - eps && count >= 2
	if merged {
		stroke_outline_open_run(em, norm, points, true, total, last_a, total + first_b)
	}
	walk2: Stroke_Dash_Walk
	stroke_dash_walk_init(&walk2, points, true, total, norm)
	skipped := false
	for {
		a, b, ok := stroke_dash_next_interval(&walk2)
		if !ok {
			break
		}
		if !skipped {
			skipped = true
			if merged {
				continue
			}
		}
		if merged && a >= last_a - eps {
			break
		}
		stroke_outline_open_run(em, norm, points, true, total, a, b)
	}
}

// stroke_walk_subpath emits the outline of one subpath.
@(private)
stroke_walk_subpath :: proc(em: ^Stroke_Emitter, norm: ^Stroke_Norm, sp: Path_Subpath) {
	n := len(sp.points)
	if n == 0 {
		return
	}
	closed := sp.closed && n >= 3
	total := stroke_path_length(sp.points, sp.closed)
	if n == 1 || total <= 0 {
		stroke_outline_dot(em, norm, sp.points[0])
		return
	}
	if closed && !norm.has_dash {
		stroke_outline_closed_loop(em, norm, sp.points)
		return
	}
	if norm.has_dash {
		if closed {
			stroke_closed_dash_runs(em, norm, sp.points, total)
			return
		}
		walk: Stroke_Dash_Walk
		stroke_dash_walk_init(&walk, sp.points, false, total, norm)
		for {
			a, b, ok := stroke_dash_next_interval(&walk)
			if !ok {
				break
			}
			stroke_outline_open_run(em, norm, sp.points, false, total, a, b)
		}
		return
	}
	stroke_outline_open_run(em, norm, sp.points, false, total, 0, total)
}

@(private)
stroke_walk_all :: proc(em: ^Stroke_Emitter, norm: ^Stroke_Norm, subpaths: []Path_Subpath) {
	for sp in subpaths {
		stroke_walk_subpath(em, norm, sp)
	}
}

// ---- raster/bounds emit contexts ----

@(private)
Stroke_Emit_Ctx :: struct {
	transform: Affine,
	sink:      ^Raster_Sink,
	lo, hi:    [2]f32,
	has:       bool,
}

@(private)
stroke_emit_include :: proc(ctx: ^Stroke_Emit_Ctx, p: [2]f32) {
	if !ctx.has {
		ctx.lo = p
		ctx.hi = p
		ctx.has = true
		return
	}
	ctx.lo[0] = min(ctx.lo[0], p[0])
	ctx.lo[1] = min(ctx.lo[1], p[1])
	ctx.hi[0] = max(ctx.hi[0], p[0])
	ctx.hi[1] = max(ctx.hi[1], p[1])
}

@(private)
stroke_emit_edge :: proc(user: rawptr, a, b: [2]f32) {
	ctx := cast(^Stroke_Emit_Ctx)user
	da := transform_apply(ctx.transform, a)
	db := transform_apply(ctx.transform, b)
	if ctx.sink != nil {
		raster_add_segment(ctx.sink, da, db)
		return
	}
	stroke_emit_include(ctx, da)
	stroke_emit_include(ctx, db)
}

@(private)
Stroke_Raster_Source :: struct {
	subpaths:  []Path_Subpath,
	norm:      Stroke_Norm,
	transform: Affine,
}

@(private)
stroke_raster_emit :: proc(user: rawptr, sink: ^Raster_Sink) {
	src := cast(^Stroke_Raster_Source)user
	ctx := Stroke_Emit_Ctx{transform = src.transform, sink = sink}
	em := Stroke_Emitter{emit = stroke_emit_edge, user = &ctx}
	stroke_walk_all(&em, &src.norm, src.subpaths)
}

