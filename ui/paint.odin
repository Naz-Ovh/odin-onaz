// Painting committed nodes into the host canvas, clipped per damage
// rect. Partial repaint requires the backing buffer to still hold
// the previous frame, or an explicit context_damage_all (see README).
package ui

import "onaz:gfx/canvas"
import theme "onaz:ui/theme"

cpad_px :: proc(ctx: ^Context, n: ^Node) -> i32 {
	v := n.c_pad
	if v < 0 {
		v = ctx.theme.pad
	}
	return scale_px(ctx, v)
}

// border_bottom_of is the slightly darker bottom-edge tone;
// themes built before the field existed fall back to border.
border_bottom_of :: proc(ctx: ^Context) -> canvas.Color {
	if u32(ctx.theme.border_bottom) != 0 {
		return ctx.theme.border_bottom
	}
	return ctx.theme.border
}

// disabled_bg_of is the disabled fill; unset falls back to surface
// (the disabled token itself is the readable disabled text tone).
disabled_bg_of :: proc(ctx: ^Context) -> canvas.Color {
	if u32(ctx.theme.disabled_bg) != 0 {
		return ctx.theme.disabled_bg
	}
	return ctx.theme.surface
}

// danger_bg_of / danger_text_of / danger_border_of are the Danger
// fill, ink and border tones; unset falls back to surface / text /
// border so themes built before them still paint a sane button.
danger_bg_of :: proc(ctx: ^Context) -> canvas.Color {
	if u32(ctx.theme.danger_bg) != 0 {
		return ctx.theme.danger_bg
	}
	return ctx.theme.surface
}

danger_text_of :: proc(ctx: ^Context) -> canvas.Color {
	if u32(ctx.theme.danger_text) != 0 {
		return ctx.theme.danger_text
	}
	return ctx.theme.text
}

danger_border_of :: proc(ctx: ^Context) -> canvas.Color {
	if u32(ctx.theme.danger_border) != 0 {
		return ctx.theme.danger_border
	}
	return ctx.theme.border
}

// shade scales the colour channels of c by num/den (alpha kept),
// deriving darker tones (pressed primary, checked border) from
// the theme accent so caller overrides carry through.
shade :: proc(c: canvas.Color, num: u32, den: u32) -> canvas.Color {
	v := u32(c)
	scale_ch :: proc(ch: u32, num: u32, den: u32) -> u32 {
		return (ch * num + den / 2) / den
	}
	a := v >> 24
	r := scale_ch((v >> 16) & 0xff, num, den)
	g := scale_ch((v >> 8) & 0xff, num, den)
	b := scale_ch(v & 0xff, num, den)
	return canvas.Color(a << 24 | r << 16 | g << 8 | b)
}

// tint mixes an opaque colour toward white by pct percent,
// deriving the subtle primary hover fill from the theme accent
// (host accent overrides carry through; translucent accents are
// returned unchanged so premultiplication is never broken).
tint :: proc(c: canvas.Color, pct: u32) -> canvas.Color {
	v := u32(c)
	if v >> 24 != 0xff {
		return c
	}
	mix_ch :: proc(ch: u32, pct: u32) -> u32 {
		return ch + (255 - ch) * pct / 100
	}
	r := mix_ch((v >> 16) & 0xff, pct)
	g := mix_ch((v >> 8) & 0xff, pct)
	b := mix_ch(v & 0xff, pct)
	return canvas.Color(0xff00_0000 | r << 16 | g << 8 | b)
}

// colors_close reports whether two colours are within 32 per
// channel (alpha included) — too close to tell apart side by
// side, e.g. the default focus tone on the primary accent fill.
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
	da := i32(x >> 24) - i32(y >> 24)
	if da < 0 {
		da = -da
	}
	return da <= 32
}

// paint_border draws a crisp continuous 1px border inside rect,
// then a bottom edge segment in the darker bottom tone along
// the bottom pixel row between the corner centres. Flat: no
// raised/inner/shadow lines. All drawing is clip-aware via canvas.
paint_border :: proc(ctx: ^Context, rect: canvas.Rect, radius: i32, main: canvas.Color, bottom: canvas.Color) {
	if rect.w <= 0 || rect.h <= 0 {
		return
	}
	c := &ctx.surface
	bw := max(1, scale_px(ctx, 1))
	canvas.stroke_rounded_rect(c, rect, radius, bw, main)
	if bottom != main && rect.w > 2 * radius {
		y := f32(rect.y + rect.h) - 0.5
		canvas.stroke_line(
			c,
			f32(rect.x + radius), y,
			f32(rect.x + rect.w - 1 - radius), y,
			f32(bw), bottom,
		)
	}
}

