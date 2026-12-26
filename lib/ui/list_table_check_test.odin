#+build !js
// Tri-state rich check cells: scrolled click reporting
// (row/col/part/state), chevron vs box hits, paint states
// and the a11y checkbox mapping. Shared rigs from ui_test.odin
// (lt_* helpers) and a11y_test.odin. Package-internal state
// is inspected where geometry is the contract.
package ui

import "core:testing"
import "onaz:gfx/canvas"

CK_App :: struct {
	tres:     Table_Result,
	rows:     int,
	sel:      int,
	states:   [200]Check_State,
	expanded: [200]bool,
	cols:     [3]Table_Column,
}

ck_reset :: proc(st: ^CK_App) {
	st^ = {}
	st.rows = 200
	st.sel = -1
	st.cols[0] = {"", 56, 48, .Left, false, false, 0}
	st.cols[1] = {"Name", 120, 48, .Left, true, false, 0}
	st.cols[2] = {"Size", 80, 48, .Right, false, false, 0}
	for i in 0..<200 {
		switch i % 3 {
		case 0: st.states[i] = .Checked
		case 1: st.states[i] = .Partial
		case 2: st.states[i] = .Unchecked
		}
		st.expanded[i] = i % 4 == 0
	}
}

ck_cell :: proc(user: rawptr, row: int, col: int, buf: []u8) -> Table_Cell {
	st := cast(^CK_App)user
	if st == nil || row < 0 || row >= st.rows || col < 0 || col >= 3 {
		return {}
	}
	switch col {
	case 0:
		chev: Chevron_State = .None
		if row % 4 == 0 {
			chev = .Down if st.expanded[row] else .Right
		}
		return {kind = .Check, check = st.states[row], chevron = chev}
	case 1:
		return {kind = .Text, text = lt_fmt(buf, "Row", row, "", 0, false)}
	case 2:
		return {kind = .Text, text = lt_fmt(buf, "S", row, "", 0, false)}
	}
	return {}
}

// ck_apply adopts a reported cell click like a real caller:
// toggle the check state (Partial -> Checked) or expansion.
ck_apply :: proc(st: ^CK_App) {
	r := st.tres
	if r.cell_part == .Check && r.cell_clicked_row >= 0 && r.cell_clicked_row < st.rows {
		switch st.states[r.cell_clicked_row] {
		case .Checked: st.states[r.cell_clicked_row] = .Unchecked
		case .Partial, .Unchecked: st.states[r.cell_clicked_row] = .Checked
		}
	}
	if r.cell_part == .Chevron && r.cell_clicked_row >= 0 && r.cell_clicked_row < st.rows {
		st.expanded[r.cell_clicked_row] = !st.expanded[r.cell_clicked_row]
	}
}

ck_frame :: proc(t: ^testing.T, r: ^Rig, st: ^CK_App) {
	testing.expect(t, frame_begin(&r.ctx, rig_canvas(r), 200, 200, 1000) == nil, "ck frame begin")
	column(&r.ctx, {id = "root", gap = 4, pad = 8})
	st.tres = table(&r.ctx, st.cols[:], st.rows, &st.sel, st, nil, {id = "ck-table", grow = 1, row_height = 32, rich_cell = ck_cell})
	end(&r.ctx)
	cm, fe := frame_end(&r.ctx)
	testing.expect(t, cm && fe == nil, "ck frame commits")
	if context_needs_ack(&r.ctx) {
		testing.expect(t, context_present_ack(&r.ctx, true) == nil, "ck ack")
	}
}

ck_box_centre :: proc(t: ^testing.T, r: ^Rig, st: ^CK_App, row: i32, chevron: bool) -> (i32, i32) {
	idx := lt_idx(t, r, "ck-table")
	n := &r.ctx.nodes[idx]
	cxx, cw, ok := lt_col_rect(&r.ctx, n, 0)
	testing.expect(t, ok && cw > 0, "check column rect")
	rrect := lt_row_rect(&r.ctx, n, row)
	cell := ck_cell(st, int(row), 0, {})
	chev, box, _ := lt_check_layout(&r.ctx, cell, {cxx, rrect.y, cw, rrect.h}, st.cols[0].align)
	rect := chev if chevron else box
	testing.expect(t, rect.w > 0 && rect.h > 0, "check part rect non-empty")
	return rect.x + rect.w / 2, rect.y + rect.h / 2
}

