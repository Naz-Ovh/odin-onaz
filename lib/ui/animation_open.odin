// Panels that open on top of the UI: the clock they animate on and the
// start of a combo list's fade. panel_begin draws them.
package ui

import "base:intrinsics"

// motion_clock is the animation clock in ns, or 0 when animations are off.
motion_clock :: proc(ctx: ^Context) -> u64 {
	return ctx.anim_now_ns if anim_smooths(ctx) else 0
}

// combo_show opens a combo list from input, so that it fades in.
combo_show :: proc(ctx: ^Context, n: ^Node) {
	if !n.c_value {
		anim_hold(ctx, i32(intrinsics.ptr_sub(n, &ctx.nodes[0])))
		n.c_value = true
	}
}
