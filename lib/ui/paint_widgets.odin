// Per-widget painting (review split of paint.odin): the paint_widget
// switch and each widget kind's painter, plus the vertical
// scrollbar geometry. Pure move, no behaviour change.
package ui

import "onaz:gfx/canvas"
import dl "onaz:gfx/display_list"
import theme "onaz:ui/theme"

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
		if n.c_gap_x & LABEL_ELLIPSIS != 0 || Align(n.c_gap_y) == .Center || Align(n.c_gap_y) == .End {
			return paint_label_single(ctx, n)
		}
		return paint_text_node(ctx, n, n.c_text, false, label_color(ctx, n))
	case .Button:
		return paint_button(ctx, n)
	case .Checkbox:
		return paint_checkbox(ctx, n)
	case .Progress:
		paint_progress(ctx, n)
		return nil
	case .Text_Field, .Number_Input:
		return paint_text_field(ctx, idx)
	case .Combo_Box:
		return paint_combo_box(ctx, idx)
	case .Tree_View:
		return paint_tree_view(ctx, idx)
	case .Collapsing_Header:
		return paint_collapsing_header(ctx, idx)
	case .Search_Field:
		return paint_search_field(ctx, idx)
	case .Stepper:
		return paint_stepper(ctx, n)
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
	if n.c_disabled && !fades_when_disabled(n.kind) {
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

// pack_text_style packs Text_Style losslessly into a display_list font key.
pack_text_style :: proc(style: Text_Style) -> u64 {
	v := u64(u32(style.size_px))
	v |= u64(u16(style.weight)) << 32
	if style.bold {
		v |= 1 << 48
	}
	if style.italic {
		v |= 1 << 49
	}
	return v
}

// unpack_text_style restores a Text_Style packed by pack_text_style.
unpack_text_style :: proc(font: u64) -> Text_Style {
	return Text_Style{
		size_px = i32(u32(font)),
		weight  = i16(u16(font >> 32)),
		bold    = (font & (1 << 48)) != 0,
		italic  = (font & (1 << 49)) != 0,
	}
}

// record_text records text into l with Bangla-safe vertical padding.
record_text :: proc(l: ^dl.List, text_iface: Text_Iface, x: i32, baseline: i32, str: string, style: Text_Style, color: canvas.Color, max_w: i32) {
	if l == nil || len(str) == 0 || max_w <= 0 || text_iface.metrics == nil {
		return
	}
	ascent, descent, line_h := text_iface.metrics(text_iface.ctx, style)
	pad_y := max(max(ascent / 2, line_h / 2), 4)
	bounds := canvas.Rect{
		sat_i32(i64(x) - 2),
		sat_i32(i64(baseline) - i64(ascent) - i64(pad_y)),
		sat_add(max_w, 4),
		sat_i32(i64(ascent) + i64(descent) + i64(pad_y) * 2),
	}
	dl.text(l, bounds, x, baseline, str, color, max_w, pack_text_style(style))
}

draw_text :: proc(ctx: ^Context, x: i32, baseline: i32, text: string, style: Text_Style, color: canvas.Color, max_w: i32) -> Error {
	record_text(ctx.dl, ctx.text, x, baseline, text, style, color, max_w)
	return nil
}

// primary_fill_ref is the fill primary contrast is judged
// against: an explicit style fill wins, else the rest accent.
// Hover/pressed tints animate around it and keep the shipped
// ink (the light hover tint keeps white, as before).
primary_fill_ref :: proc(ctx: ^Context, n: ^Node) -> canvas.Color {
	if u32(n.c_style.bg) != 0 {
		return n.c_style.bg
	}
	return ctx.theme.accent
}

// primary_ink is the text/icon ink on a primary (accent-filled)
// button: the theme accent_text while it meets WCAG AA (4.5:1)
// against the actual fill, else the best-contrast candidate
// among white, black and the UIS accent_ink/accent_stroke
// tokens. The shipped light/dark accent_text values pass, so
// the default look is unchanged; a host-set bright accent with
// a stale white accent_text (the dark "Start Download" case)
// falls back to a passing ink instead of 1.9:1 white.
// accent_ink/accent_stroke alone cannot pass (they sit within
// ~1.1-1.4:1 of the fill), so they are candidates, never the
// forced choice.
primary_ink :: proc(ctx: ^Context, fill: canvas.Color) -> canvas.Color {
	best := ctx.theme.accent_text
	best_cr := theme.contrast_ratio(best, fill)
	if best_cr >= 4.5 {
		return best
	}
	cands := [5]canvas.Color{
		opaque_color(0xffffff), opaque_color(0x000000),
		theme.accent_ink_of(ctx.theme), theme.accent_stroke_of(ctx.theme),
		theme.on_accent_ink(fill),
	}
	for c in cands {
		if cr := theme.contrast_ratio(c, fill); cr > best_cr {
			best, best_cr = c, cr
		}
	}
	return best
}

opaque_color :: proc(rgb: u32) -> canvas.Color {
	return canvas.Color(0xff00_0000 | rgb)
}

// paint_control_border draws the border of a button or icon button:
// filled buttons take their own fill, ghosts have none.
paint_control_border :: #force_inline proc(ctx: ^Context, n: ^Node, corners: canvas.Corner_Radii, held: bool) {
	rect := n.c_rect
	if u32(n.c_style.border) != 0 && !n.c_disabled {
		paint_border_corners(ctx, rect, corners, n.c_style.border, n.c_style.border)
		return
	}
	if n.c_ghost {
		return
	}
	// A plain theme has no accent or danger fill to outline with.
	// A danger button without a danger fill keeps the neutral outline.
	filled := n.c_primary || (n.c_danger && u32(ctx.theme.danger_bg) != 0)
	if filled && ctx.theme.radius > 0 {
		fill := widget_bg(ctx, n)
		paint_border_corners(ctx, rect, corners, fill, fill)
		return
	}
	main := theme.line_strong_of(ctx.theme)
	bottom := border_bottom_of(ctx)
	if held {
		main = bottom
	}
	paint_border_corners(ctx, rect, corners, main, bottom)
}

