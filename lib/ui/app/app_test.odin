// Offscreen unit tests for onaz:ui/app (clock/deadlines, pure event
// translations, Frame_Target stale-damage + fallback lifecycle,
// and Runner init/idle-wait without a compositor).
package app

import "core:mem"
import "core:testing"
import "onaz:gfx/canvas"
import dl "onaz:gfx/display_list"
import plat "onaz:platform"
import ui "onaz:ui"
import theme "onaz:ui/theme"

@(test)
test_clock_deadlines_and_idle_wait :: proc(t: ^testing.T) {
	testing.expect_value(t, wake_delay_ms(100, 100), i32(0))
	testing.expect_value(t, wake_delay_ms(90, 100), i32(0))
	testing.expect_value(t, wake_delay_ms(250, 100), i32(150))
	testing.expect_value(t, wake_delay_ms(100 + u64(max(i32)) + 99, 100), max(i32))
	// No armed animations or caller deadline -> -1 (block forever).
	testing.expect_value(t, next_wait_ms(nil), i32(-1))
	// Nanosecond ceil delay avoids early wake spinning.
	testing.expect_value(t, wake_delay_ms_ns(1_000_001, 1_000_000), i32(1))
	testing.expect_value(t, wake_delay_ms_ns(1_000_000, 1_000_000), i32(0))
	testing.expect_value(t, wake_delay_ms_ns(900_000, 1_000_000), i32(0))
	testing.expect_value(t, wake_delay_ms_ns(1_000_000 + u64(max(i32)) * 1_000_000 + 5_000_000, 1_000_000), max(i32))
	future := now_ms() + 120
	wait := next_wait_ms(nil, future, true)
	testing.expect(t, wait >= 0 && wait <= 125, "extra deadline bounds wait")
}

@(test)
test_event_and_cursor_translations :: proc(t: ^testing.T) {
	// Pointer button stamps caller monotonic clock, never raw OS e.time_ms.
	ev, ok := translate_event(plat.Event(plat.Pointer_Button{
		window = 1, button = .Left, pressed = true, x = 10, y = 20, serial = 9, time_ms = 999_999,
	}), 4242)
	testing.expect(t, ok, "left press translates")
	pd, is_pd := ev.(ui.Pointer_Down)
	testing.expect(t, is_pd && pd.button == 1 && pd.x == 10 && pd.y == 20 && pd.time_ms == 4242, "pointer down uses host stamp")

	// Extra mouse buttons and bare modifiers drop cleanly.
	_, back_ok := translate_event(plat.Event(plat.Pointer_Button{button = .Back, pressed = true}), 1)
	testing.expect(t, !back_ok, "back button drops")
	_, mod_ok := translate_event(plat.Event(plat.Key{code = .Shift, pressed = true}), 1)
	testing.expect(t, !mod_ok, "bare shift drops")

	// Key + mods map accurately.
	kev, kok := translate_event(plat.Event(plat.Key{code = .A, pressed = true, mods = {.Ctrl, .Shift}}), 1)
	testing.expect(t, kok, "ctrl+shift+a translates")
	uk, is_k := kev.(ui.Key)
	testing.expect(t, is_k && uk.code == .A && uk.ctrl && uk.shift && !uk.alt && (.Ctrl in uk.mods), "key fields match")

	// Cursor kinds map 1:1.
	testing.expect_value(t, translate_cursor(.Default), plat.Cursor_Kind.Default)
	testing.expect_value(t, translate_cursor(.Pointer), plat.Cursor_Kind.Pointer)
	testing.expect_value(t, translate_cursor(.Text), plat.Cursor_Kind.Text)
	testing.expect_value(t, translate_cursor(.Col_Resize), plat.Cursor_Kind.Col_Resize)
	testing.expect_value(t, translate_cursor(.Row_Resize), plat.Cursor_Kind.Row_Resize)
	testing.expect_value(t, translate_held({.Left, .Right}), i32(5))

	// Pointer enter/move/wheel, text input, and focus events translate cleanly.
	eev, eok := translate_event(plat.Event(plat.Pointer_Enter{window = 1, x = 5, y = 6}), 1)
	em, is_em := eev.(ui.Pointer_Move)
	testing.expect(t, eok && is_em && em.x == 5 && em.y == 6 && em.buttons == 0, "pointer enter -> move")

	mev, mok := translate_event(plat.Event(plat.Pointer_Move{window = 1, x = 7, y = 8, buttons = {.Left}}), 1)
	mm, is_mm := mev.(ui.Pointer_Move)
	testing.expect(t, mok && is_mm && mm.x == 7 && mm.y == 8 && mm.buttons == 1, "pointer move")

	wev, wok := translate_event(plat.Event(plat.Pointer_Wheel{
		window = 1, x = 3, y = 4, dx = -1, dy = 48, dx_120 = -15, dy_120 = 30, precise = true, mods = {.Shift},
	}), 1)
	ww, is_ww := wev.(ui.Pointer_Wheel)
	testing.expect(t, wok && is_ww && ww.dx == -1 && ww.dy == 48 && ww.dx_120 == -15 && ww.dy_120 == 30 && ww.precise && (.Shift in ww.mods), "pointer wheel")

	tev, tok := translate_event(plat.Event(plat.Text_Input{window = 1, text = "hi"}), 1)
	tt, is_tt := tev.(ui.Text_Input)
	testing.expect(t, tok && is_tt && string(tt.bytes) == "hi", "text input")

	fev, fok := translate_event(plat.Event(plat.Focus_Changed{window = 1, gained = false}), 1)
	ff, is_ff := fev.(ui.Window_Focus)
	testing.expect(t, fok && is_ff && !ff.gained, "focus changed")

	// Non-UI platform events return false so callers handle them explicitly.
	_, frame_ok := translate_event(plat.Event(plat.Frame{window = 1}), 1)
	testing.expect(t, !frame_ok, "Frame is not a ui.Event")
}

