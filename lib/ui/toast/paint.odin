// Painting and geometry for toasts. draw() recomputes the
// stack geometry from s.corner, stores hit rects in State
// for input()/cursor_kind(), and paints flat Precision
// Compact cards clipped by the caller's canvas clip (the
// caller repaints the base UI first every frame while any
// toast is active). Style follows the shared theme.Theme
// tokens, as in tooltip/overlay: surface fill, crisp 1px
// semantic-tinted border with a darker bottom tone, 2px
// radius from the theme, compact padding, no shadows.
package toast

import "onaz:gfx/canvas"
import ui "onaz:ui"
import theme "onaz:ui/theme"

// WARNING_BORDER is the subtle amber border tint for Warning
// toasts; the theme carries no warning token, so this fixed
// opaque amber is used in both light and dark themes.
WARNING_BORDER :: canvas.Color(0xff_d9_77_06)

// draw paints every live toast onto c (by value; the pixel
// slice is shared), stacking oldest-first away from
// s.corner with STACK_GAP between cards and EDGE_MARGIN kept
// from the canvas edges, and stores the hit rects. It
// returns false when the stack is empty or text/canvas are
// unusable. Placement arithmetic saturates before clamping,
// so extreme geometry cannot overflow; a stack taller than
// the canvas clamps per-toast inside the canvas.
draw :: proc(s: ^State, c: canvas.Canvas, text: ui.Text_Iface, th: theme.Theme) -> bool {
	if s == nil {
		return false
	}
	if count(s) == 0 {
		s.geom_valid = false
		return false
	}
	if text.measure == nil || text.draw == nil || text.metrics == nil {
		return false
	}
	if c.width <= 0 || c.height <= 0 || len(c.pixels) == 0 {
		return false
	}
	cc := c
	sc := scale_for(s)
	style := ui.Text_Style{size_px = ui.scale_at(sc, th.font_size)}
	ascent, line_h := metrics_of(text, style)
	if line_h <= 0 {
		line_h = max(1, max(ascent, style.size_px))
	}
	stack_gap := ui.scale_at(sc, STACK_GAP)
	n := count(s)
	lays: [MAX_TOASTS]Toast_Layout
	for i in 0 ..< n {
		lays[i] = toast_layout(&s.slots[i], &cc, text, th, ascent, line_h, sc)
	}
	margin_x := edge_margin(cc.width, sc)
	margin_y := edge_margin(cc.height, sc)
	cursor_y: i32
	at_bottom := s.corner == .Bottom_Right || s.corner == .Bottom_Left
	if at_bottom {
		cursor_y = sat_sub(cc.height, margin_y)
	} else {
		cursor_y = margin_y
	}
	for i in 0 ..< n {
		lay := lays[i]
		y := sat_sub(cursor_y, lay.h) if at_bottom else cursor_y
		if at_bottom {
			cursor_y = sat_sub(y, stack_gap)
		} else {
			cursor_y = sat_add(sat_add(y, lay.h), stack_gap)
		}
		x := margin_x
		if s.corner == .Bottom_Right || s.corner == .Top_Right {
			x = sat_sub(sat_sub(cc.width, margin_x), lay.w)
		}
		x = clamp_axis(x, lay.w, cc.width, margin_x)
		y = clamp_axis(y, lay.h, cc.height, margin_y)
		paint_toast(&cc, s, &s.slots[i], lay, canvas.Rect{x, y, lay.w, lay.h}, text, th)
	}
	s.geom_valid = true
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

// scale_for is the permille scale the stack is laid out at.
scale_for :: proc(s: ^State) -> i32 {
	return s.scale if s.scale > 0 else 1000
}

border_bottom_of :: proc(th: theme.Theme) -> canvas.Color {
	if u32(th.border_bottom) != 0 {
		return th.border_bottom
	}
	return th.border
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

// kind_border tints the 1px border by toast kind, falling back to the
// neutral line when a kind token is unset (zero) in the theme.
kind_border :: proc(kind: Kind, th: theme.Theme) -> canvas.Color {
	switch kind {
	case .Success:
		if u32(th.success) != 0 {
			return th.success
		}
		if u32(th.accent) != 0 {
			return th.accent
		}
	case .Error:
		if u32(th.danger_border) != 0 {
			return th.danger_border
		}
		if u32(th.danger_text) != 0 {
			return th.danger_text
		}
	case .Warning:
		return th.warning if u32(th.warning) != 0 else WARNING_BORDER
	case .Info:
	}
	return th.border
}

// toast_radius is the card corner.
toast_radius :: proc(th: theme.Theme, sc: i32 = 1000) -> i32 {
	t := th
	return ui.scale_at(sc, theme.radius_l_of(&t))
}

// Toast_Layout is the measured geometry of one card: size,
// inner message width and the fixed metrics shared by the
// placement and painting passes of a single draw.
Toast_Layout :: struct {
	scale:     i32, // permille
	bw:        i32,
	pad_h:     i32,
	pad_v:     i32,
	radius:    i32,
	inner_gap: i32,
	btn_h:     i32,
	w:         i32,
	h:         i32,
	msg_w:     i32,
	action_w:  i32,
	content_h: i32,
	ascent:    i32,
	line_h:    i32,
}

toast_layout :: proc(slot: ^Slot, c: ^canvas.Canvas, text: ui.Text_Iface, th: theme.Theme, ascent: i32, line_h: i32, sc: i32 = 1000) -> Toast_Layout {
	lay: Toast_Layout
	lay.scale = sc
	lay.bw = ui.scale_at(sc, ui.BORDER_W)
	lay.pad_h = ui.scale_at(sc, TOAST_PAD_X)
	lay.pad_v = ui.scale_at(sc, TOAST_PAD_Y)
	lay.radius = toast_radius(th, sc)
	lay.inner_gap = ui.scale_at(sc, TOAST_GAP)
	lay.btn_h = max(ui.scale_at(sc, ui.BUTTON_H), line_h)
	lay.ascent = ascent
	lay.line_h = line_h
	style := ui.Text_Style{size_px = ui.scale_at(sc, th.font_size)}
	button := ui.Text_Style{size_px = style.size_px, weight = ui.BUTTON_WEIGHT}
	msg_nat := measure_w(text, slot.item.message, style)
	if len(slot.item.action) > 0 {
		lay.action_w = sat_add(measure_w(text, slot.item.action, button), 2 * ui.scale_at(sc, ui.BUTTON_PAD_X))
	}
	desired := sat_add(sat_add(2 * lay.bw, 2 * lay.pad_h), msg_nat)
	if lay.action_w > 0 {
		desired = sat_add(desired, sat_add(lay.inner_gap, lay.action_w))
	}
	desired = sat_add(desired, sat_add(lay.inner_gap, lay.btn_h))
	margin_x := edge_margin(c.width, sc)
	avail_w: i32 = c.width
	if c.width > 2 * margin_x {
		avail_w = min(c.width - 2 * margin_x, ui.scale_at(sc, MAX_TOAST_WIDTH))
	}
	lay.w = max(0, min(desired, avail_w))
	lay.msg_w = sat_sub(sat_sub(sat_sub(lay.w, 2 * lay.bw), 2 * lay.pad_h), sat_add(lay.inner_gap, lay.btn_h))
	if lay.action_w > 0 {
		lay.msg_w = sat_sub(lay.msg_w, sat_add(lay.inner_gap, lay.action_w))
	}
	lay.msg_w = max(0, lay.msg_w)
	// Without an action the card is as high as its line; the dismiss
	// box reaches into the padding.
	lay.content_h = max(line_h, lay.btn_h if lay.action_w > 0 else ui.scale_at(sc, TOAST_LINE_H))
	lay.h = sat_add(sat_add(2 * lay.bw, 2 * lay.pad_v), lay.content_h)
	return lay
}

paint_toast :: proc(c: ^canvas.Canvas, s: ^State, slot: ^Slot, lay: Toast_Layout, rect: canvas.Rect, text: ui.Text_Iface, th: theme.Theme) {
	slot.rect = rect
	slot.action_rect = {}
	inner_x := sat_add(rect.x, sat_add(lay.bw, lay.pad_h))
	content_y := sat_add(rect.y, sat_add(lay.bw, lay.pad_v))
	btn_y := sat_add(content_y, (lay.content_h - lay.btn_h) / 2)
	cur_x := sat_add(inner_x, lay.msg_w)
	if lay.action_w > 0 {
		ax := sat_add(cur_x, lay.inner_gap)
		slot.action_rect = {ax, btn_y, lay.action_w, lay.btn_h}
		cur_x = sat_add(ax, lay.action_w)
	}
	dx := sat_add(cur_x, lay.inner_gap)
	slot.dismiss_rect = {dx, btn_y, lay.btn_h, lay.btn_h}
	ui.draw_pop_shadow(c, rect, lay.radius, lay.scale, th.shadow_pop, th.shadow_pop_near)
	t := th
	canvas.fill_rounded_rect(c, rect, lay.radius, theme.menu_bg_of(&t))
	main_border := kind_border(slot.item.kind, th)
	panel_border(c, rect, lay.radius, main_border, main_border, lay.bw)
	style := ui.Text_Style{size_px = ui.scale_at(lay.scale, th.font_size)}
	ink := th.text
	if slot.item.kind == .Error && u32(th.danger_text) != 0 {
		ink = th.danger_text
	}
	base := baseline_in(content_y, lay.content_h, lay.ascent, lay.line_h)
	draw_line(c, text, slot.item.message, inner_x, base, style, ink, lay.msg_w)
	if lay.action_w > 0 {
		paint_action(c, s, slot, lay, text, th)
	}
	paint_dismiss(c, s, slot, lay, text, th)
}

// action_look is the colours of the action button.
action_look :: proc(s: ^State, slot: ^Slot, th: theme.Theme) -> ui.Panel_Button {
	pressed := s.armed && s.arm_id == slot.item.id && !s.arm_dismiss
	hovered := s.ptr_valid && point_in(slot.action_rect, s.ptr_x, s.ptr_y)
	return ui.panel_button_look(th, true, false, pressed, hovered)
}

paint_action :: proc(c: ^canvas.Canvas, s: ^State, slot: ^Slot, lay: Toast_Layout, text: ui.Text_Iface, th: theme.Theme) {
	rect := slot.action_rect
	if rect.w <= 0 || rect.h <= 0 {
		return
	}
	look := action_look(s, slot, th)
	sc := lay.scale
	radius := ui.scale_at(sc, th.radius)
	ui.draw_shadow(c, rect, radius, ui.scale_at(sc, ui.SHADOW_LIFT_Y), ui.scale_at(sc, ui.SHADOW_LIFT_BLUR), th.shadow_lift)
	canvas.fill_rounded_rect(c, rect, radius, look.fill)
	panel_border(c, rect, radius, look.border, look.bottom, lay.bw)
	style := ui.Text_Style{size_px = ui.scale_at(sc, th.font_size), weight = ui.BUTTON_WEIGHT}
	btn_pad := ui.scale_at(sc, ui.BUTTON_PAD_X)
	ascent, line_h := metrics_of(text, style)
	w := measure_w(text, slot.item.action, style)
	tx := sat_add(rect.x, max(btn_pad, (rect.w - w) / 2))
	base := baseline_in(rect.y, rect.h, ascent, line_h)
	draw_line(c, text, slot.item.action, tx, base, style, look.ink, max(0, rect.w - 2 * btn_pad))
}

paint_dismiss :: proc(c: ^canvas.Canvas, s: ^State, slot: ^Slot, lay: Toast_Layout, text: ui.Text_Iface, th: theme.Theme) {
	rect := slot.dismiss_rect
	if rect.w <= 0 || rect.h <= 0 {
		return
	}
	pressed := s.armed && s.arm_id == slot.item.id && s.arm_dismiss
	hovered := s.ptr_valid && point_in(rect, s.ptr_x, s.ptr_y)
	if pressed {
		canvas.fill_rounded_rect(c, rect, ui.scale_at(lay.scale, th.radius), th.pressed)
	} else if hovered {
		canvas.fill_rounded_rect(c, rect, ui.scale_at(lay.scale, th.radius), th.hover)
	}
	style := ui.Text_Style{size_px = ui.scale_at(lay.scale, th.font_size)}
	ascent, line_h := metrics_of(text, style)
	w := measure_w(text, "×", style)
	tx := sat_add(rect.x, max(0, (rect.w - w) / 2))
	base := baseline_in(rect.y, rect.h, ascent, line_h)
	ink := th.text if hovered || pressed else th.muted
	draw_line(c, text, "×", tx, base, style, ink, rect.w)
}