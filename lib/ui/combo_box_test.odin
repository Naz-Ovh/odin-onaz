#+build !js
// Combo box tests (U11): filtering, keyboard navigation,
// Enter/Escape acceptance, chevron and row mouse input.
package ui

import "core:strings"
import "core:testing"

combo_items := [4]string{"Apple", "Apricot", "Banana", "Grape"}

combo_item :: proc(user: rawptr, row: int, buf: []u8) -> string {
	items := cast(^[4]string)user
	_ = buf
	return items[row]
}

combo_frame :: proc(t: ^testing.T, r: ^Rig, value: string) {
	testing.expect(t, frame_begin(&r.ctx, rig_canvas(r), 200, 200, 1000) == nil, "combo begin")
	column(&r.ctx, {id = "root", pad = 8})
	r.combo_res = combo_box(&r.ctx, rig_text(r, value), 4, rawptr(&combo_items), combo_item, {id = "c", grow = 1})
	end(&r.ctx)
	c, ferr := frame_end(&r.ctx)
	testing.expect(t, c && ferr == nil, "combo commits")
	_ = context_present_ack(&r.ctx, true)
}

combo_node :: proc(r: ^Rig) -> ^Node {
	return &r.ctx.nodes[find_id(&r.ctx, "c")]
}

combo_focus :: proc(t: ^testing.T, r: ^Rig) {
	h, err := dispatch(&r.ctx, Event(Key{code = .Tab, down = true}))
	testing.expect(t, err == nil && h, "tab focuses combo")
}

combo_t_key :: proc(t: ^testing.T, r: ^Rig, code: Key_Code) -> bool {
	h, err := dispatch(&r.ctx, Event(Key{code = code, down = true}))
	testing.expect(t, err == nil, "combo key dispatch")
	return h
}

@(test)
test_combo_filter_and_typing_opens :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	query_idx: [8]i32
	testing.expect(t, combo_filter_with(combo_item, rawptr(&combo_items), 4, "ap", query_idx[:]) == 3, "substring filter count")
	testing.expect(t, combo_filter_with(combo_item, rawptr(&combo_items), 4, "AP", query_idx[:]) == 3, "filter is case-insensitive")
	testing.expect(t, combo_filter_with(combo_item, rawptr(&combo_items), 4, "", query_idx[:]) == 4, "empty query matches all")
	testing.expect(t, combo_filter_with(combo_item, rawptr(&combo_items), 4, "zz", query_idx[:]) == 0, "no matches")
	value := ""
	combo_frame(t, r, value)
	testing.expect(t, !r.combo_res.open && r.combo_res.accepted_index == -1, "closed initially")
	combo_focus(t, r)
	testing.expect(t, te_type(t, r, "ap"), "typing handled")
	combo_frame(t, r, value)
	testing.expect(t, r.combo_res.open, "typing opens the list")
	testing.expect(t, r.combo_res.changed && strings.to_string(r.field) == "ap", "text staged")
	testing.expect(t, combo_node(r).c_value, "open state committed")
	// A value the app sets is adopted and is not an accept.
	combo_frame(t, r, "Apple")
	testing.expect(t, committed_text(&r.ctx, combo_node(r)) == "Apple" && !r.combo_res.accepted, "app value adopted")
}

@(test)
test_combo_keyboard_accept :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	value := "ap"
	combo_frame(t, r, value)
	combo_focus(t, r)
	// Down opens (exact none -> first match highlighted).
	testing.expect(t, combo_t_key(t, r, .Down), "down opens")
	combo_frame(t, r, value)
	testing.expect(t, r.combo_res.open, "open after down")
	testing.expect(t, combo_node(r).c_active == 0, "first match highlighted")
	// Down moves within the filtered list (Apple, Apricot, Grape).
	testing.expect(t, combo_t_key(t, r, .Down), "down moves")
	testing.expect(t, combo_node(r).c_active == 1, "second match highlighted")
	// Enter accepts Apricot.
	testing.expect(t, combo_t_key(t, r, .Enter), "enter accepts")
	combo_frame(t, r, value)
	testing.expect(t, r.combo_res.accepted && r.combo_res.accepted_index == 1, "accepted Apricot")
	testing.expect(t, committed_text(&r.ctx, combo_node(r)) == "Apricot", "buffer replaced by suggestion")
	testing.expect(t, !r.combo_res.open, "closed after accept")
	value = "Apricot"
	combo_frame(t, r, value)
	testing.expect(t, strings.to_string(r.field) == "Apricot" && !r.combo_res.accepted, "adopted value stable")
}

