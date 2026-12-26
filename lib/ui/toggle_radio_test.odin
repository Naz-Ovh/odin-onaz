#+build !js
// Headless v1 tests: toggle, radio, separator and spacer
// staging, activation, keyboard, cursor, rollback and paint.
// Slider behaviour lives in slider_test.odin; shared rig and
// helpers come from ui_test.odin / paint_style_test.odin.
package ui

import "core:testing"
import "onaz:gfx/canvas"

// V1_State is the simulated app state handed to build_v1_basic;
// the *_changed / *_now / slider_new fields capture each
// widget's provisional return from the most recent build.
V1_State :: struct {
	toggle_on:     bool,
	toggle_changed: bool,
	radio_sel:     bool,
	radio_now:     bool,
	slider_val:    f32,
	slider_new:    f32,
	slider_changed: bool,
	toggle_dis:    bool,
	radio_dis:     bool,
	slider_dis:    bool,
	s_min:         f32,
	s_max:         f32,
	s_step:        f32,
}

build_v1_basic :: proc(r: ^Rig, st: ^V1_State) {
	_ = column(&r.ctx, "root", {gap = 4, pad = 8})
	st.toggle_changed, _ = toggle(&r.ctx, "tgl", "Power", st.toggle_on, {disabled = st.toggle_dis, align = .Start})
	st.radio_now, _ = radio(&r.ctx, "rad", "Mode", st.radio_sel, {disabled = st.radio_dis, align = .Start})
	st.slider_new, st.slider_changed, _ = slider(&r.ctx, "sld", st.slider_val, {min_val = st.s_min, max_val = st.s_max, step = st.s_step, disabled = st.slider_dis})
	_ = end(&r.ctx)
}

v1_frame :: proc(t: ^testing.T, r: ^Rig, st: ^V1_State) {
	testing.expect(t, frame_begin(&r.ctx, rig_canvas(r), 200, 200, 1000) == nil, "v1 frame_begin")
	build_v1_basic(r, st)
	committed, ferr := frame_end(&r.ctx)
	testing.expect(t, committed && ferr == nil, "v1 frame committed")
	if context_needs_ack(&r.ctx) {
		testing.expect(t, context_present_ack(&r.ctx, true) == nil, "v1 ack")
	}
}

v1_key :: proc(t: ^testing.T, r: ^Rig, code: Key_Code, shift := false) -> bool {
	handled, err := dispatch(&r.ctx, Event(Key{code = code, down = true, shift = shift}))
	testing.expect(t, err == nil, "v1 key dispatch")
	return handled
}

v1_click_id :: proc(t: ^testing.T, r: ^Rig, id: string) {
	idx := find_id(&r.ctx, id)
	testing.expect(t, idx >= 0, "v1 click target exists")
	if idx < 0 {
		return
	}
	cx, cy := center_of(r.ctx.nodes[idx].c_rect)
	click(t, r, cx, cy)
}

v1_move_to :: proc(t: ^testing.T, r: ^Rig, id: string) {
	idx := find_id(&r.ctx, id)
	testing.expect(t, idx >= 0, "v1 move target exists")
	if idx < 0 {
		return
	}
	cx, cy := center_of(r.ctx.nodes[idx].c_rect)
	_, err := dispatch(&r.ctx, Event(Pointer_Move{x = cx, y = cy}))
	testing.expect(t, err == nil, "v1 move dispatch")
}

v1_approx :: proc(a: f32, b: f32) -> bool {
	d := a - b
	if d < 0 {
		d = -d
	}
	return d < 0.001
}

