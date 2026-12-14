// Tree view (U11): virtualized rows from a flat visible-row
// model (the caller flattens its tree, keeping only expanded
// branches visible, exactly like list row_count). One
// retained node; only visible rows are queried during paint.
// The row callback rides a caller-owned side pool keyed by
// node index plus generation (Config.tree_cbs), so Node
// stays 1088 bytes. Storage is kind-scoped like list:
// rows=c_cols, row_h=c_min_first, sel=c_active, pending
// selection via pending_tab, pending part pack in edit_*
// (row+1/part|state<<2, like lt_cell_pending). The caller
// owns expansion and check state: chevron/check clicks and
// Left/Right keys report toggle_row/check_row for one
// committed frame; adopt them after frame_end.
package ui

import "onaz:gfx/canvas"

TREE_INDENT :: 18
TREE_CHEV :: 16
TREE_CHECK_BOX :: 16
TREE_GAP :: 4

// Tree_Row is one visible row's display data. label may
// alias the callback buffer; level is the indent depth.
Tree_Row :: struct {
	label:       string,
	level:       i32,
	has_children: bool,
	expanded:    bool,
	checkable:   bool,
	check:       Check_State,
}

Tree_Row_Fn :: proc(user: rawptr, row: int, buf: []u8) -> Tree_Row

// Tree_Entry is one side-pool callback slot (tree_view.odin).
Tree_Entry :: struct {
	used:       bool,
	index:      i32,
	generation: u32,
	get:        Tree_Row_Fn,
}

Tree_Opts :: struct {
	a11y_name: string,
	a11y_description: string,
	row_height: i32,
	checks:     bool, // show a tri-state box on every row
	disabled:   bool,
	hidden:     bool,
	name:       string,
	grow:       i32,
	align:      Align,
	style:      Style,
	sel_marker_w: i32,
}

Tree_Part :: enum {
	None,
	Row,
	Chevron,
	Check,
}

Tree_Result :: struct {
	selected:    int,
	changed:     bool,
	activated:   bool,
	activated_row: int,
	toggle_row:  int, // visible row whose expand state flips
	toggle_to:   bool, // expanded state after the flip
	check_row:   int, // visible row whose check box was clicked
	check_state: Check_State,
	button:      i32,
	clicks:      i32,
}

tree_stage_cb :: proc(ctx: ^Context, idx: i32, get: Tree_Row_Fn) {
	gen := ctx.nodes[idx].generation
	for i in 0..<len(ctx.tree_cbs) {
		e := &ctx.tree_cbs[i]
		if e.used && e.index == idx && e.generation == gen {
			e.get = get
			return
		}
	}
	for i in 0..<len(ctx.tree_cbs) {
		e := &ctx.tree_cbs[i]
		if !e.used {
			e.used = true
			e.index = idx
			e.generation = gen
			e.get = get
			return
		}
	}
}

tree_get_of :: proc(ctx: ^Context, idx: i32) -> (Tree_Row_Fn, bool) {
	if idx < 0 || int(idx) >= len(ctx.nodes) {
		return nil, false
	}
	gen := ctx.nodes[idx].generation
	for i in 0..<len(ctx.tree_cbs) {
		e := &ctx.tree_cbs[i]
		if e.used && e.index == idx && e.generation == gen && e.get != nil {
			return e.get, true
		}
	}
	return nil, false
}

tree_row_of :: proc(ctx: ^Context, n: ^Node, row: i32, buf: []u8) -> Tree_Row {
	get, ok := tree_get_of(ctx, lt_index_of(ctx, n))
	if !ok {
		return {}
	}
	return get(n.c_user, int(row), buf)
}

