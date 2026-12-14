#+build !js
// Tree view tests (U11): keyboard Left/Right expand and
// parent motion, chevron/check mouse reports, a11y items.
// The test model flattens a small fixed tree the way an app
// would: visible rows only, generated per callback call.
package ui

import "core:testing"
import "onaz:gfx/canvas"

Tree_Model :: struct {
	labels:   [6]string,
	levels:   [6]i32,
	children: [6]bool,
	expanded: [6]bool,
	check_on: [6]bool,
}

tree_model_init :: proc(m: ^Tree_Model) {
	m.labels = {"Project", "src", "main.odin", "util.odin", "README.md", "Docs"}
	m.levels = {0, 1, 2, 2, 1, 0}
	m.children = {true, true, false, false, false, true}
	m.expanded = {true, false, false, false, false, false}
	m.check_on = {false, true, true, false, false, false}
}

// tree_visible_index maps a visible row to a model index by
// walking collapsed subtrees (level-based skip).
tree_visible_index :: proc(m: ^Tree_Model, row: int) -> int {
	visible: int = 0
	skip_below: i32 = -1
	for i in 0..<6 {
		if skip_below >= 0 && m.levels[i] > skip_below {
			continue
		}
		skip_below = -1
		if visible == row {
			return i
		}
		visible += 1
		if m.children[i] && !m.expanded[i] {
			skip_below = m.levels[i]
		}
	}
	return -1
}

tree_visible_count :: proc(m: ^Tree_Model) -> int {
	n := 0
	for tree_visible_index(m, n) >= 0 {
		n += 1
	}
	return n
}

tree_get :: proc(user: rawptr, row: int, buf: []u8) -> Tree_Row {
	_ = buf
	m := cast(^Tree_Model)user
	i := tree_visible_index(m, row)
	if i < 0 {
		return {}
	}
	check := Check_State.Unchecked
	if m.check_on[i] {
		check = .Checked
	}
	return Tree_Row{
		label = m.labels[i],
		level = m.levels[i],
		has_children = m.children[i],
		expanded = m.expanded[i],
		checkable = i == 1 || i == 2 || i == 3,
		check = check,
	}
}

tree_frame :: proc(t: ^testing.T, r: ^Rig, m: ^Tree_Model, selected: int) {
	testing.expect(t, frame_begin(&r.ctx, rig_canvas(r), 200, 200, 1000) == nil, "tree begin")
	_ = column(&r.ctx, "root", {pad = 8})
	res, _ := tree_view(&r.ctx, "tree", tree_visible_count(m), selected, rawptr(m), tree_get, {grow = 1})
	r.tree_res = res
	_ = end(&r.ctx)
	c, ferr := frame_end(&r.ctx)
	testing.expect(t, c && ferr == nil, "tree commits")
	_ = context_present_ack(&r.ctx, true)
}

tree_node :: proc(r: ^Rig) -> ^Node {
	return &r.ctx.nodes[find_id(&r.ctx, "tree")]
}

tree_focus :: proc(t: ^testing.T, r: ^Rig) {
	h, err := dispatch(&r.ctx, Event(Key{code = .Tab, down = true}))
	testing.expect(t, err == nil && h, "tab focuses tree")
}

tree_t_key :: proc(t: ^testing.T, r: ^Rig, code: Key_Code) -> bool {
	h, err := dispatch(&r.ctx, Event(Key{code = code, down = true}))
	testing.expect(t, err == nil, "tree key dispatch")
	return h
}