@(test)
test_v1_toggle_layout_and_click :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	st: V1_State
	st.s_min, st.s_max, st.s_step = 0, 10, 2
	v1_frame(t, r, &st)
	idx := find_id(&r.ctx, "tgl")
	testing.expect(t, idx >= 0, "toggle exists")
	rect := r.ctx.nodes[idx].c_rect
	// 32 track + 8 gap + "Power" 5*6 + 2*8 pad; nominal 24 height.
	testing.expect(t, rect.w == 86 && rect.h == 24, "toggle pref size 86x24 at Start align")
	testing.expect(t, !st.toggle_changed && !r.ctx.nodes[idx].c_value, "idle toggle off, no change")
	applications := 0
	for want_on in ([2]bool{true, false}) {
		v1_click_id(t, r, "tgl")
		v1_frame(t, r, &st)
		testing.expect(t, st.toggle_changed, "click frame reports changed")
		if st.toggle_changed {
			st.toggle_on = !st.toggle_on
			applications += 1
		}
		testing.expect(t, st.toggle_on == want_on, "app state flipped once per click")
		testing.expect(t, r.ctx.nodes[idx].c_value == want_on && !r.ctx.nodes[idx].pending_act, "committed toggle value, pending consumed")
	}
	v1_frame(t, r, &st)
	testing.expect(t, !st.toggle_changed && applications == 2, "toggle activation fires exactly once per click")
	// Press-and-release outside must not activate.
	cx, cy := center_of(r.ctx.nodes[idx].c_rect)
	_, _ = dispatch(&r.ctx, Event(Pointer_Down{x = cx, y = cy, button = 1, serial = 9}))
	_, _ = dispatch(&r.ctx, Event(Pointer_Up{x = cx + 80, y = cy + 40, button = 1, serial = 9}))
	v1_frame(t, r, &st)
	testing.expect(t, !st.toggle_changed, "release outside toggle does not activate")
}

@(test)
test_v1_toggle_keyboard_and_disabled :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	st: V1_State
	st.s_min, st.s_max, st.s_step = 0, 10, 2
	v1_frame(t, r, &st)
	idx := find_id(&r.ctx, "tgl")
	testing.expect(t, v1_key(t, r, .Tab), "tab handled")
	testing.expect(t, r.ctx.focus_idx == idx, "tab focuses toggle first")
	testing.expect(t, v1_key(t, r, .Space), "space handled on toggle")
	v1_frame(t, r, &st)
	testing.expect(t, st.toggle_changed && r.ctx.nodes[idx].c_value, "space toggles on")
	st.toggle_on = true
	testing.expect(t, v1_key(t, r, .Enter), "enter handled on toggle")
	v1_frame(t, r, &st)
	testing.expect(t, st.toggle_changed && !r.ctx.nodes[idx].c_value, "enter toggles back off")
	st.toggle_on = false
	v1_frame(t, r, &st)
	testing.expect(t, !st.toggle_changed, "keyboard activation fires once")
	// Disabled toggle: unclickable, unfocusable, no pending.
	st.toggle_dis = true
	v1_frame(t, r, &st)
	testing.expect(t, r.ctx.nodes[idx].c_disabled, "toggle committed disabled")
	v1_click_id(t, r, "tgl")
	v1_frame(t, r, &st)
	testing.expect(t, !st.toggle_changed && !r.ctx.nodes[idx].c_value, "disabled toggle ignores clicks")
	_ = v1_key(t, r, .Escape)
	testing.expect(t, r.ctx.focus_idx < 0, "focus cleared before tab check")
	testing.expect(t, v1_key(t, r, .Tab), "tab handled with disabled toggle")
	testing.expect(t, r.ctx.focus_idx != idx, "disabled toggle skipped by tab")
}

@(test)
test_v1_radio_activation_semantics :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	st: V1_State
	st.s_min, st.s_max, st.s_step = 0, 10, 2
	v1_frame(t, r, &st)
	idx := find_id(&r.ctx, "rad")
	testing.expect(t, idx >= 0 && !st.radio_now && !r.ctx.nodes[idx].c_value, "idle unselected radio")
	v1_click_id(t, r, "rad")
	v1_frame(t, r, &st)
	testing.expect(t, st.radio_now && r.ctx.nodes[idx].c_value, "click selects radio")
	st.radio_sel = true
	v1_frame(t, r, &st)
	testing.expect(t, st.radio_now, "already-selected radio reports true on idle frames")
	v1_click_id(t, r, "rad")
	v1_frame(t, r, &st)
	testing.expect(t, st.radio_now && r.ctx.nodes[idx].c_value, "clicking selected radio re-reports true (idempotent)")
	st.radio_sel = false
	v1_frame(t, r, &st)
	testing.expect(t, !st.radio_now && !r.ctx.nodes[idx].c_value, "external deselect clears radio")
	// Keyboard: Tab to toggle, Tab to radio, Space selects.
	testing.expect(t, v1_key(t, r, .Escape), "escape clears focus")
	_ = v1_key(t, r, .Tab)
	_ = v1_key(t, r, .Tab)
	testing.expect(t, r.ctx.focus_idx == idx, "tabs focus radio")
	testing.expect(t, v1_key(t, r, .Enter), "enter handled on radio")
	v1_frame(t, r, &st)
	testing.expect(t, st.radio_now && r.ctx.nodes[idx].c_value, "enter selects radio")
	// Disabled radio ignores activation.
	st.radio_sel = false
	st.radio_dis = true
	v1_frame(t, r, &st)
	v1_click_id(t, r, "rad")
	v1_frame(t, r, &st)
	testing.expect(t, !st.radio_now && !r.ctx.nodes[idx].c_value, "disabled radio ignores clicks")
}

