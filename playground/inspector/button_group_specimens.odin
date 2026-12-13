// Button rounding controls and the button-group specimen.
// Builds only record provisional results into s.pend; state
// lands after a committed frame via apply_button_pending.
// Split out of build.odin/inspector.odin (near the line cap)
// like controls_specimens.odin.
package inspector

import "onaz:gfx/canvas"
import ui "onaz:ui"

// --- defaults and pending application ---

reset_button_specimens :: proc(s: ^State) {
	s.btn_rounding = .Default
	s.btn_corners = {10, 2, 10, 2}
	s.grp_vertical = false
	s.grp_rounding = .Default
	s.grp_corners = {8, 8, 8, 8}
	s.grp_selected = 1
	s.grp_disabled = false
}

clamp_corner_value :: proc(v: i32) -> i32 {
	return clamp(v, 0, 32)
}

clamp_corners :: proc(c: canvas.Corner_Radii) -> canvas.Corner_Radii {
	return {
		clamp_corner_value(c.tl), clamp_corner_value(c.tr),
		clamp_corner_value(c.br), clamp_corner_value(c.bl),
	}
}

apply_button_pending :: proc(s: ^State, p: Pending) -> bool {
	again := false
	if p.btn_rounding_set {
		s.btn_rounding = p.btn_rounding
		again = true
	}
	if p.btn_corners_set {
		s.btn_corners = clamp_corners(p.btn_corners)
		again = true
	}
	if p.grp_vertical_set {
		s.grp_vertical = p.grp_vertical
		again = true
	}
	if p.grp_rounding_set {
		s.grp_rounding = p.grp_rounding
		again = true
	}
	if p.grp_corners_set {
		s.grp_corners = clamp_corners(p.grp_corners)
		again = true
	}
	if p.grp_sel_set {
		s.grp_selected = clamp(p.grp_sel, 0, 2)
		again = true
	}
	return again
}

// --- corners helpers ---

corner_names := [4]string{"TL", "TR", "BR", "BL"}

corner_of :: proc(c: canvas.Corner_Radii, i: int) -> i32 {
	switch i {
	case 0:
		return c.tl
	case 1:
		return c.tr
	case 2:
		return c.br
	case:
		return c.bl
	}
}

with_corner :: proc(c: canvas.Corner_Radii, i: int, v: i32) -> canvas.Corner_Radii {
	out := c
	switch i {
	case 0:
		out.tl = v
	case 1:
		out.tr = v
	case 2:
		out.br = v
	case:
		out.bl = v
	}
	return out
}

// corner_text formats "TL: 8 px" into the State scratch buffer.
// Valid only until the next corner_text/int_text call, which is
// all a label build needs (builders copy it into staging).
corner_text :: proc(s: ^State, name: string, v: i32) -> string {
	n := 0
	for i in 0..<len(name) {
		if n < len(s.scratch) {
			s.scratch[n] = name[i]
			n += 1
		}
	}
	for ch in (string(": ")) {
		if n < len(s.scratch) {
			s.scratch[n] = u8(ch)
			n += 1
		}
	}
	u := u64(clamp_corner_value(v))
	rev: [16]u8
	rn := 0
	if u == 0 {
		rev[0] = '0'
		rn = 1
	}
	for u > 0 {
		rev[rn] = u8('0' + u % 10)
		rn += 1
		u /= 10
	}
	for i := rn - 1; i >= 0; i -= 1 {
		if n < len(s.scratch) {
			s.scratch[n] = rev[i]
			n += 1
		}
	}
	for ch in (string(" px")) {
		if n < len(s.scratch) {
			s.scratch[n] = u8(ch)
			n += 1
		}
	}
	s.scratch_len = n
	return string(s.scratch[:n])
}

// --- rounding selector + per-corner rows (shared) ---

rounding_names := [3]string{"Default", "Full", "Custom"}
rounding_values := [3]ui.Button_Rounding{.Default, .Full, .Custom}

