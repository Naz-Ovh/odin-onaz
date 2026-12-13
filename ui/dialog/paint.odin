// Painting and geometry for dialog frames. layout() and
// draw_frame() recompute geometry from the Config supplied that
// frame, store it in State for input() hit-testing, and (for
// draw_frame) paint: optional modal backdrop wash (one
// composite), flat Precision Compact panel (filled around but
// never over the content rect, so caller content drawn before
// draw_frame stays visible), centred header
// title with optional close button, crisp header/footer rules,
// and footer buttons. Style follows theme.Theme tokens: flat
// surface, 1px border with darker bottom tone, 2px radius from
// the theme, subtle hover/press fills, primary in accent (or
// the danger tokens when danger_primary).
package dialog

import "onaz:gfx/canvas"
import ui "onaz:ui"
import theme "onaz:ui/theme"

sat_add :: proc(a: i32, b: i32) -> i32 {
	if a > 0 && b > max(i32) - a {
		return max(i32)
	}
	if a < 0 && b < min(i32) - a {
		return min(i32)
	}
	return a + b
}

sat_sub :: proc(a: i32, b: i32) -> i32 {
	return sat_add(a, -b)
}

clamp_axis :: proc(v: i32, size: i32, span: i32, margin: i32) -> i32 {
	hi := sat_sub(sat_sub(span, margin), size)
	if hi < margin {
		return margin
	}
	return min(max(v, margin), hi)
}

edge_margin :: proc(span: i32) -> i32 {
	return EDGE_MARGIN if span > 2 * EDGE_MARGIN else 0
}

font_size_of :: proc(th: theme.Theme) -> i32 {
	return th.font_size if th.font_size > 0 else 13
}

// shade scales colour channels by num/den (alpha kept).
shade :: proc(c: canvas.Color, num: u32, den: u32) -> canvas.Color {
	v := u32(c)
	ch :: proc(x: u32, num: u32, den: u32) -> u32 {
		return (x * num + den / 2) / den
	}
	return canvas.Color(v >> 24 << 24 |
		ch((v >> 16) & 0xff, num, den) << 16 |
		ch((v >> 8) & 0xff, num, den) << 8 |
		ch(v & 0xff, num, den))
}

// tint mixes an opaque colour toward white by pct percent.
tint :: proc(c: canvas.Color, pct: u32) -> canvas.Color {
	v := u32(c)
	if v >> 24 != 0xff {
		return c
	}
	ch :: proc(x: u32, pct: u32) -> u32 {
		return x + (255 - x) * pct / 100
	}
	return canvas.Color(0xff00_0000 |
		ch((v >> 16) & 0xff, pct) << 16 |
		ch((v >> 8) & 0xff, pct) << 8 |
		ch(v & 0xff, pct))
}

colors_close :: proc(a: canvas.Color, b: canvas.Color) -> bool {
	x, y := u32(a), u32(b)
	for shift in ([3]i32{16, 8, 0}) {
		d := i32((x >> uint(shift)) & 0xff) - i32((y >> uint(shift)) & 0xff)
		if d < 0 {
			d = -d
		}
		if d > 32 {
			return false
		}
	}
	return true
}

border_bottom_of :: proc(th: theme.Theme) -> canvas.Color {
	if u32(th.border_bottom) != 0 {
		return th.border_bottom
	}
	return th.border
}

// backdrop_color is a single translucent wash derived from the
// theme bg, composited once per draw (as in overlay Popup).
backdrop_color :: proc(th: theme.Theme) -> canvas.Color {
	v := u32(th.bg)
	a := v >> 24
	if a == 0 {
		return canvas.rgba(0, 0, 0, 0x59)
	}
	ch :: proc(x: u32, a: u32) -> u8 {
		s := x * 255 / a
		if s > 255 {
			s = 255
		}
		return u8(s)
	}
	return canvas.rgba(ch((v >> 16) & 0xff, a), ch((v >> 8) & 0xff, a), ch(v & 0xff, a), 0x59)
}

measure_w :: proc(text: ui.Text_Iface, str: string, style: ui.Text_Style) -> i32 {
	if len(str) == 0 {
		return 0
	}
	if text.measure == nil {
		fs := style.size_px if style.size_px > 0 else 13
		est := max(1, fs * 3 / 5)
		return sat_add(0, i32(len(str)) * est) if len(str) < 1000000 else max(i32)
	}
	w, _, err := text.measure(text.ctx, str, style)
	if err != nil || w < 0 {
		return 0
	}
	return w
}

