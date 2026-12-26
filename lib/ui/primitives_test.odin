#+build !js
// One short test per onaz:ui primitive: signature, return value and value rule.
package ui

import "core:strings"
import "core:testing"

Pt :: struct {
	b:        bool,
	f:        f32,
	i:        int,
	choice:   int,
	menu:     Maybe(int),
	changed:  bool,
	leave:    bool, // leave a container open so frame_end rolls back
	text:     strings.Builder,
	store:    [8]u8,
	labels:   [3]string,
	num:      Number_Result,
	combo:    Combo_Result,
	list:     List_Result,
	table:    Table_Result,
	tree:     Tree_Result,
	pick:     File_Picker_Result,
	button:   i32,
	clicks:   i32,
	h:        Node_Handle,
}

pt_frame :: proc(t: ^testing.T, r: ^Rig, s: ^Pt, draw: proc(ctx: ^Context, s: ^Pt), loc := #caller_location) {
	testing.expect(t, frame_begin(&r.ctx, rig_canvas(r), 200, 200, 1000) == nil, "frame_begin", loc = loc)
	draw(&r.ctx, s)
	committed, err := frame_end(&r.ctx)
	testing.expect(t, committed && err == nil, "frame_end", loc = loc)
	if context_needs_ack(&r.ctx) {
		testing.expect(t, context_present_ack(&r.ctx, true) == nil, "ack", loc = loc)
	}
}

pt_rect :: proc(t: ^testing.T, r: ^Rig, id: string, loc := #caller_location) -> (x, y, w, h: i32) {
	i := find_id(&r.ctx, id)
	if !testing.expect(t, i >= 0, id, loc = loc) {
		return
	}
	c := r.ctx.nodes[i].c_rect
	return c.x, c.y, c.w, c.h
}

pt_click :: proc(t: ^testing.T, r: ^Rig, id: string, loc := #caller_location) {
	x, y, w, h := pt_rect(t, r, id, loc)
	click(t, r, x + w / 2, y + h / 2)
}

pt_key :: proc(r: ^Rig, code: Key_Code) {
	_, _ = dispatch(&r.ctx, Event(Key{code = code, down = true}))
}

pt_type :: proc(r: ^Rig, s: string) {
	_, _ = dispatch(&r.ctx, Event(Text_Input{bytes = transmute([]u8)s}))
}

pt_row :: proc(user: rawptr, row: int, buf: []u8) -> string {
	return "row"
}

pt_cell :: proc(user: rawptr, row: int, col: int, buf: []u8) -> string {
	return "cell"
}

pt_tree_row :: proc(user: rawptr, row: int, buf: []u8) -> Tree_Row {
	return Tree_Row{label = "node"}
}

@(test)
test_prim_containers :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	s: Pt
	ratio_frame :: proc(ctx: ^Context, s: ^Pt) {
		column(ctx, {id = "column"})
		row(ctx, {id = "row"}); label(ctx, "a", {id = "a"}); label(ctx, "b", {id = "b"}); end(ctx)
		container(ctx, {id = "container"}); end(ctx)
		card(ctx, {id = "card"}); end(ctx)
		grid(ctx, {cols = 2, id = "grid"}); end(ctx)
		center(ctx, {id = "center"}); end(ctx)
		stack(ctx, {id = "stack"}); end(ctx)
		button_group(ctx, {id = "button_group"}); end(ctx)
		scroll_area(ctx, {id = "scroll_area"}); end(ctx)
		group_box(ctx, "Title", {id = "group_box"}); end(ctx)
		settings_card(ctx, {id = "settings_card"})
		settings_row(ctx, "Title", "Hint", {id = "settings_row"}); end(ctx)
		end(ctx)
		end(ctx)
	}
	pt_frame(t, r, &s, ratio_frame)
	ids := [?]string{"column", "row", "container", "card", "grid", "center", "stack", "button_group", "scroll_area", "group_box", "settings_card", "settings_row"}
	for id in ids {
		testing.expect(t, find_id(&r.ctx, id) >= 0, id)
	}
	ax, ay, _, _ := pt_rect(t, r, "a")
	bx, by, _, _ := pt_rect(t, r, "b")
	testing.expect(t, ay == by && bx > ax, "row lays out horizontally")
}

