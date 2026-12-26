// Selecting with the pointer: click, Shift+click, double and triple
// click, dragging by that unit, and scrolling while held past an edge.
package ui

// DRAG_SCROLL_BASE and DRAG_SCROLL_GAIN give the scroll speed in device
// px per second: a base plus a multiple of the distance past the edge.
DRAG_SCROLL_BASE :: 60
DRAG_SCROLL_GAIN :: 12
// DRAG_STEP_MAX_NS bounds one step, so a late tick does not jump.
DRAG_STEP_MAX_NS :: 50 * NS_PER_MS

// unit_bounds is the word or line around the cluster at off.
unit_bounds :: proc(ctx: ^Context, n: ^Node, unit: Select_Unit, off: i32) -> (lo, hi: i32) {
	text := committed_text(ctx, n)
	if unit == .Word && !n.c_password {
		return word_bounds(ctx, text, off)
	}
	if n.kind == .Text_Area {
		return ta_line_start(text, off), ta_line_end(text, off)
	}
	return 0, i32(len(text))
}

// press_select applies one press: 1 places or (Shift) extends, 2 takes
// the word, 3 or more the line.
press_select :: proc(ctx: ^Context, n: ^Node, mods: Modifiers, nearest, under: i32) {
	e := &ctx.edit
	e.exact = true
	if ctx.capture_clicks >= 2 {
		e.unit = .Word if ctx.capture_clicks == 2 else .Line
		e.lo, e.hi = unit_bounds(ctx, n, e.unit, under)
		n.anchor, n.caret = e.lo, e.hi
		return
	}
	e.unit = .Char
	n.caret = nearest
	if .Shift not_in mods {
		n.anchor = nearest
	}
}

// drag_select extends the selection to the pointer by the press's unit.
drag_select :: proc(ctx: ^Context, n: ^Node, nearest, under: i32) {
	e := &ctx.edit
	e.exact = true
	if e.unit == .Char {
		n.caret = nearest
		return
	}
	lo, hi := unit_bounds(ctx, n, e.unit, under)
	if lo < e.lo {
		n.anchor, n.caret = e.hi, lo
	} else {
		n.anchor, n.caret = e.lo, max(hi, e.hi)
	}
}

field_press :: proc(ctx: ^Context, n: ^Node, ev: Pointer_Down) {
	ime_cancel_for(ctx, n)
	scroll := field_scroll_of(ctx, ctx.focus_idx, n)
	nearest, under := field_hit(ctx, n, ev.x)
	edit_own(ctx, ctx.focus_idx, n.generation)
	ctx.edit.scroll = scroll // the press must not move the text
	press_select(ctx, n, ev.mods, nearest, under)
}

ta_press :: proc(ctx: ^Context, n: ^Node, ev: Pointer_Down) {
	nearest, under := ta_hit(ctx, n, ev.x, ev.y)
	edit_own(ctx, ctx.focus_idx, n.generation)
	press_select(ctx, n, ev.mods, nearest, under)
	ta_goal_reset(ctx, n)
}

// drag_arm starts or stops the clock-driven scroll of a drag.
drag_arm :: proc(ctx: ^Context, past: bool) {
	if past && !ctx.edit.auto {
		ctx.edit.auto_ns = ctx.anim_now_ns
	}
	ctx.edit.auto = past
}

// field_drag_at selects at x held inside the view of the field.
field_drag_at :: proc(ctx: ^Context, n: ^Node, x: i32) {
	x0, w := field_view(ctx, n)
	nearest, under := field_hit(ctx, n, clamp(x, x0, x0 + w))
	drag_select(ctx, n, nearest, under)
}

// field_scroll_by moves a field's text, reporting whether it could.
field_scroll_by :: proc(ctx: ^Context, n: ^Node, delta: i32) -> bool {
	compose: [4096]u8
	mask: [1024]u8
	f := field_display(ctx, n, compose[:], mask[:])
	_, w := field_view(ctx, n)
	max_scroll := max(0, field_width(ctx, f.text, committed_style(ctx, n, false)) - w)
	old := ctx.edit.scroll
	ctx.edit.scroll = clamp(sat_add(old, delta), 0, max_scroll)
	return ctx.edit.scroll != old
}

