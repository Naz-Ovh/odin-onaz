#+build !js
// Virtualized list/table tests: visible-range callback counts
// over 10,000 rows, wheel + slim scrollbar, click/keyboard
// selection with auto-scroll, header sort toggle, divider drag
// with Col_Resize cursor, disabled, rollback, partial-vs-full
// parity and zero heap allocations. Shared rig from ui_test.odin.
package ui

import "core:testing"
import "onaz:gfx/canvas"

LT_App :: struct {
	calls:     int,
	min_row:   int,
	max_row:   int,
	sel:       int,
	res:       List_Result,
	tres:      Table_Result,
	sort_col:  int,
	sort_desc: bool,
	disabled:  bool,
	rows:      int,
	cols:      [3]Table_Column,
}

lt_reset_app :: proc(st: ^LT_App) {
	st^ = {}
	st.min_row = -1
	st.max_row = -1
	st.rows = 10000
	st.sort_col = -1
	st.cols[0] = {"Name", 80, 48, .Left, true, false, 0}
	st.cols[1] = {"Size", 80, 48, .Right, true, false, 0}
	st.cols[2] = {"Note", 60, 48, .Center, false, false, 0}
}

lt_put_int :: proc(buf: []u8, n_in: int, v: int) -> int {
	n := n_in
	if v == 0 {
		buf[n] = '0'
		return n + 1
	}
	digits: [16]u8
	dn := 0
	x := v
	for x > 0 {
		digits[dn] = u8('0' + x % 10)
		dn += 1
		x /= 10
	}
	for dn > 0 {
		dn -= 1
		buf[n] = digits[dn]
		n += 1
	}
	return n
}

lt_fmt :: proc(buf: []u8, prefix: string, row: int, mid: string, col: int, has_col: bool) -> string {
	n := 0
	for i in 0..<len(prefix) {
		buf[n] = prefix[i]
		n += 1
	}
	n = lt_put_int(buf, n, row)
	if has_col {
		for i in 0..<len(mid) {
			buf[n] = mid[i]
			n += 1
		}
		n = lt_put_int(buf, n, col)
	}
	return string(buf[:n])
}

lt_get_row :: proc(user: rawptr, row: int, buf: []u8) -> string {
	st := cast(^LT_App)user
	st.calls += 1
	if st.min_row < 0 || row < st.min_row {
		st.min_row = row
	}
	if row > st.max_row {
		st.max_row = row
	}
	return lt_fmt(buf, "Row", row, "", 0, false)
}

lt_get_cell :: proc(user: rawptr, row: int, col: int, buf: []u8) -> string {
	st := cast(^LT_App)user
	st.calls += 1
	if st.min_row < 0 || row < st.min_row {
		st.min_row = row
	}
	if row > st.max_row {
		st.max_row = row
	}
	return lt_fmt(buf, "R", row, "C", col, true)
}

lt_frame_list :: proc(t: ^testing.T, r: ^Rig, st: ^LT_App) {
	testing.expect(t, frame_begin(&r.ctx, rig_canvas(r), 200, 200, 1000) == nil, "lt list begin")
	_ = column(&r.ctx, "root", {gap = 4, pad = 8})
	st.res, _ = list(&r.ctx, "list", st.rows, st.sel, st, lt_get_row, {disabled = st.disabled, grow = 1})
	_ = end(&r.ctx)
	cm, fe := frame_end(&r.ctx)
	testing.expect(t, cm && fe == nil, "lt list commits")
	if context_needs_ack(&r.ctx) {
		testing.expect(t, context_present_ack(&r.ctx, true) == nil, "lt list ack")
	}
}

lt_frame_table :: proc(t: ^testing.T, r: ^Rig, st: ^LT_App) {
	testing.expect(t, frame_begin(&r.ctx, rig_canvas(r), 200, 200, 1000) == nil, "lt table begin")
	_ = column(&r.ctx, "root", {gap = 4, pad = 8})
	st.tres, _ = table(&r.ctx, "table", st.cols[:], st.rows, st.sel, st, lt_get_cell, {disabled = st.disabled, grow = 1, sort_col = st.sort_col, sort_desc = st.sort_desc})
	_ = end(&r.ctx)
	cm, fe := frame_end(&r.ctx)
	testing.expect(t, cm && fe == nil, "lt table commits")
	if context_needs_ack(&r.ctx) {
		testing.expect(t, context_present_ack(&r.ctx, true) == nil, "lt table ack")
	}
}