@(test)
test_check_cell_click_scrolled_middle :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	st: CK_App
	ck_reset(&st)
	ck_frame(t, r, &st)
	idx := lt_idx(t, r, "ck-table")
	// Scroll to the middle (row 100 at the top, 32px rows).
	r.ctx.nodes[idx].scroll_y = 100 * 32
	ck_frame(t, r, &st)
	testing.expect(t, st.tres.cell_clicked_row == -1 && st.tres.cell_part == .None, "no cell click on a plain frame")
	// Click the check BOX of visible data row 103 (Partial).
	bx, by := ck_box_centre(t, r, &st, 103, false)
	before := st.states[103]
	lt_down_up(t, r, bx, by)
	ck_frame(t, r, &st)
	testing.expect(t, st.tres.cell_clicked_row == 103, "scrolled check click reports data row 103")
	testing.expect(t, st.tres.cell_clicked_col == 0, "check click reports column 0")
	testing.expect(t, st.tres.cell_part == .Check, "click on the box reports .Check")
	testing.expect(t, st.tres.check_state == before, "reported state is the pre-toggle state")
	ck_apply(&st)
	testing.expect(t, st.states[103] == .Checked, "caller toggle Partial -> Checked applies")
	ck_frame(t, r, &st)
	testing.expect(t, st.tres.cell_clicked_row == -1, "cell click fires exactly once")
}

@(test)
test_check_chevron_and_plain_cell_clicks :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	st: CK_App
	ck_reset(&st)
	ck_frame(t, r, &st)
	idx := lt_idx(t, r, "ck-table")
	n := &r.ctx.nodes[idx]
	// Row 100 has a chevron (100 % 4 == 0): box click must not
	// be mistaken for the chevron beside it.
	r.ctx.nodes[idx].scroll_y = 100 * 32
	ck_frame(t, r, &st)
	bx, by := ck_box_centre(t, r, &st, 100, false)
	lt_down_up(t, r, bx, by)
	ck_frame(t, r, &st)
	testing.expect(t, st.tres.cell_clicked_row == 100 && st.tres.cell_part == .Check, "box beside chevron reports .Check for row 100")
	// Chevron click toggles expansion for that row only.
	cxx, cyy := ck_box_centre(t, r, &st, 100, true)
	lt_down_up(t, r, cxx, cyy)
	ck_frame(t, r, &st)
	testing.expect(t, st.tres.cell_clicked_row == 100 && st.tres.cell_part == .Chevron, "chevron click reports .Chevron for row 100")
	ck_apply(&st)
	testing.expect(t, !st.expanded[100], "chevron click collapses the row")
	// Plain text cells report .Cell with their column.
	rrect := lt_row_rect(&r.ctx, n, 101)
	nx, nw, _ := lt_col_rect(&r.ctx, n, 1)
	lt_down_up(t, r, nx + nw / 2, rrect.y + rrect.h / 2)
	ck_frame(t, r, &st)
	testing.expect(t, st.tres.cell_clicked_row == 101 && st.tres.cell_clicked_col == 1 && st.tres.cell_part == .Cell, "name cell click reports .Cell (101, 1)")
}

