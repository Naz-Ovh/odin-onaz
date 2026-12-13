// Path builder for onaz:gfx/canvas: move/line/quadratic/cubic/arc/
// close segments in user space, adaptive flattening to polylines,
// and a device-space edge walk the rasterizer consumes.
//
// The builder owns a segment list allocated with the allocator given
// to path_builder_init (or context.allocator when a verb is the
// first use of a zero builder). Building allocates; filling does
// not. Segments are stored untransformed: the canvas transform at
// fill time maps them to device space, and curve flattening happens
// there, so the tolerance is in device pixels at fill time
// (path_builder_flatten's tolerance is in path coordinates).
package canvas

import "core:math"

// Path_Verb identifies one builder segment.
Path_Verb :: enum {
	Move_To,
	Line_To,
	Quad_To,
	Cubic_To,
	Close,
}

// Path_Segment is one builder verb. Point fields by verb:
// Move_To/Line_To: p0 is the point. Quad_To: p0 control, p1 end.
// Cubic_To: p0/p1 controls, p2 end. Close: points unused.
// Arcs are decomposed into Cubic_To segments by path_arc_to, so the
// walk and the flattener only ever see lines and beziers.
Path_Segment :: struct {
	verb:    Path_Verb,
	p0, p1:  [2]f32,
	p2:      [2]f32,
}

// Path_Builder accumulates segments. The zero value is valid and
// empty; the first verb allocates the segment list lazily.
Path_Builder :: struct {
	segments:   [dynamic]Path_Segment,
	current:    [2]f32,
	start:      [2]f32,
	has_current: bool,
}

// PATH_FLATTEN_MAX_DEPTH bounds curve subdivision recursion. Curve
// deviation shrinks roughly fourfold per level, so 16 levels bound
// the segment count per curve without giving up visible accuracy.
PATH_FLATTEN_MAX_DEPTH :: 16

// Path_Edge_Emit receives one flattened device-space edge a->b.
Path_Edge_Emit :: proc(user: rawptr, a, b: [2]f32)

// path_builder_init binds an allocator and preallocates storage.
// False when b is nil or already initialized (free it first).
@(require_results)
path_builder_init :: proc(b: ^Path_Builder, allocator := context.allocator) -> bool {
	if b == nil || cap(b.segments) > 0 || len(b.segments) > 0 {
		return false
	}
	b.segments = make([dynamic]Path_Segment, 0, 64, allocator)
	return true
}

// path_builder_free releases the segment storage and zeroes b.
path_builder_free :: proc(b: ^Path_Builder) {
	if b == nil {
		return
	}
	delete(b.segments)
	b^ = {}
}

// path_builder_clear drops every segment (capacity is kept) and
// forgets the current point.
path_builder_clear :: proc(b: ^Path_Builder) {
	if b == nil {
		return
	}
	_ = resize(&b.segments, 0)
	b.current = {}
	b.start = {}
	b.has_current = false
}

// path_builder_count returns the segment count.
path_builder_count :: proc(b: ^Path_Builder) -> int {
	if b == nil {
		return 0
	}
	return len(b.segments)
}

@(private)
path_value_finite :: proc(v: f32) -> bool {
	return v == v && abs(v) != math.INF_F32
}

@(private)
path_point_finite :: proc(p: [2]f32) -> bool {
	return path_value_finite(p[0]) && path_value_finite(p[1])
}

// path_move_to starts a new subpath at p. False on allocation
// failure or a nil builder; non-finite points are also rejected.
@(require_results)
path_move_to :: proc(b: ^Path_Builder, p: [2]f32) -> bool {
	if b == nil || !path_point_finite(p) {
		return false
	}
	if append(&b.segments, Path_Segment{verb = .Move_To, p0 = p}) == 0 {
		return false
	}
	b.current = p
	b.start = p
	b.has_current = true
	return true
}

// path_line_to adds a straight edge to p. With no current point it
// behaves as path_move_to.
@(require_results)
path_line_to :: proc(b: ^Path_Builder, p: [2]f32) -> bool {
	if b == nil || !path_point_finite(p) {
		return false
	}
	if !b.has_current {
		return path_move_to(b, p)
	}
	if append(&b.segments, Path_Segment{verb = .Line_To, p0 = p}) == 0 {
		return false
	}
	b.current = p
	return true
}

