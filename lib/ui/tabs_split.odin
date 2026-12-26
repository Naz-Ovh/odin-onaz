// v1 tabs, split_pane and icon_button backing logic: staged
// procs, shared segment/divider geometry for paint and
// dispatch, and the pointer/keyboard handlers dispatch.odin
// routes to. Paint lives in paint_containers.odin (tabs,
// split, icon) except tab text which paints there too.
package ui

import "onaz:gfx/canvas"

// Tabs_Style selects the tab-strip chrome. Default is the
// shipped look (hover fill, 2px accent bar under the active
// segment). The underline styles keep the bar but switch the
// active label to strong text: Underline_Bottom puts the bar
// at the strip bottom (the default position), Underline_Top
// at the top edge (the details-drawer design).
Tabs_Style :: enum {
	Default,
	Underline_Bottom,
	Underline_Top,
}

Tabs_Opts :: struct {
	a11y_name: string,
	a11y_description: string,
	disabled: bool,
	hidden:   bool,
	name:     string,
	grow:     i32,
	align:    Align,
	tab_style: Tabs_Style,
	icons:     []Icon_Ref, // per item, parallel to labels; a short slice leaves the rest label-only, nil = label-only everywhere
}

Split_Pane_Opts :: struct {
	a11y_name: string,
	a11y_description: string,
	vertical:   bool,
	min_first:  i32,
	min_second: i32,
	hidden:     bool,
	grow:       i32,
	align:      Align,
}

Icon_Button_Opts :: struct {
	a11y_name: string,
	a11y_description: string,
	icon_ref: Icon_Ref, // app/built-in override; wins over the icon argument
	kind:     Button_Kind,
	rounding: Button_Rounding,
	corners:  canvas.Corner_Radii,
	pressed:  bool,
	disabled: bool,
	hidden:   bool,
	grow:     i32,
	align:    Align,
	style:    Style,
}

// ---- tabs ----

// tabs_pack_labels packs labels joined by one zero byte into
// the staging half and returns the contiguous slice.
tabs_pack_labels :: proc(ctx: ^Context, labels: []string) -> (string, Error) {
	if len(labels) == 0 {
		return "", nil
	}
	start := ctx.stage_high
	for lab, i in labels {
		if i > 0 {
			zero := [1]u8{0}
			if _, err := pack_bytes(ctx, zero[:]); err != nil {
				return "", latch(ctx, err)
			}
		}
		if len(lab) > 0 {
			if _, err := pack_bytes(ctx, transmute([]u8)lab); err != nil {
				return "", latch(ctx, err)
			}
		}
	}
	return slice_string(staging_half(ctx), start, ctx.stage_high - start), nil
}

// Per-item icons ride the kind-scoped placeholder string
// (s_ph/c_ph, unused by Tabs/Segmented), packed like the
// labels so Node does not grow: one fixed 16-byte record per
// item (flags, built-in glyph, app glyph address). A slice
// shorter than the labels reads empty (label-only) items.
TAB_ICON_SIZE :: 16 // logical px square, centred in the segment
TAB_ICON_REC :: 16

@(require_results)
tabs_pack_icons :: proc(ctx: ^Context, icons: []Icon_Ref) -> (string, Error) {
	if len(icons) == 0 {
		return "", nil
	}
	start := ctx.stage_high
	for ref in icons {
		rec: [TAB_ICON_REC]u8
		flags: u8 = 0
		if ref.has_builtin {
			flags |= 1
		}
		if ref.app != nil {
			flags |= 2
		}
		rec[0] = flags
		rec[1] = u8(ref.builtin)
		addr := u64(uintptr(ref.app))
		for b in 0 ..< 8 {
			rec[2 + b] = u8(addr >> uint(8 * b))
		}
		if _, err := pack_bytes(ctx, rec[:]); err != nil {
			return "", latch(ctx, err)
		}
	}
	return slice_string(staging_half(ctx), start, ctx.stage_high - start), nil
}