// control_ink is the text and icon colour of a button or icon button.
control_ink :: #force_inline proc(ctx: ^Context, n: ^Node) -> canvas.Color {
	if u32(n.c_style.ink) != 0 {
		return n.c_style.ink
	}
	if n.c_primary {
		return primary_ink(ctx, primary_fill_ref(ctx, n))
	}
	if n.c_danger {
		return theme.on_danger_of(ctx.theme)
	}
	return ctx.theme.text
}

paint_button :: proc(ctx: ^Context, n: ^Node) -> Error {
	paint_control_border(ctx, n, effective_button_corners(ctx, n), n.pressed)
	return paint_button_content(ctx, n, false, control_ink(ctx, n))
}

paint_checkbox :: proc(ctx: ^Context, n: ^Node) -> Error {
	rect := n.c_rect
	pad := cpad_px(ctx, n)
	gap := scale_px(ctx, ctx.theme.gap)
	brect := check_box_rect(ctx, n)
	bx, by, box := brect.x, brect.y, brect.w
	rad := scale_px(ctx, theme.radius_s_of(ctx.theme))
	// blend_color returns the end colours exactly at 0 and 1.
	on_t := anim_value_t(ctx, n)
	dl.fill_rounded_rect(ctx.dl, brect, rad, blend_color(theme.field_bg_of(ctx.theme), ctx.theme.accent, on_t))
	line := blend_color(theme.control_outline_of(ctx.theme), ctx.theme.accent, on_t)
	paint_border(ctx, brect, rad, line, line)
	if n.c_indet {
		// Tri-state dash: a crisp horizontal bar across the
		// box midline, spanning the check mark's extent.
		u := f32(ctx.scale) / 1000
		mark := primary_ink(ctx, ctx.theme.accent)
		dl.stroke_line(ctx.dl, f32(bx) + 3.5 * u, f32(by) + 8 * u, f32(bx) + 12.5 * u, f32(by) + 8 * u, f32(max(1, scale_px(ctx, 2))), mark)
	} else if n.c_value {
		// Real check mark in box coordinates (logical px scaled
		// by the frame scale), drawn over the box fill.
		u := f32(ctx.scale) / 1000
		pts := [3][2]f32{
			{f32(bx) + 3.5 * u, f32(by) + 8.5 * u},
			{f32(bx) + 6.5 * u, f32(by) + 11.5 * u},
			{f32(bx) + 12.5 * u, f32(by) + 4.5 * u},
		}
		mark := primary_ink(ctx, ctx.theme.accent)
		dl.stroke_polyline(ctx.dl, pts[:], f32(max(1, scale_px(ctx, 2))), mark)
	}
	style := committed_style(ctx, n, false)
	tx := bx + box + gap
	base := baseline_for(ctx, rect, style)
	color := label_color(ctx, n)
	return draw_text(ctx, tx, base, n.c_text, style, color, max(0, rect.x + rect.w - pad - tx))
}

