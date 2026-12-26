// Menu bar widget (U9): a row of titles in the retained tree.
// Alt or F10 focuses the first bar; Left/Right/Home/End move
// the active title, Down/Enter/Space opens its menu, Up/Escape
// closes it, and clicking a title toggles it. The bar owns only
// the open state (pending like tabs); hosts render the open
// menu themselves, typically with onaz:ui/overlay anchored at
// menu_bar_item_rect below the bar, and call menu_bar_close
// when that overlay closes. With a menu open, Left/Right move
// the open menu too. Mnemonic letters are not interpreted.
package ui

import "onaz:gfx/canvas"
import dl "onaz:gfx/display_list"
import theme "onaz:ui/theme"

Menu_Bar_Opts :: struct {
	a11y_name: string,
	a11y_description: string,
	disabled: bool,
	hidden:   bool,
	name:     string,
	grow:     i32,
	align:    Align,
}

// menubar_open_committed is the committed open index (-1 closed)
// packed as c_gap_x = open+1 so the zero value is closed.
menubar_open_committed :: proc(n: ^Node) -> i32 {
	return n.c_gap_x - 1
}

// menubar_open_eff is the pending open when one is live, else
// the committed open (the build-time effective value).
menubar_open_eff :: proc(n: ^Node) -> i32 {
	if n.pending_tab_set {
		return n.pending_tab
	}
	return menubar_open_committed(n)
}

// menubar_set_open stores a dispatch open/close as pending; the
// next build reports it with changed=true and stages it into
// c_gap_x at commit. idx -1 closes.
menubar_set_open :: proc(ctx: ^Context, n: ^Node, idx: i32) {
	count := tabs_count_committed(n)
	target: i32 = -1
	if idx >= 0 && count > 0 {
		target = clamp(idx, 0, count - 1)
	}
	if target == menubar_open_eff(n) && n.pending_tab_set && n.pending_tab == target {
		return
	}
	n.pending_tab = target
	n.pending_tab_set = true
	if target >= 0 {
		n.c_active = target
	}
}

// menubar_set_active moves the highlighted title (dispatch-owned
// c_active, staged verbatim by the build). Open menus follow.
menubar_set_active :: proc(ctx: ^Context, n: ^Node, idx: i32) {
	count := tabs_count_committed(n)
	if count <= 0 || n.c_disabled {
		return
	}
	target := clamp(idx, 0, count - 1)
	n.c_active = target
	if menubar_open_eff(n) >= 0 {
		menubar_set_open(ctx, n, target)
	}
}

// menu_bar_close closes the bar's open menu (host calls this
// when the dropdown overlay it opened has closed). It stages
// the close as pending, so the next build reports changed.
@(require_results)
menu_bar_close :: proc(ctx: ^Context, h: Node_Handle) -> Error {
	if ctx == nil || !ctx.initialized {
		return Ui_Error.Bad_Config
	}
	idx := i32(h.index)
	if !node_ok(ctx, idx, h.generation) || ctx.nodes[idx].kind != .Menu_Bar {
		return Ui_Error.Bad_Handle
	}
	menubar_set_open(ctx, &ctx.nodes[idx], -1)
	return nil
}

// menu_bar_open_idx returns the committed open index of the bar
// built under id, or -1 when closed/absent.
menu_bar_open_idx :: proc(ctx: ^Context, id: string) -> int {
	if ctx == nil || !ctx.initialized {
		return -1
	}
	for i in 1..<len(ctx.nodes) {
		n := &ctx.nodes[i]
		if n.used && !n.staged_new && n.kind == .Menu_Bar && n.c_id == id {
			return int(menubar_open_committed(n))
		}
	}
	return -1
}

// menu_bar_item_rect returns title idx's committed rect (for
// anchoring an overlay dropdown below the bar).
menu_bar_item_rect :: proc(ctx: ^Context, h: Node_Handle, idx: int) -> (canvas.Rect, bool) {
	if ctx == nil || !ctx.initialized {
		return {}, false
	}
	i := i32(h.index)
	if !node_ok(ctx, i, h.generation) || ctx.nodes[i].kind != .Menu_Bar {
		return {}, false
	}
	return tabs_seg_rect(ctx, &ctx.nodes[i], i32(idx))
}

