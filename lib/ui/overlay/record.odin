// Display-list recording for overlay panels and select dropdowns,
// mirroring draw() in paint.odin and select_dropdown_draw() in select.odin.
package overlay

import "onaz:gfx/canvas"
import dl "onaz:gfx/display_list"
import ui "onaz:ui"
import "onaz:ui/motion"
import theme "onaz:ui/theme"

// record records the open overlay into l and updates hit geometry.
record :: proc(s: ^State, l: ^dl.List, width, height: i32, cfg: Config, text: ui.Text_Iface, th: theme.Theme, now_ns: u64 = 0) -> bool {
	if s == nil || !s.open || l == nil || !l.active {
		return false
	}
	if text.measure == nil || text.draw == nil || text.metrics == nil {
		return false
	}
	if width <= 0 || height <= 0 {
		return false
	}
	cc := canvas.Canvas{width = width, height = height}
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
		return record_menu(s, l, &cc, cfg, text, th, now_ns)
	}
	return record_info_panel(s, l, &cc, cfg, text, th, now_ns)
}

// select_dropdown_record records the open select list into l.
select_dropdown_record :: proc(s: ^Select_Dropdown, l: ^dl.List, width, height: i32, text: ui.Text_Iface, th: theme.Theme, now_ns: u64 = 0) -> bool {
	if s == nil {
		return false
	}
	return record(&s.ov, l, width, height, select_dropdown_config(s), text, th, now_ns)
}

@(private="package")
record_line_ellipsized :: proc(l: ^dl.List, text: ui.Text_Iface, str: string, x: i32, baseline: i32, style: ui.Text_Style, color: canvas.Color, max_w: i32) {
	if len(str) == 0 || max_w <= 0 {
		return
	}
	if measure_w(text, str, style) <= max_w {
		ui.record_text(l, text, x, baseline, str, style, color, max_w)
		return
	}
	ew := measure_w(text, "…", style)
	if ew <= 0 || ew > max_w {
		ui.record_text(l, text, x, baseline, str, style, color, max_w)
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
		ui.record_text(l, text, x, baseline, str[:end], style, color, max_w)
	}
	pw := measure_w(text, str[:end], style)
	ui.record_text(l, text, sat_add(x, pw), baseline, "…", style, color, sat_sub(max_w, pw))
}

@(private="package")
record_panel_border :: proc(l: ^dl.List, rect: canvas.Rect, radius: i32, main: canvas.Color, bottom: canvas.Color) {
	if rect.w <= 0 || rect.h <= 0 || rect.w <= 2 * radius {
		dl.stroke_rounded_rect(l, rect, radius, 1, main)
		return
	}
	dl.stroke_rounded_rect(l, rect, radius, 1, main)
	if bottom != main {
		y := f32(rect.y + rect.h) - 0.5
		dl.stroke_line(l, f32(rect.x + radius), y, f32(rect.x + rect.w - 1 - radius), y, 1, bottom)
	}
}

@(private="file")
record_focus_ring :: proc(l: ^dl.List, rect: canvas.Rect, radius: i32, fill: canvas.Color, primary: bool, th: theme.Theme) {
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
	dl.stroke_rounded_rect(l, orect, radius + outer, ring, band)
}