paint_progress :: proc(ctx: ^Context, n: ^Node) {
	// Thin bar (scaled, clamped to the slot) centred in the
	// rect; the slot around it stays transparent (container bg).
	// Thickness is the committed logical px (default 4).
	thick := n.c_cols if n.c_cols > 0 else PROGRESS_THICK_DEFAULT
	bar_h := min(n.c_rect.h, scale_px(ctx, thick))
	if bar_h <= 0 || n.c_rect.w <= 0 {
		return
	}
	bar := canvas.Rect{n.c_rect.x, n.c_rect.y + (n.c_rect.h - bar_h) / 2, n.c_rect.w, bar_h}
	radius := round_radius(ctx, bar_h)
	dl.fill_rounded_rect(ctx.dl, bar, radius, ctx.theme.track)
	if n.c_prog_indet {
		paint_progress_indeterminate(ctx, n, bar)
		return
	}
	// The painted fraction slides; a11y reads the real c_frac.
	fw := i32(f32(bar.w) * clamp(anim_value_t(ctx, n), 0, 1))
	if fw > 0 {
		fr := bar
		fr.w = fw
		accent := ctx.theme.accent
		if n.c_disabled {
			accent = ctx.theme.disabled
		}
		dl.fill_rounded_rect(ctx.dl, fr, radius, accent)
	}
}

// round_radius is the corner of pill and round parts of thickness h;
// a square theme keeps them square.
round_radius :: proc(ctx: ^Context, h: i32) -> i32 {
	return h / 2 if ctx.theme.radius > 0 else 0
}

// field_band is the text line inside a field with the same space above
// and below it; an odd remainder goes to the band.
field_band :: proc(rect: canvas.Rect, line_h: i32) -> (y: i32, h: i32) {
	v := max(0, (rect.h - line_h) / 2)
	return rect.y + v, rect.h - 2 * v
}

// paint_field_border draws the border of a text entry box.
paint_field_border :: proc(ctx: ^Context, n: ^Node, rect: canvas.Rect, radius: i32, focused: bool) {
	line := theme.line_strong_of(ctx.theme)
	if u32(n.c_style.border) != 0 && !n.c_disabled {
		line = n.c_style.border
	}
	if n.c_invalid && !n.c_disabled {
		line = danger_border_of(ctx)
		if !focused && ctx.theme.focus_gap > 0 {
			bw := max(1, scale_px(ctx, BORDER_W))
			dl.stroke_rounded_rect(ctx.dl, inset_rect(rect, -bw), radius + bw, bw, line)
		}
	} else if focused {
		line = ctx.theme.accent if ctx.theme.focus_gap > 0 else ctx.theme.focus
	}
	paint_border(ctx, rect, radius, line, line)
}

// text_field_radius is the committed corner radius for a text
// field: a style radius override wins, else the medium theme
// radius token (radius_m, falling back to radius) — the same
// token search_field and select_button paint with.
text_field_radius :: proc(ctx: ^Context, n: ^Node) -> i32 {
	if radius, ok := n.c_style.radius.?; ok {
		return scale_px(ctx, max(0, radius))
	}
	return scale_px(ctx, theme.radius_m_of(ctx.theme))
}

