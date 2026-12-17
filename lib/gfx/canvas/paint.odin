// Paint sources for onaz:gfx/canvas (C4): solid colours, linear
// gradients and radial gradients (centre + radius, with an
// optional focal point), sampled per painted pixel.
//
// A Paint is plain caller data: stop lists are caller slices and
// are never copied or sorted, so a Paint can live on the stack
// and evaluating it allocates nothing. Gradient coordinates are
// user space: at fill time the device pixel centre is mapped
// through the inverse of the canvas transform in effect for that
// fill, which is what "gradient coordinates are transformed by
// the current matrix" means for a per-call paint.
//
// Interpolation between stops is premultiplied (alpha included),
// matching the premultiplied pixel format. Spread applies to the
// gradient parameter t before stop lookup: Pad clamps to [0,1],
// Repeat wraps with period 1, Reflect folds with period 2.
package canvas

import "core:math"

// Spread_Mode selects behaviour outside the gradient range.
Spread_Mode :: enum {
	Pad,
	Repeat,
	Reflect,
}

// Paint_Kind identifies the Paint variant. Solid is the zero
// member, but a zero Paint{} is a transparent solid (paints
// nothing under Source_Over), not an opaque one: build paints
// with paint_solid / paint_linear / paint_radial*.
Paint_Kind :: enum {
	Solid,
	Linear,
	Radial,
}

// Gradient_Stop is one colour stop: offset is the gradient
// parameter (clamped during lookup) and colour is premultiplied.
// Stops are expected in ascending offset order; equal offsets
// make a hard transition (the later stop wins at the offset).
Gradient_Stop :: struct {
	offset: f32,
	color:  Color,
}

// Paint is a fill/stroke source. Which fields are read depends
// on kind: Solid uses color; Linear uses (x0,y0)->(x1,y1);
// Radial uses (cx,cy,radius) and, when focal_set, (fx,fy) as the
// centre of the t=0 circle (SVG-style focal radial; the focal
// point is clamped inside the end circle during evaluation).
// stops and spread are read by both gradient kinds.
Paint :: struct {
	kind:      Paint_Kind,
	color:     Color,
	x0, y0:    f32,
	x1, y1:    f32,
	cx, cy:    f32,
	radius:    f32,
	fx, fy:    f32,
	focal_set: bool,
	stops:     []Gradient_Stop,
	spread:    Spread_Mode,
}

// paint_solid wraps a premultiplied colour as a paint.
paint_solid :: proc(color: Color) -> Paint {
	return Paint{kind = .Solid, color = color}
}

// paint_linear builds a linear gradient from (x0,y0) to (x1,y1)
// in user space. stops is borrowed, not copied.
paint_linear :: proc(x0, y0, x1, y1: f32, stops: []Gradient_Stop, spread: Spread_Mode = .Pad) -> Paint {
	return Paint{kind = .Linear, x0 = x0, y0 = y0, x1 = x1, y1 = y1, stops = stops, spread = spread}
}

// paint_radial builds a radial gradient centred at (cx,cy) with
// the given end radius (focal point = centre). stops is borrowed.
paint_radial :: proc(cx, cy, radius: f32, stops: []Gradient_Stop, spread: Spread_Mode = .Pad) -> Paint {
	p := Paint{kind = .Radial, cx = cx, cy = cy, radius = radius, fx = cx, fy = cy, stops = stops, spread = spread}
	return p
}

// paint_radial_focal builds a radial gradient whose t=0 circle
// collapses to (fx,fy) and grows to (cx,cy,radius) at t=1. The
// focal point is clamped strictly inside the end circle at
// evaluation time.
paint_radial_focal :: proc(cx, cy, radius, fx, fy: f32, stops: []Gradient_Stop, spread: Spread_Mode = .Pad) -> Paint {
	return Paint{kind = .Radial, cx = cx, cy = cy, radius = radius, fx = fx, fy = fy, focal_set = true, stops = stops, spread = spread}
}

// paint_is_solid reports whether p is a solid paint.
@(private)
paint_is_solid :: proc(p: Paint) -> bool {
	return p.kind == .Solid
}

// spread_apply folds gradient parameter t by the spread mode.
@(private)
spread_apply :: proc(t: f32, spread: Spread_Mode) -> f32 {
	switch spread {
	case .Pad:
		return clamp(t, 0, 1)
	case .Repeat:
		return t - math.floor(t)
	case .Reflect:
		folded := t - 2 * math.floor(t * 0.5)
		if folded > 1 {
			return 2 - folded
		}
		return folded
	}
	return clamp(t, 0, 1)
}

