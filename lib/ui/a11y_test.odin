#+build !js
// Accessibility snapshot tests (U10): roles/states/names for
// each widget kind, stable ids, the per-frame change list,
// action invocation through the real pending paths, explicit
// overrides, password masking, overflow, and the
// off-by-default zero-work contract. Shared rig from
// ui_test.odin; the a11y rig uses a tall canvas so confirm-
// focusable states are real for every widget in the page.
package ui

import "core:testing"
import "onaz:gfx/canvas"
import dl "onaz:gfx/display_list"
import theme "onaz:ui/theme"

// rig_make_a11y is rig_make with the accessibility pools
// bound and a 800x1200 surface (the specimen page is tall).
rig_make_a11y :: proc(t: ^testing.T, enabled := true, pool := 192) -> ^Rig {
	r := new(Rig)
	r.nodes = make([]Node, 256)
	r.sa = make([]u8, 32768)
	r.sb = make([]u8, 32768)
	r.dmg = make([]canvas.Rect, 16)
	r.pixels = make([]u32, 800 * 1200)
	r.a11y_nodes_o = make([]A11y_Node, pool)
	r.a11y_prev_o = make([]A11y_Node, pool)
	r.a11y_changes_o = make([]A11y_Change, pool)
	r.a11y_overrides_o = make([]A11y_Override, 32)
	r.tree_cbs = make([]Tree_Entry, 8)
	dl.init(&r.dl)
	r.fake.char_w = 6
	theme.init(&r.theme)
	r.theme.font_size = 13
	r.theme.pad = 8
	r.theme.gap = 8
	r.theme.radius = 6
	r.theme.focus_ring_w = 2
	r.theme.scrollbar_w = 12
	cfg := Config{
		nodes = r.nodes, strings_a = r.sa, strings_b = r.sb,
		damage = r.dmg, display_list = &r.dl, theme = &r.theme,
		text = Text_Iface{ctx = &r.fake, measure = fake_measure, draw = fake_draw, metrics = fake_metrics},
		a11y_enabled = enabled,
		a11y_nodes = r.a11y_nodes_o, a11y_prev = r.a11y_prev_o,
		a11y_changes = r.a11y_changes_o, a11y_overrides = r.a11y_overrides_o,
		tree_cbs = r.tree_cbs,
	}
	err := context_init(&r.ctx, cfg)
	testing.expect(t, err == nil, "a11y rig context_init")
	return r
}

// a11y_frame runs one committed frame on the tall surface.
a11y_frame :: proc(t: ^testing.T, r: ^Rig, draw: proc(r: ^Rig)) {
	err := frame_begin(&r.ctx, canvas.canvas_make(r.pixels, 800, 1200, 800), 800, 1200, 1000)
	testing.expect(t, err == nil, "a11y frame_begin")
	draw(r)
	committed, ferr := frame_end(&r.ctx)
	testing.expect(t, committed && ferr == nil, "a11y frame_end committed")
	if context_needs_ack(&r.ctx) {
		testing.expect(t, context_present_ack(&r.ctx, true) == nil, "a11y present_ack")
	}
}

// App-side specimen state lives on the Rig (tests run in
// parallel). Provisional build results land in the *_pending
// / *_new fields during build and are adopted by the tests
// after commit, exactly like a real host would.
a11y_img_buf: [4]u32 = {0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff}
a11y_tab_labels := [2]string{"One", "Two"}
a11y_menu_titles := [2]string{"File", "Edit"}
a11y_seg_labels := [2]string{"Low", "High"}
a11y_cols := [2]Table_Column{
	{title = "Name", width = 80, min_width = 48, sortable = true},
	{title = "Size", width = 80, min_width = 48, align = .Right, sortable = true},
}

a11y_text_of :: proc(r: ^Rig) -> string {
	return string(r.a11y_text_buf[:r.a11y_text_len])
}

a11y_set_text_of :: proc(r: ^Rig, s: string) {
	n := min(len(s), len(r.a11y_text_buf))
	copy(r.a11y_text_buf[:n], transmute([]u8)s)
	r.a11y_text_len = n
}