record_failed :: proc(ctx: ^Context, r: canvas.Rect) {
	if ctx.failed_n < FAILED_RECTS_MAX {
		ctx.failed[ctx.failed_n] = r
		ctx.failed_n += 1
	} else {
		ctx.failed_over = true
	}
}

// paint_frame paints every damage rect and arms the ack gate.
// Returns the first paint error (nil when clean).
paint_frame :: proc(ctx: ^Context) -> Error {
	rects := canvas.damage_rects(&ctx.damage)
	if len(rects) == 0 {
		ctx.needs_ack = false
		return nil
	}
	ctx.failed_n = 0
	ctx.failed_over = false
	first: Error = nil
	for r in rects {
		ctx.paint_rect = r
		ctx.painting = true
		canvas.set_clip(&ctx.surface, r)
		clear_rect_pixels(ctx, r)
		perr := paint_node(ctx, 0)
		// Focus outline paints last, over every sibling, so its
		// outer row cannot be overpainted by the next widget.
		paint_focus_outline(ctx)
		if perr != nil {
			record_failed(ctx, r)
			if first == nil {
				first = perr
			}
		}
	}
	canvas.reset_clip(&ctx.surface)
	ctx.painting = false
	ctx.needs_ack = true
	return first
}

// focus_ring_geom returns the 1-logical-px border width (bw),
// the total focus stroke width (ring), and how far it extends
// outside the rect (outer), all in device px. The stroke is
// centred on the existing 1px control border: outer/bw device
// px outside the rect, bw inside replacing the border pixel —
// never further inward, at any scale. Total width is at least
// the compact 2px (2*bw); a host focus_ring_w larger than that
// grows only outward.
focus_ring_geom :: proc(ctx: ^Context) -> (bw: i32, ring: i32, outer: i32) {
	bw = max(1, scale_px(ctx, 1))
	ring = max(2 * bw, scale_px(ctx, ctx.theme.focus_ring_w))
	outer = ring - bw
	return
}

// focus_outset_rect expands rect by the focus stroke's outer
// extent (saturating, like inset_rect). Commits damage this
// rect for the previous and current focus (frame.odin) so the
// outer pixel row repaints on every focus transition.
focus_outset_rect :: proc(ctx: ^Context, rect: canvas.Rect) -> canvas.Rect {
	_, _, outer := focus_ring_geom(ctx)
	return {
		sat_i32(i64(rect.x) - i64(outer)),
		sat_i32(i64(rect.y) - i64(outer)),
		sat_add(rect.w, sat_add(outer, outer)),
		sat_add(rect.h, sat_add(outer, outer)),
	}
}