// tab_icon_at decodes item idx's packed icon record; out of
// range (short slice, no icons) is the empty Icon_Ref.
tab_icon_at :: proc(packed: string, idx: i32) -> Icon_Ref {
	if idx < 0 {
		return {}
	}
	off := int(idx) * TAB_ICON_REC
	if off + TAB_ICON_REC > len(packed) {
		return {}
	}
	rec := packed[off:off + TAB_ICON_REC]
	ref: Icon_Ref
	if rec[0] & 1 != 0 {
		ref.has_builtin = true
		ref.builtin = canvas.Icon(rec[1])
	}
	if rec[0] & 2 != 0 {
		addr: u64 = 0
		for b in 0 ..< 8 {
			addr |= u64(rec[2 + b]) << uint(8 * b)
		}
		if addr != 0 {
			ref.app = transmute(^App_Icon)uintptr(addr)
		}
	}
	return ref
}

tabs_underline :: proc(style: Tabs_Style) -> bool {
	return style == .Underline_Bottom || style == .Underline_Top
}

// Tabs kind-scopes c_size/s_size for its style (zero = Default
// keeps the shipped look exactly).
tabs_style_staged :: proc(n: ^Node) -> Tabs_Style {
	return Tabs_Style(clamp(n.s_size, 0, 2))
}

tabs_style_committed :: proc(n: ^Node) -> Tabs_Style {
	return Tabs_Style(clamp(n.c_size, 0, 2))
}

// tabs_count_committed is the committed label count (s_cols/c_cols).
tabs_count_committed :: proc(n: ^Node) -> i32 {
	if n.c_cols < 0 {
		return 0
	}
	return n.c_cols
}

// tabs_label_at returns the idx-th label of a packed string.
tabs_label_at :: proc(packed: string, idx: i32) -> string {
	start := 0
	cur: i32 = 0
	for i in 0..=len(packed) {
		if i == len(packed) || packed[i] == 0 {
			if cur == idx {
				if start < 0 {
					return ""
				}
				return packed[start:i]
			}
			cur += 1
			start = i + 1
		}
	}
	return ""
}

// tabs_segment_w is one committed segment width: text plus
// pad insets plus the item's icon slot when it names a glyph.
// The underline styles measure the active label bold, exactly
// as paint draws it.
tabs_segment_w :: proc(ctx: ^Context, n: ^Node, label: string, idx: i32) -> i32 {
	pad := cpad_px(ctx, n)
	style := committed_style(ctx, n, false)
	tw, _ := measure_w_cached(ctx, label, style)
	w := sat_add(max(0, tw), sat_add(pad, pad))
	w = sat_add(w, icon_slot_w(ctx, tab_icon_at(n.c_ph, idx), TAB_ICON_SIZE))
	return max(0, w)
}

// tabs_seg_rect_committed returns segment idx's rect (committed).
tabs_seg_rect :: proc(ctx: ^Context, n: ^Node, idx: i32) -> (canvas.Rect, bool) {
	count := tabs_count_committed(n)
	if idx < 0 || idx >= count {
		return {}, false
	}
	x := n.c_rect.x
	// Menu titles share the segments but sit edge to edge.
	gap := scale_px(ctx, TAB_GAP) if n.kind == .Tabs else 0
	for i: i32 = 0; i < idx; i += 1 {
		x = sat_add(x, sat_add(tabs_segment_w(ctx, n, tabs_label_at(n.c_text, i), i), gap))
	}
	w := tabs_segment_w(ctx, n, tabs_label_at(n.c_text, idx), idx)
	return {x, n.c_rect.y, w, n.c_rect.h}, true
}

// tabs_at_x maps a pointer x to a committed segment or -1.
tabs_at_x :: proc(ctx: ^Context, n: ^Node, x: i32) -> i32 {
	count := tabs_count_committed(n)
	for i: i32 = 0; i < count; i += 1 {
		seg, ok := tabs_seg_rect(ctx, n, i)
		if ok && rect_contains(seg, x, n.c_rect.y) {
			return i
		}
		// x on the seg's left edge column counts via contains
		// on a y inside the rect; use a direct x range check too.
		if ok && x >= seg.x && x < sat_add(seg.x, seg.w) {
			return i
		}
	}
	return -1
}