a11y_reset :: proc(r: ^Rig) {
	r.a11y_btn_clicked = false
	r.a11y_chk = false
	r.a11y_chk_pending = false
	r.a11y_slider = 5
	r.a11y_slider_new = 0
	r.a11y_tab = 0
	r.a11y_tab_new = 0
	r.a11y_sort = -1
	r.a11y_lab = "Hello"
	r.a11y_variant = false
	r.a11y_text_res = ""
	a11y_set_text_of(r, "start")
}


a11y_get_row :: proc(user: rawptr, row: int, buf: []u8) -> string {
	_ = user
	_ = row
	_ = buf
	return "row"
}

a11y_get_cell :: proc(user: rawptr, row: int, col: int, buf: []u8) -> string {
	_ = user
	_ = row
	_ = col
	_ = buf
	return "cell"
}

// draw_a11y_main builds one specimen of nearly every widget.
draw_a11y_main :: proc(r: ^Rig) {
	_ = column(&r.ctx, "root", {gap = 4, pad = 4})
	_ = label(&r.ctx, "lab", r.a11y_lab)
	clicked, _ := button(&r.ctx, "btn", "Go", {kind = .Primary})
	r.a11y_btn_clicked = clicked
	v, _ := checkbox(&r.ctx, "chk", "Check", r.a11y_chk)
	r.a11y_chk_pending = v
	_, _ = toggle(&r.ctx, "tgl", "On air", true)
	_, _ = radio(&r.ctx, "rad", "Choice", true)
	snew, _, _ := slider(&r.ctx, "sld", r.a11y_slider, {min_val = 0, max_val = 10, step = 0.5})
	r.a11y_slider_new = snew
	_ = progress(&r.ctx, "prg", 0.5)
	res, _ := text_field(&r.ctx, "fld", a11y_text_of(r), {name = "Title", placeholder = "Name here", required = true})
	r.a11y_text_res = res.value
	_, _ = icon_button(&r.ctx, "ico", canvas.Icon.Settings, "Settings")
	_ = image(&r.ctx, "img", Image_View{pixels = a11y_img_buf[:], width = 2, height = 2}, {alt = "Cat", width = 16, height = 16})
	if r.a11y_variant {
		_ = label(&r.ctx, "extra", "Extra")
	} else {
		_ = separator(&r.ctx, "sep")
	}
	tnew, _, _ := tabs(&r.ctx, "tabs", a11y_tab_labels[:], r.a11y_tab)
	r.a11y_tab_new = tnew
	_, _, _ = segmented(&r.ctx, "seg", a11y_seg_labels[:], 0)
	_, _, _ = menu_bar(&r.ctx, "mb", a11y_menu_titles[:])
	_, _ = list(&r.ctx, "lst", 5, 1, nil, a11y_get_row)
	t_res, _ := table(&r.ctx, "tbl", a11y_cols[:], 5, 0, nil, a11y_get_cell)
	r.a11y_sort = t_res.sort_col
	_, _, _ = stepper(&r.ctx, "stp", 4, {min_val = 0, max_val = 10, step = 2})
	_, _ = search_field(&r.ctx, "srch", "", {placeholder = "Search"})
	_, _, _ = text_area(&r.ctx, "ta", "line1", {placeholder = "Write"})
	_, _ = file_picker(&r.ctx, "fp", "")
	_ = spinner(&r.ctx, "spn", 0.25, {label = "Loading"})
	_ = canvas_view(&r.ctx, "cv", {name = "Board", width = 40, height = 24})
	_, _ = select_button(&r.ctx, "sel", "Folder A")
	_, _ = chip(&r.ctx, "chip", "Filter")
	_, _ = toggle_switch(&r.ctx, "tsw", "Switch me", false)
	_, _ = nav_row(&r.ctx, "nav", "Home", canvas.Icon.Settings, true)
	_, _, _ = split_pane(&r.ctx, "split", 0.5)
	_ = label(&r.ctx, "left", "Left pane")
	_ = label(&r.ctx, "right", "Right pane")
	_ = end(&r.ctx)
	_ = end(&r.ctx)
}

