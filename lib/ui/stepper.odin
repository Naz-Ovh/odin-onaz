// Stepper (UIM M8): a pill with minus/value/plus zones and
// keyboard stepping. Activation mirrors tabs: dispatch stores
// the target value in pending_tab, the build returns it
// provisionally, and it lands only at a successful commit.
// Kind-scoped storage: c_active = value, c_cols = min,
// c_gap_x = max, c_gap_y = step (all clamped at build).
package ui

import "onaz:gfx/canvas"

Stepper_Opts :: struct {
	a11y_name: string,
	a11y_description: string,
	min_val:  i32,
	max_val:  i32,
	step:     i32, // <= 0 means 1
	disabled: bool,
	hidden:   bool,
	name:     string,
	grow:     i32,
	align:    Align,
	style:    Style,
}

// stepper_norm resolves min/max/step into lo/hi/step.
stepper_norm :: proc(opts: Stepper_Opts) -> (lo: i32, hi: i32, step: i32) {
	lo, hi = opts.min_val, opts.max_val
	if hi < lo {
		lo, hi = hi, lo
	}
	step = opts.step
	if step <= 0 {
		step = 1
	}
	return lo, hi, step
}

// measure_stepper sizes pill zones around the value text.
measure_stepper :: proc(ctx: ^Context, n: ^Node) -> Error {
	buf: [16]u8
	m := count_format(buf[:], n.s_active)
	style := staged_style(ctx, n, false)
	_, _, line_h := ctx.text.metrics(ctx.text.ctx, style)
	tw, terr := measure_w_cached(ctx, string(buf[:m]), style)
	if terr != nil {
		return Ui_Error.Text_Failed
	}
	pad := pad_px(ctx, n)
	zone := scale_px(ctx, 28)
	// Same nominal control height as button/text field/select
	// at this density; a taller line still wins.
	h := max(scale_px(ctx, CONTROL_H), sat_add(line_h, scale_px(ctx, 6)))
	w := sat_add(sat_add(zone, zone), sat_add(max(0, tw), sat_add(pad, pad)))
	n.pref_w, n.min_w = max(0, w), max(0, w)
	n.pref_h, n.min_h = h, h
	return nil
}

// stepper returns the provisional value after a pending
// increment/decrement (pointer zone release or arrow keys).
@(require_results)
stepper :: proc(ctx: ^Context, id: string, value: i32, opts: Stepper_Opts = {}) -> (new_value: i32, changed: bool, err: Error) {
	idx, rerr := resolve(ctx, id, .Stepper)
	if rerr != nil {
		return value, false, rerr
	}
	n := &ctx.nodes[idx]
	a11y_stage_override(ctx, idx, opts.a11y_name, opts.a11y_description, false)
	verr := set_props(ctx, n, "", opts.name, opts.disabled, !opts.hidden, opts.grow, opts.align)
	if verr != nil {
		return value, false, verr
	}
	set_node_style(ctx, n, opts.style)
	lo, hi, step := stepper_norm(opts)
	passed := clamp(value, lo, hi)
	eff := passed
	pending_wins := n.pending_tab_set && !n.staged_new && !opts.disabled && !opts.hidden
	if pending_wins {
		eff = clamp(n.pending_tab, lo, hi)
	}
	changed = pending_wins && eff != passed
	if eff != n.c_active || lo != n.c_cols || hi != n.c_gap_x || step != n.c_gap_y {
		n.prop_changed = true
	}
	n.s_active, n.s_cols, n.s_gap_x, n.s_gap_y = eff, lo, hi, step
	return eff, changed, nil
}

// stepper_zone_w is one end zone's width (square ends).
stepper_zone_w :: proc(ctx: ^Context, rect: canvas.Rect) -> i32 {
	zw := min(rect.h, scale_px(ctx, 30))
	if zw < 1 && rect.w > 0 {
		zw = 1
	}
	return zw
}

// stepper_zones returns the decrement/increment rects.
stepper_zones :: proc(ctx: ^Context, n: ^Node) -> (dec: canvas.Rect, inc: canvas.Rect) {
	rect := n.c_rect
	zw := stepper_zone_w(ctx, rect)
	dec = {rect.x, rect.y, zw, rect.h}
	inc = {sat_add(rect.x, sat_add(rect.w, -zw)), rect.y, zw, rect.h}
	return dec, inc
}

// stepper_at reports the zone under (x, y): -1 dec, 0 else, +1 inc.
stepper_at :: proc(ctx: ^Context, n: ^Node, x: i32, y: i32) -> i32 {
	dec, inc := stepper_zones(ctx, n)
	if rect_contains(dec, x, y) {
		return -1
	}
	if rect_contains(inc, x, y) {
		return 1
	}
	return 0
}

// stepper_target clamps a committed value moved by dir*step.
stepper_target :: proc(n: ^Node, dir: i32) -> i32 {
	step := n.c_gap_y
	if step <= 0 {
		step = 1
	}
	next := sat_add(n.c_active, sat_i32(i64(dir) * i64(step)))
	return clamp(next, n.c_cols, n.c_gap_x)
}

// stepper_key handles arrows/Home/End for a focused stepper.
stepper_key :: proc(ctx: ^Context, n: ^Node, e: Key) -> bool {
	if !e.down || n.c_disabled {
		return false
	}
	target: i32
	#partial switch e.code {
	case .Left, .Down:
		target = stepper_target(n, -1)
	case .Right, .Up:
		target = stepper_target(n, 1)
	case .Home:
		target = n.c_cols
	case .End:
		target = n.c_gap_x
	case:
		return false
	}
	n.pending_tab = target
	n.pending_tab_set = true
	set_pending_click(n, 0, 1)
	add_damage(ctx, n.c_rect)
	return true
}