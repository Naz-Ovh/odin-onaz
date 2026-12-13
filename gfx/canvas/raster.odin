// Scanline coverage rasterizer for onaz:gfx/canvas: sparse
// per-scanline cell accumulation in the style of tiny-skia/font-rs,
// giving exact area coverage per pixel, with nonzero and even-odd
// fill rules, clipped to the canvas clip rect.
//
// For each scanline the edges crossing it are clipped to the
// scanline slab and split at integer x boundaries. Each piece adds
// its signed dy to its cell's cover and dy * (midpoint x) to its
// cell's area. Sweeping the sorted cells left to right with the
// running winding W gives a cell's signed coverage as
// W - area + cover * (cell_x + 1), and span pixels between cells
// take W itself. Coverage then maps through the fill rule:
// nonzero clamps |signed| to [0, 1]; even-odd folds |signed| with
// period 2 (a fully double-wound pixel has signed coverage 2 and
// maps to 0). That folding is exact for winding-0/1 regions and at
// the centre of double-wound regions; at the boundary pixel of a
// winding-2 region the signed sum alone cannot distinguish
// configurations, matching the tiny-skia/font-rs approach.
//
// No allocation: cells live in caller/canvas scratch
// (canvas_set_raster_scratch) or a fixed stack buffer. A scanline
// wider than the cell buffer is processed in x-windows, each
// re-walking the edges, so any capacity >= 1 stays correct.
// Pixels actually painted are reported to canvas damage when a
// Damage is attached (canvas_set_damage).
package canvas

import "core:math"

// Fill_Rule selects how overlapping contours fill.
Fill_Rule :: enum {
	Nonzero,
	Even_Odd,
}

// PATH_DEFAULT_TOLERANCE is the default curve flattening tolerance
// in device pixels for builder fills.
PATH_DEFAULT_TOLERANCE :: 0.25

// RASTER_STACK_CELLS is the fixed stack cell buffer used when the
// canvas carries no caller scratch.
RASTER_STACK_CELLS :: 1024

// Raster_Cell accumulates one pixel's signed coverage pieces in a
// scanline: cover sums dy, area sums dy * piece-midpoint-x.
Raster_Cell :: struct {
	x:     i32,
	cover: f32,
	area:  f32,
}

// canvas_set_raster_scratch installs caller-owned cell scratch for
// fills on this canvas. The slice must stay valid during fills; a
// wider scanline than the slice is handled by windowing (slower),
// never by allocating or dropping coverage.
canvas_set_raster_scratch :: proc(c: ^Canvas, cells: []Raster_Cell) {
	if c == nil {
		return
	}
	c.scratch_cells = cells
}

// canvas_set_damage attaches (or with nil detaches) a Damage that
// path fills report their painted bounds to, clipped to the canvas.
canvas_set_damage :: proc(c: ^Canvas, d: ^Damage) {
	if c == nil {
		return
	}
	c.damage = d
}

// Raster_Sink is the per-scanline accumulation state. Cells are
// kept sorted by x (insertion on add; cells per scanline are few).
Raster_Sink :: struct {
	cells:          []Raster_Cell,
	count:          int,
	y:              i32,
	x_lo, x_hi:     i32,
	winding_before: f32,
}

// Raster_Emit_All walks every edge of a source into one scanline
// window of the sink.
Raster_Emit_All :: proc(user: rawptr, sink: ^Raster_Sink)

@(private)
Raster_Painted :: struct {
	lo_x, lo_y: i32,
	hi_x, hi_y: i32,
	ok:         bool,
}

@(private)
raster_paint_include :: proc(painted: ^Raster_Painted, x, y: i32) {
	if !painted.ok {
		painted.lo_x = x
		painted.lo_y = y
		painted.hi_x = x
		painted.hi_y = y
		painted.ok = true
		return
	}
	painted.lo_x = min(painted.lo_x, x)
	painted.lo_y = min(painted.lo_y, y)
	painted.hi_x = max(painted.hi_x, x)
	painted.hi_y = max(painted.hi_y, y)
}

// raster_paint_include_span expands painted bounds to a whole
// contiguous span without per-pixel bookkeeping.
@(private)
raster_paint_include_span :: proc(painted: ^Raster_Painted, x0, x1, y: i32) {
	if x1 <= x0 {
		return
	}
	raster_paint_include(painted, x0, y)
	raster_paint_include(painted, x1 - 1, y)
}

@(private)
raster_painted_rect :: proc(painted: Raster_Painted) -> Rect {
	if !painted.ok {
		return {}
	}
	return {
		painted.lo_x, painted.lo_y,
		painted.hi_x - painted.lo_x + 1,
		painted.hi_y - painted.lo_y + 1,
	}
}