// tree_pending_set/get pack the pending part click (see the
// lt_cell_pending comment in list_table_check.odin).
// a11y_walk_tree_rows emits visible rows as Tree_Item
// entries (see a11y_walk_lt_rows for the list analogue).
a11y_walk_tree_rows :: proc(ctx: ^Context, idx: i32, parent: A11y_Id, parent_entry: int, hidden_eff: bool) {
	n := &ctx.nodes[idx]
	if n.c_cols <= 0 {
		return
	}
	first, last := lt_visible_range(ctx, n)
	buf: [256]u8
	for row in first..<last {
		data := tree_row_of(ctx, n, row, buf[:])
		data.checkable = data.checkable || n.c_indet
		re := A11y_Node{
			id = a11y_synthetic_id(parent, a11y_lt_row_sub(row)),
			parent = parent,
			kind = n.kind,
			sub_index = row,
			role = .Tree_Item,
			widget_id = n.c_id,
			name = a11y_lt_copy(ctx, data.label),
			value_num = f32(row),
			min_val = 0,
			max_val = f32(n.c_cols - 1),
			has_value_num = true,
			bounds = lt_row_rect(ctx, n, row),
		}
		if row == n.c_active {
			re.states += {.Selected}
		}
		if data.has_children && data.expanded {
			re.states += {.Expanded}
		}
		if data.checkable {
			switch data.check {
			case .Checked:
				re.states += {.Checked}
			case .Partial:
				re.states += {.Mixed}
			case .Unchecked:
			}
		}
		if n.c_disabled {
			re.states += {.Disabled}
		}
		if hidden_eff {
			re.states += {.Hidden}
		}
		if !hidden_eff && !n.c_disabled {
			re.actions += {.Press}
			if data.has_children {
				re.actions += {.Expand}
			}
			if data.checkable {
				re.actions += {.Toggle}
			}
		}
		_ = a11y_emit(ctx, re, parent_entry)
	}
}

tree_pending_set :: proc(n: ^Node, row: i32, part: Tree_Part, state: Check_State) {
	n.edit_start = int(row) + 1
	n.edit_len = int(part)
	n.edit_cap = int(state)
}

tree_pending_get :: proc(n: ^Node) -> (row: int, part: Tree_Part, state: Check_State, ok: bool) {
	if n.edit_start <= 0 {
		return -1, .None, .Unchecked, false
	}
	return n.edit_start - 1, Tree_Part(n.edit_len), Check_State(n.edit_cap), true
}

tree_indent_px :: proc(ctx: ^Context, n: ^Node, row: Tree_Row) -> i32 {
	return sat_i32(i64(max(0, row.level)) * i64(scale_px(ctx, TREE_INDENT)))
}

// tree_chev_rect is the expand chevron rect for a row rect.
tree_chev_rect :: proc(ctx: ^Context, row_rect: canvas.Rect, row: Tree_Row) -> canvas.Rect {
	if !row.has_children {
		return {}
	}
	sz := min(scale_px(ctx, TREE_CHEV), max(0, row_rect.h))
	x := sat_add(row_rect.x, 0)
	return {x, sat_add(row_rect.y, max(0, (row_rect.h-sz)/2)), sz, sz}
}

// tree_check_rect is the check box rect (after the chevron slot).
tree_check_rect :: proc(ctx: ^Context, row_rect: canvas.Rect, row: Tree_Row) -> canvas.Rect {
	if !row.checkable {
		return {}
	}
	sz := scale_px(ctx, TREE_CHECK_BOX)
	if max_sz := row_rect.h - scale_px(ctx, 4); sz > max_sz {
		sz = max(0, max_sz)
	}
	// Leaves keep the chevron slot too, so sibling boxes line up.
	x := sat_add(row_rect.x, sat_add(scale_px(ctx, TREE_CHEV), scale_px(ctx, TREE_GAP)))
	if sz <= 0 {
		return {}
	}
	return {x, sat_add(row_rect.y, max(0, (row_rect.h-sz)/2)), sz, sz}
}

// tree_text_x is where the label starts for a row.
tree_text_x :: proc(ctx: ^Context, row_rect: canvas.Rect, n: ^Node, row: Tree_Row) -> i32 {
	x := sat_add(row_rect.x, tree_indent_px(ctx, n, row))
	chev_w: i32 = 0
	if row.has_children {
		chev_w = sat_add(scale_px(ctx, TREE_CHEV), scale_px(ctx, TREE_GAP))
	}
	box_w: i32 = 0
	if row.checkable {
		box_w = sat_add(scale_px(ctx, TREE_CHECK_BOX), scale_px(ctx, TREE_GAP))
	}
	// No chevron slot still reserves its width so labels of
	// sibling leaves align under parents' labels.
	if !row.has_children {
		chev_w = sat_add(scale_px(ctx, TREE_CHEV), scale_px(ctx, TREE_GAP))
	}
	return sat_add(x, sat_add(chev_w, box_w))
}