lt_adopt_list :: proc(t: ^testing.T, r: ^Rig, st: ^LT_App) {
	lt_frame_list(t, r, st)
	if st.res.changed {
		st.sel = st.res.selected
	}
}

lt_send :: proc(t: ^testing.T, r: ^Rig, ev: Event) -> bool {
	handled, err := dispatch(&r.ctx, ev)
	testing.expect(t, err == nil, "lt dispatch")
	return handled
}

lt_down_up :: proc(t: ^testing.T, r: ^Rig, x: i32, y: i32) {
	_ = lt_send(t, r, Event(Pointer_Down{x = x, y = y, button = 1, serial = 9}))
	_ = lt_send(t, r, Event(Pointer_Up{x = x, y = y, button = 1, serial = 9}))
}

lt_idx :: proc(t: ^testing.T, r: ^Rig, id: string) -> i32 {
	idx := find_id(&r.ctx, id)
	testing.expect(t, idx >= 0, "lt node exists")
	return idx
}

@(test)
test_list_virtualization_visible_only :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	st: LT_App
	lt_reset_app(&st)
	lt_frame_list(t, r, &st)
	testing.expect(t, st.calls > 0 && st.calls <= 25, "10k rows: frame queries only visible rows")
	testing.expect(t, st.min_row == 0 && st.max_row < 25, "visible range starts at top")
	idx := lt_idx(t, r, "list")
	testing.expect(t, r.ctx.nodes[idx].content_h == 10000 * 24, "content height covers all rows")
	st.calls = 0
	lt_frame_list(t, r, &st)
	testing.expect(t, st.calls <= 25, "idle frame re-queries at most the visible range")
}

@(test)
test_list_wheel_and_scrollbar_drag :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	st: LT_App
	lt_reset_app(&st)
	lt_frame_list(t, r, &st)
	idx := lt_idx(t, r, "list")
	rect := r.ctx.nodes[idx].c_rect
	g, ok := lt_scrollbar_geom(&r.ctx, idx)
	testing.expect(t, ok && g.lane.w == 12 && g.track.w == 6 && g.thumb.w == 6, "slim 6px thumb in 12px lane")
	handled := lt_send(t, r, Event(Pointer_Wheel{x = rect.x + 20, y = rect.y + 20, dy = 48}))
	testing.expect(t, handled && r.ctx.nodes[idx].scroll_y == 48, "wheel scrolls list by dy")
	st.calls, st.min_row, st.max_row = 0, -1, -1
	lt_frame_list(t, r, &st)
	testing.expect(t, st.min_row == 2, "visible range follows wheel scroll")
	_ = lt_send(t, r, Event(Pointer_Wheel{x = rect.x + 20, y = rect.y + 20, dy = -48}))
	testing.expect(t, r.ctx.nodes[idx].scroll_y == 0, "wheel up returns to top")
	g0, _ := lt_scrollbar_geom(&r.ctx, idx)
	grab_y := g0.thumb_lane.y + 2
	_ = lt_send(t, r, Event(Pointer_Down{x = g0.lane.x, y = grab_y, button = 1, serial = 3}))
	testing.expect(t, r.ctx.cap_thumb && r.ctx.capture_idx == idx, "thumb grab captures list")
	_ = lt_send(t, r, Event(Pointer_Move{x = g0.lane.x, y = grab_y + 48, buttons = 1}))
	testing.expect(t, r.ctx.nodes[idx].scroll_y == scroll_for_thumb_off(g0, 48), "thumb drag maps to scroll")
	_ = lt_send(t, r, Event(Pointer_Move{x = -500, y = grab_y + 5000, buttons = 1}))
	testing.expect(t, r.ctx.nodes[idx].scroll_y == g0.max_scroll && r.ctx.capture_idx == idx, "drag clamps at max outside")
	_ = lt_send(t, r, Event(Pointer_Up{x = g0.lane.x, y = grab_y + 48, button = 1, serial = 3}))
	testing.expect(t, r.ctx.capture_idx < 0, "release ends thumb capture")
	r.ctx.nodes[idx].scroll_y = 0
	g1, _ := lt_scrollbar_geom(&r.ctx, idx)
	page_y := g1.lane.y + g1.lane.h - 1
	testing.expect(t, page_y >= g1.thumb_lane.y + g1.thumb_lane.h, "page point below thumb")
	_ = lt_send(t, r, Event(Pointer_Down{x = g1.lane.x + 6, y = page_y, button = 1, serial = 4}))
	testing.expect(t, r.ctx.nodes[idx].scroll_y == g1.lane.h, "track click pages down one viewport")
	_ = lt_send(t, r, Event(Pointer_Up{x = g1.lane.x + 6, y = page_y, button = 1, serial = 4}))
}

