#+build !js
// Headless v1 slider tests: layout, click-jump, drag capture,
// keyboard steps, clamp/quantise/defaults, disabled, rollback,
// paint and partial-vs-full pixel parity. Shared rig/helpers
// and V1_State come from ui_test.odin / toggle_radio_test.odin.
package ui

import "core:testing"

v1_slider_idx :: proc(t: ^testing.T, r: ^Rig) -> i32 {
	idx := find_id(&r.ctx, "sld")
	testing.expect(t, idx >= 0, "slider exists")
	return idx
}

// v1_slider_track mirrors slider_geom's documented travel lane
// at 1x for the rig's stretched 184px-wide slider rect.
v1_slider_point :: proc(t: ^testing.T, r: ^Rig, frac_num: i32, frac_den: i32) -> (i32, i32) {
	idx := v1_slider_idx(t, r)
	rect := r.ctx.nodes[idx].c_rect
	track_x := rect.x + 7
	track_w := rect.w - 14
	x := track_x + track_w * frac_num / frac_den
	return x, rect.y + rect.h / 2
}

v1_focus_slider :: proc(t: ^testing.T, r: ^Rig) {
	idx := v1_slider_idx(t, r)
	_ = v1_key(t, r, .Escape)
	_ = v1_key(t, r, .Tab)
	_ = v1_key(t, r, .Tab)
	_ = v1_key(t, r, .Tab)
	testing.expect(t, r.ctx.focus_idx == idx, "tabs focus slider")
}

v1_adopt_slider :: proc(t: ^testing.T, r: ^Rig, st: ^V1_State) {
	v1_frame(t, r, st)
	if st.slider_changed {
		st.slider_val = st.slider_new
	}
}

@(test)
test_v1_slider_layout_and_click_jump :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	st: V1_State
	st.s_min, st.s_max, st.s_step = 0, 10, 2
	v1_frame(t, r, &st)
	idx := v1_slider_idx(t, r)
	rect := r.ctx.nodes[idx].c_rect
	testing.expect(t, rect.w == 184 && rect.h == 16, "slider stretched width, nominal 16 height")
	testing.expect(t, v1_approx(st.slider_new, 0) && !st.slider_changed, "idle slider echoes normalised input")
	mid_x, mid_y := v1_slider_point(t, r, 1, 2)
	click(t, r, mid_x, mid_y)
	v1_frame(t, r, &st)
	// Midpoint is exactly 5, which quantises up to 6 on the step-2 grid.
	testing.expect(t, st.slider_changed && v1_approx(st.slider_new, 6), "click on track mid jumps and quantises to 6")
	testing.expect(t, v1_approx(r.ctx.nodes[idx].c_slider_val, 6) && !r.ctx.nodes[idx].pending_slider, "committed slider value, pending consumed")
	st.slider_val = st.slider_new
	v1_frame(t, r, &st)
	testing.expect(t, !st.slider_changed, "idle after adopt reports no change")
	right_x, right_y := v1_slider_point(t, r, 1, 1)
	click(t, r, right_x, right_y)
	v1_adopt_slider(t, r, &st)
	testing.expect(t, v1_approx(st.slider_val, 10), "click at right end jumps to max")
	left_x, left_y := v1_slider_point(t, r, 0, 1)
	click(t, r, left_x, left_y)
	v1_adopt_slider(t, r, &st)
	testing.expect(t, v1_approx(st.slider_val, 0), "click at left end jumps to min")
}