build_v1_sep_tree :: proc(r: ^Rig) {
	hidden_spacer := r.step == 1
	_ = column(&r.ctx, "root", {gap = 0, pad = 8, grow = 1})
	_ = label(&r.ctx, "a", "A", {align = .Start})
	_ = separator(&r.ctx, "sep-h", {align = .Start})
	_ = spacer(&r.ctx, "sp", {size = 10, hidden = hidden_spacer, align = .Start})
	_ = row(&r.ctx, "row1", {gap = 0, pad = 0})
	_ = separator(&r.ctx, "sep-v", {vertical = true})
	_ = label(&r.ctx, "b", "B", {align = .Start})
	_ = end(&r.ctx)
	_ = spacer(&r.ctx, "sp-grow", {grow = 1})
	_ = end(&r.ctx)
}

@(test)
test_v1_separator_spacer_layout :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	draw :: proc(r: ^Rig) {
		build_v1_sep_tree(r)
	}
	rig_frame(t, r, draw)
	a := r.ctx.nodes[find_id(&r.ctx, "a")].c_rect
	sep_h := r.ctx.nodes[find_id(&r.ctx, "sep-h")].c_rect
	sp := r.ctx.nodes[find_id(&r.ctx, "sp")].c_rect
	row1 := r.ctx.nodes[find_id(&r.ctx, "row1")].c_rect
	sep_v := r.ctx.nodes[find_id(&r.ctx, "sep-v")].c_rect
	sp_grow := r.ctx.nodes[find_id(&r.ctx, "sp-grow")].c_rect
	testing.expect(t, sep_h.h == 1 && sep_h.w == 48, "horizontal separator 48x1 at Start align")
	testing.expect(t, sep_h.y == a.y + a.h, "separator sits directly under label (gap 0)")
	testing.expect(t, sp.h == 10 && sp.y == sep_h.y + 1, "spacer reserves its 10px height")
	testing.expect(t, sep_v.w == 1 && sep_v.h == row1.h && sep_v.h == 48, "vertical separator 1 wide, row height")
	testing.expect(t, sp_grow.h > 50 && sp_grow.y + sp_grow.h == 192, "grow spacer fills remaining column height")
	testing.expect(t, !focusable_kind(.Separator) && !focusable_kind(.Spacer), "separator/spacer never focusable")
	testing.expect(t, cursor_for_kind(.Separator) == .Default && cursor_for_kind(.Spacer) == .Default, "separator/spacer default cursor")
	// Hidden spacer collapses: row moves up by its 10px.
	r.step = 1
	rig_frame(t, r, draw)
	row1b := r.ctx.nodes[find_id(&r.ctx, "row1")].c_rect
	testing.expect(t, row1b.y == row1.y - 10, "hidden spacer takes no space")
}

