// Accessibility snapshot for overlay panels (U10): the open
// panel (menu/dialog/group by kind) and its visible rows as
// ui.A11y_Node entries in a caller pool, in the reserved
// overlay id namespace (ui.a11y_reserved_id tag 1) so bridges
// can merge them with the base ui snapshot. Geometry comes
// from the last draw (row0/bounds per frame); a11y_invoke
// synthesizes the same primary down/up pair a real click
// produces and returns input's Result, so selection,
// check toggles and submenu opens land exactly like input.
package overlay

import "onaz:gfx/canvas"
import ui "onaz:ui"

A11Y_TAG :: 1
A11Y_ACT_BASE :: 900000

a11y_id :: proc(sub: i32) -> ui.A11y_Id {
	return ui.a11y_reserved_id(A11Y_TAG, sub)
}

a11y_sub_of :: proc(id: ui.A11y_Id) -> i32 {
	return i32(u32(id & 0xfffff))
}

// a11y_snapshot writes the open panel's entries into out
// (preorder: panel, visible root rows, then each open
// submenu panel with its rows) and returns the count
// written (0 when closed, undrawn, or out is empty; counts
// may truncate at len(out)). cfg mirrors draw's: labels and
// titles are read from it, geometry from the last draw.
// Entry kind is the .Root sentinel (no ui widget kind exists
// for overlay rows); role/states/actions carry the meaning.
// Highlighted rows report Focused (the overlay keyboard
// focus). Strings borrow cfg/menu_items storage.
a11y_snapshot :: proc(s: ^State, cfg: Config, out: []ui.A11y_Node) -> int {
	if s == nil || !s.open || !s.geom_valid || len(out) == 0 {
		return 0
	}
	n := 0
	panel_role: ui.A11y_Role = .Group
	switch s.kind {
	case .Dropdown, .Select, .Context_Menu:
		panel_role = .Menu
	case .Popup:
		panel_role = .Dialog
	case .Popover:
		panel_role = .Group
	}
	out[n] = ui.A11y_Node{
		id = a11y_id(0),
		parent = 0,
		kind = .Root,
		role = panel_role,
		name = cfg.title,
		bounds = s.bounds_rect,
	}
	n += 1
	if is_list_kind(s.kind) {
		n = a11y_snapshot_rows(s, cfg, out, n, 0, a11y_id(0))
	} else {
		n = a11y_snapshot_actions(s, cfg, out, n, a11y_id(0))
	}
	return n
}

a11y_snapshot_actions :: proc(s: ^State, cfg: Config, out: []ui.A11y_Node, start: int, parent: ui.A11y_Id) -> int {
	n := start
	labels := [2]string{cfg.confirm, ""}
	if len(labels[0]) == 0 {
		labels[0] = "OK" if s.kind == .Popup else "Dismiss"
	}
	if s.kind == .Popup {
		labels[1] = "Cancel"
	}
	rects := [2]canvas.Rect{s.btn0, s.btn1}
	count := action_count(s)
	for act in 0..<count {
		if n >= len(out) {
			return n
		}
		e := ui.A11y_Node{
			id = a11y_id(A11Y_ACT_BASE + i32(act)),
			parent = parent,
			kind = .Root,
			role = .Button,
			name = labels[act],
			bounds = rects[act],
			actions = {.Press},
		}
		if s.focus_act == act {
			e.states += {.Focused, .Focusable}
		}
		out[n] = e
		n += 1
	}
	return n
}

// a11y_snapshot_rows writes one frame's visible rows (depth
// 0 = root items, depth >= 1 = subs[depth-1]) plus, after
// them, any open submenu panels under their parent rows.
a11y_snapshot_rows :: proc(s: ^State, cfg: Config, out: []ui.A11y_Node, start: int, depth: int, parent: ui.A11y_Id) -> int {
	n := start
	row0: canvas.Rect
	scroll, visible, total: int
	items: []Menu_Item
	row_h, sep_h: i32
	if depth == 0 {
		row0, scroll, visible, total = s.row0, s.scroll_off, s.visible_n, s.item_count
		items = s.menu_items
		row_h = s.row_h
	} else {
		f := &s.subs[depth - 1]
		if !f.geom_valid {
			return n
		}
		row0, scroll, visible, total = f.row0, f.scroll_off, f.visible_n, len(f.items)
		items = f.items
		row_h = f.row_h
		sep_h = f.sep_h
	}
	if row0.h <= 0 {
		return n
	}
	cy := row0.y
	for row in 0..<visible {
		idx := scroll + row
		if idx < 0 || idx >= total {
			break
		}
		rh := row_height_at(s, idx) if depth == 0 else sub_row_height(items, idx, row_h, sep_h)
		if n < len(out) {
			out[n] = a11y_row_entry(s, cfg, depth, idx, items, {row0.x, cy, row0.w, rh}, parent)
			n += 1
		}
		cy += rh
	}
	if depth == 0 {
		for d in 0..<s.sub_depth {
			f := &s.subs[d]
			sub_id := a11y_id(500000 + i32(d) * 10000)
			if n < len(out) {
				out[n] = ui.A11y_Node{
				id = sub_id,
				parent = a11y_id(1 + i32(d) * 10000 + i32(f.parent_idx)),
				kind = .Root,
				role = .Menu,
				bounds = f.bounds,
				states = {.Expanded},
			}
				n += 1
			}
			n = a11y_snapshot_rows(s, cfg, out, n, d + 1, sub_id)
		}
	}
	return n
}