@(test)
test_v1_slider_drag_capture_outside :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	st: V1_State
	st.s_min, st.s_max, st.s_step = 0, 10, 2
	v1_frame(t, r, &st)
	idx := v1_slider_idx(t, r)
	rect := r.ctx.nodes[idx].c_rect
	cy := rect.y + rect.h / 2
	mid_x, _ := v1_slider_point(t, r, 1, 2)
	_, derr := dispatch(&r.ctx, Event(Pointer_Down{x = mid_x, y = cy, button = 1, serial = 4}))
	testing.expect(t, derr == nil, "slider press dispatch")
	testing.expect(t, r.ctx.nodes[idx].pressed && r.ctx.capture_idx == idx, "slider captures on press")
	testing.expect(t, v1_approx(r.ctx.nodes[idx].c_slider_val, 6), "press jumps (quantised) to track position")
	_, _ = dispatch(&r.ctx, Event(Pointer_Move{x = 1000, y = cy, buttons = 1}))
	testing.expect(t, v1_approx(r.ctx.nodes[idx].c_slider_val, 10), "drag beyond right edge clamps to max")
	testing.expect(t, cursor_kind(&r.ctx) == .Pointer, "capture keeps pointer cursor off-rect")
	_, _ = dispatch(&r.ctx, Event(Pointer_Move{x = -500, y = cy, buttons = 1}))
	testing.expect(t, v1_approx(r.ctx.nodes[idx].c_slider_val, 0), "drag beyond left edge clamps to min")
	_, _ = dispatch(&r.ctx, Event(Pointer_Move{x = mid_x, y = cy + 80, buttons = 1}))
	testing.expect(t, v1_approx(r.ctx.nodes[idx].c_slider_val, 6), "drag off vertically still tracks x")
	_, _ = dispatch(&r.ctx, Event(Pointer_Up{x = mid_x, y = cy + 80, button = 1, serial = 4}))
	testing.expect(t, !r.ctx.nodes[idx].pressed && r.ctx.capture_idx < 0, "release outside ends capture")
	v1_frame(t, r, &st)
	testing.expect(t, st.slider_changed && v1_approx(st.slider_new, 6), "drag value reported once after release")
	st.slider_val = st.slider_new
	v1_frame(t, r, &st)
	testing.expect(t, !st.slider_changed, "drag value does not refire")
	// A plain move after release only hovers; it never drags.
	right_x, _ := v1_slider_point(t, r, 1, 1)
	_, _ = dispatch(&r.ctx, Event(Pointer_Move{x = right_x, y = cy}))
	testing.expect(t, v1_approx(r.ctx.nodes[idx].c_slider_val, 6), "move without capture does not change value")
	// Cancel mid-drag stops capture without reverting the
	// dispatch-owned value (scrollbar/text-edit semantics).
	_, _ = dispatch(&r.ctx, Event(Pointer_Down{x = right_x, y = cy, button = 1, serial = 5}))
	_, _ = dispatch(&r.ctx, Event(Cancel{}))
	testing.expect(t, r.ctx.capture_idx < 0 && !r.ctx.nodes[idx].pressed, "cancel ends slider capture")
	v1_frame(t, r, &st)
	testing.expect(t, st.slider_changed && v1_approx(st.slider_new, 10), "cancelled drag value still stages once")
}

@(test)
test_v1_slider_keyboard_steps :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	st: V1_State
	st.s_min, st.s_max, st.s_step = 0, 10, 2
	v1_frame(t, r, &st)
	v1_focus_slider(t, r)
	cases := [8]struct {
		code: Key_Code,
		want: f32,
	}{{.Right, 2}, {.Up, 4}, {.Down, 2}, {.Left, 0}, {.End, 10}, {.Home, 0}, {.Right, 2}, {.Left, 0}}
	for c in cases {
		testing.expect(t, v1_key(t, r, c.code), "slider arrow/home/end handled")
		v1_adopt_slider(t, r, &st)
		testing.expect(t, v1_approx(st.slider_val, c.want), "slider keyboard value")        
	}
	// At the max, Right is consumed but cannot move or report.
	testing.expect(t, v1_key(t, r, .End), "end consumed")
	v1_adopt_slider(t, r, &st)
	testing.expect(t, v1_key(t, r, .Right), "right at max consumed")
	v1_frame(t, r, &st)
	testing.expect(t, !st.slider_changed && v1_approx(st.slider_new, 10), "right at max reports no change")
	testing.expect(t, !v1_key(t, r, .Space), "space does not drive slider")
}