@(test)
test_v1_cursor_and_focus_chain :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	st: V1_State
	st.s_min, st.s_max, st.s_step = 0, 10, 2
	v1_frame(t, r, &st)
	v1_move_to(t, r, "tgl")
	testing.expect(t, cursor_kind(&r.ctx) == .Pointer, "toggle pointer cursor")
	v1_move_to(t, r, "rad")
	testing.expect(t, cursor_kind(&r.ctx) == .Pointer, "radio pointer cursor")
	v1_move_to(t, r, "sld")
	testing.expect(t, cursor_kind(&r.ctx) == .Pointer, "slider pointer cursor")
	_ = v1_key(t, r, .Escape)
	_ = v1_key(t, r, .Tab)
	testing.expect(t, r.ctx.focus_idx == find_id(&r.ctx, "tgl"), "tab 1 focuses toggle")
	_ = v1_key(t, r, .Tab)
	testing.expect(t, r.ctx.focus_idx == find_id(&r.ctx, "rad"), "tab 2 focuses radio")
	_ = v1_key(t, r, .Tab)
	testing.expect(t, r.ctx.focus_idx == find_id(&r.ctx, "sld"), "tab 3 focuses slider")
	_ = v1_key(t, r, .Tab)
	testing.expect(t, r.ctx.focus_idx == find_id(&r.ctx, "tgl"), "tab wraps to toggle")
	_ = v1_key(t, r, .Tab, true)
	testing.expect(t, r.ctx.focus_idx == find_id(&r.ctx, "sld"), "shift-tab wraps back to slider")
	// Separator/spacer areas report the default cursor.
	b := rig_make(t)
	defer rig_free(b)
	rig_frame(t, b, proc(r: ^Rig) {
		build_v1_sep_tree(r)
	})
	v1_move_to(t, b, "sep-h")
	testing.expect(t, cursor_kind(&b.ctx) == .Default, "separator default cursor")
	v1_move_to(t, b, "sp")
	testing.expect(t, cursor_kind(&b.ctx) == .Default, "spacer default cursor")
	testing.expect(t, !v1_key(t, b, .Tab), "sep tree has no focusables: tab unhandled")
}

@(test)
test_v1_toggle_radio_rollback :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	st: V1_State
	st.s_min, st.s_max, st.s_step = 0, 10, 2
	v1_frame(t, r, &st)
	tgl_idx := find_id(&r.ctx, "tgl")
	rad_idx := find_id(&r.ctx, "rad")
	v1_click_id(t, r, "tgl")
	v1_click_id(t, r, "rad")
	// Failing frame: the empty id rolls the build back.
	testing.expect(t, frame_begin(&r.ctx, rig_canvas(r), 200, 200, 1000) == nil, "rollback frame_begin")
	_ = column(&r.ctx, "root", {gap = 4, pad = 8})
	prov_changed, _ := toggle(&r.ctx, "tgl", "Power", st.toggle_on, {align = .Start})
	_, _ = radio(&r.ctx, "rad", "Mode", st.radio_sel, {align = .Start})
	_, _, _ = slider(&r.ctx, "sld", st.slider_val, {min_val = 0, max_val = 10, step = 2})
	_, dup_err := toggle(&r.ctx, "tgl", "Power", st.toggle_on, {align = .Start})
	testing.expect(t, prov_changed && dup_err == nil, "provisional returns before rollback")
	testing.expect(t, label(&r.ctx, "", "") == Ui_Error.Bad_Id, "an empty id fails the frame")
	_ = end(&r.ctx)
	committed, ferr := frame_end(&r.ctx)
	testing.expect(t, !committed && ferr == Ui_Error.Bad_Id, "failed frame rolls back")
	testing.expect(t, !r.ctx.nodes[tgl_idx].c_value && !r.ctx.nodes[rad_idx].c_value, "committed values untouched by rollback")
	testing.expect(t, r.ctx.nodes[tgl_idx].pending_act && r.ctx.nodes[rad_idx].pending_act, "pendings survive rollback")
	// Next good frame fires each activation exactly once.
	v1_frame(t, r, &st)
	testing.expect(t, st.toggle_changed && r.ctx.nodes[tgl_idx].c_value, "toggle fires after rollback")
	testing.expect(t, st.radio_now && r.ctx.nodes[rad_idx].c_value, "radio fires after rollback")
	st.toggle_on = true
	st.radio_sel = true
	v1_frame(t, r, &st)
	testing.expect(t, !st.toggle_changed, "toggle does not refire after commit")
}

build_v1_paint_tree :: proc(r: ^Rig) {
	_ = column(&r.ctx, "root", {gap = 4, pad = 8})
	_, _ = toggle(&r.ctx, "tgl-on", "On", true, {align = .Start})
	_, _ = toggle(&r.ctx, "tgl-off", "Off", false, {align = .Start})
	_, _ = toggle(&r.ctx, "tgl-dis", "Dis", true, {disabled = true, align = .Start})
	_, _ = radio(&r.ctx, "rad-on", "Sel", true, {align = .Start})
	_, _ = radio(&r.ctx, "rad-off", "Off", false, {align = .Start})
	_ = separator(&r.ctx, "sep", {align = .Start})
	_ = end(&r.ctx)
}