@(test)
test_tree_keyboard_navigation :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	m: Tree_Model
	tree_model_init(&m)
	// Visible: Project(0), src(1), Docs(2) — src collapsed.
	selected := 0
	tree_frame(t, r, &m, selected)
	testing.expect(t, tree_visible_count(&m) == 4, "initial visible count")
	tree_focus(t, r)
	testing.expect(t, tree_t_key(t, r, .Down), "down moves")
	tree_frame(t, r, &m, selected)
	testing.expect(t, r.tree_res.selected == 1 && r.tree_res.changed, "src selected")
	selected = r.tree_res.selected
	// Right on collapsed src requests expansion (no selection move).
	testing.expect(t, tree_t_key(t, r, .Right), "right expands")
	tree_frame(t, r, &m, selected)
	testing.expect(t, r.tree_res.toggle_row == 1 && r.tree_res.toggle_to, "expand requested for src")
	m.expanded[1] = true // caller adopts after commit
	tree_frame(t, r, &m, selected)
	testing.expect(t, tree_visible_count(&m) == 6, "children visible after expand")
	// Right on expanded src moves to its first child.
	testing.expect(t, tree_t_key(t, r, .Right), "right into child")
	tree_frame(t, r, &m, selected)
	testing.expect(t, r.tree_res.selected == 2, "first child selected")
	selected = r.tree_res.selected
	// Left on a leaf moves to the parent.
	testing.expect(t, tree_t_key(t, r, .Left), "left to parent")
	tree_frame(t, r, &m, selected)
	testing.expect(t, r.tree_res.selected == 1, "parent selected")
	// Left on expanded src collapses it.
	testing.expect(t, tree_t_key(t, r, .Left), "left collapses")
	tree_frame(t, r, &m, selected)
	testing.expect(t, r.tree_res.toggle_row == 1 && !r.tree_res.toggle_to, "collapse requested")
}

@(test)
test_tree_mouse_chevron_and_check :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	m: Tree_Model
	tree_model_init(&m)
	m.expanded[1] = true
	tree_frame(t, r, &m, 0)
	tree_focus(t, r)
	n := tree_node(r)
	buf: [256]u8
	// Row 1 is src (expanded, checkable): chevron collapses.
	row1 := tree_row_of(&r.ctx, n, 1, buf[:])
	rrect1 := lt_row_rect(&r.ctx, n, 1)
	chev := tree_chev_rect(&r.ctx, canvas.Rect{sat_add(rrect1.x, tree_indent_px(&r.ctx, n, row1)), rrect1.y, rrect1.w, rrect1.h}, row1)
	testing.expect(t, chev.w > 0, "chevron rect")
	cx, cy := center_of(chev)
	click(t, r, cx, cy)
	tree_frame(t, r, &m, 0)
	testing.expect(t, r.tree_res.toggle_row == 1 && !r.tree_res.toggle_to, "chevron click toggles")
	testing.expect(t, r.tree_res.selected == 1, "chevron click selects row")
	// Row 2 is main.odin (checkable, Checked): box click reports it.
	n = tree_node(r)
	row2 := tree_row_of(&r.ctx, n, 2, buf[:])
	rrect2 := lt_row_rect(&r.ctx, n, 2)
	box := tree_check_rect(&r.ctx, canvas.Rect{sat_add(rrect2.x, tree_indent_px(&r.ctx, n, row2)), rrect2.y, rrect2.w, rrect2.h}, row2)
	testing.expect(t, box.w > 0, "check rect")
	cx, cy = center_of(box)
	click(t, r, cx, cy)
	tree_frame(t, r, &m, 1)
	testing.expect(t, r.tree_res.check_row == 2 && r.tree_res.check_state == .Checked, "check click reported")
	testing.expect(t, r.tree_res.selected == 2, "check click selects row")
}

@(test)
test_tree_activation_and_home_end :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	m: Tree_Model
	tree_model_init(&m)
	tree_frame(t, r, &m, -1)
	tree_focus(t, r)
	testing.expect(t, tree_t_key(t, r, .End), "end selects last")
	tree_frame(t, r, &m, -1)
	testing.expect(t, r.tree_res.selected == 3, "last visible row")
	testing.expect(t, tree_t_key(t, r, .Enter), "enter activates")
	tree_frame(t, r, &m, 3)
	testing.expect(t, r.tree_res.activated && r.tree_res.activated_row == 3, "activation reported")
	testing.expect(t, tree_t_key(t, r, .Home), "home selects first")
	tree_frame(t, r, &m, 3)
	testing.expect(t, r.tree_res.selected == 0, "first row")
}

