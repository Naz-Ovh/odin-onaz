// Group text area/measure cases: unchanged long text area frames
// with the ui measure and paragraph caches enabled.
package main

import "base:runtime"
import "core:time"
import "onaz:gfx/canvas"
import dl "onaz:gfx/display_list"
import ui "onaz:ui"
import theme "onaz:ui/theme"

TEXT_UI_NODES :: 32
TEXT_UI_DAMAGE :: 16
TEXT_UI_STRINGS :: 1024 * 1024
TEXT_AREA_W :: 4096
TEXT_AREA_H :: 256
TEXT_MEASURE_W :: 64
TEXT_MEASURE_H :: 32

Text_Measure_Ctx :: struct {
	base:   ui.Text_Iface,
	last_w: i32,
}

Text_Ui_Env :: struct {
	ctx:       ui.Context,
	theme:     theme.Theme,
	surface:   canvas.Canvas,
	pixels:    []u32,
	nodes:     []ui.Node,
	strings_a: []u8,
	strings_b: []u8,
	damage:    []canvas.Rect,
	dl:        dl.List,
	mcache:    []ui.Measure_Cache_Entry,
	pcache:    []ui.Para_Cache_Entry,
	mctx:      Text_Measure_Ctx,
	alloc:     runtime.Allocator,
	w, h:      i32,
}

text_measure_cb :: proc(ctx: rawptr, text: string, style: ui.Text_Style) -> (w, h: i32, err: ui.Error) {
	m := cast(^Text_Measure_Ctx)ctx
	w, h, err = m.base.measure(m.base.ctx, text, style)
	m.last_w = w
	return w, h, err
}

text_draw_noop_cb :: proc(ctx: rawptr, c: ^canvas.Canvas, x, baseline: i32, text: string, style: ui.Text_Style, color: canvas.Color, max_w: i32) -> (w: i32, err: ui.Error) {
	_ = ctx
	_ = c
	_ = x
	_ = baseline
	_ = text
	_ = style
	_ = color
	_ = max_w
	return 0, nil
}

text_metrics_cb :: proc(ctx: rawptr, style: ui.Text_Style) -> (ascent, descent, line_h: i32) {
	m := cast(^Text_Measure_Ctx)ctx
	return m.base.metrics(m.base.ctx, style)
}

text_ui_env_init :: proc(env: ^Text_Ui_Env, w, h: i32, iface: ui.Text_Iface, alloc: runtime.Allocator) -> bool {
	env^ = {}
	env.alloc = alloc
	env.w, env.h = w, h
	theme.init_dark(&env.theme)
	env.pixels = make([]u32, int(w) * int(h), alloc)
	env.nodes = make([]ui.Node, TEXT_UI_NODES, alloc)
	env.strings_a = make([]u8, TEXT_UI_STRINGS, alloc)
	env.strings_b = make([]u8, TEXT_UI_STRINGS, alloc)
	env.damage = make([]canvas.Rect, TEXT_UI_DAMAGE, alloc)
	env.mcache = make([]ui.Measure_Cache_Entry, ui.MEASURE_CACHE_MAX, alloc)
	env.pcache = make([]ui.Para_Cache_Entry, ui.PARA_CACHE_MAX, alloc)
	if env.pixels == nil || env.nodes == nil || env.strings_a == nil || env.strings_b == nil ||
	   env.damage == nil || env.mcache == nil || env.pcache == nil {
		text_ui_env_destroy(env)
		return false
	}
	env.surface = canvas.canvas_make(env.pixels, w, h, w)
	dl.init(&env.dl, alloc)
	cfg := ui.Config{
		nodes = env.nodes,
		strings_a = env.strings_a,
		strings_b = env.strings_b,
		damage = env.damage,
		display_list = &env.dl,
		theme = &env.theme,
		text = iface,
		measure_cache = env.mcache,
		para_cache = env.pcache,
	}
	if ui.context_init(&env.ctx, cfg) != nil {
		text_ui_env_destroy(env)
		return false
	}
	return true
}

text_ui_env_destroy :: proc(env: ^Text_Ui_Env) {
	alloc := env.alloc
	dl.destroy(&env.dl)
	if env.pcache != nil { delete(env.pcache, alloc) }
	if env.mcache != nil { delete(env.mcache, alloc) }
	if env.damage != nil { delete(env.damage, alloc) }
	if env.strings_b != nil { delete(env.strings_b, alloc) }
	if env.strings_a != nil { delete(env.strings_a, alloc) }
	if env.nodes != nil { delete(env.nodes, alloc) }
	if env.pixels != nil { delete(env.pixels, alloc) }
	env^ = {}
}

text_area_frame :: proc(env: ^Text_Ui_Env, text: string) -> ui.Error {
	if err := ui.frame_begin(&env.ctx, env.surface, env.w, env.h, 1000); err != nil {
		return err
	}
	if err := ui.column(&env.ctx, "root", {pad = 4, gap = 2, grow = 1}); err != nil {
		return err
	}
	_, _, terr := ui.text_area(&env.ctx, "ta", text, {rows = 4, wrap = true, align = .Stretch})
	if terr != nil {
		return terr
	}
	if err := ui.end(&env.ctx); err != nil {
		return err
	}
	committed, ferr := ui.frame_end(&env.ctx)
	if ferr != nil {
		return ferr
	}
	if !committed {
		return ui.Ui_Error.Frame_Order
	}
	return ack_frame(&env.ctx)
}