draw_a11y_small :: proc(r: ^Rig) {
	_ = column(&r.ctx, "root")
	_ = label(&r.ctx, "lab", "Hi")
	_, _ = button(&r.ctx, "btn", "Go")
	_ = end(&r.ctx)
}

draw_a11y_override_on :: proc(r: ^Rig) {
	_, _ = button(&r.ctx, "btn", "Go", {a11y_name = "Launch", a11y_description = "Starts the download"})
}

draw_a11y_override_off :: proc(r: ^Rig) {
	_, _ = button(&r.ctx, "btn", "Go")
}

draw_a11y_password :: proc(r: ^Rig) {
	_, _ = text_field(&r.ctx, "pw", "secret", {name = "Password", password = true, placeholder = "pw"})
}

// a11y_by_widget finds the real-node entry for a widget id.
a11y_by_widget :: proc(ctx: ^Context, id: string) -> (A11y_Node, bool) {
	for e in a11y_snapshot(ctx) {
		if e.sub_index < 0 && e.widget_id == id {
			return e, true
		}
	}
	return {}, false
}

// a11y_children_of collects synthetic child entries of parent.
a11y_child_at :: proc(ctx: ^Context, parent: A11y_Id, sub: i32) -> (A11y_Node, bool) {
	for e in a11y_snapshot(ctx) {
		if e.parent == parent && e.sub_index == sub {
			return e, true
		}
	}
	return {}, false
}

a11y_change_has :: proc(ctx: ^Context, kind: A11y_Change_Kind, id: A11y_Id) -> bool {
	for ch in a11y_change_list(ctx).entries {
		if ch.kind == kind && ch.id == id {
			return true
		}
	}
	return false
}

@(test)
test_a11y_off_by_default :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	testing.expect(t, size_of(Node) == 1088, "Node stays 1088 bytes")
	testing.expect(t, !a11y_enabled(&r.ctx), "disabled by default")
	rig_frame(t, r, draw_a11y_small)
	testing.expect(t, a11y_snapshot(&r.ctx) == nil, "no snapshot while off")
	testing.expect(t, len(a11y_change_list(&r.ctx).entries) == 0, "no changes while off")
	testing.expect_value(t, r.ctx.a11y_n, 0)

	// Pools bound but enabled=false: still zero work.
	r2 := rig_make_a11y(t, false)
	defer rig_free(r2)
	a11y_frame(t, r2, draw_a11y_small)
	testing.expect_value(t, r2.ctx.a11y_n, 0)
	testing.expect(t, a11y_snapshot(&r2.ctx) == nil, "enabled=false mints nothing")

	// Enabled without snapshot storage is a config error.
	bad := rig_make(t)
	defer rig_free(bad)
	cfg := Config{
		nodes = bad.nodes, strings_a = bad.sa, strings_b = bad.sb,
		damage = bad.dmg, theme = &bad.theme,
		text = Text_Iface{ctx = &bad.fake, measure = fake_measure, draw = fake_draw, metrics = fake_metrics},
		a11y_enabled = true,
	}
	ctx2: Context
	testing.expect(t, context_init(&ctx2, cfg) == Ui_Error.Bad_Config, "enabled needs pools")
}