// path_quad_to adds a quadratic bezier with control c ending at p.
// With no current point it behaves as a move to p.
@(require_results)
path_quad_to :: proc(b: ^Path_Builder, c, p: [2]f32) -> bool {
	if b == nil || !path_point_finite(c) || !path_point_finite(p) {
		return false
	}
	if !b.has_current {
		return path_move_to(b, p)
	}
	if append(&b.segments, Path_Segment{verb = .Quad_To, p0 = c, p1 = p}) == 0 {
		return false
	}
	b.current = p
	return true
}

// path_cubic_to adds a cubic bezier with controls c1, c2 ending at
// p. With no current point it behaves as a move to p.
@(require_results)
path_cubic_to :: proc(b: ^Path_Builder, c1, c2, p: [2]f32) -> bool {
	if b == nil || !path_point_finite(c1) || !path_point_finite(c2) || !path_point_finite(p) {
		return false
	}
	if !b.has_current {
		return path_move_to(b, p)
	}
	if append(&b.segments, Path_Segment{verb = .Cubic_To, p0 = c1, p1 = c2, p2 = p}) == 0 {
		return false
	}
	b.current = p
	return true
}

// path_close closes the current subpath with a straight edge back
// to its start; the current point becomes the start point, so a
// following line continues from there (SVG semantics). Closing
// with no current point is a no-op success.
@(require_results)
path_close :: proc(b: ^Path_Builder) -> bool {
	if b == nil {
		return false
	}
	if !b.has_current {
		return true
	}
	if append(&b.segments, Path_Segment{verb = .Close}) == 0 {
		return false
	}
	b.current = b.start
	return true
}

// path_rect adds an axis-aligned rectangle contour (in user space).
@(require_results)
path_rect :: proc(b: ^Path_Builder, x, y, w, h: f32) -> bool {
	if !path_move_to(b, {x, y}) {
		return false
	}
	if !path_line_to(b, {x + w, y}) {
		return false
	}
	if !path_line_to(b, {x + w, y + h}) {
		return false
	}
	if !path_line_to(b, {x, y + h}) {
		return false
	}
	return path_close(b)
}

// path_arc_point returns the point at angle on a circle.
@(private)
path_arc_point :: proc(center: [2]f32, radius, angle: f32) -> [2]f32 {
	return {center[0] + radius * math.cos(angle), center[1] + radius * math.sin(angle)}
}

// path_arc_to adds a circular arc from start_angle to end_angle
// (radians, y-down: positive angles run clockwise on screen).
// clockwise selects the sweep direction; the sweep is normalized
// into one turn at most, so equal angles add no arc (but do connect
// the current point to the arc start), and 0 -> 2*pi clockwise is a
// full circle. The arc is stored as cubic segments of at most 90
// degrees (the standard kappa approximation, radial error well
// under 0.1% of the radius), so later flattening bounds the total
// error by tolerance plus that approximation error. If there is no
// current point a move to the arc start is added; otherwise a line
// to the arc start is added when it differs from the current point.
@(require_results)
path_arc_to :: proc(b: ^Path_Builder, center: [2]f32, radius, start_angle, end_angle: f32, clockwise: bool) -> bool {
	if b == nil || radius < 0 || !path_point_finite(center) ||
	   !path_value_finite(radius) || !path_value_finite(start_angle) || !path_value_finite(end_angle) {
		return false
	}
	if radius == 0 {
		return path_line_to(b, center)
	}
	tau := f32(math.TAU)
	sweep := end_angle - start_angle
	if clockwise {
		if sweep > tau {
			sweep = tau
		}
		if sweep < 0 {
			sweep -= tau * math.floor(sweep / tau)
			if sweep == 0 {
				sweep = tau
			}
		}
	} else {
		if sweep < -tau {
			sweep = -tau
		}
		if sweep > 0 {
			sweep -= tau * math.floor(sweep / tau)
			if sweep == 0 {
				sweep = -tau
			}
		}
	}
	arc_start := path_arc_point(center, radius, start_angle)
	if !path_line_to(b, arc_start) {
		return false
	}
	if sweep == 0 {
		return true
	}
	steps := max(1, int(math.ceil(abs(sweep) / (f32(math.PI) / 2))))
	for i in 0 ..< steps {
		a0 := start_angle + sweep * f32(i) / f32(steps)
		a1 := start_angle + sweep * f32(i + 1) / f32(steps)
		p0 := path_arc_point(center, radius, a0)
		p3 := path_arc_point(center, radius, a1)
		k := radius * (4.0 / 3.0) * math.tan((a1 - a0) / 4)
		p1 := p0 + k * [2]f32{-math.sin(a0), math.cos(a0)}
		p2 := p3 - k * [2]f32{-math.sin(a1), math.cos(a1)}
		if !path_cubic_to(b, p1, p2, p3) {
			return false
		}
	}
	return true
}