metrics_of :: proc(text: ui.Text_Iface, style: ui.Text_Style) -> (ascent: i32, line_h: i32) {
	if text.metrics == nil {
		fs := style.size_px if style.size_px > 0 else 13
		return fs * 4 / 5, fs * 6 / 5
	}
	a, _, l := text.metrics(text.ctx, style)
	return max(0, a), max(0, l)
}

baseline_in :: proc(y: i32, h: i32, ascent: i32, line_h: i32) -> i32 {
	return sat_add(y, sat_add(ascent, max(0, (h - line_h) / 2)))
}

draw_line :: proc(c: ^canvas.Canvas, text: ui.Text_Iface, str: string, x: i32, baseline: i32, style: ui.Text_Style, color: canvas.Color, max_w: i32) {
	if len(str) == 0 || max_w <= 0 {
		return
	}
	_, _ = text.draw(text.ctx, c, x, baseline, str, style, color, max_w)
}

// panel_border strokes the crisp continuous 1px border inside
// rect with a slightly darker bottom-edge tone. Flat: no bevel.
panel_border :: proc(c: ^canvas.Canvas, rect: canvas.Rect, radius: i32, main: canvas.Color, bottom: canvas.Color) {
	if rect.w <= 0 || rect.h <= 0 || rect.w <= 2 * radius {
		canvas.stroke_rounded_rect(c, rect, radius, 1, main)
		return
	}
	canvas.stroke_rounded_rect(c, rect, radius, 1, main)
	if bottom != main {
		y := f32(sat_add(rect.y, rect.h)) - 0.5
		canvas.stroke_line(c, f32(sat_add(rect.x, radius)), y, f32(sat_sub(sat_sub(sat_add(rect.x, rect.w), 1), radius)), y, 1, bottom)
	}
}

// draw_focus_ring paints the centred 2px focus stroke around a
// button rect, switching to the contrasting ink when the focus
// tone would vanish against the fill (primary buttons).
draw_focus_ring :: proc(c: ^canvas.Canvas, rect: canvas.Rect, radius: i32, fill: canvas.Color, primary: bool, th: theme.Theme) {
	bw: i32 = 1
	ring := max(2 * bw, th.focus_ring_w)
	if ring < 1 {
		ring = 2 * bw
	}
	outer := ring - bw
	band := th.focus
	if u32(band) >> 24 != 0 && u32(fill) >> 24 != 0 && colors_close(band, fill) {
		band = th.accent_text if primary else th.text
	}
	orect := canvas.Rect{sat_sub(rect.x, outer), sat_sub(rect.y, outer), sat_add(rect.w, 2 * outer), sat_add(rect.h, 2 * outer)}
	canvas.stroke_rounded_rect(c, orect, radius + outer, ring, band)
}

radius_for :: proc(r: canvas.Rect, th: theme.Theme) -> i32 {
	rad := max(0, th.radius)
	half := min(max(0, r.w), max(0, r.h)) / 2
	return min(rad, half)
}