@(test)
test_check_cell_paint_states :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	st: CK_App
	ck_reset(&st)
	ck_frame(t, r, &st)
	idx := lt_idx(t, r, "ck-table")
	n := &r.ctx.nodes[idx]
	count_accent :: proc(r: ^Rig, rect: canvas.Rect) -> int {
		cnt := 0
		for y in rect.y..<rect.y + rect.h {
			for x in rect.x..<rect.x + rect.w {
				if px_at(r, x, y) == u32(r.theme.accent) { cnt += 1 }
			}
		}
		return cnt
	}
	for row: i32 = 0; row < 3; row += 1 {
		_, box_y := ck_box_centre(t, r, &st, row, false)
		cxx, cw, _ := lt_col_rect(&r.ctx, n, 0)
		rrect := lt_row_rect(&r.ctx, n, row)
		cell := ck_cell(&st, int(row), 0, {})
		_, box, _ := lt_check_layout(&r.ctx, cell, {cxx, rrect.y, cw, rrect.h}, st.cols[0].align)
		_ = box_y
		acc := count_accent(r, box)
		switch st.states[row] {
		case .Checked, .Partial:
			testing.expect(t, acc > 20, "checked/partial box paints accent fill")
		case .Unchecked:
			testing.expect(t, acc == 0, "unchecked box paints no accent")
		}
	}
}

@(test)
test_check_cell_a11y_states :: proc(t: ^testing.T) {
	r := rig_make_a11y(t)
	defer rig_free(r)
	draw :: proc(r: ^Rig) {
		column(&r.ctx, {id = "root", pad = 8})
		sel := -1
		_ = table(&r.ctx, ck_a11y_cols[:], 200, &sel, nil, nil, {id = "ck-table", grow = 1, row_height = 32, rich_cell = ck_cell_stateless})
		end(&r.ctx)
	}
	a11y_frame(t, r, draw)
	parent, ok := a11y_by_widget(&r.ctx, "ck-table")
	testing.expect(t, ok, "table entry present")
	cell_at :: proc(t: ^testing.T, r: ^Rig, parent: A11y_Id, row: i32) -> A11y_Node {
		// Row entries share sub_index space with the column
		// headers (both start at 0), so match the row by role.
		row_e: A11y_Node
		rok := false
		for e in a11y_snapshot(&r.ctx) {
			if e.parent == parent && e.sub_index == row && e.role == .Row {
				row_e = e
				rok = true
			}
		}
		testing.expect(t, rok, "row entry present")
		ce, cok := a11y_child_at(&r.ctx, row_e.id, 0)
		testing.expect(t, cok, "check cell entry present")
		return ce
	}
	c0 := cell_at(t, r, parent.id, 0)
	testing.expect(t, c0.role == .Checkbox, "checked cell exposes Checkbox role")
	testing.expect(t, .Checked in c0.states, "row 0 Checked state")
	testing.expect(t, .Expanded in c0.states, "row 0 expanded folder state")
	c1 := cell_at(t, r, parent.id, 1)
	testing.expect(t, c1.role == .Checkbox && .Mixed in c1.states && !(.Checked in c1.states), "row 1 Partial maps to Mixed")
	c2 := cell_at(t, r, parent.id, 2)
	testing.expect(t, c2.role == .Checkbox && !(.Checked in c2.states) && !(.Mixed in c2.states), "row 2 Unchecked has neither state")
}

ck_a11y_cols := [3]Table_Column{{"" , 56, 48, .Left, false, false, 0}, {"Name", 120, 48, .Left, true, false, 0}, {"Size", 80, 48, .Right, false, false, 0}}

// ck_cell_stateless is ck_cell without app state (a11y test):
// states cycle by row, folders every 4th row expanded.
ck_cell_stateless :: proc(user: rawptr, row: int, col: int, buf: []u8) -> Table_Cell {
	_ = user
	switch col {
	case 0:
		st: Check_State = .Unchecked
		switch row % 3 {
		case 0: st = .Checked
		case 1: st = .Partial
		}
		chev: Chevron_State = .None
		if row % 4 == 0 { chev = .Down }
		return {kind = .Check, check = st, chevron = chev}
	case 1:
		return {kind = .Text, text = lt_fmt(buf, "Row", row, "", 0, false)}
	case 2:
		return {kind = .Text, text = lt_fmt(buf, "S", row, "", 0, false)}
	}
	return {}
}
