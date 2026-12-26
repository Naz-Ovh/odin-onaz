#+build !js
// Theme motion tests: entries only while something moves, first
// seen settled, interruption, reduced motion, custom curves and
// the checkbox, radio and progress transitions.
package ui

import "core:fmt"
import "core:testing"
import "onaz:ui/motion"

// Motion_App is the app state of one motion specimen, per test so
// tests can run in parallel.
@(private = "file")
Motion_App :: struct {
	rig:   ^Rig,
	on:    bool,
	radio: int,
	frac:  f32,
}

@(private = "file")
motion_make :: proc(t: ^testing.T, reduced := false) -> Motion_App {
	r := rig_make(t)
	rig_anim_enable(t, r, reduced)
	return {rig = r}
}

@(private = "file")
motion_frame :: proc(t: ^testing.T, a: ^Motion_App, now_ms: u64) {
	r := a.rig
	_ = context_tick(&r.ctx, now_ms)
	testing.expect(t, frame_begin(&r.ctx, rig_canvas(r), 200, 200, 1000) == nil, "frame_begin")
	_ = column(&r.ctx, "root", {gap = 4, pad = 8})
	_, _ = checkbox(&r.ctx, "chk", "Check", a.on)
	_, _ = toggle(&r.ctx, "tgl", "Toggle", a.on)
	_, _ = toggle_switch(&r.ctx, "swi", "Switch", a.on)
	_, _ = radio(&r.ctx, "rad0", "Zero", a.radio == 0)
	_, _ = radio(&r.ctx, "rad1", "One", a.radio == 1)
	_ = progress(&r.ctx, "bar", a.frac, {thickness = 8})
	_ = end(&r.ctx)
	committed, err := frame_end(&r.ctx)
	testing.expect(t, committed && err == nil, "frame_end")
	if context_needs_ack(&r.ctx) {
		testing.expect(t, context_present_ack(&r.ctx, true) == nil, "ack")
	}
}

@(private = "file")
node_of :: proc(a: ^Motion_App, id: string) -> ^Node {
	return &a.rig.ctx.nodes[find_id(&a.rig.ctx, id)]
}

@(private = "file")
value_of :: proc(a: ^Motion_App, id: string) -> f32 {
	return anim_value_t(&a.rig.ctx, node_of(a, id))
}

@(private = "file")
entries :: proc(ctx: ^Context) -> (n: int) {
	for &e in ctx.anims {
		if e.used {
			n += 1
		}
	}
	return
}

// box_pixel is inside the checkbox box, clear of its border and mark.
@(private = "file")
box_pixel :: proc(a: ^Motion_App) -> u32 {
	rect := node_of(a, "chk").c_rect
	pad := cpad_px(&a.rig.ctx, node_of(a, "chk"))
	return anim_px(a.rig, rect.x + pad + 13, rect.y + rect.h / 2 + 4)
}

@(test)
test_motion_first_seen_appears_settled :: proc(t: ^testing.T) {
	a := motion_make(t)
	defer rig_free(a.rig)
	a.on, a.radio, a.frac = true, 1, 0.75
	motion_frame(t, &a, 1000)
	for id in ([?]string{"chk", "tgl", "swi", "rad1"}) {
		testing.expect_value(t, value_of(&a, id), f32(1))
	}
	testing.expect_value(t, value_of(&a, "rad0"), f32(0))
	testing.expect_value(t, value_of(&a, "bar"), f32(0.75))
	testing.expect_value(t, entries(&a.rig.ctx), 0)
	testing.expect(t, !context_anim_active(&a.rig.ctx), "nothing to wake for")
}