paint_node :: proc(ctx: ^Context, idx: i32) -> Error {
	n := &ctx.nodes[idx]
	if !n.c_visible && idx != 0 {
		return nil
	}
	c := &ctx.surface
	saved_clip := c.clip
	if idx != 0 {
		// Nothing in this subtree can paint into the current
		// damage rect: every paint below is clipped by the
		// c_clip chain, so prune the whole subtree at once.
		visible := canvas.intersect(n.c_clip, ctx.paint_rect)
		if visible.w <= 0 || visible.h <= 0 {
			return nil
		}
		c.clip = rect_inter(saved_clip, n.c_clip)
	}
	rect := n.c_rect
	bg := widget_bg(ctx, n)
	if rect_area(rect) && u32(bg) >> 24 != 0 && !bg_covered_by_child(ctx, n) {
		if n.kind == .Button {
			// Per-corner fill matches the per-corner border, so
			// no square background corners poke out past it.
			canvas.fill_rounded_rect_corners(c, rect, effective_button_corners(ctx, n), bg)
		} else if n.kind == .Container || n.kind == .Card || n.kind == .Icon_Button || n.kind == .Chip || n.kind == .Segmented || n.kind == .Select_Button || n.kind == .Nav_Row || n.kind == .Settings_Card {
			canvas.fill_rounded_rect_corners(c, rect, container_corners(ctx, n, rect), bg)
		} else if n.kind == .Text_Field || n.kind == .Text_Area || n.kind == .File_Picker {
			canvas.fill_rounded_rect(c, rect, scale_px(ctx, ctx.theme.radius), bg)
		} else if n.c_style.has_radius {
			canvas.fill_rounded_rect(c, rect, scale_px(ctx, max(0, n.c_style.radius)), bg)
		} else {
			canvas.fill_rect(c, rect, bg)
		}
	}
	first := paint_widget(ctx, idx)
	for ch := n.c_first; ch >= 0; ch = ctx.nodes[ch].c_next {
		if e := paint_node(ctx, ch); e != nil && first == nil {
			first = e
		}
	}
	if n.kind == .Button_Group {
		// Hovered/pressed/focused children repaint on top, so
		// an adjacent sibling cannot overwrite their border
		// (or the fill under the focus ring) at the 1px seam.
		for ch := n.c_first; ch >= 0; ch = ctx.nodes[ch].c_next {
			cn := &ctx.nodes[ch]
			focused := ch == ctx.focus_idx && cn.generation == ctx.focus_gen
			if cn.kind == .Button && cn.c_visible && (cn.hovered || cn.pressed || focused) {
				if e := paint_node(ctx, ch); e != nil && first == nil {
					first = e
				}
			}
		}
	}
	if n.kind == .Scroll_Area {
		paint_h_scrollbar(ctx, idx)
		if e := paint_scrollbar(ctx, idx); e != nil && first == nil {
			first = e
		}
	}
	c.clip = saved_clip
	return first
}

// paint_focus_outline draws the centred focus stroke for the
// committed focus node after the whole tree painted (topmost,
// so following siblings cannot overpaint its outer row). The
// stroke is one border-width outside the rect plus the border
// pixel row itself (replaced by the band colour), nothing
// further inward — text, caret and padding keep their usual
// interior. No stacked inner band, no bevel. It paints against
// the ancestor clip chain only (root..parent c_clips over the
// damage clip), never the node's own c_clip, which may equal
// its own bounds (pad-0 stretched parent) and would clip the
// outer row; ancestor and scroll clips still apply.
// ancestor_clip_of intersects the committed c_clips on the
// root..parent chain of idx (the clip the focus outline paints
// against, before the damage clip). Used by the focus painter
// and by damage accounting so a clip-only change (scroll,
// ancestor resize) counts as an outline change.
ancestor_clip_of :: proc(ctx: ^Context, idx: i32) -> canvas.Rect {
	clip := ctx.nodes[0].c_clip
	depth := 0
	for p := ctx.nodes[idx].c_parent; p >= 0 && depth < MAX_DEPTH; p = ctx.nodes[p].c_parent {
		clip = rect_inter(clip, ctx.nodes[p].c_clip)
		depth += 1
		if p == 0 {
			break
		}
	}
	return clip
}

paint_focus_outline :: proc(ctx: ^Context) {
	idx := ctx.focus_idx
	if idx < 0 || int(idx) >= len(ctx.nodes) {
		return
	}
	n := &ctx.nodes[idx]
	if !n.used || n.staged_new || !n.c_visible || n.generation != ctx.focus_gen || !focusable_kind(n.kind) {
		return
	}
	rect := n.c_rect
	if !rect_area(rect) {
		return
	}
	_, ring, outer := focus_ring_geom(ctx)
	corners := canvas.corners_all(scale_px(ctx, ctx.theme.radius))
	if n.kind == .Button {
		corners = effective_button_corners(ctx, n)
	} else if n.kind == .Icon_Button {
		corners = own_button_corners(ctx, n.c_rounding, n.c_corners, n.c_rect)
	} else if n.kind == .Chip {
		corners = canvas.corners_all(max(0, n.c_rect.h / 2))
	}
	band := ctx.theme.focus
	if n.c_style.has_radius {
		corners = canvas.corners_all(scale_px(ctx, max(0, n.c_style.radius)))
	}
	bg := widget_bg(ctx, n)
	if u32(bg) >> 24 != 0 && colors_close(band, bg) {
		// Focus tone would vanish against this fill (the
		// default green focus on a green primary): switch
		// to the contrasting ink directly against the fill.
		// A host focus colour far from the fill is kept.
		if (n.kind == .Button || n.kind == .Icon_Button) && n.c_primary && !n.c_disabled {
			band = ctx.theme.accent_text
		} else if (n.kind == .Button || n.kind == .Icon_Button) && n.c_danger && !n.c_disabled {
			band = danger_text_of(ctx)
		} else {
			band = ctx.theme.text
		}
	}
	c := &ctx.surface
	base_clip := c.clip
	c.clip = rect_inter(base_clip, ancestor_clip_of(ctx, idx))
	orect := focus_outset_rect(ctx, rect)
	canvas.stroke_rounded_rect_corners(c, orect, canvas.Corner_Radii{corners.tl + outer, corners.tr + outer, corners.br + outer, corners.bl + outer}, ring, band)
	c.clip = base_clip
}