@(test)
test_prim_split_pane :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	s := Pt{f = 0.5}
	draw :: proc(ctx: ^Context, s: ^Pt) {
		s.changed = split_pane(ctx, &s.f, {id = "s", grow = 1})
		label(ctx, "l")
		label(ctx, "r")
		end(ctx)
	}
	pt_frame(t, r, &s, draw)
	x, y, w, h := pt_rect(t, r, "s")
	i := find_id(&r.ctx, "s")
	d := split_divider_rect(&r.ctx, &r.ctx.nodes[i])
	testing.expect(t, w > 0 && h > 0 && x >= 0 && y >= 0)
	cx, cy := center_of(d)
	click(t, r, cx, cy)
	pt_key(r, .Right)
	pt_frame(t, r, &s, draw)
	testing.expect(t, s.changed && s.f > 0.5, "ratio written")
	pt_frame(t, r, &s, draw)
	testing.expect(t, !s.changed)
}

@(test)
test_prim_static_leaves :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	s: Pt
	draw :: proc(ctx: ^Context, s: ^Pt) {
		@(static, rodata) pixels := [4]u32{0, 0, 0, 0}
		column(ctx)
		label(ctx, "text", {id = "label"})
		separator(ctx, {id = "separator"})
		spacer(ctx, {id = "spacer", size = 4})
		spinner(ctx, 0.5, {id = "spinner"})
		progress(ctx, 0.5, {id = "progress"})
		image(ctx, Image_View{pixels = pixels[:], width = 2, height = 2, stride = 2}, {id = "image"})
		canvas_view(ctx, {id = "canvas_view"})
		s.h = last_handle(ctx)
		end(ctx)
	}
	pt_frame(t, r, &s, draw)
	ids := [?]string{"label", "separator", "spacer", "spinner", "progress", "image", "canvas_view"}
	for id in ids {
		testing.expect(t, find_id(&r.ctx, id) >= 0, id)
	}
	testing.expect(t, s.h == handle_of_id(&r.ctx, "canvas_view"), "last_handle and handle_of_id agree")
}

@(test)
test_prim_clickables :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	s: Pt
	draw :: proc(ctx: ^Context, s: ^Pt) {
		column(ctx)
		hit: [5]bool
		hit[0] = button(ctx, "b", {id = "button", icon = .Search})
		if hit[0] {
			s.button, s.clicks = last_click(ctx)
		}
		hit[1] = icon_button(ctx, .Search, "Save", {id = "icon_button"})
		hit[2] = select_button(ctx, "s", {id = "select_button"})
		hit[3] = chip(ctx, "c", {id = "chip"})
		hit[4] = nav_row(ctx, "n", nil, false, {id = "nav_row"})
		for h, i in hit {
			if h {
				s.i += 1 << uint(i)
			}
		}
		end(ctx)
	}
	pt_frame(t, r, &s, draw)
	ids := [?]string{"button", "icon_button", "select_button", "chip", "nav_row"}
	for id, i in ids {
		s.i = 0
		pt_click(t, r, id)
		pt_frame(t, r, &s, draw)
		testing.expect(t, s.i == 1 << uint(i), id)
		pt_frame(t, r, &s, draw)
		testing.expect(t, s.i == 1 << uint(i), "clicked once")
	}
	testing.expect(t, s.button == 1 && s.clicks == 1, "last_click")
}

pt_toggles :: proc(ctx: ^Context, s: ^Pt) {
	column(ctx)
	if checkbox(ctx, "c", &s.b, {id = "checkbox"}) {
		s.i += 1
	}
	if toggle(ctx, "t", &s.b, {id = "toggle"}) {
		s.i += 1
	}
	if toggle(ctx, "", &s.b, {id = "switch"}) {
		s.i += 1
	}
	if radio(ctx, "r", &s.choice, 2, {id = "radio"}) {
		s.i += 1
	}
	end(ctx)
}

