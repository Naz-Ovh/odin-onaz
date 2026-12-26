// Display-list recording for dialog frames, mirroring draw_frame() in paint.odin.
package dialog

import "onaz:gfx/canvas"
import dl "onaz:gfx/display_list"
import ui "onaz:ui"
import "onaz:ui/motion"
import theme "onaz:ui/theme"

// OPEN_RISE is how far above its place a dialog starts, in px.
OPEN_RISE :: 4

// opening reports that the last record was not the final one, so the
// host must draw another frame.
opening :: proc(s: ^State) -> bool {
	return s != nil && s.open_flag && s.appear.phase == .Running
}

// opacity is what the last record drew the panel with, for content that
// the app records itself.
opacity :: proc(s: ^State) -> u8 {
	return s.pose.opacity if opening(s) else 255
}

// content_begin wraps the app's content records, up to content_end, in
// the panel's opacity and offset.
content_begin :: proc(s: ^State, l: ^dl.List) -> ui.Panel_Group {
	pose := s.pose if opening(s) else motion.SETTLED_POSE
	return ui.panel_begin(l, s.content_r, pose)
}

// content_end closes the group of the matching content_begin.
content_end :: proc(l: ^dl.List, group: ui.Panel_Group) {
	ui.panel_end(l, group)
}

// record_frame records the open dialog into l, stores hit geometry, and returns content.
record_frame :: proc(s: ^State, l: ^dl.List, width, height: i32, cfg: Config, text: ui.Text_Iface, th: theme.Theme, now_ns: u64 = 0) -> (content: canvas.Rect, ok: bool) {
	if s == nil || !s.open_flag || l == nil || !l.active {
		return {}, false
	}
	if text.measure == nil || text.draw == nil || text.metrics == nil {
		return {}, false
	}
	if width <= 0 || height <= 0 {
		return {}, false
	}
	compute_geometry(s, cfg, width, height, text, th)
	s.pose = motion.appear_step(&s.appear, th.motion.slow, motion.SLOW_MS, -OPEN_RISE, now_ns)
	if cfg.modal {
		// The backdrop appears at once; a panel still fading in needs
		// it behind itself too.
		hole := s.bounds_rect if s.pose == motion.SETTLED_POSE else canvas.Rect{}
		record_surface_excluding(l, {0, 0, width, height}, hole, 0, backdrop_color(th), false)
	}
	group := ui.panel_begin(l, s.bounds_rect, s.pose)
	defer ui.panel_end(l, group)
	rad := radius_for(s.bounds_rect, th)
	record_surface_excluding(l, s.bounds_rect, s.content_r, rad, th.surface, true)
	record_header(s, l, cfg, text, th, rad)
	record_footer(s, l, cfg, text, th, rad)
	record_panel_border(l, s.bounds_rect, rad, th.border, border_bottom_of(th))
	return s.content_r, true
}