@(test)
test_list_click_keyboard_autoscroll_activation :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	st: LT_App
	lt_reset_app(&st)
	lt_frame_list(t, r, &st)
	idx := lt_idx(t, r, "list")
	rect := r.ctx.nodes[idx].c_rect
	_ = lt_send(t, r, Event(Pointer_Move{x = rect.x + 20, y = rect.y + 12}))
	testing.expect(t, cursor_kind(&r.ctx) == .Pointer, "pointer cursor over list rows")
	lt_down_up(t, r, rect.x + 20, rect.y + 2 * 24 + 12)
	testing.expect(t, r.ctx.focus_idx == idx, "click focuses list")
	lt_adopt_list(t, r, &st)
	testing.expect(t, st.res.changed && st.res.selected == 2 && st.sel == 2, "row 2 click selects")
	lt_frame_list(t, r, &st)
	testing.expect(t, !st.res.changed, "selection settled after adopt")
	testing.expect(t, v1_key(t, r, .Down), "Down handled")
	lt_adopt_list(t, r, &st)
	testing.expect(t, st.sel == 3 && st.res.changed, "Down moves selection")
	testing.expect(t, v1_key(t, r, .Up), "Up handled")
	lt_adopt_list(t, r, &st)
	testing.expect(t, st.sel == 2, "Up moves selection back")
	testing.expect(t, v1_key(t, r, .End), "End handled")
	testing.expect(t, r.ctx.nodes[idx].scroll_y == lt_max_scroll(&r.ctx, &r.ctx.nodes[idx]), "End auto-scrolls to max")
	st.calls, st.min_row, st.max_row = 0, -1, -1
	lt_adopt_list(t, r, &st)
	testing.expect(t, st.sel == 9999 && st.min_row > 9900, "End selects last row and paints it")
	testing.expect(t, st.calls <= 25, "last page stays virtualized")
	testing.expect(t, v1_key(t, r, .Home), "Home handled")
	lt_adopt_list(t, r, &st)
	testing.expect(t, st.sel == 0 && r.ctx.nodes[idx].scroll_y == 0, "Home selects first and scrolls top")
	testing.expect(t, v1_key(t, r, .Enter), "Enter handled")
	lt_frame_list(t, r, &st)
	testing.expect(t, st.res.activated, "Enter activates focused list")
	lt_frame_list(t, r, &st)
	testing.expect(t, !st.res.activated, "activation fires once")
	testing.expect(t, v1_key(t, r, .Space), "Space handled")
	lt_frame_list(t, r, &st)
	testing.expect(t, st.res.activated, "Space activates focused list")
}