a11y_row_entry :: proc(s: ^State, cfg: Config, depth: int, idx: int, items: []Menu_Item, bounds: canvas.Rect, parent: ui.A11y_Id) -> ui.A11y_Node {
	label: string
	shortcut: string
	checked, checkable, radio, disabled, separator, has_sub: bool
	if idx >= 0 && idx < len(items) {
		it := items[idx]
		label = it.label
		shortcut = it.shortcut
		checked = it.checked
		checkable = it.checkable
		radio = it.radio
		disabled = it.disabled
		separator = it.separator
		has_sub = len(it.children) > 0
	} else if cfg_idx := idx; cfg_idx >= 0 && cfg_idx < len(cfg.items) && depth == 0 {
		label = cfg.items[cfg_idx]
	}
	e := ui.A11y_Node{
		id = a11y_id(1 + i32(depth) * 10000 + i32(idx)),
		parent = parent,
		kind = .Root,
		sub_index = i32(idx),
		name = label,
		description = shortcut,
		bounds = bounds,
	}
	if separator {
		e.role = .Separator
		return e
	}
	e.role = .Menu_Item
	highlight := s.highlight if depth == 0 else s.subs[depth - 1].highlight
	if idx == highlight {
		e.states += {.Focused, .Focusable, .Selected}
	}
	if disabled {
		e.states += {.Disabled}
	} else {
		e.actions += {.Press}
		if checkable || radio {
			e.actions += {.Toggle}
		}
		if has_sub {
			e.actions += {.Expand}
		}
	}
	// A select list marks its value, apart from the moving highlight.
	if depth == 0 && s.kind == .Select && idx == cfg.selected {
		e.states += {.Checked}
	}
	if (checkable || radio) && checked {
		e.states += {.Checked}
	}
	if has_sub {
		for d in 0..<s.sub_depth {
			f := &s.subs[d]
			if (d == 0 && f.parent_idx == idx) || (d > 0 && f.parent_idx == idx) {
				e.states += {.Expanded}
			}
		}
	}
	return e
}

// a11y_row_rect recomputes a visible row's rect from the
// last drawn geometry (the inverse of item_at's walk).
a11y_row_rect :: proc(s: ^State, depth: int, idx: int) -> (canvas.Rect, bool) {
	row0: canvas.Rect
	scroll, visible: int
	if depth == 0 {
		row0, scroll, visible = s.row0, s.scroll_off, s.visible_n
	} else {
		if depth - 1 >= s.sub_depth {
			return {}, false
		}
		f := &s.subs[depth - 1]
		row0, scroll, visible = f.row0, f.scroll_off, f.visible_n
	}
	if row0.h <= 0 {
		return {}, false
	}
	cy := row0.y
	for row in 0..<visible {
		cur := scroll + row
		rh: i32
		if depth == 0 {
			rh = row_height_at(s, cur)
		} else {
			f := &s.subs[depth - 1]
			rh = sub_row_height(f.items, cur, f.row_h, f.sep_h)
		}
		if cur == idx {
			return {row0.x, cy, row0.w, rh}, rh > 0
		}
		cy += rh
	}
	return {}, false
}

// a11y_invoke synthesizes a primary click (down+up) at the
// entry's center through input(), for Press/Toggle/Expand.
// Returns input's Up result (closed/index/path/checked)
// and whether a click was synthesized. Action buttons
// (popover/popup) work the same way. cfg is unused (kept
// for symmetry with a11y_snapshot); geometry is the issue.
a11y_invoke :: proc(s: ^State, cfg: Config, id: ui.A11y_Id, action: ui.A11y_Action) -> (res: Result, ok: bool) {
	_ = cfg
	if s == nil || !s.open || !s.geom_valid || id == 0 {
		return {}, false
	}
	if action != .Press && action != .Toggle && action != .Expand {
		return {}, false
	}
	sub := a11y_sub_of(id)
	if sub == 0 {
		return {}, false // the panel itself is not pressable
	}
	rect: canvas.Rect
	found := false
	if sub >= A11Y_ACT_BASE {
		act := sub - A11Y_ACT_BASE
		if act == 0 {
			rect, found = s.btn0, s.btn0.w > 0
		} else if act == 1 && s.has_btn1 {
			rect, found = s.btn1, s.btn1.w > 0
		}
	} else if sub >= 500000 {
		return {}, false // submenu panel entries are not pressable
	} else {
		depth := int((sub - 1) / 10000)
		idx := int((sub - 1) % 10000)
		rect, found = a11y_row_rect(s, depth, idx)
	}
	if !found || rect.w <= 0 || rect.h <= 0 {
		return {}, false
	}
	x := rect.x + rect.w / 2
	y := rect.y + rect.h / 2
	_ = input(s, ui.Event(ui.Pointer_Down{x = x, y = y, button = 1, serial = 1}))
	res = input(s, ui.Event(ui.Pointer_Up{x = x, y = y, button = 1, serial = 1}))
	return res, true
}