@(test)
test_a11y_roles_states_names_values :: proc(t: ^testing.T) {
	r := rig_make_a11y(t)
	a11y_reset(r)
	defer rig_free(r)
	a11y_frame(t, r, draw_a11y_main)
	snap := a11y_snapshot(&r.ctx)
	testing.expect(t, len(snap) > 30, "snapshot covers the page")

	root, ok_root := a11y_by_widget(&r.ctx, "root")
	testing.expect(t, ok_root && root.role == .Group && root.parent != 0 || root.role == .Window, "container root present")
	win := snap[0]
	testing.expect_value(t, win.role, A11y_Role.Window)

	btn, _ := a11y_by_widget(&r.ctx, "btn")
	testing.expect_value(t, btn.role, A11y_Role.Button)
	testing.expect_value(t, btn.name, "Go")
	testing.expect(t, .Press in btn.actions && .Focus in btn.actions, "button pressable and focusable")
	testing.expect(t, .Focusable in btn.states, "button focusable state")
	testing.expect_value(t, btn.bounds, r.ctx.nodes[find_id(&r.ctx, "btn")].c_rect)

	lab, _ := a11y_by_widget(&r.ctx, "lab")
	testing.expect_value(t, lab.role, A11y_Role.Label)
	testing.expect_value(t, lab.name, "Hello")
	testing.expect_value(t, lab.value_text, "Hello")

	chk, _ := a11y_by_widget(&r.ctx, "chk")
	testing.expect_value(t, chk.role, A11y_Role.Checkbox)
	testing.expect(t, .Toggle in chk.actions && .Press in chk.actions, "checkbox toggles")
	testing.expect(t, .Checked not_in chk.states, "unchecked at false")

	tgl, _ := a11y_by_widget(&r.ctx, "tgl")
	testing.expect_value(t, tgl.role, A11y_Role.Switch)
	testing.expect(t, .Checked in tgl.states, "toggle on is checked")

	rad, _ := a11y_by_widget(&r.ctx, "rad")
	testing.expect_value(t, rad.role, A11y_Role.Radio)
	testing.expect(t, .Checked in rad.states && .Selected in rad.states, "radio checked+selected")

	sld, _ := a11y_by_widget(&r.ctx, "sld")
	testing.expect_value(t, sld.role, A11y_Role.Slider)
	testing.expect(t, sld.has_value_num && sld.value_num == 5 && sld.min_val == 0 && sld.max_val == 10 && sld.step_val == 0.5, "slider numeric value+range+step")
	testing.expect(t, .Set_Value in sld.actions, "slider settable")

	prg, _ := a11y_by_widget(&r.ctx, "prg")
	testing.expect_value(t, prg.role, A11y_Role.Progress_Bar)
	testing.expect(t, prg.has_value_num && prg.value_num == 0.5 && prg.max_val == 1 && !prg.indeterminate, "progress value")

	fld, _ := a11y_by_widget(&r.ctx, "fld")
	testing.expect_value(t, fld.role, A11y_Role.Text_Field)
	testing.expect_value(t, fld.name, "Title")
	testing.expect_value(t, fld.description, "Name here")
	testing.expect_value(t, fld.value_text, "start")
	testing.expect(t, .Required in fld.states, "required text field")
	testing.expect(t, .Read_Only not_in fld.states && .Invalid not_in fld.states, "plain field states")

	ico, _ := a11y_by_widget(&r.ctx, "ico")
	testing.expect_value(t, ico.role, A11y_Role.Button)
	testing.expect_value(t, ico.name, "Settings")

	img, _ := a11y_by_widget(&r.ctx, "img")
	testing.expect_value(t, img.role, A11y_Role.Image)
	testing.expect_value(t, img.name, "Cat")

	sep, _ := a11y_by_widget(&r.ctx, "sep")
	testing.expect_value(t, sep.role, A11y_Role.Separator)

	tabs_e, _ := a11y_by_widget(&r.ctx, "tabs")
	testing.expect_value(t, tabs_e.role, A11y_Role.Tab_List)
	testing.expect_value(t, tabs_e.child_count, i32(2))
	tab0, ok0 := a11y_child_at(&r.ctx, tabs_e.id, 0)
	tab1, _ := a11y_child_at(&r.ctx, tabs_e.id, 1)
	testing.expect(t, ok0 && tab0.role == .Tab && tab0.name == "One" && tab1.name == "Two", "synthetic tabs")
	testing.expect(t, .Selected in tab0.states && .Selected not_in tab1.states, "active tab selected")
	testing.expect(t, tab0.parent == tabs_e.id && tab1.parent == tabs_e.id, "tab parents")

	mb, _ := a11y_by_widget(&r.ctx, "mb")
	testing.expect_value(t, mb.role, A11y_Role.Menu)
	testing.expect_value(t, mb.child_count, i32(2))
	mi0, _ := a11y_child_at(&r.ctx, mb.id, 0)
	testing.expect_value(t, mi0.role, A11y_Role.Menu_Item)
	testing.expect_value(t, mi0.name, "File")
	testing.expect(t, .Expand in mi0.actions && .Expanded not_in mi0.states, "menu item collapsed+expandable")

	lst, _ := a11y_by_widget(&r.ctx, "lst")
	testing.expect_value(t, lst.role, A11y_Role.List)
	testing.expect(t, lst.has_value_num && lst.value_num == 1 && lst.max_val == 4, "list selection index")

	tbl, _ := a11y_by_widget(&r.ctx, "tbl")
	testing.expect_value(t, tbl.role, A11y_Role.Table)
	// 2 headers + one entry per visible row (UIF a11y rows).
	tbl_first, tbl_last := lt_visible_range(&r.ctx, &r.ctx.nodes[find_id(&r.ctx, "tbl")])
	testing.expect_value(t, tbl.child_count, i32(2 + (tbl_last - tbl_first)))
	h0, _ := a11y_child_at(&r.ctx, tbl.id, 0)
	h1, _ := a11y_child_at(&r.ctx, tbl.id, 1)
	testing.expect_value(t, h0.role, A11y_Role.Column_Header)
	testing.expect_value(t, h0.name, "Name")
	testing.expect_value(t, h1.name, "Size")
	testing.expect(t, h0.bounds.w > 0 && h1.bounds.x >= h0.bounds.x + h0.bounds.w, "header bounds tile")

	stp, _ := a11y_by_widget(&r.ctx, "stp")
	testing.expect_value(t, stp.role, A11y_Role.Spin_Button)
	testing.expect(t, stp.has_value_num && stp.value_num == 4 && stp.min_val == 0 && stp.max_val == 10 && stp.step_val == 2, "stepper numeric range")

	srch, _ := a11y_by_widget(&r.ctx, "srch")
	testing.expect_value(t, srch.role, A11y_Role.Text_Field)
	testing.expect_value(t, srch.name, "Search")

	ta, _ := a11y_by_widget(&r.ctx, "ta")
	testing.expect_value(t, ta.role, A11y_Role.Text_Area)
	testing.expect_value(t, ta.value_text, "line1")

	fp, _ := a11y_by_widget(&r.ctx, "fp")
	testing.expect_value(t, fp.role, A11y_Role.Button)
	testing.expect(t, .Press in fp.actions, "file picker pressable")
	testing.expect(t, len(fp.name) > 0, "file picker gets fallback name")

	spn, _ := a11y_by_widget(&r.ctx, "spn")
	testing.expect_value(t, spn.role, A11y_Role.Progress_Bar)
	testing.expect(t, .Indeterminate in spn.states, "spinner indeterminate")

	cv, _ := a11y_by_widget(&r.ctx, "cv")
	testing.expect_value(t, cv.name, "Board")

	sel, _ := a11y_by_widget(&r.ctx, "sel")
	testing.expect_value(t, sel.role, A11y_Role.Combo_Box)
	testing.expect_value(t, sel.value_text, "Folder A")

	seg, _ := a11y_by_widget(&r.ctx, "seg")
	testing.expect_value(t, seg.role, A11y_Role.Tab_List)
	testing.expect_value(t, seg.child_count, i32(2))

	nav, _ := a11y_by_widget(&r.ctx, "nav")
	testing.expect(t, .Selected in nav.states, "nav row selected")

	split_e, _ := a11y_by_widget(&r.ctx, "split")
	testing.expect(t, split_e.has_value_num && split_e.value_num > 0 && split_e.value_num < 1, "split ratio value")
}

