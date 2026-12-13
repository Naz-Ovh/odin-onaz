// Virtualized list and table: one retained node each, only
// visible rows are queried during paint (paint_table.odin).
// Borrowed-data contract: the table columns slice and both
// callbacks must remain valid until frame_end paints, exactly
// like Image_View pixels and overlay menu items. Selection,
// sort and column-width dispatch results ride on the node
// (slider/tabs pending pattern) until a commit consumes them.
// Node storage reuses kind-scoped fields to keep Node small for
// stack-embedded slabs: sel=c_active, rows=c_cols, row_h=c_min_first,
// sort=c_gap_x/c_value, divider resize=c_gap_y/c_size, selection
// pending via pending_tab/pending_tab_set (see node.odin comments).
package ui

// List_Row_Fn fills up to len(buf) bytes for row and returns
// the row text (a view of buf or of caller-owned storage).
List_Row_Fn :: proc(user: rawptr, row: int, buf: []u8) -> string

// List_Opts: row_height is logical px (<= 0 defaults to 24).
List_Opts :: struct {
	row_height: i32,
	selection: Selection_Iface,
	disabled:   bool,
	hidden:     bool,
	name:       string,
	grow:       i32,
	align:      Align,
}

// List_Result: selected is -1 when row_count is 0; activated
// fires once per committed Enter/Space press while focused.
// button/clicks describe the press behind this frame's
// selection/activation (1 primary, 3 right, 0 keyboard) and
// its click count (1 single, 2 double); both 0 when neither
// a selection nor an activation is pending.
List_Result :: struct {
	selected:  int,
	changed:   bool,
	sel_changed: bool,
	activated: bool,
	button:    i32,
	clicks:    i32,
}

Table_Align :: enum {
	Left,
	Center,
	Right,
}

// Table_Column: width in logical px (<= 0 uses the effective
// min_width); min_width <= 0 defaults to 48 logical px.
Table_Column :: struct {
	title:     string,
	width:     i32,
	min_width: i32,
	align:     Table_Align,
	sortable:  bool,
}

// Table_Cell_Fn fills up to len(buf) bytes for (row, col).
Table_Cell_Fn :: proc(user: rawptr, row: int, col: int, buf: []u8) -> string

// Table_Opts: row_height <= 0 defaults to 24 logical px;
// sort_col < 0 means unsorted.
Table_Opts :: struct {
	row_height: i32,
	selection: Selection_Iface,
	sort_col:   int,
	sort_desc:  bool,
	disabled:   bool,
	hidden:     bool,
	name:       string,
	grow:       i32,
	align:      Align,
}

// Table_Result: col_resized >= 0 when a divider drag is pending
// (new_col_width is its new logical width); it clears next frame.
Table_Result :: struct {
	selected:     int,
	changed:      bool,
	sel_changed: bool,
	sort_col:     int,
	sort_desc:    bool,
	sort_changed: bool,
	col_resized:  int,
	new_col_width: i32,
	// Press behind this frame's selection/sort (see List_Result).
	button:       i32,
	clicks:       i32,
}

LT_DEFAULT_ROW_H :: 24
LT_HEADER_H :: 26
LT_MIN_COL_W :: 48
LT_DIVIDER :: 6

lt_norm_row_h :: proc(v: i32) -> i32 {
	if v <= 0 {
		return LT_DEFAULT_ROW_H
	}
	return v
}

lt_clamp_rows :: proc(row_count: int) -> i32 {
	if row_count <= 0 {
		return 0
	}
	if i64(row_count) > i64(max(i32)) {
		return max(i32)
	}
	return i32(row_count)
}

lt_clamp_sel :: proc(selected: int, rows: i32) -> i32 {
	if rows <= 0 {
		return -1
	}
	if i64(selected) > i64(max(i32)) {
		return rows - 1
	}
	if selected < 0 {
		return 0
	}
	return clamp(i32(selected), 0, rows - 1)
}

lt_col_min :: proc(col: Table_Column) -> i32 {
	if col.min_width <= 0 {
		return LT_MIN_COL_W
	}
	return col.min_width
}

lt_col_w_logical :: proc(columns: []Table_Column, col: i32, over_col: i32, over_w: i32) -> i32 {
	if col < 0 || int(col) >= len(columns) {
		return 0
	}
	c := columns[col]
	if col == over_col && over_w > 0 {
		return max(over_w, lt_col_min(c))
	}
	w := c.width
	if w <= 0 {
		w = lt_col_min(c)
	}
	return max(w, lt_col_min(c))
}

