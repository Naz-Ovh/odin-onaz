// v1 controls: toggle, radio, slider, separator and spacer.
// Staging/activation follow checkbox (ui/widgets.odin); slider
// drag capture and keyboard follow progress/scrollbar patterns
// (ui/dispatch.odin). Paint lives in paint_controls.odin; the
// shared slider geometry below serves paint and dispatch alike.
package ui

import "base:runtime"
import "core:math"
import "onaz:gfx/canvas"

Toggle_Opts :: struct {
	using common: Common_Opts,
}

Radio_Opts :: struct {
	using common: Common_Opts,
}

Slider_Opts :: struct {
	using common: Common_Opts,
	step:         f32, // 0 does not quantise
}

Separator_Opts :: struct {
	using common: Common_Opts,
	vertical:     bool,
}

Spacer_Opts :: struct {
	using common: Common_Opts,
	size:         i32,
}

// finite_f32 reports whether v is neither NaN nor infinite
// (exponent field all ones), without a math import for abs.
finite_f32 :: proc(v: f32) -> bool {
	bits := transmute(u32)v
	return (bits >> 23) & 0xff != 0xff
}

finite_or :: proc(v: f32, fallback: f32) -> f32 {
	if !finite_f32(v) {
		return fallback
	}
	return v
}

// slider_range sanitises a range/step triple into an effective
// (lo, hi, step) with hi > lo whenever representable: non-finite
// lo falls back to 0, non-finite hi to lo+1, a negative or
// non-finite step to 0 (no quantisation), and hi <= lo widens to
// lo+1. The all-zero Slider_Opts therefore means 0..1. Nothing
// here can produce NaN or a zero range for sane finite inputs.
slider_range :: proc(min_val: f32, max_val: f32, step_val: f32) -> (lo: f32, hi: f32, step: f32) {
	lo = finite_or(min_val, 0)
	hi = finite_or(max_val, lo + 1)
	if hi <= lo {
		hi = lo + 1
	}
	step = finite_or(step_val, 0)
	if step < 0 {
		step = 0
	}
	return
}

// slider_normalize clamps v into [lo, hi] (non-finite -> lo) and,
// when step > 0, quantises to the nearest lo + k*step (halves
// round up), reclamped so quantisation never escapes the range.
slider_normalize :: proc(lo: f32, hi: f32, step: f32, v: f32) -> f32 {
	if !finite_f32(v) {
		return lo
	}
	out := clamp(v, lo, hi)
	if step > 0 && hi > lo {
		k := math.floor((out - lo) / step + 0.5)
		out = clamp(lo + k * step, lo, hi)
	}
	return out
}

// slider_frac_value maps a value to 0..1 over [lo, hi]; a
// collapsed range maps values at/above hi to 1, below to 0, so
// no division by zero is possible.
slider_frac_value :: proc(lo: f32, hi: f32, v: f32) -> f32 {
	if !finite_f32(v) {
		return 0
	}
	if hi <= lo {
		if v >= hi {
			return 1
		}
		return 0
	}
	return clamp((v - lo) / (hi - lo), 0, 1)
}

// slider_step_for is the keyboard step: step when positive,
// otherwise 5% of the range (0 for a collapsed range).
slider_step_for :: proc(lo: f32, hi: f32, step: f32) -> f32 {
	if step > 0 {
		return step
	}
	if hi <= lo {
		return 0
	}
	return (hi - lo) * 0.05
}

// toggle is a switch with an optional label; an empty text gives
// the bare switch. The new value comes from the one on screen, so
// a rolled-back frame's retry writes the same value again.
toggle :: proc(ctx: ^Context, text: string, on: ^bool, opts := Toggle_Opts{}, loc := #caller_location) -> (changed: bool) {
	if on == nil {
		latch_at(ctx, Ui_Error.Bad_Input, loc)
		return false
	}
	kind: Kind = .Toggle_Switch if len(text) == 0 else .Toggle
	idx, n := stage_leaf(ctx, opts.common, kind, text, loc)
	if n == nil {
		return false
	}
	changed = activated(n, opts.common)
	if changed {
		on^ = !n.c_value
		ctx.redraw_due = true
	}
	out := on^
	n.s_value = out
	if out != n.c_value {
		n.prop_changed = true
		if !n.staged_new {
			anim_hold(ctx, idx)
		}
	}
	return changed
}

// radio sets value to choice when activated, and shows selected
// while value equals choice.
radio :: proc(ctx: ^Context, text: string, value: ^$T, choice: T, opts := Radio_Opts{}, loc := #caller_location) -> (changed: bool) {
	if value == nil {
		latch_at(ctx, Ui_Error.Bad_Input, loc)
		return false
	}
	changed = radio_at(ctx, text, value^ == choice, opts, loc)
	if changed {
		value^ = choice
		ctx.redraw_due = true
	}
	return changed
}

