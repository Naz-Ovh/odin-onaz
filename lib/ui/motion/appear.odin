// The one-way transition of a panel that just opened: fade in and
// move into place. Pure math on the host's clock.
package motion

import "core:math"

Appear_Phase :: enum u8 {
	Fresh, // not recorded since it opened
	Running,
	Settled,
}

// Appear is the opening transition of one panel; zero is just opened.
Appear :: struct {
	start_ns: u64,
	phase:    Appear_Phase,
}

// Pose is how a panel is drawn: its opacity and its rows of offset.
Pose :: struct {
	opacity: u8,
	dy:      i32,
}

SETTLED_POSE :: Pose{opacity = 255}

// pose_of is the pose at eased position p of a panel starting distance
// device pixels below (negative: above) its place. p may overshoot 0..1.
pose_of :: proc "contextless" (p: f32, distance: i32) -> Pose {
	return {u8(clamp(p, 0, 1) * 255 + 0.5), i32(math.round((1 - p) * f32(distance)))}
}

// appear_step advances a to now_ns and returns the pose to draw. A
// now_ns of 0 (no animation) or an instant motion settles at once.
appear_step :: proc "contextless" (a: ^Appear, m: Motion, default_ms: i32, distance: i32, now_ns: u64) -> Pose {
	if now_ns == 0 || a.phase == .Settled {
		a.phase = .Settled
		return SETTLED_POSE
	}
	if a.phase == .Fresh {
		a.start_ns, a.phase = now_ns, .Running
	}
	duration := duration_ns(m, default_ms)
	elapsed := now_ns - min(now_ns, a.start_ns)
	if elapsed >= duration {
		a.phase = .Settled
		return SETTLED_POSE
	}
	return pose_of(progress(m, f32(f64(elapsed) / f64(duration))), distance)
}
