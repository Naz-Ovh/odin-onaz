// U4/U11 specimens: IME preedit fields, number input,
// combo box, tree view and collapsing headers.
package inspector

import "core:fmt"
import "core:strings"
import "onaz:gfx/canvas"
import ui "onaz:ui"

Uwid_State :: struct {
	num_val:      f32,
	num_disabled: bool,
	combo:        strings.Builder, // over combo_buf
	combo_buf:    [64]u8,
	combo_disabled: bool,
	tree_selected: int,
	tree_disabled: bool,
	tree_labels:  [6]string,
	tree_levels:  [6]i32,
	tree_kids:    [6]bool,
	tree_exp:     [6]bool,
	tree_checked: [6]bool,
	tree_partial: [6]bool,
	ch_expanded:  [2]bool,
	ime:          strings.Builder, // over ime_buf
	ime_buf:      [128]u8,
	tree_pool:    [8]ui.Tree_Entry,
}

// ime_caret_rect reports the focused text caret rect for
// the host IME-area sync (ui.ime_caret_rect); false when no
// text widget is focused.
ime_caret_rect :: proc(s: ^State) -> (canvas.Rect, bool) {
	if s == nil || !s.initialized {
		return {}, false
	}
	return ui.ime_caret_rect(&s.ctx)
}

reset_uwid_specimens :: proc(s: ^State) {
	s.uwid.num_val = 42
	s.uwid.num_disabled = false
	text_over(&s.uwid.combo, s.uwid.combo_buf[:], "ap")
	s.uwid.combo_disabled = false
	s.uwid.tree_selected = 1
	s.uwid.tree_disabled = false
	s.uwid.tree_labels = {"Project", "src", "main.odin", "util.odin", "README.md", "Docs"}
	s.uwid.tree_levels = {0, 1, 2, 2, 1, 0}
	s.uwid.tree_kids = {true, true, false, false, false, true}
	s.uwid.tree_exp = {true, true, false, false, false, false}
	s.uwid.tree_checked = {false, true, false, false, false, true}
	s.uwid.tree_partial = {true, false, false, true, false, false}
	s.uwid.ch_expanded = {true, false}
	text_over(&s.uwid.ime, s.uwid.ime_buf[:], "Hello")
	text_over(&s.ta_wrap, s.ta_wrap_buf[:], "First line\nSecond line")
}

// ---- number input ----

specimen_number_input :: proc(s: ^State) {
	res := ui.number_input(&s.ctx, &s.uwid.num_val, {
		id = "spec-number", min = 0, max = 100, step = 5,
		placeholder = "0 to 100", disabled = s.uwid.num_disabled, grow = 1,
	})
	buf: [48]u8
	if res.changed {
		note(s, "Number changed: ", fmt.bprintf(buf[:], "%v", s.uwid.num_val))
	}
	ui.label(&s.ctx, fmt.bprintf(buf[:], "Value %v%s", s.uwid.num_val, "" if res.valid else " (invalid)"), {muted = true})
}

props_number_input :: proc(s: ^State) {
	prop_disabled(s, &s.uwid.num_disabled)
	ui.label(&s.ctx, "Enter commits (clamped). Up/Down and wheel step by 5.", {muted = true})
}

// ---- combo box ----

combo_choices := [5]string{"Apple", "Apricot", "Banana", "Grape", "Mango"}

combo_choice_item :: proc(user: rawptr, row: int, buf: []u8) -> string {
	_ = user
	_ = buf
	return combo_choices[row]
}

specimen_combo_box :: proc(s: ^State) {
	res := ui.combo_box(&s.ctx, &s.uwid.combo, len(combo_choices), nil, combo_choice_item, {
		id = "spec-combo", placeholder = "Type to filter", open = true, disabled = s.uwid.combo_disabled, grow = 1,
	})
	if res.changed {
		note(s, "Combo text: '", strings.to_string(s.uwid.combo), "'")
	}
	if res.accepted {
		if res.accepted_index >= 0 {
			note(s, "Combo picked: ", combo_choices[res.accepted_index])
		} else {
			note(s, "Combo accepted free text")
		}
	}
	// A widget directly below the field: the popup layer
	// paints the open list over it (and hit-tests first).
	if ui.button(&s.ctx, "Below widget", {align = .Start}) {
		note(s, "Below widget activated")
	}
}

props_combo_box :: proc(s: ^State) {
	prop_disabled(s, &s.uwid.combo_disabled)
	ui.label(&s.ctx, "Type to filter. Down/Up move, Enter picks, Esc closes.", {muted = true})
}

