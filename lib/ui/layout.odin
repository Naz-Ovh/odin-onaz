// Measure and arrange passes over the staged tree (ui-core.md section 7).
package ui

import "onaz:gfx/canvas"

// sat_i32 clamps an i64 layout value into i32 range; layout
// arithmetic widened to i64 never wraps.
sat_i32 :: proc(v: i64) -> i32 {
	if v > i64(max(i32)) {
		return max(i32)
	}
	if v < i64(min(i32)) {
		return min(i32)
	}
	return i32(v)
}

// grow_share is floor(pool*grow/total) for non-negative inputs
// with total > 0, computed without forming pool*grow: callers
// bound pool by a clamped i32 avail, so each product here is
// <= max(i32)^2 < 2^63 and the result is <= pool.
grow_share :: proc(pool: i64, grow: i64, total: i64) -> i64 {
	q := pool / total
	r := pool % total
	return q * grow + r * grow / total
}

text_style :: proc(ctx: ^Context, bold: bool) -> Text_Style {
	return Text_Style{size_px = scale_px(ctx, ctx.theme.font_size), bold = bold}
}

// side_space is the default side space of the kinds whose space differs
// from the theme pad (zero = theme pad), border included. It has 256
// slots so that a u8 index needs no bounds check.
@(private = "file", rodata)
side_space := [256]u8{
	int(Kind.Button) = BUTTON_PAD_X + BORDER_W,
	int(Kind.Select_Button) = SELECT_PAD_L + BORDER_W,
	int(Kind.Text_Field) = FIELD_PAD_X + BORDER_W,
	int(Kind.Number_Input) = FIELD_PAD_X + BORDER_W,
	int(Kind.Search_Field) = FIELD_PAD_X + BORDER_W,
	int(Kind.Combo_Box) = FIELD_PAD_X + BORDER_W,
	int(Kind.Text_Area) = FIELD_PAD_X + BORDER_W,
	int(Kind.Nav_Row) = NAV_PAD_X,
	int(Kind.Card) = CARD_PAD + BORDER_W,
	int(Kind.Settings_Card) = CARD_PAD + BORDER_W,
	int(Kind.Group_Box) = CARD_PAD + BORDER_W,
	int(Kind.Tabs) = TAB_PAD_X,
}

// default_pad is a node's unset side space in logical px.
default_pad :: #force_inline proc(ctx: ^Context, kind: Kind) -> i32 {
	v := i32(side_space[u8(kind)])
	return v if v != 0 else ctx.theme.pad
}

pad_px :: proc(ctx: ^Context, n: ^Node) -> i32 {
	v := n.s_pad
	if v < 0 {
		v = default_pad(ctx, n.kind)
	}
	return scale_px(ctx, v)
}

gap_px :: proc(ctx: ^Context, n: ^Node) -> i32 {
	v := n.s_gap
	if v < 0 {
		v = ctx.theme.gap
	}
	return scale_px(ctx, v)
}

// longest_word_w measures the widest space-separated word.
longest_word_w :: proc(ctx: ^Context, text: string, style: Text_Style) -> (i32, Error) {
	best: i32 = 0
	start := 0
	for i in 0..=len(text) {
		if i == len(text) || text[i] == ' ' {
			w, err := measure_w_cached(ctx, text[start:i], style)
			if err != nil {
				return 0, Ui_Error.Text_Failed
			}
			best = max(best, w)
			start = i + 1
		}
	}
	return best, nil
}

leaf_sizes :: proc(ctx: ^Context, n: ^Node, text: string, bold: bool, wrap_min: bool, control_h: i32 = 0) -> Error {
	style := staged_style(ctx, n, bold)
	_, _, line_h := ctx.text.metrics(ctx.text.ctx, style)
	pad := pad_px(ctx, n)
	pref_w, err := measure_w_cached(ctx, text, style)
	if err != nil {
		return Ui_Error.Text_Failed
	}
	n.pref_w = max(0, sat_add(pref_w, sat_add(pad, pad)))
	n.min_w = n.pref_w
	if wrap_min {
		lw, werr := longest_word_w(ctx, text, style)
		if werr != nil {
			return werr
		}
		n.min_w = max(0, sat_add(lw, sat_add(pad, pad)))
	}
	// A control without its own vertical padding is its nominal height,
	// or the line inside the border when that is taller.
	if control_h > 0 && n.s_style.pad_y == nil {
		n.pref_h = max(scale_px(ctx, control_h), sat_add(line_h, 2 * scale_px(ctx, BORDER_W)))
	} else {
		half_pad := max(1, style_vpad_px(ctx, n) / 2)
		n.pref_h = max(0, sat_add(line_h, sat_add(half_pad, half_pad)))
		if control_h > 0 {
			n.pref_h = max(n.pref_h, scale_px(ctx, control_h))
		}
	}
	n.min_h = n.pref_h
	return nil
}