lt_cols_count :: proc(columns: []Table_Column) -> i32 {
	if i64(len(columns)) > i64(max(i32)) {
		return max(i32)
	}
	return i32(len(columns))
}

lt_cols_changed :: proc(old: []Table_Column, new: []Table_Column) -> bool {
	if len(old) != len(new) {
		return true
	}
	for i in 0..<len(new) {
		if old[i].title != new[i].title || old[i].width != new[i].width ||
		   old[i].min_width != new[i].min_width || old[i].align != new[i].align ||
		   old[i].sortable != new[i].sortable {
			return true
		}
	}
	return false
}

lt_stage_common :: proc(ctx: ^Context, n: ^Node, name: string, disabled: bool, hidden: bool, grow: i32, align: Align, rows: i32, row_h: i32, over_col: i32, over_w: i32) -> Error {
	verr := set_props(ctx, n, "", name, disabled, !hidden, grow, align)
	if verr != nil {
		return verr
	}
	n.s_pad = 0
	n.s_gap = -1
	n.s_cols = rows
	n.s_min_first = row_h
	n.s_gap_y = over_col
	n.s_size = over_w
	if rows != n.c_cols || row_h != n.c_min_first || over_col != n.c_gap_y || over_w != n.c_size {
		n.prop_changed = true
	}
	if rect_area(n.c_rect) {
		total := lt_rows_px(ctx, rows, row_h)
		if n.kind == .Table {
			total = sat_add(total, scale_px(ctx, LT_HEADER_H))
		}
		n.scroll_y = clamp(n.scroll_y, 0, max(0, sat_i32(i64(total) - i64(n.c_rect.h))))
	}
	return nil
}

lt_rows_px :: proc(ctx: ^Context, rows: i32, row_h_logical: i32) -> i32 {
	// takes the (already normalized) logical row height, scaled
	if rows <= 0 {
		return 0
	}
	return sat_i32(i64(rows) * i64(scale_px(ctx, lt_norm_row_h(row_h_logical))))
}

lt_eff_sel :: proc(n: ^Node, passed: i32, rows: i32, sel_pending: bool) -> i32 {
	if rows <= 0 {
		return -1
	}
	if sel_pending {
		return clamp(n.pending_tab, 0, rows - 1)
	}
	return passed
}

// list stages a virtualized scrolling list. changed is true
// only on the committed frame a click/keyboard selection lands
// (app adopts res.selected after a successful frame_end).
@(require_results)
list :: proc(ctx: ^Context, id: string, row_count: int, selected: int, user: rawptr, get_row: List_Row_Fn, opts: List_Opts = {}) -> (res: List_Result, err: Error) {
	idx, rerr := resolve(ctx, id, .List)
	if rerr != nil {
		return {}, rerr
	}
	n := &ctx.nodes[idx]
	rows := lt_clamp_rows(row_count)
	row_h := lt_norm_row_h(opts.row_height)
	if verr := lt_stage_common(ctx, n, opts.name, opts.disabled, opts.hidden, opts.grow, opts.align, rows, row_h, -1, 0); verr != nil {
		return {}, verr
	}
	passed := lt_clamp_sel(selected, rows)
	pending_wins := n.pending_tab_set && !n.staged_new && !opts.disabled && !opts.hidden
	eff := lt_eff_sel(n, passed, rows, pending_wins)
	res.selected = int(eff)
	res.changed = pending_wins && rows > 0 && eff != passed
	res.sel_changed = n.c_ratio != 0 && !opts.disabled && !opts.hidden
	res.activated = n.pending_act && !opts.disabled && !opts.hidden
	if res.activated || pending_wins {
		res.button, res.clicks = pending_click(n)
	}
	n.s_active = eff
	if eff != n.c_active {
		n.prop_changed = true
	}
	n.s_user = user
	n.s_sel = opts.selection
	n.s_get_row = get_row
	n.s_get_cell = nil
	n.s_table_cols = nil
	n.s_gap_x = -1
	n.s_value = false
	if user != n.c_user || get_row != n.c_get_row || n.c_get_cell != nil || n.c_gap_x >= 0 {
		n.prop_changed = true
	}
	return res, nil
}