// gradient_stops_eval evaluates the stop ramp at t in [0,1] with
// premultiplied interpolation between neighbouring stops.
@(private)
gradient_stops_eval :: proc(stops: []Gradient_Stop, t: f32) -> Color {
	if len(stops) == 0 {
		return Color(0)
	}
	if len(stops) == 1 {
		return stops[0].color
	}
	if t <= stops[0].offset {
		return stops[0].color
	}
	last := stops[len(stops) - 1]
	if t >= last.offset {
		return last.color
	}
	for i in 0 ..< len(stops) - 1 {
		lo := stops[i]
		hi := stops[i + 1]
		if t < hi.offset {
			span := hi.offset - lo.offset
			if span <= 0 {
				return hi.color
			}
			f := clamp((t - lo.offset) / span, 0, 1)
			result: u32
			for shift in ([4]u32{24, 16, 8, 0}) {
				a := f32((u32(lo.color) >> shift) & 255)
				b := f32((u32(hi.color) >> shift) & 255)
				result |= u32(clamp(a + (b - a) * f, 0, 255) + 0.5) << shift
			}
			return Color(result)
		}
	}
	return last.color
}

// paint_radial_t returns the (unspread) gradient parameter for a
// radial paint at user point p, solving the focal-circle
// equation when a focal point is set.
@(private)
paint_radial_t :: proc(paint: Paint, p: [2]f32) -> f32 {
	radius := paint.radius
	if radius <= 0 || !path_value_finite(radius) {
		return 1
	}
	centre := [2]f32{paint.cx, paint.cy}
	focal := centre
	if paint.focal_set {
		focal = {paint.fx, paint.fy}
	}
	to_focal := focal - centre
	dist_cf := math.sqrt(to_focal[0] * to_focal[0] + to_focal[1] * to_focal[1])
	if dist_cf >= radius && dist_cf > 0 {
		focal = centre + to_focal * (radius * 0.999 / dist_cf)
		to_focal = focal - centre
		dist_cf = math.sqrt(to_focal[0] * to_focal[0] + to_focal[1] * to_focal[1])
	}
	if dist_cf == 0 {
		dx := p[0] - centre[0]
		dy := p[1] - centre[1]
		return math.sqrt(dx * dx + dy * dy) / radius
	}
	// Centre(s) = focal + dc*s, radius(s) = radius*s.
	// |p - centre(s)|^2 = (radius*s)^2 is quadratic in s.
	dc := centre - focal
	fp := p - focal
	a := dc[0] * dc[0] + dc[1] * dc[1] - radius * radius
	b := -2 * (fp[0] * dc[0] + fp[1] * dc[1])
	c := fp[0] * fp[0] + fp[1] * fp[1]
	if abs(a) < 1e-12 {
		return math.sqrt(c) / radius
	}
	disc := b * b - 4 * a * c
	if disc < 0 {
		disc = 0
	}
	root := math.sqrt(disc)
	s1 := (-b + root) / (2 * a)
	s2 := (-b - root) / (2 * a)
	s := max(s1, s2)
	if s < 0 {
		s = 0
	}
	return s
}

// paint_eval evaluates paint at a user-space point.
paint_eval :: proc(paint: Paint, p: [2]f32) -> Color {
	switch paint.kind {
	case .Solid:
		return paint.color
	case .Linear:
		dx := paint.x1 - paint.x0
		dy := paint.y1 - paint.y0
		len2 := dx * dx + dy * dy
		t: f32
		if len2 > 0 && path_value_finite(len2) {
			t = ((p[0] - paint.x0) * dx + (p[1] - paint.y0) * dy) / len2
		}
		return gradient_stops_eval(paint.stops, spread_apply(t, paint.spread))
	case .Radial:
		t := paint_radial_t(paint, p)
		return gradient_stops_eval(paint.stops, spread_apply(t, paint.spread))
	}
	return paint.color
}

// Raster_Paint_Ctx is the per-fill paint evaluation context:
// the paint, the inverse user transform for gradient lookups,
// and (for clip rasterization) an optional coverage-mask target
// that receives 0..255 coverage bytes instead of compositing.
Raster_Paint_Ctx :: struct {
	paint:   Paint,
	inv:     Affine,
	has_inv: bool,
	mask:    []u8,
	// fast_paint/fast_color are set once per raster_fill when
	// the paint is solid and compositing is in its default
	// state; the rasterizer then runs its inline legacy span
	// arithmetic instead of the per-pixel composite path.
	fast_paint: bool,
	fast_color: u32,
}

// paint_ctx_make binds paint to a fill under transform. False
// (ctx zeroed) when a gradient needs an inverse that does not
// exist; solid paints need none.
@(require_results)
@(private)
paint_ctx_make :: proc(paint: Paint, transform: Affine) -> (Raster_Paint_Ctx, bool) {
	ctx := Raster_Paint_Ctx{paint = paint}
	if paint_is_solid(paint) {
		return ctx, true
	}
	inv, ok := transform_invert(transform)
	if !ok {
		return {}, false
	}
	ctx.inv = inv
	ctx.has_inv = true
	return ctx, true
}

// paint_ctx_color evaluates the context paint at a device point.
@(private)
paint_ctx_color :: proc(ctx: ^Raster_Paint_Ctx, device_point: [2]f32) -> Color {
	if ctx == nil {
		return Color(0)
	}
	if paint_is_solid(ctx.paint) {
		return ctx.paint.color
	}
	if !ctx.has_inv {
		return Color(0)
	}
	return paint_eval(ctx.paint, transform_apply(ctx.inv, device_point))
}