// measure_label_node sizes a label. Unwrapped labels keep the
// leaf_sizes one-line path. Wrapped labels prefer the unwrapped
// width, shrink to the longest word, and take their height from
// the line count at the width hint (s_size, set by the layout
// adjust pass from the arranged width; 0 = unwrapped hint).
measure_label_node :: proc(ctx: ^Context, n: ^Node) -> Error {
	if n.s_gap_x & LABEL_WRAP_ON == 0 {
		if err := leaf_sizes(ctx, n, n.s_text, false, true); err != nil {
			return err
		}
		if n.s_gap_x & LABEL_ELLIPSIS != 0 {
			pad := pad_px(ctx, n)
			n.min_w = min(n.min_w, sat_add(scale_px(ctx, 24), sat_add(pad, pad)))
		}
		return nil
	}
	style := staged_style(ctx, n, false)
	_, _, line_h := ctx.text.metrics(ctx.text.ctx, style)
	pad := pad_px(ctx, n)
	half_pad := max(1, style_vpad_px(ctx, n) / 2)
	pref_w, err := measure_w_cached(ctx, n.s_text, style)
	if err != nil {
		return Ui_Error.Text_Failed
	}
	lw, werr := longest_word_w(ctx, n.s_text, style)
	if werr != nil {
		return werr
	}
	two_pad := sat_add(pad, pad)
	n.pref_w = max(0, sat_add(pref_w, two_pad))
	n.min_w = max(0, sat_add(lw, two_pad))
	opts := Para_Opts{max_w = n.s_size, max_lines = n.s_cols, align = Align(n.s_gap_y), ellipsis = n.s_gap_x & LABEL_ELLIPSIS != 0}
	lines := para_count(ctx, n.s_text, style, opts)
	if lines < 1 {
		lines = 1
	}
	text_h := sat_i32(i64(lines) * i64(line_h))
	n.pref_h = max(0, sat_add(text_h, sat_add(half_pad, half_pad)))
	n.min_h = max(0, sat_add(line_h, sat_add(half_pad, half_pad)))
	return nil
}

// wrap_hints_update records arranged inner widths on wrapped
// labels so the next measure pass sizes heights to them.
// Returns true when any hint changed (re-layout needed).
wrap_hints_update :: proc(ctx: ^Context, idx: i32) -> bool {
	n := &ctx.nodes[idx]
	changed := false
	if n.kind == .Label && n.s_visible && n.s_gap_x & LABEL_WRAP_ON != 0 {
		inner := max(0, sat_i32(i64(n.s_rect.w) - 2 * i64(pad_px(ctx, n))))
		if inner > 0 && inner != n.s_size {
			n.s_size = inner
			changed = true
		}
	}
	for c := n.s_first; c >= 0; c = ctx.nodes[c].s_next {
		if wrap_hints_update(ctx, c) {
			changed = true
		}
	}
	return changed
}
// CONTROL_H is the nominal height of one-line headers.
CONTROL_H :: BUTTON_H

// PROGRESS_THICK_DEFAULT is the shipped progress bar thickness
// in logical px (Progress_Opts.thickness <= 0).
PROGRESS_THICK_DEFAULT :: 6

// nominal_h gives a leaf sized by leaf_sizes the control height in
// logical px; a taller line (or an explicit pad_y) still wins.
nominal_h :: proc(ctx: ^Context, n: ^Node, logical: i32) {
	inner := n.pref_h
	if n.s_style.pad_y == nil {
		half_pad := max(1, style_vpad_px(ctx, n) / 2)
		inner = sat_add(n.pref_h - 2 * half_pad, 2 * scale_px(ctx, BORDER_W))
	}
	n.pref_h = max(scale_px(ctx, logical), inner)
	n.min_h = n.pref_h
}

