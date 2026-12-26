// Display-list recording for dialog frames, mirroring draw_frame() in paint.odin.
package dialog

import "onaz:gfx/canvas"
import dl "onaz:gfx/display_list"
import ui "onaz:ui"
import "onaz:ui/motion"
import theme "onaz:ui/theme"

// OPEN_RISE is how far above its place a dialog starts, in logical px.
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
	s.pose = motion.appear_step(&s.appear, th.motion.slow, motion.SLOW_MS, -ui.scale_at(s.scale, OPEN_RISE), now_ns)
	if cfg.modal {
		// The backdrop appears at once; a panel still fading in needs
		// it behind itself too.
		hole := s.bounds_rect if s.pose == motion.SETTLED_POSE else canvas.Rect{}
		record_surface_excluding(l, {0, 0, width, height}, hole, 0, backdrop_color(th), false)
		// A full wash has the corners already.
		if hole.w > 0 {
			for corner in corner_squares(hole, radius_for(hole, th, s.scale)) {
				dl.fill_rect(l, corner, backdrop_color(th))
			}
		}
	}
	group := ui.panel_begin(l, ui.pop_shadow_bounds(s.bounds_rect, s.scale, th.shadow_pop), s.pose)
	defer ui.panel_end(l, group)
	rad := radius_for(s.bounds_rect, th, s.scale)
	strips, n := shadow_strips(s.bounds_rect, s.content_r, th.shadow_pop, s.scale)
	for strip in strips[:n] {
		if strip.w > 0 && strip.h > 0 && dl.push_clip(l, strip) {
			ui.record_pop_shadow(l, s.bounds_rect, rad, s.scale, th.shadow_pop, th.shadow_pop_near)
			_ = dl.pop_clip(l)
		}
	}
	t := th
	record_surface_excluding(l, s.bounds_rect, s.content_r, rad, theme.dialog_bg_of(&t), true)
	record_header(s, l, cfg, text, th)
	record_footer(s, l, cfg, text, th)
	record_panel_border(l, s.bounds_rect, rad, th.border, th.border, line_w(s.scale))
	return s.content_r, true
}

@(private="file")
record_panel_border :: proc(l: ^dl.List, rect: canvas.Rect, radius: i32, main: canvas.Color, bottom: canvas.Color, bw: i32) {
	if rect.w <= 0 || rect.h <= 0 || rect.w <= 2 * radius {
		dl.stroke_rounded_rect(l, rect, radius, bw, main)
		return
	}
	dl.stroke_rounded_rect(l, rect, radius, bw, main)
	if bottom != main {
		y := f32(sat_add(rect.y, rect.h)) - f32(bw) * 0.5
		dl.stroke_line(l, f32(sat_add(rect.x, radius)), y, f32(sat_sub(sat_sub(sat_add(rect.x, rect.w), bw), radius)), y, f32(bw), bottom)
	}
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
record_header :: proc(s: ^State, l: ^dl.List, cfg: Config, text: ui.Text_Iface, th: theme.Theme) {
	if s.header_rect.w <= 0 || s.header_rect.h <= 0 {
		return
	}
	if cfg.show_close && s.close_r.w > 0 && s.close_r.h > 0 {
		record_close_button(s, l, th, text)
	}
	if len(cfg.title) == 0 {
		return
	}
	x, base, max_w := title_line(s, cfg, text, th)
	ui.record_text(l, text, x, base, cfg.title, title_style(th, s.scale), th.text, max_w)
}

@(private="file")
record_footer :: proc(s: ^State, l: ^dl.List, cfg: Config, text: ui.Text_Iface, th: theme.Theme) {
	if s.footer_rect.h <= 0 || s.footer_rect.w <= 0 {
		return
	}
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
	look, focused := footer_button_look(s, rect, primary, cfg, th)
	sc := s.scale
	rad := button_radius(rect, th, sc)
	ui.record_shadow(l, rect, rad, ui.scale_at(sc, ui.SHADOW_LIFT_Y), ui.scale_at(sc, ui.SHADOW_LIFT_BLUR), th.shadow_lift)
	dl.fill_rounded_rect(l, rect, rad, look.fill)
	record_panel_border(l, rect, rad, look.border, look.bottom, line_w(sc))
	if focused {
		ring := ui.panel_focus_ring(th, rect, rad, look.fill, primary, sc)
		dl.stroke_rounded_rect(l, ring.rect, ring.radius, ring.width, ring.color)
	}
	style := button_style(th, sc)
	btn_pad := ui.scale_at(sc, ui.BUTTON_PAD_X)
	ascent, line_h := metrics_of(text, style)
	w := measure_w(text, label, style)
	tx := sat_add(rect.x, max(btn_pad, (rect.w - w) / 2))
	base := baseline_in(rect.y, rect.h, ascent, line_h)
	ui.record_text(l, text, tx, base, label, style, look.ink, max(0, sat_sub(rect.w, 2 * btn_pad)))
}

@(private="file")
record_close_button :: proc(s: ^State, l: ^dl.List, th: theme.Theme, text: ui.Text_Iface) {
	rect := s.close_r
	if rect.w <= 0 || rect.h <= 0 {
		return
	}
	hovered := s.ptr_valid && point_in(rect, s.ptr_x, s.ptr_y)
	pressed := s.arm == .Close
	rad := button_radius(rect, th, s.scale)
	if pressed {
		dl.fill_rounded_rect(l, rect, rad, th.pressed)
	} else if hovered {
		dl.fill_rounded_rect(l, rect, rad, th.hover)
	}
	if s.focus == .Close {
		t := th
		fill := theme.dialog_bg_of(&t)
		if pressed {
			fill = th.pressed
		} else if hovered {
			fill = th.hover
		}
		ring := ui.panel_focus_ring(th, rect, rad, fill, false, s.scale)
		dl.stroke_rounded_rect(l, ring.rect, ring.radius, ring.width, ring.color)
	}
	style := ui.Text_Style{size_px = ui.scale_at(s.scale, font_size_of(th))}
	ascent, line_h := metrics_of(text, style)
	w := measure_w(text, "×", style)
	tx := sat_add(rect.x, max(0, (rect.w - w) / 2))
	base := baseline_in(rect.y, rect.h, ascent, line_h)
	ink := th.text if hovered || pressed else th.muted
	ui.record_text(l, text, tx, base, "×", style, ink, rect.w)
}
