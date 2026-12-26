// Display-list recording for toasts, mirroring draw() in paint.odin.
package toast

import "onaz:gfx/canvas"
import dl "onaz:gfx/display_list"
import ui "onaz:ui"
import "onaz:ui/motion"
import theme "onaz:ui/theme"

// OPEN_DROP is how far below its place a toast starts, in px.
OPEN_DROP :: 10

// opening reports that the last record was not the final one, so the
// host must draw another frame.
opening :: proc(s: ^State) -> bool {
	for i in 0 ..< live_count(s) {
		if s.slots[i].appear.phase == .Running {
			return true
		}
	}
	return false
}

// record records every live toast into l and stores hit rects.
record :: proc(s: ^State, l: ^dl.List, width, height: i32, text: ui.Text_Iface, th: theme.Theme, now_ns: u64 = 0) -> bool {
	if s == nil || l == nil || !l.active {
		return false
	}
	if count(s) == 0 {
		s.geom_valid = false
		return false
	}
	if text.measure == nil || text.draw == nil || text.metrics == nil {
		return false
	}
	if width <= 0 || height <= 0 {
		return false
	}
	cc := canvas.Canvas{width = width, height = height}
	style := ui.Text_Style{size_px = th.font_size}
	ascent, line_h := metrics_of(text, style)
	if line_h <= 0 {
		line_h = max(1, max(ascent, th.font_size))
	}
	n := count(s)
	lays: [MAX_TOASTS]Toast_Layout
	for i in 0 ..< n {
		lays[i] = toast_layout(&s.slots[i], &cc, text, th, ascent, line_h)
	}
	margin_x := edge_margin(width)
	margin_y := edge_margin(height)
	at_bottom := s.corner == .Bottom_Right || s.corner == .Bottom_Left
	cursor_y := sat_sub(height, margin_y) if at_bottom else margin_y
	for i in 0 ..< n {
		lay := lays[i]
		y := sat_sub(cursor_y, lay.h) if at_bottom else cursor_y
		cursor_y = sat_sub(y, STACK_GAP) if at_bottom else sat_add(sat_add(y, lay.h), STACK_GAP)
		x := margin_x
		if s.corner == .Bottom_Right || s.corner == .Top_Right {
			x = sat_sub(sat_sub(width, margin_x), lay.w)
		}
		x = clamp_axis(x, lay.w, width, margin_x)
		y = clamp_axis(y, lay.h, height, margin_y)
		rect := canvas.Rect{x, y, lay.w, lay.h}
		slot := &s.slots[i]
		group := ui.panel_begin(l, rect, motion.appear_step(&slot.appear, th.motion.slow, motion.SLOW_MS, OPEN_DROP, now_ns))
		record_toast(l, s, slot, lay, rect, text, th)
		ui.panel_end(l, group)
	}
	s.geom_valid = true
	return true
}

@(private="file")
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
record_toast :: proc(l: ^dl.List, s: ^State, slot: ^Slot, lay: Toast_Layout, rect: canvas.Rect, text: ui.Text_Iface, th: theme.Theme) {
	slot.rect = rect
	slot.action_rect = {}
	inner_x := sat_add(rect.x, sat_add(1, lay.pad_h))
	content_y := sat_add(rect.y, sat_add(1, lay.pad_v))
	btn_y := sat_add(content_y, max(0, (lay.content_h - lay.btn_h) / 2))
	cur_x := sat_add(inner_x, lay.msg_w)
	if lay.action_w > 0 {
		ax := sat_add(cur_x, lay.inner_gap)
		slot.action_rect = {ax, btn_y, lay.action_w, lay.btn_h}
		cur_x = sat_add(ax, lay.action_w)
	}
	dx := sat_add(cur_x, lay.inner_gap)
	slot.dismiss_rect = {dx, btn_y, lay.btn_h, lay.btn_h}
	dl.fill_rounded_rect(l, rect, lay.radius, th.surface)
	main_border := kind_border(slot.item.kind, th)
	bottom_border := border_bottom_of(th) if slot.item.kind == .Info else shade(main_border, 85, 100)
	record_panel_border(l, rect, lay.radius, main_border, bottom_border)
	style := ui.Text_Style{size_px = th.font_size}
	ink := th.text
	if slot.item.kind == .Error && u32(th.danger_text) != 0 {
		ink = th.danger_text
	}
	base := baseline_in(content_y, lay.content_h, lay.ascent, lay.line_h)
	ui.record_text(l, text, inner_x, base, slot.item.message, style, ink, lay.msg_w)
	if lay.action_w > 0 {
		record_action(l, s, slot, lay, text, th)
	}
	record_dismiss(l, s, slot, lay, text, th)
}

@(private="file")
record_action :: proc(l: ^dl.List, s: ^State, slot: ^Slot, lay: Toast_Layout, text: ui.Text_Iface, th: theme.Theme) {
	rect := slot.action_rect
	if rect.w <= 0 || rect.h <= 0 {
		return
	}
	pressed := s.armed && s.arm_id == slot.item.id && !s.arm_dismiss
	hovered := s.ptr_valid && point_in(rect, s.ptr_x, s.ptr_y)
	fill := th.accent
	if pressed {
		fill = shade(th.accent, 85, 100)
	} else if hovered {
		fill = tint(th.accent, 10)
	}
	dl.fill_rounded_rect(l, rect, lay.radius, fill)
	record_panel_border(l, rect, lay.radius, fill, shade(fill, 75, 100))
	bold := ui.Text_Style{size_px = th.font_size, bold = true}
	ascent, line_h := metrics_of(text, bold)
	w := measure_w(text, slot.item.action, bold)
	tx := sat_add(rect.x, max(lay.pad_h, (rect.w - w) / 2))
	base := baseline_in(rect.y, rect.h, ascent, line_h)
	ui.record_text(l, text, tx, base, slot.item.action, bold, th.accent_text, max(0, rect.w - 2 * lay.pad_h))
}

@(private="file")
record_dismiss :: proc(l: ^dl.List, s: ^State, slot: ^Slot, lay: Toast_Layout, text: ui.Text_Iface, th: theme.Theme) {
	rect := slot.dismiss_rect
	if rect.w <= 0 || rect.h <= 0 {
		return
	}
	pressed := s.armed && s.arm_id == slot.item.id && s.arm_dismiss
	hovered := s.ptr_valid && point_in(rect, s.ptr_x, s.ptr_y)
	if pressed {
		dl.fill_rounded_rect(l, rect, lay.radius, th.pressed)
	} else if hovered {
		dl.fill_rounded_rect(l, rect, lay.radius, th.hover)
	}
	style := ui.Text_Style{size_px = th.font_size}
	ascent, line_h := metrics_of(text, style)
	w := measure_w(text, "×", style)
	tx := sat_add(rect.x, max(0, (rect.w - w) / 2))
	base := baseline_in(rect.y, rect.h, ascent, line_h)
	ink := th.text if hovered || pressed else th.muted
	ui.record_text(l, text, tx, base, "×", style, ink, rect.w)
}
