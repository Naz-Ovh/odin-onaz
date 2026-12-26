// Table/list input (UIM split of list_table.odin): selection,
// keyboard, sort toggle, column drag and multi-select.
package ui

lt_cur_sel :: proc(n: ^Node) -> i32 {
	if n.pending_tab_set {
		return n.pending_tab
	}
	return n.c_active
}

lt_set_sel_committed :: proc(ctx: ^Context, n: ^Node, row: i32) -> bool {
	if n.c_cols <= 0 || n.c_disabled {
		return false
	}
	target := clamp(row, 0, n.c_cols - 1)
	changed_any := target != lt_cur_sel(n)
	if changed_any {
		n.pending_moved = true
	}
	n.c_active = target
	n.pending_tab = target
	n.pending_tab_set = true
	lt_ensure_visible(ctx, n, target)
	return changed_any
}

lt_key :: proc(ctx: ^Context, n: ^Node, e: Key) -> bool {
	if !e.down || n.c_disabled || n.c_cols <= 0 {
		return false
	}
	if e.code == .A && e.ctrl && !e.alt && n.c_sel.contains != nil {
		if n.c_sel.set_range != nil {
			n.c_sel.set_range(n.c_sel.ctx, 0, int(n.c_cols) - 1, true)
		}
		n.c_ratio = 1
		n.c_min_second = 0
		n.c_indet = true
		return true
	}
	if e.shift && (e.code == .Down || e.code == .Up || e.code == .Home || e.code == .End) && n.c_sel.contains != nil {
		return lt_key_shift(ctx, n, e)
	}
	cur := lt_cur_sel(n)
	target := cur
	if cur < 0 {
		// No selection: Down/Home take the first row, Up/End the last.
		#partial switch e.code {
		case .Down, .Home:
			target = 0
		case .Up, .End:
			target = n.c_cols - 1
		case:
			return false
		}
		_ = lt_set_sel_committed(ctx, n, target)
		return true
	}
	#partial switch e.code {
	case .Down:
		target = cur + 1
	case .Up:
		target = cur - 1
	case .Home:
		target = 0
	case .End:
		target = n.c_cols - 1
	case .Tab, .Escape, .Enter, .Space, .Backspace, .Delete, .None, .A, .C, .X, .V, .Left, .Right, .Unknown, .Insert, .Page_Up, .Page_Down, .Shift, .Ctrl, .Alt, .Meta, .Caps_Lock, .Num_Lock, .Print_Screen, .Scroll_Lock, .Pause, .Menu, .F1, .F2, .F3, .F4, .F5, .F6, .F7, .F8, .F9, .F10, .F11, .F12, .B, .D, .E, .F, .G, .H, .I, .J, .K, .L, .M, .N, .O, .P, .Q, .R, .S, .T, .U, .W, .Y, .Z, .Digit_0, .Digit_1, .Digit_2, .Digit_3, .Digit_4, .Digit_5, .Digit_6, .Digit_7, .Digit_8, .Digit_9, .Comma, .Period, .Slash, .Backslash, .Semicolon, .Apostrophe, .Bracket_Left, .Bracket_Right, .Minus, .Equal, .Grave:
		return false
	}
	_ = lt_set_sel_committed(ctx, n, target)
	return true
}

lt_toggle_sort :: proc(ctx: ^Context, n: ^Node, col: i32) {
	if col < 0 || col >= lt_col_count_c(n) || !n.c_table_cols[col].sortable {
		return
	}
	cur_col := n.pending_sort_set ? n.c_gap_x : n.c_gap_x
	cur_desc := n.pending_sort_set ? n.c_value : n.c_value
	new_col := col
	new_desc := false
	if col == cur_col {
		new_desc = !cur_desc
	}
	n.c_gap_x = new_col
	n.c_value = new_desc
	n.c_gap_x = new_col
	n.c_value = new_desc
	n.pending_sort_set = true
}

lt_col_drag_to :: proc(ctx: ^Context, n: ^Node, x: i32) {
	if n.c_disabled || ctx.drag_col < 0 {
		return
	}
	col := ctx.drag_col
	if col >= lt_col_count_c(n) {
		return
	}
	new_dev := sat_add(ctx.drag_col_w, sat_i32(i64(x) - i64(ctx.drag_col_x)))
	logical := lt_dev_to_logical(ctx, new_dev)
	logical = max(logical, lt_col_min(n.c_table_cols[col]))
	n.c_gap_y = col
	n.c_size = logical
	n.c_gap_y = col
	n.c_size = logical
	n.pending_col_set = true
}