widget_bg :: proc(ctx: ^Context, n: ^Node) -> canvas.Color {
	if n.kind != .Root && u32(n.c_style.bg) != 0 {
		return n.c_style.bg // explicit per-widget fill wins
	}
	switch n.kind {
	case .Root:
		return ctx.theme.bg
	case .Label, .Progress, .Toggle, .Radio, .Slider, .Separator, .Spacer, .Button_Group, .Group_Box, .Grid, .Tabs, .Split_Pane, .Image, .Center, .Stack, .Spinner, .Menu_Bar, .Canvas_View:
		// Transparent: the container surface (or bg) beneath
		// shows through. canvas fill with alpha 0 is a no-op,
		// so this never paints black over a previous frame;
		// damage rects are cleared to bg before every paint.
		return canvas.Color(0)
	case .Button:
		if n.c_disabled {
			return disabled_bg_of(ctx)
		}
		if n.c_primary {
			if n.pressed {
				return shade(ctx.theme.accent, 85, 100)
			}
			if n.hovered {
				return tint(ctx.theme.accent, 10)
			}
			return ctx.theme.accent
		}
		if n.c_danger {
			base := danger_bg_of(ctx)
			if n.pressed {
				return shade(base, 85, 100)
			}
			if n.hovered {
				return tint(base, 10)
			}
			return base
		}
		if n.pressed {
			return ctx.theme.pressed
		}
		if n.hovered {
			return ctx.theme.hover
		}
		if n.c_ghost {
			return canvas.Color(0) // transparent ghost; see Label
		}
		return ctx.theme.surface
	case .Container:
		if u32(n.c_bg) != 0 {
			return n.c_bg
		}
		if n.c_bordered {
			return ctx.theme.surface
		}
		return canvas.Color(0)
	case .Card:
		return ctx.theme.surface
	case .Icon_Button:
		return icon_button_bg(ctx, n)
	case .Chip:
		if n.c_disabled {
			return disabled_bg_of(ctx)
		}
		if n.c_value {
			return theme.accent_weak_of(ctx.theme)
		}
		if n.pressed {
			return ctx.theme.pressed
		}
		if n.hovered {
			return ctx.theme.hover
		}
		return ctx.theme.surface
	case .Segmented:
		return theme.surface_2_of(ctx.theme)
	case .Select_Button:
		if n.c_disabled {
			return disabled_bg_of(ctx)
		}
		if n.pressed {
			return ctx.theme.pressed
		}
		if n.hovered {
			return ctx.theme.hover
		}
		return ctx.theme.surface
	case .Nav_Row:
		if n.c_disabled {
			return canvas.Color(0)
		}
		if n.pressed {
			return ctx.theme.pressed
		}
		if n.c_value {
			return theme.accent_weak_of(ctx.theme)
		}
		if n.hovered {
			return ctx.theme.hover
		}
		return canvas.Color(0)
	case .Settings_Card:
		return ctx.theme.surface
	case .Toggle_Switch, .Settings_Row:
		return canvas.Color(0)
	case .Checkbox, .Text_Field, .Text_Area, .Column, .Row, .Scroll_Area, .List, .Table, .File_Picker:
		return ctx.theme.surface
	}
	return ctx.theme.bg
}