// menubar_focus_first focuses the first live menu bar (the
// Alt/F10 gesture). Reports whether one was found.
menubar_focus_first :: proc(ctx: ^Context) -> bool {
	for i in 1..<len(ctx.nodes) {
		n := &ctx.nodes[i]
		if n.used && !n.staged_new && n.kind == .Menu_Bar && n.c_visible && !n.c_disabled && rect_area(n.c_rect) {
			set_focus(ctx, i32(i))
			return true
		}
	}
	return false
}

// menubar_at_x maps a pointer x to a committed title or -1.
menubar_at_x :: proc(ctx: ^Context, n: ^Node, x: i32) -> i32 {
	count := tabs_count_committed(n)
	for i: i32 = 0; i < count; i += 1 {
		seg, ok := tabs_seg_rect(ctx, n, i)
		if ok && x >= seg.x && x < sat_add(seg.x, seg.w) {
			return i
		}
	}
	return -1
}

// menubar_key handles arrows/Home/End and open/close keys for a
// focused bar. When open, Left/Right/Home/End move the open
// menu with the active title.
menubar_key :: proc(ctx: ^Context, n: ^Node, e: Key) -> bool {
	if !e.down || n.c_disabled {
		return false
	}
	count := tabs_count_committed(n)
	if count <= 0 {
		return false
	}
	set_pending_click(n, 0, 1)
	cur := clamp(n.c_active, 0, count - 1)
	open := menubar_open_committed(n)
	switch e.code {
	case .Right:
		menubar_set_active(ctx, n, (cur + 1) % count)
	case .Left:
		next := cur - 1
		if next < 0 {
			next = count - 1
		}
		menubar_set_active(ctx, n, next)
	case .Home:
		menubar_set_active(ctx, n, 0)
	case .End:
		menubar_set_active(ctx, n, count - 1)
	case .Down, .Enter, .Space:
		if open == cur {
			menubar_set_open(ctx, n, -1)
		} else {
			menubar_set_open(ctx, n, cur)
		}
	case .Up:
		if open >= 0 {
			menubar_set_open(ctx, n, -1)
		} else {
			return false
		}
	case .Escape:
		if open >= 0 {
			menubar_set_open(ctx, n, -1)
		} else {
			return false
		}
	case .Tab, .Backspace, .Delete, .None, .A, .C, .X, .V, .Unknown, .Insert, .Page_Up, .Page_Down, .Shift, .Ctrl, .Alt, .Meta, .Caps_Lock, .Num_Lock, .Print_Screen, .Scroll_Lock, .Pause, .Menu, .F1, .F2, .F3, .F4, .F5, .F6, .F7, .F8, .F9, .F10, .F11, .F12, .B, .D, .E, .F, .G, .H, .I, .J, .K, .L, .M, .N, .O, .P, .Q, .R, .S, .T, .U, .W, .Y, .Z, .Digit_0, .Digit_1, .Digit_2, .Digit_3, .Digit_4, .Digit_5, .Digit_6, .Digit_7, .Digit_8, .Digit_9, .Comma, .Period, .Slash, .Backslash, .Semicolon, .Apostrophe, .Bracket_Left, .Bracket_Right, .Minus, .Equal, .Grave:
		return false
	}
	return true
}

