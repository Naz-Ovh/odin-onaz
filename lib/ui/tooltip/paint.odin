// Painting and geometry for tooltips. draw() recomputes
// placement from the Config supplied that frame, stores it in
// State for bounds(), and paints the flat Precision Compact
// panel clipped by the caller's canvas clip (the caller
// repaints the base UI first every frame while visible).
// Style follows the shared theme.Theme tokens, as in overlay:
// flat panel in the tooltip colours, small radius, outlined only
// when it has the surface colour.
package tooltip

import "onaz:gfx/canvas"
import ui "onaz:ui"
import theme "onaz:ui/theme"

// draw paints the visible tooltip onto c (by value; the pixel
// slice is shared) and stores its bounds. It returns false
// when hidden, cfg.text is empty, or text/canvas are
// unusable. Placement centres on the requested side of
// cfg.anchor, flips to the opposite side when the preferred
// placement would leave the canvas (Auto: Top, falling back
// to Bottom), then clamps inside an EDGE_MARGIN margin.
draw :: proc(s: ^State, c: canvas.Canvas, cfg: Config, text: ui.Text_Iface, th: theme.Theme) -> bool {
	if s == nil || !s.visible {
		return false
	}
	if text.measure == nil || text.draw == nil || text.metrics == nil {
		return false
	}
	if c.width <= 0 || c.height <= 0 || len(c.pixels) == 0 {
		return false
	}
	if len(cfg.text) == 0 {
		return false
	}
	cc := c
	lay := tooltip_layout(&cc, cfg, text, th)
	placed, x, y := place_tooltip(cfg, lay, &cc)
	rect := canvas.Rect{x, y, lay.w, lay.h}
	s.bounds_rect = rect
	s.geom_valid = true
	s.placed_side = placed
	t := th
	bg := theme.tooltip_bg_of(&t)
	canvas.fill_rounded_rect(&cc, rect, lay.radius, bg)
	paint_tooltip_text(&cc, cfg, text, th, lay, rect)
	// A tooltip the colour of the surface needs an outline to be seen.
	if bg == th.surface {
		panel_border(&cc, rect, lay.radius, th.border, border_bottom_of(th), lay.bw)
	}
	return true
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

edge_margin :: proc(span: i32, sc: i32) -> i32 {
	m := ui.scale_at(sc, EDGE_MARGIN)
	return m if span > 2 * m else 0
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

// panel_border strokes the crisp continuous border inside
// rect with a slightly darker bottom-edge tone. Flat: no
// bevel, inner line, or shadow.
panel_border :: proc(c: ^canvas.Canvas, rect: canvas.Rect, radius: i32, main: canvas.Color, bottom: canvas.Color, bw: i32 = 1) {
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

// Wrap_Scanner walks tooltip text line by line with no
// allocation; lines are slices of the caller's string.
// Explicit newlines always break a line; words otherwise
// pack greedily up to max_w. A single word wider than max_w
// occupies its own line (draw_line clips it).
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

// longest_segment_w is the widest explicit-newline segment
// of body, so short multi-line tips do not size to the widest
// wrapped line the max_width cap would allow.
longest_segment_w :: proc(body: string, text: ui.Text_Iface, style: ui.Text_Style) -> i32 {
	best: i32 = 0
	start := 0
	for i := 0; i <= len(body); i += 1 {
		if i == len(body) || body[i] == '\n' {
			best = max(best, measure_w(text, body[start:i], style))
			start = i + 1
		}
	}
	return best
}

// Tooltip_Layout is the measured geometry of one draw:
// panel size, inner text width, wrapped line count and
// metrics, computed once before placement or painting.
Tooltip_Layout :: struct {
	scale:    i32, // permille
	bw:       i32,
	gap:      i32,
	pad_h:    i32,
	pad_v:    i32,
	radius:   i32,
	w:        i32,
	h:        i32,
	inner_w:  i32,
	lines:    int,
	ascent:   i32,
	text_h:   i32,
	line_h:   i32,
	margin_x: i32,
	margin_y: i32,
}

tooltip_layout :: proc(c: ^canvas.Canvas, cfg: Config, text: ui.Text_Iface, th: theme.Theme) -> Tooltip_Layout {
	lay: Tooltip_Layout
	t := th
	sc := cfg.scale if cfg.scale > 0 else 1000
	lay.scale = sc
	lay.bw = ui.scale_at(sc, ui.BORDER_W)
	lay.gap = ui.scale_at(sc, GAP)
	lay.pad_h = ui.scale_at(sc, TIP_PAD_X)
	lay.pad_v = ui.scale_at(sc, TIP_PAD_Y)
	lay.radius = ui.scale_at(sc, theme.radius_s_of(&t))
	style := ui.Text_Style{size_px = ui.scale_at(sc, th.font_size)}
	lay.ascent, lay.line_h = metrics_of(text, style)
	if lay.line_h <= 0 {
		lay.line_h = max(1, max(lay.ascent, style.size_px))
	}
	lay.text_h = lay.line_h
	lay.line_h = max(lay.line_h, ui.scale_at(sc, TIP_LINE_H))
	max_w := ui.scale_at(sc, cfg.max_width if cfg.max_width > 0 else DEFAULT_MAX_WIDTH)
	lay.margin_x = edge_margin(c.width, sc)
	lay.margin_y = edge_margin(c.height, sc)
	avail_w: i32 = c.width
	if c.width > 2 * lay.margin_x {
		avail_w = c.width - 2 * lay.margin_x
	}
	cap_w := min(max_w, avail_w)
	max_inner := max(0, sat_sub(sat_sub(cap_w, 2 * lay.pad_h), 2 * lay.bw))
	lay.inner_w = min(longest_segment_w(cfg.text, text, style), max_inner)
	lay.lines = wrapped_line_count(cfg.text, text, style, lay.inner_w, MAX_LINES)
	lay.lines = fit_tooltip_lines(lay, c)
	lay.w = sat_add(lay.inner_w, sat_add(2 * lay.pad_h, 2 * lay.bw))
	if lay.w > avail_w {
		lay.w = max(0, avail_w)
		lay.inner_w = max(0, sat_sub(sat_sub(lay.w, 2 * lay.pad_h), 2 * lay.bw))
	}
	lay.h = sat_add(2 * lay.bw, 2 * lay.pad_v)
	for _ in 0..<lay.lines {
		lay.h = sat_add(lay.h, lay.line_h)
	}
	return lay
}

// fit_tooltip_lines caps wrapped lines to MAX_LINES and to
// the canvas height left after padding and border.
fit_tooltip_lines :: proc(lay: Tooltip_Layout, c: ^canvas.Canvas) -> int {
	lines := lay.lines
	if lines > MAX_LINES {
		lines = MAX_LINES
	}
	avail_h: i32 = c.height
	if c.height > 2 * lay.margin_y {
		avail_h = c.height - 2 * lay.margin_y
	}
	fixed_h := sat_add(2 * lay.bw, 2 * lay.pad_v)
	fit := 0
	if avail_h > fixed_h && lay.line_h > 0 {
		fit = int((avail_h - fixed_h) / lay.line_h)
	}
	return min(lines, fit)
}

fits_below :: proc(y: i32, h: i32, canvas_h: i32, margin: i32) -> bool {
	return sat_add(y, h) <= sat_sub(canvas_h, margin)
}

fits_right :: proc(x: i32, w: i32, canvas_w: i32, margin: i32) -> bool {
	return sat_add(x, w) <= sat_sub(canvas_w, margin)
}

// place_tooltip resolves the requested side (flipping to the
// opposite side when the preferred placement would leave the
// canvas; Auto prefers Top) and clamps inside the margins.
// All arithmetic saturates, so extreme anchors cannot
// overflow; clamping then always lands inside the canvas.
place_tooltip :: proc(cfg: Config, lay: Tooltip_Layout, c: ^canvas.Canvas) -> (placed: Side, x: i32, y: i32) {
	a := cfg.anchor
	top_y := sat_sub(a.y, sat_add(lay.gap, lay.h))
	bottom_y := sat_add(sat_add(a.y, a.h), lay.gap)
	left_x := sat_sub(a.x, sat_add(lay.gap, lay.w))
	right_x := sat_add(sat_add(a.x, a.w), lay.gap)
	center_x := sat_add(a.x, sat_sub(a.w, lay.w) / 2)
	center_y := sat_add(a.y, sat_sub(a.h, lay.h) / 2)
	placed = cfg.side
	switch cfg.side {
	case .Auto, .Top:
		placed = .Top
		x, y = center_x, top_y
		if y < lay.margin_y && fits_below(bottom_y, lay.h, c.height, lay.margin_y) {
			placed, y = .Bottom, bottom_y
		}
	case .Bottom:
		x, y = center_x, bottom_y
		if !fits_below(y, lay.h, c.height, lay.margin_y) && top_y >= lay.margin_y {
			placed, y = .Top, top_y
		}
	case .Left:
		x, y = left_x, center_y
		if x < lay.margin_x && fits_right(right_x, lay.w, c.width, lay.margin_x) {
			placed, x = .Right, right_x
		}
	case .Right:
		x, y = right_x, center_y
		if !fits_right(x, lay.w, c.width, lay.margin_x) && left_x >= lay.margin_x {
			placed, x = .Left, left_x
		}
	}
	x = clamp_axis(x, lay.w, c.width, lay.margin_x)
	y = clamp_axis(y, lay.h, c.height, lay.margin_y)
	return placed, x, y
}

paint_tooltip_text :: proc(c: ^canvas.Canvas, cfg: Config, text: ui.Text_Iface, th: theme.Theme, lay: Tooltip_Layout, rect: canvas.Rect) {
	if lay.lines <= 0 || lay.inner_w <= 0 {
		return
	}
	style := ui.Text_Style{size_px = ui.scale_at(lay.scale, th.font_size)}
	inner_x := sat_add(rect.x, sat_add(lay.bw, lay.pad_h))
	cur_y := sat_add(rect.y, sat_add(lay.bw, lay.pad_v))
	sc := Wrap_Scanner{body = cfg.text}
	for _ in 0..<lay.lines {
		line, ok := wrap_next_line(&sc, text, style, lay.inner_w)
		if !ok {
			break
		}
		base := baseline_in(cur_y, lay.line_h, lay.ascent, lay.text_h)
		t := th
		draw_line(c, text, line, inner_x, base, style, theme.tooltip_text_of(&t), lay.inner_w)
		cur_y = sat_add(cur_y, lay.line_h)
	}
}