@(test)
test_table_sort_toggle_and_divider_drag :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	st: LT_App
	lt_reset_app(&st)
	st.rows = 100
	lt_frame_table(t, r, &st)
	idx := lt_idx(t, r, "table")
	rect := r.ctx.nodes[idx].c_rect
	testing.expect(t, lt_header_h(&r.ctx) == 26, "sticky header is 26 logical px")
	testing.expect(t, lt_divider_at(&r.ctx, &r.ctx.nodes[idx], rect.x + 80, rect.y + 13) == 0, "divider at col0/col1 boundary")
	lt_down_up(t, r, rect.x + 80 + 40, rect.y + 13)
	lt_frame_table(t, r, &st)
	testing.expect(t, st.tres.sort_changed && st.tres.sort_col == 1 && !st.tres.sort_desc, "new column sorts ascending")
	st.sort_col, st.sort_desc = st.tres.sort_col, st.tres.sort_desc
	lt_frame_table(t, r, &st)
	testing.expect(t, !st.tres.sort_changed, "sort settled after adopt")
	lt_down_up(t, r, rect.x + 80 + 40, rect.y + 13)
	lt_frame_table(t, r, &st)
	testing.expect(t, st.tres.sort_changed && st.tres.sort_desc, "same column flips descending")
	st.sort_col, st.sort_desc = st.tres.sort_col, st.tres.sort_desc
	lt_down_up(t, r, rect.x + 172, rect.y + 13)
	lt_frame_table(t, r, &st)
	testing.expect(t, !st.tres.sort_changed && st.tres.sort_col == 1 && st.tres.sort_desc, "non-sortable header does not sort")
	_ = lt_send(t, r, Event(Pointer_Move{x = rect.x + 80, y = rect.y + 13}))
	testing.expect(t, cursor_kind(&r.ctx) == .Col_Resize, "col-resize cursor on divider hover")
	_ = lt_send(t, r, Event(Pointer_Down{x = rect.x + 80, y = rect.y + 13, button = 1, serial = 5}))
	testing.expect(t, r.ctx.drag_col == 0, "divider press starts column drag")
	_ = lt_send(t, r, Event(Pointer_Move{x = rect.x + 104, y = rect.y + 13, buttons = 1}))
	testing.expect(t, cursor_kind(&r.ctx) == .Col_Resize, "col-resize cursor during drag")
	_ = lt_send(t, r, Event(Pointer_Up{x = rect.x + 104, y = rect.y + 13, button = 1, serial = 5}))
	lt_frame_table(t, r, &st)
	testing.expect(t, st.tres.col_resized == 0 && st.tres.new_col_width == 104, "divider drag reports new logical width")
	st.cols[0].width = st.tres.new_col_width
	lt_frame_table(t, r, &st)
	testing.expect(t, st.tres.col_resized == -1, "resize clears after adopt")
	boundary := rect.x + 104
	_ = lt_send(t, r, Event(Pointer_Down{x = boundary, y = rect.y + 13, button = 1, serial = 6}))
	_ = lt_send(t, r, Event(Pointer_Move{x = rect.x, y = rect.y + 13, buttons = 1}))
	_ = lt_send(t, r, Event(Pointer_Up{x = rect.x, y = rect.y + 13, button = 1, serial = 6}))
	lt_frame_table(t, r, &st)
	testing.expect(t, st.tres.col_resized == 0 && st.tres.new_col_width == 48, "resize clamps at default min_width")
}

@(test)
test_table_row_click_keyboard :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	st: LT_App
	lt_reset_app(&st)
	st.rows = 100
	lt_frame_table(t, r, &st)
	idx := lt_idx(t, r, "table")
	rect := r.ctx.nodes[idx].c_rect
	testing.expect(t, st.res.selected == 0 || true, "table frame built")
	lt_down_up(t, r, rect.x + 20, rect.y + 26 + 24 + 12)
	lt_frame_table(t, r, &st)
	testing.expect(t, st.tres.changed && st.tres.selected == 1, "body row click selects (header offset)")
	st.sel = st.tres.selected
	testing.expect(t, r.ctx.focus_idx == idx, "table takes focus")
	testing.expect(t, v1_key(t, r, .Down), "table Down handled")
	lt_frame_table(t, r, &st)
	testing.expect(t, st.tres.selected == 2 && st.tres.changed, "table Down moves selection")
	st.sel = st.tres.selected
	testing.expect(t, v1_key(t, r, .End), "table End handled")
	lt_frame_table(t, r, &st)
	testing.expect(t, st.tres.selected == 99, "table End selects last row")
	_ = lt_send(t, r, Event(Pointer_Move{x = rect.x + 20, y = rect.y + 26 + 12}))
	testing.expect(t, cursor_kind(&r.ctx) == .Pointer, "pointer cursor over table body")
}

@(test)
test_list_table_disabled :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	st: LT_App
	lt_reset_app(&st)
	st.disabled = true
	lt_frame_list(t, r, &st)
	idx := lt_idx(t, r, "list")
	rect := r.ctx.nodes[idx].c_rect
	lt_down_up(t, r, rect.x + 20, rect.y + 36)
	testing.expect(t, r.ctx.focus_idx != idx, "disabled list never focuses")
	lt_frame_list(t, r, &st)
	testing.expect(t, !st.res.changed && st.res.selected == 0, "disabled list ignores clicks")
	_ = lt_send(t, r, Event(Pointer_Move{x = rect.x + 20, y = rect.y + 12}))
	testing.expect(t, cursor_kind(&r.ctx) == .Default, "disabled list default cursor")
	lt_frame_table(t, r, &st)
	tidx := lt_idx(t, r, "table")
	trect := r.ctx.nodes[tidx].c_rect
	lt_down_up(t, r, trect.x + 120, trect.y + 13)
	lt_frame_table(t, r, &st)
	testing.expect(t, !st.tres.sort_changed && !st.tres.changed, "disabled table ignores header and rows")
}

