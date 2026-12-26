// Display-list recording for the HSV color picker and popover,
// mirroring draw() in paint.odin and draw_popover() in popover.odin.
package color_picker

import "core:math"
import "onaz:gfx/canvas"
import dl "onaz:gfx/display_list"
import ui "onaz:ui"
import theme "onaz:ui/theme"

// Dl_Wheel_Args holds hue-wheel parameters for dl.custom painting.
Dl_Wheel_Args :: struct {
	wheel:   canvas.Rect,
	cx:      f32,
	cy:      f32,
	r_outer: f32,
	r_inner: f32,
}

// Dl_Tri_Args holds SV-triangle parameters for dl.custom painting.
Dl_Tri_Args :: struct {
	cx:      f32,
	cy:      f32,
	r_tri:   f32,
	hue_deg: f32,
}

// Dl_Alpha_Args holds alpha-pill parameters for dl.custom painting.
Dl_Alpha_Args :: struct {
	alpha: canvas.Rect,
	h:     f32,
	s:     f32,
	v:     f32,
	scale: i32,
}

// Dl_Checker_Args holds one rounded checkerboard for dl.custom painting.
Dl_Checker_Args :: struct {
	rect: canvas.Rect,
	rad:  i32,
	cell: i32,
}

// Dl_Custom_State keeps stable dl.custom callback args inside State.
Dl_Custom_State :: struct {
	wheel:   Dl_Wheel_Args,
	tri:     Dl_Tri_Args,
	alpha:   Dl_Alpha_Args,
	preview: Dl_Checker_Args,
	presets: [MAX_PRESETS]Dl_Checker_Args,
}

@(private="file")
FNV_OFFSET :: u64(14695981039346656037)
@(private="file")
FNV_PRIME :: u64(1099511628211)

@(private="file")
hash_u32 :: proc(h: u64, v: u32) -> u64 {
	return (h ~ u64(v)) * FNV_PRIME
}

@(private="file")
hash_f32 :: proc(h: u64, v: f32) -> u64 {
	return hash_u32(h, transmute(u32)(v + 0))
}

@(private="file")
hash_rect :: proc(h: u64, r: canvas.Rect) -> u64 {
	x := hash_u32(h, u32(r.x))
	x = hash_u32(x, u32(r.y))
	x = hash_u32(x, u32(r.w))
	return hash_u32(x, u32(r.h))
}

@(private="file")
wheel_version :: proc(a: Dl_Wheel_Args) -> u64 {
	h := hash_rect(FNV_OFFSET, a.wheel)
	h = hash_f32(h, a.cx)
	h = hash_f32(h, a.cy)
	h = hash_f32(h, a.r_outer)
	return hash_f32(h, a.r_inner)
}

@(private="file")
tri_version :: proc(a: Dl_Tri_Args) -> u64 {
	h := hash_f32(FNV_OFFSET, a.cx)
	h = hash_f32(h, a.cy)
	h = hash_f32(h, a.r_tri)
	return hash_f32(h, a.hue_deg)
}

@(private="file")
alpha_version :: proc(a: Dl_Alpha_Args) -> u64 {
	h := hash_rect(FNV_OFFSET, a.alpha)
	h = hash_f32(h, a.h)
	h = hash_f32(h, a.s)
	h = hash_f32(h, a.v)
	return hash_u32(h, u32(a.scale))
}

@(private="file")
checker_version :: proc(a: Dl_Checker_Args) -> u64 {
	return hash_u32(hash_u32(hash_rect(FNV_OFFSET, a.rect), u32(a.rad)), u32(a.cell))
}

@(private="file")
custom_hue_wheel :: proc(user: rawptr, c: ^canvas.Canvas, rect: canvas.Rect) {
	_ = rect
	a := cast(^Dl_Wheel_Args)user
	paint_hue_wheel(c, Geom{wheel = a.wheel, cx = a.cx, cy = a.cy, r_outer = a.r_outer, r_inner = a.r_inner})
}

@(private="file")
custom_tri :: proc(user: rawptr, c: ^canvas.Canvas, rect: canvas.Rect) {
	_ = rect
	a := cast(^Dl_Tri_Args)user
	paint_tri(c, Geom{cx = a.cx, cy = a.cy, r_tri = a.r_tri}, a.hue_deg)
}