// menu_bar builds the bar and returns the effective open title
// index (-1 when closed) plus whether this frame's dispatch
// opened, closed or moved it. Labels pack like tabs; the open
// state is owned by the bar (no passed-in value).
@(require_results)
menu_bar :: proc(ctx: ^Context, id: string, titles: []string, opts: Menu_Bar_Opts = {}) -> (open_idx: int, changed: bool, err: Error) {
	idx, rerr := resolve(ctx, id, .Menu_Bar)
	if rerr != nil {
		return -1, false, rerr
	}
	n := &ctx.nodes[idx]
	a11y_stage_override(ctx, idx, opts.a11y_name, opts.a11y_description, false)
	if len(titles) == 0 {
		verr := set_props(ctx, n, "", opts.name, opts.disabled, !opts.hidden, opts.grow, opts.align)
		if verr != nil {
			return -1, false, verr
		}
		n.s_cols = 0
		n.s_active = 0
		n.s_gap_x = 1 // open+1 == 0, closed
		n.s_pad = -1
		n.s_gap = -1
		return -1, false, nil
	}
	packed, perr := tabs_pack_labels(ctx, titles)
	if perr != nil {
		return -1, false, perr
	}
	verr := set_props(ctx, n, packed, opts.name, opts.disabled, !opts.hidden, opts.grow, opts.align)
	if verr != nil {
		return -1, false, verr
	}
	if len(opts.name) == 0 {
		n.s_name = ""
		if n.c_name != "" {
			n.prop_changed = true
		}
	}
	count := i32(len(titles))
	committed_open := menubar_open_committed(n)
	eff_open := committed_open
	pending_wins := n.pending_tab_set && !n.staged_new && !opts.disabled && !opts.hidden
	if pending_wins {
		eff_open = n.pending_tab
		if eff_open >= count {
			eff_open = -1
		}
	}
	changed = pending_wins && eff_open != committed_open
	eff_active := clamp(n.c_active, 0, count - 1)
	if eff_open >= 0 {
		eff_active = eff_open
	}
	n.s_cols = count
	n.s_active = eff_active
	n.s_gap_x = eff_open + 1
	n.s_pad = -1
	n.s_gap = -1
	if packed != n.c_text || count != n.c_cols || eff_active != n.c_active || eff_open != committed_open {
		n.prop_changed = true
	}
	return int(eff_open), changed, nil
}

// measure_menu_bar sizes titles like tabs (summed segments,
// nominal height).
measure_menu_bar :: proc(ctx: ^Context, n: ^Node) -> Error {
	pad := pad_px(ctx, n)
	style := text_style(ctx, false)
	total: i32 = 0
	count := n.s_cols
	if count < 0 {
		count = 0
	}
	for i: i32 = 0; i < count; i += 1 {
		lab := tabs_label_at(n.s_text, i)
		tw, terr := measure_w_cached(ctx, lab, style)
		if terr != nil {
			return Ui_Error.Text_Failed
		}
		total = sat_add(total, sat_add(tw, sat_add(pad, pad)))
	}
	n.pref_w = total
	n.min_w = total
	nominal_h(ctx, n, BUTTON_H)
	return nil
}

// paint_menu_bar draws flat titles; the active title takes the
// selection fill when the bar is focused, the hover fill while
// its menu would be open.
paint_menu_bar :: proc(ctx: ^Context, n: ^Node) -> Error {
	idx_of := lt_index_of(ctx, n)
	focused := idx_of == ctx.focus_idx && n.generation == ctx.focus_gen && !n.c_disabled
	open := menubar_open_committed(n)
	count := tabs_count_committed(n)
	pad := cpad_px(ctx, n)
	style := text_style(ctx, false)
	base := baseline_for(ctx, n.c_rect, style)
	color := label_color(ctx, n)
	var_err: Error = nil
	for i: i32 = 0; i < count; i += 1 {
		seg, ok := tabs_seg_rect(ctx, n, i)
		if !ok {
			continue
		}
		if i == open {
			dl.fill_rect(ctx.dl, seg, theme.hover_weak_of(ctx.theme))
		} else if focused && i == n.c_active {
			dl.fill_rect(ctx.dl, seg, ctx.theme.selection)
		}
		tx := seg.x + pad
		mw := max(0, seg.w - 2 * pad)
		if e := draw_text(ctx, tx, base, tabs_label_at(n.c_text, i), style, color, mw); e != nil && var_err == nil {
			var_err = e
		}
	}
	return var_err
}