// path_circle adds a full circle contour.
@(require_results)
path_circle :: proc(b: ^Path_Builder, center: [2]f32, radius: f32) -> bool {
	if b == nil || radius < 0 || !path_point_finite(center) || !path_value_finite(radius) {
		return false
	}
	if radius == 0 {
		return path_move_to(b, center)
	}
	if !path_move_to(b, {center[0] + radius, center[1]}) {
		return false
	}
	if !path_arc_to(b, center, radius, 0, f32(math.TAU), true) {
		return false
	}
	return path_close(b)
}

// ---- adaptive flattening ----

// path_point_mid returns the midpoint of a and b.
@(private)
path_point_mid :: proc(a, b: [2]f32) -> [2]f32 {
	return {(a[0] + b[0]) / 2, (a[1] + b[1]) / 2}
}

// path_line_distance returns the perpendicular distance from p to
// the infinite line through a and b (to a itself when a == b).
@(private)
path_line_distance :: proc(p, a, b: [2]f32) -> f32 {
	dx := b[0] - a[0]
	dy := b[1] - a[1]
	len2 := dx * dx + dy * dy
	if len2 == 0 {
		ex := p[0] - a[0]
		ey := p[1] - a[1]
		return math.sqrt(ex * ex + ey * ey)
	}
	return abs(dx * (p[1] - a[1]) - dy * (p[0] - a[0])) / math.sqrt(len2)
}

@(private)
path_flatten_cubic :: proc(a, c1, c2, b: [2]f32, tol: f32, depth: int, emit: proc(user: rawptr, p: [2]f32), user: rawptr) {
	deviation := max(path_line_distance(c1, a, b), path_line_distance(c2, a, b))
	// A cubic's deviation from its chord is at most 3/4 of the inner
	// controls' distance to the chord line (Bernstein weights of the
	// inner controls sum to 3t(1-t) <= 3/4), so this test bounds the
	// flattening error by tol.
	if depth >= PATH_FLATTEN_MAX_DEPTH || deviation <= tol * (4.0 / 3.0) {
		emit(user, b)
		return
	}
	q0 := path_point_mid(a, c1)
	q1 := path_point_mid(c1, c2)
	q2 := path_point_mid(c2, b)
	r0 := path_point_mid(q0, q1)
	r1 := path_point_mid(q1, q2)
	s := path_point_mid(r0, r1)
	path_flatten_cubic(a, q0, r0, s, tol, depth + 1, emit, user)
	path_flatten_cubic(s, r1, q2, b, tol, depth + 1, emit, user)
}

@(private)
path_flatten_quad :: proc(a, c, b: [2]f32, tol: f32, depth: int, emit: proc(user: rawptr, p: [2]f32), user: rawptr) {
	// A quadratic's deviation from its chord is at most half the
	// control point's distance to the chord line.
	if depth >= PATH_FLATTEN_MAX_DEPTH || path_line_distance(c, a, b) <= tol * 2 {
		emit(user, b)
		return
	}
	ac := path_point_mid(a, c)
	cb := path_point_mid(c, b)
	m := path_point_mid(ac, cb)
	path_flatten_quad(a, ac, m, tol, depth + 1, emit, user)
	path_flatten_quad(m, cb, b, tol, depth + 1, emit, user)
}