@(private="file")
custom_alpha_pill :: proc(user: rawptr, c: ^canvas.Canvas, rect: canvas.Rect) {
	_ = rect
	a := cast(^Dl_Alpha_Args)user
	paint_alpha_pill(c, Geom{alpha = a.alpha, scale = a.scale}, HSVA{h = a.h, s = a.s, v = a.v, a = 1})
}

@(private="file")
custom_checker :: proc(user: rawptr, c: ^canvas.Canvas, rect: canvas.Rect) {
	_ = rect
	a := cast(^Dl_Checker_Args)user
	paint_rounded_checker(c, a.rect, a.rad, a.cell)
}

// record records the picker for s into l and stores hit geometry in s.
record :: proc(s: ^State, l: ^dl.List, cfg: Config, text: ui.Text_Iface, th: theme.Theme) -> bool {
	if s == nil || l == nil || !l.active {
		return false
	}
	if text.measure == nil || text.draw == nil || text.metrics == nil {
		return false
	}
	if l.current.width <= 0 || l.current.height <= 0 {
		return false
	}
	g := compute_geom(cfg)
	if !g.valid {
		s.geom_valid = false
		return false
	}
	s.geom = g
	s.geom_valid = true
	cur_hsva := normalize_hsva(s.hsva)
	cur := hsva_to_color(cur_hsva)
	if u32(th.surface) >> 24 > 0 {
		radp := paint_radius(g.bounds, th, g.scale)
		if radp > 0 {
			dl.fill_rounded_rect(l, g.bounds, radp, th.surface)
		} else {
			dl.fill_rect(l, g.bounds, th.surface)
		}
	}
	record_hue_wheel(s, l, g)
	record_tri(s, l, g, cur_hsva.h)
	if g.show_alpha {
		record_alpha_pill(s, l, g, cur_hsva)
	}
	record_preview_pill(s, l, g, cur)
	if cfg.show_swatches {
		hover := preset_at(g, s.ptr_x, s.ptr_y) if s.ptr_valid else -1
		record_presets_row(s, l, g, cfg, th, cur, hover)
	}
	record_readout(l, g, cfg, text, th, cur)
	if cfg.disabled && u32(th.disabled_bg) >> 24 > 0 {
		wash := fade_color(th.disabled_bg, 0x80)
		radp := paint_radius(g.bounds, th, g.scale)
		if radp > 0 {
			dl.fill_rounded_rect(l, g.bounds, radp, wash)
		} else {
			dl.fill_rect(l, g.bounds, wash)
		}
	}
	if g.show_alpha {
		arad := min(g.alpha.w, g.alpha.h) / 2
		dl.stroke_rounded_rect(l, g.alpha, arad, ui.scale_at(g.scale, ui.BORDER_W), border_of(th))
	}
	if g.curr.w > 0 && g.curr.h > 0 {
		dl.stroke_rounded_rect(l, g.curr, ui.scale_at(g.scale, CHIP_RADIUS), ui.scale_at(g.scale, ui.BORDER_W), border_of(th))
	}
	record_outer_border(l, g.bounds, th, g.scale)
	record_hue_thumb(l, g, cur_hsva)
	record_sv_reticle(l, g, cur_hsva)
	if g.show_alpha {
		record_alpha_knob(l, g, cur_hsva, cur)
	}
	return true
}

// record_popover records the floating picker popover into l.
record_popover :: proc(s: ^State, l: ^dl.List, width, height: i32, anchor: canvas.Rect, cfg: Config, text: ui.Text_Iface, th: theme.Theme) -> bool {
	if s == nil || !s.pop_open || l == nil || !l.active {
		return false
	}
	if text.measure == nil || text.draw == nil || text.metrics == nil {
		return false
	}
	if width <= 0 || height <= 0 {
		return false
	}
	sc := scale_for(cfg)
	rect := popover_rect_for(anchor, width, height, sc)
	s.pop_rect = rect
	if u32(th.surface) >> 24 > 0 {
		radp := paint_radius(rect, th, sc)
		if radp > 0 {
			dl.fill_rounded_rect(l, rect, radp, th.surface)
		} else {
			dl.fill_rect(l, rect, th.surface)
		}
	}
	pcfg := cfg
	pcfg.bounds = rect
	return record(s, l, pcfg, text, th)
}