// raster_report_damage adds painted bounds to the canvas damage.
@(private)
raster_report_damage :: proc(c: ^Canvas, painted: Raster_Painted) {
	if c == nil || c.damage == nil {
		return
	}
	r := raster_painted_rect(painted)
	if r.w > 0 && r.h > 0 {
		_ = damage_add(c.damage, r)
	}
}

// raster_coverage maps a signed coverage sum through a fill rule.
@(private)
raster_coverage :: proc(signed: f32, rule: Fill_Rule) -> f32 {
	a := abs(signed)
	if rule == .Nonzero {
		return clamp(a, 0, 1)
	}
	folded := a - 2 * math.floor(a * 0.5)
	if folded > 1 {
		return 2 - folded
	}
	return clamp(folded, 0, 1)
}

@(private)
raster_paint_pixel :: proc(c: ^Canvas, x, y: i32, ctx: ^Raster_Paint_Ctx, coverage: f32, painted: ^Raster_Painted) {
	if coverage <= 0 {
		return
	}
	cov := u32(clamp(coverage, 0, 1) * 255 + 0.5)
	if cov == 0 {
		return
	}
	if ctx != nil && ctx.mask != nil {
		index := i64(y) * i64(c.width) + i64(x)
		if index >= 0 && index < i64(len(ctx.mask)) {
			ctx.mask[int(index)] = u8(cov)
			raster_paint_include(painted, x, y)
		}
		return
	}
	if ctx != nil && ctx.fast_paint {
		index := int(y) * int(c.stride) + int(x)
		src := ctx.fast_color
		if cov != 255 {
			src = scale(src, cov)
		}
		c.pixels[index] = over(c.pixels[index], src)
		raster_paint_include(painted, x, y)
		return
	}
	color := paint_ctx_color(ctx, {f32(x) + 0.5, f32(y) + 0.5})
	if composite_pixel(c, x, y, u32(color), cov) {
		raster_paint_include(painted, x, y)
	}
}

// raster_cell_slot returns the sorted index of cell cx, inserting
// a zeroed cell when absent. -1 when the buffer is full (the
// windowing in raster_fill sizes windows so this cannot happen).
@(private)
raster_cell_slot :: proc(sink: ^Raster_Sink, cx: i32) -> int {
	lo, hi := 0, sink.count
	for lo < hi {
		mid := (lo + hi) / 2
		if sink.cells[mid].x < cx {
			lo = mid + 1
		} else {
			hi = mid
		}
	}
	if lo < sink.count && sink.cells[lo].x == cx {
		return lo
	}
	if sink.count >= len(sink.cells) {
		return -1
	}
	if lo < sink.count {
		_ = copy(sink.cells[lo + 1:sink.count + 1], sink.cells[lo:sink.count])
	}
	sink.count += 1
	sink.cells[lo] = Raster_Cell{x = cx}
	return lo
}

// raster_add_piece accumulates one sub-segment lying inside a
// single pixel cell of the sink's scanline/window.
@(private)
raster_add_piece :: proc(sink: ^Raster_Sink, p, q: [2]f32) {
	dy := q[1] - p[1]
	if dy == 0 {
		return
	}
	cx := i32(math.floor((p[0] + q[0]) / 2))
	if cx < sink.x_lo {
		sink.winding_before += dy
		return
	}
	if cx >= sink.x_hi {
		return
	}
	slot := raster_cell_slot(sink, cx)
	if slot < 0 {
		return
	}
	sink.cells[slot].cover += dy
	sink.cells[slot].area += dy * (p[0] + q[0]) / 2
}