@(private)
stub_measure :: proc(_: rawptr, text: string, style: ui.Text_Style) -> (i32, i32, ui.Error) {
	return i32(len(text)) * 7, style.size_px, nil
}

@(private)
stub_draw :: proc(_: rawptr, _: ^canvas.Canvas, _: i32, _: i32, text: string, _: ui.Text_Style, _: canvas.Color, max_w: i32) -> (i32, ui.Error) {
	return min(i32(len(text)) * 7, max_w), nil
}

@(private)
stub_metrics :: proc(_: rawptr, style: ui.Text_Style) -> (i32, i32, i32) {
	return style.size_px * 4 / 5, style.size_px / 5, style.size_px * 6 / 5
}

@(private)
stub_text :: proc() -> ui.Text_Iface {
	return ui.Text_Iface{measure = stub_measure, draw = stub_draw, metrics = stub_metrics}
}

@(test)
test_anim_wake_needed_idle_and_active :: proc(t: ^testing.T) {
	nodes := make([]ui.Node, 32)
	defer delete(nodes)
	sa := make([]u8, 1024)
	defer delete(sa)
	sb := make([]u8, 1024)
	defer delete(sb)
	dmg := make([]canvas.Rect, 16)
	defer delete(dmg)
	anims := make([]ui.Anim_Entry, 16)
	defer delete(anims)
	th: theme.Theme
	theme.init(&th)
	pixels := make([]u32, 100 * 60)
	defer delete(pixels)
	ctx: ui.Context
	dlist: dl.List
	dl.init(&dlist)
	defer dl.destroy(&dlist)
	testing.expect(t, ui.context_init(&ctx, {
		nodes = nodes, strings_a = sa, strings_b = sb, damage = dmg, display_list = &dlist, anims = anims, theme = &th, text = stub_text(),
	}) == nil, "ctx init")
	surface := canvas.canvas_make(pixels, 100, 60, 100)

	// Settled frame -> anim_wake_needed is false, next_wait_ms is -1.
	_ = ui.context_tick(&ctx, 1000)
	testing.expect(t, ui.frame_begin(&ctx, surface, 100, 60, 1000) == nil, "frame_begin")
	_ = ui.column(&ctx, "root", {})
	_, _ = ui.button(&ctx, "b", "Go")
	_ = ui.end(&ctx)
	committed, _ := ui.frame_end(&ctx)
	testing.expect(t, committed, "frame_end")
	_ = ui.context_present_ack(&ctx, true)
	testing.expect(t, !anim_wake_needed(&ctx, 1000), "idle needs no wake")
	ctxs := [1]^ui.Context{&ctx}
	testing.expect_value(t, next_wait_ms(ctxs[:]), i32(-1))

	// Hover button to start fade animation -> anim_wake_needed is true.
	_, _ = ui.dispatch(&ctx, ui.Pointer_Move{x = 20, y = 12})
	_ = ui.context_tick(&ctx, 1000)
	testing.expect(t, ui.frame_begin(&ctx, surface, 100, 60, 1000) == nil, "hover frame_begin")
	_ = ui.column(&ctx, "root", {})
	_, _ = ui.button(&ctx, "b", "Go")
	_ = ui.end(&ctx)
	committed, _ = ui.frame_end(&ctx)
	testing.expect(t, committed, "hover frame_end")
	_ = ui.context_present_ack(&ctx, true)
	testing.expect(t, anim_wake_needed(&ctx, 1000), "active hover needs wake")
	wait := next_wait_ms(ctxs[:])
	testing.expect(t, wait >= 0 && wait <= 16, "active anim bounds wait")
}

