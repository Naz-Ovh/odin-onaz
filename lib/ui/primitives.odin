// Refresh primitives (UIS): chip, segmented control, select
// button and sidebar nav row, and the bare switch's measure. Each
// follows the button or tabs activation rules.
package ui

import "onaz:gfx/canvas"

// count_format writes v decimal into buf; returns the length.
count_format :: proc(buf: []u8, v: i32) -> int {
	if len(buf) == 0 {
		return 0
	}
	neg := v < 0
	u: u64 = u64(-i64(v)) if neg else u64(v)
	tmp: [16]u8
	n := 0
	if u == 0 {
		tmp[0] = '0'
		n = 1
	}
	for u > 0 {
		tmp[n] = u8('0' + u % 10)
		n += 1
		u /= 10
	}
	out := 0
	if neg {
		buf[out] = '-'
		out += 1
	}
	for i := n - 1; i >= 0; i -= 1 {
		buf[out] = tmp[i]
		out += 1
	}
	return out
}

// count_text_w measures a count with the node staged style.
count_text_w :: proc(ctx: ^Context, n: ^Node, v: i32, bold: bool = false) -> i32 {
	buf: [16]u8
	m := count_format(buf[:], v)
	w, _ := measure_w_cached(ctx, string(buf[:m]), staged_style(ctx, n, bold))
	return max(0, w)
}

// ---- chip ----

Chip_Opts :: struct {
	using common: Common_Opts,
	selected:     bool,
	dot:          canvas.Color,
	count:        i32,
	show_count:   bool,
}

// chip is a pill toggle/filter button: optional colour dot,
// text, optional trailing count. clicked follows button rule.
chip :: proc(ctx: ^Context, text: string, opts := Chip_Opts{}, loc := #caller_location) -> (clicked: bool) {
	idx, n := stage_leaf(ctx, opts.common, .Chip, text, loc)
	if n == nil {
		return false
	}
	cnt := opts.count if opts.show_count else -1
	if opts.selected != n.c_value || opts.dot != n.c_bg || cnt != n.c_cols {
		n.prop_changed = true
	}
	n.s_value = opts.selected
	n.s_bg = opts.dot
	n.s_cols = cnt
	n.s_rounding, n.s_corners = .Full, {}
	if !activated(n, opts.common) {
		return false
	}
	ctx.clicked_idx = idx
	return true
}

measure_chip :: proc(ctx: ^Context, n: ^Node) -> Error {
	style := staged_style(ctx, n, false)
	_, _, line_h := ctx.text.metrics(ctx.text.ctx, style)
	pad := pad_px(ctx, n)
	tw, terr := measure_w_cached(ctx, n.s_text, style)
	if terr != nil {
		return Ui_Error.Text_Failed
	}
	w := sat_add(tw, sat_add(pad, pad))
	if u32(n.s_bg) != 0 {
		w = sat_add(w, sat_add(scale_px(ctx, 8), scale_px(ctx, 7)))
	}
	if n.s_cols >= 0 {
		w = sat_add(w, sat_add(scale_px(ctx, 6), count_text_w(ctx, n, n.s_cols)))
	}
	half_pad := max(1, style_vpad_px(ctx, n) / 2)
	h := max(scale_px(ctx, 28), sat_add(line_h, sat_add(half_pad, half_pad)))
	n.pref_w, n.min_w = max(0, w), max(0, w)
	n.pref_h, n.min_h = h, h
	return nil
}

// ---- segmented ----

Segmented_Opts :: struct {
	using common: Common_Opts,
	icons:        []Icon_Ref, // per item, parallel to labels; a short slice leaves the rest label-only, nil = label-only everywhere
}

SEGM_TRACK_PAD :: 1
SEGM_GAP :: 1
SEGM_SEG_PAD_X :: 9
SEGM_H :: BUTTON_H