// raster_add_segment clips edge a->b to the sink scanline slab
// [y, y+1) and accumulates its cell pieces. Horizontal edges
// contribute nothing (dy == 0 after clipping).
raster_add_segment :: proc(sink: ^Raster_Sink, a, b: [2]f32) {
	if sink == nil || !path_point_finite(a) || !path_point_finite(b) {
		return
	}
	dy := b[1] - a[1]
	if dy == 0 {
		return
	}
	top := f32(sink.y)
	t_top := (top - a[1]) / dy
	t_bottom := (top + 1 - a[1]) / dy
	t_lo := max(0, min(t_top, t_bottom))
	t_hi := min(1, max(t_top, t_bottom))
	if t_hi <= t_lo {
		return
	}
	p := [2]f32{a[0] + (b[0] - a[0]) * t_lo, a[1] + dy * t_lo}
	q := [2]f32{a[0] + (b[0] - a[0]) * t_hi, a[1] + dy * t_hi}
	// Clip to the window x-range in O(1) instead of splitting
	// per-pixel across segments that lie far outside: the part
	// left of the window still owes its dy to winding_before.
	{
		dx_total := q[0] - p[0]
		if dx_total > 0 {
			if q[0] <= f32(sink.x_lo) {
				sink.winding_before += q[1] - p[1]
				return
			}
			if p[0] < f32(sink.x_lo) {
				t := (f32(sink.x_lo) - p[0]) / dx_total
				on := [2]f32{f32(sink.x_lo), p[1] + (q[1] - p[1]) * t}
				sink.winding_before += on[1] - p[1]
				p = on
			}
			if q[0] > f32(sink.x_hi) {
				t := (f32(sink.x_hi) - p[0]) / (q[0] - p[0])
				q = [2]f32{f32(sink.x_hi), p[1] + (q[1] - p[1]) * t}
			}
		} else if dx_total < 0 {
			if p[0] <= f32(sink.x_lo) {
				sink.winding_before += q[1] - p[1]
				return
			}
			if q[0] < f32(sink.x_lo) {
				t := (f32(sink.x_lo) - p[0]) / dx_total
				on := [2]f32{f32(sink.x_lo), p[1] + (q[1] - p[1]) * t}
				sink.winding_before += q[1] - on[1]
				q = on
			}
			if p[0] > f32(sink.x_hi) {
				t := (f32(sink.x_hi) - p[0]) / (q[0] - p[0])
				p = [2]f32{f32(sink.x_hi), p[1] + (q[1] - p[1]) * t}
			}
		} else if p[0] < f32(sink.x_lo) {
			sink.winding_before += q[1] - p[1]
			return
		} else if p[0] >= f32(sink.x_hi) {
			return
		}
	}
	for {
		dx := q[0] - p[0]
		if dx == 0 {
			raster_add_piece(sink, p, q)
			return
		}
		boundary: f32
		if dx > 0 {
			boundary = math.floor(p[0]) + 1
			if boundary >= q[0] {
				raster_add_piece(sink, p, q)
				return
			}
		} else {
			boundary = math.ceil(p[0]) - 1
			if boundary <= q[0] {
				raster_add_piece(sink, p, q)
				return
			}
		}
		t := (boundary - p[0]) / dx
		on := [2]f32{boundary, p[1] + (q[1] - p[1]) * t}
		raster_add_piece(sink, p, on)
		p = on
	}
}

@(private)
raster_sink_edge :: proc(user: rawptr, a, b: [2]f32) {
	raster_add_segment(cast(^Raster_Sink)user, a, b)
}

// raster_paint_span paints a contiguous run of span pixels
// (constant winding coverage). In the default fast state an
// opaque full-coverage span is a plain row fill and a partial
// span is the inline legacy over() loop; gradients, blend
// modes, clip masks and mask targets take the per-pixel path.
@(private)
raster_paint_span :: proc(c: ^Canvas, sink: ^Raster_Sink, ctx: ^Raster_Paint_Ctx, x0, x1: i32, coverage: f32, painted: ^Raster_Painted) {
	if x1 <= x0 || coverage <= 0 {
		return
	}
	cov := u32(clamp(coverage, 0, 1) * 255 + 0.5)
	if cov == 0 {
		return
	}
	if ctx != nil && ctx.mask == nil && ctx.fast_paint {
		if cov == 255 && ctx.fast_color >> 24 == 255 {
			row := c.pixels[int(sink.y) * int(c.stride) + int(x0):][:int(x1 - x0)]
			for &pixel in row {
				pixel = ctx.fast_color
			}
			raster_paint_include_span(painted, x0, x1, sink.y)
			return
		}
		for x in x0 ..< x1 {
			index := int(sink.y) * int(c.stride) + int(x)
			src := ctx.fast_color
			if cov != 255 {
				src = scale(src, cov)
			}
			c.pixels[index] = over(c.pixels[index], src)
		}
		raster_paint_include_span(painted, x0, x1, sink.y)
		return
	}
	for x in x0 ..< x1 {
		raster_paint_pixel(c, x, sink.y, ctx, coverage, painted)
	}
}

// raster_finish_window sweeps one scanline window's sorted cells.
@(private)
raster_finish_window :: proc(c: ^Canvas, sink: ^Raster_Sink, rule: Fill_Rule, ctx: ^Raster_Paint_Ctx, painted: ^Raster_Painted) {
	winding := sink.winding_before
	cur := sink.x_lo
	for i in 0 ..< sink.count {
		cell := sink.cells[i]
		raster_paint_span(c, sink, ctx, cur, cell.x, raster_coverage(winding, rule), painted)
		signed := winding - cell.area + cell.cover * f32(cell.x + 1)
		raster_paint_pixel(c, cell.x, sink.y, ctx, raster_coverage(signed, rule), painted)
		winding += cell.cover
		cur = cell.x + 1
	}
	raster_paint_span(c, sink, ctx, cur, sink.x_hi, raster_coverage(winding, rule), painted)
}