// table stages a virtualized sortable/resizable table. Header
// clicks toggle sort (same column flips direction, a new column
// sorts ascending) and divider drags report col_resized with
// the new logical width; the app adopts both after commit.
@(require_results)
table :: proc(ctx: ^Context, id: string, columns: []Table_Column, row_count: int, selected: int, user: rawptr, get_cell: Table_Cell_Fn, opts: Table_Opts = {}) -> (res: Table_Result, err: Error) {
	idx, rerr := resolve(ctx, id, .Table)
	if rerr != nil {
		return {}, rerr
	}
	n := &ctx.nodes[idx]
	rows := lt_clamp_rows(row_count)
	row_h := lt_norm_row_h(opts.row_height)
	count := lt_cols_count(columns)
	col_resized: i32 = -1
	new_w: i32 = 0
	over_col: i32 = -1
	over_w: i32 = 0
	resize_wins := n.pending_col_set && !n.staged_new && !opts.disabled && !opts.hidden
	if resize_wins && n.c_gap_y >= 0 && n.c_gap_y < count {
		col_resized = n.c_gap_y
		new_w = max(n.c_size, lt_col_min(columns[n.c_gap_y]))
		over_col, over_w = col_resized, new_w
	}
	if verr := lt_stage_common(ctx, n, opts.name, opts.disabled, opts.hidden, opts.grow, opts.align, rows, row_h, over_col, over_w); verr != nil {
		return {}, verr
	}
	passed := lt_clamp_sel(selected, rows)
	pending_wins := n.pending_tab_set && !n.staged_new && !opts.disabled && !opts.hidden
	eff := lt_eff_sel(n, passed, rows, pending_wins)
	res.selected = int(eff)
	res.changed = pending_wins && rows > 0 && eff != passed
	p_col: i32 = -1
	if opts.sort_col >= 0 && i64(opts.sort_col) < i64(count) {
		p_col = i32(opts.sort_col)
	}
	p_desc := opts.sort_desc && p_col >= 0
	sort_wins := n.pending_sort_set && !n.staged_new && !opts.disabled && !opts.hidden
	e_col, e_desc := p_col, p_desc
	if sort_wins {
		e_col = n.c_gap_x
		e_desc = n.c_value && e_col >= 0
		if e_col < 0 || e_col >= count {
			e_col, e_desc = -1, false
		}
	}
	res.sel_changed = n.c_ratio != 0 && !opts.disabled && !opts.hidden
	res.sort_col = int(e_col)
	res.sort_desc = e_desc
	res.sort_changed = sort_wins && (e_col != p_col || e_desc != p_desc)
	if pending_wins || sort_wins {
		res.button, res.clicks = pending_click(n)
	}
	res.col_resized = int(col_resized)
	res.new_col_width = new_w
	n.s_active = eff
	if eff != n.c_active {
		n.prop_changed = true
	}
	n.s_user = user
	n.s_sel = opts.selection
	n.s_get_row = nil
	n.s_get_cell = get_cell
	n.s_table_cols = columns
	n.s_gap_x = e_col
	n.s_value = e_desc
	if user != n.c_user || get_cell != n.c_get_cell || n.c_get_row != nil ||
	   lt_cols_changed(n.c_table_cols, columns) || e_col != n.c_gap_x || e_desc != n.c_value {
		n.prop_changed = true
	}
	return res, nil
}

measure_list_table :: proc(ctx: ^Context, n: ^Node) -> Error {
	row_h := scale_px(ctx, lt_norm_row_h(n.s_min_first))
	rows_px := lt_rows_px(ctx, n.s_cols, n.s_min_first)
	if n.kind == .Table {
		pref_w: i64 = 0
		min_w: i64 = 0
		for i in 0..<len(n.s_table_cols) {
			pref_w += i64(scale_px(ctx, lt_col_w_logical(n.s_table_cols, i32(i), n.s_gap_y, n.s_size)))
			min_w += i64(scale_px(ctx, lt_col_min(n.s_table_cols[i])))
		}
		n.pref_w = sat_i32(pref_w)
		n.min_w = sat_i32(min_w)
		n.pref_h = sat_add(rows_px, scale_px(ctx, LT_HEADER_H))
		n.min_h = scale_px(ctx, LT_HEADER_H) + row_h
	} else {
		n.pref_w = scale_px(ctx, 240)
		n.min_w = scale_px(ctx, 48)
		n.pref_h = max(rows_px, row_h)
		n.min_h = row_h
	}
	return nil
}


// ---- committed geometry (shared by paint, dispatch, cursor) ----