@(test)
test_v1_slider_keyboard_default_step :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	st: V1_State
	st.s_min, st.s_max, st.s_step = 0, 100, 0
	v1_frame(t, r, &st)
	v1_focus_slider(t, r)
	testing.expect(t, v1_key(t, r, .Right), "right handled with default step")
	v1_adopt_slider(t, r, &st)
	testing.expect(t, v1_approx(st.slider_val, 5), "step 0 means 5% of range (5)")
	testing.expect(t, v1_key(t, r, .End), "end handled")
	v1_adopt_slider(t, r, &st)
	testing.expect(t, v1_approx(st.slider_val, 100), "end jumps to max")
	testing.expect(t, v1_key(t, r, .Left), "left handled")
	v1_adopt_slider(t, r, &st)
	testing.expect(t, v1_approx(st.slider_val, 95), "left steps down 5% from max")
	testing.expect(t, v1_key(t, r, .Home), "home handled")
	v1_adopt_slider(t, r, &st)
	testing.expect(t, v1_approx(st.slider_val, 0), "home jumps to min")
}

@(test)
test_v1_slider_clamp_quantize_defaults :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	st: V1_State
	st.s_min, st.s_max, st.s_step = 0, 10, 2
	st.slider_val = 6.9
	v1_frame(t, r, &st)
	testing.expect(t, v1_approx(st.slider_new, 6), "value quantised down to step grid")
	st.slider_val = 7
	v1_frame(t, r, &st)
	testing.expect(t, v1_approx(st.slider_new, 8), "half step rounds up")
	st.slider_val = 99
	v1_frame(t, r, &st)
	testing.expect(t, v1_approx(st.slider_new, 10), "value clamped to max")
	st.slider_val = -5
	v1_frame(t, r, &st)
	testing.expect(t, v1_approx(st.slider_new, 0), "value clamped to min")
	// All-zero opts mean the 0..1 default range, no quantising.
	st.s_min, st.s_max, st.s_step = 0, 0, 0
	st.slider_val = 0.25
	v1_frame(t, r, &st)
	idx := v1_slider_idx(t, r)
	testing.expect(t, v1_approx(st.slider_new, 0.25), "zero opts default range keeps fraction")
	testing.expect(t, v1_approx(r.ctx.nodes[idx].c_min_val, 0) && v1_approx(r.ctx.nodes[idx].c_max_val, 1), "zero opts commit 0..1")
	// Inverted range widens hi to lo+1 instead of dividing by 0.
	st.s_min, st.s_max = 10, 5
	st.slider_val = 7
	v1_frame(t, r, &st)
	testing.expect(t, v1_approx(st.slider_new, 10) && v1_approx(r.ctx.nodes[idx].c_max_val, 11), "inverted range widens safely")
	// Negative step disables quantising.
	st.s_min, st.s_max, st.s_step = 0, 1, -1
	st.slider_val = 0.37
	v1_frame(t, r, &st)
	testing.expect(t, v1_approx(st.slider_new, 0.37), "negative step means no quantisation")
	// NaN value and NaN range fall back to lo / 0..1, never NaN out.
	zero := f32(0)
	nan := zero / zero
	st.s_min, st.s_max, st.s_step = nan, nan, nan
	st.slider_val = nan
	v1_frame(t, r, &st)
	testing.expect(t, v1_approx(st.slider_new, 0), "NaN inputs sanitise to lo of 0..1")
	testing.expect(t, v1_approx(r.ctx.nodes[idx].c_max_val, 1), "NaN range commits 0..1")
}

