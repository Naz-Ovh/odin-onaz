// Pure onaz:gfx/canvas artwork, step indicators, animated progress bar,
// and custom-titlebar window chrome stamps for onaz:pack/setup_ui.
package pack_setup_ui

import "core:math"
import "onaz:gfx/canvas"
import ui "onaz:ui"
import theme "onaz:ui/theme"

@(private = "file")
Step_Visual :: enum u8 {
	Pending,
	Active,
	Done,
	Skipped,
	Error,
}

// find_node_rect returns the committed device-pixel rect of widget id.
@(require_results)
find_node_rect :: proc(ctx: ^ui.Context, id: string) -> (canvas.Rect, bool) {
	if ctx == nil {
		return {}, false
	}
	for i in 0 ..< len(ctx.nodes) {
		n := &ctx.nodes[i]
		if n.used && !n.staged_new && n.c_id == id {
			return n.c_rect, true
		}
	}
	return {}, false
}

// titlebar_drag_rect returns the draggable custom-titlebar rect (physical px),
// stopping cleanly before the window minimize/close caption buttons.
@(require_results)
titlebar_drag_rect :: proc(ctx: ^ui.Context, phys_w, scale_permille: i32) -> canvas.Rect {
	sc := max(i32(500), scale_permille)
	reserve := (84 * sc + 500) / 1000
	if tb, ok := find_node_rect(ctx, "setup_titlebar"); ok && tb.w > 0 && tb.h > 0 {
		end_x := tb.x + tb.w - reserve
		if min_r, mok := find_node_rect(ctx, "win_min"); mok && min_r.x > tb.x {
			end_x = min_r.x - (4 * sc + 500) / 1000
		} else if cls_r, cok := find_node_rect(ctx, "win_close"); cok && cls_r.x > tb.x {
			end_x = cls_r.x - (4 * sc + 500) / 1000
		}
		return {tb.x, tb.y, max(0, end_x - tb.x), tb.h}
	}
	tb_h := (40 * sc + 500) / 1000
	return {0, 0, max(0, phys_w - reserve), tb_h}
}

// stamp_window_chrome draws crisp window caption glyphs and the 1px outer border
// when the host is running with custom client-side decorations.
stamp_window_chrome :: proc(ctx: ^ui.Context, surface: ^canvas.Canvas, th: ^theme.Theme, custom_titlebar: bool) {
	if !custom_titlebar || ctx == nil || surface == nil || th == nil {
		return
	}
	if surface.width <= 2 || surface.height <= 2 {
		return
	}
	saved := surface.clip
	canvas.set_clip(surface, {0, 0, surface.width, surface.height})
	stamp_caption_button(ctx, surface, th, "win_min", false)
	stamp_caption_button(ctx, surface, th, "win_close", true)

	border_col := th.border
	canvas.fill_rect(surface, {0, 0, surface.width, 1}, border_col)
	canvas.fill_rect(surface, {0, surface.height - 1, surface.width, 1}, border_col)
	canvas.fill_rect(surface, {0, 0, 1, surface.height}, border_col)
	canvas.fill_rect(surface, {surface.width - 1, 0, 1, surface.height}, border_col)
	surface.clip = saved
}