text_measure_frame :: proc(env: ^Text_Ui_Env, text: string) -> ui.Error {
	if err := ui.frame_begin(&env.ctx, env.surface, env.w, env.h, 1000); err != nil {
		return err
	}
	if err := ui.column(&env.ctx, "root", {pad = 0, gap = 0, grow = 1}); err != nil {
		return err
	}
	if err := ui.label(&env.ctx, "lbl", text); err != nil {
		return err
	}
	if err := ui.end(&env.ctx); err != nil {
		return err
	}
	committed, ferr := ui.frame_end(&env.ctx)
	if ferr != nil {
		return ferr
	}
	if !committed {
		return ui.Ui_Error.Frame_Order
	}
	return ack_frame(&env.ctx)
}

// make_area_text builds exact n bytes of 500-letter lines.
@(private, require_results)
make_area_text :: proc(n: int, alloc: runtime.Allocator) -> []u8 {
	buf := make([]u8, n, alloc)
	for i in 0 ..< n {
		if i % 501 == 500 {
			buf[i] = '\n'
		} else {
			buf[i] = 'a'
		}
	}
	return buf
}

// run_text_area_case times unchanged text-area frames for n bytes.
@(private, require_results)
run_text_area_case :: proc(tag: string, n, frame_override: int, iface: ui.Text_Iface) -> (Result, bool) {
	res := result_make("text/area/%s", tag)
	name := result_name(&res)
	frames := frame_override if frame_override > 0 else DEFAULT_FRAMES
	text_buf := make_area_text(n, context.allocator)
	defer delete(text_buf, context.allocator)
	text := string(text_buf)
	env: Text_Ui_Env
	if !text_ui_env_init(&env, TEXT_AREA_W, TEXT_AREA_H, iface, context.allocator) {
		fail_case(name, "env init failed")
		return res, false
	}
	defer text_ui_env_destroy(&env)
	samples := make([]f64, frames, context.allocator)
	defer delete(samples, context.allocator)
	total := 1 + WARMUP_FRAMES + frames
	for f in 0 ..< total {
		t0 := time.tick_now()
		ferr := text_area_frame(&env, text)
		elapsed := time.duration_microseconds(time.tick_since(t0))
		if ferr != nil {
			fail_case_err(name, "frame failed", ferr)
			return res, false
		}
		if f == WARMUP_FRAMES && !surface_nonzero(env.pixels) {
			fail_case(name, "painted nothing")
			return res, false
		}
		if f > WARMUP_FRAMES {
			samples[f - WARMUP_FRAMES - 1] = elapsed
		}
		free_all(context.temp_allocator)
	}
	res.median_us, res.min_us, res.p99_us = finalize_timing(samples)
	res.painted_px = i64(env.w) * i64(env.h)
	res.checksum = checksum_pixels(env.pixels)
	return res, true
}

// run_text_measure_case times unchanged measurement of one 500-byte string.
@(private, require_results)
run_text_measure_case :: proc(tag: string, n, frame_override: int, iface: ui.Text_Iface) -> (Result, bool) {
	res := result_make("text/measure/%s", tag)
	name := result_name(&res)
	frames := frame_override if frame_override > 0 else DEFAULT_FRAMES
	text_buf := make([]u8, n, context.allocator)
	for &b in text_buf {
		b = 'a'
	}
	defer delete(text_buf, context.allocator)
	text := string(text_buf)
	env: Text_Ui_Env
	wrapped := ui.Text_Iface{
		ctx = rawptr(&env.mctx),
		measure = text_measure_cb,
		draw = text_draw_noop_cb,
		metrics = text_metrics_cb,
	}
	if !text_ui_env_init(&env, TEXT_MEASURE_W, TEXT_MEASURE_H, wrapped, context.allocator) {
		fail_case(name, "env init failed")
		return res, false
	}
	env.mctx.base = iface
	defer text_ui_env_destroy(&env)
	samples := make([]f64, frames, context.allocator)
	defer delete(samples, context.allocator)
	total := 1 + WARMUP_FRAMES + frames
	for f in 0 ..< total {
		t0 := time.tick_now()
		ferr := text_measure_frame(&env, text)
		elapsed := time.duration_microseconds(time.tick_since(t0))
		if ferr != nil {
			fail_case_err(name, "frame failed", ferr)
			return res, false
		}
		if f > WARMUP_FRAMES {
			samples[f - WARMUP_FRAMES - 1] = elapsed
		}
		free_all(context.temp_allocator)
	}
	if env.mctx.last_w <= 0 {
		fail_case(name, "measured no width")
		return res, false
	}
	res.median_us, res.min_us, res.p99_us = finalize_timing(samples)
	res.painted_px = i64(env.mctx.last_w)
	res.checksum = (FNV_OFFSET ~ u64(u32(env.mctx.last_w))) * FNV_PRIME
	return res, true
}
