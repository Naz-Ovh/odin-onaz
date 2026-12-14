// U4/U11 specimens: IME preedit fields, number input,
// combo box, tree view and collapsing headers. Provisional
// results stage into Uwid_Pending and land in
// apply_uwid_pending after a committed frame, like every
// other specimen family.
package inspector

import "onaz:gfx/canvas"
import ui "onaz:ui"

Uwid_State :: struct {
	num_val:      f32,
	num_disabled: bool,
	combo_buf:    [64]u8,
	combo_len:    int,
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
	ime_buf:      [128]u8,
	ime_len:      int,
	tree_pool:    [8]ui.Tree_Entry,
}

Uwid_Pending :: struct {
	num_set:      bool,
	num_val:      f32,
	combo_set:    bool,
	combo_text:   string,
	tree_sel_set: bool,
	tree_sel:     int,
	tree_toggle_row: int,
	tree_toggle_to: bool,
	tree_check_row: int,
	tree_check_state: ui.Check_State,
	has_toggle:   bool,
	has_check:    bool,
	ch_set:       bool,
	ch_idx:       int,
	ch_expanded:  bool,
	ime_set:      bool,
	ime_text:     string,
	ime_area_set: bool,
	ime_area_text: string,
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
	s.uwid.combo_len = set_buf(s.uwid.combo_buf[:], "ap")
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
	s.uwid.ime_len = set_buf(s.uwid.ime_buf[:], "Hello")
	s.ta_wrap_len = set_buf(s.ta_wrap_buf[:], "First line\nSecond line")
}

apply_uwid_pending :: proc(s: ^State, p: Pending) -> bool {
	u := p.uwid
	again := false
	if u.num_set {
		s.uwid.num_val = u.num_val
		again = true
	}
	if u.combo_set {
		s.uwid.combo_len = set_buf(s.uwid.combo_buf[:], u.combo_text)
		again = true
	}
	if u.tree_sel_set {
		s.uwid.tree_selected = u.tree_sel
		again = true
	}
	if u.has_toggle && u.tree_toggle_row >= 0 && u.tree_toggle_row < 6 {
		// toggle_row is a VISIBLE row: map through the model
		// before the expansion state changes.
		if idx := uwid_tree_visible_index(s, u.tree_toggle_row); idx >= 0 {
			s.uwid.tree_exp[idx] = u.tree_toggle_to
			again = true
		}
	}
	if u.has_check && u.tree_check_row >= 0 && u.tree_check_row < 6 {
		if idx := uwid_tree_visible_index(s, u.tree_check_row); idx >= 0 {
			s.uwid.tree_checked[idx] = !s.uwid.tree_checked[idx]
			s.uwid.tree_partial[idx] = false
			again = true
		}
	}
	if u.ch_set && u.ch_idx >= 0 && u.ch_idx < 2 {
		s.uwid.ch_expanded[u.ch_idx] = u.ch_expanded
		again = true
	}
	if u.ime_set {
		s.uwid.ime_len = set_buf(s.uwid.ime_buf[:], u.ime_text)
		again = true
	}
	if u.ime_area_set {
		s.ta_wrap_len = set_buf(s.ta_wrap_buf[:], u.ime_area_text)
		again = true
	}
	return again
}

// ---- number input ----

specimen_number_input :: proc(s: ^State) {
	res, _ := ui.number_input(&s.ctx, "spec-number", s.uwid.num_val, {
		min_val = 0, max_val = 100, step = 5,
		placeholder = "0 to 100", disabled = s.uwid.num_disabled, grow = 1,
	})
	if res.changed {
		s.pend.uwid.num_set = true
		s.pend.uwid.num_val = res.value
		fb_clear(s)
		fb_add(s, "Number changed: ")
		fb_add(s, res.text)
	}
	nb: [48]u8
	nn := copy(nb[:], transmute([]u8)string("Value "))
	nn += copy(nb[nn:], transmute([]u8)res.text)
	if res.invalid {
		nn += copy(nb[nn:], transmute([]u8)string(" (invalid)"))
	}
	w_label(s, "spec-number-state", string(nb[:nn]), {muted = true})
}

props_number_input :: proc(s: ^State) {
	prop_disabled(s, s.uwid.num_disabled)
	w_label(s, "prop-number-hint", "Enter commits (clamped). Up/Down and wheel step by 5.", {muted = true})
}

// ---- combo box ----

combo_choices := [5]string{"Apple", "Apricot", "Banana", "Grape", "Mango"}

combo_choice_item :: proc(user: rawptr, row: int, buf: []u8) -> string {
	_ = user
	_ = buf
	return combo_choices[row]
}