rounding_name :: proc(r: ui.Button_Rounding) -> string {
	switch r {
	case .Default:
		return "Default"
	case .Full:
		return "Full"
	case .Custom:
		return "Custom"
	}
	return "Default"
}

// props_rounding_row builds one "Rounded: Default Full Custom"
// selector row; the active mode is Primary. Returns the choice.
props_rounding_row :: proc(s: ^State, row_id: string, cap_id: string, ids: [3]string, current: ui.Button_Rounding) -> (ui.Button_Rounding, bool) {
	w_open_row(s, row_id, {gap = 8, pad = 0})
	w_label(s, cap_id, "Rounded")
	chosen := current
	changed := false
	for i in 0..<3 {
		kind: ui.Button_Kind = .Primary if rounding_values[i] == current else .Default
		if w_button(s, ids[i], rounding_names[i], {kind = kind, align = .Start}) {
			chosen = rounding_values[i]
			changed = true
		}
	}
	w_close(s)
	return chosen, changed
}

// props_corner_steppers builds the TL/TR/BR/BL -/+ steppers
// (1px per click) for one Custom corner set: TL+TR on the
// first row, BR+BL on the second, so Properties stay
// compact at 640x420. Returns the edited set, if any.
props_corner_steppers :: proc(s: ^State, row_ids: [2]string, cap_ids: [4]string, dec_ids: [4]string, inc_ids: [4]string, corners: canvas.Corner_Radii) -> (canvas.Corner_Radii, bool) {
	out := corners
	changed := false
	for r in 0..<2 {
		w_open_row(s, row_ids[r], {gap = 8, pad = 0})
		for k in 0..<2 {
			i := r * 2 + k
			v := corner_of(corners, i)
			w_label(s, cap_ids[i], corner_text(s, corner_names[i], v))
			if w_button(s, dec_ids[i], "-", {align = .Start}) {
				out = with_corner(out, i, clamp_corner_value(v - 1))
				changed = true
			}
			if w_button(s, inc_ids[i], "+", {align = .Start}) {
				out = with_corner(out, i, clamp_corner_value(v + 1))
				changed = true
			}
		}
		w_close(s)
	}
	return out, changed
}

// --- button specimen rounding props (called from props_button) ---

btn_rounding_ids := [3]string{"prop-btn-round-default", "prop-btn-round-full", "prop-btn-round-custom"}
btn_corner_row_ids := [2]string{"prop-btn-corner-top-row", "prop-btn-corner-bottom-row"}
btn_corner_cap_ids := [4]string{"prop-btn-corner-tl-cap", "prop-btn-corner-tr-cap", "prop-btn-corner-br-cap", "prop-btn-corner-bl-cap"}
btn_corner_dec_ids := [4]string{"prop-btn-corner-tl-dec", "prop-btn-corner-tr-dec", "prop-btn-corner-br-dec", "prop-btn-corner-bl-dec"}
btn_corner_inc_ids := [4]string{"prop-btn-corner-tl-inc", "prop-btn-corner-tr-inc", "prop-btn-corner-br-inc", "prop-btn-corner-bl-inc"}

props_button_rounding :: proc(s: ^State) {
	chosen, changed := props_rounding_row(s, "prop-btn-round-row", "prop-btn-round-cap", btn_rounding_ids, s.btn_rounding)
	if changed {
		s.pend.btn_rounding_set = true
		s.pend.btn_rounding = chosen
		fb_clear(s)
		fb_add(s, "Button rounding: ")
		fb_add(s, rounding_name(chosen))
	}
	if s.btn_rounding == .Custom {
		corners, cchanged := props_corner_steppers(s, btn_corner_row_ids, btn_corner_cap_ids, btn_corner_dec_ids, btn_corner_inc_ids, s.btn_corners)
		if cchanged {
			s.pend.btn_corners_set = true
			s.pend.btn_corners = corners
			fb_clear(s)
			fb_add(s, "Button corners changed")
		}
	}
}