field_drag :: proc(ctx: ^Context, n: ^Node, x: i32) {
	edit_own(ctx, ctx.focus_idx, n.generation)
	x0, w := field_view(ctx, n)
	past := x < x0 || x > x0 + w
	// Without a host clock each pointer move past the edge is one step.
	if past && !ctx.anim_clock_set {
		_ = field_scroll_by(ctx, n, (x - x0 - w if x > x0 else x - x0) / 2)
	}
	drag_arm(ctx, past && ctx.anim_clock_set)
	field_drag_at(ctx, n, x)
}

// ta_drag_at selects at the point, y held inside the view of the area.
ta_drag_at :: proc(ctx: ^Context, n: ^Node, x, y: i32) {
	top := n.c_rect.y + ta_pad_y(ctx, n.c_pad)
	nearest, under := ta_hit(ctx, n, x, clamp(y, top, top + max(0, ta_view_h(ctx, n) - 1)))
	drag_select(ctx, n, nearest, under)
	ta_goal_reset(ctx, n)
}

// ta_scroll_by moves an area's text, reporting whether it could.
ta_scroll_by :: proc(ctx: ^Context, n: ^Node, delta: i32) -> bool {
	old := ta_eff_scroll(ctx, n)
	n.scroll_y = clamp(sat_add(old, delta), 0, ta_max_scroll_text(ctx, n, committed_text(ctx, n)))
	return n.scroll_y != old
}

ta_drag :: proc(ctx: ^Context, n: ^Node, x, y: i32) {
	edit_own(ctx, ctx.focus_idx, n.generation)
	top := n.c_rect.y + ta_pad_y(ctx, n.c_pad)
	view := ta_view_h(ctx, n)
	past := y < top || y >= top + view
	if past && !ctx.anim_clock_set {
		_ = ta_scroll_by(ctx, n, (y - top - view if y > top else y - top) / 2)
	}
	drag_arm(ctx, past && ctx.anim_clock_set)
	ta_drag_at(ctx, n, x, y)
}

// drag_scroll_step runs on each clock tick while a drag is past an edge.
// It stops the clock once the text can move no further.
drag_scroll_step :: proc(ctx: ^Context) {
	if ctx.capture_idx < 0 || !node_ok(ctx, ctx.capture_idx, ctx.capture_gen) {
		ctx.edit.auto = false
		return
	}
	n := &ctx.nodes[ctx.capture_idx]
	area := n.kind == .Text_Area
	past: i32
	if area {
		top := n.c_rect.y + ta_pad_y(ctx, n.c_pad)
		view := ta_view_h(ctx, n)
		past = min(0, ctx.ptr_y - top) + max(0, ctx.ptr_y - (top + view))
		// The last row inside counts as the edge itself.
		if past == 0 && ctx.ptr_y >= top + view {
			past = 1
		}
	} else {
		x0, w := field_view(ctx, n)
		past = min(0, ctx.ptr_x - x0) + max(0, ctx.ptr_x - (x0 + w))
	}
	dt := min(ctx.anim_now_ns - min(ctx.anim_now_ns, ctx.edit.auto_ns), DRAG_STEP_MAX_NS)
	speed := u64(DRAG_SCROLL_BASE) + u64(abs(i64(past))) * DRAG_SCROLL_GAIN
	step := i32(min(speed * dt / (1000 * NS_PER_MS), 1 << 20))
	if past == 0 || step == 0 {
		return
	}
	ctx.edit.auto_ns = ctx.anim_now_ns
	delta := step if past > 0 else -step
	moved := ta_scroll_by(ctx, n, delta) if area else field_scroll_by(ctx, n, delta)
	if !moved {
		ctx.edit.auto = false
		return
	}
	if area {
		ta_drag_at(ctx, n, ctx.ptr_x, ctx.ptr_y)
	} else {
		field_drag_at(ctx, n, ctx.ptr_x)
	}
	ctx.ui_dirty = true
}