paint_widget :: proc(ctx: ^Context, idx: i32) -> Error {
	n := &ctx.nodes[idx]
	switch n.kind {
	case .Root, .Column, .Row, .Scroll_Area, .Button_Group, .Grid, .Center, .Stack:
		return nil
	case .Container:
		paint_container(ctx, n)
		return nil
	case .Card:
		return paint_card(ctx, n)
	case .Group_Box:
		return paint_group_box(ctx, n)
	case .Tabs:
		return paint_tabs(ctx, n)
	case .Split_Pane:
		paint_split_pane(ctx, n)
		return nil
	case .Icon_Button:
		paint_icon_button(ctx, n)
		return nil
	case .Label:
		if n.c_gap_x & LABEL_WRAP_ON != 0 {
			return paint_label_wrap(ctx, n)
		}
		return paint_text_node(ctx, n, n.c_text, false, label_color(ctx, n))
	case .Button:
		return paint_button(ctx, n)
	case .Checkbox:
		return paint_checkbox(ctx, n)
	case .Progress:
		paint_progress(ctx, n)
		return nil
	case .Text_Field:
		return paint_text_field(ctx, idx)
	case .Text_Area:
		return paint_text_area(ctx, idx)
	case .Toggle:
		return paint_toggle(ctx, n)
	case .Radio:
		return paint_radio(ctx, n)
	case .Slider:
		paint_slider(ctx, n)
		return nil
	case .Separator:
		paint_separator(ctx, n)
		return nil
	case .Spacer:
		return nil
	case .Image:
		paint_image(ctx, n)
		return nil
	case .Spinner:
		paint_spinner(ctx, n)
		return nil
	case .File_Picker:
		return paint_file_picker(ctx, n)
	case .List, .Table:
		return paint_list_table(ctx, idx)
	case .Menu_Bar:
		return paint_menu_bar(ctx, n)
	case .Canvas_View:
		return paint_canvas_view(ctx, n)
	case .Chip:
		return paint_chip(ctx, n)
	case .Segmented:
		return paint_segmented(ctx, n)
	case .Select_Button:
		return paint_select_button(ctx, n)
	case .Nav_Row:
		return paint_nav_row(ctx, n)
	case .Toggle_Switch:
		return paint_toggle_switch(ctx, n)
	case .Settings_Card:
		paint_settings_card(ctx, n)
		return nil
	case .Settings_Row:
		return paint_settings_row(ctx, n)
	}
	return nil
}

label_color :: proc(ctx: ^Context, n: ^Node) -> canvas.Color {
	if n.c_disabled {
		return ctx.theme.disabled
	}
	if u32(n.c_style.ink) != 0 {
		return n.c_style.ink
	}
	if n.c_muted {
		return ctx.theme.muted
	}
	return ctx.theme.text
}

baseline_for :: proc(ctx: ^Context, rect: canvas.Rect, style: Text_Style) -> i32 {
	ascent, _, line_h := ctx.text.metrics(ctx.text.ctx, style)
	return rect.y + ascent + max(0, (rect.h - line_h) / 2)
}

draw_text :: proc(ctx: ^Context, x: i32, baseline: i32, text: string, style: Text_Style, color: canvas.Color, max_w: i32) -> Error {
	if len(text) == 0 || max_w <= 0 {
		return nil
	}
	_, err := ctx.text.draw(ctx.text.ctx, &ctx.surface, x, baseline, text, style, color, max_w)
	if err != nil {
		return Ui_Error.Text_Failed
	}
	return nil
}