paint_text_field :: proc(ctx: ^Context, idx: i32) -> Error {
	n := &ctx.nodes[idx]
	rect := n.c_rect
	radius := text_field_radius(ctx, n)
	focused := idx == ctx.focus_idx && n.generation == ctx.focus_gen && !n.c_disabled
	paint_field_border(ctx, n, rect, radius, focused)
	mask_buf: [1024]u8
	pad := cpad_px(ctx, n)
	style := committed_style(ctx, n, false)
	ascent, descent, line_h := ctx.text.metrics(ctx.text.ctx, style)
	base := rect.y + ascent + max(0, (rect.h - line_h) / 2)
	text := committed_text(ctx, n)
	slot := icon_slot_w(ctx, n.c_icon_ref, 16)
	max_w := max(0, rect.w - 2 * pad - slot)
	color := ctx.theme.text
	// IME preedit (U4): prefix + underlined preedit + suffix,
	// caret and selection inside the preedit. The committed
	// buffer (and placeholder when empty-but-composing) is
	// untouched until commit.
	if ilo, ihi, ime_on := ime_range(ctx, n); ime_on && !n.c_disabled {
		if slot > 0 {
			isize := min(scale_px(ctx, 16), rect.h)
			if isize > 0 {
				icol := ctx.theme.muted
				record_icon_ref(ctx.dl, n.c_icon_ref, rect.x + pad, rect.y + (rect.h - isize) / 2, isize, icol)
			}
		}
		pre_buf: [1024]u8
		suf_buf: [1024]u8
		pre := ime_text(ctx)
		if n.c_password {
			pre = mask_into(pre_buf[:], pre)
		}
		prefix := text[:ilo]
		suffix := text[ihi:]
		if n.c_password {
			prefix = mask_into(mask_buf[:], text[:ilo])
			suffix = mask_into(suf_buf[:], text[ihi:])
		}
		err := draw_text(ctx, rect.x + pad + slot, base, prefix, style, color, max_w)
		x := sat_add(rect.x + pad + slot, text_w_or(ctx, prefix, style))
		// Selection inside the preedit.
		{
			slo, shi := ime_disp_sel(ctx, n)
			if shi > slo {
				sx0 := sat_add(x, text_w_or(ctx, pre[:clamp(ctx.ime_cb, 0, i32(len(pre)))], style))
				sx1 := sat_add(x, text_w_or(ctx, pre[:clamp(ctx.ime_ce, 0, i32(len(pre)))], style))
				if sx1 > sx0 {
					top := rect.y + max(0, (rect.h - line_h) / 2)
					dl.fill_rect(ctx.dl, {sx0, top, sx1 - sx0, line_h}, ctx.theme.selection)
				}
			}
		}
		if e := draw_text(ctx, x, base, pre, style, color, max(0, max_w - text_w_or(ctx, prefix, style))); e != nil && err == nil {
			err = e
		}
		ime_paint_underline(ctx, x, base, descent, text_w_or(ctx, pre, style), color)
		x = sat_add(x, text_w_or(ctx, pre, style))
		if e := draw_text(ctx, x, base, suffix, style, color, max(0, max_w - text_w_or(ctx, prefix, style) - text_w_or(ctx, pre, style))); e != nil && err == nil {
			err = e
		}
		if focused {
			cx := text_x_for_ime_caret(ctx, n, rect, pad, style)
			top := base - ascent
			dl.fill_rect(ctx.dl, {cx, top, max(1, scale_px(ctx, 1)), line_h}, ctx.theme.focus)
		}
		return err
	}
	display_text := text
	if n.c_password && len(text) > 0 {
		display_text = mask_into(mask_buf[:], text)
	}
	if len(display_text) == 0 {
		// Placeholder (committed) shows muted when empty, the
		// same text sizing already uses in measure.
		display_text = n.c_ph
		color = ctx.theme.muted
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
			band_y, band_h := field_band(rect, line_h)
			sel := rect_inter({x0, band_y, x1 - x0, band_h}, interior)
			if rect_area(sel) {
				dl.fill_rect(ctx.dl, sel, ctx.theme.selection)
			}
		}
	}
	if slot > 0 {
		isize := min(scale_px(ctx, 16), rect.h)
		if isize > 0 {
			icol := ctx.theme.muted
			record_icon_ref(ctx.dl, n.c_icon_ref, rect.x + pad, rect.y + (rect.h - isize) / 2, isize, icol)
		}
	}
	err := draw_text(ctx, rect.x + pad + slot, base, display_text, style, color, max_w)
	if focused {
		cx := text_x_for_field(ctx, n, rect, pad, n.caret, style)
		top := base - ascent
		dl.fill_rect(ctx.dl, {cx, top, max(1, scale_px(ctx, 1)), line_h}, ctx.theme.focus)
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

// scrollbar_thumb_w is the painted thumb width in a lane of sw px.
scrollbar_thumb_w :: proc(ctx: ^Context, sw: i32) -> i32 {
	return max(1, sw - 2 * scale_px(ctx, SCROLLBAR_INSET))
}

// paint_thumb draws a round scrollbar thumb.
paint_thumb :: proc(ctx: ^Context, thumb: canvas.Rect) {
	dl.fill_rounded_rect(ctx.dl, thumb, round_radius(ctx, min(thumb.w, thumb.h)), ctx.theme.thumb)
}

// Scrollbar_Geom is the one geometry shared by painting, hit
// testing and thumb dragging for a vertical scrollbar. lane is
// the full-width hit lane (theme.scrollbar_w device px at the
// right edge); track/thumb are the slim painted rects centred
// SCROLLBAR_INSET in from each lane edge (4px at 1x in the default
// 10px lane, following theme overrides and frame scale).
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
	paint_w := scrollbar_thumb_w(ctx, sw)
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
	paint_thumb(ctx, g.thumb)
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