@(test)
test_a11y_password_value_hidden :: proc(t: ^testing.T) {
	r := rig_make_a11y(t)
	defer rig_free(r)
	a11y_frame(t, r, draw_a11y_password)
	pw, _ := a11y_by_widget(&r.ctx, "pw")
	testing.expect_value(t, pw.role, A11y_Role.Text_Field)
	testing.expect_value(t, pw.name, "Password")
	testing.expect(t, !pw.has_value_text && len(pw.value_text) == 0, "password value never exposed")
}

@(test)
test_a11y_stable_ids_and_changes :: proc(t: ^testing.T) {
	r := rig_make_a11y(t)
	a11y_reset(r)
	defer rig_free(r)
	a11y_frame(t, r, draw_a11y_main)
	btn1, _ := a11y_by_widget(&r.ctx, "btn")
	sep1, _ := a11y_by_widget(&r.ctx, "sep")
	lab1, _ := a11y_by_widget(&r.ctx, "lab")
	changes1 := a11y_change_list(&r.ctx)
	testing.expect(t, len(changes1.entries) == len(a11y_snapshot(&r.ctx)), "first frame all added")
	testing.expect(t, a11y_change_has(&r.ctx, .Added, btn1.id), "button added first frame")

	a11y_frame(t, r, draw_a11y_main)
	btn2, _ := a11y_by_widget(&r.ctx, "btn")
	testing.expect_value(t, btn2.id, btn1.id)
	testing.expect(t, len(a11y_change_list(&r.ctx).entries) == 0, "idle frame has no changes")

	_, derr := dispatch(&r.ctx, Event(Key{code = .Tab, down = true}))
	testing.expect(t, derr == nil, "tab dispatch")
	a11y_frame(t, r, draw_a11y_main)
	ch3 := a11y_change_list(&r.ctx)
	testing.expect(t, ch3.focus_changed && ch3.focus == btn2.id && ch3.prev_focus == 0, "focus change reported")
	testing.expect(t, a11y_change_has(&r.ctx, .Changed, btn2.id), "focused button changed")

	r.a11y_lab = "Hello2"
	r.a11y_variant = true
	a11y_frame(t, r, draw_a11y_main)
	extra, ok_extra := a11y_by_widget(&r.ctx, "extra")
	testing.expect(t, ok_extra, "extra label present")
	testing.expect(t, a11y_change_has(&r.ctx, .Added, extra.id), "extra added")
	testing.expect(t, a11y_change_has(&r.ctx, .Changed, lab1.id), "renamed label changed")
	testing.expect(t, a11y_change_has(&r.ctx, .Removed, sep1.id), "separator removed")

	_, err := a11y_invoke(&r.ctx, sep1.id, .Press)
	testing.expect(t, err == Ui_Error.Bad_Handle, "stale id rejected")
}

