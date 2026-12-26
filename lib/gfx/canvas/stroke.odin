// Outlined stroker for onaz:gfx/canvas (C3): a path is turned
// into outline polygons (generated in user space, so stroke
// width is in user units under the canvas transform) and filled
// by the scanline rasterizer. Join styles are Miter (with limit),
// Round and Bevel; caps are Butt, Square and Round; dashes are
// an alternating on/off length array with an offset.
//
// The outline is streamed, never materialized: the generator
// walks each run forward (left side, end cap), then in reverse
// (right side, start cap), emitting polygon edges through a
// callback. The rasterizer re-walks those edges per scanline
// exactly like builder fills, so stroking allocates nothing and
// needs no scratch buffer at any path size.
//
// Hairlines: width 0 means a 1-device-pixel hairline (scaled
// into user units by the transform scale factor). This is the
// stroke_path_paint rule only; legacy stroke_path and
// stroke_polyline draw nothing at width 0, as before. Widths
// between 0 and 1 are kept fractional: exact area coverage
// gives them proportional coverage (a centred 0.5px line
// covers its pixel row by half) instead of snapping to 1px.
// Negative or non-finite widths draw nothing. A zero-length
// subpath draws a dot for round/square caps (SVG behaviour)
// and nothing for butt caps.
//
// Miter limit follows SVG: the ratio of the miter length
// (inner corner to outer tip) to the stroke width, which is
// 1/sin(theta/2) for interior angle theta; exceeding the limit
// falls back to a bevel join. A zero or non-finite limit means
// the default 4; limits are clamped to at least 1.
package canvas

import "core:math"

// Line_Join selects the outline at a path vertex.
Line_Join :: enum {
	Miter,
	Round,
	Bevel,
}

// Line_Cap selects the outline at an open run end.
Line_Cap :: enum {
	Butt,
	Square,
	Round,
}

// Stroke_Style is the full stroke state apart from the paint.
// The zero value is a hairline with miter joins, butt caps and
// the default miter limit of 4. dash is an alternating
// on/off/on... length array in user units (an odd-length array
// repeats as its own inverse phase); dash_offset shifts the
// pattern start along the path (may be negative). Any
// non-positive or non-finite dash entry makes the stroke solid.
Stroke_Style :: struct {
	width:       f32,
	join:        Line_Join,
	cap:         Line_Cap,
	miter_limit: f32,
	dash:        []f32,
	dash_offset: f32,
}

// stroke_style_make builds a solid style (no dashes).
stroke_style_make :: proc(width: f32, join: Line_Join = .Miter, cap: Line_Cap = .Butt, miter_limit: f32 = 4) -> Stroke_Style {
	return Stroke_Style{width = width, join = join, cap = cap, miter_limit = miter_limit}
}

// Stroke_Norm is a validated Stroke_Style for one transform.
@(private)
Stroke_Norm :: struct {
	width:         f32,
	half:          f32,
	join:          Line_Join,
	cap:           Line_Cap,
	miter_limit:   f32,
	dash:          []f32,
	has_dash:      bool,
	pattern_len:   int,
	pattern_total: f32,
	pat_pos0:      f32,
	start_idx:     int,
	start_remain:  f32,
}

// stroke_pattern_value returns pattern entry idx of the
// effective (possibly doubled) dash pattern.
@(private)
stroke_pattern_value :: proc(dash: []f32, idx: int) -> f32 {
	return dash[idx % len(dash)]
}

