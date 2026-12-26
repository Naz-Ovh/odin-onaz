// Surface damage and presentation: what must be repainted, and what
// the host has shown.
package ui

import "onaz:gfx/canvas"
import dl "onaz:gfx/display_list"

// add_damage clips and accumulates one rect in committed damage.
add_damage :: proc(ctx: ^Context, r: canvas.Rect) {
	if !dmg_ready(ctx) {
		return
	}
	derr := canvas.damage_add(&ctx.damage, r)
	if derr != .None {
		latch(ctx, Ui_Error.Bad_Input)
	}
}

dmg_ready :: proc(ctx: ^Context) -> bool {
	return ctx.dmg_w > 0 && ctx.dmg_h > 0
}

// context_set_overlay_recorder registers a callback recorded after base UI nodes.
context_set_overlay_recorder :: proc(ctx: ^Context, fn: Overlay_Record_Fn, user: rawptr) {
	if ctx == nil || !ctx.initialized {
		return
	}
	ctx.overlay_record = fn
	ctx.overlay_user = user
}

// context_set_prev_surface binds the last-presented canvas for scroll blits.
context_set_prev_surface :: proc(ctx: ^Context, prev: canvas.Canvas, valid: bool) {
	if ctx == nil || !ctx.initialized {
		return
	}
	if valid {
		ctx.prev_pixels = prev.pixels
		ctx.prev_width = prev.width
		ctx.prev_height = prev.height
		ctx.prev_stride = prev.stride
		ctx.has_prev_surface = true
	} else {
		ctx.prev_pixels = nil
		ctx.prev_width = 0
		ctx.prev_height = 0
		ctx.prev_stride = 0
		ctx.has_prev_surface = false
	}
}

// context_add_stale_rect records one buffer-age stale rect and unions it into damage.
@(require_results)
context_add_stale_rect :: proc(ctx: ^Context, r: canvas.Rect) -> Error {
	if ctx == nil || !ctx.initialized {
		return Ui_Error.Bad_Config
	}
	if ctx.stale_count < len(ctx.stale_rects) {
		ctx.stale_rects[ctx.stale_count] = r
		ctx.stale_count += 1
	} else {
		ctx.stale_overflow = true
	}
	if err := canvas.damage_add(&ctx.damage, r); err != .None {
		ctx.stale_overflow = true
		return Ui_Error.Bad_Input
	}
	return nil
}

// context_damage_all marks the whole surface dirty. A host that
// switches to a fresh/cleared backing buffer must call this (or
// present into a buffer that still holds the previous frame):
// incremental paint only repaints damage rects.
@(require_results)
context_damage_all :: proc(ctx: ^Context) -> Error {
	if ctx == nil || !ctx.initialized {
		return Ui_Error.Bad_Config
	}
	if !dmg_ready(ctx) {
		return Ui_Error.Bad_Input
	}
	ctx.dl_force_full = true
	ctx.ui_dirty = true
	add_damage(ctx, {0, 0, ctx.dmg_w, ctx.dmg_h})
	if ctx.latched != nil {
		e := ctx.latched
		ctx.latched = nil
		return e
	}
	return nil
}

// context_damage_rects returns the live painted damage rects
// (clipped, pairwise disjoint) awaiting ack, or nil when the
// context is uninitialised. The slice is valid until the next
// context_present_ack, dispatch or frame_begin; hosts use it to
// present only the repainted regions.
context_damage_rects :: proc(ctx: ^Context) -> []canvas.Rect {
	if ctx == nil || !ctx.initialized {
		return nil
	}
	return canvas.damage_rects(&ctx.damage)
}

// context_theme_changed damages the whole surface after the host
// mutated its Theme (light/dark/accent) and repaints with new tokens.
@(require_results)
context_theme_changed :: proc(ctx: ^Context) -> Error {
	if ctx == nil || !ctx.initialized {
		return Ui_Error.Bad_Config
	}
	ctx.theme_gen += 1
	if ctx.theme_gen == 0 {
		ctx.theme_gen = 1
	}
	return context_damage_all(ctx)
}

// context_needs_ack reports whether a painted frame awaits ack.
context_needs_ack :: proc(ctx: ^Context) -> bool {
	return ctx != nil && ctx.initialized && ctx.needs_ack
}

// context_present_ack settles a painted frame. presented=true clears
// the painted snapshot except paint-failed rects; false retains ALL
// unpresented damage. Must be called before the next dispatch or
// frame_begin after a painted frame_end (see ui-core.md section 9).
@(require_results)
context_present_ack :: proc(ctx: ^Context, presented: bool) -> Error {
	if ctx == nil || !ctx.initialized {
		return Ui_Error.Bad_Config
	}
	if !ctx.needs_ack {
		return Ui_Error.Frame_Order
	}
	ctx.needs_ack = false
	if !presented {
		ctx.dl_force_full = true
		ctx.dl_paint_ok = false
		ctx.failed_n = 0
		ctx.failed_over = false
		return nil
	}
	// No dispatch/build ran since paint (ack gate), so the current
	// damage set is exactly the painted snapshot.
	if ctx.dl != nil {
		if ctx.dl_paint_ok {
			dl.commit(ctx.dl)
		} else {
			ctx.dl_force_full = true
		}
	}
	dl_ok := ctx.dl_paint_ok
	ctx.dl_paint_ok = false
	failed_n, failed_over := ctx.failed_n, ctx.failed_over
	reset_err := canvas.damage_reset(&ctx.damage)
	if reset_err != .None {
		return Ui_Error.Bad_Input
	}
	if !dl_ok || failed_over {
		ctx.dl_force_full = true
		add_damage(ctx, {0, 0, ctx.dmg_w, ctx.dmg_h})
	} else {
		for i in 0..<failed_n {
			add_damage(ctx, ctx.failed[i])
		}
	}
	ctx.failed_n = 0
	ctx.failed_over = false
	if ctx.latched != nil {
		e := ctx.latched
		ctx.latched = nil
		return e
	}
	return nil
}