// path_effective_tolerance clamps a flattening tolerance into a
// sane range: non-finite falls back to the default, tiny values are
// floored so subdivision depth stays bounded on huge coordinates.
@(private)
path_effective_tolerance :: proc(tol: f32) -> f32 {
	if !path_value_finite(tol) {
		return PATH_DEFAULT_TOLERANCE
	}
	return max(tol, 0.0001)
}

// Flattened_Path is the polyline output of path_builder_flatten:
// subpaths slice into the single points backing array. Free both
// with flattened_path_free and the same allocator used to flatten.
Flattened_Path :: struct {
	subpaths: []Path_Subpath,
	points:   [][2]f32,
}

// flattened_path_free releases a Flattened_Path (either slice may
// be nil) and zeroes it.
flattened_path_free :: proc(f: ^Flattened_Path, allocator := context.allocator) {
	if f == nil {
		return
	}
	if raw_data(f.subpaths) != nil {
		free(raw_data(f.subpaths), allocator)
	}
	if raw_data(f.points) != nil {
		free(raw_data(f.points), allocator)
	}
	f^ = {}
}

@(private)
Path_Flatten_Range :: struct {
	start, end: int,
	closed:     bool,
}

@(private)
Path_Flatten_State :: struct {
	points:       [dynamic][2]f32,
	ranges:       [dynamic]Path_Flatten_Range,
	contour_lo:   int,
	contour_open: bool,
	start:        [2]f32,
	ok:           bool,
}

@(private)
path_flatten_add :: proc(s: ^Path_Flatten_State, p: [2]f32) {
	if !s.ok {
		return
	}
	if append(&s.points, p) == 0 {
		s.ok = false
	}
}

@(private)
path_flatten_finish :: proc(s: ^Path_Flatten_State, closed: bool) {
	if !s.contour_open {
		return
	}
	s.contour_open = false
	if !s.ok {
		return
	}
	if append(&s.ranges, Path_Flatten_Range{s.contour_lo, len(s.points), closed}) == 0 {
		s.ok = false
	}
}

@(private)
path_flatten_point :: proc(user: rawptr, p: [2]f32) {
	s := cast(^Path_Flatten_State)user
	if !s.contour_open {
		s.contour_open = true
		s.contour_lo = len(s.points)
		s.start = p
	}
	path_flatten_add(s, p)
}

// path_builder_flatten converts the builder to polylines in path
// coordinates with the given deviation tolerance. Contour slices
// share one points array; free with flattened_path_free. False
// (and an empty result) on allocation failure.
@(require_results)
path_builder_flatten :: proc(b: ^Path_Builder, tolerance: f32, allocator := context.allocator) -> (Flattened_Path, bool) {
	if b == nil {
		return {}, false
	}
	tol := path_effective_tolerance(tolerance)
	state: Path_Flatten_State
	state.points = make([dynamic][2]f32, 0, 64, allocator)
	state.ranges = make([dynamic]Path_Flatten_Range, 0, 8, allocator)
	state.ok = true
	current: [2]f32
	for seg in b.segments {
		switch seg.verb {
		case .Move_To:
			path_flatten_finish(&state, false)
			current = seg.p0
			path_flatten_point(&state, seg.p0)
		case .Line_To:
			current = seg.p0
			path_flatten_point(&state, seg.p0)
		case .Quad_To:
			if !state.contour_open {
				current = seg.p1
				path_flatten_point(&state, seg.p1)
			} else {
				path_flatten_quad(current, seg.p0, seg.p1, tol, 0, path_flatten_point, &state)
				current = seg.p1
			}
		case .Cubic_To:
			if !state.contour_open {
				current = seg.p2
				path_flatten_point(&state, seg.p2)
			} else {
				path_flatten_cubic(current, seg.p0, seg.p1, seg.p2, tol, 0, path_flatten_point, &state)
				current = seg.p2
			}
		case .Close:
			if state.contour_open {
				path_flatten_finish(&state, true)
				current = state.start
			}
		}
	}
	path_flatten_finish(&state, false)
	if !state.ok {
		delete(state.points)
		delete(state.ranges)
		return {}, false
	}
	points := state.points[:]
	subpaths := make([]Path_Subpath, len(state.ranges), allocator)
	for span, i in state.ranges {
		subpaths[i] = Path_Subpath{points = points[span.start:span.end], closed = span.closed}
	}
	delete(state.ranges)
	result := Flattened_Path{subpaths = subpaths, points = points}
	// The points backing now belongs to the result; the state
	// header is dropped without freeing it.
	return result, true
}