@(test)
test_motion_speeds_and_release :: proc(t: ^testing.T) {
	a := motion_make(t)
	defer rig_free(a.rig)
	motion_frame(t, &a, 1000)
	off := box_pixel(&a)
	a.on, a.radio, a.frac = true, 1, 0.8
	motion_frame(t, &a, 1000)
	testing.expect_value(t, box_pixel(&a), off)
	testing.expect_value(t, entries(&a.rig.ctx), 6)
	motion_frame(t, &a, 1045)
	half := motion.progress({}, 0.5)
	testing.expect_value(t, value_of(&a, "chk"), half)
	testing.expect_value(t, value_of(&a, "rad1"), half)
	testing.expect_value(t, value_of(&a, "rad0"), 1 - half)
	testing.expect_value(t, box_pixel(&a), u32(blend_color(a.rig.theme.surface, a.rig.theme.accent, half)))
	motion_frame(t, &a, 1070)
	testing.expect_value(t, value_of(&a, "tgl"), half)
	testing.expect_value(t, value_of(&a, "swi"), half)
	testing.expect_value(t, value_of(&a, "chk"), motion.progress({}, f32(70.0 / 90.0)))
	motion_frame(t, &a, 1110)
	testing.expect_value(t, value_of(&a, "bar"), 0.8 * half)
	// Accessibility and the committed node keep the real value.
	testing.expect_value(t, node_of(&a, "bar").c_frac, f32(0.8))
	motion_frame(t, &a, 1219)
	testing.expect(t, context_anim_active(&a.rig.ctx), "progress still moving")
	motion_frame(t, &a, 1220)
	testing.expect_value(t, box_pixel(&a), u32(a.rig.theme.accent))
	testing.expect(t, !context_anim_active(&a.rig.ctx), "all landed")
	motion_frame(t, &a, 1300)
	testing.expect_value(t, entries(&a.rig.ctx), 0)
	testing.expect_value(t, value_of(&a, "bar"), f32(0.8))
}

@(test)
test_motion_interrupted_transition_continues :: proc(t: ^testing.T) {
	a := motion_make(t)
	defer rig_free(a.rig)
	motion_frame(t, &a, 1000)
	a.on, a.frac = true, 1
	motion_frame(t, &a, 1000)
	motion_frame(t, &a, 1045)
	mid_chk, mid_bar := value_of(&a, "chk"), value_of(&a, "bar")
	testing.expect(t, mid_chk > 0 && mid_chk < 1 && mid_bar > 0 && mid_bar < 1, "mid flight")
	a.on, a.frac = false, 0
	motion_frame(t, &a, 1045)
	testing.expect_value(t, value_of(&a, "chk"), mid_chk)
	testing.expect_value(t, value_of(&a, "bar"), mid_bar)
	motion_frame(t, &a, 1090)
	testing.expect_value(t, value_of(&a, "chk"), mid_chk + (0 - mid_chk) * motion.progress({}, 0.5))
}

@(test)
test_motion_reduced_is_instant :: proc(t: ^testing.T) {
	a := motion_make(t, true)
	defer rig_free(a.rig)
	motion_frame(t, &a, 1000)
	a.on, a.radio, a.frac = true, 1, 0.5
	motion_frame(t, &a, 1000)
	testing.expect_value(t, value_of(&a, "chk"), f32(1))
	testing.expect_value(t, value_of(&a, "tgl"), f32(1))
	testing.expect_value(t, value_of(&a, "rad1"), f32(1))
	testing.expect_value(t, value_of(&a, "bar"), f32(0.5))
	testing.expect_value(t, entries(&a.rig.ctx), 0)
	testing.expect(t, !context_anim_active(&a.rig.ctx), "no wake")
}

@(test)
test_motion_custom_app_curve_through_theme :: proc(t: ^testing.T) {
	a := motion_make(t)
	defer rig_free(a.rig)
	custom := motion.Motion{curve = {0.9, 0, 0.1, 1}, ms = 200}
	a.rig.theme.motion = {fast = custom, mid = {ease = .Out_Back, ms = 200}, slow = {ms = -1}}
	motion_frame(t, &a, 1000)
	a.on, a.frac = true, 0.5
	motion_frame(t, &a, 1000)
	// A negative time is instant for that speed only.
	testing.expect_value(t, value_of(&a, "bar"), f32(0.5))
	motion_frame(t, &a, 1060)
	testing.expect_value(t, value_of(&a, "chk"), motion.progress(custom, f32(60.0 / 200.0)))
	motion_frame(t, &a, 1140)
	over := value_of(&a, "tgl")
	testing.expect(t, over > 1, "Out_Back overshoots the knob")
	motion_frame(t, &a, 1200)
	testing.expect_value(t, value_of(&a, "tgl"), f32(1))
	testing.expect_value(t, value_of(&a, "chk"), f32(1))
}