paint_button :: proc(ctx: ^Context, n: ^Node) -> Error {
	corners := effective_button_corners(ctx, n)
	if u32(n.c_style.border) != 0 && !n.c_disabled {
		paint_border_corners(ctx, n.c_rect, corners, n.c_style.border, n.c_style.border)
	} else if n.c_disabled {
		// Disabled primary is flat neutral like a disabled
		// default: uniform border, disabled ink, no accent.
		paint_border_corners(ctx, n.c_rect, corners, ctx.theme.border, ctx.theme.border)
	} else if n.c_primary {
		// Border main tone tracks the actual primary fill
		// (accent, hover tint or pressed shade); the bottom
		// edge takes its darker shade. One continuous 1px line.
		fill := widget_bg(ctx, n)
		paint_border_corners(ctx, n.c_rect, corners, fill, shade(fill, 3, 4))
	} else if n.c_danger {
		// Crisp 1px danger border, steady across hover/press
		// (only the fill shifts); bottom edge a darker shade.
		main := danger_border_of(ctx)
		paint_border_corners(ctx, n.c_rect, corners, main, shade(main, 85, 100))
	} else if !n.c_ghost {
		main := ctx.theme.border
		bottom := border_bottom_of(ctx)
		if n.pressed {
			main = bottom // pressed edge takes the darker tone
		}
		paint_border_corners(ctx, n.c_rect, corners, main, bottom)
	}
	color := ctx.theme.text
	if n.c_primary && !n.c_disabled {
		color = ctx.theme.accent_text
	}
	if n.c_danger && !n.c_disabled {
		color = danger_text_of(ctx)
	}
	if n.c_disabled {
		color = ctx.theme.disabled
	} else if u32(n.c_style.ink) != 0 {
		color = n.c_style.ink
	}
	// Disabled primary paints non-bold neutral ink density too:
	// measure already sized it non-bold (bold only when enabled
	// primary, see layout). Keep paint bold only then.
	bold := n.c_primary && !n.c_disabled
	return paint_button_content(ctx, n, bold, color)
}

paint_checkbox :: proc(ctx: ^Context, n: ^Node) -> Error {
	c := &ctx.surface
	rect := n.c_rect
	pad := cpad_px(ctx, n)
	box := scale_px(ctx, 16)
	gap := scale_px(ctx, ctx.theme.gap)
	bx := rect.x + pad
	by := rect.y + (rect.h - box) / 2
	brect := canvas.Rect{bx, by, box, box}
	rad := scale_px(ctx, ctx.theme.radius)
	if n.c_disabled {
		canvas.fill_rounded_rect(c, brect, rad, disabled_bg_of(ctx))
		paint_border(ctx, brect, rad, ctx.theme.border, ctx.theme.border)
	} else if n.c_value || n.c_indet {
		canvas.fill_rounded_rect(c, brect, rad, ctx.theme.accent)
		paint_border(ctx, brect, rad, ctx.theme.accent, shade(ctx.theme.accent, 7, 10))
	} else {
		canvas.fill_rounded_rect(c, brect, rad, ctx.theme.surface)
		paint_border(ctx, brect, rad, border_bottom_of(ctx), border_bottom_of(ctx))
	}
	if n.c_indet {
		// Tri-state dash: a crisp horizontal bar across the
		// box midline, spanning the check mark's extent.
		u := f32(ctx.scale) / 1000
		mark := ctx.theme.accent_text
		if n.c_disabled {
			mark = ctx.theme.disabled
		}
		canvas.stroke_line(c, f32(bx) + 3.5 * u, f32(by) + 8 * u, f32(bx) + 12.5 * u, f32(by) + 8 * u, f32(max(1, scale_px(ctx, 2))), mark)
	} else if n.c_value {
		// Real check mark in box coordinates (logical px scaled
		// by the frame scale), drawn over the box fill.
		u := f32(ctx.scale) / 1000
		pts := [3][2]f32{
			{f32(bx) + 3.5 * u, f32(by) + 8.5 * u},
			{f32(bx) + 6.5 * u, f32(by) + 11.5 * u},
			{f32(bx) + 12.5 * u, f32(by) + 4.5 * u},
		}
		mark := ctx.theme.accent_text
		if n.c_disabled {
			mark = ctx.theme.disabled
		}
		canvas.stroke_polyline(c, pts[:], f32(max(1, scale_px(ctx, 2))), mark)
	}
	style := committed_style(ctx, n, false)
	tx := bx + box + gap
	base := baseline_for(ctx, rect, style)
	color := label_color(ctx, n)
	return draw_text(ctx, tx, base, n.c_text, style, color, max(0, rect.x + rect.w - pad - tx))
}