// tabs_set_committed stores a dispatch index like slider values.
tabs_set_committed :: proc(ctx: ^Context, n: ^Node, idx: i32) {
	count := tabs_count_committed(n)
	if count <= 0 || n.c_disabled {
		return
	}
	target := clamp(idx, 0, count - 1)
	if target == n.c_active && n.pending_tab_set && n.pending_tab == target {
		return
	}
	n.c_active = target
	n.pending_tab = target
	n.pending_tab_set = true
}

// tabs_key handles Left/Right/Home/End (switch immediately,
// wrapping) and Enter/Space (consumed, reaffirms selection).
tabs_key :: proc(ctx: ^Context, n: ^Node, e: Key) -> bool {
	if !e.down || n.c_disabled {
		return false
	}
	count := tabs_count_committed(n)
	if count <= 0 {
		return false
	}
	set_pending_click(n, 0, 1)
	cur := clamp(n.c_active, 0, count - 1)
	switch e.code {
	case .Right:
		tabs_set_committed(ctx, n, (cur + 1) % count)
	case .Left:
		next := cur - 1
		if next < 0 {
			next = count - 1
		}
		tabs_set_committed(ctx, n, next)
	case .Home:
		tabs_set_committed(ctx, n, 0)
	case .End:
		tabs_set_committed(ctx, n, count - 1)
	case .Enter, .Space:
		tabs_set_committed(ctx, n, cur)
	case .Tab, .Escape, .Up, .Down, .Backspace, .Delete, .None, .A, .C, .X, .V, .Unknown, .Insert, .Page_Up, .Page_Down, .Shift, .Ctrl, .Alt, .Meta, .Caps_Lock, .Num_Lock, .Print_Screen, .Scroll_Lock, .Pause, .Menu, .F1, .F2, .F3, .F4, .F5, .F6, .F7, .F8, .F9, .F10, .F11, .F12, .B, .D, .E, .F, .G, .H, .I, .J, .K, .L, .M, .N, .O, .P, .Q, .R, .S, .T, .U, .W, .Y, .Z, .Digit_0, .Digit_1, .Digit_2, .Digit_3, .Digit_4, .Digit_5, .Digit_6, .Digit_7, .Digit_8, .Digit_9, .Comma, .Period, .Slash, .Backslash, .Semicolon, .Apostrophe, .Bracket_Left, .Bracket_Right, .Minus, .Equal, .Grave:
		return false
	}
	return true
}

// tabs returns the effective active index. A pending dispatch
// selection (click/keys) wins over the passed value until a
// commit consumes it; changed compares it to the clamped
// passed value. Empty labels safely return 0, false, nil.
@(require_results)
tabs :: proc(ctx: ^Context, id: string, labels: []string, active: int, opts: Tabs_Opts = {}) -> (new_active: int, changed: bool, err: Error) {
	idx, rerr := resolve(ctx, id, .Tabs)
	if rerr != nil {
		return 0, false, rerr
	}
	n := &ctx.nodes[idx]
	a11y_stage_override(ctx, idx, opts.a11y_name, opts.a11y_description, false)
	if len(labels) == 0 {
		verr := set_props(ctx, n, "", opts.name, opts.disabled, !opts.hidden, opts.grow, opts.align)
		if verr != nil {
			return 0, false, verr
		}
		n.s_cols = 0
		n.s_active = 0
		n.s_pad = -1
		n.s_gap = -1
		n.s_ph = ""
		n.s_size = 0
		return 0, false, nil
	}
	packed, perr := tabs_pack_labels(ctx, labels)
	if perr != nil {
		return 0, false, perr
	}
	icon_packed, ierr := tabs_pack_icons(ctx, opts.icons)
	if ierr != nil {
		return 0, false, ierr
	}
	verr := set_props(ctx, n, packed, opts.name, opts.disabled, !opts.hidden, opts.grow, opts.align)
	if verr != nil {
		return 0, false, verr
	}
	if icon_packed != n.c_ph || opts.tab_style != tabs_style_committed(n) {
		n.prop_changed = true
	}
	n.s_ph = icon_packed
	n.s_size = i32(opts.tab_style)
	if len(opts.name) == 0 {
		// set_props falls back to the text as name; for tabs
		// the text is the packed label set, not a name.
		n.s_name = ""
		if n.c_name != "" {
			n.prop_changed = true
		}
	}
	count := i32(len(labels))
	passed := clamp(i32(active), 0, count - 1)
	eff := passed
	pending_wins := n.pending_tab_set && !n.staged_new && !opts.disabled && !opts.hidden
	if pending_wins {
		eff = clamp(n.pending_tab, 0, count - 1)
	}
	changed = pending_wins && eff != passed
	n.s_cols = count
	n.s_active = eff
	n.s_pad = -1
	n.s_gap = -1
	if packed != n.c_text || count != n.c_cols || eff != n.c_active {
		n.prop_changed = true
	}
	return int(eff), changed, nil
}

