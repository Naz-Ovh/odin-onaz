// icon_button: square compact button drawing a canvas icon.
// Activation/focus mirror button; kind/rounding paint mirror
// paint_button in paint_containers.odin.
package ui

import "onaz:gfx/canvas"

// icon_button returns clicked=true only on the frame a pending
// activation (release inside, or Space/Enter while focused) is
// consumed, like button. tooltip_text is required as the
// accessible name (stored as name); an empty tooltip falls back
// to no name rather than failing. pressed paints the pressed
// fill while the dispatch press also paints pressed.
@(require_results)
icon_button :: proc(ctx: ^Context, id: string, icon: canvas.Icon, tooltip_text: string, opts: Icon_Button_Opts = {}) -> (clicked: bool, err: Error) {
	idx, rerr := resolve(ctx, id, .Icon_Button)
	if rerr != nil {
		return false, rerr
	}
	n := &ctx.nodes[idx]
	a11y_stage_override(ctx, idx, opts.a11y_name, opts.a11y_description, false)
	verr := set_props(ctx, n, "", tooltip_text, opts.disabled, !opts.hidden, opts.grow, opts.align)
	if verr != nil {
		return false, verr
	}
	set_node_style(ctx, n, opts.style)
	eff_ref := eff_icon_ref(icon, true, opts.icon_ref)
	if (opts.kind == .Primary) != n.c_primary || (opts.kind == .Danger) != n.c_danger ||
	   (opts.kind == .Ghost) != n.c_ghost || opts.rounding != n.c_rounding ||
	   opts.corners != n.c_corners || opts.pressed != n.c_value || icon != n.c_icon ||
	   eff_ref != n.c_icon_ref {
		n.prop_changed = true
	}
	n.s_primary = opts.kind == .Primary
	n.s_danger = opts.kind == .Danger
	n.s_ghost = opts.kind == .Ghost
	n.s_rounding = opts.rounding
	n.s_corners = opts.corners
	n.s_value = opts.pressed
	n.s_icon = icon
	n.s_icon_ref = eff_ref
	clicked = n.pending_act && !opts.disabled && !opts.hidden
	return clicked, nil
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
