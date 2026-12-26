package app

import "core:testing"
import plat "onaz:platform"

@(private = "file")
count_external :: proc(r: ^Runner, token: u64) {
	(cast(^u64)r.cb.user)^ += token
}

@(test)
test_preferences_reach_open_and_new_windows :: proc(t: ^testing.T) {
	rig: Test_Rig
	testing.expect(t, rig_init(&rig, 64, 64), "rig")
	defer rig_destroy(&rig)
	append(&rig.r.windows, &rig.w)

	rig.r.preferences.value.reduced_motion = true
	apply_preferences(&rig.r)
	testing.expect(t, rig.w.ctx.reduced_motion, "open window follows")
	testing.expect(t, window_ui_config(&rig.r, &rig.w).reduced_motion, "new window starts with it")

	rig.r.preferences.value.reduced_motion = false
	apply_preferences(&rig.r)
	testing.expect(t, !rig.w.ctx.reduced_motion, "open window follows back")
}

@(test)
test_other_external_events_reach_the_app :: proc(t: ^testing.T) {
	seen: u64
	r: Runner
	r.cb.user = &seen
	r.cb.on_external = count_external
	handle_external(&r, plat.External_Ready{id = 3, token = 5})
	testing.expect_value(t, seen, u64(5))
}