// measure_button_node sizes a button leaf (see the case that
// used to live inline in measure_node).
measure_button_node :: proc(ctx: ^Context, n: ^Node) -> Error {
	btn_text := n.s_text
	if n.s_value && len(n.s_ph) > 0 {
		btn_text = n.s_ph
	}
	if err := leaf_sizes(ctx, n, btn_text, false, false, BUTTON_H); err != nil {
		return err
	}
	if n.s_value {
		extra := sat_add(scale_px(ctx, 20), scale_px(ctx, BUTTON_ICON_GAP))
		n.pref_w = max(0, sat_add(n.pref_w, extra))
		n.min_w = n.pref_w
	}
	if n.s_indet {
		// Leading icon (Button_Opts.icon) and its gap, inside the
		// pads leaf_sizes already added.
		extra := sat_add(scale_px(ctx, ICON_SIZE), scale_px(ctx, BUTTON_ICON_GAP))
		n.pref_w = max(0, sat_add(n.pref_w, extra))
		n.min_w = n.pref_w
	}
	return nil
}

// measure_text_field_node sizes a single-line text leaf.
measure_text_field_node :: proc(ctx: ^Context, n: ^Node) -> Error {
	text := staged_text(ctx, n)
	if len(text) == 0 {
		if err := leaf_sizes(ctx, n, n.s_ph, false, false); err != nil {
			return err
		}
	} else if n.s_password {
		mask_buf: [1024]u8
		masked := mask_into(mask_buf[:], text)
		if err := leaf_sizes(ctx, n, masked, false, false); err != nil {
			return err
		}
	} else if err := leaf_sizes(ctx, n, text, false, false); err != nil {
		return err
	}
	if slot := icon_slot_w(ctx, n.s_icon_ref, 16); slot > 0 {
		n.pref_w = sat_add(n.pref_w, slot)
		n.min_w = sat_add(n.min_w, slot)
	}
	nominal_h(ctx, n, FIELD_H)
	return nil
}

// measure_node is the styled wrapper: a pad_x override lands in
// s_pad before the node's own measure, and fixed width/height
// overrides apply after it. Zero Style changes nothing.
measure_node :: proc(ctx: ^Context, idx: i32) -> Error {
	n := &ctx.nodes[idx]
	if pad, ok := n.s_style.pad_x.?; ok && !is_box_container_kind(n.kind) {
		n.s_pad = max(0, pad)
	}
	err := measure_node_inner(ctx, idx)
	if err == nil && n.s_visible {
		apply_style_sizes(ctx, n)
	}
	return err
}