// measure_tabs_node sizes the bar: summed segment widths and
// the nominal control height.
measure_tabs_node :: proc(ctx: ^Context, n: ^Node) -> Error {
	pad := pad_px(ctx, n)
	total: i32 = 0
	count := n.s_cols
	if count < 0 {
		count = 0
	}
	// Staged labels live in s_text packed; measure each segment.
	for i: i32 = 0; i < count; i += 1 {
		lab := tabs_label_at(n.s_text, i)
		tw, terr := measure_w_cached(ctx, lab, staged_style(ctx, n, false))
		if terr != nil {
			return Ui_Error.Text_Failed
		}
		seg_w := sat_add(max(0, tw), sat_add(pad, pad))
		seg_w = sat_add(seg_w, icon_slot_w(ctx, tab_icon_at(n.s_ph, i), TAB_ICON_SIZE))
		total = sat_add(total, seg_w)
		if i > 0 {
			total = sat_add(total, scale_px(ctx, TAB_GAP))
		}
	}
	n.pref_w = total
	n.min_w = total
	_, _, line_h := ctx.text.metrics(ctx.text.ctx, staged_style(ctx, n, false))
	n.pref_h = max(scale_px(ctx, TAB_H), line_h)
	n.min_h = n.pref_h
	return nil
}

// ---- split_pane ----

split_clamp_ratio :: proc(r: f32) -> f32 {
	if !finite_f32(r) {
		return 0.5
	}
	return clamp(r, 0.05, 0.95)
}

split_divider_px :: proc(ctx: ^Context) -> i32 {
	return max(1, scale_px(ctx, 6))
}

// split_first_size maps ratio+mins to a first-pane main size.
split_first_size :: proc(ctx: ^Context, avail: i32, ratio: f32, min_first: i32, min_second: i32) -> i32 {
	if avail <= 0 {
		return 0
	}
	ideal := i32((i64(avail) * i64(split_clamp_ratio(ratio) * 1000) + 500) / 1000)
	lo_ratio := i32((i64(avail) * 5 + 99) / 100)
	hi_ratio := i32(i64(avail) * 95 / 100)
	lo := max(lo_ratio, max(0, scale_px(ctx, min_first)))
	hi := min(hi_ratio, max(0, sat_i32(i64(avail) - i64(scale_px(ctx, min_second)))))
	if lo > hi {
		return clamp(ideal, 0, avail)
	}
	return clamp(ideal, lo, hi)
}

