package motion

import "core:testing"

@(test)
test_appear_runs_from_the_first_step_to_the_end :: proc(t: ^testing.T) {
	a: Appear
	m := Motion{ease = .Linear, ms = 100}
	testing.expect_value(t, appear_step(&a, m, MID_MS, -4, 1_000), Pose{0, -4})
	testing.expect_value(t, a.phase, Appear_Phase.Running)
	testing.expect_value(t, appear_step(&a, m, MID_MS, -4, 50_001_000), Pose{128, -2})
	// A clock that runs back shows the first frame again.
	testing.expect_value(t, appear_step(&a, m, MID_MS, -4, 500), Pose{0, -4})
	testing.expect_value(t, appear_step(&a, m, MID_MS, -4, 100_001_000), SETTLED_POSE)
	testing.expect_value(t, a.phase, Appear_Phase.Settled)
	testing.expect_value(t, appear_step(&a, m, MID_MS, -4, 1_000), SETTLED_POSE)
}

@(test)
test_appear_without_animation_is_settled :: proc(t: ^testing.T) {
	a, b: Appear
	testing.expect_value(t, appear_step(&a, {}, MID_MS, 10, 0), SETTLED_POSE)
	testing.expect_value(t, appear_step(&a, {}, MID_MS, 10, 1), SETTLED_POSE)
	testing.expect_value(t, appear_step(&b, {ms = -1}, MID_MS, 10, 1), SETTLED_POSE)
}

@(test)
test_pose_limits_opacity_and_keeps_overshoot_motion :: proc(t: ^testing.T) {
	testing.expect_value(t, pose_of(1.5, 10), Pose{255, -5})
	testing.expect_value(t, pose_of(-0.5, 10), Pose{0, 15})
	testing.expect_value(t, pose_of(1, -4), SETTLED_POSE)
}