lt_dev_to_logical :: proc(ctx: ^Context, dev: i32) -> i32 {
	if ctx.scale <= 0 {
		return dev
	}
	return sat_i32((i64(dev) * 1000 + i64(ctx.scale) / 2) / i64(ctx.scale))
}

lt_pointer_down :: proc(ctx: ^Context, n: ^Node, x: i32, y: i32) -> bool {
	idx := lt_index_of(ctx, n)
	if hgr, hok := h_scrollbar_geom(ctx, idx); hok && rect_contains(hgr.hit_lane, x, y) {
		h_scroll_down(ctx, idx, hgr, x, y)
		return true
	}
	if g, ok := lt_scrollbar_geom(ctx, idx); ok && rect_contains(g.hit_lane, x, y) {
		thumb_hit := rect_inter(g.thumb_lane, g.hit_lane)
		if rect_contains(thumb_hit, x, y) {
			start_capture(ctx, idx, true)
			ctx.drag_y = i32(clamp(i64(y) - i64(g.thumb_lane.y), 0, i64(max(1, g.thumb_lane.h - 1))))
			ctx.drag_scroll = n.scroll_y
			ctx.drag_thumb_off = i32(i64(g.thumb_lane.y) - i64(g.lane.y))
			n.pressed = true
			return true
		}
		page_delta := -i64(g.lane.h) if y < g.thumb_lane.y else i64(g.lane.h)
		{
			bx, by := anim_scroll_pos(ctx, n)
			anim_scroll_set(ctx, n, bx, i32(clamp(i64(by) + page_delta, 0, i64(g.max_scroll))))
		}
		return true
	}
	if n.kind == .Table {
		if div_col := lt_divider_at(ctx, n, x, y); div_col >= 0 {
			start_capture(ctx, idx, false)
			ctx.drag_col = div_col
			ctx.drag_col_x = x
			_, cw, _ := lt_col_rect(ctx, n, div_col)
			ctx.drag_col_w = cw
			n.pressed = true
			return true
		}
		if hcol := lt_header_col_at(ctx, n, x, y); hcol >= 0 {
			start_capture(ctx, idx, false)
			n.pressed = true
			set_pending_click(n, ctx.capture_button, ctx.capture_clicks)
			lt_toggle_sort(ctx, n, hcol)
			return true
		}
	}
	if row := lt_row_at(ctx, n, x, y); row >= 0 {
		start_capture(ctx, idx, false)
		n.pressed = true
		set_pending_click(n, ctx.capture_button, ctx.capture_clicks)
		if n.kind == .Table {
			if col := lt_col_at(ctx, n, x); col >= 0 {
				part, cstate := lt_cell_click_at(ctx, n, row, col, x, y)
				lt_cell_pending_set(n, row, col, part, cstate)
			}
		}
		lt_pointer_select(ctx, n, row, ctx.press_mods)
		return true
	}
	start_capture(ctx, idx, false)
	n.pressed = true
	return true
}

lt_thumb_drag_to :: proc(ctx: ^Context, n: ^Node, y: i32) {
	idx := lt_index_of(ctx, n)
	g, ok := lt_scrollbar_geom(ctx, idx)
	if !ok || g.travel <= 0 {
		return
	}
	anim_scroll_cancel(ctx, n)
	desired := i64(y) - i64(ctx.drag_y) - i64(g.lane.y)
	if desired == i64(ctx.drag_thumb_off) {
		n.scroll_y = clamp(ctx.drag_scroll, 0, g.max_scroll)
	} else {
		n.scroll_y = scroll_for_thumb_off(g, desired)
	}
}

lt_wheel_scroll :: proc(ctx: ^Context, n: ^Node, dy: i32) -> bool {
	if dy == 0 || n.c_disabled {
		return false
	}
	max_s := lt_max_scroll(ctx, n)
	if max_s <= 0 {
		return false
	}
	bx, by := anim_scroll_pos(ctx, n)
	anim_scroll_set(ctx, n, bx, clamp(by + dy, 0, max_s))
	return true
}

// ---- multi-select (U6) ----