// measure_node_inner computes min/preferred sizes bottom-up on staged links.
measure_node_inner :: proc(ctx: ^Context, idx: i32) -> Error {
	n := &ctx.nodes[idx]
	if !n.s_visible {
		n.min_w, n.min_h, n.pref_w, n.pref_h = 0, 0, 0, 0
		return nil
	}
	switch n.kind {
	case .Root, .Column, .Row, .Button_Group, .Container, .Settings_Card:
		return measure_container(ctx, n, idx)
	case .Card, .Group_Box:
		return measure_titled(ctx, n, idx)
	case .Grid:
		return measure_grid(ctx, n, idx)
	case .Center, .Stack:
		return measure_center_stack(ctx, n, idx)
	case .Tabs:
		return measure_tabs_node(ctx, n)
	case .Split_Pane:
		return measure_split(ctx, n, idx)
	case .Icon_Button:
		measure_icon_button(ctx, n)
		return nil
	case .Image:
		measure_image_node(ctx, n)
		return nil
	case .List, .Table:
		return measure_list_table(ctx, n)
	case .Scroll_Area:
		return measure_scroll(ctx, n, idx)
	case .Label:
		return measure_label_node(ctx, n)
	case .Spinner:
		return measure_spinner_node(ctx, n)
	case .File_Picker:
		return measure_file_picker(ctx, n)
	case .Button:
		return measure_button_node(ctx, n)
	case .Checkbox:
		style := staged_style(ctx, n, false)
		_, _, line_h := ctx.text.metrics(ctx.text.ctx, style)
		pad := pad_px(ctx, n)
		box := scale_px(ctx, CHECK_SIZE)
		tw, err := measure_w_cached(ctx, n.s_text, style)
		if err != nil {
			return Ui_Error.Text_Failed
		}
		half_pad := max(1, pad / 2)
		n.pref_w = max(0, sat_add(sat_add(sat_add(box, scale_px(ctx, ctx.theme.gap)), tw), sat_add(pad, pad)))
		n.min_w = n.pref_w
		n.pref_h = max(0, sat_add(max(line_h, box), sat_add(half_pad, half_pad)))
		n.min_h = n.pref_h
		return nil
	case .Progress:
		n.pref_w = scale_px(ctx, 120)
		n.min_w = scale_px(ctx, 48)
		// A thicker bar reserves its thickness so the slot
		// never clips it (paint clamps to the rect regardless).
		thick := n.s_cols if n.s_cols > 0 else PROGRESS_THICK_DEFAULT
		n.pref_h = scale_px(ctx, thick)
		n.min_h = n.pref_h
		return nil
	case .Text_Field:
		return measure_text_field_node(ctx, n)
	case .Number_Input:
		return measure_text_field_node(ctx, n)
	case .Combo_Box:
		return measure_combo_box(ctx, n)
	case .Tree_View:
		return measure_list_table(ctx, n)
	case .Collapsing_Header:
		return measure_collapsing_header(ctx, n, idx)
	case .Search_Field:
		return measure_search_field(ctx, n)
	case .Stepper:
		return measure_stepper(ctx, n)
	case .Text_Area:
		return measure_text_area_node(ctx, n)
	case .Menu_Bar:
		return measure_menu_bar(ctx, n)
	case .Canvas_View:
		return measure_canvas_view(ctx, n)
	case .Toggle:
		measure_check_like(ctx, n, TOGGLE_W, TOGGLE_H) or_return
		nominal_h(ctx, n, BUTTON_H)
		return nil
	case .Radio:
		return measure_check_like(ctx, n, CHECK_SIZE, CHECK_SIZE)
	case .Slider:
		return measure_slider_node(ctx, n)
	case .Separator:
		measure_separator_node(ctx, n)
		return nil
	case .Spacer:
		measure_spacer_node(ctx, n)
		return nil
	case .Chip:
		return measure_chip(ctx, n)
	case .Segmented:
		return measure_segmented(ctx, n)
	case .Select_Button:
		return measure_select_button(ctx, n)
	case .Nav_Row:
		return measure_nav_row(ctx, n)
	case .Toggle_Switch:
		return measure_toggle_switch(ctx, n)
	case .Settings_Row:
		return measure_settings_row(ctx, n, idx)
	}
	return nil
}

measure_container :: proc(ctx: ^Context, n: ^Node, idx: i32) -> Error {
	pad_x := style_pad_x_px(ctx, n)
	pad_y := style_pad_y_px(ctx, n)
	gap_v := gap_px(ctx, n)
	is_row := n.kind == .Row || (n.kind == .Container && !n.s_vertical) || (n.kind == .Button_Group && !n.s_vertical)
	if n.kind == .Button_Group {
		// Adjacent 1px borders collapse: overlap one border width.
		gap_v = -max(1, scale_px(ctx, 1))
	}
	min_w: i32 = 0
	min_h: i32 = 0
	pref_w: i32 = 0
	pref_h: i32 = 0
	count: i32 = 0
	for c := n.s_first; c >= 0; c = ctx.nodes[c].s_next {
		if err := measure_node(ctx, c); err != nil {
			return err
		}
		ch := &ctx.nodes[c]
		if !ch.s_visible {
			continue
		}
		count += 1
		if is_row {
			min_w = sat_add(min_w, ch.min_w)
			pref_w = sat_add(pref_w, ch.pref_w)
			min_h = max(min_h, ch.min_h)
			pref_h = max(pref_h, ch.pref_h)
		} else {
			min_h = sat_add(min_h, ch.min_h)
			pref_h = sat_add(pref_h, ch.pref_h)
			min_w = max(min_w, ch.min_w)
			pref_w = max(pref_w, ch.pref_w)
		}
	}
	if count > 1 {
		gaps := sat_i32(i64(gap_v) * i64(count - 1)) // count <= slab size; group gap is the -1px overlap
		if is_row {
			min_w = sat_add(min_w, gaps)
			pref_w = sat_add(pref_w, gaps)
		} else {
			min_h = sat_add(min_h, gaps)
			pref_h = sat_add(pref_h, gaps)
		}
	}
	two_pad_x := sat_add(pad_x, pad_x)
	two_pad_y := sat_add(pad_y, pad_y)
	width_floor := scale_px(ctx, n.s_min_width)
	n.min_w = max(width_floor, sat_add(min_w, two_pad_x))
	n.pref_w = max(width_floor, sat_add(pref_w, two_pad_x))
	n.min_h = max(0, sat_add(min_h, two_pad_y))
	n.pref_h = max(0, sat_add(pref_h, two_pad_y))
	_ = idx
	return nil
}