// paint_surface_excluding fills bounds WITHOUT
// painting over the caller's content rect: callers may draw
// their content (via layout()'s rect) before draw_frame, and
// that content must stay visible. The rounded fill is clipped
// to the four strips around content (top, bottom, left,
// right) so corners and look are unchanged, and no strip
// overlaps another (a translucent surface is composited
// exactly once per pixel, as before). An empty or
// out-of-panel content rect fills the whole panel.
paint_surface_excluding :: proc(c: ^canvas.Canvas, bounds: canvas.Rect, content: canvas.Rect, rad: i32, col: canvas.Color, rounded: bool) {
	if bounds.w <= 0 || bounds.h <= 0 {
		return
	}
	hole := canvas.intersect(content, bounds)
	if hole.w <= 0 || hole.h <= 0 {
		if rounded {
			canvas.fill_rounded_rect(c, bounds, rad, col)
		} else {
			canvas.fill_rect(c, bounds, col)
		}
		return
	}
	strips := [4]canvas.Rect{
		{bounds.x, bounds.y, bounds.w, sat_sub(hole.y, bounds.y)},
		{bounds.x, sat_add(hole.y, hole.h), bounds.w, sat_sub(sat_add(bounds.y, bounds.h), sat_add(hole.y, hole.h))},
		{bounds.x, hole.y, sat_sub(hole.x, bounds.x), hole.h},
		{sat_add(hole.x, hole.w), hole.y, sat_sub(sat_add(bounds.x, bounds.w), sat_add(hole.x, hole.w)), hole.h},
	}
	for strip in strips {
		if strip.w <= 0 || strip.h <= 0 {
			continue
		}
		if canvas.canvas_push_clip_rect(c, strip) {
			if rounded {
				canvas.fill_rounded_rect(c, bounds, rad, col)
			} else {
				canvas.fill_rect(c, bounds, col)
			}
			_ = canvas.canvas_pop_clip(c)
		}
	}
}
// layout computes the centred panel for canvas_w x canvas_h,
// stores the geometry in s for input() hit-testing, and returns
// the exact content rect the caller paints arbitrary widgets
// into. ok is false when s is closed/nil or the canvas is
// empty. A nil text iface falls back to theme-font metrics, so
// layout stays usable before a text iface is bound.
layout :: proc(s: ^State, canvas_w, canvas_h: i32, cfg: Config, text: ui.Text_Iface, th: theme.Theme) -> (content: canvas.Rect, ok: bool) {
	if s == nil || !s.open_flag || canvas_w <= 0 || canvas_h <= 0 {
		return {}, false
	}
	compute_geometry(s, cfg, canvas_w, canvas_h, text, th)
	return s.content_r, true
}

// draw_frame paints the open dialog onto c (by value; the pixel
// slice is shared), stores hit geometry, and returns content.
// Returns ok=false when closed or text/canvas are unusable.
draw_frame :: proc(s: ^State, c: canvas.Canvas, cfg: Config, text: ui.Text_Iface, th: theme.Theme) -> (content: canvas.Rect, ok: bool) {
	if s == nil || !s.open_flag {
		return {}, false
	}
	if text.measure == nil || text.draw == nil || text.metrics == nil {
		return {}, false
	}
	if c.width <= 0 || c.height <= 0 || len(c.pixels) == 0 {
		return {}, false
	}
	cc := c
	compute_geometry(s, cfg, c.width, c.height, text, th)
	if cfg.modal {
		// The backdrop wash excludes the panel bounds so
		// caller content painted inside the content rect
		// before draw_frame is neither washed nor covered.
		paint_surface_excluding(&cc, {0, 0, cc.width, cc.height}, s.bounds_rect, 0, backdrop_color(th), false)
	}
	rad := radius_for(s.bounds_rect, th)
	paint_surface_excluding(&cc, s.bounds_rect, s.content_r, rad, th.surface, true)
	paint_header(s, &cc, cfg, text, th, rad)
	paint_footer(s, &cc, cfg, text, th, rad)
	panel_border(&cc, s.bounds_rect, rad, th.border, border_bottom_of(th))
	return s.content_r, true
}