@(test)
test_prim_toggles :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	s: Pt
	pt_frame(t, r, &s, pt_toggles)
	ids := [?]string{"checkbox", "toggle", "switch"}
	for id, i in ids {
		pt_click(t, r, id)
		pt_frame(t, r, &s, pt_toggles)
		testing.expect(t, s.i == i + 1 && s.b == (i % 2 == 0), id)
		testing.expect(t, r.ctx.nodes[find_id(&r.ctx, id)].c_value == s.b, "shown on the changed frame")
		pt_frame(t, r, &s, pt_toggles)
		testing.expect(t, s.i == i + 1, "changed once")
	}
	pt_click(t, r, "radio")
	pt_frame(t, r, &s, pt_toggles)
	testing.expect(t, s.choice == 2 && s.i == 4, "radio")
}

pt_retry :: proc(ctx: ^Context, s: ^Pt) {
	column(ctx)
	s.changed = toggle(ctx, "t", &s.b, {id = "toggle"})
	if stepper(ctx, &s.i, {id = "stepper"}) {
		s.choice += 1
	}
	if s.leave {
		row(ctx) // never closed: frame_end rolls back
	}
	end(ctx)
}

// A rolled-back frame keeps the input pending; the retry shows it exactly once.
@(test)
test_prim_retry_applies_once :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	s: Pt
	pt_frame(t, r, &s, pt_retry)
	pt_click(t, r, "toggle")
	x, y, w, h := pt_rect(t, r, "stepper")
	click(t, r, x + w - h / 2, y + h / 2)
	s.leave = true
	testing.expect(t, frame_begin(&r.ctx, rig_canvas(r), 200, 200, 1000) == nil)
	pt_retry(&r.ctx, &s)
	committed, err := frame_end(&r.ctx)
	testing.expect(t, !committed && err != nil, "rolled back")
	testing.expect(t, s.b && s.i == 1, "written during build")
	s.leave = false
	pt_frame(t, r, &s, pt_retry)
	testing.expect(t, s.changed && s.b && s.i == 1, "retry reports and does not apply twice")
	pt_frame(t, r, &s, pt_retry)
	testing.expect(t, !s.changed && s.b && s.i == 1, "consumed")
}

@(test)
test_prim_value_controls :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	s := Pt{f = 0, labels = {"one", "two", "three"}}
	draw :: proc(ctx: ^Context, s: ^Pt) {
		column(ctx)
		if slider(ctx, &s.f, 0, 10, {id = "slider", step = 1}) {
			s.i += 1
		}
		open := s.b
		if collapsing_header(ctx, "h", &open, {id = "header"}) {
			s.b = open
		}
		end(ctx)
		s.num = number_input(ctx, &s.f, {id = "number"})
		end(ctx)
	}
	pt_frame(t, r, &s, draw)
	pt_click(t, r, "header")
	pt_frame(t, r, &s, draw)
	testing.expect(t, s.b, "collapsing_header")
	x, y, w, h := pt_rect(t, r, "slider")
	click(t, r, x + w / 2, y + h / 2)
	pt_frame(t, r, &s, draw)
	before := s.f
	pt_key(r, .Right)
	pt_frame(t, r, &s, draw)
	testing.expect(t, s.f == before + 1, "slider")
	pt_click(t, r, "number")
	pt_frame(t, r, &s, draw)
	before = s.f
	pt_key(r, .Up)
	pt_frame(t, r, &s, draw)
	testing.expect(t, s.num.changed && s.num.valid && s.f == before + 1, "number_input")
}