@(private="file")
record_hue_wheel :: proc(s: ^State, l: ^dl.List, g: Geom) {
	if g.r_outer <= 0 || g.wheel.w <= 0 || g.wheel.h <= 0 {
		return
	}
	s.dl_custom.wheel = Dl_Wheel_Args{wheel = g.wheel, cx = g.cx, cy = g.cy, r_outer = g.r_outer, r_inner = g.r_inner}
	bbox := canvas.Rect{sat_sub(g.wheel.x, 1), sat_sub(g.wheel.y, 1), sat_add(g.wheel.w, 2), sat_add(g.wheel.h, 2)}
	dl.custom(l, bbox, wheel_version(s.dl_custom.wheel), custom_hue_wheel, &s.dl_custom.wheel)
}

@(private="file")
record_tri :: proc(s: ^State, l: ^dl.List, g: Geom, hue_deg: f32) {
	if g.r_tri <= 0 {
		return
	}
	s.dl_custom.tri = Dl_Tri_Args{cx = g.cx, cy = g.cy, r_tri = g.r_tri, hue_deg = hue_deg}
	ph, pw, pb := tri_vertices(g, hue_deg)
	min_x := i32(math.floor(min(ph[0], min(pw[0], pb[0])))) - 2
	max_x := i32(math.ceil(max(ph[0], max(pw[0], pb[0])))) + 2
	min_y := i32(math.floor(min(ph[1], min(pw[1], pb[1])))) - 2
	max_y := i32(math.ceil(max(ph[1], max(pw[1], pb[1])))) + 2
	bbox := canvas.Rect{min_x, min_y, sat_sub(max_x, min_x), sat_sub(max_y, min_y)}
	dl.custom(l, bbox, tri_version(s.dl_custom.tri), custom_tri, &s.dl_custom.tri)
}

@(private="file")
record_alpha_pill :: proc(s: ^State, l: ^dl.List, g: Geom, base: HSVA) {
	if g.alpha.w <= 0 || g.alpha.h <= 0 {
		return
	}
	s.dl_custom.alpha = Dl_Alpha_Args{alpha = g.alpha, h = base.h, s = base.s, v = base.v, scale = g.scale}
	bbox := canvas.Rect{sat_sub(g.alpha.x, 1), sat_sub(g.alpha.y, 1), sat_add(g.alpha.w, 2), sat_add(g.alpha.h, 2)}
	dl.custom(l, bbox, alpha_version(s.dl_custom.alpha), custom_alpha_pill, &s.dl_custom.alpha)
}

@(private="file")
record_preview_pill :: proc(s: ^State, l: ^dl.List, g: Geom, cur: canvas.Color) {
	if g.curr.w <= 0 || g.curr.h <= 0 {
		return
	}
	rad := ui.scale_at(g.scale, CHIP_RADIUS)
	s.dl_custom.preview = {rect = g.curr, rad = rad, cell = ui.scale_at(g.scale, CHECKER_CELL)}
	bbox := canvas.Rect{sat_sub(g.curr.x, 1), sat_sub(g.curr.y, 1), sat_add(g.curr.w, 2), sat_add(g.curr.h, 2)}
	dl.custom(l, bbox, checker_version(s.dl_custom.preview), custom_checker, &s.dl_custom.preview)
	dl.fill_rounded_rect(l, g.curr, rad, cur)
}

@(private="file")
record_presets_row :: proc(s: ^State, l: ^dl.List, g: Geom, cfg: Config, th: theme.Theme, cur: canvas.Color, hover: int) {
	n := clamp(g.preset_n, 0, MAX_PRESETS)
	rad := ui.scale_at(g.scale, CHIP_RADIUS)
	cell := ui.scale_at(g.scale, CHECKER_CELL)
	bw := ui.scale_at(g.scale, ui.BORDER_W)
	for i in 0 ..< n {
		r := g.presets[i]
		if r.w <= 0 || r.h <= 0 {
			continue
		}
		col := preset_color_at(cfg, i)
		s.dl_custom.presets[i] = {rect = r, rad = rad, cell = cell}
		bbox := canvas.Rect{sat_sub(r.x, 1), sat_sub(r.y, 1), sat_add(r.w, 2), sat_add(r.h, 2)}
		dl.custom(l, bbox, checker_version(s.dl_custom.presets[i]), custom_checker, &s.dl_custom.presets[i])
		dl.fill_rounded_rect(l, r, rad, col)
		edge := accent_of(th) if col == cur || i == hover else border_of(th)
		dl.stroke_rounded_rect(l, r, rad, bw, edge)
	}
}