@(test)
test_v1_slider_disabled :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	st: V1_State
	st.s_min, st.s_max, st.s_step = 0, 10, 2
	st.slider_val = 4
	v1_frame(t, r, &st)
	idx := v1_slider_idx(t, r)
	st.slider_dis = true
	v1_frame(t, r, &st)
	mid_x, mid_y := v1_slider_point(t, r, 1, 2)
	click(t, r, mid_x, mid_y)
	v1_frame(t, r, &st)
	testing.expect(t, !st.slider_changed && v1_approx(st.slider_new, 4), "disabled slider ignores clicks")
	testing.expect(t, v1_approx(r.ctx.nodes[idx].c_slider_val, 4), "disabled slider value unchanged")
	_, _ = dispatch(&r.ctx, Event(Pointer_Move{x = mid_x, y = mid_y}))
	testing.expect(t, cursor_kind(&r.ctx) == .Default, "disabled slider default cursor")
	_ = v1_key(t, r, .Escape)
	_ = v1_key(t, r, .Tab)
	_ = v1_key(t, r, .Tab)
	testing.expect(t, r.ctx.focus_idx != idx, "disabled slider skipped by tab")
	// A pending drag value is ignored (and consumed) once the
	// app stages the slider disabled, like checkbox activation.
	st.slider_dis = false
	st.slider_val = 0
	v1_frame(t, r, &st)
	click(t, r, mid_x, mid_y)
	st.slider_dis = true
	v1_frame(t, r, &st)
	testing.expect(t, !st.slider_changed && v1_approx(st.slider_new, 0), "disabled staging ignores pending drag")
	testing.expect(t, !r.ctx.nodes[idx].pending_slider, "pending consumed by disabled staging frame")
}

@(test)
test_v1_slider_rollback :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	st: V1_State
	st.s_min, st.s_max, st.s_step = 0, 10, 2
	v1_frame(t, r, &st)
	idx := v1_slider_idx(t, r)
	mid_x, mid_y := v1_slider_point(t, r, 1, 2)
	click(t, r, mid_x, mid_y)
	applications := 0
	testing.expect(t, frame_begin(&r.ctx, rig_canvas(r), 200, 200, 1000) == nil, "rollback begin")
	_ = column(&r.ctx, "root", {gap = 4, pad = 8})
	_, _ = toggle(&r.ctx, "tgl", "Power", st.toggle_on, {align = .Start})
	_, _ = radio(&r.ctx, "rad", "Mode", st.radio_sel, {align = .Start})
	prov_new, prov_changed, _ := slider(&r.ctx, "sld", st.slider_val, {min_val = 0, max_val = 10, step = 2})
	_, _, dup_err := slider(&r.ctx, "sld", st.slider_val, {min_val = 0, max_val = 10, step = 2})
	testing.expect(t, prov_changed && v1_approx(prov_new, 6) && dup_err == nil, "provisional slider before rollback")
	testing.expect(t, label(&r.ctx, "", "") == Ui_Error.Bad_Id, "an empty id fails the frame")
	_ = end(&r.ctx)
	committed, ferr := frame_end(&r.ctx)
	testing.expect(t, !committed && ferr == Ui_Error.Bad_Id, "failed slider frame rolls back")
	testing.expect(t, r.ctx.nodes[idx].pending_slider, "slider pending survives rollback")
	v1_frame(t, r, &st)
	if st.slider_changed {
		st.slider_val = st.slider_new
		applications += 1
	}
	testing.expect(t, v1_approx(st.slider_val, 6) && applications == 1, "slider drag applied exactly once after rollback")
	v1_frame(t, r, &st)
	testing.expect(t, !st.slider_changed, "slider does not refire after commit")
}

@(test)
test_v1_slider_paint_pixels :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	shipped(r)
	draw :: proc(r: ^Rig) {
		_ = column(&r.ctx, "root", {gap = 4, pad = 8})
		_, _, _ = slider(&r.ctx, "sld", 5, {min_val = 0, max_val = 10, step = 1})
		_, _, _ = slider(&r.ctx, "sld-dis", 5, {min_val = 0, max_val = 10, step = 1, disabled = true})
		_ = end(&r.ctx)
	}
	rig_frame(t, r, draw)
	th := r.theme
	rect := r.ctx.nodes[find_id(&r.ctx, "sld")].c_rect
	track_x := rect.x + 7
	track_y := rect.y + (rect.h - 4) / 2
	track_w := rect.w - 14
	testing.expect(t, px_at(r, track_x + 2, track_y + 2) == u32(th.accent), "filled track left is accent")
	testing.expect(t, px_at(r, track_x + track_w - 2, track_y + 2) == u32(th.track), "unfilled track right is theme.track")
	testing.expect(t, px_at(r, track_x + track_w / 2, rect.y + rect.h / 2) == u32(th.surface), "thumb centre is surface fill")
	testing.expect(t, count_color_in(r, {track_x, track_y, track_w, 4}, u32(th.accent)) > 40, "half track filled accent")
	dis := r.ctx.nodes[find_id(&r.ctx, "sld-dis")].c_rect
	testing.expect(t, count_color_in(r, dis, u32(th.accent)) == 0, "disabled slider has no accent")
	testing.expect(t, count_color_in(r, dis, u32(th.disabled)) > 20, "disabled filled portion in disabled tone")
}

