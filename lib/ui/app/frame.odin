// Draw-in-place frame lifecycle helper (reusable standalone or
// through Runner). Acquires the platform pool buffer when
// available, expands ui paint damage with per-slot stale rects
// (buffer age), falls back to a lazily allocated copy buffer on
// acquire failure, presents painted damage, acks ui, and cancels
// idle frames cleanly so the compositor never receives empty
// commits or deadlocked callbacks.
package app

import "base:runtime"
import "onaz:gfx/canvas"
import plat "onaz:platform"
import ui "onaz:ui"

// STALE_MAX bounds the stale-rect slice passed to window_acquire_draw.
STALE_MAX :: 32

// PRESENT_DAMAGE_MAX caps damage rects handed to window_present*.
PRESENT_DAMAGE_MAX :: 64

// Frame_Target owns per-window draw-in-place scratch and the
// lazily allocated copy-path fallback buffer (nil on the normal
// zero-copy path). Zero value is valid once allocator is set.
Frame_Target :: struct {
	allocator:  runtime.Allocator,
	stale_buf:  [STALE_MAX]plat.Rect,
	fb_pixels:  []u32,
	fb_w:       i32,
	fb_h:       i32,
	fb_fresh:   bool,
}

// Frame_Lease is an in-flight draw acquisition returned by
// frame_acquire and consumed by frame_present_and_ack or
// frame_abort.
Frame_Lease :: struct {
	surface:      canvas.Canvas,
	prev_surface: canvas.Canvas,
	has_prev:     bool,
	scale:        i32,
	use_draw:     bool,
	full_redraw:  bool,
	stale_n:      int,
}

// frame_target_init binds allocator to a zero Frame_Target.
frame_target_init :: proc(ft: ^Frame_Target, allocator: runtime.Allocator) {
	if ft == nil {
		return
	}
	ft^ = {}
	ft.allocator = allocator
}

// frame_target_destroy frees any fallback buffer.
frame_target_destroy :: proc(ft: ^Frame_Target) {
	if ft == nil {
		return
	}
	fallback_free(ft)
	ft^ = {}
}

// fallback_ensure (re)allocates the copy-path fallback buffer at
// physical size. Only called when window_acquire_draw fails.
@(require_results)
fallback_ensure :: proc(ft: ^Frame_Target, pw, ph: i32) -> bool {
	if ft == nil || pw <= 0 || ph <= 0 {
		return false
	}
	if ft.fb_pixels != nil && ft.fb_w == pw && ft.fb_h == ph {
		return true
	}
	count := i64(pw) * i64(ph)
	if count <= 0 || count > 268_435_455 {
		return false
	}
	fresh := make([]u32, int(count), ft.allocator)
	if fresh == nil {
		return false
	}
	if ft.fb_pixels != nil {
		delete(ft.fb_pixels, ft.allocator)
	}
	ft.fb_pixels = fresh
	ft.fb_w = pw
	ft.fb_h = ph
	ft.fb_fresh = true
	return true
}

// fallback_free drops the copy-path buffer once draw-in-place succeeds.
fallback_free :: proc(ft: ^Frame_Target) {
	if ft == nil {
		return
	}
	if ft.fb_pixels != nil && ft.allocator.procedure != nil {
		delete(ft.fb_pixels, ft.allocator)
	}
	ft.fb_pixels = nil
	ft.fb_w = 0
	ft.fb_h = 0
	ft.fb_fresh = true
}

// add_stale_damage unions acquired buffer-age stale rects into
// ctx.damage (after ui.frame_begin, before ui.frame_end).
@(require_results)
add_stale_damage :: proc(ctx: ^ui.Context, stale: []plat.Rect) -> bool {
	if ctx == nil {
		return false
	}
	for r in stale {
		if err := canvas.damage_add(&ctx.damage, canvas.Rect{x = r.x, y = r.y, w = r.w, h = r.h}); err != .None {
			return ui.context_damage_all(ctx) == nil
		}
	}
	return true
}

// copy_present_damage copies ui's painted damage rects into
// platform rect storage. Nil means present the whole surface.
@(require_results)
copy_present_damage :: proc(ctx: ^ui.Context, out: []plat.Rect) -> []plat.Rect {
	if ctx == nil {
		return nil
	}
	dmg := ui.context_damage_rects(ctx)
	if len(dmg) == 0 || len(dmg) > len(out) {
		return nil
	}
	for r, i in dmg {
		out[i] = plat.Rect{x = r.x, y = r.y, w = r.w, h = r.h}
	}
	return out[:len(dmg)]
}