// split_ratio_bounds returns the ratio clamp from mins+range.
split_ratio_bounds :: proc(ctx: ^Context, avail: i32, min_first: i32, min_second: i32) -> (f32, f32) {
	if avail <= 0 {
		return 0.05, 0.95
	}
	lo := f32(max(i32((i64(avail) * 5 + 99) / 100), max(0, scale_px(ctx, min_first)))) / f32(avail)
	hi := f32(min(i32(i64(avail) * 95 / 100), max(0, sat_i32(i64(avail) - i64(scale_px(ctx, min_second)))))) / f32(avail)
	if lo > hi {
		return 0.05, 0.95
	}
	return clamp(lo, 0.05, 0.95), clamp(hi, 0.05, 0.95)
}

// split_divider_rect is the committed 6px hit strip (1px paint).
split_divider_rect :: proc(ctx: ^Context, n: ^Node) -> canvas.Rect {
	rect := n.c_rect
	if rect.w <= 0 || rect.h <= 0 {
		return {}
	}
	div := split_divider_px(ctx)
	if n.c_vertical {
		avail := max(0, rect.h - div)
		first := split_first_size(ctx, avail, n.c_ratio, n.c_min_first, n.c_min_second)
		return {rect.x, sat_add(rect.y, first), rect.w, min(div, max(0, rect.h - first))}
	}
	avail := max(0, rect.w - div)
	first := split_first_size(ctx, avail, n.c_ratio, n.c_min_first, n.c_min_second)
	return {sat_add(rect.x, first), rect.y, min(div, max(0, rect.w - first)), rect.h}
}

split_ratio_from_pos :: proc(ctx: ^Context, n: ^Node, main_pos: i32) -> f32 {
	rect := n.c_rect
	div := split_divider_px(ctx)
	start := rect.y if n.c_vertical else rect.x
	main_len := rect.h if n.c_vertical else rect.w
	avail := max(0, main_len - div)
	if avail <= 0 {
		return n.c_ratio
	}
	desired := i64(main_pos) - i64(start) - i64(div / 2)
	ratio := f32(desired) / f32(avail)
	lo, hi := split_ratio_bounds(ctx, avail, n.c_min_first, n.c_min_second)
	return clamp(split_clamp_ratio(ratio), lo, hi)
}

// split_set_committed stores a dispatch ratio like slider values.
split_set_committed :: proc(ctx: ^Context, n: ^Node, ratio: f32) {
	if n.c_disabled {
		return
	}
	div := split_divider_px(ctx)
	main_len := n.c_rect.h if n.c_vertical else n.c_rect.w
	avail := max(0, main_len - div)
	lo, hi := split_ratio_bounds(ctx, avail, n.c_min_first, n.c_min_second)
	target := clamp(split_clamp_ratio(ratio), lo, hi)
	if target == n.c_ratio && n.pending_ratio && n.pending_ratio_val == target {
		return
	}
	n.c_ratio = target
	n.pending_ratio_val = target
	n.pending_ratio = true
}

split_drag_to :: proc(ctx: ^Context, n: ^Node, x: i32, y: i32) {
	if n.c_disabled {
		return
	}
	pos := y if n.c_vertical else x
	split_set_committed(ctx, n, split_ratio_from_pos(ctx, n, pos))
}