// radio_at is radio without the value's type. It reports an
// activation that the screen does not show as selected yet.
@(require_results)
radio_at :: proc(ctx: ^Context, text: string, selected: bool, #by_ptr opts: Radio_Opts, #by_ptr loc: runtime.Source_Code_Location) -> (chosen: bool) {
	idx, n := stage_leaf(ctx, opts.common, .Radio, text, loc)
	if n == nil {
		return false
	}
	press := activated(n, opts.common)
	out := selected || press
	n.s_value = out
	if out != n.c_value {
		n.prop_changed = true
		if !n.staged_new {
			anim_hold(ctx, idx)
		}
	}
	return press && (!n.c_value || !selected)
}

// slider keeps value in [low, high], quantised to step when that is
// above zero. A drag or key press wins over value until a commit.
slider :: proc(ctx: ^Context, value: ^f32, low, high: f32, opts := Slider_Opts{}, loc := #caller_location) -> (changed: bool) {
	if value == nil {
		latch_at(ctx, Ui_Error.Bad_Input, loc)
		return false
	}
	_, n := stage_leaf(ctx, opts.common, .Slider, "", loc)
	if n == nil {
		return false
	}
	lo, hi, step := slider_range(low, high, opts.step)
	changed = n.pending_slider && !n.staged_new && !opts.disabled && !opts.hidden
	out := slider_normalize(lo, hi, step, n.pending_slider_val if changed else value^)
	if changed {
		value^ = out
		ctx.redraw_due = true
	}
	n.s_min_val, n.s_max_val, n.s_step_val = lo, hi, step
	n.s_slider_val = out
	if out != n.c_slider_val || lo != n.c_min_val || hi != n.c_max_val || step != n.c_step_val {
		n.prop_changed = true
	}
	return changed
}

// separator reserves a 1px line slot; it never takes focus and
// paints only the line (see paint_controls.odin).
separator :: proc(ctx: ^Context, opts := Separator_Opts{}, loc := #caller_location) {
	_, n := stage_leaf(ctx, opts.common, .Separator, "", loc)
	if n == nil {
		return
	}
	if opts.vertical != n.c_vertical {
		n.prop_changed = true
	}
	n.s_vertical = opts.vertical
}

// spacer reserves size logical px along its container's main axis
// (the cross axis stretches or aligns as usual), or expands from
// zero via grow. It never takes focus.
spacer :: proc(ctx: ^Context, opts := Spacer_Opts{}, loc := #caller_location) {
	_, n := stage_leaf(ctx, opts.common, .Spacer, "", loc)
	if n == nil {
		return
	}
	size := max(0, opts.size)
	if size != n.c_size {
		n.prop_changed = true
	}
	n.s_size = size
}

// measure_check_like sizes toggle/radio like checkbox: control
// box, theme gap, label text, pad insets both axes.
measure_check_like :: proc(ctx: ^Context, n: ^Node, ctrl_w: i32, ctrl_h: i32) -> Error {
	style := staged_style(ctx, n, false)
	_, _, line_h := ctx.text.metrics(ctx.text.ctx, style)
	pad := pad_px(ctx, n)
	box_w := scale_px(ctx, ctrl_w)
	box_h := scale_px(ctx, ctrl_h)
	tw, terr := measure_w_cached(ctx, n.s_text, style)
	if terr != nil {
		return Ui_Error.Text_Failed
	}
	half_pad := max(1, style_vpad_px(ctx, n) / 2)
	gap_v := scale_px(ctx, ctx.theme.gap)
	n.pref_w = max(0, sat_add(sat_add(sat_add(box_w, gap_v), tw), sat_add(pad, pad)))
	n.min_w = n.pref_w
	n.pref_h = max(0, sat_add(max(line_h, box_h), sat_add(half_pad, half_pad)))
	n.min_h = n.pref_h
	return nil
}

// measure_slider_node sizes the slider like progress on the main
// axis (120 preferred / 48 minimum logical px) with a nominal
// control height that also covers the thumb and font line.
measure_slider_node :: proc(ctx: ^Context, n: ^Node) -> Error {
	n.pref_w = scale_px(ctx, 120)
	n.min_w = scale_px(ctx, 48)
	n.pref_h = scale_px(ctx, SLIDER_H)
	n.min_h = n.pref_h
	return nil
}

// measure_separator_node gives the thin axis 1 device px and the
// long axis a 48 logical px preference (a stretched cross axis
// in a container overrides the preference as usual).
measure_separator_node :: proc(ctx: ^Context, n: ^Node) {
	thin := max(1, scale_px(ctx, 1))
	long := scale_px(ctx, 48)
	if n.s_vertical {
		n.pref_w, n.min_w = thin, thin
		n.pref_h, n.min_h = long, long
	} else {
		n.pref_w, n.min_w = long, long
		n.pref_h, n.min_h = thin, thin
	}
}