@(test)
test_a11y_invoke_press_toggle_set_focus :: proc(t: ^testing.T) {
	r := rig_make_a11y(t)
	a11y_reset(r)
	defer rig_free(r)
	a11y_frame(t, r, draw_a11y_main)

	btn, _ := a11y_by_widget(&r.ctx, "btn")
	ok, err := a11y_invoke(&r.ctx, btn.id, .Press)
	testing.expect(t, ok && err == nil, "invoke press button")
	testing.expect(t, r.ctx.nodes[find_id(&r.ctx, "btn")].pending_act, "debug pending_act set by invoke")
	a11y_frame(t, r, draw_a11y_main)
	testing.expect(t, r.a11y_btn_clicked, "button clicked next build")
	a11y_frame(t, r, draw_a11y_main)
	testing.expect(t, !r.a11y_btn_clicked, "press consumed exactly once")

	chk, _ := a11y_by_widget(&r.ctx, "chk")
	ok2, _ := a11y_invoke(&r.ctx, chk.id, .Toggle)
	testing.expect(t, ok2, "invoke toggle checkbox")
	a11y_frame(t, r, draw_a11y_main)
	testing.expect(t, r.a11y_chk_pending, "checkbox provisional true")
	r.a11y_chk = r.a11y_chk_pending
	a11y_frame(t, r, draw_a11y_main)
	chk2, _ := a11y_by_widget(&r.ctx, "chk")
	testing.expect(t, .Checked in chk2.states, "checkbox checked state next frame")

	sld, _ := a11y_by_widget(&r.ctx, "sld")
	ok3, _ := a11y_invoke(&r.ctx, sld.id, .Set_Value, "", 7.5)
	testing.expect(t, ok3, "invoke slider set value")
	a11y_frame(t, r, draw_a11y_main)
	testing.expect(t, r.a11y_slider_new == 7.5, "slider adopted value provisional")
	r.a11y_slider = r.a11y_slider_new

	fld, _ := a11y_by_widget(&r.ctx, "fld")
	ok4, _ := a11y_invoke(&r.ctx, fld.id, .Set_Value, "hello a11y")
	testing.expect(t, ok4, "invoke text set value")
	a11y_frame(t, r, draw_a11y_main)
	testing.expect_value(t, r.a11y_text_res, "hello a11y")
	a11y_set_text_of(r, r.a11y_text_res)

	fld2, _ := a11y_by_widget(&r.ctx, "fld")
	ok5, _ := a11y_invoke(&r.ctx, fld2.id, .Focus)
	testing.expect(t, ok5, "invoke focus")
	testing.expect_value(t, focused_handle(&r.ctx), handle_of_id(&r.ctx, "fld"))

	tabs_e, _ := a11y_by_widget(&r.ctx, "tabs")
	tab1, _ := a11y_child_at(&r.ctx, tabs_e.id, 1)
	ok6, _ := a11y_invoke(&r.ctx, tab1.id, .Press)
	testing.expect(t, ok6, "invoke tab press")
	a11y_frame(t, r, draw_a11y_main)
	testing.expect_value(t, r.a11y_tab_new, 1)
	r.a11y_tab = r.a11y_tab_new

	mb, _ := a11y_by_widget(&r.ctx, "mb")
	ok7, _ := a11y_invoke(&r.ctx, mb.id, .Expand)
	testing.expect(t, ok7, "invoke menu expand")
	a11y_frame(t, r, draw_a11y_main)
	mb2, _ := a11y_by_widget(&r.ctx, "mb")
	mi0, _ := a11y_child_at(&r.ctx, mb2.id, 0)
	testing.expect(t, .Expanded in mb2.states && .Expanded in mi0.states, "menu expanded states")

	tbl, _ := a11y_by_widget(&r.ctx, "tbl")
	h1, _ := a11y_child_at(&r.ctx, tbl.id, 1)
	ok8, _ := a11y_invoke(&r.ctx, h1.id, .Press)
	testing.expect(t, ok8, "invoke header sort press")
	a11y_frame(t, r, draw_a11y_main)
	testing.expect_value(t, r.a11y_sort, 1)

	lab, _ := a11y_by_widget(&r.ctx, "lab")
	ok9, err9 := a11y_invoke(&r.ctx, lab.id, .Press)
	testing.expect(t, !ok9 && err9 == nil, "unavailable action is a clean false")
	ok10, _ := a11y_invoke(&r.ctx, lab.id, .Scroll_Into_View)
	testing.expect(t, ok10, "scroll into view offered on label")
}

