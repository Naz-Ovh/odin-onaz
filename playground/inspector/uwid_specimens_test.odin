// Headless tests for the U4/U11 specimen pages: number
// input, combo box, tree view, collapsing headers and IME
// preedit fields through the real inspector input path.
package inspector

import "core:testing"
import ui "onaz:ui"

uwid_type :: proc(t: ^testing.T, r: ^Rig, s: string) {
	send(t, r, ui.Event(ui.Text_Input{bytes = transmute([]u8)s}))
}

uwid_select_all :: proc(s: ^State, id: string) {
	idx := find_node(s, id)
	if idx >= 0 {
		n := &s.ctx.nodes[idx]
		n.anchor = 0
		n.caret = i32(n.edit_len)
	}
}

@(test)
test_number_input_page :: proc(t: ^testing.T) {
	r := rig_make(t, "number-input")
	defer rig_free(r)
	pump(t, r)
	testing.expect(t, find_node(r.s, "spec-number") >= 0, "number mounted")
	click_id(t, r, "spec-number")
	uwid_select_all(r.s, "spec-number")
	uwid_type(t, r, "150")
	pump(t, r)
	testing.expect(t, r.s.uwid.num_val == 42, "typing alone does not commit")
	key(t, r, .Enter)
	pump(t, r)
	testing.expect(t, r.s.uwid.num_val == 100, "enter clamps to max")
	testing.expect(t, event_has(r.s, "Number changed: 100"), "change event")
	key(t, r, .Down)
	pump(t, r)
	testing.expect(t, r.s.uwid.num_val == 95, "down arrow steps")
}

@(test)
test_combo_box_page :: proc(t: ^testing.T) {
	r := rig_make(t, "combo-box")
	defer rig_free(r)
	pump(t, r)
	testing.expect(t, find_node(r.s, "spec-combo") >= 0, "combo mounted")
	click_id(t, r, "spec-combo")
	uwid_select_all(r.s, "spec-combo")
	uwid_type(t, r, "ban")
	pump(t, r)
	testing.expect(t, buf_string(r.s.uwid.combo_buf[:], r.s.uwid.combo_len) == "ban", "typed filter text adopted")
	key(t, r, .Down)
	key(t, r, .Enter)
	pump(t, r)
	testing.expect(t, buf_string(r.s.uwid.combo_buf[:], r.s.uwid.combo_len) == "Banana", "enter picked suggestion")
	testing.expect(t, event_has(r.s, "Combo picked: Banana"), "pick event")
}

@(test)
test_tree_view_page :: proc(t: ^testing.T) {
	r := rig_make(t, "tree-view")
	defer rig_free(r)
	pump(t, r)
	testing.expect(t, find_node(r.s, "spec-tree") >= 0, "tree mounted")
	testing.expect(t, uwid_tree_visible_count(r.s) == 6, "initial visible rows (src expanded)")
	click_id(t, r, "spec-tree")
	key(t, r, .Home)
	pump(t, r)
	testing.expect(t, r.s.uwid.tree_selected == 0, "home selects root")
	key(t, r, .Down)
	pump(t, r)
	testing.expect(t, r.s.uwid.tree_selected == 1, "down selects src")
	key(t, r, .Left)
	pump(t, r)
	testing.expect(t, !r.s.uwid.tree_exp[1], "left collapses src in model")
	testing.expect(t, uwid_tree_visible_count(r.s) == 4, "children hidden after collapse")
	testing.expect(t, event_has(r.s, "Tree collapsed row 1"), "collapse event")
}

@(test)
test_collapsing_header_page :: proc(t: ^testing.T) {
	r := rig_make(t, "collapsing-header")
	defer rig_free(r)
	pump(t, r)
	testing.expect(t, find_node(r.s, "spec-ch-0") >= 0, "header mounted")
	rect, ok := rect_of(r.s, "spec-ch-0")
	testing.expect(t, ok, "header rect")
	// Click inside the header strip (top of the section).
	send(t, r, ui.Event(ui.Pointer_Down{x = rect.x + 30, y = rect.y + 8, button = 1, serial = 7}))
	send(t, r, ui.Event(ui.Pointer_Up{x = rect.x + 30, y = rect.y + 8, button = 1, serial = 7}))
	pump(t, r)
	testing.expect(t, !r.s.uwid.ch_expanded[0], "header click collapses")
	testing.expect(t, event_has(r.s, "General collapsed"), "collapse event")
	body, bok := rect_of(r.s, "spec-ch-0-body")
	testing.expect(t, !bok && body.w == 0, "body has no rect while collapsed")
}

@(test)
test_ime_preedit_page :: proc(t: ^testing.T) {
	r := rig_make(t, "ime-preedit")
	defer rig_free(r)
	pump(t, r)
	testing.expect(t, find_node(r.s, "spec-ime-field") >= 0, "ime field mounted")
	click_id(t, r, "spec-ime-field")
	send(t, r, ui.Event(ui.Ime_Preedit{bytes = transmute([]u8)string("X"), cursor_begin = 1, cursor_end = 1}))
	pump(t, r)
	testing.expect(t, buf_string(r.s.uwid.ime_buf[:], r.s.uwid.ime_len) == "Hello", "preedit not committed")
	rect, ok := ime_caret_rect(r.s)
	testing.expect(t, ok && rect.h > 0, "caret rect for candidate window")
	send(t, r, ui.Event(ui.Ime_Commit{bytes = transmute([]u8)string("X")}))
	pump(t, r)
	testing.expect(t, buf_string(r.s.uwid.ime_buf[:], r.s.uwid.ime_len) == "HelloX", "commit lands at caret")
	testing.expect(t, event_has(r.s, "Committed: 'HelloX'"), "commit event")
}
