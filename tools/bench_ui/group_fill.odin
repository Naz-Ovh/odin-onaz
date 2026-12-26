// Group fill: canvas primitive scenes at 1080p and 4K.
package main

import "base:runtime"
import "core:time"
import "onaz:gfx/canvas"
import text_bridge "onaz:ui/text_bridge"
import ui "onaz:ui"

FILL_BOXES :: 200
FILL_BOX_COLS :: 20
FILL_BOX_ROWS :: 10
FILL_TEXT_COLS :: 4
SMALL_RECTS :: 2000
SMALL_W :: 61
SMALL_H :: 23
FILL_TEXT_ROWS :: TEXT_LINES / FILL_TEXT_COLS

Fill_Case_Kind :: enum {
	Opaque,
	Translucent,
	Small_Opaque,
	Small_Translucent,
	Rounded_Boxes,
	Text_Lines,
	Image_Copy,
	Image_Scaled,
	Shadow,
	Image_Scaled_Cached,
}

Fill_Def :: struct {
	kind: Fill_Case_Kind,
	slug: string,
}

FILL_DEFS := [?]Fill_Def{
	{kind = .Opaque, slug = "opaque"},
	{kind = .Translucent, slug = "translucent"},
	{kind = .Small_Opaque, slug = "small_opaque"},
	{kind = .Small_Translucent, slug = "small_translucent"},
	{kind = .Rounded_Boxes, slug = "rounded_boxes"},
	{kind = .Text_Lines, slug = "text_lines"},
	{kind = .Image_Copy, slug = "image_copy"},
	{kind = .Image_Scaled, slug = "image_scaled"},
	{kind = .Shadow, slug = "shadow"},
	{kind = .Image_Scaled_Cached, slug = "image_scaled_cached"},
}

Fill_Env :: struct {
	kind:          Fill_Case_Kind,
	w, h:          i32,
	surface:       canvas.Canvas,
	pixels:        []u32,
	src_full:      []u32,
	src_small:     []u32,
	small_w:       i32,
	small_h:       i32,
	scaled_cache:  canvas.Scaled_Image_Cache,
	iface:         ui.Text_Iface,
	style:         ui.Text_Style,
	line_rects:    [TEXT_LINES]canvas.Rect,
	line_baselines: [TEXT_LINES]i32,
	boxes:         [FILL_BOXES]canvas.Rect,
	box_colors:    [FILL_BOXES]canvas.Color,
	painted_area:  i64,
	fx:            ^Fixtures,
	alloc:         runtime.Allocator,
}

fill_source_pattern :: proc(pixels: []u32, w, h: i32) {
	for y in 0 ..< h {
		for x in 0 ..< w {
			r := u8((x * 3 + y * 5) & 0xff)
			g := u8((x * 7 + y * 11) & 0xff)
			b := u8((x * 13 + y * 17) & 0xff)
			pixels[int(y) * int(w) + int(x)] = 0xff000000 | (u32(r) << 16) | (u32(g) << 8) | u32(b)
		}
	}
}

fill_init_box_grid :: proc(env: ^Fill_Env, w, h: i32, with_colors: bool) -> (box_w, box_h: i32, ok: bool) {
	margin := i32(16)
	gap := i32(12)
	box_w = (w - 2 * margin - (FILL_BOX_COLS - 1) * gap) / FILL_BOX_COLS
	box_h = (h - 2 * margin - (FILL_BOX_ROWS - 1) * gap) / FILL_BOX_ROWS
	if box_w < 8 || box_h < 8 {
		return 0, 0, false
	}
	for r in 0 ..< FILL_BOX_ROWS {
		for c in 0 ..< FILL_BOX_COLS {
			i := r * FILL_BOX_COLS + c
			env.boxes[i] = canvas.Rect{
				x = margin + i32(c) * (box_w + gap),
				y = margin + i32(r) * (box_h + gap),
				w = box_w,
				h = box_h,
			}
			if with_colors {
				env.box_colors[i] = canvas.rgba(
					u8(40 + (i * 17) % 120),
					u8(70 + (i * 29) % 100),
					u8(110 + (i * 13) % 100),
					255,
				)
			}
		}
	}
	return box_w, box_h, true
}