measure_scroll :: proc(ctx: ^Context, n: ^Node, idx: i32) -> Error {
	n.min_w, n.min_h, n.pref_w, n.pref_h = 0, 0, 0, 0
	for c := n.s_first; c >= 0; c = ctx.nodes[c].s_next {
		if err := measure_node(ctx, c); err != nil {
			return err
		}
		ch := &ctx.nodes[c]
		if ch.s_visible {
			n.min_w = min(ch.min_w, scale_px(ctx, 48))
			n.min_h = min(ch.min_h, scale_px(ctx, ctx.theme.font_size))
			n.pref_w, n.pref_h = ch.pref_w, ch.pref_h
		}
	}
	return nil
}

// layout runs measure then arrange from the staged root.
layout :: proc(ctx: ^Context) -> Error {
	root := &ctx.nodes[0]
	root.s_rect = {0, 0, ctx.dmg_w, ctx.dmg_h}
	root.s_clip = root.s_rect
	// Wrapped labels size their height to their arranged width,
	// which measure cannot know bottom-up: iterate measure +
	// arrange, feeding each arranged inner width back as the
	// next hint (widths are stable once heights settle; three
	// passes bound the loop).
	for _ in 0..<3 {
		// Measure every top-level subtree (root size is the viewport).
		for c := root.s_first; c >= 0; c = ctx.nodes[c].s_next {
			if err := measure_node(ctx, c); err != nil {
				return err
			}
		}
		arrange_children(ctx, 0, root.s_rect, root.s_rect)
		if !wrap_hints_update(ctx, 0) {
			break
		}
	}
	flag_staged_button_corners(ctx)
	return nil
}

inset_rect_xy :: proc(r: canvas.Rect, pad_x, pad_y: i32) -> canvas.Rect {
	x := sat_i32(i64(r.x) + i64(pad_x))
	y := sat_i32(i64(r.y) + i64(pad_y))
	w := max(0, sat_i32(i64(r.w) - 2 * i64(pad_x)))
	h := max(0, sat_i32(i64(r.h) - 2 * i64(pad_y)))
	return {x, y, w, h}
}

inset_rect :: proc(r: canvas.Rect, pad: i32) -> canvas.Rect {
	return inset_rect_xy(r, pad, pad)
}

// arrange_children assigns staged rects to idx's children (recursing).
arrange_children :: proc(ctx: ^Context, idx: i32, rect: canvas.Rect, clip: canvas.Rect) {
	n := &ctx.nodes[idx]
	switch n.kind {
	case .Root, .Column:
		arrange_linear(ctx, idx, rect, clip, false)
	case .Row:
		arrange_linear(ctx, idx, rect, clip, true)
	case .Button_Group:
		arrange_linear(ctx, idx, rect, clip, !n.s_vertical)
	case .Container:
		arrange_linear(ctx, idx, rect, clip, !n.s_vertical)
	case .Settings_Card:
		arrange_linear(ctx, idx, rect, clip, false)
	case .Settings_Row:
		arrange_settings_row(ctx, idx, rect, clip)
	case .Card, .Group_Box:
		arrange_titled(ctx, idx, rect, clip)
	case .Grid:
		arrange_grid(ctx, idx, rect, clip)
	case .Center:
		arrange_center(ctx, idx, rect, clip)
	case .Stack:
		arrange_stack(ctx, idx, rect, clip)
	case .Split_Pane:
		arrange_split(ctx, idx, rect, clip)
	case .Scroll_Area:
		arrange_scroll(ctx, idx, rect, clip)
	case .Collapsing_Header:
		arrange_collapsing_header(ctx, idx, rect, clip)
	case .Label, .Button, .Checkbox, .Progress, .Text_Field, .Text_Area, .Toggle, .Radio, .Slider, .Separator, .Spacer, .Tabs, .Icon_Button, .Image, .List, .Table, .Spinner, .File_Picker, .Menu_Bar, .Canvas_View, .Chip, .Segmented, .Select_Button, .Nav_Row, .Toggle_Switch, .Stepper, .Search_Field, .Number_Input, .Combo_Box, .Tree_View:
	}
}

