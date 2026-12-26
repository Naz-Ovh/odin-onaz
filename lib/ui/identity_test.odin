#+build !js
// Identity tests: call-site keys, repeats, keyed reorder, explicit
// ids, error locations and the unchanged-frame cursor.
package ui

import "core:testing"

id_begin :: proc(t: ^testing.T, r: ^Rig) {
	testing.expect(t, frame_begin(&r.ctx, rig_canvas(r), 200, 200, 1000) == nil, "frame_begin")
}

id_commit :: proc(t: ^testing.T, r: ^Rig) {
	committed, err := frame_end(&r.ctx)
	testing.expect(t, committed && err == nil, "frame commits")
	if context_needs_ack(&r.ctx) {
		testing.expect(t, context_present_ack(&r.ctx, true) == nil, "ack")
	}
}

// id_children fills out with the committed children of parent.
id_children :: proc(r: ^Rig, parent: i32, out: []i32) -> int {
	n := 0
	for c := r.ctx.nodes[parent].c_first; c > 0; c = r.ctx.nodes[c].c_next {
		if n < len(out) {
			out[n] = c
		}
		n += 1
	}
	return n
}

id_text :: proc(r: ^Rig, idx: i32) -> string {
	n := &r.ctx.nodes[idx]
	return n.c_text
}

@(test)
test_identity_loop_without_key_is_positional :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	draw :: proc(t: ^testing.T, r: ^Rig, texts: []string) {
		id_begin(t, r)
		for s in texts {
			label_at(&r.ctx, s)
		}
		id_commit(t, r)
	}
	draw(t, r, {"a", "b", "c"})
	first: [3]i32
	testing.expect_value(t, id_children(r, 0, first[:]), 3)
	key := r.ctx.nodes[first[0]].key
	testing.expect(t, r.ctx.nodes[first[1]].key == key && r.ctx.nodes[first[2]].key == key, "one call site, one key")
	testing.expect(t, first[0] != first[1] && first[1] != first[2], "three nodes")
	for i in 0 ..< 3 {
		testing.expect_value(t, r.ctx.nodes[first[i]].c_id, "")
	}
	draw(t, r, {"a", "b", "c"})
	again: [3]i32
	testing.expect_value(t, id_children(r, 0, again[:]), 3)
	testing.expect(t, again == first, "same nodes")
	testing.expect(t, r.ctx.nodes[0].lookup_scan != LOOKUP_INDEXED, "unchanged frame used only the cursor")
	// Removing the middle item without key drops the last node:
	// state follows the position.
	draw(t, r, {"a", "c"})
	left: [3]i32
	testing.expect_value(t, id_children(r, 0, left[:]), 2)
	testing.expect(t, left[0] == first[0] && left[1] == first[1], "positional")
	testing.expect_value(t, id_text(r, left[1]), "c")
}

@(test)
test_identity_helper_called_twice :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	draw :: proc(t: ^testing.T, r: ^Rig) {
		item :: proc(r: ^Rig, text: string) {
			label_at(&r.ctx, text)
			_ = button_at(&r.ctx, text)
		}
		id_begin(t, r)
		column_at(&r.ctx)
		item(r, "one")
		item(r, "two")
		_ = end(&r.ctx)
		id_commit(t, r)
	}
	draw(t, r)
	col, a, b: [4]i32
	testing.expect_value(t, id_children(r, 0, col[:]), 1)
	testing.expect_value(t, id_children(r, col[0], a[:]), 4)
	testing.expect(t, r.ctx.nodes[a[0]].key == r.ctx.nodes[a[2]].key && a[0] != a[2], "repeat is a new node")
	testing.expect(t, r.ctx.nodes[a[0]].key != r.ctx.nodes[a[1]].key, "two call sites, two keys")
	draw(t, r)
	testing.expect_value(t, id_children(r, col[0], b[:]), 4)
	testing.expect(t, a == b, "stable")
}