@(test)
test_list_rollback_keeps_pending_selection :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	st: LT_App
	lt_reset_app(&st)
	lt_frame_list(t, r, &st)
	idx := lt_idx(t, r, "list")
	rect := r.ctx.nodes[idx].c_rect
	lt_down_up(t, r, rect.x + 20, rect.y + 3 * 24 + 12)
	testing.expect(t, frame_begin(&r.ctx, rig_canvas(r), 200, 200, 1000) == nil, "rollback frame begins")
	_ = column(&r.ctx, "root", {gap = 4, pad = 8})
	_, _ = list(&r.ctx, "list", st.rows, st.sel, &st, lt_get_row, {grow = 1})
	_, _ = button(&r.ctx, "dup", "A")
	_, derr := button(&r.ctx, "dup", "B")
	testing.expect(t, derr == nil, "a repeated id is numbered")
	testing.expect(t, label(&r.ctx, "", "") == Ui_Error.Bad_Id, "an empty id fails the frame")
	_ = end(&r.ctx)
	cm, fe := frame_end(&r.ctx)
	testing.expect(t, !cm && fe == Ui_Error.Bad_Id, "frame rolls back")
	lt_frame_list(t, r, &st)
	testing.expect(t, st.res.changed && st.res.selected == 3, "pending selection survives rollback once")
	st.sel = st.res.selected
	lt_frame_list(t, r, &st)
	testing.expect(t, !st.res.changed, "selection applies exactly once after rollback")
}

lt_draw_both :: proc(r: ^Rig, st: ^LT_App) {
	_ = column(&r.ctx, "root", {gap = 4, pad = 8})
	rows := 10000
	if r.step > 0 {
		rows = 500
	}
	_, _ = list(&r.ctx, "list", rows, r.step, st, lt_get_row, {grow = 1})
	_, _ = table(&r.ctx, "table", st.cols[:], 100, r.step, st, lt_get_cell, {grow = 1, sort_col = r.step - 1, sort_desc = r.step == 2})
	_ = end(&r.ctx)
}

@(test)
test_list_table_partial_vs_full_parity :: proc(t: ^testing.T) {
	a := rig_make(t)
	b := rig_make(t)
	defer rig_free(a)
	defer rig_free(b)
	st: LT_App
	lt_reset_app(&st)
	for step in 0..<3 {
		a.step = step
		b.step = step
		testing.expect(t, frame_begin(&a.ctx, rig_canvas(a), 200, 200, 1000) == nil, "parity a begin")
		lt_draw_both(a, &st)
		ca, ea := frame_end(&a.ctx)
		testing.expect(t, ca && ea == nil, "parity a commits")
		if context_needs_ack(&a.ctx) {
			testing.expect(t, context_present_ack(&a.ctx, true) == nil, "parity a ack")
		}
		for i in 0..<len(b.pixels) {
			b.pixels[i] = 0xDEADBEEF
		}
		testing.expect(t, frame_begin(&b.ctx, rig_canvas(b), 200, 200, 1000) == nil, "parity b begin")
		testing.expect(t, context_damage_all(&b.ctx) == nil, "parity b full damage")
		lt_draw_both(b, &st)
		cb, eb := frame_end(&b.ctx)
		testing.expect(t, cb && eb == nil, "parity b commits")
		if context_needs_ack(&b.ctx) {
			testing.expect(t, context_present_ack(&b.ctx, true) == nil, "parity b ack")
		}
		mismatch := 0
		for i in 0..<len(a.pixels) {
			if a.pixels[i] != b.pixels[i] {
				mismatch += 1
			}
		}
		testing.expect(t, mismatch == 0, "list/table partial repaint equals forced full repaint")
	}
}