@(test)
test_frame_target_fallback_and_stale_damage :: proc(t: ^testing.T) {
	ft: Frame_Target
	frame_target_init(&ft, context.allocator)
	defer frame_target_destroy(&ft)

	testing.expect(t, ft.fb_pixels == nil, "no fallback buffer allocated upfront")
	testing.expect(t, fallback_ensure(&ft, 64, 48), "lazy fallback alloc")
	testing.expect(t, len(ft.fb_pixels) == 64 * 48 && ft.fb_fresh, "fallback sized and marked fresh")
	first := rawptr(&ft.fb_pixels[0])
	ft.fb_fresh = false
	testing.expect(t, fallback_ensure(&ft, 64, 48), "same-size reuse")
	testing.expect(t, rawptr(&ft.fb_pixels[0]) == first && !ft.fb_fresh, "reuses existing buffer")
	testing.expect(t, fallback_ensure(&ft, 32, 32) && ft.fb_fresh, "resize reallocates")
	fallback_free(&ft)
	testing.expect(t, ft.fb_pixels == nil, "fallback_free releases memory")

	// Stale damage union expands ui context damage.
	nodes := make([]ui.Node, 32)
	defer delete(nodes)
	sa := make([]u8, 1024)
	defer delete(sa)
	sb := make([]u8, 1024)
	defer delete(sb)
	dmg := make([]canvas.Rect, 16)
	defer delete(dmg)
	th: theme.Theme
	theme.init(&th)
	pixels := make([]u32, 100 * 80)
	defer delete(pixels)
	ctx: ui.Context
	dlist: dl.List
	dl.init(&dlist)
	defer dl.destroy(&dlist)
	testing.expect(t, ui.context_init(&ctx, {nodes = nodes, strings_a = sa, strings_b = sb, damage = dmg, display_list = &dlist, theme = &th, text = stub_text()}) == nil, "ctx init")
	surface := canvas.canvas_make(pixels, 100, 80, 100)
	// Frame 1 settles the surface.
	testing.expect(t, ui.frame_begin(&ctx, surface, 100, 80, 1000) == nil, "frame 1 begin")
	_ = ui.column(&ctx, "root", {})
	_ = ui.end(&ctx)
	committed, ferr := ui.frame_end(&ctx)
	testing.expect(t, committed && ferr == nil, "frame 1 commits")
	if ui.context_needs_ack(&ctx) {
		testing.expect(t, ui.context_present_ack(&ctx, true) == nil, "frame 1 ack")
	}

	// Frame 2: unchanged tree + stale damage -> present damage carries stale rect.
	testing.expect(t, ui.frame_begin(&ctx, surface, 100, 80, 1000) == nil, "frame 2 begin")
	stale := [1]plat.Rect{{x = 10, y = 12, w = 20, h = 15}}
	testing.expect(t, add_stale_damage(&ctx, stale[:]), "stale damage added")
	_ = ui.column(&ctx, "root", {})
	_ = ui.end(&ctx)
	committed, ferr = ui.frame_end(&ctx)
	testing.expect(t, committed && ferr == nil, "frame 2 commits")
	out: [8]plat.Rect
	got := copy_present_damage(&ctx, out[:])
	testing.expect(t, len(got) == 1 && got[0] == stale[0], "stale rect carried to present damage")
	if ui.context_needs_ack(&ctx) {
		testing.expect(t, ui.context_present_ack(&ctx, true) == nil, "frame 2 ack")
	}
}