@(test)
test_combo_escape_and_free_text :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	value := "ap"
	combo_frame(t, r, value)
	combo_focus(t, r)
	_ = combo_t_key(t, r, .Down)
	testing.expect(t, combo_t_key(t, r, .Escape), "escape closes open list")
	testing.expect(t, !combo_node(r).c_value, "closed by escape")
	testing.expect(t, r.ctx.focus_idx == find_id(&r.ctx, "c"), "escape keeps focus")
	// Reopen, move past matches by typing free text, Enter accepts free text.
	_ = combo_t_key(t, r, .Down)
	n := combo_node(r)
	n.caret = i32(n.edit_len)
	n.anchor = n.caret
	testing.expect(t, te_type(t, r, "zz"), "free text typed")
	combo_frame(t, r, "ap")
	testing.expect(t, r.combo_res.open, "typing reopened")
	testing.expect(t, combo_t_key(t, r, .Enter), "enter on no-match closes")
	combo_frame(t, r, "apzz")
	testing.expect(t, r.combo_res.accepted && r.combo_res.accepted_index == -1, "free text accepted")
	testing.expect(t, committed_text(&r.ctx, combo_node(r)) == "apzz", "free text kept")
}

@(test)
test_combo_mouse_chevron_and_row :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	value := "ban"
	combo_frame(t, r, value)
	combo_focus(t, r)
	n := combo_node(r)
	chev := combo_chevron_rect(&r.ctx, n)
	cx, cy := center_of(chev)
	click(t, r, cx, cy)
	n = combo_node(r)
	testing.expect(t, n.c_value, "chevron click opens")
	combo_frame(t, r, value)
	testing.expect(t, r.combo_res.open, "open staged")
	// Click the first (only) filtered row, Banana.
	panel := combo_dropdown_rect(&r.ctx, n, 1)
	rx := panel.x + panel.w / 2
	ry := panel.y + combo_list_inset(&r.ctx) + combo_row_h(&r.ctx, n) / 2
	click(t, r, rx, ry)
	combo_frame(t, r, value)
	testing.expect(t, r.combo_res.accepted && r.combo_res.accepted_index == 2, "row click accepts Banana")
	testing.expect(t, committed_text(&r.ctx, combo_node(r)) == "Banana", "row text committed")
	// Chevron reopens (accept closed it), then closes again.
	n = combo_node(r)
	chev = combo_chevron_rect(&r.ctx, n)
	cx, cy = center_of(chev)
	click(t, r, cx, cy)
	testing.expect(t, combo_node(r).c_value, "chevron click reopens")
	click(t, r, cx, cy)
	testing.expect(t, !combo_node(r).c_value, "chevron click closes")
}

@(test)
test_combo_a11y_expanded_state :: proc(t: ^testing.T) {
	r := rig_make_a11y(t)
	defer rig_free(r)
	draw :: proc(r: ^Rig) {
		column(&r.ctx, {id = "root", pad = 8})
		_ = combo_box(&r.ctx, rig_text(r, "ap"), 4, rawptr(&combo_items), combo_item, {id = "c", grow = 1})
		end(&r.ctx)
	}
	a11y_frame(t, r, draw)
	e := num_a11y_find(&r.ctx, "c")
	testing.expect(t, e.role == .Combo_Box, "combo role")
	testing.expect(t, .Expand in e.actions && .Set_Value in e.actions, "combo actions")
	testing.expect(t, .Expanded not_in e.states, "collapsed initially")
	testing.expect(t, a11y_invoke_id(t, &r.ctx, e.id, .Expand, 0), "expand invokes")
	a11y_frame(t, r, draw)
	e = num_a11y_find(&r.ctx, "c")
	testing.expect(t, .Expanded in e.states, "expanded state after invoke")
}

