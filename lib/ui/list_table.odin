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
	a11y_name: string,
	a11y_description: string,
	row_height: i32,
	selection: Selection_Iface,
	disabled:   bool,
	hidden:     bool,
	name:       string,
	grow:       i32,
	align:      Align,
	// Selection-row style (paint_table.odin): style.bg is the
	// cursor-row fill (0 = theme.accent; a translucent value
	// washes over the surface), style.ink is the cursor-row
	// text ink (0 = accent_text, or normal ink when bg is set),
	// style.border is the optional left accent-marker colour
	// (0 = no marker). Other Style fields are ignored except
	// font_size/font_weight (cell text) and has_radius (the
	// outer border radius). sel_marker_w is the marker width
	// in logical px (<= 0 = 3).
	style:         Style,
	sel_marker_w:  i32,
}

// List_Result: selected is -1 when row_count is 0 or when no
// row is selected (selected < 0 passed in); activated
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
	// stretch columns share the viewport width left over by
	// the fixed columns (grow is the share weight, <= 0 = 1);
	// a stretch column never shrinks below its min_width.
	stretch:   bool,
	grow:      i32,
}

// Table_Cell_Fn fills up to len(buf) bytes for (row, col).
Table_Cell_Fn :: proc(user: rawptr, row: int, col: int, buf: []u8) -> string

// Table_Opts: row_height <= 0 defaults to 24 logical px;
// sort_col < 0 means unsorted.
Table_Opts :: struct {
	a11y_name: string,
	a11y_description: string,
	rich_cell:  Table_Rich_Cell_Fn, // UIM M1; nil keeps text cells
	row_height: i32,
	selection: Selection_Iface,
	sort_col:   int,
	sort_desc:  bool,
	disabled:   bool,
	hidden:     bool,
	name:       string,
	grow:       i32,
	align:      Align,
	// Selection-row style: same fields as List_Opts.style.
	style:         Style,
	sel_marker_w:  i32,
	// flat omits the outer table border and header vertical
	// dividers, paints a surface header with a hairline, row
	// hairlines, soft tinted tiles, and stacked progress cells.
	flat:          bool,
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
	// Body-cell click behind this frame (rich or text table):
	// row/col are -1 when no cell was clicked this frame.
	// cell_part says whether the press hit the cell body, a
	// Check cell's box, or its chevron; check_state is the
	// box state the callback reported at click time (valid
	// when cell_part == .Check). The caller owns the model:
	// toggle its check/expand state for (row, col) on the
	// frame this reports, exactly like selection adoption.
	cell_clicked_row: int,
	cell_clicked_col: int,
	cell_part:        Cell_Click_Part,
	check_state:      Check_State,
}

LT_DEFAULT_ROW_H :: ROW_H
LT_HEADER_H :: ROW_H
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
		return -1 // no selection (never clamps to row 0)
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
		   old[i].sortable != new[i].sortable || old[i].stretch != new[i].stretch ||
		   old[i].grow != new[i].grow {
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
	ctx.ui_dirty = true
	n := &ctx.nodes[idx]
	a11y_stage_override(ctx, idx, opts.a11y_name, opts.a11y_description, false)
	set_node_style(ctx, n, opts.style)
	rows := lt_clamp_rows(row_count)
	row_h := lt_norm_row_h(opts.row_height)
	if verr := lt_stage_common(ctx, n, opts.name, opts.disabled, opts.hidden, opts.grow, opts.align, rows, row_h, -1, 0); verr != nil {
		return {}, verr
	}
	if opts.sel_marker_w != n.c_img_w {
		n.prop_changed = true // kind-scoped: list/table marker width
	}
	n.s_img_w = opts.sel_marker_w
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
	n.s_get_rich = nil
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
	ctx.ui_dirty = true
	n := &ctx.nodes[idx]
	a11y_stage_override(ctx, idx, opts.a11y_name, opts.a11y_description, false)
	set_node_style(ctx, n, opts.style)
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
	if opts.sel_marker_w != n.c_img_w {
		n.prop_changed = true // kind-scoped: list/table marker width
	}
	n.s_img_w = opts.sel_marker_w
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
	res.cell_clicked_row = -1
	res.cell_clicked_col = -1
	if crow, ccol, cpart, cstate, cok := lt_cell_pending_get(n); cok && !n.staged_new && !opts.disabled && !opts.hidden {
		res.cell_clicked_row = crow
		res.cell_clicked_col = ccol
		res.cell_part = cpart
		res.check_state = cstate
	}
	n.s_active = eff
	if eff != n.c_active {
		n.prop_changed = true
	}
	n.s_user = user
	n.s_sel = opts.selection
	n.s_get_row = nil
	n.s_get_cell = get_cell
	n.s_get_rich = opts.rich_cell
	n.s_table_cols = columns
	n.s_gap_x = e_col
	n.s_value = e_desc
	n.s_bordered = opts.flat
	if user != n.c_user || get_cell != n.c_get_cell || opts.rich_cell != n.c_get_rich || n.c_get_row != nil ||
	   lt_cols_changed(n.c_table_cols, columns) || e_col != n.c_gap_x || e_desc != n.c_value ||
	   opts.flat != n.c_bordered {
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