@(test)
test_prim_strips :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	s := Pt{labels = {"one", "two", "three"}}
	draw :: proc(ctx: ^Context, s: ^Pt) {
		column(ctx)
		if tabs(ctx, s.labels[:], &s.i, {id = "tabs"}) {
			s.changed = true
		}
		if segmented(ctx, s.labels[:], &s.choice, {id = "segmented"}) {
			s.changed = true
		}
		if menu_bar(ctx, s.labels[:], &s.menu, {id = "menu"}) {
			s.b = s.menu == 0
		}
		end(ctx)
	}
	s.i = 0
	pt_frame(t, r, &s, draw)
	ids := [?]string{"tabs", "segmented"}
	for id in ids {
		s.changed = false
		x, y, _, h := pt_rect(t, r, id)
		click(t, r, x + 4, y + h / 2)
		pt_frame(t, r, &s, draw)
		testing.expect(t, !s.changed, "the active label is not a change")
		pt_key(r, .Right)
		pt_frame(t, r, &s, draw)
		testing.expect(t, s.changed, id)
	}
	testing.expect(t, s.i == 1 && s.choice == 1, "active written")
	x, y, _, h := pt_rect(t, r, "menu")
	testing.expect(t, s.menu == nil && !s.b, "zero value is closed")
	click(t, r, x + 4, y + h / 2)
	pt_frame(t, r, &s, draw)
	testing.expect(t, s.b, "menu_bar opens title 0")
}

pt_texts :: proc(ctx: ^Context, s: ^Pt) {
	column(ctx)
	if text_field(ctx, &s.text, {id = "field"}) {
		s.i += 1
	}
	end(ctx)
}

@(test)
test_prim_text_inputs :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	s: Pt
	s.text = strings.builder_from_bytes(s.store[:])
	pt_frame(t, r, &s, pt_texts)
	pt_click(t, r, "field")
	pt_type(r, "abcdefg\u00e9")
	pt_frame(t, r, &s, pt_texts)
	testing.expect(t, strings.to_string(s.text) == "abcdefg" && s.i == 1, "cut at a whole character")
	strings.builder_reset(&s.text)
	strings.write_string(&s.text, "app")
	pt_frame(t, r, &s, pt_texts)
	testing.expect(t, strings.to_string(s.text) == "app" && s.i == 1, "app may change the builder")

	area :: proc(ctx: ^Context, s: ^Pt) {
		s.changed = text_area(ctx, &s.text, {id = "area", rows = 2})
	}
	search :: proc(ctx: ^Context, s: ^Pt) {
		s.changed = search_field(ctx, &s.text, {id = "search"})
	}
	draws := [?]proc(ctx: ^Context, s: ^Pt){area, search}
	ids := [?]string{"area", "search"}
	for draw, i in draws {
		strings.builder_reset(&s.text)
		pt_frame(t, r, &s, draw)
		pt_click(t, r, ids[i])
		pt_type(r, "hi")
		pt_frame(t, r, &s, draw)
		testing.expect(t, s.changed && strings.to_string(s.text) == "hi", ids[i])
	}
}

@(test)
test_prim_combo_box :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	s: Pt
	s.text = strings.builder_from_bytes(s.store[:])
	draw :: proc(ctx: ^Context, s: ^Pt) {
		s.combo = combo_box(ctx, &s.text, 3, nil, pt_row, {id = "combo"})
	}
	pt_frame(t, r, &s, draw)
	pt_click(t, r, "combo")
	pt_type(r, "ro")
	pt_frame(t, r, &s, draw)
	testing.expect(t, s.combo.changed && s.combo.open && strings.to_string(s.text) == "ro", "typed")
	pt_key(r, .Enter)
	pt_frame(t, r, &s, draw)
	testing.expect(t, s.combo.accepted && s.combo.accepted_index == 0, "accepted")
}