compute_geometry :: proc(s: ^State, cfg: Config, canvas_w: i32, canvas_h: i32, text: ui.Text_Iface, th: theme.Theme) {
	s.cfg = cfg
	fs := font_size_of(th)
	pad_h := max(8, th.pad)
	pad_v := max(4, th.pad / 2)
	section_gap := max(6, th.gap)
	normal := ui.Text_Style{size_px = fs}
	bold := ui.Text_Style{size_px = fs, bold = true}
	_, line_n := metrics_of(text, normal)
	_, line_b := metrics_of(text, bold)
	line_h := max(line_n, line_b)
	if line_h <= 0 {
		line_h = fs * 6 / 5
	}
	row_h := max(24, sat_add(line_h, 2 * pad_v))
	header_h := max(32, sat_add(sat_add(line_h, 2 * pad_v), 6))
	has_footer := len(cfg.primary_label) > 0 || len(cfg.secondary_label) > 0
	footer_h: i32 = 0
	if has_footer {
		footer_h = sat_add(row_h, 2 * pad_v)
	}
	desired_w := cfg.width if cfg.width > 0 else DEFAULT_WIDTH
	desired_h := cfg.height if cfg.height > 0 else DEFAULT_HEIGHT
	margin_x := edge_margin(canvas_w)
	margin_y := edge_margin(canvas_h)
	avail_w := canvas_w if canvas_w <= 2 * margin_x else sat_sub(canvas_w, 2 * margin_x)
	avail_h := canvas_h if canvas_h <= 2 * margin_y else sat_sub(canvas_h, 2 * margin_y)
	w := max(0, min(desired_w, max(0, avail_w)))
	h := max(0, min(desired_h, max(0, avail_h)))
	x := clamp_axis(sat_sub(canvas_w, w) / 2, w, canvas_w, margin_x)
	y := clamp_axis(sat_sub(canvas_h, h) / 2, h, canvas_h, margin_y)
	s.bounds_rect = {x, y, w, h}
	inner_w := max(0, sat_sub(w, 2))
	header_h = min(header_h, h)
	s.header_rect = {sat_add(x, 1), sat_add(y, 1), inner_w, max(0, sat_sub(header_h, 1))}
	if has_footer {
		footer_h = min(footer_h, max(0, sat_sub(h, header_h)))
		fy := sat_sub(sat_sub(sat_add(y, h), 1), footer_h)
		s.footer_rect = {sat_add(x, 1), fy, inner_w, footer_h}
	} else {
		s.footer_rect = {sat_add(x, 1), sat_add(y, h), inner_w, 0}
	}
	place_content(s, cfg, pad_h, pad_v, section_gap, has_footer)
	place_close(s, cfg)
	place_footer_buttons(s, cfg, text, th, pad_h, pad_v, row_h, has_footer)
	if s.focus == .None || !target_available(cfg, s.focus) {
		s.focus = default_focus(cfg)
	}
	s.geom_valid = true
}

place_content :: proc(s: ^State, cfg: Config, pad_h: i32, pad_v: i32, section_gap: i32, has_footer: bool) {
	_ = cfg
	b := s.bounds_rect
	top := sat_add(sat_add(s.header_rect.y, s.header_rect.h), section_gap)
	limit := sat_sub(sat_sub(sat_add(b.y, b.h), 1), pad_v)
	if has_footer {
		limit = sat_sub(s.footer_rect.y, section_gap)
	}
	if top < b.y {
		top = b.y
	}
	bottom_lim := sat_add(b.y, b.h)
	if top > bottom_lim {
		top = bottom_lim
	}
	if limit < b.y {
		limit = b.y
	}
	if limit > bottom_lim {
		limit = bottom_lim
	}
	cw := max(0, sat_sub(sat_sub(b.w, 2), 2 * pad_h))
	ch := max(0, sat_sub(limit, top))
	s.content_r = {sat_add(sat_add(b.x, 1), pad_h), top, cw, ch}
}

place_close :: proc(s: ^State, cfg: Config) {
	s.close_r = {}
	if !cfg.show_close || s.header_rect.w <= 0 || s.header_rect.h <= 0 {
		return
	}
	size := min(28, max(0, sat_sub(s.header_rect.h, 8)))
	if size <= 0 {
		size = s.header_rect.h
	}
	right := sat_sub(sat_sub(sat_add(s.bounds_rect.x, s.bounds_rect.w), 1), 4)
	r := canvas.Rect{sat_sub(right, size), sat_add(s.header_rect.y, max(0, (s.header_rect.h - size) / 2)), size, size}
	s.close_r = canvas.intersect(r, s.bounds_rect)
}