@(test)
test_tree_a11y_items :: proc(t: ^testing.T) {
	r := rig_make_a11y(t)
	defer rig_free(r)
	m: Tree_Model
	tree_model_init(&m)
	draw :: proc(r: ^Rig) {
		_ = column(&r.ctx, "root", {pad = 8})
		_, _ = tree_view(&r.ctx, "tree", tree_visible_count(&r.tree_m), 1, rawptr(&r.tree_m), tree_get, {grow = 1})
		_ = end(&r.ctx)
	}
	r.tree_m = m
	a11y_frame(t, r, draw)
	e := num_a11y_find(&r.ctx, "tree")
	testing.expect(t, e.role == .Tree, "tree role")
	testing.expect(t, e.value_num == 1, "selected row value")
	// Synthetic item for visible row 1 (src, selected, collapsed).
	found := false
	for i in 0..<r.ctx.a11y_n {
		en := r.ctx.a11y_nodes[i]
		if en.kind == .Tree_View && en.sub_index == 1 && en.role == .Tree_Item {
			found = true
			testing.expect(t, en.name == "src", "item name")
			testing.expect(t, .Selected in en.states, "item selected")
			testing.expect(t, .Expanded not_in en.states, "collapsed item not expanded")
			testing.expect(t, .Checked in en.states, "checkable item checked")
			testing.expect(t, .Expand in en.actions, "item expand action")
		}
	}
	testing.expect(t, found, "tree item emitted")
}

@(test)
test_tree_checks_enabled_every_row :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	m: Tree_Model
	tree_model_init(&m)
	// checks=true: even rows whose callback says checkable=false
	// (Project, README, Docs) show a box; README is Unchecked.
	frame :: proc(t: ^testing.T, r: ^Rig, m: ^Tree_Model) {
		testing.expect(t, frame_begin(&r.ctx, rig_canvas(r), 200, 200, 1000) == nil, "checks begin")
		_ = column(&r.ctx, "root", {pad = 8})
		res, _ := tree_view(&r.ctx, "tree", tree_visible_count(m), 0, rawptr(m), tree_get, {grow = 1, checks = true})
		r.tree_res = res
		_ = end(&r.ctx)
		c, ferr := frame_end(&r.ctx)
		testing.expect(t, c && ferr == nil, "checks commits")
		_ = context_present_ack(&r.ctx, true)
	}
	frame(t, r, &m)
	n := tree_node(r)
	testing.expect(t, n.c_indet, "checks flag committed")
	buf: [256]u8
	// Visible row 2 under the collapsed model is README.md.
	data := tree_row_of(&r.ctx, n, 2, buf[:])
	testing.expect(t, !data.checkable, "callback row itself not checkable")
	rrect := lt_row_rect(&r.ctx, n, 2)
	// Leaf boxes sit after the (empty) chevron slot, aligned with siblings'.
	data.checkable = true
	box := tree_check_rect(&r.ctx, canvas.Rect{rrect.x + tree_indent_px(&r.ctx, n, data), rrect.y, rrect.w, rrect.h}, data)
	testing.expect(t, box.x >= rrect.x + tree_indent_px(&r.ctx, n, data) + scale_px(&r.ctx, TREE_CHEV), "leaf box keeps the chevron slot")
	part, state := tree_part_at(&r.ctx, n, 2, box.x + box.w / 2, box.y + box.h / 2, buf[:])
	testing.expect(t, part == .Check && state == .Unchecked, "unchecked row box hit-tests as check")
}