lt_header_h :: proc(ctx: ^Context) -> i32 {
	return scale_px(ctx, LT_HEADER_H)
}

lt_row_h_dev :: proc(ctx: ^Context, n: ^Node) -> i32 {
	return scale_px(ctx, lt_norm_row_h(n.c_min_first))
}

lt_body_top :: proc(ctx: ^Context, n: ^Node) -> i32 {
	if n.kind == .Table {
		return sat_add(n.c_rect.y, lt_header_h(ctx))
	}
	return n.c_rect.y
}

lt_body_h :: proc(ctx: ^Context, n: ^Node) -> i32 {
	top := lt_body_top(ctx, n)
	body := max(0, sat_i32(i64(n.c_rect.y) + i64(n.c_rect.h) - i64(top)))
	if h_has_lane(ctx, n) {
		body = max(0, sat_i32(i64(body) - i64(h_lane_h(ctx))))
	}
	return body
}

lt_max_scroll :: proc(ctx: ^Context, n: ^Node) -> i32 {
	rows_px := lt_rows_px(ctx, n.c_cols, n.c_min_first)
	return max(0, sat_i32(i64(rows_px) - i64(lt_body_h(ctx, n))))
}

lt_eff_scroll :: proc(ctx: ^Context, n: ^Node) -> i32 {
	return clamp(n.scroll_y, 0, lt_max_scroll(ctx, n))
}

lt_col_count_c :: proc(n: ^Node) -> i32 {
	return lt_cols_count(n.c_table_cols)
}

lt_col_w_dev :: proc(ctx: ^Context, n: ^Node, col: i32) -> i32 {
	return scale_px(ctx, lt_col_w_logical(n.c_table_cols, col, n.c_gap_y, n.c_size))
}

lt_col_rect :: proc(ctx: ^Context, n: ^Node, col: i32) -> (x: i32, w: i32, ok: bool) {
	count := lt_col_count_c(n)
	if col < 0 || col >= count {
		return 0, 0, false
	}
	x = sat_i32(i64(n.c_rect.x) - i64(h_eff_scroll(ctx, n)))
	for i: i32 = 0; i < col; i += 1 {
		x = sat_add(x, lt_col_w_dev(ctx, n, i))
	}
	return x, lt_col_w_dev(ctx, n, col), true
}

lt_divider_px :: proc(ctx: ^Context) -> i32 {
	return max(1, scale_px(ctx, LT_DIVIDER))
}

lt_divider_at :: proc(ctx: ^Context, n: ^Node, x: i32, y: i32) -> i32 {
	if n.kind != .Table || n.c_disabled || !n.c_visible {
		return -1
	}
	hh := lt_header_h(ctx)
	if y < n.c_rect.y || y >= sat_add(n.c_rect.y, hh) {
		return -1
	}
	div := lt_divider_px(ctx)
	half := div / 2
	count := lt_col_count_c(n)
	for c: i32 = 0; c + 1 < count; c += 1 {
		cx, cw, ok := lt_col_rect(ctx, n, c)
		if !ok {
			continue
		}
		boundary := sat_add(cx, cw)
		if x >= boundary - half && x < boundary + (div - half) {
			return c
		}
	}
	return -1
}

lt_header_col_at :: proc(ctx: ^Context, n: ^Node, x: i32, y: i32) -> i32 {
	if n.kind != .Table {
		return -1
	}
	hh := lt_header_h(ctx)
	if y < n.c_rect.y || y >= sat_add(n.c_rect.y, hh) {
		return -1
	}
	count := lt_col_count_c(n)
	for c: i32 = 0; c < count; c += 1 {
		cx, cw, ok := lt_col_rect(ctx, n, c)
		if ok && x >= cx && x < sat_add(cx, cw) {
			return c
		}
	}
	return -1
}

lt_row_at :: proc(ctx: ^Context, n: ^Node, x: i32, y: i32) -> i32 {
	if n.c_disabled || !n.c_visible || n.c_cols <= 0 {
		return -1
	}
	if !rect_contains(rect_inter(n.c_rect, n.c_clip), x, y) {
		return -1
	}
	if g, ok := lt_scrollbar_geom(ctx, lt_index_of(ctx, n)); ok && rect_contains(g.hit_lane, x, y) {
		return -1
	}
	row_h := lt_row_h_dev(ctx, n)
	if row_h <= 0 {
		return -1
	}
	top := lt_body_top(ctx, n)
	if y < top || y >= sat_add(top, lt_body_h(ctx, n)) {
		return -1
	}
	rel := i64(y) - i64(top) + i64(lt_eff_scroll(ctx, n))
	row := i32(rel / i64(row_h))
	if row < 0 || row >= n.c_cols {
		return -1
	}
	return row
}