place_footer_buttons :: proc(s: ^State, cfg: Config, text: ui.Text_Iface, th: theme.Theme, pad_h: i32, pad_v: i32, row_h: i32, has_footer: bool) {
	s.primary_r = {}
	s.secondary_r = {}
	s.has_primary = false
	s.has_secondary = false
	if !has_footer || s.footer_rect.h <= 0 {
		return
	}
	fs := font_size_of(th)
	btn_gap := max(6, th.gap)
	btn_h := min(row_h, max(0, sat_sub(s.footer_rect.h, 2 * pad_v)))
	if btn_h <= 0 {
		btn_h = min(row_h, s.footer_rect.h)
	}
	by := sat_add(s.footer_rect.y, max(0, (s.footer_rect.h - btn_h) / 2))
	inner_w := max(0, sat_sub(sat_sub(s.bounds_rect.w, 2), 2 * pad_h))
	bold := ui.Text_Style{size_px = fs, bold = true}
	normal := ui.Text_Style{size_px = fs}
	pref_p := sat_add(measure_w(text, cfg.primary_label, bold), 2 * pad_h)
	pref_s := sat_add(measure_w(text, cfg.secondary_label, normal), 2 * pad_h)
	has_p := len(cfg.primary_label) > 0
	has_s := len(cfg.secondary_label) > 0
	pw: i32
	sw: i32
	if has_p && has_s {
		pw = min(pref_p, inner_w)
		sw = min(pref_s, max(0, sat_sub(sat_sub(inner_w, pw), btn_gap)))
	} else if has_p {
		pw = min(pref_p, inner_w)
	} else if has_s {
		sw = min(pref_s, inner_w)
	}
	right_edge := sat_sub(sat_sub(sat_add(s.bounds_rect.x, s.bounds_rect.w), 1), pad_h)
	if has_p && pw > 0 {
		s.primary_r = canvas.intersect({sat_sub(right_edge, pw), by, pw, btn_h}, s.bounds_rect)
	}
	if has_s && sw > 0 {
		s_right := right_edge
		if has_p && pw > 0 {
			s_right = sat_sub(s.primary_r.x, btn_gap)
		}
		s.secondary_r = canvas.intersect({sat_sub(s_right, sw), by, sw, btn_h}, s.bounds_rect)
	}
	s.has_primary = s.primary_r.w > 0 && s.primary_r.h > 0
	s.has_secondary = s.secondary_r.w > 0 && s.secondary_r.h > 0
}

paint_header :: proc(s: ^State, c: ^canvas.Canvas, cfg: Config, text: ui.Text_Iface, th: theme.Theme, rad: i32) {
	if s.header_rect.w <= 0 || s.header_rect.h <= 0 {
		return
	}
	draw_horizontal_rule(c, s.bounds_rect, sat_add(s.header_rect.y, s.header_rect.h), rad, th.border)
	if cfg.show_close && s.close_r.w > 0 && s.close_r.h > 0 {
		paint_close_button(s, c, th, text)
	}
	if len(cfg.title) == 0 {
		return
	}
	pad_h := max(8, th.pad)
	bold := ui.Text_Style{size_px = font_size_of(th), bold = true}
	ascent, line_h := metrics_of(text, bold)
	avail_w := sat_sub(s.header_rect.w, 2 * pad_h)
	if cfg.show_close && s.close_r.w > 0 {
		gap := max(6, th.gap)
		avail_w = sat_sub(avail_w, sat_add(s.close_r.w, gap))
	}
	avail_w = max(0, avail_w)
	tw := measure_w(text, cfg.title, bold)
	draw_w := min(tw, avail_w)
	tx := sat_add(s.header_rect.x, sat_add(pad_h, max(0, (avail_w - draw_w) / 2)))
	base := baseline_in(s.header_rect.y, s.header_rect.h, ascent, line_h)
	draw_line(c, text, cfg.title, tx, base, bold, th.text, avail_w)
}

draw_horizontal_rule :: proc(c: ^canvas.Canvas, bounds: canvas.Rect, y: i32, rad: i32, color: canvas.Color) {
	if bounds.w <= 2 || y < bounds.y || y >= sat_add(bounds.y, bounds.h) {
		return
	}
	x0 := sat_add(bounds.x, sat_add(1, rad))
	x1 := sat_sub(sat_sub(sat_add(bounds.x, bounds.w), 1), rad)
	if x1 < x0 {
		return
	}
	canvas.stroke_line(c, f32(x0), f32(y) - 0.5, f32(x1), f32(y) - 0.5, 1, color)
}

paint_footer :: proc(s: ^State, c: ^canvas.Canvas, cfg: Config, text: ui.Text_Iface, th: theme.Theme, rad: i32) {
	if s.footer_rect.h <= 0 || s.footer_rect.w <= 0 {
		return
	}
	draw_horizontal_rule(c, s.bounds_rect, s.footer_rect.y, rad, th.border)
	if s.has_secondary {
		paint_footer_button(s, c, s.secondary_r, cfg.secondary_label, false, cfg, text, th)
	}
	if s.has_primary {
		paint_footer_button(s, c, s.primary_r, cfg.primary_label, true, cfg, text, th)
	}
}

