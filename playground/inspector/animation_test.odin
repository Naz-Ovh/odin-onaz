// U12 inspector wiring: with an animation pool bound (the live
// window path), hover reports a next-frame deadline and the
// frozen specimen clock settles it; without a pool (init, the
// snapshot path) everything stays settled and idle.
package inspector

import "core:testing"
import ui "onaz:ui"

@(test)
test_animation_wiring_with_pool :: proc(t: ^testing.T) {
	r := rig_make(t, "button")
	defer rig_free(r)
	anims := make([]ui.Anim_Entry, ANIM_POOL)
	defer delete(anims)
	iface := ui.Text_Iface{ctx = &r.fake, measure = fake_measure, draw = fake_draw, metrics = fake_metrics}
	testing.expect(t, init_with_caches(r.s, iface, "button", nil, nil, anims), "reinit with anim pool")
	r.s.tt_clock_set = true
	r.s.tt_now_ms = 1000
	pump(t, r)
	testing.expect(t, !tick_animation(r.s), "idle tick_animation reports no flight")
	_, idle := animation_next_frame_at(r.s)
	testing.expect(t, !idle, "idle animation_next_frame_at reports no wake")
	testing.expect_value(t, now_ms(r.s), u64(1000))
	cx, cy := center_of(r.s, "spec-btn")
	testing.expect(t, cx >= 0, "button specimen exists")
	send(t, r, ui.Event(ui.Pointer_Move{x = cx, y = cy}))
	at, active := animation_next_frame_at(r.s)
	testing.expect(t, active && at == 1000 + 16, "hover fade arms the next-frame deadline")
	testing.expect(t, tick_animation(r.s), "tick during fade reports flight")
	r.s.tt_now_ms = 5000
	testing.expect(t, !tick_animation(r.s), "tick after fade settles idle")
	_, active2 := animation_next_frame_at(r.s)
	testing.expect(t, !active2, "settled fade asks for no wake")
	_, nil_active := animation_next_frame_at(nil)
	testing.expect(t, !nil_active && !tick_animation(nil) && now_ms(nil) == 0, "nil state is idle")
}

@(test)
test_animation_wiring_without_pool_settled :: proc(t: ^testing.T) {
	r := rig_make(t, "button")
	defer rig_free(r)
	pump(t, r)
	r.s.tt_clock_set = true
	r.s.tt_now_ms = 1000
	cx, cy := center_of(r.s, "spec-btn")
	send(t, r, ui.Event(ui.Pointer_Move{x = cx, y = cy}))
	_, active := animation_next_frame_at(r.s)
	testing.expect(t, !active, "no pool: hover settles instantly, no wake")
	testing.expect(t, !tick_animation(r.s), "no pool: tick reports idle")
}