// subpaths_device_bounds returns the device bounds of subpaths
// under transform, inflated by pad device pixels on every side.
@(private)
subpaths_device_bounds :: proc(c: ^Canvas, transform: Affine, subpaths: []Path_Subpath, pad: f32) -> (Rect, bool) {
	lo, hi: [2]f32
	has := false
	for sp in subpaths {
		for pt in sp.points {
			p := transform_apply(transform, pt)
			if !path_point_finite(p) {
				continue
			}
			if !has {
				lo = p
				hi = p
				has = true
			} else {
				lo[0] = min(lo[0], p[0])
				lo[1] = min(lo[1], p[1])
				hi[0] = max(hi[0], p[0])
				hi[1] = max(hi[1], p[1])
			}
		}
	}
	if !has {
		return {}, false
	}
	return shape_bounds(c, lo[0] - pad, lo[1] - pad, hi[0] + pad, hi[1] + pad), true
}

// fill_path_rule_paint fills subpaths with paint under rule.
// Points are user space (current canvas transform); gradient
// coordinates are user space too. No allocation.
fill_path_rule_paint :: proc(c: ^Canvas, subpaths: []Path_Subpath, paint: Paint, rule: Fill_Rule = .Nonzero) {
	if c == nil || len(subpaths) == 0 {
		return
	}
	transform := canvas_current_transform(c)
	if !transform_is_finite(transform) {
		return
	}
	ctx, ok := paint_ctx_make(paint, transform)
	if !ok {
		return
	}
	bounds, has := subpaths_device_bounds(c, transform, subpaths, 1)
	if !has || bounds.w <= 0 || bounds.h <= 0 {
		return
	}
	src := Raster_Subpaths_Source{subpaths = subpaths, transform = transform}
	raster_fill(c, bounds, &ctx, rule, raster_emit_subpaths, &src)
}

// fill_path_paint fills subpaths with paint (nonzero rule).
fill_path_paint :: proc(c: ^Canvas, subpaths: []Path_Subpath, paint: Paint) {
	fill_path_rule_paint(c, subpaths, paint, .Nonzero)
}

// fill_path_builder_paint fills a Path_Builder with paint under
// rule. No allocation.
fill_path_builder_paint :: proc(c: ^Canvas, b: ^Path_Builder, paint: Paint, rule: Fill_Rule = .Nonzero, tolerance: f32 = PATH_DEFAULT_TOLERANCE) {
	if c == nil || b == nil || len(b.segments) == 0 {
		return
	}
	transform := canvas_current_transform(c)
	if !transform_is_finite(transform) {
		return
	}
	ctx, ok := paint_ctx_make(paint, transform)
	if !ok {
		return
	}
	lo, hi, bok := path_builder_bounds(b, transform)
	if !bok {
		return
	}
	bounds := shape_bounds(c, lo[0] - 1, lo[1] - 1, hi[0] + 1, hi[1] + 1)
	if bounds.w <= 0 || bounds.h <= 0 {
		return
	}
	src := Raster_Builder_Source{builder = b, transform = transform, tolerance = tolerance}
	raster_fill(c, bounds, &ctx, rule, raster_emit_builder, &src)
}

// fill_rect_paint fills an integer rectangle with paint. Under
// a non-identity transform the rectangle is a user-space quad
// through the rasterizer; under the identity a solid paint with
// default compositing keeps the exact legacy fill_rect loop.
fill_rect_paint :: proc(c: ^Canvas, r: Rect, paint: Paint) {
	if c == nil {
		return
	}
	transform := canvas_current_transform(c)
	if !transform_is_identity(transform) {
		x0, y0 := f32(r.x), f32(r.y)
		x1, y1 := f32(r.x) + f32(r.w), f32(r.y) + f32(r.h)
		pts := [4][2]f32{{x0, y0}, {x1, y0}, {x1, y1}, {x0, y1}}
		fill_path_rule_paint(c, []Path_Subpath{{points = pts[:], closed = true}}, paint, .Nonzero)
		return
	}
	if paint_is_solid(paint) && canvas_compositing_is_default(c) {
		fill_rect(c, r, paint.color)
		return
	}
	ctx, ok := paint_ctx_make(paint, transform)
	if !ok {
		return
	}
	bounds := intersect(intersect(r, c.clip), {0, 0, c.width, c.height})
	if bounds.w <= 0 || bounds.h <= 0 {
		return
	}
	painted: Raster_Painted
	for y in bounds.y ..< bounds.y + bounds.h {
		for x in bounds.x ..< bounds.x + bounds.w {
			color := paint_ctx_color(&ctx, {f32(x) + 0.5, f32(y) + 0.5})
			if composite_pixel(c, x, y, u32(color), 255) {
				raster_paint_include(&painted, x, y)
			}
		}
	}
	raster_report_damage(c, painted)
}