// danger_*_of resolve the Danger tokens with the same
// fallbacks as onaz:ui buttons: surface / text / border.
danger_bg_of :: proc(th: theme.Theme) -> canvas.Color {
	if u32(th.danger_bg) != 0 {
		return th.danger_bg
	}
	return th.surface
}

danger_text_of :: proc(th: theme.Theme) -> canvas.Color {
	if u32(th.danger_text) != 0 {
		return th.danger_text
	}
	return th.text
}

danger_border_of :: proc(th: theme.Theme) -> canvas.Color {
	if u32(th.danger_border) != 0 {
		return th.danger_border
	}
	return th.border
}

primary_fill :: proc(cfg: Config, th: theme.Theme, pressed: bool, hovered: bool) -> canvas.Color {
	fill := th.accent
	if cfg.danger_primary {
		fill = danger_bg_of(th)
	}
	if pressed {
		return shade(fill, 85, 100)
	}
	if hovered {
		return tint(fill, 10)
	}
	return fill
}

paint_footer_button :: proc(s: ^State, c: ^canvas.Canvas, rect: canvas.Rect, label: string, primary: bool, cfg: Config, text: ui.Text_Iface, th: theme.Theme) {
	if rect.w <= 0 || rect.h <= 0 {
		return
	}
	tgt := Target.Primary if primary else Target.Secondary
	hovered := s.ptr_valid && point_in(rect, s.ptr_x, s.ptr_y)
	pressed := s.arm == tgt
	focused := s.focus == tgt
	rad := radius_for(rect, th)
	fill := th.surface
	ink := th.text
	if primary {
		fill = primary_fill(cfg, th, pressed, hovered)
		if cfg.danger_primary {
			ink = danger_text_of(th)
		} else {
			ink = th.accent_text
		}
	} else if pressed {
		fill = th.pressed
	} else if hovered {
		fill = th.hover
	}
	canvas.fill_rounded_rect(c, rect, rad, fill)
	if primary {
		if cfg.danger_primary {
			main := danger_border_of(th)
			panel_border(c, rect, rad, main, shade(main, 85, 100))
		} else {
			panel_border(c, rect, rad, fill, shade(fill, 3, 4))
		}
	} else {
		main := th.border
		bottom := border_bottom_of(th)
		if pressed {
			main = bottom
		}
		panel_border(c, rect, rad, main, bottom)
	}
	if focused {
		draw_focus_ring(c, rect, rad, fill, primary, th)
	}
	style := ui.Text_Style{size_px = font_size_of(th), bold = primary}
	ascent, line_h := metrics_of(text, style)
	pad_h := max(8, th.pad)
	w := measure_w(text, label, style)
	tx := sat_add(rect.x, max(pad_h, (rect.w - w) / 2))
	base := baseline_in(rect.y, rect.h, ascent, line_h)
	draw_line(c, text, label, tx, base, style, ink, max(0, sat_sub(rect.w, 2 * pad_h)))
}

paint_close_button :: proc(s: ^State, c: ^canvas.Canvas, th: theme.Theme, text: ui.Text_Iface) {
	rect := s.close_r
	if rect.w <= 0 || rect.h <= 0 {
		return
	}
	hovered := s.ptr_valid && point_in(rect, s.ptr_x, s.ptr_y)
	pressed := s.arm == .Close
	rad := min(radius_for(rect, th), min(rect.w, rect.h) / 2)
	if pressed {
		canvas.fill_rounded_rect(c, rect, rad, th.pressed)
	} else if hovered {
		canvas.fill_rounded_rect(c, rect, rad, th.hover)
	}
	if s.focus == .Close {
		fill := th.surface
		if pressed {
			fill = th.pressed
		} else if hovered {
			fill = th.hover
		}
		draw_focus_ring(c, rect, rad, fill, false, th)
	}
	style := ui.Text_Style{size_px = font_size_of(th)}
	ascent, line_h := metrics_of(text, style)
	w := measure_w(text, "×", style)
	tx := sat_add(rect.x, max(0, (rect.w - w) / 2))
	base := baseline_in(rect.y, rect.h, ascent, line_h)
	ink := th.text if hovered || pressed else th.muted
	draw_line(c, text, "×", tx, base, style, ink, rect.w)
}