@(test)
test_identity_remove_middle_keyed_row :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	draw :: proc(t: ^testing.T, r: ^Rig, keys: []int) {
		id_begin(t, r)
		for k in keys {
			row_at(&r.ctx, {key = k})
			label_at(&r.ctx, "x")
			_ = end(&r.ctx)
		}
		id_commit(t, r)
	}
	draw(t, r, {10, 20, 30})
	first, left: [3]i32
	testing.expect_value(t, id_children(r, 0, first[:]), 3)
	gen := r.ctx.nodes[first[2]].generation
	old := handle_of(&r.ctx, first[1])
	draw(t, r, {10, 30})
	testing.expect_value(t, id_children(r, 0, left[:]), 2)
	testing.expect(t, left[0] == first[0] && left[1] == first[2], "the keyed rows stay")
	testing.expect(t, r.ctx.nodes[left[1]].generation == gen, "same node")
	_, live := node_rect(&r.ctx, old)
	testing.expect(t, !live, "the removed row is gone")
}

ID_Form :: struct {
	order: [3]int,
}

id_form_draw :: proc(t: ^testing.T, r: ^Rig, f: ID_Form) {
	id_begin(t, r)
	for k in f.order {
		row_at(&r.ctx, {key = k, style = {height = 40, has_height = true}})
		_, ferr := text_field(&r.ctx, "field", "hello", {style = {width = 80, has_width = true}})
		testing.expect(t, ferr == nil, "field")
		testing.expect(t, scroll_area(&r.ctx, "view", {grow = 1}) == nil)
		column_at(&r.ctx)
		for _ in 0 ..< 6 {
			label_at(&r.ctx, "line")
		}
		_ = end(&r.ctx)
		_ = end(&r.ctx)
		_ = end(&r.ctx)
	}
	id_commit(t, r)
}

@(test)
test_identity_reorder_keeps_focus_text_and_scroll :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	id_form_draw(t, r, {{1, 2, 3}})
	rows, fields: [3]i32
	testing.expect_value(t, id_children(r, 0, rows[:]), 3)
	testing.expect_value(t, id_children(r, rows[1], fields[:]), 2)
	field, view := fields[0], fields[1]
	x, y := center_of(r.ctx.nodes[field].c_rect)
	click(t, r, x, y)
	testing.expect(t, r.ctx.focus_idx == field, "field focused")
	r.ctx.nodes[field].caret, r.ctx.nodes[field].anchor = 2, 2
	r.ctx.nodes[view].scroll_y = 7
	id_form_draw(t, r, {{3, 2, 1}})
	moved, kids: [3]i32
	testing.expect_value(t, id_children(r, 0, moved[:]), 3)
	testing.expect(t, moved[0] == rows[2] && moved[1] == rows[1] && moved[2] == rows[0], "rows moved with their keys")
	id_form_draw(t, r, {{2, 3, 1}})
	testing.expect_value(t, id_children(r, 0, moved[:]), 3)
	testing.expect(t, moved[0] == rows[1], "row 2 is first")
	testing.expect_value(t, id_children(r, moved[0], kids[:]), 2)
	testing.expect(t, kids[0] == field && kids[1] == view, "same children")
	testing.expect(t, r.ctx.focus_idx == field, "focus kept")
	testing.expect(t, r.ctx.nodes[field].caret == 2 && committed_text(&r.ctx, &r.ctx.nodes[field]) == "hello", "text state kept")
	testing.expect_value(t, r.ctx.nodes[view].scroll_y, 7)
}

@(test)
test_identity_explicit_id_twice :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	draw :: proc(t: ^testing.T, r: ^Rig) {
		id_begin(t, r)
		label_at(&r.ctx, "a", {id = "same"})
		label_at(&r.ctx, "b", {id = "same"})
		testing.expect(t, label(&r.ctx, "same", "c") == nil, "the string form numbers too")
		id_commit(t, r)
	}
	draw(t, r)
	a, b: [3]i32
	testing.expect_value(t, id_children(r, 0, a[:]), 3)
	for idx in a {
		testing.expect_value(t, r.ctx.nodes[idx].c_id, "same")
		testing.expect(t, r.ctx.nodes[idx].key == key_of_id("same"), "key is the id's hash")
	}
	draw(t, r)
	testing.expect_value(t, id_children(r, 0, b[:]), 3)
	testing.expect(t, a == b, "stable")
	testing.expect_value(t, id_text(r, b[2]), "c")
}