// stroke_normalize validates style under transform. False for
// negative or non-finite width.
@(require_results)
@(private)
stroke_normalize :: proc(style: Stroke_Style, transform: Affine) -> (Stroke_Norm, bool) {
	if !path_value_finite(style.width) || style.width < 0 {
		return {}, false
	}
	width := style.width
	if width == 0 {
		scale := transform_scale_factor(transform)
		if scale > 0 && path_value_finite(scale) {
			width = 1 / scale
		} else {
			width = 1
		}
	}
	limit := style.miter_limit
	if !path_value_finite(limit) || limit <= 0 {
		limit = 4
	}
	limit = max(limit, 1)
	norm := Stroke_Norm{
		width = width, half = width / 2, join = style.join, cap = style.cap,
		miter_limit = limit, dash = style.dash,
	}
	has_dash := len(style.dash) > 0
	if has_dash {
		for v in style.dash {
			if !path_value_finite(v) || v <= 0 {
				has_dash = false
				break
			}
		}
	}
	if has_dash {
		total: f32
		for v in style.dash {
			total += v
		}
		pattern_len := len(style.dash)
		if pattern_len % 2 == 1 {
			pattern_len *= 2
			total *= 2
		}
		if !path_value_finite(total) || total <= 0 {
			has_dash = false
		} else {
			norm.pattern_len = pattern_len
			norm.pattern_total = total
			offset := style.dash_offset
			if !path_value_finite(offset) {
				offset = 0
			}
			off := offset - total * math.floor(offset / total)
			idx := 0
			remain := stroke_pattern_value(style.dash, 0)
			for off >= remain {
				off -= remain
				idx = (idx + 1) % pattern_len
				remain = stroke_pattern_value(style.dash, idx)
			}
			remain -= off
			if remain <= 0 {
				idx = (idx + 1) % pattern_len
				remain = stroke_pattern_value(style.dash, idx)
			}
			norm.start_idx = idx
			norm.start_remain = remain
			consumed: f32
			for i in 0 ..< idx {
				consumed += stroke_pattern_value(style.dash, i)
			}
			norm.pat_pos0 = consumed + (stroke_pattern_value(style.dash, idx) - remain)
		}
	}
	norm.has_dash = has_dash
	return norm, true
}

// stroke_dash_phase_before returns (on, boundary): whether the
// dash phase just before arclength s is on, and whether s lands
// exactly on a pattern boundary. Used for closed-path dash
// merging across the seam.
@(private)
stroke_dash_phase_before :: proc(norm: ^Stroke_Norm, s: f32) -> (bool, bool) {
	if !norm.has_dash || norm.pattern_total <= 0 {
		return false, false
	}
	eps: f32 = 0.0001
	pos := norm.pat_pos0 + s
	pos -= norm.pattern_total * math.floor(pos / norm.pattern_total)
	if pos < 0 {
		pos += norm.pattern_total
	}
	cum: f32
	for idx in 0 ..< norm.pattern_len {
		val := stroke_pattern_value(norm.dash, idx)
		if pos >= cum && pos < cum + val {
			boundary := abs(pos - cum) <= eps || abs(pos) <= eps
			on := idx % 2 == 0
			if boundary {
				prev_idx := (idx - 1 + norm.pattern_len) % norm.pattern_len
				on = prev_idx % 2 == 0
			}
			return on, boundary
		}
		cum += val
	}
	return false, true
}

// ---- geometry helpers ----

@(private)
stroke_perp :: proc(d: [2]f32) -> [2]f32 {
	return {-d[1], d[0]}
}

@(private)
stroke_dir :: proc(a, b: [2]f32) -> ([2]f32, f32) {
	dx := b[0] - a[0]
	dy := b[1] - a[1]
	length := math.sqrt(dx * dx + dy * dy)
	if length <= 0 || !path_value_finite(length) {
		return {}, 0
	}
	return {dx / length, dy / length}, length
}

@(private)
stroke_side_point :: proc(v, d: [2]f32, side, half: f32) -> [2]f32 {
	n := stroke_perp(d)
	return v + side * half * n
}

// stroke_offset_intersect intersects the two offset lines for
// one side at vertex v.
@(private)
stroke_offset_intersect :: proc(v, d_in, d_out: [2]f32, side, half: f32) -> [2]f32 {
	p_in := stroke_side_point(v, d_in, side, half)
	p_out := stroke_side_point(v, d_out, side, half)
	cross_in_out := d_in[0] * d_out[1] - d_in[1] * d_out[0]
	if abs(cross_in_out) < 1e-9 {
		return p_in
	}
	rhs := p_out - p_in
	t := (rhs[0] * d_out[1] - rhs[1] * d_out[0]) / cross_in_out
	return p_in + t * d_in
}