@(test)
test_collapsing_header_toggle :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	expanded := true
	toggled := false
	frame :: proc(t: ^testing.T, r: ^Rig, exp: bool, out_exp: ^bool, out_tog: ^bool) {
		testing.expect(t, frame_begin(&r.ctx, rig_canvas(r), 200, 200, 1000) == nil, "hdr begin")
		_ = column(&r.ctx, "root", {pad = 8})
		e, tog, _ := collapsing_header(&r.ctx, "hdr", "Advanced", exp)
		out_exp^ = e
		out_tog^ = tog
		_ = label(&r.ctx, "body", "Body text")
		_ = end(&r.ctx)
		_ = end(&r.ctx)
		c, ferr := frame_end(&r.ctx)
		testing.expect(t, c && ferr == nil, "hdr commits")
		_ = context_present_ack(&r.ctx, true)
	}
	frame(t, r, expanded, &expanded, &toggled)
	testing.expect(t, expanded && !toggled, "starts expanded")
	body := &r.ctx.nodes[find_id(&r.ctx, "body")]
	testing.expect(t, rect_area(body.c_rect), "body laid out while expanded")
	hdr := &r.ctx.nodes[find_id(&r.ctx, "hdr")]
	cx, cy := center_of(collapsing_header_strip(&r.ctx, hdr))
	click(t, r, cx, cy)
	frame(t, r, expanded, &expanded, &toggled)
	testing.expect(t, toggled && !expanded, "header click collapses")
	body = &r.ctx.nodes[find_id(&r.ctx, "body")]
	testing.expect(t, !rect_area(body.c_rect), "body zero rect while collapsed")
	// Enter toggles back (header is focused from the click).
	h, kerr := dispatch(&r.ctx, Event(Key{code = .Enter, down = true}))
	testing.expect(t, kerr == nil && h, "enter toggles")
	frame(t, r, expanded, &expanded, &toggled)
	testing.expect(t, toggled && expanded, "enter expands again")
	testing.expect(t, rect_area(body.c_rect), "body back after expand")
	// Disabled header never toggles.
	df :: proc(t: ^testing.T, r: ^Rig) {
		testing.expect(t, frame_begin(&r.ctx, rig_canvas(r), 200, 200, 1000) == nil, "dis begin")
		_ = column(&r.ctx, "root", {pad = 8})
		e, tog, _ := collapsing_header(&r.ctx, "dhdr", "Off", true, {disabled = true})
		testing.expect(t, e && !tog, "disabled stays expanded")
		_ = end(&r.ctx)
		_ = end(&r.ctx)
		c, ferr := frame_end(&r.ctx)
		testing.expect(t, c && ferr == nil, "dis commits")
		_ = context_present_ack(&r.ctx, true)
	}
	df(t, r)
}

@(test)
test_collapsing_header_a11y_expanded :: proc(t: ^testing.T) {
	r := rig_make_a11y(t)
	defer rig_free(r)
	draw :: proc(r: ^Rig) {
		_ = column(&r.ctx, "root", {pad = 8})
		_, _, _ = collapsing_header(&r.ctx, "hdr", "Advanced", true)
		_ = label(&r.ctx, "body", "Body")
		_ = end(&r.ctx)
		_, _, _ = collapsing_header(&r.ctx, "hdr2", "More", false)
		_ = label(&r.ctx, "body2", "Hidden body")
		_ = end(&r.ctx)
		_ = end(&r.ctx)
	}
	a11y_frame(t, r, draw)
	e := num_a11y_find(&r.ctx, "hdr")
	testing.expect(t, e.role == .Button && e.name == "Advanced", "header button role and name")
	testing.expect(t, .Expanded in e.states, "expanded state set")
	testing.expect(t, .Press in e.actions && .Expand in e.actions, "press/expand actions")
	e2 := num_a11y_find(&r.ctx, "hdr2")
	testing.expect(t, .Expanded not_in e2.states, "collapsed state clear")
	testing.expect(t, a11y_invoke_id(t, &r.ctx, e2.id, .Press, 0), "a11y press toggles")
}