// measure_spacer_node sizes the spacer at size logical px (scaled)
// along the parent's main axis; a parent without one (grid, center,
// stack, split pane, tabs) gets it on both axes.
measure_spacer_node :: proc(ctx: ^Context, n: ^Node) {
	sz := scale_px(ctx, max(0, n.s_size))
	w, h := sz, sz
	p := &ctx.nodes[n.s_parent]
	#partial switch p.kind {
	case .Row, .Settings_Row:
		h = 0
	case .Root, .Column, .Scroll_Area, .Card, .Group_Box, .Settings_Card, .Collapsing_Header:
		w = 0
	case .Container, .Button_Group:
		if p.s_vertical {
			w = 0
		} else {
			h = 0
		}
	}
	n.pref_w, n.min_w = w, w
	n.pref_h, n.min_h = h, h
}

// Slider_Geom is the one geometry shared by slider painting and
// pointer mapping: track is the travel lane of the thumb centre
// (y/h are the painted track), thumb_cx/cy/radius paint the
// thumb. The thumb centre travels track.x .. track.x+track.w.
Slider_Geom :: struct {
	track:    canvas.Rect,
	thumb_cx: f32,
	thumb_cy: f32,
	thumb_r:  f32,
	frac:     f32,
}

slider_geom :: proc(ctx: ^Context, n: ^Node) -> (Slider_Geom, bool) {
	g: Slider_Geom
	rect := n.c_rect
	if rect.w <= 0 || rect.h <= 0 {
		return g, false
	}
	thumb_d := min(scale_px(ctx, SLIDER_KNOB), rect.h)
	thumb_d = min(thumb_d, rect.w)
	if thumb_d < 1 {
		thumb_d = 1
	}
	track_w := max(0, rect.w - thumb_d)
	track_h := min(rect.h, max(1, scale_px(ctx, SLIDER_TRACK)))
	track_x := sat_i32(i64(rect.x) + i64(thumb_d) / 2)
	track_y := rect.y + (rect.h - track_h) / 2
	frac := slider_frac_value(n.c_min_val, n.c_max_val, n.c_slider_val)
	g.track = {track_x, track_y, track_w, track_h}
	g.thumb_r = f32(thumb_d) / 2
	g.thumb_cx = f32(track_x) + frac * f32(track_w)
	g.thumb_cy = f32(rect.y) + f32(rect.h) / 2
	g.frac = frac
	return g, true
}

// slider_value_from_x maps a pointer x onto the committed range
// via the shared geometry, clamped and quantised like staging.
slider_value_from_x :: proc(ctx: ^Context, n: ^Node, x: i32) -> f32 {
	g, ok := slider_geom(ctx, n)
	if !ok || g.track.w <= 0 {
		return n.c_slider_val
	}
	frac := clamp((f32(x) - f32(g.track.x)) / f32(g.track.w), 0, 1)
	v := n.c_min_val + frac * (n.c_max_val - n.c_min_val)
	return slider_normalize(n.c_min_val, n.c_max_val, n.c_step_val, v)
}

// slider_set_committed stores a dispatch value on the committed
// node (like scroll offsets) and marks it pending for the next
// build; unchanged values add no damage and no pending.
slider_set_committed :: proc(ctx: ^Context, n: ^Node, v: f32) -> bool {
	if v == n.c_slider_val {
		return false
	}
	n.c_slider_val = v
	n.pending_slider_val = v
	n.pending_slider = true
	return true
}

slider_drag_to :: proc(ctx: ^Context, n: ^Node, x: i32) {
	if n.c_disabled {
		return
	}
	_ = slider_set_committed(ctx, n, slider_value_from_x(ctx, n, x))
}

// slider_key applies Left/Right/Up/Down (one effective step) and
// Home/End (range ends) to a focused slider. Handled keys are
// consumed even at a range end where the value cannot move.
slider_key :: proc(ctx: ^Context, n: ^Node, e: Key) -> bool {
	if !e.down || n.c_disabled {
		return false
	}
	lo, hi, step := n.c_min_val, n.c_max_val, n.c_step_val
	delta := slider_step_for(lo, hi, step)
	target := n.c_slider_val
	switch e.code {
	case .Right, .Up:
		target += delta
	case .Left, .Down:
		target -= delta
	case .Home:
		target = lo
	case .End:
		target = hi
	case .Tab, .Escape, .Enter, .Space, .Backspace, .Delete, .None, .A, .C, .X, .V, .Unknown, .Insert, .Page_Up, .Page_Down, .Shift, .Ctrl, .Alt, .Meta, .Caps_Lock, .Num_Lock, .Print_Screen, .Scroll_Lock, .Pause, .Menu, .F1, .F2, .F3, .F4, .F5, .F6, .F7, .F8, .F9, .F10, .F11, .F12, .B, .D, .E, .F, .G, .H, .I, .J, .K, .L, .M, .N, .O, .P, .Q, .R, .S, .T, .U, .W, .Y, .Z, .Digit_0, .Digit_1, .Digit_2, .Digit_3, .Digit_4, .Digit_5, .Digit_6, .Digit_7, .Digit_8, .Digit_9, .Comma, .Period, .Slash, .Backslash, .Semicolon, .Apostrophe, .Bracket_Left, .Bracket_Right, .Minus, .Equal, .Grave:
		return false
	}
	_ = slider_set_committed(ctx, n, slider_normalize(lo, hi, step, target))
	return true
}