@(require_results)
fill_env_setup :: proc(
	env: ^Fill_Env,
	kind: Fill_Case_Kind,
	w, h: i32,
	fx: ^Fixtures,
	bridge: ^text_bridge.Bridge,
	alloc: runtime.Allocator,
) -> bool {
	env^ = {}
	env.kind = kind
	env.w = w
	env.h = h
	env.fx = fx
	env.alloc = alloc
	env.pixels = make([]u32, int(w) * int(h), alloc)
	if env.pixels == nil {
		return false
	}
	env.surface = canvas.canvas_make(env.pixels, w, h, w)
	switch kind {
	case .Opaque, .Translucent:
		env.painted_area = i64(w) * i64(h)
	case .Small_Opaque, .Small_Translucent:
		env.painted_area = i64(SMALL_RECTS) * SMALL_W * SMALL_H
	case .Rounded_Boxes:
		box_w, box_h, ok := fill_init_box_grid(env, w, h, true)
		if !ok {
			return false
		}
		env.painted_area = i64(FILL_BOXES) * i64(box_w) * i64(box_h)
	case .Text_Lines:
		if bridge == nil {
			return false
		}
		env.iface = text_bridge.iface(bridge)
		env.style = ui.Text_Style{size_px = 13}
		_, _, line_h := env.iface.metrics(env.iface.ctx, env.style)
		if line_h <= 0 {
			line_h = 13
		}
		cell_w := w / FILL_TEXT_COLS
		cell_h := h / FILL_TEXT_ROWS
		max_w := cell_w - 16
		if max_w < 8 || cell_h < line_h {
			return false
		}
		for i in 0 ..< TEXT_LINES {
			line := fx.text_lines.items[i]
			tw, _, err := env.iface.measure(env.iface.ctx, line, env.style)
			if err != nil {
				return false
			}
			c := i % FILL_TEXT_COLS
			r := i / FILL_TEXT_COLS
			x := i32(c) * cell_w + 8
			baseline := i32(r) * cell_h + (cell_h + line_h) / 2
			wpx := min(tw, max_w)
			y := max(0, baseline - line_h + 2)
			env.line_rects[i] = canvas.Rect{x = x, y = y, w = wpx, h = line_h}
			env.line_baselines[i] = baseline
			env.painted_area += i64(wpx) * i64(line_h)
		}
	case .Image_Copy:
		env.src_full = make([]u32, int(w) * int(h), alloc)
		if env.src_full == nil {
			return false
		}
		fill_source_pattern(env.src_full, w, h)
		env.painted_area = i64(w) * i64(h)
	case .Image_Scaled:
		env.small_w = max(1, w / 4)
		env.small_h = max(1, h / 4)
		env.src_small = make([]u32, int(env.small_w) * int(env.small_h), alloc)
		if env.src_small == nil {
			return false
		}
		fill_source_pattern(env.src_small, env.small_w, env.small_h)
		env.painted_area = i64(w) * i64(h)
	case .Shadow:
		box_w, box_h, ok := fill_init_box_grid(env, w, h, false)
		if !ok {
			return false
		}
		pad := i64(12 * 2)
		env.painted_area = i64(FILL_BOXES) * (i64(box_w) + pad) * (i64(box_h) + pad)
	case .Image_Scaled_Cached:
		env.small_w = max(1, w / 4)
		env.small_h = max(1, h / 4)
		env.src_small = make([]u32, int(env.small_w) * int(env.small_h), alloc)
		if env.src_small == nil {
			return false
		}
		fill_source_pattern(env.src_small, env.small_w, env.small_h)
		max_bytes := max(canvas.SCALED_CACHE_DEFAULT_BYTES, int(w) * int(h) * size_of(u32))
		canvas.scaled_cache_init(&env.scaled_cache, max_bytes, alloc)
		env.painted_area = i64(w) * i64(h)
	}
	return env.painted_area > 0
}

fill_env_destroy :: proc(env: ^Fill_Env) {
	alloc := env.alloc
	canvas.scaled_cache_destroy(&env.scaled_cache)
	if env.src_small != nil { delete(env.src_small, alloc) }
	if env.src_full != nil { delete(env.src_full, alloc) }
	if env.pixels != nil { delete(env.pixels, alloc) }
	env^ = {}
}

// fill_small_rects draws button-sized rectangles at every pixel alignment.
fill_small_rects :: proc(c: ^canvas.Canvas, color: canvas.Color) {
	for i in 0 ..< i32(SMALL_RECTS) {
		x := (i * 67) % (c.width - SMALL_W)
		y := (i * 29) % (c.height - SMALL_H)
		canvas.fill_rect(c, {x, y, SMALL_W, SMALL_H}, color)
	}
}