// split_key nudges the ratio by 0.05 on the split axis arrows.
split_key :: proc(ctx: ^Context, n: ^Node, e: Key) -> bool {
	if !e.down || n.c_disabled {
		return false
	}
	delta: f32 = 0
	if n.c_vertical {
		switch e.code {
		case .Down:
			delta = 0.05
		case .Up:
			delta = -0.05
		case .Left, .Right, .Home, .End, .Tab, .Escape, .Enter, .Space, .Backspace, .Delete, .None, .A, .C, .X, .V, .Unknown, .Insert, .Page_Up, .Page_Down, .Shift, .Ctrl, .Alt, .Meta, .Caps_Lock, .Num_Lock, .Print_Screen, .Scroll_Lock, .Pause, .Menu, .F1, .F2, .F3, .F4, .F5, .F6, .F7, .F8, .F9, .F10, .F11, .F12, .B, .D, .E, .F, .G, .H, .I, .J, .K, .L, .M, .N, .O, .P, .Q, .R, .S, .T, .U, .W, .Y, .Z, .Digit_0, .Digit_1, .Digit_2, .Digit_3, .Digit_4, .Digit_5, .Digit_6, .Digit_7, .Digit_8, .Digit_9, .Comma, .Period, .Slash, .Backslash, .Semicolon, .Apostrophe, .Bracket_Left, .Bracket_Right, .Minus, .Equal, .Grave:
			return false
		}
	} else {
		switch e.code {
		case .Right:
			delta = 0.05
		case .Left:
			delta = -0.05
		case .Up, .Down, .Home, .End, .Tab, .Escape, .Enter, .Space, .Backspace, .Delete, .None, .A, .C, .X, .V, .Unknown, .Insert, .Page_Up, .Page_Down, .Shift, .Ctrl, .Alt, .Meta, .Caps_Lock, .Num_Lock, .Print_Screen, .Scroll_Lock, .Pause, .Menu, .F1, .F2, .F3, .F4, .F5, .F6, .F7, .F8, .F9, .F10, .F11, .F12, .B, .D, .E, .F, .G, .H, .I, .J, .K, .L, .M, .N, .O, .P, .Q, .R, .S, .T, .U, .W, .Y, .Z, .Digit_0, .Digit_1, .Digit_2, .Digit_3, .Digit_4, .Digit_5, .Digit_6, .Digit_7, .Digit_8, .Digit_9, .Comma, .Period, .Slash, .Backslash, .Semicolon, .Apostrophe, .Bracket_Left, .Bracket_Right, .Minus, .Equal, .Grave:
			return false
		}
	}
	split_set_committed(ctx, n, n.c_ratio + delta)
	return true
}

// split_pane opens a two-pane split; close with end. The first
// two visible children fill the panes; a pending drag/keyboard
// ratio wins over the passed ratio until committed.
@(require_results)
split_pane :: proc(ctx: ^Context, id: string, ratio: f32, opts: Split_Pane_Opts = {}) -> (new_ratio: f32, changed: bool, err: Error) {
	idx, rerr := resolve(ctx, id, .Split_Pane)
	if rerr != nil {
		return split_clamp_ratio(ratio), false, rerr
	}
	n := &ctx.nodes[idx]
	a11y_stage_override(ctx, idx, opts.a11y_name, opts.a11y_description, false)
	verr := set_props(ctx, n, "", "", false, !opts.hidden, opts.grow, opts.align)
	if verr != nil {
		return split_clamp_ratio(ratio), false, verr
	}
	passed := split_clamp_ratio(ratio)
	eff := passed
	pending_wins := n.pending_ratio && !n.staged_new && !opts.hidden
	if pending_wins {
		eff = split_clamp_ratio(n.pending_ratio_val)
	}
	changed = pending_wins && eff != passed
	min_first := max(0, opts.min_first)
	min_second := max(0, opts.min_second)
	if eff != n.c_ratio || opts.vertical != n.c_vertical ||
	   min_first != n.c_min_first || min_second != n.c_min_second {
		n.prop_changed = true
	}
	n.s_ratio = eff
	n.s_vertical = opts.vertical
	n.s_min_first = min_first
	n.s_min_second = min_second
	n.s_pad, n.s_gap, n.s_min_width = 0, 0, 0
	n.s_disabled = false
	return eff, changed, push_container(ctx, idx)
}

// split_visible_children returns the first two visible staged
// child indices (or -1), counting in sibling order.
split_children_staged :: proc(ctx: ^Context, n: ^Node) -> (first: i32, second: i32) {
	first, second = -1, -1
	for c := n.s_first; c >= 0; c = ctx.nodes[c].s_next {
		if !ctx.nodes[c].s_visible {
			continue
		}
		if first < 0 {
			first = c
		} else {
			second = c
			break
		}
	}
	return
}