// segmented is the pill-track segmented control: one raised
// segment at a time. It moves active like tabs; a negative active
// shows none, as when a custom value matches no preset.
segmented :: proc(ctx: ^Context, labels: []string, active: ^int, opts := Segmented_Opts{}, loc := #caller_location) -> (changed: bool) {
	if active == nil {
		latch_at(ctx, Ui_Error.Bad_Input, loc)
		return false
	}
	idx, n := resolve_at(ctx, opts.common, .Segmented, loc)
	if n == nil {
		return false
	}
	a11y_stage_override(ctx, idx, opts.name, opts.description, false)
	if len(labels) == 0 {
		if failed(ctx, set_props(ctx, n, "", opts.name, opts.disabled, !opts.hidden, opts.grow, opts.align), loc) {
			return false
		}
		set_node_style(ctx, n, opts.style)
		n.s_cols, n.s_active, n.s_pad, n.s_gap = 0, 0, -1, -1
		n.s_ph = ""
		return false
	}
	changed = stage_tab_strip(ctx, n, labels, opts.icons, active, -1, opts.common, loc)
	n.s_pad, n.s_gap = 0, 0
	n.s_rounding = .Custom
	n.s_corners = canvas.Corner_Radii{9, 9, 9, 9}
	return changed
}

segm_seg_w_staged :: proc(ctx: ^Context, n: ^Node, label: string, idx: i32, is_active: bool = false) -> i32 {
	style := staged_style(ctx, n, is_active)
	tw, _ := measure_w_cached(ctx, label, style)
	p := scale_px(ctx, SEGM_SEG_PAD_X)
	w := sat_add(max(0, tw), sat_add(p, p))
	w = sat_add(w, icon_slot_w(ctx, tab_icon_at(n.s_ph, idx), TAB_ICON_SIZE))
	return max(0, w)
}

measure_segmented :: proc(ctx: ^Context, n: ^Node) -> Error {
	total := sat_add(scale_px(ctx, SEGM_TRACK_PAD), scale_px(ctx, SEGM_TRACK_PAD))
	count := max(0, n.s_cols)
	for i: i32 = 0; i < count; i += 1 {
		total = sat_add(total, segm_seg_w_staged(ctx, n, tabs_label_at(n.s_text, i), i, i == n.s_active))
		if i > 0 {
			total = sat_add(total, scale_px(ctx, SEGM_GAP))
		}
	}
	h := scale_px(ctx, SEGM_H)
	n.pref_w, n.min_w = max(0, total), max(0, total)
	n.pref_h, n.min_h = h, h
	return nil
}

segm_seg_rect :: proc(ctx: ^Context, n: ^Node, idx: i32) -> (canvas.Rect, bool) {
	count := tabs_count_committed(n)
	if idx < 0 || idx >= count {
		return {}, false
	}
	x := sat_add(n.c_rect.x, scale_px(ctx, SEGM_TRACK_PAD))
	p := scale_px(ctx, SEGM_SEG_PAD_X)
	active := n.c_active // -1 = none active; never clamps to 0
	for i: i32 = 0; i < idx; i += 1 {
		tw, _ := measure_w_cached(ctx, tabs_label_at(n.c_text, i), committed_style(ctx, n, i == active))
		sw := sat_add(sat_add(max(0, tw), sat_add(p, p)), icon_slot_w(ctx, tab_icon_at(n.c_ph, i), TAB_ICON_SIZE))
		x = sat_add(x, sat_add(sw, scale_px(ctx, SEGM_GAP)))
	}
	tw, _ := measure_w_cached(ctx, tabs_label_at(n.c_text, idx), committed_style(ctx, n, idx == active))
	w := sat_add(max(0, tw), sat_add(p, p))
	w = max(0, sat_add(w, icon_slot_w(ctx, tab_icon_at(n.c_ph, idx), TAB_ICON_SIZE)))
	inset := scale_px(ctx, SEGM_TRACK_PAD)
	return {x, sat_add(n.c_rect.y, inset), w, max(0, n.c_rect.h - 2 * inset)}, true
}

segm_at_x :: proc(ctx: ^Context, n: ^Node, x: i32, y: i32) -> i32 {
	count := tabs_count_committed(n)
	for i: i32 = 0; i < count; i += 1 {
		seg, ok := segm_seg_rect(ctx, n, i)
		if ok && rect_contains(seg, x, y) {
			return i
		}
	}
	return -1
}

// ---- select button ----

Select_Button_Opts :: struct {
	using common: Common_Opts,
}

theme_radius_m :: proc(ctx: ^Context) -> i32 {
	return ctx.theme.radius_m if ctx.theme.radius_m != 0 else ctx.theme.radius
}

// select_button is the settings select: current value plus a
// chevron. It reports clicked like button; opening the list
// is the app's own popup/menu work.
select_button :: proc(ctx: ^Context, text: string, opts := Select_Button_Opts{}, loc := #caller_location) -> (clicked: bool) {
	idx, n := stage_leaf(ctx, opts.common, .Select_Button, text, loc)
	if n == nil {
		return false
	}
	corners := canvas.corners_all(theme_radius_m(ctx))
	if corners != n.c_corners || n.c_rounding != .Custom {
		n.prop_changed = true
	}
	n.s_rounding = .Custom
	n.s_corners = corners
	if !activated(n, opts.common) {
		return false
	}
	ctx.clicked_idx = idx
	return true
}