// ---- tree view ----

uwid_tree_visible_index :: proc(s: ^State, row: int) -> int {
	m := &s.uwid
	visible := 0
	skip_below: i32 = -1
	for i in 0..<6 {
		if skip_below >= 0 && m.tree_levels[i] > skip_below {
			continue
		}
		skip_below = -1
		if visible == row {
			return i
		}
		visible += 1
		if m.tree_kids[i] && !m.tree_exp[i] {
			skip_below = m.tree_levels[i]
		}
	}
	return -1
}

uwid_tree_visible_count :: proc(s: ^State) -> int {
	n := 0
	for uwid_tree_visible_index(s, n) >= 0 {
		n += 1
	}
	return n
}

uwid_tree_get :: proc(user: rawptr, row: int, buf: []u8) -> ui.Tree_Row {
	_ = buf
	s := cast(^State)user
	i := uwid_tree_visible_index(s, row)
	if i < 0 {
		return {}
	}
	check := ui.Check_State.Unchecked
	if s.uwid.tree_checked[i] {
		check = .Checked
	} else if s.uwid.tree_partial[i] {
		check = .Partial
	}
	return ui.Tree_Row{
		label = s.uwid.tree_labels[i],
		level = s.uwid.tree_levels[i],
		has_children = s.uwid.tree_kids[i],
		expanded = s.uwid.tree_exp[i],
		checkable = false, // boxes come from Tree_Opts.checks
		check = check,
	}
}

specimen_tree_view :: proc(s: ^State) {
	res := ui.tree_view(&s.ctx, uwid_tree_visible_count(s), &s.uwid.tree_selected, rawptr(s), uwid_tree_get, {id = "spec-tree", grow = 1, checks = true, disabled = s.uwid.tree_disabled})
	if res.changed {
		note(s, "Tree selected row: ", int_text(s, i32(s.uwid.tree_selected)))
	}
	// toggle_row and check_row are VISIBLE rows: map them through the model.
	if res.toggle_row >= 0 {
		if idx := uwid_tree_visible_index(s, res.toggle_row); idx >= 0 {
			s.uwid.tree_exp[idx] = res.toggle_to
		}
		note(s, "Tree ", "expanded " if res.toggle_to else "collapsed ", "row ", int_text(s, i32(res.toggle_row)))
	}
	if res.check_row >= 0 {
		if idx := uwid_tree_visible_index(s, res.check_row); idx >= 0 {
			s.uwid.tree_checked[idx] = !s.uwid.tree_checked[idx]
			s.uwid.tree_partial[idx] = false
		}
		note(s, "Tree check row ", int_text(s, i32(res.check_row)))
	}
	if res.activated {
		note(s, "Tree activated row ", int_text(s, i32(res.activated_row)))
	}
}

props_tree_view :: proc(s: ^State) {
	prop_disabled(s, &s.uwid.tree_disabled)
	ui.label(&s.ctx, "Arrows move. Left/Right collapse/expand. Box clicks toggle checks.", {muted = true})
}

// ---- collapsing header ----

specimen_collapsing_header :: proc(s: ^State) {
	for &open, i in s.uwid.ch_expanded {
		title := "General" if i == 0 else "Advanced"
		if ui.collapsing_header(&s.ctx, title, &open, {id = "spec-ch-0" if i == 0 else "spec-ch-1"}) {
			note(s, title, " expanded" if open else " collapsed")
		}
		ui.label(&s.ctx, "General options" if i == 0 else "Advanced options", {id = "spec-ch-0-body" if i == 0 else "spec-ch-1-body", muted = true})
		ui.end(&s.ctx)
	}
}

props_collapsing_header :: proc(s: ^State) {
	ui.label(&s.ctx, "Click a header, or focus it and press Enter/Space.", {muted = true})
}

// ---- IME preedit ----

specimen_ime_preedit :: proc(s: ^State) {
	if ui.text_field(&s.ctx, &s.uwid.ime, {id = "spec-ime-field", placeholder = "Type with an IME…"}) {
		note(s, "Committed: '", strings.to_string(s.uwid.ime), "'")
	}
	ui.text_area(&s.ctx, &s.ta_wrap, {id = "spec-ime-area", rows = 3})
	ui.label(&s.ctx, "Compose with your IME: the preedit shows underlined at the caret.", {muted = true})
}

props_ime_preedit :: proc(s: ^State) {
	ui.label(&s.ctx, "On Linux (IBus/Fcitx) and Windows (IMM32) the candidate window anchors at the caret.", {muted = true})
}
