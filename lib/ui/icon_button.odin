// icon_button: square compact button drawing an icon.
// Activation/focus mirror button; kind/rounding paint mirror
// paint_button in paint_containers.odin.
package ui

// icon_button reports an activating release, like button. tooltip
// is the accessible name unless opts.name is set. opts.pressed
// paints the pressed fill.
icon_button :: proc(ctx: ^Context, icon: Icon_Ref, tooltip: string, opts := Icon_Button_Opts{}, loc := #caller_location) -> (clicked: bool) {
	idx, n := resolve_at(ctx, opts.common, .Icon_Button, loc)
	if n == nil {
		return false
	}
	a11y_stage_override(ctx, idx, opts.name, opts.description, false)
	if failed(ctx, set_props(ctx, n, "", opts.name if len(opts.name) > 0 else tooltip, opts.disabled, !opts.hidden, opts.grow, opts.align), loc) {
		return false
	}
	set_node_style(ctx, n, opts.style)
	if (opts.kind == .Primary) != n.c_primary || (opts.kind == .Danger) != n.c_danger ||
	   (opts.kind == .Ghost) != n.c_ghost || opts.rounding != n.c_rounding ||
	   opts.corners != n.c_corners || opts.pressed != n.c_value || icon != n.c_icon_ref {
		n.prop_changed = true
	}
	n.s_primary = opts.kind == .Primary
	n.s_danger = opts.kind == .Danger
	n.s_ghost = opts.kind == .Ghost
	n.s_rounding = opts.rounding
	n.s_corners = opts.corners
	n.s_value = opts.pressed
	n.s_icon_ref = icon
	if !activated(n, opts.common) {
		return false
	}
	ctx.clicked_idx = idx
	return true
}

// measure_icon_button sizes the square 24 logical px control.
// A Style width/height fixes that axis (min becomes the fixed
// size too), exactly like every other leaf: the wrap in
// measure_node applies the same fix, this keeps the measure
// proc correct on its own.
measure_icon_button :: proc(ctx: ^Context, n: ^Node) {
	sz := scale_px(ctx, ICON_BUTTON_SIZE)
	n.pref_w, n.min_w = sz, sz
	n.pref_h, n.min_h = sz, sz
	apply_style_sizes(ctx, n)
}