// measure_split measures the first two visible children plus
// the divider strip on the main axis.
measure_split :: proc(ctx: ^Context, n: ^Node, idx: i32) -> Error {
	div := split_divider_px(ctx)
	first, second := split_children_staged(ctx, n)
	// Measure only the laid-out pair (extras stay unmeasured).
	if first >= 0 {
		if err := measure_node(ctx, first); err != nil {
			return err
		}
	}
	if second >= 0 {
		if err := measure_node(ctx, second); err != nil {
			return err
		}
	}
	f := &ctx.nodes[first] if first >= 0 else nil
	s := &ctx.nodes[second] if second >= 0 else nil
	min_w, min_h, pref_w, pref_h: i32 = 0, 0, 0, 0
	if first >= 0 && second >= 0 {
		if n.s_vertical {
			min_h = sat_add(sat_add(f.min_h, div), s.min_h)
			pref_h = sat_add(sat_add(f.pref_h, div), s.pref_h)
			min_w = max(f.min_w, s.min_w)
			pref_w = max(f.pref_w, s.pref_w)
		} else {
			min_w = sat_add(sat_add(f.min_w, div), s.min_w)
			pref_w = sat_add(sat_add(f.pref_w, div), s.pref_w)
			min_h = max(f.min_h, s.min_h)
			pref_h = max(f.pref_h, s.pref_h)
		}
	} else if first >= 0 {
		min_w, min_h, pref_w, pref_h = f.min_w, f.min_h, f.pref_w, f.pref_h
	}
	n.min_w, n.min_h, n.pref_w, n.pref_h = min_w, min_h, pref_w, pref_h
	_ = idx
	return nil
}

// arrange_split lays out the first two visible children with
// the divider strip between them; other children get no rect.
arrange_split :: proc(ctx: ^Context, idx: i32, rect: canvas.Rect, clip: canvas.Rect) {
	n := &ctx.nodes[idx]
	child_clip := rect_inter(clip, rect)
	div := split_divider_px(ctx)
	first, second := split_children_staged(ctx, n)
	for c := n.s_first; c >= 0; c = ctx.nodes[c].s_next {
		if c != first && c != second {
			clear_staged_subtree(ctx, c)
		}
	}
	if n.s_vertical {
		avail := max(0, rect.h - div)
		fsize := split_first_size(ctx, avail, n.s_ratio, n.s_min_first, n.s_min_second)
		if first >= 0 {
			ch := &ctx.nodes[first]
			ch.s_rect = {rect.x, rect.y, rect.w, fsize}
			ch.s_clip = child_clip
			arrange_children(ctx, first, ch.s_rect, child_clip)
		}
		if second >= 0 {
			ch := &ctx.nodes[second]
			sy := sat_add(rect.y, sat_add(fsize, div))
			ch.s_rect = {rect.x, sy, rect.w, max(0, avail - fsize)}
			ch.s_clip = child_clip
			arrange_children(ctx, second, ch.s_rect, child_clip)
		}
		return
	}
	avail := max(0, rect.w - div)
	fsize := split_first_size(ctx, avail, n.s_ratio, n.s_min_first, n.s_min_second)
	if first >= 0 {
		ch := &ctx.nodes[first]
		ch.s_rect = {rect.x, rect.y, fsize, rect.h}
		ch.s_clip = child_clip
		arrange_children(ctx, first, ch.s_rect, child_clip)
	}
	if second >= 0 {
		ch := &ctx.nodes[second]
		sx := sat_add(rect.x, sat_add(fsize, div))
		ch.s_rect = {sx, rect.y, max(0, avail - fsize), rect.h}
		ch.s_clip = child_clip
		arrange_children(ctx, second, ch.s_rect, child_clip)
	}
}

// clear_staged_subtree zeroes staged rects for a subtree
// the split does not lay out (extra visible children).
clear_staged_subtree :: proc(ctx: ^Context, idx: i32) {
	n := &ctx.nodes[idx]
	n.s_rect, n.s_clip = {}, {}
	for c := n.s_first; c >= 0; c = ctx.nodes[c].s_next {
		clear_staged_subtree(ctx, c)
	}
}