@(private = "file")
stamp_caption_button :: proc(ctx: ^ui.Context, surface: ^canvas.Canvas, th: ^theme.Theme, id: string, is_close: bool) {
	r, ok := find_node_rect(ctx, id)
	if !ok || r.w <= 4 || r.h <= 4 {
		return
	}
	hovered, pressed := false, false
	for i in 0 ..< len(ctx.nodes) {
		n := &ctx.nodes[i]
		if n.used && !n.staged_new && n.c_id == id {
			hovered = n.hovered
			pressed = n.pressed
			break
		}
	}
	sc := max(i32(1000), ui.scale_of(ctx))
	rad := (6 * sc + 500) / 1000
	ink := th.text
	if is_close && (hovered || pressed) {
		bg := canvas.rgba(0xb5, 0x22, 0x22, 255) if pressed else canvas.rgba(0xd9, 0x2b, 0x2b, 255)
		canvas.fill_rounded_rect(surface, r, rad, bg)
		ink = canvas.rgba(255, 255, 255, 255)
	} else if pressed {
		canvas.fill_rounded_rect(surface, r, rad, th.pressed)
	} else if hovered {
		canvas.fill_rounded_rect(surface, r, rad, th.hover)
	} else {
		ink = th.muted
	}

	cx := f32(r.x) + f32(r.w) * 0.5
	cy := f32(r.y) + f32(r.h) * 0.5
	half := max(f32(4.0), min(f32(r.w), f32(r.h)) * 0.17)
	stroke_w := max(f32(1.3), f32(sc) / 1000.0 * 1.4)
	if is_close {
		canvas.stroke_line(surface, cx - half, cy - half, cx + half, cy + half, stroke_w, ink)
		canvas.stroke_line(surface, cx + half, cy - half, cx - half, cy + half, stroke_w, ink)
	} else {
		canvas.stroke_line(surface, cx - half, cy + 0.5, cx + half, cy + 0.5, stroke_w, ink)
	}
}

@(private = "file", require_results)
color_unpremul_rgb :: proc(c: canvas.Color) -> (u8, u8, u8) {
	v := u32(c)
	a := (v >> 24) & 0xFF
	r := (v >> 16) & 0xFF
	g := (v >> 8) & 0xFF
	b := v & 0xFF
	if a == 255 || a == 0 {
		return u8(r), u8(g), u8(b)
	}
	return u8(min(u32(255), r * 255 / a)), u8(min(u32(255), g * 255 / a)), u8(min(u32(255), b * 255 / a))
}

@(private = "file", require_results)
mix_rgb :: proc(a, b: canvas.Color, t_in: f32, alpha: u8 = 255) -> canvas.Color {
	t := clamp(t_in, 0.0, 1.0)
	ar, ag, ab := color_unpremul_rgb(a)
	br, bg, bb := color_unpremul_rgb(b)
	rr := u8(f32(ar) + (f32(br) - f32(ar)) * t + 0.5)
	rg := u8(f32(ag) + (f32(bg) - f32(ag)) * t + 0.5)
	rb := u8(f32(ab) + (f32(bb) - f32(ab)) * t + 0.5)
	return canvas.rgba(rr, rg, rb, alpha)
}

@(private = "file", require_results)
with_alpha :: proc(c: canvas.Color, alpha: u8) -> canvas.Color {
	r, g, b := color_unpremul_rgb(c)
	return canvas.rgba(r, g, b, alpha)
}

@(private = "file", require_results)
is_dark_theme :: proc(th: ^theme.Theme) -> bool {
	if th == nil {
		return false
	}
	r, g, b := color_unpremul_rgb(th.bg)
	luma := (u32(r) * 299 + u32(g) * 587 + u32(b) * 114) / 1000
	return luma < 128
}