step_draw_v1 :: proc(r: ^Rig) {
	on := r.step >= 1
	sel := r.step >= 1
	val := f32(2) + f32(r.step) * f32(3)
	dis := r.step == 2
	_ = column(&r.ctx, "root", {gap = 4, pad = 8})
	_, _ = toggle(&r.ctx, "tgl", "Wi-Fi", on, {disabled = dis, align = .Start})
	_, _ = radio(&r.ctx, "rad", "Auto", sel, {disabled = dis, align = .Start})
	_, _, _ = slider(&r.ctx, "sld", val, {min_val = 0, max_val = 10, step = 1, disabled = dis})
	_ = separator(&r.ctx, "sep", {align = .Start})
	_ = row(&r.ctx, "row1", {gap = 4, pad = 0})
	_ = separator(&r.ctx, "sep-v", {vertical = true})
	_ = label(&r.ctx, "lab", "State", {align = .Start})
	_ = spacer(&r.ctx, "sp", {size = 8})
	_ = label(&r.ctx, "lab2", "End", {align = .Start})
	_ = end(&r.ctx)
	_ = spacer(&r.ctx, "sp-grow", {grow = 1})
	_ = end(&r.ctx)
}

@(test)
test_v1_partial_vs_full_parity :: proc(t: ^testing.T) {
	a := rig_make(t)
	b := rig_make(t)
	defer rig_free(a)
	defer rig_free(b)
	shipped(a)
	shipped(b)
	for step in 0..<3 {
		a.step = step
		b.step = step
		if step == 1 {
			for r in ([2]^Rig{a, b}) {
				_ = v1_key(t, r, .Tab)
				_ = v1_key(t, r, .Tab)
				_ = v1_key(t, r, .Tab)
				_ = v1_key(t, r, .Right)
				sidx := find_id(&r.ctx, "sld")
				sx, sy := center_of(r.ctx.nodes[sidx].c_rect)
				click(t, r, sx + 20, sy)
			}
		}
		testing.expect(t, frame_begin(&a.ctx, rig_canvas(a), 200, 200, 1000) == nil, "parity a begin")
		step_draw_v1(a)
		ca, ea := frame_end(&a.ctx)
		testing.expect(t, ca && ea == nil, "parity a commits")
		if context_needs_ack(&a.ctx) {
			testing.expect(t, context_present_ack(&a.ctx, true) == nil, "parity a ack")
		}
		for i in 0..<len(b.pixels) {
			b.pixels[i] = 0xDEADBEEF
		}
		testing.expect(t, frame_begin(&b.ctx, rig_canvas(b), 200, 200, 1000) == nil, "parity b begin")
		testing.expect(t, context_damage_all(&b.ctx) == nil, "parity b full damage")
		step_draw_v1(b)
		cb, eb := frame_end(&b.ctx)
		testing.expect(t, cb && eb == nil, "parity b commits")
		testing.expect(t, context_present_ack(&b.ctx, true) == nil, "parity b ack")
		mismatch := 0
		for i in 0..<len(a.pixels) {
			if a.pixels[i] != b.pixels[i] {
				mismatch += 1
			}
		}
		testing.expect(t, mismatch == 0, "incremental pixels equal forced-full pixels (v1 controls)")
	}
}