lt_index_of :: proc(ctx: ^Context, n: ^Node) -> i32 {
	for i in 0..<len(ctx.nodes) {
		if &ctx.nodes[i] == n {
			return i32(i)
		}
	}
	return -1
}

lt_visible_range :: proc(ctx: ^Context, n: ^Node) -> (first: i32, last: i32) {
	rows := n.c_cols
	if rows <= 0 {
		return 0, 0
	}
	row_h := lt_row_h_dev(ctx, n)
	body := lt_body_h(ctx, n)
	if row_h <= 0 || body <= 0 {
		return 0, 0
	}
	scroll := i64(lt_eff_scroll(ctx, n))
	first = i32(scroll / i64(row_h))
	count := i32((i64(body) + i64(row_h) - 1) / i64(row_h))
	last = min(rows, sat_add(first, count))
	return first, last
}

lt_ensure_visible :: proc(ctx: ^Context, n: ^Node, row: i32) {
	row_h := lt_row_h_dev(ctx, n)
	body := lt_body_h(ctx, n)
	if row_h <= 0 || body <= 0 || row < 0 {
		return
	}
	top_px := i64(row) * i64(row_h)
	if top_px < i64(n.scroll_y) {
		n.scroll_y = i32(top_px)
	} else if top_px + i64(row_h) > i64(n.scroll_y) + i64(body) {
		n.scroll_y = sat_i32(top_px + i64(row_h) - i64(body))
	}
	n.scroll_y = clamp(n.scroll_y, 0, lt_max_scroll(ctx, n))
}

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
	n.c_active = target
	n.pending_tab = target
	n.pending_tab_set = true
	lt_ensure_visible(ctx, n, target)
	add_damage(ctx, n.c_rect)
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
		add_damage(ctx, n.c_rect)
		return true
	}
	if e.shift && (e.code == .Down || e.code == .Up || e.code == .Home || e.code == .End) && n.c_sel.contains != nil {
		return lt_key_shift(ctx, n, e)
	}
	cur := lt_cur_sel(n)
	if cur < 0 {
		cur = 0
	}
	target := cur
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
	add_damage(ctx, n.c_rect)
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
	add_damage(ctx, n.c_rect)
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
		n.scroll_y = i32(clamp(i64(n.scroll_y) + page_delta, 0, i64(g.max_scroll)))
		add_damage(ctx, n.c_rect)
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
			add_damage(ctx, n.c_rect)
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
		lt_pointer_select(ctx, n, row, ctx.press_mods)
		return true
	}
	start_capture(ctx, idx, false)
	n.pressed = true
	add_damage(ctx, n.c_rect)
	return true
}

lt_thumb_drag_to :: proc(ctx: ^Context, n: ^Node, y: i32) {
	idx := lt_index_of(ctx, n)
	g, ok := lt_scrollbar_geom(ctx, idx)
	if !ok || g.travel <= 0 {
		return
	}
	desired := i64(y) - i64(ctx.drag_y) - i64(g.lane.y)
	if desired == i64(ctx.drag_thumb_off) {
		n.scroll_y = clamp(ctx.drag_scroll, 0, g.max_scroll)
	} else {
		n.scroll_y = scroll_for_thumb_off(g, desired)
	}
	add_damage(ctx, n.c_rect)
}

lt_wheel_scroll :: proc(ctx: ^Context, n: ^Node, dy: i32) -> bool {
	if dy == 0 || n.c_disabled {
		return false
	}
	max_s := lt_max_scroll(ctx, n)
	if max_s <= 0 {
		return false
	}
	n.scroll_y = clamp(n.scroll_y + dy, 0, max_s)
	add_damage(ctx, n.c_rect)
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
	if cur < 0 {
		cur = 0
	}
	anchor := lt_sel_anchor(n)
	target := cur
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
	add_damage(ctx, n.c_rect)
	return true
}

lt_pointer_select :: proc(ctx: ^Context, n: ^Node, row: i32, mods: Modifiers) {
	if n.c_sel.contains == nil {
		_ = lt_set_sel_committed(ctx, n, row)
		n.c_min_second = row
		n.s_min_second = row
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