specimen_combo_box :: proc(s: ^State) {
	res, _ := ui.combo_box(&s.ctx, "spec-combo", buf_string(s.uwid.combo_buf[:], s.uwid.combo_len), 5, nil, combo_choice_item, {
		placeholder = "Type to filter", open = true, disabled = s.uwid.combo_disabled, grow = 1,
	})
	if res.changed {
		s.pend.uwid.combo_set = true
		s.pend.uwid.combo_text = res.text
		fb_clear(s)
		fb_add(s, "Combo text: '")
		fb_add(s, res.text)
		fb_add(s, "'")
	}
	if res.accepted {
		fb_clear(s)
		if res.accepted_index >= 0 {
			fb_add(s, "Combo picked: ")
			fb_add(s, combo_choices[res.accepted_index])
		} else {
			fb_add(s, "Combo accepted free text")
		}
	}
	// A widget directly below the field: the popup layer
	// paints the open list over it (and hit-tests first).
	if w_button(s, "spec-combo-below", "Below widget", {align = .Start}) {
		fb_clear(s)
		fb_add(s, "Below widget activated")
	}
}

props_combo_box :: proc(s: ^State) {
	prop_disabled(s, s.uwid.combo_disabled)
	w_label(s, "prop-combo-hint", "Type to filter. Down/Up move, Enter picks, Esc closes.", {muted = true})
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
	res, _ := ui.tree_view(&s.ctx, "spec-tree", uwid_tree_visible_count(s), s.uwid.tree_selected, rawptr(s), uwid_tree_get, {grow = 1, checks = true, disabled = s.uwid.tree_disabled})
	if res.changed {
		s.pend.uwid.tree_sel_set = true
		s.pend.uwid.tree_sel = res.selected
		fb_clear(s)
		fb_add(s, "Tree selected row: ")
		fb_add_int(s, i32(res.selected))
	}
	if res.toggle_row >= 0 {
		s.pend.uwid.has_toggle = true
		s.pend.uwid.tree_toggle_row = res.toggle_row
		s.pend.uwid.tree_toggle_to = res.toggle_to
		fb_clear(s)
		fb_add(s, "Tree ")
		fb_add(s, "expanded " if res.toggle_to else "collapsed ")
		fb_add(s, "row ")
		fb_add_int(s, i32(res.toggle_row))
	}
	if res.check_row >= 0 {
		s.pend.uwid.has_check = true
		s.pend.uwid.tree_check_row = res.check_row
		s.pend.uwid.tree_check_state = res.check_state
		fb_clear(s)
		fb_add(s, "Tree check row ")
		fb_add_int(s, i32(res.check_row))
	}
	if res.activated {
		fb_clear(s)
		fb_add(s, "Tree activated row ")
		fb_add_int(s, i32(res.activated_row))
	}
}

props_tree_view :: proc(s: ^State) {
	prop_disabled(s, s.uwid.tree_disabled)
	w_label(s, "prop-tree-hint", "Arrows move. Left/Right collapse/expand. Box clicks toggle checks.", {muted = true})
}

// ---- collapsing header ----

specimen_collapsing_header :: proc(s: ^State) {
	for i in 0..<2 {
		id := "spec-ch-0" if i == 0 else "spec-ch-1"
		body_id := "spec-ch-0-body" if i == 0 else "spec-ch-1-body"
		title := "General" if i == 0 else "Advanced"
		eff, tog, _ := ui.collapsing_header(&s.ctx, id, title, s.uwid.ch_expanded[i])
		if tog {
			s.pend.uwid.ch_set = true
			s.pend.uwid.ch_idx = i
			s.pend.uwid.ch_expanded = eff
			fb_clear(s)
			fb_add(s, title)
			fb_add(s, " expanded" if eff else " collapsed")
		}
		w_label(s, body_id, "General options" if i == 0 else "Advanced options", {muted = true})
		_ = ui.end(&s.ctx)
	}
}

props_collapsing_header :: proc(s: ^State) {
	w_label(s, "prop-ch-hint", "Click a header, or focus it and press Enter/Space.", {muted = true})
}

// ---- IME preedit ----

specimen_ime_preedit :: proc(s: ^State) {
	res := w_text(s, "spec-ime-field", buf_string(s.uwid.ime_buf[:], s.uwid.ime_len), {placeholder = "Type with an IME…"})
	if res.changed {
		s.pend.uwid.ime_set = true
		s.pend.uwid.ime_text = res.value
		fb_clear(s)
		fb_add(s, "Committed: '")
		fb_add(s, res.value)
		fb_add(s, "'")
	}
	area, achanged, _ := ui.text_area(&s.ctx, "spec-ime-area", buf_string(s.ta_wrap_buf[:], s.ta_wrap_len), {rows = 3})
	if achanged {
		s.pend.uwid.ime_area_set = true
		s.pend.uwid.ime_area_text = area
	}
	w_label(s, "spec-ime-hint", "Compose with your IME: the preedit shows underlined at the caret.", {muted = true})
}

props_ime_preedit :: proc(s: ^State) {
	w_label(s, "prop-ime-hint", "On Linux (IBus/Fcitx) and Windows (IMM32) the candidate window anchors at the caret.", {muted = true})
}