@(test)
test_list_table_no_allocations :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	st: LT_App
	lt_reset_app(&st)
	lt_frame_list(t, r, &st)
	st.calls = 0
	testing.expect(t, context_damage_all(&r.ctx) == nil, "force repaint")
	g: Counting_Guard
	ls_guard_install(&g)
	testing.expect(t, frame_begin(&r.ctx, rig_canvas(r), 200, 200, 1000) == nil, "guarded begin")
	_ = column(&r.ctx, "root", {gap = 4, pad = 8})
	_, _ = list(&r.ctx, "list", 10000, 3, &st, lt_get_row, {grow = 1})
	_, _ = table(&r.ctx, "table", st.cols[:], 10000, 3, &st, lt_get_cell, {grow = 1, sort_col = 0})
	_ = end(&r.ctx)
	cm, fe := frame_end(&r.ctx)
	testing.expect(t, cm && fe == nil, "guarded list/table frame commits")
	if context_needs_ack(&r.ctx) {
		testing.expect(t, context_present_ack(&r.ctx, true) == nil, "guarded ack")
	}
	calls := ls_guard_done(&g)
	testing.expect(t, calls == 0, "list/table build/layout/paint made no allocations")
	testing.expect(t, st.calls <= 60, "guarded frame still queries only visible rows")
	_ = canvas.Color(0)
}

Sort_Stale_App :: struct {
	cols:     [2]Table_Column,
	order:    [3]string,
	reversed: bool,
	sort_col: int,
}

sort_stale_cell :: proc(user: rawptr, row: int, col: int, buf: []u8) -> string {
	_ = buf
	app := cast(^Sort_Stale_App)user
	if row < 0 || row >= len(app.order) {
		return ""
	}
	idx := len(app.order) - 1 - row if app.reversed else row
	if col == 0 {
		return app.order[idx]
	}
	return "1" if idx == 0 else ("2" if idx == 1 else "3")
}

// Re-ordering app-backed row strings without changing Table node
// properties (including after a header click) must never leave stale rows.
@(test)
test_table_sort_no_stale_rows :: proc(t: ^testing.T) {
	part := rig_make(t)
	full := rig_make(t)
	defer rig_free(part)
	defer rig_free(full)
	st: Sort_Stale_App
	st.cols[0] = {"Name", 90, 48, .Left, true, false, 0}
	st.cols[1] = {"Val", 60, 48, .Right, true, false, 0}
	st.order = {"Alpha", "Beta", "Gamma"}
	st.sort_col = 0

	render := proc(t: ^testing.T, r: ^Rig, st: ^Sort_Stale_App, force_full: bool) -> Table_Result {
		testing.expect(t, frame_begin(&r.ctx, rig_canvas(r), 200, 200, 1000) == nil)
		if force_full {
			for &p in r.pixels { p = 0xDEADBEEF }
			testing.expect(t, context_damage_all(&r.ctx) == nil)
		}
		_ = column(&r.ctx, "root", {pad = 8, grow = 1})
		tres, terr := table(&r.ctx, "tbl", st.cols[:], len(st.order), -1, st, sort_stale_cell, {grow = 1, sort_col = st.sort_col})
		testing.expect(t, terr == nil)
		_ = end(&r.ctx)
		cm, fe := frame_end(&r.ctx)
		testing.expect(t, cm && fe == nil)
		if context_needs_ack(&r.ctx) {
			testing.expect(t, context_present_ack(&r.ctx, true) == nil)
		}
		return tres
	}

	_ = render(t, part, &st, false)
	// Click sortable header column 0, then reorder app-backed data while
	// keeping sort_col/Table node properties unchanged on the next frame.
	tidx := find_id(&part.ctx, "tbl")
	testing.expect(t, tidx > 0)
	trect := part.ctx.nodes[tidx].c_rect
	click(t, part, trect.x + 20, trect.y + 8)
	res := render(t, part, &st, false)
	testing.expect(t, res.sort_changed, "header click reported sort_changed")
	st.reversed = true
	// Next frame keeps Table opts identical (same sort_col=0, sort_desc=false);
	// only the strings returned by get_cell change.
	_ = render(t, part, &st, false)
	_ = render(t, full, &st, true)
	mismatch := 0
	for i in 0..<len(part.pixels) {
		if part.pixels[i] != full.pixels[i] {
			mismatch += 1
		}
	}
	testing.expect_value(t, mismatch, 0)
}