// fill_rounded_path_paint paints a gradient inside a rounded rect without allocations.
@(private = "file")
fill_rounded_path_paint :: proc(c: ^canvas.Canvas, r: canvas.Rect, rad_in: f32, paint: canvas.Paint) {
	if r.w <= 0 || r.h <= 0 {
		return
	}
	rad := clamp(rad_in, 0.0, min(f32(r.w), f32(r.h)) * 0.5)
	if rad < 0.5 {
		canvas.fill_rect_paint(c, r, paint)
		return
	}
	pts: [40][2]f32
	n := 0
	x0, y0 := f32(r.x), f32(r.y)
	x1, y1 := x0 + f32(r.w), y0 + f32(r.h)
	add :: proc(pts: ^[40][2]f32, n: ^int, p: [2]f32) {
		if n^ < len(pts^) {
			pts[n^] = p
			n^ += 1
		}
	}
	arc :: proc(pts: ^[40][2]f32, n: ^int, cx, cy, rad, a0, a1: f32) {
		for i in 1 ..= 8 {
			ang := a0 + (a1 - a0) * f32(i) / 8.0
			add(pts, n, {cx + rad * math.cos(ang), cy + rad * math.sin(ang)})
		}
	}
	hp := f32(math.PI) * 0.5
	add(&pts, &n, {x0 + rad, y0})
	add(&pts, &n, {x1 - rad, y0})
	arc(&pts, &n, x1 - rad, y0 + rad, rad, -hp, 0)
	add(&pts, &n, {x1, y1 - rad})
	arc(&pts, &n, x1 - rad, y1 - rad, rad, 0, hp)
	add(&pts, &n, {x0 + rad, y1})
	arc(&pts, &n, x0 + rad, y1 - rad, rad, hp, f32(math.PI))
	add(&pts, &n, {x0, y0 + rad})
	arc(&pts, &n, x0 + rad, y0 + rad, rad, f32(math.PI), f32(math.PI) * 1.5)
	sp := [1]canvas.Path_Subpath{{points = pts[:n], closed = true}}
	canvas.fill_path_paint(c, sp[:], paint)
}

@(private = "file")
draw_installer_glyph :: proc(c: ^canvas.Canvas, cx, cy, size: f32, fg: canvas.Color, sw: f32) {
	half := size * 0.5
	// Tray base bracket.
	tray := [4][2]f32{
		{cx - half * 0.72, cy + half * 0.18},
		{cx - half * 0.72, cy + half * 0.62},
		{cx + half * 0.72, cy + half * 0.62},
		{cx + half * 0.72, cy + half * 0.18},
	}
	canvas.stroke_polyline(c, tray[:], sw, fg, false)
	// Down arrow stem and chevron.
	canvas.stroke_line(c, cx, cy - half * 0.64, cx, cy + half * 0.24, sw, fg)
	chev := [3][2]f32{
		{cx - half * 0.42, cy - half * 0.10},
		{cx, cy + half * 0.28},
		{cx + half * 0.42, cy - half * 0.10},
	}
	canvas.stroke_polyline(c, chev[:], sw, fg, false)
}

// draw_titlebar_mark paints a compact rounded emblem for the custom titlebar.
draw_titlebar_mark :: proc(user: rawptr, c: ^canvas.Canvas, rect: canvas.Rect, damage: []canvas.Rect) {
	_ = damage
	state := cast(^Wizard_State)user
	if state == nil || state.art.th == nil || c == nil || rect.w <= 0 || rect.h <= 0 {
		return
	}
	th := state.art.th
	sc := max(f32(1.0), f32(state.art.scale) / 1000.0)
	stops := [2]canvas.Gradient_Stop{
		{0.0, theme.accent_hover_of(th)},
		{1.0, th.accent},
	}
	fill_rounded_path_paint(
		c,
		rect,
		max(3.0, f32(rect.h) * 0.28),
		canvas.paint_linear(f32(rect.x), f32(rect.y), f32(rect.x + rect.w), f32(rect.y + rect.h), stops[:]),
	)
	cx := f32(rect.x) + f32(rect.w) * 0.5
	cy := f32(rect.y) + f32(rect.h) * 0.5
	draw_installer_glyph(c, cx, cy, f32(min(rect.w, rect.h)) * 0.62, th.accent_text, max(1.3, 1.5 * sc))
}