@(require_results)
fill_draw :: proc(env: ^Fill_Env, frame: int) -> bool {
	c := &env.surface
	switch env.kind {
	case .Opaque:
		r := u8(20 + (frame * 7) % 180)
		canvas.fill_rect(c, {0, 0, env.w, env.h}, canvas.rgba(r, 80, 120, 255))
	case .Translucent:
		g := u8(60 + (frame * 5) % 120)
		canvas.fill_rect(c, {0, 0, env.w, env.h}, canvas.rgba(30, g, 170, 128))
	case .Small_Opaque:
		fill_small_rects(c, canvas.rgba(u8(20 + (frame * 7) % 180), 80, 120, 255))
	case .Small_Translucent:
		fill_small_rects(c, canvas.rgba(30, u8(60 + (frame * 5) % 120), 170, 128))
	case .Rounded_Boxes:
		border := canvas.rgba(225, 230, 238, 255)
		for r, i in env.boxes {
			canvas.fill_rounded_rect(c, r, 8, env.box_colors[i])
			canvas.stroke_rounded_rect(c, r, 8, 1, border)
		}
	case .Text_Lines:
		color := canvas.rgba(225, 230, 238, 255)
		for i in 0 ..< TEXT_LINES {
			_, err := env.iface.draw(
				env.iface.ctx, c,
				env.line_rects[i].x, env.line_baselines[i],
				env.fx.text_lines.items[i], env.style, color, env.line_rects[i].w,
			)
			if err != nil {
				return false
			}
		}
	case .Image_Copy:
		if env.src_full == nil { return false }
		canvas.blend_bitmap(c, 0, 0, env.src_full, env.w, env.h, env.w)
	case .Image_Scaled:
		if env.src_small == nil { return false }
		canvas.blit_scaled(
			c, {0, 0, env.w, env.h},
			env.src_small, env.small_w, env.small_h, env.small_w,
			{0, 0, env.small_w, env.small_h}, .Bilinear,
		)
	case .Shadow:
		shadow_color := canvas.rgba(0, 0, 0, 96)
		for r in env.boxes {
			canvas.fill_shadow(c, r, 8, 8, 0, 4, shadow_color)
		}
	case .Image_Scaled_Cached:
		if env.src_small == nil { return false }
		canvas.blit_scaled_cached(
			&env.scaled_cache, c, {0, 0, env.w, env.h},
			1, 1,
			env.src_small, env.small_w, env.small_h, env.small_w,
			{0, 0, env.small_w, env.small_h}, .Bilinear,
		)
	}
	return true
}

@(require_results)
run_fill_case :: proc(
	def: Fill_Def,
	sz: Screen_Size,
	frame_override: int,
	fx: ^Fixtures,
	bridge: ^text_bridge.Bridge,
) -> (Result, bool) {
	res := result_make("fill/%s/%s", def.slug, sz.tag)
	name := result_name(&res)
	frames := frames_for_case(name, frame_override)
	env: Fill_Env
	if !fill_env_setup(&env, def.kind, sz.w, sz.h, fx, bridge, context.allocator) {
		fail_case(name, "setup failed")
		return res, false
	}
	defer fill_env_destroy(&env)
	samples := make([]f64, frames, context.allocator)
	defer delete(samples)
	total := WARMUP_FRAMES + frames
	for f in 0 ..< total {
		t0 := time.tick_now()
		ok := fill_draw(&env, f)
		elapsed := time.duration_microseconds(time.tick_since(t0))
		if !ok {
			fail_case(name, "draw failed")
			return res, false
		}
		if f + 1 == WARMUP_FRAMES {
			if env.painted_area <= 0 || !surface_nonzero(env.pixels) {
				fail_case(name, "painted nothing")
				return res, false
			}
		}
		if f >= WARMUP_FRAMES {
			samples[f - WARMUP_FRAMES] = elapsed
		}
	}
	res.median_us, res.min_us, res.p99_us = finalize_timing(samples)
	res.painted_px = env.painted_area
	res.checksum = checksum_pixels(env.pixels)
	return res, true
}

@(require_results)
run_fill_cases :: proc(
	fx: ^Fixtures,
	bridge: ^text_bridge.Bridge,
	frame_override: int,
	filter: string,
	results: ^[dynamic]Result,
) -> bool {
	for def in FILL_DEFS {
		for sz in SCREEN_SIZES {
			if def.kind == .Shadow && sz.w != 1920 {
				continue
			}
			probe := result_make("fill/%s/%s", def.slug, sz.tag)
			name := result_name(&probe)
			if !contains_text(name, filter) {
				continue
			}
			res, ok := run_fill_case(def, sz, frame_override, fx, bridge)
			if !ok {
				return false
			}
			append(results, res)
		}
	}
	return true
}