@(test)
test_prim_rows :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	draws := [?]proc(ctx: ^Context, s: ^Pt){
		proc(ctx: ^Context, s: ^Pt) {
			s.list = list(ctx, 3, &s.i, nil, pt_row, {id = "rows", grow = 1})
			s.changed = s.list.changed
		},
		proc(ctx: ^Context, s: ^Pt) {
			@(static, rodata) cols := [1]Table_Column{{title = "c", width = 100}}
			s.table = table(ctx, cols[:], 3, &s.i, nil, pt_cell, {id = "rows", grow = 1})
			s.changed = s.table.changed
		},
		proc(ctx: ^Context, s: ^Pt) {
			s.tree = tree_view(ctx, 3, &s.i, nil, pt_tree_row, {id = "rows", grow = 1})
			s.changed = s.tree.changed
		},
	}
	for draw in draws {
		s: Pt
		s.i = -1
		pt_frame(t, r, &s, draw)
		pt_click(t, r, "rows")
		pt_key(r, .Home)
		pt_frame(t, r, &s, draw)
		testing.expect(t, s.i >= 0, "selected written")
		before := s.i
		pt_key(r, .Down)
		pt_frame(t, r, &s, draw)
		testing.expect(t, s.changed && s.i == before + 1, "changed")
		pt_frame(t, r, &s, draw)
		testing.expect(t, !s.changed)
	}
}

@(test)
test_prim_file_picker :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	s: Pt
	draw :: proc(ctx: ^Context, s: ^Pt) {
		s.pick = file_picker(ctx, "", {id = "pick"})
	}
	pt_frame(t, r, &s, draw)
	i := find_id(&r.ctx, "pick")
	cx, cy := center_of(fp_browse_rect(&r.ctx, &r.ctx.nodes[i]))
	click(t, r, cx, cy)
	pt_frame(t, r, &s, draw)
	testing.expect(t, s.pick.browse_clicked)
}

@(test)
test_prim_nil_value_is_bad_input :: proc(t: ^testing.T) {
	draws := [?]proc(ctx: ^Context){
		proc(ctx: ^Context) {checkbox(ctx, "x", nil)},
		proc(ctx: ^Context) {toggle(ctx, "x", nil)},
		proc(ctx: ^Context) {radio(ctx, "x", (^int)(nil), 1)},
		proc(ctx: ^Context) {slider(ctx, nil, 0, 1)},
		proc(ctx: ^Context) {stepper(ctx, nil)},
		proc(ctx: ^Context) {tabs(ctx, nil, nil)},
		proc(ctx: ^Context) {segmented(ctx, nil, nil)},
		proc(ctx: ^Context) {collapsing_header(ctx, "x", nil)},
		proc(ctx: ^Context) {menu_bar(ctx, nil, nil)},
		proc(ctx: ^Context) {text_field(ctx, nil)},
		proc(ctx: ^Context) {text_area(ctx, nil)},
		proc(ctx: ^Context) {search_field(ctx, nil)},
		proc(ctx: ^Context) {number_input(ctx, nil)},
		proc(ctx: ^Context) {combo_box(ctx, nil, 0, nil, pt_row)},
		proc(ctx: ^Context) {split_pane(ctx, nil)},
		proc(ctx: ^Context) {list(ctx, 0, nil, nil, pt_row)},
		proc(ctx: ^Context) {table(ctx, nil, 0, nil, nil, pt_cell)},
		proc(ctx: ^Context) {tree_view(ctx, 0, nil, nil, pt_tree_row)},
	}
	for draw, i in draws {
		r := rig_make(t)
		defer rig_free(r)
		testing.expect(t, frame_begin(&r.ctx, rig_canvas(r), 200, 200, 1000) == nil)
		draw(&r.ctx)
		testing.expectf(t, r.ctx.latched == Ui_Error.Bad_Input && r.ctx.latched_loc.line > 0, "case %d", i)
		_, err := frame_end(&r.ctx)
		testing.expect(t, err == Ui_Error.Bad_Input)
	}
}

@(test)
test_prim_node_size :: proc(t: ^testing.T) {
	testing.expect(t, size_of(Node) == 1088, "Node stays 1088 bytes")
}