@(test)
test_a11y_overrides :: proc(t: ^testing.T) {
	r := rig_make_a11y(t)
	defer rig_free(r)
	a11y_frame(t, r, draw_a11y_override_on)
	btn, _ := a11y_by_widget(&r.ctx, "btn")
	testing.expect_value(t, btn.name, "Launch")
	testing.expect_value(t, btn.description, "Starts the download")

	a11y_frame(t, r, draw_a11y_override_off)
	btn2, _ := a11y_by_widget(&r.ctx, "btn")
	testing.expect_value(t, btn2.name, "Go")
	testing.expect_value(t, btn2.description, "")
}

@(test)
test_a11y_overflow_flagged :: proc(t: ^testing.T) {
	r := rig_make_a11y(t, true, 2)
	defer rig_free(r)
	a11y_frame(t, r, draw_a11y_small)
	testing.expect_value(t, len(a11y_snapshot(&r.ctx)), 2)
	testing.expect(t, a11y_change_list(&r.ctx).overflow, "truncated snapshot flags overflow")
}

@(test)
test_a11y_rendering_unchanged :: proc(t: ^testing.T) {
	r1 := rig_make(t)
	defer rig_free(r1)
	rig_frame(t, r1, draw_a11y_small)
	r2 := rig_make_a11y(t)
	defer rig_free(r2)
	rig_frame(t, r2, draw_a11y_small)
	for i in 0..<(200 * 200) {
		if r1.pixels[i] != r2.pixels[i] {
			testing.expect(t, false, "a11y on/off pixels identical")
			break
		}
	}
}