@(test)
test_identity_click_and_clean_strings :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	draw :: proc(t: ^testing.T, r: ^Rig) -> bool {
		id_begin(t, r)
		clicked := button_at(&r.ctx, "go")
		id_commit(t, r)
		return clicked
	}
	testing.expect(t, !draw(t, r), "no click yet")
	// Text once, plus the same text as the accessible name.
	testing.expect_value(t, r.ctx.commit_high, 4)
	kids: [1]i32
	testing.expect_value(t, id_children(r, 0, kids[:]), 1)
	x, y := center_of(r.ctx.nodes[kids[0]].c_rect)
	click(t, r, x, y)
	testing.expect(t, draw(t, r), "clicked")
	testing.expect(t, !draw(t, r), "once")
}

@(test)
test_identity_error_location_and_silence_after :: proc(t: ^testing.T) {
	r := rig_make(t, 3)
	defer rig_free(r)
	id_begin(t, r)
	column_at(&r.ctx)
	label_at(&r.ctx, "fits")
	line := i32(#line + 1)
	row_at(&r.ctx)
	high := r.ctx.stage_high
	label_at(&r.ctx, "ignored")
	testing.expect(t, !button_at(&r.ctx, "ignored"), "zero result")
	column_at(&r.ctx)
	testing.expect(t, label(&r.ctx, "id", "ignored") == Ui_Error.Out_Of_Nodes, "string forms stop too")
	testing.expect_value(t, r.ctx.stage_high, high)
	for _ in 0 ..< 4 {
		_ = end(&r.ctx)
	}
	committed, err := frame_end(&r.ctx)
	testing.expect(t, !committed && err == Ui_Error.Out_Of_Nodes, "first error returned")
	loc := context_error_location(&r.ctx)
	testing.expect_value(t, loc.line, line)
	testing.expect_value(t, loc.file_path, #file)
}

@(test)
test_identity_open_container_and_stray_end_location :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	id_begin(t, r)
	column_at(&r.ctx)
	line := i32(#line + 1)
	row_at(&r.ctx)
	committed, err := frame_end(&r.ctx)
	testing.expect(t, !committed && err == Ui_Error.Frame_Order, "open containers")
	testing.expect_value(t, context_error_location(&r.ctx).line, line)
	id_begin(t, r)
	testing.expect_value(t, context_error_location(&r.ctx).line, 0)
	line = i32(#line + 1)
	testing.expect(t, end(&r.ctx) == Ui_Error.Frame_Order, "stray end")
	_, serr := frame_end(&r.ctx)
	testing.expect(t, serr == Ui_Error.Frame_Order, "reported")
	testing.expect_value(t, context_error_location(&r.ctx).line, line)
}

@(test)
test_identity_open_container_beyond_kept_sites :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	id_begin(t, r)
	for _ in 0 ..< OPEN_SITES + 1 {
		column_at(&r.ctx)
	}
	_, err := frame_end(&r.ctx)
	testing.expect(t, err == Ui_Error.Frame_Order, "open containers")
	testing.expect_value(t, context_error_location(&r.ctx).line, 0)
}

@(test)
test_identity_out_of_strings_location :: proc(t: ^testing.T) {
	r := rig_make(t, 16, 4)
	defer rig_free(r)
	id_begin(t, r)
	line := i32(#line + 1)
	label_at(&r.ctx, "too long for four bytes")
	_, err := frame_end(&r.ctx)
	testing.expect(t, err == Ui_Error.Out_Of_Strings, "strings full")
	testing.expect_value(t, context_error_location(&r.ctx).line, line)
}