// axis_sizes_staged computes main-axis sizes in sibling order and
// stores each visible child's size in its Node.main_sz scratch
// field: mins first, then preferred increments in child order,
// then grow shares of what remains (floor shares; any integer
// remainder stays unassigned, as before). It makes three bounded
// passes over the sibling list, allocates nothing, and needs no
// child list or temp array. Returns the visible-child count.
axis_sizes_staged :: proc(ctx: ^Context, idx: i32, horizontal: bool, content_main: i32, gap_v: i32) -> i32 {
	count: i32 = 0
	sum_min: i64 = 0
	total_grow: i64 = 0
	for c := ctx.nodes[idx].s_first; c >= 0; c = ctx.nodes[c].s_next {
		ch := &ctx.nodes[c]
		if !ch.s_visible {
			continue
		}
		mn := ch.min_w if horizontal else ch.min_h
		mn = max(0, mn)
		ch.main_sz = mn
		sum_min += i64(mn)
		if ch.s_grow > 0 {
			total_grow += i64(ch.s_grow)
		}
		count += 1
	}
	avail: i64 = i64(content_main)
	if count > 1 {
		avail -= i64(gap_v) * i64(count - 1)
	}
	if avail < 0 {
		avail = 0
	}
	if avail > i64(max(i32)) {
		avail = i64(max(i32))
	}
	surplus := avail - sum_min
	if surplus < 0 {
		return count
	}
	for c := ctx.nodes[idx].s_first; c >= 0 && surplus > 0; c = ctx.nodes[c].s_next {
		ch := &ctx.nodes[c]
		if !ch.s_visible {
			continue
		}
		pref := ch.pref_w if horizontal else ch.pref_h
		add := min(i64(pref) - i64(ch.main_sz), surplus)
		if add > 0 {
			ch.main_sz = sat_i32(i64(ch.main_sz) + add)
			surplus -= add
		}
	}
	if surplus > 0 && total_grow > 0 {
		pool := surplus // <= avail <= max(i32): grow_share cannot overflow
		for c := ctx.nodes[idx].s_first; c >= 0; c = ctx.nodes[c].s_next {
			ch := &ctx.nodes[c]
			if ch.s_visible && ch.s_grow > 0 {
				share := grow_share(pool, i64(ch.s_grow), total_grow)
				if share > 0 {
					ch.main_sz = sat_i32(i64(ch.main_sz) + share)
				}
			}
		}
	}
	return count
}

