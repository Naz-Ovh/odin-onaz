package ui

import "core:testing"

@(private = "file")
motion_specimen :: proc(r: ^Rig) {
	_ = button(&r.ctx, "slow", {id = "slow", motion = {ease = .Linear, ms = 1000}})
	_ = button(&r.ctx, "theme", {id = "theme"})
}

@(test)
test_motion_option_replaces_the_theme_speed :: proc(t: ^testing.T) {
	for id in ([]string{"slow", "theme"}) {
		r := rig_make(t)
		defer rig_free(r)
		r.anims = make([]Anim_Entry, 4)
		r.ctx.anims = r.anims
		rig_frame(t, r, motion_specimen)
		_ = context_tick(&r.ctx, 1000)
		rig_frame(t, r, motion_specimen)
		idx := find_id(&r.ctx, id)
		x, y := center_of(r.ctx.nodes[idx].c_rect)
		_, err := dispatch(&r.ctx, Event(Pointer_Move{x = x, y = y}))
		testing.expect(t, err == nil, "move")
		_ = context_tick(&r.ctx, 1500)
		e := anim_entry_at(&r.ctx, idx)
		if id == "slow" {
			testing.expect(t, e != nil && e.val[.Hover] == 0.5, "half way after half its own time")
		} else {
			testing.expect(t, e == nil || e.val[.Hover] == 1, "settled at the theme speed")
		}
	}
}

@(test)
test_motion_option_without_time_keeps_the_theme_time :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	r.anims = make([]Anim_Entry, 4)
	r.ctx.anims = r.anims
	r.theme.motion.fast = {ease = .Out_Cubic, ms = 400}
	specimen :: proc(r: ^Rig) {
		_ = button(&r.ctx, "curve", {id = "curve", motion = {ease = .Linear}})
	}
	rig_frame(t, r, specimen)
	_ = context_tick(&r.ctx, 1000)
	rig_frame(t, r, specimen)
	idx := find_id(&r.ctx, "curve")
	x, y := center_of(r.ctx.nodes[idx].c_rect)
	_, err := dispatch(&r.ctx, Event(Pointer_Move{x = x, y = y}))
	testing.expect(t, err == nil, "move")
	_ = context_tick(&r.ctx, 1200)
	e := anim_entry_at(&r.ctx, idx)
	testing.expect(t, e != nil && e.val[.Hover] == 0.5, "its own curve over the theme's time")
}
