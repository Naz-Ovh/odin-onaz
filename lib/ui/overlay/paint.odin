// Painting and geometry for overlay controls. draw() recomputes
// geometry from the Config supplied that frame, stores it in
// State for input() hit-testing, and paints the panel clipped
// by the caller's canvas clip (the caller repaints the base UI
// first every frame while open). Style follows the shared
// Precision Compact tokens in theme.Theme: flat panels, crisp
// 1px border with darker bottom tone, subtle state fills,
// emerald accent for primary/check/selection derivations. Each
// translucent fill is composited exactly once per draw.
package overlay

import "onaz:gfx/canvas"
import ui "onaz:ui"
import theme "onaz:ui/theme"

// draw paints the open overlay onto c (by value; the pixel slice
// is shared) and updates the geometry input() hit-tests against.
// Returns false when closed or when text/canvas are unusable.
draw :: proc(s: ^State, c: canvas.Canvas, cfg: Config, text: ui.Text_Iface, th: theme.Theme) -> bool {
	if s == nil || !s.open {
		return false
	}
	if text.measure == nil || text.draw == nil || text.metrics == nil {
		return false
	}
	if c.width <= 0 || c.height <= 0 || len(c.pixels) == 0 {
		return false
	}
	cc := c
	s.scale = cfg_scale(cfg)
	s.kind = cfg.kind
	if is_list_kind(s.kind) {
		s.menu_items = cfg.menu_items
		s.item_count = cfg_item_count(cfg)
	} else {
		s.menu_items = nil
		s.item_count = len(cfg.items)
	}
	if is_list_kind(s.kind) {
		return draw_menu(s, &cc, cfg, text, th)
	}
	return draw_info_panel(s, &cc, cfg, text, th)
}

// cfg_scale resolves the panel frame scale (permille):
// an explicit Config.scale wins, then the shortcut context's
// frame scale, else 1000 (1x, the shipped look).
cfg_scale :: proc(cfg: Config) -> i32 {
	if cfg.scale > 0 {
		return cfg.scale
	}
	if cfg.shortcut_ctx != nil {
		if sc := ui.scale_of(cfg.shortcut_ctx); sc > 0 {
			return sc
		}
	}
	return 1000
}

// spx converts logical pixels to device pixels at permille
// scale sc (ui.scale_at for a bare scale), minimum 1.
spx :: proc(sc: i32, logical: i32) -> i32 {
	return ui.scale_at(sc, logical)
}

// edge_margin_sc is the canvas-edge inset at frame scale.
edge_margin_sc :: proc(span: i32, sc: i32) -> i32 {
	m := spx(sc, EDGE_MARGIN)
	return m if span > 2 * m else 0
}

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
	hi := span - margin - size
	if hi < margin {
		return margin
	}
	return min(max(v, margin), hi)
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

measure_w :: proc(text: ui.Text_Iface, str: string, style: ui.Text_Style) -> i32 {
	if len(str) == 0 {
		return 0
	}
	w, _, err := text.measure(text.ctx, str, style)
	if err != nil || w < 0 {
		return 0
	}
	return w
}