// tree_row_rect commits to lt_row_rect geometry (shared).
tree_part_at :: proc(ctx: ^Context, n: ^Node, row: i32, x: i32, y: i32, buf: []u8) -> (Tree_Part, Check_State) {
	data := tree_row_of(ctx, n, row, buf)
	data.checkable = data.checkable || n.c_indet
	rrect := lt_row_rect(ctx, n, row)
	shifted := canvas.Rect{sat_add(rrect.x, tree_indent_px(ctx, n, data)), rrect.y, rrect.w, rrect.h}
	if data.has_children {
		if cr := tree_chev_rect(ctx, shifted, data); rect_contains(cr, x, y) {
			return .Chevron, data.check
		}
	}
	if data.checkable {
		if br := tree_check_rect(ctx, shifted, data); rect_contains(br, x, y) {
			return .Check, data.check
		}
	}
	return .Row, data.check
}

// tree_toggle_request records a chevron toggle for row.
tree_toggle_request :: proc(ctx: ^Context, n: ^Node, row: i32) {
	tree_pending_set(n, row, .Chevron, .Unchecked)
	add_damage(ctx, n.c_rect)
}

tree_parent_of :: proc(ctx: ^Context, n: ^Node, row: i32) -> i32 {
	if row <= 0 {
		return -1
	}
	buf: [256]u8
	cur := tree_row_of(ctx, n, row, buf[:])
	for r: i32 = row - 1; r >= 0; r -= 1 {
		data := tree_row_of(ctx, n, r, buf[:])
		if data.level < cur.level {
			return r
		}
	}
	return -1
}

// tree_key handles keyboard navigation for a focused tree.
tree_key :: proc(ctx: ^Context, n: ^Node, e: Key) -> bool {
	if !e.down || n.c_disabled || n.c_cols <= 0 {
		return false
	}
	buf: [256]u8
	cur := lt_cur_sel(n)
	#partial switch e.code {
	case .Down:
		if cur < 0 {
			lt_set_sel_committed(ctx, n, 0)
		} else {
			lt_set_sel_committed(ctx, n, cur + 1)
		}
		return true
	case .Up:
		if cur < 0 {
			lt_set_sel_committed(ctx, n, n.c_cols - 1)
		} else {
			lt_set_sel_committed(ctx, n, cur - 1)
		}
		return true
	case .Home:
		lt_set_sel_committed(ctx, n, 0)
		return true
	case .End:
		lt_set_sel_committed(ctx, n, n.c_cols - 1)
		return true
	case .Page_Down:
		lt_set_sel_committed(ctx, n, min(n.c_cols - 1, max(cur, 0) + lt_page_rows(ctx, n)))
		return true
	case .Page_Up:
		lt_set_sel_committed(ctx, n, max(0, (cur if cur >= 0 else 0) - lt_page_rows(ctx, n)))
		return true
	case .Right:
		if cur < 0 {
			return false
		}
		data := tree_row_of(ctx, n, cur, buf[:])
		if data.has_children && !data.expanded {
			tree_toggle_request(ctx, n, cur)
			return true
		}
		if data.has_children && data.expanded && cur + 1 < n.c_cols {
			lt_set_sel_committed(ctx, n, cur + 1)
			return true
		}
		return false
	case .Left:
		if cur < 0 {
			return false
		}
		data := tree_row_of(ctx, n, cur, buf[:])
		if data.has_children && data.expanded {
			tree_toggle_request(ctx, n, cur)
			return true
		}
		if parent := tree_parent_of(ctx, n, cur); parent >= 0 {
			lt_set_sel_committed(ctx, n, parent)
			return true
		}
		return false
	case .Enter, .Space:
		if cur < 0 {
			return false
		}
		set_pending_click(n, 0, 1)
		n.pending_act = true
		add_damage(ctx, n.c_rect)
		return true
	}
	return false
}

lt_page_rows :: proc(ctx: ^Context, n: ^Node) -> i32 {
	rh := lt_row_h_dev(ctx, n)
	body := lt_body_h(ctx, n)
	if rh <= 0 || body <= 0 {
		return 1
	}
	return max(1, body / rh)
}

// tree_pointer_down hit-tests rows via the shared geometry.
tree_pointer_down :: proc(ctx: ^Context, n: ^Node, x: i32, y: i32) -> bool {
	idx := lt_index_of(ctx, n)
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
		add_damage(ctx, n.c_rect)
		return true
	}
	row := tree_row_at(ctx, n, x, y)
	if row >= 0 {
		start_capture(ctx, idx, false)
		n.pressed = true
		set_pending_click(n, ctx.capture_button, ctx.capture_clicks)
		buf: [256]u8
		part, cstate := tree_part_at(ctx, n, row, x, y, buf[:])
		if part != .Row {
			tree_pending_set(n, row, part, cstate)
		}
		lt_set_sel_committed(ctx, n, row)
		return true
	}
	start_capture(ctx, idx, false)
	n.pressed = true
	add_damage(ctx, n.c_rect)
	return true
}