@(private="file")
record_action_button :: proc(l: ^dl.List, rect: canvas.Rect, label: string, primary: bool, focused: bool, pressed: bool, hovered: bool, th: theme.Theme, text: ui.Text_Iface, sc: i32 = 1000) {
	if rect.w <= 0 || rect.h <= 0 {
		return
	}
	radius := spx(sc, max(0, th.radius))
	fill := th.surface
	if primary {
		fill = th.accent
		if pressed {
			fill = shade(th.accent, 85, 100)
		} else if hovered {
			fill = tint(th.accent, 10)
		}
	} else if pressed {
		fill = th.pressed
	} else if hovered {
		fill = th.hover
	}
	dl.fill_rounded_rect(l, rect, radius, fill)
	if primary {
		record_panel_border(l, rect, radius, fill, shade(fill, 3, 4))
	} else {
		main := th.border
		bottom := border_bottom_of(th)
		if pressed {
			main = bottom
		}
		record_panel_border(l, rect, radius, main, bottom)
	}
	if focused {
		record_focus_ring(l, rect, radius, fill, primary, th)
	}
	style := ui.Text_Style{size_px = spx(sc, th.font_size), bold = primary}
	ascent, line_h := metrics_of(text, style)
	w := measure_w(text, label, style)
	pad_h := spx(sc, max(8, th.pad))
	tx := rect.x + max(pad_h, (rect.w - w) / 2)
	base := baseline_in(rect.y, rect.h, ascent, line_h)
	color := th.text
	if primary {
		color = th.accent_text
		if theme.contrast_ratio(color, fill) < 4.5 {
			color = theme.on_accent_ink(fill)
		}
	}
	ui.record_text(l, text, tx, base, label, style, color, max(0, rect.w - 2 * pad_h))
}

@(private="file")
record_info_text :: proc(s: ^State, l: ^dl.List, cfg: Config, text: ui.Text_Iface, th: theme.Theme, lay: Info_Layout, rect: canvas.Rect) {
	sc := s.scale
	if sc <= 0 {
		sc = 1000
	}
	normal := ui.Text_Style{size_px = spx(sc, th.font_size)}
	bold := ui.Text_Style{size_px = spx(sc, th.font_size), bold = true}
	inner_x := sat_add(rect.x, sat_add(1, lay.pad_h))
	cur_y := sat_add(rect.y, sat_add(1, lay.pad_y))
	if lay.title_h > 0 {
		base := baseline_in(cur_y, lay.title_h, lay.ascent_b, lay.line_b)
		ui.record_text(l, text, inner_x, base, cfg.title, bold, th.text, lay.inner_w)
		cur_y = sat_add(cur_y, sat_add(lay.title_h, lay.gap))
	}
	if lay.lines > 0 {
		wsc := Wrap_Scanner{body = cfg.body}
		for _ in 0..<lay.lines {
			line, ok := wrap_next_line(&wsc, text, normal, lay.inner_w)
			if !ok {
				break
			}
			base := baseline_in(cur_y, lay.line_n, lay.ascent_n, lay.line_n)
			ui.record_text(l, text, inner_x, base, line, normal, th.text, lay.inner_w)
			cur_y = sat_add(cur_y, lay.line_n)
		}
	}
}

@(private="file")
record_info_panel :: proc(s: ^State, l: ^dl.List, c: ^canvas.Canvas, cfg: Config, text: ui.Text_Iface, th: theme.Theme, now_ns: u64) -> bool {
	lay := info_layout(s, c, cfg, text, th)
	x, y: i32
	if lay.is_popup {
		dl.fill_rect(l, {0, 0, c.width, c.height}, backdrop_color(th))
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
	// A popup is a dialog; its backdrop above appears at once.
	speed, default_ms := th.motion.mid, motion.MID_MS
	if lay.is_popup {
		speed, default_ms = th.motion.slow, motion.SLOW_MS
	}
	group := ui.panel_begin(l, rect, motion.appear_step(&s.appear, speed, default_ms, -spx(s.scale, OPEN_RISE), now_ns))
	defer ui.panel_end(l, group)
	dl.fill_rounded_rect(l, rect, lay.radius, th.surface)
	record_info_text(s, l, cfg, text, th, lay, rect)
	record_action_button(l, s.btn0, lay.label0, false, s.focus_act == 0, s.arm == .Action && s.arm_index == 0, s.hover_act == 0, th, text, s.scale)
	if lay.is_popup {
		record_action_button(l, s.btn1, lay.label1, true, s.focus_act == 1, s.arm == .Action && s.arm_index == 1, s.hover_act == 1, th, text, s.scale)
	}
	thc := th
	panel_outline := theme.control_outline_of(&thc)
	record_panel_border(l, rect, lay.radius, panel_outline, panel_outline)
	return true
}