// arrange_linear lays out children along one axis (row or column).
// Sizes live in each child's main_sz scratch (axis_sizes_staged);
// recursing into a child only rewrites scratch on that child's own
// descendants, so later siblings keep their staged sizes.
arrange_linear :: proc(ctx: ^Context, idx: i32, rect: canvas.Rect, clip: canvas.Rect, horizontal: bool) {
	n := &ctx.nodes[idx]
	pad_x, pad_y: i32 = 0, 0
	if idx != 0 {
		pad_x = style_pad_x_px(ctx, n)
		pad_y = style_pad_y_px(ctx, n)
	}
	gap_v := gap_px(ctx, n)
	if n.kind == .Button_Group {
		gap_v = -max(1, scale_px(ctx, 1)) // collapse adjacent 1px borders into one seam
	}
	content := inset_rect_xy(rect, pad_x, pad_y)
	child_clip := rect_inter(clip, rect)
	content_main := content.w if horizontal else content.h
	_ = axis_sizes_staged(ctx, idx, horizontal, content_main, gap_v)
	cursor := content.x if horizontal else content.y
	for c := n.s_first; c >= 0; c = ctx.nodes[c].s_next {
		ch := &ctx.nodes[c]
		if !ch.s_visible {
			ch.s_rect = {}
			ch.s_clip = {}
			continue
		}
		main_size := ch.main_sz
		cross_size := content.h if horizontal else content.w
		cross_pos := content.y if horizontal else content.x
		pref_cross := ch.pref_h if horizontal else ch.pref_w
		switch ch.s_align {
		case .Stretch:
			// A Style-fixed cross size wins over stretch fill;
			// other widgets keep the shipped stretch behaviour.
			// Fixed single-line controls centre on the cross
			// axis so a 32px search field lines up with centred
			// 32px sibling buttons in a taller row.
			if style_fixed_cross(ch, !horizontal) {
				cross_size = max(0, min(pref_cross, cross_size))
				if style_fixed_center(ch) {
					if horizontal && cross_size < content.h {
						cross_pos = sat_i32(i64(content.y) + (i64(content.h) - i64(cross_size)) / 2)
					} else if !horizontal && cross_size < content.w {
						cross_pos = sat_i32(i64(content.x) + (i64(content.w) - i64(cross_size)) / 2)
					}
				}
			}
		case .Start:
			cross_size = max(0, min(pref_cross, cross_size))
		case .Center:
			cross_size = max(0, min(pref_cross, cross_size))
			if horizontal {
				cross_pos = sat_i32(i64(content.y) + (i64(content.h) - i64(cross_size)) / 2)
			} else {
				cross_pos = sat_i32(i64(content.x) + (i64(content.w) - i64(cross_size)) / 2)
			}
		case .End:
			cross_size = max(0, min(pref_cross, cross_size))
			if horizontal {
				cross_pos = sat_i32(i64(content.y) + i64(content.h) - i64(cross_size))
			} else {
				cross_pos = sat_i32(i64(content.x) + i64(content.w) - i64(cross_size))
			}
		}
		crect := canvas.Rect{x = cursor, y = cross_pos, w = main_size, h = cross_size} if horizontal else canvas.Rect{x = cross_pos, y = cursor, w = cross_size, h = main_size}
		ch.s_rect = crect
		ch.s_clip = child_clip
		arrange_children(ctx, c, crect, child_clip)
		cursor = sat_add(cursor, sat_add(main_size, gap_v))
	}
}

arrange_scroll :: proc(ctx: ^Context, idx: i32, rect: canvas.Rect, clip: canvas.Rect) {
	n := &ctx.nodes[idx]
	child_clip := rect_inter(clip, rect)
	for c := n.s_first; c >= 0; c = ctx.nodes[c].s_next {
		ch := &ctx.nodes[c]
		if !ch.s_visible {
			ch.s_rect = {}
			ch.s_clip = {}
			continue
		}
		// Reserve the vertical scrollbar lane inside the scroll
		// area whenever the content overflows vertically: the
		// child lays out in the narrower width and clips there,
		// so the painted bar never covers content at the right
		// edge (icons, fields, tiles). Content genuinely wider
		// than the viewport keeps its width (horizontal scroll).
		avail_w := rect.w
		sw := scale_px(ctx, ctx.theme.scrollbar_w)
		if ch.pref_h > rect.h && sw > 0 && rect.w > sw {
			avail_w = rect.w - sw
			child_clip = rect_inter(child_clip, canvas.Rect{rect.x, rect.y, avail_w, rect.h})
		}
		content_w := max(0, max(ch.pref_w, avail_w))
		if ch.pref_w <= rect.w {
			content_w = avail_w
		}
		content_h := max(0, max(ch.pref_h, rect.h))
		// Reserve the horizontal lane strip when content is wider
		// than the viewport so the lane never covers content.
		if content_w > rect.w {
			content_h = sat_add(content_h, h_lane_h(ctx))
		}
		n.pref_w = content_w
		n.pref_h = content_h
		n.scroll_x = clamp(n.scroll_x, 0, max(0, sat_i32(i64(content_w) - i64(rect.w))))
		n.scroll_y = clamp(n.scroll_y, 0, max(0, sat_i32(i64(content_h) - i64(rect.h))))
		crect := canvas.Rect{sat_i32(i64(rect.x) - i64(n.scroll_x)), sat_i32(i64(rect.y) - i64(n.scroll_y)), content_w, content_h}
		ch.s_rect = crect
		ch.s_clip = child_clip
		arrange_children(ctx, c, crect, child_clip)
	}
}