// frame_acquire obtains this frame's target surface: a direct
// platform pool slot when draw-in-place succeeds, else the lazy
// fallback pixel buffer.
@(require_results)
frame_acquire :: proc(ft: ^Frame_Target, p: ^plat.Platform, handle: plat.Window_Handle, phys_w, phys_h, scale_permille: i32) -> (lease: Frame_Lease, ok: bool) {
	if ft == nil || p == nil || handle == 0 || phys_w <= 0 || phys_h <= 0 {
		return {}, false
	}
	draw, aerr := plat.window_acquire_draw(p, handle, {stale = ft.stale_buf[:]})
	if aerr == nil && len(draw.pixels) > 0 && draw.width > 0 && draw.height > 0 && draw.stride >= draw.width {
		sc := draw.scale_permille if draw.scale_permille > 0 else scale_permille
		has_prev := len(draw.prev_pixels) > 0 && draw.prev_stride >= draw.width
		prev_surf: canvas.Canvas
		if has_prev {
			prev_surf = canvas.canvas_make(draw.prev_pixels, draw.width, draw.height, draw.prev_stride)
		}
		return Frame_Lease{
			surface = canvas.canvas_make(draw.pixels, draw.width, draw.height, draw.stride),
			prev_surface = prev_surf,
			has_prev = has_prev,
			scale = sc,
			use_draw = true,
			full_redraw = draw.full_redraw,
			stale_n = len(draw.stale),
		}, true
	}
	if !fallback_ensure(ft, phys_w, phys_h) {
		return {}, false
	}
	return Frame_Lease{
		surface = canvas.canvas_make(ft.fb_pixels, phys_w, phys_h, phys_w),
		scale = scale_permille,
		use_draw = false,
		full_redraw = ft.fb_fresh,
		stale_n = 0,
	}, true
}

// frame_prepare_damage expands ui paint damage after frame_begin
// with the lease's buffer-age stale rects (or full redraw).
@(require_results)
frame_prepare_damage :: proc(ft: ^Frame_Target, ctx: ^ui.Context, lease: Frame_Lease) -> bool {
	if ft == nil || ctx == nil {
		return false
	}
	ui.context_set_prev_surface(ctx, lease.prev_surface, lease.has_prev)
	if lease.full_redraw {
		return ui.context_damage_all(ctx) == nil
	}
	if lease.use_draw && lease.stale_n > 0 {
		for r in ft.stale_buf[:lease.stale_n] {
			if err := ui.context_add_stale_rect(ctx, canvas.Rect{x = r.x, y = r.y, w = r.w, h = r.h}); err != nil {
				return ui.context_damage_all(ctx) == nil
			}
		}
	}
	return true
}

// frame_abort releases an acquired draw slot without presenting
// (call on frame_begin/frame_end/damage failure).
frame_abort :: proc(p: ^plat.Platform, handle: plat.Window_Handle, lease: Frame_Lease) {
	if lease.use_draw && p != nil && handle != 0 {
		_ = plat.window_cancel_draw(p, handle)
	}
}

// frame_present_and_ack finishes a committed frame: presents
// painted damage and acks ui when ui painted anything, or cancels
// the acquired buffer unpresented when the frame was idle.
@(require_results)
frame_present_and_ack :: proc(ft: ^Frame_Target, p: ^plat.Platform, handle: plat.Window_Handle, ctx: ^ui.Context, lease: Frame_Lease) -> (presented: bool, ok: bool) {
	if ft == nil || p == nil || handle == 0 || ctx == nil {
		return false, false
	}
	if !ui.context_needs_ack(ctx) {
		if lease.use_draw {
			_ = plat.window_cancel_draw(p, handle)
		}
		return false, true
	}
	rects: [PRESENT_DAMAGE_MAX]plat.Rect
	dmg := copy_present_damage(ctx, rects[:])
	if lease.use_draw {
		presented = plat.window_present_draw(p, handle, dmg) == nil
	} else {
		buf := plat.Pixel_Buffer{pixels = ft.fb_pixels, width = ft.fb_w, height = ft.fb_h, stride = ft.fb_w}
		presented = plat.window_present(p, handle, buf, dmg) == nil
	}
	if aerr := ui.context_present_ack(ctx, presented); aerr != nil {
		if lease.use_draw && !presented {
			_ = plat.window_cancel_draw(p, handle)
		}
		return presented, false
	}
	if !presented {
		if lease.use_draw {
			_ = plat.window_cancel_draw(p, handle)
		}
		return false, false
	}
	if lease.use_draw {
		fallback_free(ft)
	} else {
		ft.fb_fresh = false
	}
	return true, true
}