metrics_of :: proc(text: ui.Text_Iface, style: ui.Text_Style) -> (ascent: i32, line_h: i32) {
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

// prev_rune_start steps one UTF-8 rune back from end (valid
// input assumed; stray bytes step one byte).
prev_rune_start :: proc(str: string, end: int) -> int {
	if end <= 0 {
		return 0
	}
	i := end - 1
	for i > 0 && (str[i] & 0xc0) == 0x80 {
		i -= 1
	}
	return i
}

// draw_line_ellipsized draws str within max_w on one line,
// trimming trailing runes and appending "…" when the full
// string does not fit, so long menu labels never overflow
// the shortcut column. When even "…" does not fit, the
// clipped prefix is drawn without a glyph.
draw_line_ellipsized :: proc(c: ^canvas.Canvas, text: ui.Text_Iface, str: string, x: i32, baseline: i32, style: ui.Text_Style, color: canvas.Color, max_w: i32) {
	if len(str) == 0 || max_w <= 0 {
		return
	}
	if measure_w(text, str, style) <= max_w {
		draw_line(c, text, str, x, baseline, style, color, max_w)
		return
	}
	ew := measure_w(text, "…", style)
	if ew <= 0 || ew > max_w {
		draw_line(c, text, str, x, baseline, style, color, max_w)
		return
	}
	end := len(str)
	for end > 0 {
		if sat_add(measure_w(text, str[:end], style), ew) <= max_w {
			break
		}
		end = prev_rune_start(str, end)
	}
	if end > 0 {
		draw_line(c, text, str[:end], x, baseline, style, color, max_w)
	}
	pw := measure_w(text, str[:end], style)
	draw_line(c, text, "…", sat_add(x, pw), baseline, style, color, sat_sub(max_w, pw))
}

// panel_border strokes the crisp continuous border inside
// rect with a slightly darker bottom-edge tone. Flat: no bevel,
// inner line, or shadow.
panel_border :: proc(c: ^canvas.Canvas, rect: canvas.Rect, radius: i32, main: canvas.Color, bottom: canvas.Color, th: theme.Theme, bw: i32 = 1) {
	_ = th
	if rect.w <= 0 || rect.h <= 0 || rect.w <= 2 * radius {
		canvas.stroke_rounded_rect(c, rect, radius, bw, main)
		return
	}
	canvas.stroke_rounded_rect(c, rect, radius, bw, main)
	if bottom != main {
		y := f32(rect.y + rect.h) - f32(bw) * 0.5
		canvas.stroke_line(c, f32(rect.x + radius), y, f32(rect.x + rect.w - bw - radius), y, f32(bw), bottom)
	}
}

// draw_focus_ring strokes the ring outside a button.
draw_focus_ring :: proc(c: ^canvas.Canvas, rect: canvas.Rect, radius: i32, fill: canvas.Color, primary: bool, th: theme.Theme, sc: i32 = 1000) {
	ring := ui.panel_focus_ring(th, rect, radius, fill, primary, sc)
	canvas.stroke_rounded_rect(c, ring.rect, ring.radius, ring.width, ring.color)
}

paint_action_button :: proc(c: ^canvas.Canvas, rect: canvas.Rect, label: string, primary: bool, focused: bool, pressed: bool, hovered: bool, th: theme.Theme, text: ui.Text_Iface, sc: i32 = 1000) {
	if rect.w <= 0 || rect.h <= 0 {
		return
	}
	thc := th
	radius := spx(sc, max(0, th.radius))
	look := ui.panel_button_look(th, primary, false, pressed, hovered)
	ui.draw_shadow(c, rect, radius, spx(sc, ui.SHADOW_LIFT_Y), spx(sc, ui.SHADOW_LIFT_BLUR), thc.shadow_lift)
	canvas.fill_rounded_rect(c, rect, radius, look.fill)
	panel_border(c, rect, radius, look.border, look.bottom, th, spx(sc, ui.BORDER_W))
	if focused {
		draw_focus_ring(c, rect, radius, look.fill, primary, th, sc)
	}
	style := ui.Text_Style{size_px = spx(sc, th.font_size), weight = ui.BUTTON_WEIGHT}
	ascent, line_h := metrics_of(text, style)
	w := measure_w(text, label, style)
	pad_h := spx(sc, ui.BUTTON_PAD_X)
	tx := rect.x + max(pad_h, (rect.w - w) / 2)
	base := baseline_in(rect.y, rect.h, ascent, line_h)
	draw_line(c, text, label, tx, base, style, look.ink, max(0, rect.w - 2 * pad_h))
}

// Wrap_Scanner walks body text line by line with no allocation;
// lines are slices of the caller's string.
Wrap_Scanner :: struct {
	body: string,
	pos:  int,
}

wrap_next_line :: proc(sc: ^Wrap_Scanner, text: ui.Text_Iface, style: ui.Text_Style, max_w: i32) -> (string, bool) {
	body := sc.body
	for sc.pos < len(body) && (body[sc.pos] == ' ' || body[sc.pos] == '\n') {
		sc.pos += 1
	}
	if sc.pos >= len(body) {
		return "", false
	}
	start := sc.pos
	end := start
	i := start
	for i < len(body) {
		ws := i
		for ws < len(body) && body[ws] == ' ' {
			ws += 1
		}
		if ws >= len(body) {
			i = ws
			break
		}
		if body[ws] == '\n' {
			i = ws
			break
		}
		we := ws
		for we < len(body) && body[we] != ' ' && body[we] != '\n' {
			we += 1
		}
		if end > start && measure_w(text, body[start:we], style) > max_w {
			break
		}
		end = we
		i = we
		if we < len(body) && body[we] == '\n' {
			break
		}
	}
	sc.pos = i
	if sc.pos < len(body) && body[sc.pos] == '\n' {
		sc.pos += 1
	}
	return body[start:end], true
}

wrapped_line_count :: proc(body: string, text: ui.Text_Iface, style: ui.Text_Style, max_w: i32, cap: int) -> int {
	sc := Wrap_Scanner{body = body}
	n := 0
	for n < cap {
		if _, ok := wrap_next_line(&sc, text, style, max_w); !ok {
			break
		}
		n += 1
	}
	return n
}

// backdrop_color is the theme backdrop, or a wash of the theme bg when
// unset; composited once per draw.
backdrop_color :: proc(th: theme.Theme) -> canvas.Color {
	if u32(th.backdrop) != 0 {
		return th.backdrop
	}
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

anchored_y :: proc(anchor: canvas.Rect, h: i32, canvas_h: i32, margin: i32, gap: i32 = MENU_GAP) -> i32 {
	y := sat_add(sat_add(anchor.y, anchor.h), gap)
	if y + h > canvas_h - margin {
		above := sat_sub(anchor.y, sat_add(gap, h))
		if above >= margin {
			y = above
		}
	}
	return clamp_axis(y, h, canvas_h, margin)
}

draw_menu :: proc(s: ^State, c: ^canvas.Canvas, cfg: Config, text: ui.Text_Iface, th: theme.Theme) -> bool {
	sc := s.scale
	if sc <= 0 {
		sc = cfg_scale(cfg)
		s.scale = sc
	}
	// Every metric follows the frame scale exactly like base widgets.
	m := menu_look(th, sc, text)
	s.row_h = m.row_h
	s.sep_h = m.sep_h
	check_w := menu_check_col(s.menu_items, sc, m.gap)
	margin_x := edge_margin_sc(c.width, sc)
	margin_y := edge_margin_sc(c.height, sc)
	avail_h: i32 = 0
	if c.height > 2 * margin_y {
		avail_h = c.height - 2*margin_y - 2*m.inset
	}
	if s.highlight >= 0 {
		s.highlight = clamp_int(s.highlight, 0, max(0, s.item_count - 1))
		if !item_selectable(s, s.highlight) {
			s.highlight = nearest_selectable(s, s.highlight)
		}
	}
	// Size the visible window to the space available on
	// screen (canvas height minus edge margins); overflow
	// scrolls. The scrollbar lane then reserves its width
	// inside the panel so rows never paint under it.
	vis := menu_window_fit(s, m.row_h, avail_h)
	h := menu_panel_height(s, m.row_h)
	visible_h := max(0, sat_sub(h, 2 * m.inset))
	lane_w := spx(sc, menu_lane_w(menu_total_height(s, m.row_h), visible_h, th))
	content_w := menu_content_width(cfg, text, m.style, sc)
	desired_w := sat_add(sat_add(content_w, check_w), sat_add(2 * m.pad_h, 2 * m.inset))
	desired_w = max(desired_w, max(max(0, s.anchor.w), 0 if s.kind == .Select else spx(sc, MENU_MIN_W)))
	desired_w = sat_add(desired_w, lane_w)
	w := desired_w
	if c.width > 2 * margin_x {
		w = min(w, c.width - 2 * margin_x)
	} else {
		w = c.width
	}
	w = max(0, w)
	if lane_w > 0 && w <= lane_w + 2 * m.inset {
		lane_w = 0
	}
	x: i32
	y: i32
	if s.kind == .Context_Menu {
		// Point-anchored: top-left at the pointer, flipping
		// left/up when the panel would leave the canvas.
		x = s.anchor.x
		if sat_add(x, w) > sat_sub(c.width, margin_x) {
			x = sat_sub(s.anchor.x, w)
		}
		y = s.anchor.y
		if sat_add(y, h) > sat_sub(c.height, margin_y) {
			y = sat_sub(s.anchor.y, h)
		}
		x = clamp_axis(x, w, c.width, margin_x)
		y = clamp_axis(y, h, c.height, margin_y)
	} else {
		x = clamp_axis(s.anchor.x, w, c.width, margin_x)
		y = anchored_y(s.anchor, h, c.height, margin_y, spx(sc, MENU_GAP))
	}
	rect := canvas.Rect{x, y, w, h}
	s.bounds_rect = rect
	s.row0 = canvas.Rect{sat_add(rect.x, m.inset), sat_add(rect.y, m.inset), max(0, sat_sub(sat_sub(rect.w, 2 * m.inset), lane_w)), m.row_h}
	s.geom_valid = true
	ui.draw_pop_shadow(c, rect, m.radius, sc, th.shadow_pop, th.shadow_pop_near)
	canvas.fill_rounded_rect(c, rect, m.radius, m.bg)
	paint_menu_rows(s, c, vis, chosen_row(s, cfg), m, th)
	paint_menu_items(s, c, cfg, text, th, vis, check_w, m)
	if lane_w > 0 {
		paint_menu_scrollbar(s, c, th)
	} else {
		s.sb_lane = {}
		s.sb_thumb = {}
	}
	panel_border(c, rect, m.radius, th.border, th.border, th, spx(sc, ui.BORDER_W))
	draw_submenus(s, c, cfg, text, th)
	return true
}

// Info_Layout is the measured geometry of a Popover/Popup
// panel: labels, panel size, wrapped line count and metrics,
// computed once per draw before anything is placed or painted.
Info_Layout :: struct {
	is_popup: bool,
	bw:       i32,
	act_gap:  i32,
	pad_h:    i32,
	pad_y:    i32,
	gap:      i32,
	btn_gap:  i32, // between the two action buttons
	radius:   i32,
	row_h:    i32,
	btn_pad:  i32,
	title:    ui.Text_Style,
	body_ink: canvas.Color,
	bg:       canvas.Color,
	w:        i32,
	h:        i32,
	inner_w:  i32,
	lines:    int,
	title_h:  i32,
	bw0_pref: i32,
	bw1_pref: i32,
	label0:   string,
	label1:   string,
	ascent_n: i32,
	line_n:   i32,
	ascent_b: i32,
	line_b:   i32,
	margin_x: i32,
	margin_y: i32,
}

info_labels :: proc(s: ^State, cfg: Config) -> (string, string) {
	label0 := "Dismiss"
	label1 := ""
	if s.kind == .Popup {
		label0 = "Cancel"
		label1 = cfg.confirm
		if len(label1) == 0 {
			label1 = "OK"
		}
	} else if len(cfg.confirm) > 0 {
		label0 = cfg.confirm
	}
	return label0, label1
}

info_layout :: proc(s: ^State, c: ^canvas.Canvas, cfg: Config, text: ui.Text_Iface, th: theme.Theme) -> Info_Layout {
	lay: Info_Layout
	sc := s.scale
	if sc <= 0 {
		sc = cfg_scale(cfg)
		s.scale = sc
	}
	lay.is_popup = s.kind == .Popup
	lay.bw = spx(sc, ui.BORDER_W)
	thc := th
	// A popup is a dialog; a popover is a small card beside its anchor.
	lay.act_gap = spx(sc, POPUP_ACTION_GAP if lay.is_popup else ACTION_GAP)
	lay.pad_h = spx(sc, POPUP_PAD if lay.is_popup else ui.CARD_PAD)
	lay.pad_y = lay.pad_h
	lay.gap = spx(sc, POPUP_TITLE_GAP if lay.is_popup else max(0, th.gap))
	lay.btn_gap = spx(sc, max(0, th.gap))
	lay.radius = spx(sc, theme.dialog_radius_of(&thc) if lay.is_popup else theme.radius_l_of(&thc))
	lay.bg = theme.dialog_bg_of(&thc) if lay.is_popup else theme.menu_bg_of(&thc)
	lay.body_ink = th.muted if lay.is_popup else th.text
	lay.btn_pad = spx(sc, ui.BUTTON_PAD_X)
	normal := ui.Text_Style{size_px = spx(sc, th.font_size)}
	button := ui.Text_Style{size_px = normal.size_px, weight = ui.BUTTON_WEIGHT}
	lay.title = {size_px = spx(sc, th.font_size + (POPUP_TITLE_GROW if lay.is_popup else 0)), bold = true}
	lay.ascent_n, lay.line_n = metrics_of(text, normal)
	lay.ascent_b, lay.line_b = metrics_of(text, lay.title)
	lay.row_h = max(spx(sc, ui.BUTTON_H), lay.line_n)
	lay.label0, lay.label1 = info_labels(s, cfg)
	lay.bw0_pref = sat_add(measure_w(text, lay.label0, button), 2 * lay.btn_pad)
	if lay.is_popup {
		lay.bw1_pref = sat_add(measure_w(text, lay.label1, button), 2 * lay.btn_pad)
	}
	title_w: i32 = 0
	if len(cfg.title) > 0 {
		title_w = measure_w(text, cfg.title, lay.title)
	}
	body_single: i32 = 0
	if len(cfg.body) > 0 {
		body_single = min(measure_w(text, cfg.body, normal), spx(sc, 300))
	}
	buttons_w := lay.bw0_pref
	if lay.is_popup {
		buttons_w = sat_add(sat_add(lay.bw0_pref, lay.btn_gap), lay.bw1_pref)
	}
	content_w := max(max(title_w, body_single), buttons_w)
	desired_w := sat_add(content_w, sat_add(2 * lay.pad_h, 2 * lay.bw))
	if !lay.is_popup {
		desired_w = max(desired_w, max(0, s.anchor.w))
	}
	lay.margin_x = edge_margin_sc(c.width, sc)
	lay.margin_y = edge_margin_sc(c.height, sc)
	w := desired_w
	if c.width > 2 * lay.margin_x {
		w = min(w, c.width - 2 * lay.margin_x)
	} else {
		w = c.width
	}
	lay.w = max(0, w)
	lay.inner_w = max(0, sat_sub(sat_sub(lay.w, 2 * lay.bw), 2 * lay.pad_h))
	if len(cfg.body) > 0 {
		lay.lines = wrapped_line_count(cfg.body, text, normal, lay.inner_w, MAX_BODY_LINES)
	}
	if len(cfg.title) > 0 {
		lay.title_h = lay.line_b
	}
	lay.lines = fit_info_lines(lay, c)
	lay.h = info_height(lay)
	return lay
}

// fit_info_lines caps the wrapped body lines to the canvas
// height left after the fixed title and action rows.
fit_info_lines :: proc(lay: Info_Layout, c: ^canvas.Canvas) -> int {
	lines := lay.lines
	if c.height > 2 * lay.margin_y && lay.line_n > 0 {
		fixed_h := sat_add(sat_add(2 * lay.bw, sat_add(2 * lay.pad_y, lay.row_h)), lay.title_h)
		if lay.title_h > 0 {
			fixed_h = sat_add(fixed_h, lay.gap)
		}
		if lay.title_h > 0 || lines > 0 {
			fixed_h = sat_add(fixed_h, lay.act_gap)
		}
		avail := c.height - 2*lay.margin_y - fixed_h
		fit := 0
		if avail > 0 {
			fit = int(avail / lay.line_n)
		}
		lines = min(lines, fit)
	}
	return lines
}

info_height :: proc(lay: Info_Layout) -> i32 {
	content_h := sat_add(sat_add(2 * lay.bw, sat_add(2 * lay.pad_y, lay.row_h)), lay.title_h)
	if lay.title_h > 0 {
		content_h = sat_add(content_h, lay.gap)
	}
	if lay.lines > 0 {
		if lay.title_h == 0 {
			content_h = sat_add(content_h, lay.gap)
		}
		content_h = sat_add(content_h, i32(lay.lines) * lay.line_n)
	}
	if lay.title_h > 0 || lay.lines > 0 {
		content_h = sat_add(content_h, lay.act_gap)
	}
	return content_h
}

// place_info_buttons stores the action rects inside rect.
// Actions sit inside the panel's right inset; the popover's
// single button uses bw0 (using bw1=0 here once put it
// outside the panel).
place_info_buttons :: proc(s: ^State, rect: canvas.Rect, lay: Info_Layout) {
	s.has_btn1 = lay.is_popup
	btn_h := lay.row_h
	by := sat_sub(sat_sub(sat_add(rect.y, rect.h), lay.bw), sat_add(lay.pad_y, btn_h))
	bw1 := min(lay.bw1_pref, lay.inner_w)
	bw0 := min(lay.bw0_pref, lay.inner_w)
	if lay.is_popup {
		bw0 = min(bw0, max(0, sat_sub(lay.inner_w, sat_add(bw1, lay.btn_gap))))
	}
	right_edge := sat_sub(sat_add(rect.x, rect.w), sat_add(lay.bw, lay.pad_h))
	if lay.is_popup {
		s.btn1 = canvas.Rect{sat_sub(right_edge, bw1), by, bw1, btn_h}
		s.btn0 = canvas.Rect{sat_sub(sat_sub(right_edge, bw1), sat_add(bw0, lay.btn_gap)), by, bw0, btn_h}
	} else {
		s.btn0 = canvas.Rect{sat_sub(right_edge, bw0), by, bw0, btn_h}
		s.btn1 = {}
	}
}

paint_info_text :: proc(s: ^State, c: ^canvas.Canvas, cfg: Config, text: ui.Text_Iface, th: theme.Theme, lay: Info_Layout, rect: canvas.Rect) {
	sc := s.scale
	if sc <= 0 {
		sc = 1000
	}
	normal := ui.Text_Style{size_px = spx(sc, th.font_size)}
	inner_x := sat_add(rect.x, sat_add(lay.bw, lay.pad_h))
	cur_y := sat_add(rect.y, sat_add(lay.bw, lay.pad_y))
	if lay.title_h > 0 {
		base := baseline_in(cur_y, lay.title_h, lay.ascent_b, lay.line_b)
		draw_line(c, text, cfg.title, inner_x, base, lay.title, th.text, lay.inner_w)
		cur_y = sat_add(cur_y, sat_add(lay.title_h, lay.gap))
	}
	if lay.lines > 0 {
		sc := Wrap_Scanner{body = cfg.body}
		for _ in 0..<lay.lines {
			line, ok := wrap_next_line(&sc, text, normal, lay.inner_w)
			if !ok {
				break
			}
			base := baseline_in(cur_y, lay.line_n, lay.ascent_n, lay.line_n)
			draw_line(c, text, line, inner_x, base, normal, lay.body_ink, lay.inner_w)
			cur_y = sat_add(cur_y, lay.line_n)
		}
	}
}

draw_info_panel :: proc(s: ^State, c: ^canvas.Canvas, cfg: Config, text: ui.Text_Iface, th: theme.Theme) -> bool {
	lay := info_layout(s, c, cfg, text, th)
	x: i32
	y: i32
	if lay.is_popup {
		canvas.fill_rect(c, {0, 0, c.width, c.height}, backdrop_color(th))
		x = clamp_axis((c.width - lay.w) / 2, lay.w, c.width, lay.margin_x)
		y = clamp_axis((c.height - lay.h) / 2, lay.h, c.height, lay.margin_y)
	} else {
		x = clamp_axis(s.anchor.x, lay.w, c.width, lay.margin_x)
		y = anchored_y(s.anchor, lay.h, c.height, lay.margin_y, spx(s.scale, MENU_GAP))
	}
	rect := canvas.Rect{x, y, lay.w, lay.h}
	s.bounds_rect = rect
	s.geom_valid = true
	place_info_buttons(s, rect, lay)
	ui.draw_pop_shadow(c, rect, lay.radius, s.scale, th.shadow_pop, th.shadow_pop_near)
	canvas.fill_rounded_rect(c, rect, lay.radius, lay.bg)
	paint_info_text(s, c, cfg, text, th, lay, rect)
	paint_action_button(c, s.btn0, lay.label0, false, s.focus_act == 0, s.arm == .Action && s.arm_index == 0, s.hover_act == 0, th, text, s.scale)
	if lay.is_popup {
		paint_action_button(c, s.btn1, lay.label1, true, s.focus_act == 1, s.arm == .Action && s.arm_index == 1, s.hover_act == 1, th, text, s.scale)
	}
	panel_border(c, rect, lay.radius, th.border, th.border, th, lay.bw)
	return true
}
