#+build !js
// One test per fixed core fault: reset, context click, modifier
// spellings, table sort default, spacer axis, names without the
// override pool and the tree view wheel.
package ui

import "core:testing"

cf_frame :: proc(t: ^testing.T, r: ^Rig, draw: proc(ctx: ^Context)) {
	testing.expect(t, frame_begin(&r.ctx, rig_canvas(r), 200, 200, 1000) == nil, "begin")
	draw(&r.ctx)
	_, err := frame_end(&r.ctx)
	testing.expect(t, err == nil, "end")
	if context_needs_ack(&r.ctx) {
		testing.expect(t, context_present_ack(&r.ctx, true) == nil, "ack")
	}
}

@(test)
test_fix_context_reset_reusable :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	draw :: proc(ctx: ^Context) {
		button(ctx, "b")
	}
	cf_frame(t, r, draw)
	old := handle_of(&r.ctx, 1)
	context_reset(&r.ctx)
	cf_frame(t, r, draw)
	_, ok := node_rect(&r.ctx, old)
	testing.expect(t, !ok, "old handles are stale")
	testing.expect_value(t, len(r.ctx.tree_cbs), 8)
}

CF_Sel :: struct {
	bits:     Bitset_Sel,
	store:    [3]u8,
	sel:      int,
	table:    bool,
	sort_col: int,
}

cf_rows_frame :: proc(t: ^testing.T, r: ^Rig, s: ^CF_Sel) {
	@(static) columns := [1]Table_Column{{title = "c", width = 100, sortable = true}}
	testing.expect(t, frame_begin(&r.ctx, rig_canvas(r), 200, 200, 1000) == nil, "begin")
	if s.table {
		res := table(&r.ctx, columns[:], 20, &s.sel, nil, pt_cell, {grow = 1, selection = bitset_sel_iface(&s.bits)})
		s.sort_col = res.sort_col
	} else {
		list(&r.ctx, 20, &s.sel, nil, pt_row, {grow = 1, selection = bitset_sel_iface(&s.bits)})
	}
	_, err := frame_end(&r.ctx)
	testing.expect(t, err == nil, "end")
	if context_needs_ack(&r.ctx) {
		testing.expect(t, context_present_ack(&r.ctx, true) == nil, "ack")
	}
}

@(test)
test_fix_context_click_keeps_selection :: proc(t: ^testing.T) {
	for is_table in ([2]bool{false, true}) {
		r := rig_make(t)
		defer rig_free(r)
		s := CF_Sel{sel = -1, table = is_table}
		s.bits = {bits = s.store[:], rows = 20}
		cf_rows_frame(t, r, &s)
		head: i32 = LT_HEADER_H if is_table else 0
		press :: proc(t: ^testing.T, r: ^Rig, s: ^CF_Sel, y, button: i32, mods := Modifiers{}) {
			_, _ = dispatch(&r.ctx, Event(Pointer_Down{x = 20, y = y, button = button, mods = mods}))
			_, _ = dispatch(&r.ctx, Event(Pointer_Up{x = 20, y = y, button = button}))
			cf_rows_frame(t, r, s)
		}
		press(t, r, &s, head + ROW_H / 2, 1)
		press(t, r, &s, head + 2 * ROW_H + ROW_H / 2, 1, {.Shift})
		testing.expect_value(t, s.store[0], u8(0b111))
		press(t, r, &s, head + ROW_H + ROW_H / 2, POINTER_SECONDARY)
		testing.expect_value(t, s.store[0], u8(0b111))
		testing.expect_value(t, s.sel, 1)
		press(t, r, &s, head + 4 * ROW_H + ROW_H / 2, POINTER_SECONDARY)
		testing.expect_value(t, s.store[0], u8(0b10000))
	}
}

@(test)
test_fix_modifier_spellings_agree :: proc(t: ^testing.T) {
	for key in ([2]Key{{code = .A, down = true, ctrl = true}, {code = .A, down = true, mods = {.Ctrl}}}) {
		r := rig_make(t)
		defer rig_free(r)
		s := CF_Sel{sel = -1}
		s.bits = {bits = s.store[:], rows = 20}
		cf_rows_frame(t, r, &s)
		_, _ = dispatch(&r.ctx, Event(Pointer_Down{x = 20, y = 12, button = 1}))
		_, _ = dispatch(&r.ctx, Event(Pointer_Up{x = 20, y = 12, button = 1}))
		_, _ = dispatch(&r.ctx, Event(key))
		testing.expect_value(t, sel_count_rows(bitset_sel_iface(&s.bits), 20), 20)
	}
	r := rig_make(t)
	defer rig_free(r)
	cf_frame(t, r, proc(ctx: ^Context) {
		button(ctx, "a", {id = "a"})
		button(ctx, "b", {id = "b"})
		button(ctx, "c", {id = "c"})
	})
	_, _ = dispatch(&r.ctx, Event(Key{code = .Tab, down = true}))
	_, _ = dispatch(&r.ctx, Event(Key{code = .Tab, down = true, mods = {.Shift}}))
	testing.expect(t, focused_handle(&r.ctx) == handle_of_id(&r.ctx, "c"), "Shift+Tab goes back")
}

