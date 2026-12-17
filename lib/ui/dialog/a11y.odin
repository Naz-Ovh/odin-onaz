// Accessibility snapshot for dialog panels (U10): the
// panel plus its close/footer buttons as ui.A11y_Node
// entries in a caller pool, in the reserved dialog id
// namespace (ui.a11y_reserved_id tag 2) so bridges can
// merge them with the base snapshot (content widgets stay
// in the bound ui.Context tree). Geometry comes from the
// last layout/draw_frame; a11y_invoke synthesizes the same
// primary down/up pair a real click produces through
// input() and returns its Result.
package dialog

import "onaz:gfx/canvas"
import ui "onaz:ui"

A11Y_TAG :: 2

a11y_id :: proc(sub: i32) -> ui.A11y_Id {
	return ui.a11y_reserved_id(A11Y_TAG, sub)
}

// a11y_snapshot writes the dialog entries into out and
// returns the count (0 when closed, not yet laid out, or
// out is empty). Entry kind is the .Root sentinel (no ui
// widget kind exists for dialog chrome); role/states carry
// the meaning: the panel is a Dialog (Modal state when
// cfg.modal), buttons are Buttons, and the keyboard-focused
// button reports Focused+Focusable like the base tree.
// Strings borrow the last Config's storage.
a11y_snapshot :: proc(s: ^State, out: []ui.A11y_Node) -> int {
	if s == nil || !s.open_flag || !s.geom_valid || len(out) == 0 {
		return 0
	}
	n := 0
	panel_states: ui.A11y_States = {}
	if s.cfg.modal {
		panel_states += {.Modal}
	}
	out[n] = ui.A11y_Node{
		id = a11y_id(0),
		kind = .Root,
		role = .Dialog,
		name = s.cfg.title,
		bounds = s.bounds_rect,
		states = panel_states,
	}
	n += 1
	if s.cfg.show_close && n < len(out) {
		out[n] = a11y_button(s, 1, "Close", s.close_r, .Close, n)
		n += 1
	}
	if s.has_primary && n < len(out) {
		out[n] = a11y_button(s, 2, s.cfg.primary_label, s.primary_r, .Primary, n)
		n += 1
	}
	if s.has_secondary && n < len(out) {
		out[n] = a11y_button(s, 3, s.cfg.secondary_label, s.secondary_r, .Secondary, n)
		n += 1
	}
	return n
}

a11y_button :: proc(s: ^State, sub: i32, name: string, bounds: canvas.Rect, target: Target, _idx: int) -> ui.A11y_Node {
	panel := a11y_id(0)
	e := ui.A11y_Node{
		id = a11y_id(sub),
		parent = panel,
		kind = .Root,
		role = .Button,
		name = name,
		bounds = bounds,
		actions = {.Press},
	}
	if s.focus == target {
		e.states += {.Focused, .Focusable}
	}
	return e
}

// a11y_invoke synthesizes a primary click (down+up) at the
// button entry's center through input(), for Press (Toggle
// on a button is the same activation). Returns input's
// result (closed/action) and whether a click synthesized.
a11y_invoke :: proc(s: ^State, id: ui.A11y_Id, action: ui.A11y_Action) -> (res: Result, ok: bool) {
	if s == nil || !s.open_flag || !s.geom_valid || id == 0 {
		return {}, false
	}
	if action != .Press && action != .Toggle {
		return {}, false
	}
	sub := i32(u32(id & 0xfffff))
	rect: canvas.Rect
	switch sub {
	case 1:
		if !s.cfg.show_close {
			return {}, false
		}
		rect = s.close_r
	case 2:
		if !s.has_primary {
			return {}, false
		}
		rect = s.primary_r
	case 3:
		if !s.has_secondary {
			return {}, false
		}
		rect = s.secondary_r
	case:
		return {}, false
	}
	if rect.w <= 0 || rect.h <= 0 {
		return {}, false
	}
	x := rect.x + rect.w / 2
	y := rect.y + rect.h / 2
	_ = input(s, ui.Event(ui.Pointer_Down{x = x, y = y, button = 1, serial = 1}))
	res = input(s, ui.Event(ui.Pointer_Up{x = x, y = y, button = 1, serial = 1}))
	return res, true
}