lt_sel_mark_changed :: proc(n: ^Node) {
	n.c_ratio = 1
}

lt_sel_anchor :: proc(n: ^Node) -> i32 {
	if n.c_min_second < 0 {
		return lt_cur_sel(n)
	}
	return clamp(n.c_min_second, 0, max(0, n.c_cols - 1))
}

lt_apply_range :: proc(ctx: ^Context, n: ^Node, anchor: i32, extent: i32) {
	if n.c_sel.set_range == nil {
		return
	}
	lo := min(anchor, extent)
	hi := max(anchor, extent)
	n.c_sel.set_range(n.c_sel.ctx, int(lo), int(hi), true)
	lt_sel_mark_changed(n)
}

lt_key_shift :: proc(ctx: ^Context, n: ^Node, e: Key) -> bool {
	cur := lt_cur_sel(n)
	anchor := lt_sel_anchor(n)
	target := cur
	if cur < 0 {
		// No selection: Down/Home take the first row, Up/End the
		// last, and the range anchors on that row.
		#partial switch e.code {
		case .Down, .Home:
			target = 0
		case .Up, .End:
			target = n.c_cols - 1
		case:
			return false
		}
		anchor = target
		target = clamp(target, 0, n.c_cols - 1)
		_ = lt_set_sel_committed(ctx, n, target)
		if n.c_sel.set_range != nil {
			lt_apply_range(ctx, n, anchor, target)
		}
		n.c_indet = true
		return true
	}
	#partial switch e.code {
	case .Down:
		target = cur + 1
	case .Up:
		target = cur - 1
	case .Home:
		target = 0
	case .End:
		target = n.c_cols - 1
	case:
		return false
	}
	target = clamp(target, 0, n.c_cols - 1)
	_ = lt_set_sel_committed(ctx, n, target)
	if n.c_sel.set_range != nil {
		lt_apply_range(ctx, n, anchor, target)
	}
	n.c_indet = true
	return true
}

// POINTER_SECONDARY is the button code of the context (right) button.
@(private)
POINTER_SECONDARY :: 3

// lt_pointer_select applies a press on row to the cursor and the selection.
lt_pointer_select :: proc(ctx: ^Context, n: ^Node, row: i32, mods: Modifiers) {
	if n.c_sel.contains == nil {
		_ = lt_set_sel_committed(ctx, n, row)
		n.c_min_second = row
		n.s_min_second = row
		return
	}
	// A context click keeps a selection that already holds its row.
	if ctx.capture_button == POINTER_SECONDARY && sel_contains(n.c_sel, int(row)) {
		_ = lt_set_sel_committed(ctx, n, row)
		return
	}
	ctrl := .Ctrl in mods
	shift := .Shift in mods
	if shift && ctrl {
		// Ctrl+Shift: extend range without clearing.
		anchor := lt_sel_anchor(n)
		_ = lt_set_sel_committed(ctx, n, row)
		if n.c_sel.set_range != nil {
			lt_apply_range(ctx, n, anchor, row)
		}
		n.c_indet = true
		n.s_indet = true
		return
	}
	if shift {
		anchor := lt_sel_anchor(n)
		_ = lt_set_sel_committed(ctx, n, row)
		if n.c_sel.clear_all != nil {
			n.c_sel.clear_all(n.c_sel.ctx)
		}
		if n.c_sel.set_range != nil {
			lt_apply_range(ctx, n, anchor, row)
		}
		n.c_indet = true
		n.s_indet = true
		return
	}
	if ctrl {
		_ = lt_set_sel_committed(ctx, n, row)
		if n.c_sel.set_row != nil {
			now := sel_contains(n.c_sel, int(row))
			n.c_sel.set_row(n.c_sel.ctx, int(row), !now)
			lt_sel_mark_changed(n)
		}
		n.c_min_second = row
		n.s_min_second = row
		n.c_indet = false
		n.s_indet = false
		return
	}
	_ = lt_set_sel_committed(ctx, n, row)
	if n.c_sel.clear_all != nil {
		n.c_sel.clear_all(n.c_sel.ctx)
	}
	if n.c_sel.set_row != nil {
		n.c_sel.set_row(n.c_sel.ctx, int(row), true)
		lt_sel_mark_changed(n)
	}
	n.c_min_second = row
	n.s_min_second = row
	n.c_indet = false
	n.s_indet = false
}