// ---- device-space edge walk (rasterizer input) ----

@(private)
Path_Edge_Tracker :: struct {
	prev: [2]f32,
	emit: Path_Edge_Emit,
	user: rawptr,
}

@(private)
path_edge_track_point :: proc(user: rawptr, p: [2]f32) {
	tracker := cast(^Path_Edge_Tracker)user
	tracker.emit(tracker.user, tracker.prev, p)
	tracker.prev = p
}

// path_builder_walk emits every flattened edge of the builder in
// device space: each user point is mapped by transform first, then
// curves subdivide against tolerance (device pixels). Implicit
// closing edges are emitted for .Close segments; for filling, the
// rasterizer also closes every contour implicitly.
path_builder_walk :: proc(b: ^Path_Builder, transform: Affine, tolerance: f32, emit: Path_Edge_Emit, user: rawptr) {
	if b == nil || emit == nil {
		return
	}
	tol := path_effective_tolerance(tolerance)
	tracker := Path_Edge_Tracker{emit = emit, user = user}
	current: [2]f32
	start: [2]f32
	has := false
	for seg in b.segments {
		switch seg.verb {
		case .Move_To:
			if has && current != start {
				emit(user, current, start)
			}
			current = transform_apply(transform, seg.p0)
			start = current
			has = true
		case .Line_To:
			end := transform_apply(transform, seg.p0)
			if !has {
				current = end
				start = end
				has = true
				continue
			}
			emit(user, current, end)
			current = end
		case .Quad_To:
			end := transform_apply(transform, seg.p1)
			if !has {
				current = end
				start = end
				has = true
				continue
			}
			tracker.prev = current
			path_flatten_quad(current, transform_apply(transform, seg.p0), end, tol, 0, path_edge_track_point, &tracker)
			current = end
		case .Cubic_To:
			end := transform_apply(transform, seg.p2)
			if !has {
				current = end
				start = end
				has = true
				continue
			}
			tracker.prev = current
			path_flatten_cubic(current, transform_apply(transform, seg.p0), transform_apply(transform, seg.p1), end, tol, 0, path_edge_track_point, &tracker)
			current = end
		case .Close:
			if has {
				emit(user, current, start)
				current = start
			}
		}
	}
	if has && current != start {
		emit(user, current, start)
	}
}

// path_builder_bounds returns the device-space bounds of every
// builder point (control points included, so the box is a
// conservative hull of the flattened curves) under transform.
// ok is false for an empty builder.
@(private)
path_builder_bounds :: proc(b: ^Path_Builder, transform: Affine) -> (lo, hi: [2]f32, ok: bool) {
	if b == nil {
		return {}, {}, false
	}
	include :: proc(p: [2]f32, lo, hi: ^[2]f32, ok: ^bool) {
		if !path_point_finite(p) {
			return
		}
		if !ok^ {
			lo^ = p
			hi^ = p
			ok^ = true
			return
		}
		lo^[0] = min(lo^[0], p[0])
		lo^[1] = min(lo^[1], p[1])
		hi^[0] = max(hi^[0], p[0])
		hi^[1] = max(hi^[1], p[1])
	}
	for seg in b.segments {
		switch seg.verb {
		case .Move_To, .Line_To:
			include(transform_apply(transform, seg.p0), &lo, &hi, &ok)
		case .Quad_To:
			include(transform_apply(transform, seg.p0), &lo, &hi, &ok)
			include(transform_apply(transform, seg.p1), &lo, &hi, &ok)
		case .Cubic_To:
			include(transform_apply(transform, seg.p0), &lo, &hi, &ok)
			include(transform_apply(transform, seg.p1), &lo, &hi, &ok)
			include(transform_apply(transform, seg.p2), &lo, &hi, &ok)
		case .Close:
		}
	}
	return lo, hi, ok
}