// --- button-group specimen ---

grp_ids := [3]string{"spec-grp-left", "spec-grp-center", "spec-grp-right"}
grp_labels_h := [3]string{"Left", "Center", "Right"}
grp_labels_v := [3]string{"Top", "Middle", "Bottom"}

specimen_button_group :: proc(s: ^State) {
	_ = ui.button_group(&s.ctx, "spec-btn-group", {
		vertical = s.grp_vertical, rounding = s.grp_rounding,
		corners = s.grp_corners, align = .Start,
	})
	for i in 0..<3 {
		label := grp_labels_v[i] if s.grp_vertical else grp_labels_h[i]
		kind: ui.Button_Kind = .Primary if i == s.grp_selected else .Default
		if w_button(s, grp_ids[i], label, {kind = kind, disabled = s.grp_disabled, align = .Start}) {
			s.pend.grp_sel_set = true
			s.pend.grp_sel = i
			fb_clear(s)
			fb_add(s, "Button group: ")
			fb_add(s, label)
		}
	}
	w_close(s)
}

// --- button-group props ---

grp_rounding_ids := [3]string{"prop-grp-round-default", "prop-grp-round-full", "prop-grp-round-custom"}
grp_corner_row_ids := [2]string{"prop-grp-corner-top-row", "prop-grp-corner-bottom-row"}
grp_corner_cap_ids := [4]string{"prop-grp-corner-tl-cap", "prop-grp-corner-tr-cap", "prop-grp-corner-br-cap", "prop-grp-corner-bl-cap"}
grp_corner_dec_ids := [4]string{"prop-grp-corner-tl-dec", "prop-grp-corner-tr-dec", "prop-grp-corner-br-dec", "prop-grp-corner-bl-dec"}
grp_corner_inc_ids := [4]string{"prop-grp-corner-tl-inc", "prop-grp-corner-tr-inc", "prop-grp-corner-br-inc", "prop-grp-corner-bl-inc"}

props_button_group :: proc(s: ^State) {
	w_open_row(s, "prop-grp-orient-row", {gap = 8, pad = 0})
	w_label(s, "prop-grp-orient-cap", "Orientation")
	h_kind: ui.Button_Kind = .Primary if !s.grp_vertical else .Default
	v_kind: ui.Button_Kind = .Primary if s.grp_vertical else .Default
	if w_button(s, "prop-grp-horizontal", "Horizontal", {kind = h_kind, align = .Start}) && s.grp_vertical {
		s.pend.grp_vertical_set = true
		s.pend.grp_vertical = false
		fb_clear(s)
		fb_add(s, "Button group: Horizontal")
	}
	if w_button(s, "prop-grp-vertical", "Vertical", {kind = v_kind, align = .Start}) && !s.grp_vertical {
		s.pend.grp_vertical_set = true
		s.pend.grp_vertical = true
		fb_clear(s)
		fb_add(s, "Button group: Vertical")
	}
	w_close(s)
	chosen, changed := props_rounding_row(s, "prop-grp-round-row", "prop-grp-round-cap", grp_rounding_ids, s.grp_rounding)
	if changed {
		s.pend.grp_rounding_set = true
		s.pend.grp_rounding = chosen
		fb_clear(s)
		fb_add(s, "Button group rounding: ")
		fb_add(s, rounding_name(chosen))
	}
	if s.grp_rounding == .Custom {
		corners, cchanged := props_corner_steppers(s, grp_corner_row_ids, grp_corner_cap_ids, grp_corner_dec_ids, grp_corner_inc_ids, s.grp_corners)
		if cchanged {
			s.pend.grp_corners_set = true
			s.pend.grp_corners = corners
			fb_clear(s)
			fb_add(s, "Button group corners changed")
		}
	}
	prop_disabled(s, s.grp_disabled)
}