measure_select_button :: proc(ctx: ^Context, n: ^Node) -> Error {
	style := staged_style(ctx, n, false)
	_, _, line_h := ctx.text.metrics(ctx.text.ctx, style)
	pad := pad_px(ctx, n)
	tw, terr := measure_w_cached(ctx, n.s_text, style)
	if terr != nil {
		return Ui_Error.Text_Failed
	}
	w := sat_add(sat_add(max(0, tw), pad), sat_add(scale_px(ctx, BUTTON_ICON_GAP), scale_px(ctx, SELECT_CHEV)))
	w = sat_add(w, scale_px(ctx, SELECT_PAD_R + BORDER_W))
	half_pad := max(1, style_vpad_px(ctx, n) / 2)
	// The dropdown is as high as a text field; a taller
	// line/pad still wins.
	h := max(scale_px(ctx, FIELD_H), sat_add(line_h, sat_add(half_pad, half_pad) if n.s_style.pad_y != nil else 2 * scale_px(ctx, BORDER_W)))
	n.pref_w, n.min_w = max(0, w), max(0, w)
	n.pref_h, n.min_h = h, h
	// Style width/height fix the measured axis (min too),
	// like every other leaf (measure_node also applies it).
	apply_style_sizes(ctx, n)
	return nil
}

// ---- nav row ----

Nav_Row_Opts :: struct {
	using common: Common_Opts,
	count:        i32,
	show_count:   bool,
}

// nav_row is one sidebar entry: icon (nil is no slot), text and
// trailing count, selected state in accent_weak. clicked follows
// the button rule.
nav_row :: proc(ctx: ^Context, text: string, icon: Icon_Ref, selected: bool, opts := Nav_Row_Opts{}, loc := #caller_location) -> (clicked: bool) {
	idx, n := stage_leaf(ctx, opts.common, .Nav_Row, text, loc)
	if n == nil {
		return false
	}
	cnt := opts.count if opts.show_count else -1
	if selected != n.c_value || cnt != n.c_cols || icon != n.c_icon_ref {
		n.prop_changed = true
	}
	n.s_value = selected
	n.s_icon_ref = icon
	n.s_indet = !icon_ref_empty(icon)
	n.s_cols = cnt
	n.s_rounding = .Custom
	n.s_corners = canvas.corners_all(theme_radius_m(ctx))
	if !activated(n, opts.common) {
		return false
	}
	ctx.clicked_idx = idx
	return true
}

measure_nav_row :: proc(ctx: ^Context, n: ^Node) -> Error {
	style := staged_style(ctx, n, n.s_value)
	_, _, line_h := ctx.text.metrics(ctx.text.ctx, style)
	pad := pad_px(ctx, n)
	tw, terr := measure_w_cached(ctx, n.s_text, style)
	if terr != nil {
		return Ui_Error.Text_Failed
	}
	w := sat_add(max(0, tw), sat_add(pad, pad))
	if n.s_indet {
		w = sat_add(w, sat_add(scale_px(ctx, ICON_SIZE), scale_px(ctx, NAV_GAP)))
	}
	if n.s_cols >= 0 {
		w = sat_add(w, sat_add(scale_px(ctx, NAV_GAP), count_text_w(ctx, n, n.s_cols, n.s_value)))
	}
	half_pad := max(1, style_vpad_px(ctx, n) / 2)
	h := max(scale_px(ctx, NAV_H), sat_add(line_h, sat_add(half_pad, half_pad) if n.s_style.pad_y != nil else 0))
	n.pref_w, n.min_w = max(0, w), max(0, w)
	n.pref_h, n.min_h = h, h
	return nil
}

// ---- toggle switch: a toggle without text ----

measure_toggle_switch :: proc(ctx: ^Context, n: ^Node) -> Error {
	pad := pad_px(ctx, n)
	w := sat_add(scale_px(ctx, TOGGLE_W), sat_add(pad, pad))
	h := scale_px(ctx, TOGGLE_H)
	n.pref_w, n.min_w = max(0, w), max(0, w)
	n.pref_h, n.min_h = max(0, h), max(0, h)
	return nil
}