@(private="file")
record_panel_border :: proc(l: ^dl.List, rect: canvas.Rect, radius: i32, main: canvas.Color, bottom: canvas.Color) {
	if rect.w <= 0 || rect.h <= 0 || rect.w <= 2 * radius {
		dl.stroke_rounded_rect(l, rect, radius, 1, main)
		return
	}
	dl.stroke_rounded_rect(l, rect, radius, 1, main)
	if bottom != main {
		y := f32(sat_add(rect.y, rect.h)) - 0.5
		dl.stroke_line(l, f32(sat_add(rect.x, radius)), y, f32(sat_sub(sat_sub(sat_add(rect.x, rect.w), 1), radius)), y, 1, bottom)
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
record_surface_excluding :: proc(l: ^dl.List, bounds: canvas.Rect, content: canvas.Rect, rad: i32, col: canvas.Color, rounded: bool) {
	if bounds.w <= 0 || bounds.h <= 0 {
		return
	}
	hole := canvas.intersect(content, bounds)
	if hole.w <= 0 || hole.h <= 0 {
		if rounded {
			dl.fill_rounded_rect(l, bounds, rad, col)
		} else {
			dl.fill_rect(l, bounds, col)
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
		if dl.push_clip(l, strip) {
			if rounded {
				dl.fill_rounded_rect(l, bounds, rad, col)
			} else {
				dl.fill_rect(l, bounds, col)
			}
			_ = dl.pop_clip(l)
		}
	}
}

@(private="file")
record_horizontal_rule :: proc(l: ^dl.List, bounds: canvas.Rect, y: i32, rad: i32, color: canvas.Color) {
	if bounds.w <= 2 || y < bounds.y || y >= sat_add(bounds.y, bounds.h) {
		return
	}
	x0 := sat_add(bounds.x, sat_add(1, rad))
	x1 := sat_sub(sat_sub(sat_add(bounds.x, bounds.w), 1), rad)
	if x1 < x0 {
		return
	}
	dl.stroke_line(l, f32(x0), f32(y) - 0.5, f32(x1), f32(y) - 0.5, 1, color)
}

@(private="file")
record_header :: proc(s: ^State, l: ^dl.List, cfg: Config, text: ui.Text_Iface, th: theme.Theme, rad: i32) {
	if s.header_rect.w <= 0 || s.header_rect.h <= 0 {
		return
	}
	record_horizontal_rule(l, s.bounds_rect, sat_add(s.header_rect.y, s.header_rect.h), rad, th.border)
	if cfg.show_close && s.close_r.w > 0 && s.close_r.h > 0 {
		record_close_button(s, l, th, text)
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
	ui.record_text(l, text, tx, base, cfg.title, bold, th.text, avail_w)
}

@(private="file")
record_footer :: proc(s: ^State, l: ^dl.List, cfg: Config, text: ui.Text_Iface, th: theme.Theme, rad: i32) {
	if s.footer_rect.h <= 0 || s.footer_rect.w <= 0 {
		return
	}
	record_horizontal_rule(l, s.bounds_rect, s.footer_rect.y, rad, th.border)
	if s.has_secondary {
		record_footer_button(s, l, s.secondary_r, cfg.secondary_label, false, cfg, text, th)
	}
	if s.has_primary {
		record_footer_button(s, l, s.primary_r, cfg.primary_label, true, cfg, text, th)
	}
}

@(private="file")
record_footer_button :: proc(s: ^State, l: ^dl.List, rect: canvas.Rect, label: string, primary: bool, cfg: Config, text: ui.Text_Iface, th: theme.Theme) {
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
		ink = danger_text_of(th) if cfg.danger_primary else th.accent_text
	} else if pressed {
		fill = th.pressed
	} else if hovered {
		fill = th.hover
	}
	dl.fill_rounded_rect(l, rect, rad, fill)
	if primary {
		if cfg.danger_primary {
			main := danger_border_of(th)
			record_panel_border(l, rect, rad, main, shade(main, 85, 100))
		} else {
			record_panel_border(l, rect, rad, fill, shade(fill, 3, 4))
		}
	} else {
		main := th.border
		bottom := border_bottom_of(th)
		if pressed {
			main = bottom
		}
		record_panel_border(l, rect, rad, main, bottom)
	}
	if focused {
		record_focus_ring(l, rect, rad, fill, primary, th)
	}
	style := ui.Text_Style{size_px = font_size_of(th), bold = primary}
	ascent, line_h := metrics_of(text, style)
	pad_h := max(8, th.pad)
	w := measure_w(text, label, style)
	tx := sat_add(rect.x, max(pad_h, (rect.w - w) / 2))
	base := baseline_in(rect.y, rect.h, ascent, line_h)
	ui.record_text(l, text, tx, base, label, style, ink, max(0, sat_sub(rect.w, 2 * pad_h)))
}

@(private="file")
record_close_button :: proc(s: ^State, l: ^dl.List, th: theme.Theme, text: ui.Text_Iface) {
	rect := s.close_r
	if rect.w <= 0 || rect.h <= 0 {
		return
	}
	hovered := s.ptr_valid && point_in(rect, s.ptr_x, s.ptr_y)
	pressed := s.arm == .Close
	rad := min(radius_for(rect, th), min(rect.w, rect.h) / 2)
	if pressed {
		dl.fill_rounded_rect(l, rect, rad, th.pressed)
	} else if hovered {
		dl.fill_rounded_rect(l, rect, rad, th.hover)
	}
	if s.focus == .Close {
		fill := th.surface
		if pressed {
			fill = th.pressed
		} else if hovered {
			fill = th.hover
		}
		record_focus_ring(l, rect, rad, fill, false, th)
	}
	style := ui.Text_Style{size_px = font_size_of(th)}
	ascent, line_h := metrics_of(text, style)
	w := measure_w(text, "×", style)
	tx := sat_add(rect.x, max(0, (rect.w - w) / 2))
	base := baseline_in(rect.y, rect.h, ascent, line_h)
	ink := th.text if hovered || pressed else th.muted
	ui.record_text(l, text, tx, base, "×", style, ink, rect.w)
}