paint_progress :: proc(ctx: ^Context, n: ^Node) {
	c := &ctx.surface
	// Thin 4px bar (scaled, clamped to the slot) centred in the
	// rect; the slot around it stays transparent (container bg).
	bar_h := min(n.c_rect.h, scale_px(ctx, 4))
	if bar_h <= 0 || n.c_rect.w <= 0 {
		return
	}
	bar := canvas.Rect{n.c_rect.x, n.c_rect.y + (n.c_rect.h - bar_h) / 2, n.c_rect.w, bar_h}
	radius := min(scale_px(ctx, ctx.theme.radius), bar_h / 2)
	canvas.fill_rounded_rect(c, bar, radius, ctx.theme.track)
	if n.c_prog_indet {
		paint_progress_indeterminate(ctx, n, bar)
		return
	}
	fw := i32(f32(bar.w) * n.c_frac)
	if fw > 0 {
		fr := bar
		fr.w = fw
		accent := ctx.theme.accent
		if n.c_disabled {
			accent = ctx.theme.disabled
		}
		canvas.fill_rounded_rect(c, fr, radius, accent)
	}
}

paint_text_field :: proc(ctx: ^Context, idx: i32) -> Error {
	n := &ctx.nodes[idx]
	c := &ctx.surface
	rect := n.c_rect
	radius := scale_px(ctx, ctx.theme.radius)
	focused := idx == ctx.focus_idx && n.generation == ctx.focus_gen && !n.c_disabled
	if n.c_invalid && !n.c_disabled {
		main := danger_border_of(ctx)
		paint_border(ctx, rect, radius, main, shade(main, 85, 100))
	} else if focused {
		// Focused field takes the focus colour as its border
		// (the generic focus band in paint_node sits directly
		// inside it, giving one readable thick accent edge).
		paint_border(ctx, rect, radius, ctx.theme.focus, ctx.theme.focus)
	} else if n.c_disabled {
		paint_border(ctx, rect, radius, ctx.theme.border, ctx.theme.border)
	} else {
		paint_border(ctx, rect, radius, ctx.theme.border, border_bottom_of(ctx))
	}
	mask_buf: [1024]u8
	pad := cpad_px(ctx, n)
	style := committed_style(ctx, n, false)
	ascent, _, line_h := ctx.text.metrics(ctx.text.ctx, style)
	base := rect.y + ascent + max(0, (rect.h - line_h) / 2)
	text := committed_text(ctx, n)
	max_w := max(0, rect.w - 2 * pad)
	color := ctx.theme.text
	if n.c_disabled {
		color = ctx.theme.disabled
	}
	display_text := text
	if n.c_password && len(text) > 0 {
		display_text = mask_into(mask_buf[:], text)
	}
	if len(display_text) == 0 && !n.c_disabled {
		// Placeholder (committed) shows muted when empty, the
		// same text sizing already uses in measure.
		display_text = n.c_ph
		color = ctx.theme.muted
	} else if len(display_text) == 0 {
		display_text = n.c_ph
	}
	lo := min(n.caret, n.anchor)
	hi := max(n.caret, n.anchor)
	if focused && lo != hi {
		// Selection highlight: the theme selection token is a
		// translucent accent-derived tint, so glyphs drawn over
		// it stay readable in both themes. Clipped to the field
		// interior (inside the 1px border) as well as the node
		// clip paint_node already applied.
		x0 := text_x_for_field(ctx, n, rect, pad, lo, style)
		x1 := text_x_for_field(ctx, n, rect, pad, hi, style)
		if x1 > x0 {
			bw := max(1, scale_px(ctx, 1))
			interior := canvas.Rect{rect.x + bw, rect.y + bw, max(0, rect.w - 2 * bw), max(0, rect.h - 2 * bw)}
			sel := rect_inter({x0, rect.y + max(0, (rect.h - line_h) / 2), x1 - x0, line_h}, interior)
			if rect_area(sel) {
				canvas.fill_rect(c, sel, ctx.theme.selection)
			}
		}
	}
	err := draw_text(ctx, rect.x + pad, base, display_text, style, color, max_w)
	if focused {
		cx := text_x_for_field(ctx, n, rect, pad, n.caret, style)
		top := base - ascent
		canvas.fill_rect(c, {cx, top, max(1, scale_px(ctx, 1)), line_h}, ctx.theme.focus)
	}
	return err
}

text_x_for :: proc(ctx: ^Context, rect: canvas.Rect, pad: i32, text: string, off: i32, style: Text_Style) -> i32 {
	off_c := clamp(off, 0, i32(len(text)))
	w, err := measure_w_cached(ctx, text[:off_c], style)
	if err != nil {
		return rect.x + pad
	}
	return rect.x + pad + w
}