@(test)
test_combo_popup_layer_over_sibling :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	value := "ban"
	frame :: proc(t: ^testing.T, r: ^Rig, v: string) {
		testing.expect(t, frame_begin(&r.ctx, rig_canvas(r), 200, 200, 1000) == nil, "popup begin")
		column(&r.ctx, {id = "root", pad = 8})
		r.combo_res = combo_box(&r.ctx, rig_text(r, v), 4, rawptr(&combo_items), combo_item, {id = "c", grow = 1})
		_ = button(&r.ctx, "Below widget", {id = "below"})
		end(&r.ctx)
		c, ferr := frame_end(&r.ctx)
		testing.expect(t, c && ferr == nil, "popup commits")
		_ = context_present_ack(&r.ctx, true)
	}
	frame(t, r, value)
	combo_focus(t, r)
	testing.expect(t, combo_t_key(t, r, .Down), "down opens")
	frame(t, r, value)
	n := combo_node(r)
	testing.expect(t, n.c_value, "list open")
	panel := combo_dropdown_rect(&r.ctx, n, 1)
	below := &r.ctx.nodes[find_id(&r.ctx, "below")]
	testing.expect(t, panel.y < below.c_rect.y + below.c_rect.h && panel.y + panel.h > below.c_rect.y, "panel overlaps the widget below")
	// The highlighted row paints as the top layer: a weak accent
	// fill inside the panel padding, over the button beneath.
	row_y := panel.y + combo_list_inset(&r.ctx) + combo_row_h(&r.ctx, n) / 2
	px := px_at(r, panel.x + 8, row_y)
	testing.expect(t, px == over(r.theme.menu_bg, r.theme.accent_weak), "popup row paints over sibling")
	// Clicking the row accepts through the popup layer and
	// never reaches the button below.
	rx := panel.x + panel.w / 2
	ry := panel.y + combo_list_inset(&r.ctx) + combo_row_h(&r.ctx, n) / 2
	click(t, r, rx, ry)
	testing.expect(t, !below.pending_act, "button below not activated through panel")
	frame(t, r, value)
	testing.expect(t, r.combo_res.accepted && r.combo_res.accepted_index == 2, "popup row click accepts Banana")
	testing.expect(t, committed_text(&r.ctx, combo_node(r)) == "Banana", "popup accept commits text")
}

@(test)
test_combo_popup_flips_above :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	frame :: proc(t: ^testing.T, r: ^Rig) {
		testing.expect(t, frame_begin(&r.ctx, rig_canvas(r), 200, 200, 1000) == nil, "flip begin")
		column(&r.ctx, {id = "root", pad = 8})
		spacer(&r.ctx, {id = "push", size = 150})
		_ = combo_box(&r.ctx, rig_text(r, "ap"), 4, rawptr(&combo_items), combo_item, {id = "c", grow = 1, open = true})
		end(&r.ctx)
		c, ferr := frame_end(&r.ctx)
		testing.expect(t, c && ferr == nil, "flip commits")
		_ = context_present_ack(&r.ctx, true)
	}
	frame(t, r)
	n := combo_node(r)
	testing.expect(t, n.c_value, "seeded open")
	cx, cy := center_of(n.c_rect)
	click(t, r, cx, cy)
	testing.expect(t, combo_t_key(t, r, .Down), "down highlights first row")
	frame(t, r)
	n = combo_node(r)
	panel := combo_dropdown_rect(&r.ctx, n, 3) // "ap" matches 3 of 4 items
	testing.expect(t, panel.y + panel.h <= n.c_rect.y + 2, "panel flips above the field near the bottom")
	testing.expect(t, panel.y >= 0, "panel inside the window")
	hlr := n.c_active
	hy := sat_add(sat_add(panel.y, combo_list_inset(&r.ctx)), sat_i32(i64(hlr) * i64(combo_row_h(&r.ctx, n)))) + combo_row_h(&r.ctx, n) / 2
	px := px_at(r, panel.x + 8, hy)
	testing.expect(t, px == over(r.theme.menu_bg, r.theme.accent_weak), "flipped panel paints highlighted row")
}