// draw_sidebar_hero paints the layered gradient card + centered brand emblem.
draw_sidebar_hero :: proc(user: rawptr, c: ^canvas.Canvas, rect: canvas.Rect, damage: []canvas.Rect) {
	_ = damage
	state := cast(^Wizard_State)user
	if state == nil || state.art.th == nil || c == nil || rect.w <= 0 || rect.h <= 0 {
		return
	}
	th := state.art.th
	sc := max(f32(1.0), f32(state.art.scale) / 1000.0)
	dark := is_dark_theme(th)
	rad := 10.0 * sc

	c0 := mix_rgb(th.surface, th.accent, 0.24) if dark else mix_rgb(th.surface, th.accent, 0.08)
	c1 := mix_rgb(th.bg, th.accent, 0.12) if dark else mix_rgb(th.chrome, th.accent, 0.16)
	stops := [2]canvas.Gradient_Stop{{0.0, c0}, {1.0, c1}}
	fill_rounded_path_paint(c, rect, rad, canvas.paint_linear(f32(rect.x), f32(rect.y), f32(rect.x + rect.w), f32(rect.y + rect.h), stops[:]))

	// Soft corner accent glow.
	glow_stops := [2]canvas.Gradient_Stop{
		{0.0, with_alpha(th.accent, 58 if dark else 42)},
		{1.0, with_alpha(th.accent, 0)},
	}
	gx := f32(rect.x) + f32(rect.w) * 0.22
	gy := f32(rect.y) + f32(rect.h) * 0.18
	gr := f32(rect.w) * 0.72
	fill_rounded_path_paint(c, rect, rad, canvas.paint_radial(gx, gy, gr, glow_stops[:]))

	// Subtle geometric dot pattern inside hero card.
	dot_col := with_alpha(th.accent, 34 if dark else 28)
	step := max(f32(10.0), 14.0 * sc)
	for dy := f32(rect.y) + step * 0.8; dy < f32(rect.y + rect.h) - step * 0.5; dy += step {
		for dx := f32(rect.x) + step * 0.8; dx < f32(rect.x + rect.w) - step * 0.5; dx += step {
			canvas.fill_circle(c, dx, dy, max(0.8, 1.0 * sc), dot_col)
		}
	}

	canvas.stroke_rounded_rect(c, rect, i32(rad + 0.5), 1, with_alpha(th.accent, 78 if dark else 56))

	// Centered 44x44 floating emblem tile.
	box_sz := i32(44.0 * sc + 0.5)
	bx := rect.x + (rect.w - box_sz) / 2
	by := rect.y + (rect.h - box_sz) / 2
	tile_r := canvas.Rect{bx, by, box_sz, box_sz}
	tile_rad := 11.0 * sc
	canvas.fill_rounded_rect(c, {bx, by + i32(2 * sc), box_sz, box_sz}, i32(tile_rad), with_alpha(th.accent, 30))

	t_stops := [2]canvas.Gradient_Stop{
		{0.0, theme.accent_hover_of(th)},
		{1.0, th.accent},
	}
	fill_rounded_path_paint(c, tile_r, tile_rad, canvas.paint_linear(f32(bx), f32(by), f32(bx), f32(by + box_sz), t_stops[:]))
	canvas.stroke_rounded_rect(c, tile_r, i32(tile_rad), 1, with_alpha(th.accent_text, 48))

	cx := f32(bx) + f32(box_sz) * 0.5
	cy := f32(by) + f32(box_sz) * 0.5
	draw_installer_glyph(c, cx, cy, f32(box_sz) * 0.56, th.accent_text, max(1.8, 2.2 * sc))
}

@(private = "file", require_results)
step_visual_state :: proc(state: ^Wizard_State, idx: i32) -> Step_Visual {
	switch state.page {
	case .Welcome:
		return .Active if idx == 0 else .Pending
	case .Options:
		if idx == 0 {
			return .Done
		}
		return .Active if idx == 1 else .Pending
	case .Progress:
		if idx == 0 {
			return .Done
		}
		if idx == 1 {
			return .Done if state.visited_options else .Skipped
		}
		return .Active if idx == 2 else .Pending
	case .Done:
		if idx == 0 || idx == 2 || idx == 3 {
			return .Done
		}
		return .Done if state.visited_options else .Skipped
	case .Error:
		if idx == 0 {
			return .Done
		}
		if idx == 1 {
			return .Done if state.visited_options else .Skipped
		}
		return .Error if idx == 2 else .Pending
	}
	return .Pending
}