@(private = "file")
many_draw :: proc(t: ^testing.T, r: ^Rig, toggles: bool, on: []bool, ids: []string, now_ms: u64) {
	_ = context_tick(&r.ctx, now_ms)
	testing.expect(t, frame_begin(&r.ctx, rig_canvas(r), 200, 200, 1000) == nil, "frame_begin")
	_ = column(&r.ctx, "root", {gap = 0, pad = 0})
	for id, i in ids {
		if !toggles {
			on[i], _ = checkbox(&r.ctx, id, "", on[i])
		} else if changed, _ := toggle(&r.ctx, id, "", on[i]); changed {
			on[i] = !on[i]
		}
	}
	_ = end(&r.ctx)
	committed, err := frame_end(&r.ctx)
	testing.expect(t, committed && err == nil, "frame_end")
	if context_needs_ack(&r.ctx) {
		testing.expect(t, context_present_ack(&r.ctx, true) == nil, "ack")
	}
}

@(test)
test_motion_thousand_at_rest_hold_no_entry :: proc(t: ^testing.T) {
	check_thousand(t, false)
	check_thousand(t, true)
}

@(private = "file")
check_thousand :: proc(t: ^testing.T, toggles: bool) {
	r := rig_make(t, node_cap = 1100, half = 65536)
	defer rig_free(r)
	r.anims = make([]Anim_Entry, 128)
	cfg := Config{
		nodes = r.nodes, strings_a = r.sa, strings_b = r.sb, damage = r.dmg,
		display_list = &r.dl, theme = &r.theme, text = r.ctx.text, anims = r.anims,
	}
	testing.expect(t, context_init(&r.ctx, cfg) == nil, "init")
	on := make([]bool, 1000)
	defer delete(on)
	ids := make([]string, 1000)
	defer {
		for id in ids {
			delete(id)
		}
		delete(ids)
	}
	for &id, i in ids {
		id = fmt.aprintf("n%d", i)
		on[i] = i % 4 < 2
	}
	many_draw(t, r, toggles, on, ids, 1000)
	many_draw(t, r, toggles, on, ids, 1010)
	testing.expect_value(t, entries(&r.ctx), 0)
	// Clicking two of them still animates them.
	for id, k in ([?]string{"n0", "n1"}) {
		start := u64(2000 + 1000 * k)
		n := &r.ctx.nodes[find_id(&r.ctx, id)]
		before := anim_value_target(n)
		x, y := center_of(n.c_rect)
		click(t, r, x, y)
		many_draw(t, r, toggles, on, ids, start)
		many_draw(t, r, toggles, on, ids, start + 40)
		v := anim_value_t(&r.ctx, n)
		testing.expectf(t, v > 0 && v < 1 && v != before, "%s moves, got %v", id, v)
		many_draw(t, r, toggles, on, ids, start + 500)
		testing.expect_value(t, anim_value_t(&r.ctx, n), 1 - before)
	}
	// The pointer leaves and focus clears: nothing is held.
	_, _ = dispatch(&r.ctx, Event(Pointer_Move{x = -20, y = -20}))
	r.ctx.focus_idx = -1
	many_draw(t, r, toggles, on, ids, 6000)
	many_draw(t, r, toggles, on, ids, 6500)
	many_draw(t, r, toggles, on, ids, 7000)
	testing.expect_value(t, entries(&r.ctx), 0)
}

@(test)
test_motion_pool_entry_size :: proc(t: ^testing.T) {
	testing.expect(t, size_of(Anim_Entry) <= 160, "pool entry did not grow")
}