@(private="file")
record_thumb :: proc(l: ^dl.List, cx, cy, radius: f32, fill: canvas.Color, u: f32) {
	if radius <= 0 {
		return
	}
	dl.fill_circle(l, cx, cy, radius + 2 * u, DARK_OUTLINE)
	dl.fill_circle(l, cx, cy, radius + u, RETICLE_WHITE)
	dl.fill_circle(l, cx, cy, radius, fill)
}

@(private="file")
record_hue_thumb :: proc(l: ^dl.List, g: Geom, hsva: HSVA) {
	thick := g.r_outer - g.r_inner
	if thick <= 0 || g.r_outer <= 0 {
		return
	}
	u := unit_of(g.scale)
	rad := clamp(thick / 2 - u, 2 * u, 8 * u)
	mid := (g.r_outer + g.r_inner) / 2
	th := hsva.h * DEG2RAD
	fill := hsva_to_color(HSVA{h = hsva.h, s = 1, v = 1, a = 1})
	record_thumb(l, g.cx + mid * math.cos(th), g.cy + mid * math.sin(th), rad, fill, u)
}

@(private="file")
record_sv_reticle :: proc(l: ^dl.List, g: Geom, hsva: HSVA) {
	if g.r_tri <= 0 {
		return
	}
	p := tri_sv_to_point(g, hsva.h, hsva.s, hsva.v)
	u := unit_of(g.scale)
	rad := 3 * u if g.r_tri < 24 * u else 5 * u
	fill := hsva_to_color(HSVA{h = hsva.h, s = hsva.s, v = hsva.v, a = 1})
	record_thumb(l, p[0], p[1], rad, fill, u)
}

@(private="file")
record_alpha_knob :: proc(l: ^dl.List, g: Geom, hsva: HSVA, cur: canvas.Color) {
	if g.alpha.w <= 0 || g.alpha.h <= 0 {
		return
	}
	cx := f32(g.alpha.x) + f32(g.alpha.w) / 2
	cy := f32(g.alpha.y) + (1 - clamp01(hsva.a)) * f32(g.alpha.h)
	u := unit_of(g.scale)
	record_thumb(l, cx, cy, 5 * u, cur, u)
}

@(private="file")
record_outer_border :: proc(l: ^dl.List, r: canvas.Rect, th: theme.Theme, sc: i32) {
	if r.w <= 0 || r.h <= 0 {
		return
	}
	rad := paint_radius(r, th, sc)
	bw := ui.scale_at(sc, ui.BORDER_W)
	main := border_of(th)
	dl.stroke_rounded_rect(l, r, rad, bw, main)
	bottom := border_bottom_of(th)
	if bottom != main && r.w > 2 * rad + bw {
		y := f32(sat_add(r.y, r.h)) - f32(bw) * 0.5
		x0 := f32(sat_add(r.x, rad))
		x1 := f32(sat_sub(sat_sub(sat_add(r.x, r.w), bw), rad))
		dl.stroke_line(l, x0, y, x1, y, f32(bw), bottom)
	}
}

@(private="file")
record_readout :: proc(l: ^dl.List, g: Geom, cfg: Config, text: ui.Text_Iface, th: theme.Theme, cur: canvas.Color) {
	style := ui.Text_Style{size_px = ui.scale_at(g.scale, font_size_of(th))}
	ascent, line_h := metrics_of(text, style)
	hexbuf: [9]u8
	hexs := format_hex(cur, cfg.show_alpha, hexbuf[:])
	if g.hex_rect.w > 0 && g.hex_rect.h > 0 && len(hexs) > 0 {
		base := baseline_in(g.hex_rect.y, g.hex_rect.h, ascent, line_h)
		ui.record_text(l, text, g.hex_rect.x, base, hexs, style, text_color_of(th), g.hex_rect.w)
	}
	if g.rgba_rect.w > 0 && g.rgba_rect.h > 0 {
		r8, g8, b8, a8 := straight_rgba8(cur)
		buf: [40]u8
		n := append_str(buf[:], 0, "R:")
		n = append_dec(buf[:], n, u32(r8))
		n = append_str(buf[:], n, " G:")
		n = append_dec(buf[:], n, u32(g8))
		n = append_str(buf[:], n, " B:")
		n = append_dec(buf[:], n, u32(b8))
		n = append_str(buf[:], n, " A:")
		n = append_dec(buf[:], n, u32(a8))
		base := baseline_in(g.rgba_rect.y, g.rgba_rect.h, ascent, line_h)
		ui.record_text(l, text, g.rgba_rect.x, base, string(buf[:n]), style, muted_color_of(th), g.rgba_rect.w)
	}
}