// draw_step_dot draws the vertical connector stub and indicator circle for one step row.
draw_step_dot :: proc(user: rawptr, c: ^canvas.Canvas, rect: canvas.Rect, damage: []canvas.Rect) {
	_ = damage
	bind := cast(^Step_Art_Bind)user
	if bind == nil || bind.state == nil || bind.state.art.th == nil || c == nil || rect.w <= 0 || rect.h <= 0 {
		return
	}
	state := bind.state
	th := state.art.th
	idx := bind.step_idx
	sc := max(f32(1.0), f32(state.art.scale) / 1000.0)
	vis := step_visual_state(state, idx)

	cx := f32(rect.x) + f32(rect.w) * 0.5
	cy := f32(rect.y) + f32(rect.h) * 0.5
	rad := clamp(min(f32(rect.w), f32(rect.h)) * 0.31, 6.0 * sc, 9.0 * sc)
	line_w := max(1.3, 1.6 * sc)

	if idx > 0 {
		prev := step_visual_state(state, idx - 1)
		top_col := th.accent if (prev == .Done || prev == .Skipped) else th.border
		canvas.stroke_line(c, cx, f32(rect.y), cx, cy - rad - 1.5 * sc, line_w, top_col)
	}
	if idx < 3 {
		bot_col := th.accent if (vis == .Done || vis == .Skipped) else th.border
		canvas.stroke_line(c, cx, cy + rad + 1.5 * sc, cx, f32(rect.y + rect.h), line_w, bot_col)
	}

	switch vis {
	case .Done:
		canvas.fill_circle(c, cx, cy, rad, th.accent)
		pts := [3][2]f32{
			{cx - rad * 0.42, cy + rad * 0.02},
			{cx - rad * 0.10, cy + rad * 0.34},
			{cx + rad * 0.45, cy - rad * 0.32},
		}
		canvas.stroke_polyline(c, pts[:], max(1.4, 1.7 * sc), th.accent_text, false)
	case .Active:
		canvas.fill_circle(c, cx, cy, rad + 3.0 * sc, with_alpha(th.accent, 46))
		canvas.fill_circle(c, cx, cy, rad, th.accent)
		canvas.fill_circle(c, cx, cy, max(2.2, rad * 0.36), th.accent_text)
	case .Error:
		canvas.fill_circle(c, cx, cy, rad + 3.0 * sc, with_alpha(th.danger, 46))
		canvas.fill_circle(c, cx, cy, rad, th.danger)
		xr := rad * 0.36
		xw := max(1.4, 1.7 * sc)
		white := canvas.rgba(255, 255, 255, 255)
		canvas.stroke_line(c, cx - xr, cy - xr, cx + xr, cy + xr, xw, white)
		canvas.stroke_line(c, cx + xr, cy - xr, cx - xr, cy + xr, xw, white)
	case .Skipped:
		canvas.fill_circle(c, cx, cy, rad, theme.chrome_of(th))
		canvas.stroke_circle(c, cx, cy, rad - 0.5, max(1.2, 1.3 * sc), th.border)
		canvas.stroke_line(c, cx - rad * 0.38, cy, cx + rad * 0.38, cy, max(1.2, 1.4 * sc), th.muted)
	case .Pending:
		canvas.fill_circle(c, cx, cy, rad, theme.chrome_of(th))
		canvas.stroke_circle(c, cx, cy, rad - 0.5, max(1.2, 1.3 * sc), th.border)
	}
}