@(test)
test_runner_init_idle_and_destroy :: proc(t: ^testing.T) {
	th: theme.Theme
	theme.init(&th)
	r: Runner
	testing.expect(t, runner_init(&r, {theme = &th}, context.allocator), "runner_init")
	defer runner_destroy(&r)
	testing.expect_value(t, runner_next_wait_ms(&r), i32(-1))
	testing.expect(t, find_window(&r, 123) == nil, "unknown handle nil")
}

@(test)
test_runner_multi_window_idle_and_extra_deadline :: proc(t: ^testing.T) {
	th: theme.Theme
	theme.init(&th)
	r: Runner
	testing.expect(t, runner_init(&r, {theme = &th}, context.allocator), "runner_init")
	defer runner_destroy(&r)
	testing.expect_value(t, runner_next_wait_ms(&r), i32(-1))
	future := now_ms() + 120
	wait := runner_next_wait_ms(&r, future, true)
	testing.expect(t, wait >= 0 && wait <= 125, "extra deadline bounds runner wait")

	// Synthetic idle contexts exercise the multi-window scan without a compositor.
	nodes := make([]ui.Node, 16)
	defer delete(nodes)
	sa := make([]u8, 1024)
	defer delete(sa)
	sb := make([]u8, 1024)
	defer delete(sb)
	dmg := make([]canvas.Rect, 8)
	defer delete(dmg)
	anims := make([]ui.Anim_Entry, 8)
	defer delete(anims)
	w1, w2: Window
	dl.init(&w1.dl)
	defer dl.destroy(&w1.dl)
	dl.init(&w2.dl)
	defer dl.destroy(&w2.dl)
	testing.expect(t, ui.context_init(&w1.ctx, {nodes = nodes, strings_a = sa, strings_b = sb, damage = dmg, display_list = &w1.dl, anims = anims, theme = &th, text = stub_text()}) == nil, "ctx1")
	nodes2 := make([]ui.Node, 16)
	defer delete(nodes2)
	sa2 := make([]u8, 1024)
	defer delete(sa2)
	sb2 := make([]u8, 1024)
	defer delete(sb2)
	dmg2 := make([]canvas.Rect, 8)
	defer delete(dmg2)
	anims2 := make([]ui.Anim_Entry, 8)
	defer delete(anims2)
	testing.expect(t, ui.context_init(&w2.ctx, {nodes = nodes2, strings_a = sa2, strings_b = sb2, damage = dmg2, display_list = &w2.dl, anims = anims2, theme = &th, text = stub_text()}) == nil, "ctx2")
	_ = ui.context_tick(&w1.ctx, 1000)
	_ = ui.context_tick(&w2.ctx, 1000)
	append(&r.windows, &w1)
	append(&r.windows, &w2)
	defer clear(&r.windows)

	// Zero-allocation idle guard: repeated idle waits must not allocate.
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	old_allocator := context.allocator
	context.allocator = mem.tracking_allocator(&track)
	defer context.allocator = old_allocator
	alloc_before := track.total_allocation_count
	free_before := track.total_free_count
	for _ in 0 ..< 64 {
		testing.expect_value(t, runner_next_wait_ms(&r), i32(-1))
		extra_wait := runner_next_wait_ms(&r, future, true)
		testing.expect(t, extra_wait >= 0 && extra_wait <= 125, "extra deadline bounds wait")
	}
	testing.expect_value(t, track.total_allocation_count, alloc_before)
	testing.expect_value(t, track.total_free_count, free_before)
	testing.expect_value(t, track.current_memory_allocated, i64(0))
}