// Scrollbar_Geom is the one geometry shared by painting, hit
// testing and thumb dragging for a vertical scrollbar. lane is
// the full-width hit lane (theme.scrollbar_w device px at the
// right edge); track/thumb are the slim painted rects centred
// in that lane (ceil(lane/2) device px: 6px at 1x in the default
// 12px lane, following theme overrides and frame scale).
// thumb_lane is the lane-width drag thumb at the painted
// thumb's y/h; hit_lane is lane clipped to the actually painted
// area (own rect/clip and ancestor clips, as paint applies).
Scrollbar_Geom :: struct {
	lane:       canvas.Rect,
	track:      canvas.Rect,
	thumb:      canvas.Rect,
	thumb_lane: canvas.Rect,
	hit_lane:   canvas.Rect,
	travel:     i32,
	max_scroll: i32,
}

// scrollbar_geom computes the shared geometry for committed
// scroll node idx. All proportional math is i64: rect.h^2 and
// travel*max_scroll each stay below 2^62 for i32 inputs.
scrollbar_geom :: proc(ctx: ^Context, idx: i32) -> (Scrollbar_Geom, bool) {
	g: Scrollbar_Geom
	if idx <= 0 || int(idx) >= len(ctx.nodes) {
		return g, false
	}
	n := &ctx.nodes[idx]
	rect := n.c_rect
	if !n.used || n.staged_new || n.kind != .Scroll_Area || !n.c_visible || n.c_disabled ||
	   rect.w <= 0 || rect.h <= 0 || n.content_h <= rect.h {
		return g, false
	}
	sw := scale_px(ctx, ctx.theme.scrollbar_w)
	if sw <= 0 || rect.w <= sw {
		return g, false
	}
	max_scroll64 := i64(n.content_h) - i64(rect.h)
	thumb_h64 := i64(rect.h) * i64(rect.h) / i64(n.content_h)
	if min_thumb := i64(scale_px(ctx, 12)); thumb_h64 < min_thumb {
		thumb_h64 = min_thumb
	}
	if thumb_h64 > i64(rect.h) {
		thumb_h64 = i64(rect.h)
	}
	if thumb_h64 < 1 {
		thumb_h64 = 1
	}
	thumb_h := i32(thumb_h64)
	travel64 := i64(rect.h) - thumb_h64
	scroll64 := clamp(i64(n.scroll_y), 0, max_scroll64)
	// Nearest rounding, matching the drag inverse in dispatch:
	// endpoints stay exact (0 at scroll 0, travel at max).
	thumb_off := i32((travel64 * scroll64 + max_scroll64 / 2) / max_scroll64)
	lane_x := sat_i32(i64(rect.x) + i64(rect.w) - i64(sw))
	paint_w := i32((i64(sw) + 1) / 2)
	if paint_w < 1 {
		paint_w = 1
	}
	paint_x := sat_i32(i64(lane_x) + i64(sw - paint_w) / 2)
	thumb_y := sat_i32(i64(rect.y) + i64(thumb_off))
	g.lane = {lane_x, rect.y, sw, rect.h}
	g.track = {paint_x, rect.y, paint_w, rect.h}
	g.thumb = {paint_x, thumb_y, paint_w, thumb_h}
	g.thumb_lane = {lane_x, thumb_y, sw, thumb_h}
	g.travel = i32(travel64)
	g.max_scroll = i32(max_scroll64)
	visible := rect_inter(rect, rect_inter(n.c_clip, ancestor_clip_of(ctx, idx)))
	g.hit_lane = rect_inter(g.lane, visible)
	return g, true
}

paint_scrollbar :: proc(ctx: ^Context, idx: i32) -> Error {
	g, ok := scrollbar_geom(ctx, idx)
	if !ok {
		return nil
	}
	c := &ctx.surface
	canvas.fill_rect(c, g.track, ctx.theme.track)
	canvas.fill_rect(c, g.thumb, ctx.theme.thumb)
	return nil
}

// thumb_rect_of returns the lane-width drag thumb for a scroll
// node, clipped to the painted hit lane.
thumb_rect_of :: proc(ctx: ^Context, idx: i32) -> (canvas.Rect, bool) {
	g, ok := scrollbar_geom(ctx, idx)
	if !ok {
		return {}, false
	}
	return rect_inter(g.thumb_lane, g.hit_lane), true
}