tree_row_at :: proc(ctx: ^Context, n: ^Node, x: i32, y: i32) -> i32 {
	if n.c_disabled || !n.c_visible || n.c_cols <= 0 {
		return -1
	}
	if !rect_contains(rect_inter(n.c_rect, n.c_clip), x, y) {
		return -1
	}
	if g, ok := lt_scrollbar_geom(ctx, lt_index_of(ctx, n)); ok && rect_contains(g.hit_lane, x, y) {
		return -1
	}
	rh := lt_row_h_dev(ctx, n)
	if rh <= 0 {
		return -1
	}
	top := lt_body_top(ctx, n)
	if y < top || y >= sat_add(top, lt_body_h(ctx, n)) {
		return -1
	}
	rel := i64(y) - i64(top) + i64(lt_eff_scroll(ctx, n))
	row := i32(rel / i64(rh))
	if row < 0 || row >= n.c_cols {
		return -1
	}
	return row
}

// tree_view stages the tree. selected is the visible-row
// index (-1 = none, like list); see the file header.
@(require_results)
tree_view :: proc(ctx: ^Context, id: string, row_count: int, selected: int, user: rawptr, get_row: Tree_Row_Fn, opts: Tree_Opts = {}) -> (Tree_Result, Error) {
	idx, rerr := resolve(ctx, id, .Tree_View)
	if rerr != nil {
		return {}, rerr
	}
	n := &ctx.nodes[idx]
	a11y_stage_override(ctx, idx, opts.a11y_name, opts.a11y_description, false)
	set_node_style(ctx, n, opts.style)
	tree_stage_cb(ctx, idx, get_row)
	rows := lt_clamp_rows(row_count)
	row_h := lt_norm_row_h(opts.row_height)
	if verr := lt_stage_common(ctx, n, opts.name, opts.disabled, opts.hidden, opts.grow, opts.align, rows, row_h, -1, 0); verr != nil {
		return {}, verr
	}
	if opts.sel_marker_w != n.c_img_w {
		n.prop_changed = true
	}
	n.s_img_w = opts.sel_marker_w
	if opts.checks != n.c_indet {
		n.prop_changed = true
	}
	n.s_indet = opts.checks
	passed := lt_clamp_sel(selected, rows)
	pending_wins := n.pending_tab_set && !n.staged_new && !opts.disabled && !opts.hidden
	eff := lt_eff_sel(n, passed, rows, pending_wins)
	res := Tree_Result{selected = int(eff), changed = pending_wins && rows > 0 && eff != passed,
		toggle_row = -1, check_row = -1, activated_row = -1}
	res.activated = n.pending_act && !opts.disabled && !opts.hidden && eff >= 0
	if res.activated {
		res.activated_row = int(eff)
	}
	if pending_wins || res.activated {
		res.button, res.clicks = pending_click(n)
	}
	if prow, ppart, pstate, pok := tree_pending_get(n); pok && !n.staged_new && !opts.disabled && !opts.hidden {
		switch ppart {
		case .Chevron:
			if prow >= 0 && prow < int(rows) {
				buf: [256]u8
				data := get_row(user, prow, buf[:]) if get_row != nil else Tree_Row{}
				res.toggle_row = prow
				res.toggle_to = !data.expanded
				res.button, res.clicks = pending_click(n)
			}
		case .Check:
			if prow >= 0 && prow < int(rows) {
				res.check_row = prow
				res.check_state = pstate
				res.button, res.clicks = pending_click(n)
			}
		case .None, .Row:
		}
	}
	n.s_active = eff
	if eff != n.c_active {
		n.prop_changed = true
	}
	n.s_user = user
	n.s_sel = {}
	n.s_get_row = nil
	n.s_get_cell = nil
	n.s_get_rich = nil
	n.s_table_cols = nil
	n.s_gap_x = -1
	n.s_value = false
	if user != n.c_user || n.c_get_row != nil || n.c_gap_x >= 0 {
		n.prop_changed = true
	}
	return res, nil
}