// stroke_join_points fills buf with the outline points on one
// side (+1 = perp side, -1 = opposite) at vertex v and returns
// the count (at most 17: round arc endpoints included).
@(private)
stroke_join_points :: proc(v, d_in, d_out: [2]f32, side, half, min_len: f32, norm: ^Stroke_Norm, buf: ^[24][2]f32) -> int {
	p_in := stroke_side_point(v, d_in, side, half)
	p_out := stroke_side_point(v, d_out, side, half)
	cross := d_in[0] * d_out[1] - d_in[1] * d_out[0]
	dot := d_in[0] * d_out[0] + d_in[1] * d_out[1]
	if abs(cross) < 1e-9 && dot > 0 {
		buf[0] = p_in
		return 1
	}
	if abs(cross) < 1e-9 && dot < 0 {
		// Reversal: bevel both sides (degenerate spike).
		buf[0] = p_in
		buf[1] = p_out
		return 2
	}
	is_outer := (side > 0 && cross < 0) || (side < 0 && cross > 0)
	if !is_outer {
		ip := stroke_offset_intersect(v, d_in, d_out, side, half)
		dx := ip[0] - p_in[0]
		dy := ip[1] - p_in[1]
		dist_sq := dx * dx + dy * dy
		if !(dist_sq <= min_len * min_len) {
			buf[0] = p_in
			buf[1] = v
			buf[2] = p_out
			return 3
		}
		buf[0] = ip
		return 1
	}
	switch norm.join {
	case .Bevel:
		buf[0] = p_in
		buf[1] = p_out
		return 2
	case .Miter:
		sin_half_sq := (1 + dot) * 0.5
		ratio: f32 = math.INF_F32
		if sin_half_sq > 0 {
			ratio = 1 / math.sqrt(sin_half_sq)
		}
		if ratio <= norm.miter_limit {
			buf[0] = stroke_offset_intersect(v, d_in, d_out, side, half)
			return 1
		}
		buf[0] = p_in
		buf[1] = p_out
		return 2
	case .Round:
		n_in := side * stroke_perp(d_in)
		a0 := math.atan2(n_in[1], n_in[0])
		sweep := math.atan2(cross, dot)
		steps := int(math.ceil(abs(sweep) / (f32(math.PI) / 12)))
		steps = clamp(steps, 1, 16)
		for i in 0 ..= steps {
			angle := a0 + sweep * f32(i) / f32(steps)
			buf[i] = v + half * [2]f32{math.cos(angle), math.sin(angle)}
		}
		return steps + 1
	}
	buf[0] = p_in
	return 1
}

// stroke_path_paint strokes subpaths with style and paint.
// Points and width are user space (current canvas transform);
// gradient paints evaluate in user space. No allocation.
stroke_path_paint :: proc(c: ^Canvas, subpaths: []Path_Subpath, style: Stroke_Style, paint: Paint) {
	if c == nil || len(subpaths) == 0 {
		return
	}
	transform := canvas_current_transform(c)
	if !transform_is_finite(transform) {
		return
	}
	norm, ok := stroke_normalize(style, transform)
	if !ok {
		return
	}
	ctx, pok := paint_ctx_make(paint, transform)
	if !pok {
		return
	}
	bctx := Stroke_Emit_Ctx{transform = transform}
	em := Stroke_Emitter{emit = stroke_emit_edge, user = &bctx}
	stroke_walk_all(&em, &norm, subpaths)
	if !bctx.has {
		return
	}
	bounds := shape_bounds(c, bctx.lo[0] - 1, bctx.lo[1] - 1, bctx.hi[0] + 1, bctx.hi[1] + 1)
	if bounds.w <= 0 || bounds.h <= 0 {
		return
	}
	src := Stroke_Raster_Source{subpaths = subpaths, norm = norm, transform = transform}
	raster_fill(c, bounds, &ctx, .Nonzero, stroke_raster_emit, &src)
}

// stroke_path_builder_paint strokes a Path_Builder (user
// space) with style and paint. The builder is flattened with
// allocator (freed before returning); stroke_path_paint over
// the flattened subpaths allocates nothing.
stroke_path_builder_paint :: proc(c: ^Canvas, b: ^Path_Builder, style: Stroke_Style, paint: Paint, allocator := context.allocator) -> bool {
	if c == nil || b == nil {
		return false
	}
	flat, ok := path_builder_flatten(b, PATH_DEFAULT_TOLERANCE, allocator)
	if !ok {
		return false
	}
	defer flattened_path_free(&flat, allocator)
	stroke_path_paint(c, flat.subpaths, style, paint)
	return true
}

// stroke_builder_paint is an alias for
// stroke_path_builder_paint.
stroke_builder_paint :: stroke_path_builder_paint