// draw_progress_bar paints an animated gradient pill progress bar.
draw_progress_bar :: proc(user: rawptr, c: ^canvas.Canvas, rect: canvas.Rect, damage: []canvas.Rect) {
	_ = damage
	state := cast(^Wizard_State)user
	if state == nil || state.art.th == nil || c == nil || rect.w <= 0 || rect.h <= 0 {
		return
	}
	th := state.art.th
	rad := max(f32(3.0), f32(rect.h) * 0.5)
	canvas.fill_rounded_rect(c, rect, i32(rad + 0.5), th.track)
	canvas.stroke_rounded_rect(c, rect, i32(rad + 0.5), 1, th.border)

	stops := [2]canvas.Gradient_Stop{
		{0.0, th.accent},
		{1.0, theme.success_of(th)},
	}
	if state.progress <= 0.0 {
		sw := max(rect.h * 2, rect.w * 28 / 100)
		pos := 0.5 - 0.5 * math.cos(state.anim_phase * 2.8)
		sx := rect.x + i32(f32(max(0, rect.w - sw)) * pos + 0.5)
		pill := canvas.Rect{sx, rect.y, sw, rect.h}
		fill_rounded_path_paint(c, pill, rad, canvas.paint_linear(f32(pill.x), 0, f32(pill.x + pill.w), 0, stops[:]))
		return
	}

	p := clamp(state.progress, 0.0, 1.0)
	fw := max(min(rect.w, rect.h), i32(f32(rect.w) * p + 0.5))
	pill := canvas.Rect{rect.x, rect.y, fw, rect.h}
	fill_rounded_path_paint(c, pill, rad, canvas.paint_linear(f32(rect.x), 0, f32(rect.x + rect.w), 0, stops[:]))

	if p < 1.0 {
		sweep := math.mod(state.anim_phase * 0.75, 1.6) - 0.3
		sh_cx := f32(rect.x) + f32(fw) * sweep
		sh_half := max(f32(rect.h) * 2.0, f32(rect.w) * 0.18)
		sh_stops := [3]canvas.Gradient_Stop{
			{0.0, canvas.rgba(255, 255, 255, 0)},
			{0.5, canvas.rgba(255, 255, 255, 72)},
			{1.0, canvas.rgba(255, 255, 255, 0)},
		}
		fill_rounded_path_paint(c, pill, rad, canvas.paint_linear(sh_cx - sh_half, 0, sh_cx + sh_half, 0, sh_stops[:]))
	}
}

// draw_status_badge paints the Done/Error glowing circular badge.
draw_status_badge :: proc(user: rawptr, c: ^canvas.Canvas, rect: canvas.Rect, damage: []canvas.Rect) {
	_ = damage
	state := cast(^Wizard_State)user
	if state == nil || state.art.th == nil || c == nil || rect.w <= 0 || rect.h <= 0 {
		return
	}
	th := state.art.th
	sc := max(f32(1.0), f32(state.art.scale) / 1000.0)
	cx := f32(rect.x) + f32(rect.w) * 0.5
	cy := f32(rect.y) + f32(rect.h) * 0.5
	outer := min(f32(rect.w), f32(rect.h)) * 0.5
	r := outer * 0.72
	is_err := state.page == .Error
	main_col := th.danger if is_err else theme.success_of(th)
	canvas.fill_circle(c, cx, cy, outer, with_alpha(main_col, 24))
	canvas.fill_circle(c, cx, cy, r + (outer - r) * 0.52, with_alpha(main_col, 48))
	canvas.fill_circle(c, cx, cy, r, main_col)

	white := canvas.rgba(255, 255, 255, 255)
	sw := max(2.0, 2.5 * sc)
	if is_err {
		xr := r * 0.36
		canvas.stroke_line(c, cx - xr, cy - xr, cx + xr, cy + xr, sw, white)
		canvas.stroke_line(c, cx + xr, cy - xr, cx - xr, cy + xr, sw, white)
	} else {
		pts := [3][2]f32{
			{cx - r * 0.40, cy + r * 0.04},
			{cx - r * 0.10, cy + r * 0.34},
			{cx + r * 0.44, cy - r * 0.30},
		}
		canvas.stroke_polyline(c, pts[:], sw, white, false)
	}
}