// raster_fill drives emit_all scanline by scanline over bounds
// (already clipped by shape_bounds) and returns the painted rect.
@(private)
raster_fill :: proc(c: ^Canvas, bounds: Rect, ctx: ^Raster_Paint_Ctx, rule: Fill_Rule, emit_all: Raster_Emit_All, user: rawptr) -> Rect {
	if c == nil || bounds.w <= 0 || bounds.h <= 0 || emit_all == nil {
		return {}
	}
	if c.width <= 0 || c.height <= 0 || c.stride < c.width {
		return {}
	}
	if i64(len(c.pixels)) < i64(c.stride) * i64(c.height) {
		return {}
	}
	if ctx != nil && ctx.mask == nil {
		ctx.fast_paint = paint_is_solid(ctx.paint) && canvas_compositing_is_default(c)
		ctx.fast_color = u32(ctx.paint.color)
	}
	cells := c.scratch_cells
	stack_cells: [RASTER_STACK_CELLS]Raster_Cell
	if len(cells) == 0 {
		cells = stack_cells[:]
	}
	win_w := bounds.w
	if i64(len(cells)) < i64(win_w) {
		win_w = max(1, i32(len(cells)))
	}
	sink := Raster_Sink{cells = cells}
	painted: Raster_Painted
	for y in bounds.y ..< bounds.y + bounds.h {
		for wx := bounds.x; wx < bounds.x + bounds.w; wx += win_w {
			sink.count = 0
			sink.y = y
			sink.x_lo = wx
			sink.x_hi = min(wx + win_w, bounds.x + bounds.w)
			sink.winding_before = 0
			emit_all(user, &sink)
			raster_finish_window(c, &sink, rule, ctx, &painted)
		}
	}
	rect := raster_painted_rect(painted)
	if ctx == nil || ctx.mask == nil {
		raster_report_damage(c, painted)
	}
	return rect
}

@(private)
Raster_Subpaths_Source :: struct {
	subpaths:  []Path_Subpath,
	transform: Affine,
}

@(private)
raster_emit_subpaths :: proc(user: rawptr, sink: ^Raster_Sink) {
	src := cast(^Raster_Subpaths_Source)user
	for sp in src.subpaths {
		n := len(sp.points)
		if n < 2 {
			continue
		}
		for i in 0 ..< n {
			a := transform_apply(src.transform, sp.points[i])
			b := transform_apply(src.transform, sp.points[(i + 1) % n])
			raster_add_segment(sink, a, b)
		}
	}
}

@(private)
Raster_Builder_Source :: struct {
	builder:   ^Path_Builder,
	transform: Affine,
	tolerance: f32,
}

@(private)
raster_emit_builder :: proc(user: rawptr, sink: ^Raster_Sink) {
	src := cast(^Raster_Builder_Source)user
	path_builder_walk(src.builder, src.transform, src.tolerance, raster_sink_edge, sink)
}

// fill_path_rule fills subpaths (user-space points, mapped by the
// current canvas transform) under the given fill rule, clipped
// to the canvas clip. Every subpath is implicitly closed for
// filling, per SVG. This is the solid-paint case of
// fill_path_rule_paint (paint.odin), kept for existing callers.
fill_path_rule :: proc(c: ^Canvas, subpaths: []Path_Subpath, color: Color, rule: Fill_Rule) {
	fill_path_rule_paint(c, subpaths, paint_solid(color), rule)
}

// fill_path fills subpaths with the nonzero winding rule. It is
// fill_path_rule with .Nonzero, kept for existing callers: same
// signature and results (within antialiasing rounding) as the
// original signed-distance fill, now exact area coverage.
fill_path :: proc(c: ^Canvas, subpaths: []Path_Subpath, color: Color) {
	fill_path_rule(c, subpaths, color, .Nonzero)
}

// fill_path_builder fills a Path_Builder (user space, mapped by the
// current canvas transform) under rule, flattening curves to the
// given device-pixel tolerance. No allocation. This is the
// solid-paint case of fill_path_builder_paint (paint.odin).
fill_path_builder :: proc(c: ^Canvas, b: ^Path_Builder, color: Color, rule: Fill_Rule, tolerance: f32 = PATH_DEFAULT_TOLERANCE) {
	fill_path_builder_paint(c, b, paint_solid(color), rule, tolerance)
}

// fill_builder is an alias for fill_path_builder.
fill_builder :: fill_path_builder