count_color_in :: proc(r: ^Rig, rect: canvas.Rect, col: u32) -> int {
	n := 0
	for yy in rect.y..<rect.y + rect.h {
		for xx in rect.x..<rect.x + rect.w {
			if px_at(r, xx, yy) == col {
				n += 1
			}
		}
	}
	return n
}

@(test)
test_v1_toggle_radio_paint :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	shipped(r)
	rig_frame(t, r, proc(r: ^Rig) {
		build_v1_paint_tree(r)
	})
	testing.expect(t, r.theme.pad == 8, "shipped pad pin for paint geometry")
	th := r.theme
	on_rect := r.ctx.nodes[find_id(&r.ctx, "tgl-on")].c_rect
	off_rect := r.ctx.nodes[find_id(&r.ctx, "tgl-off")].c_rect
	dis_rect := r.ctx.nodes[find_id(&r.ctx, "tgl-dis")].c_rect
	track_of :: proc(rect: canvas.Rect) -> canvas.Rect {
		return {rect.x + 8, rect.y + (rect.h - 18) / 2, 32, 18}
	}
	on_track := track_of(on_rect)
	off_track := track_of(off_rect)
	dis_track := track_of(dis_rect)
	testing.expect(t, px_at(r, on_track.x + 4, on_track.y + 9) == u32(th.accent), "on toggle track left is accent")
	testing.expect(t, px_at(r, on_track.x + 24, on_track.y + 9) == u32(th.accent_text), "on knob parked right in accent_text")
	testing.expect(t, px_at(r, off_track.x + 24, off_track.y + 9) == u32(th.control_outline), "off toggle track is the outline tone")
	testing.expect(t, count_color_in(r, on_track, u32(th.accent)) > 100, "on track mostly accent")
	testing.expect(t, count_color_in(r, off_track, u32(th.accent)) == 0, "off track has no accent")
	testing.expect(t, count_color_in(r, dis_track, u32(th.accent)) == 0, "disabled on-toggle has no accent")
	testing.expect(t, count_color_in(r, dis_track, over(canvas.Color(over(th.surface, faded(th.accent))), faded(th.accent_text))) > 20, "disabled knob/targets in disabled tone")
	rad_on := r.ctx.nodes[find_id(&r.ctx, "rad-on")].c_rect
	rad_off := r.ctx.nodes[find_id(&r.ctx, "rad-off")].c_rect
	rcx := rad_on.x + 8 + 8
	rcy := rad_on.y + rad_on.h / 2
	testing.expect(t, px_at(r, rcx, rcy) == u32(th.accent_text), "selected radio dot centre is white on the accent fill")
	testing.expect(t, px_at(r, rad_off.x + 16, rad_off.y + rad_off.h / 2) == u32(th.surface), "unselected radio centre is surface")
	testing.expect(t, count_color_in(r, {rad_off.x + 8, rad_off.y + 4, 16, 16}, u32(th.accent)) == 0, "unselected radio has no accent dot")
	sep := r.ctx.nodes[find_id(&r.ctx, "sep")].c_rect
	testing.expect(t, px_at(r, sep.x + 4, sep.y) == u32(th.border), "separator line is theme.border")
}

@(test)
test_v1_controls_no_alloc_paint :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	st: V1_State
	st.s_min, st.s_max, st.s_step = 0, 10, 2
	st.toggle_on = true
	st.radio_sel = true
	st.slider_val = 4
	v1_frame(t, r, &st)
	testing.expect(t, context_damage_all(&r.ctx) == nil, "force repaint")
	g: Counting_Guard
	ls_guard_install(&g)
	testing.expect(t, frame_begin(&r.ctx, rig_canvas(r), 200, 200, 1000) == nil, "guarded begin")
	build_v1_basic(r, &st)
	committed, ferr := frame_end(&r.ctx)
	testing.expect(t, committed && ferr == nil, "guarded commit")
	if context_needs_ack(&r.ctx) {
		testing.expect(t, context_present_ack(&r.ctx, true) == nil, "guarded ack")
	}
	calls := ls_guard_done(&g)
	testing.expect(t, calls == 0, "v1 controls paint/layout made no allocations")
}