@(test)
test_fix_zero_table_opts_is_unsorted :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	s := CF_Sel{sel = -1, table = true}
	cf_rows_frame(t, r, &s)
	testing.expect_value(t, s.sort_col, -1)
}

@(test)
test_fix_spacer_takes_the_main_axis :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	cf_frame(t, r, proc(ctx: ^Context) {
		column(ctx, {pad = 0, gap = 0})
		row(ctx, {id = "row", pad = 0, gap = 0})
		spacer(ctx, {size = 100})
		label(ctx, "a", {id = "a"})
		end(ctx)
		column(ctx, {id = "col", pad = 0, align = .Start})
		spacer(ctx, {id = "tall", size = 50})
		end(ctx)
		end(ctx)
	})
	row_rect, _ := node_rect(&r.ctx, handle_of_id(&r.ctx, "row"))
	a, _ := node_rect(&r.ctx, handle_of_id(&r.ctx, "a"))
	col, _ := node_rect(&r.ctx, handle_of_id(&r.ctx, "col"))
	testing.expect(t, a.x == 100 && row_rect.h < 50, "a row spacer is only wide")
	i := find_id(&r.ctx, "tall")
	testing.expect(t, col.h == 50 && r.ctx.nodes[i].c_rect.w == 0, "a column spacer is only tall")
}

@(test)
test_fix_names_without_override_pool :: proc(t: ^testing.T) {
	r := rig_make_a11y(t)
	defer rig_free(r)
	r.ctx.a11y_overrides = nil
	a11y_frame(t, r, proc(r: ^Rig) {
		on: bool
		button(&r.ctx, "<", {id = "b", name = "Previous month"})
		icon_button(&r.ctx, .Folder, "Open", {id = "i", name = "Open folder"})
		checkbox(&r.ctx, "x", &on, {id = "c", name = "Notify me"})
		settings_row(&r.ctx, "Title", "Hint", {id = "s", name = "Account row"})
		end(&r.ctx)
		settings_row(&r.ctx, "Plain", "Hint", {id = "p"})
		end(&r.ctx)
	})
	found := 0
	for e in a11y_snapshot(&r.ctx) {
		want := ""
		switch e.widget_id {
		case "b":
			want = "Previous month"
		case "i":
			want = "Open folder"
		case "c":
			want = "Notify me"
		case "s":
			want = "Account row"
		case "p":
			want = "Plain"
		case:
			continue
		}
		testing.expect_value(t, e.name, want)
		found += 1
	}
	testing.expect_value(t, found, 5)
}

// cf_tree_frame builds a tree view of 100 rows and returns its offset.
cf_tree_frame :: proc(t: ^testing.T, r: ^Rig, now_ms: u64) -> i32 {
	@(thread_local) model: Tree_Model
	tree_model_init(&model)
	_ = context_tick(&r.ctx, now_ms)
	testing.expect(t, frame_begin(&r.ctx, rig_canvas(r), 200, 200, 1000) == nil, "begin")
	sel := -1
	tree_view(&r.ctx, 100, &sel, &model, pt_tree_row, {grow = 1})
	h := last_handle(&r.ctx)
	_, err := frame_end(&r.ctx)
	testing.expect(t, err == nil, "end")
	if context_needs_ack(&r.ctx) {
		testing.expect(t, context_present_ack(&r.ctx, true) == nil, "ack")
	}
	return r.ctx.nodes[h.index].scroll_y
}

// A wheel over a tree view scrolls it, eased or not.
@(test)
test_fix_tree_view_wheel :: proc(t: ^testing.T) {
	for animated in ([2]bool{false, true}) {
		r := rig_make(t)
		defer rig_free(r)
		if animated {
			rig_anim_enable(t, r, false)
		}
		_ = cf_tree_frame(t, r, 1000)
		_, _ = dispatch(&r.ctx, Event(Pointer_Wheel{x = 100, y = 100, dy = 90}))
		y := cf_tree_frame(t, r, 2000)
		testing.expectf(t, y == 90, "wheel moved to %d (animated %v)", y, animated)
	}
}
