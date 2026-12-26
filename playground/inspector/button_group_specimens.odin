// Button rounding controls and the button-group specimen.
// Split out of build.odin/inspector.odin (near the line cap)
// like controls_specimens.odin.
package inspector

import "core:fmt"
import "onaz:gfx/canvas"
import ui "onaz:ui"

// --- defaults ---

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

// --- corners helpers ---

corner_names := [4]string{"TL", "TR", "BR", "BL"}
corner_keys := [4]string{"tl", "tr", "br", "bl"}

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
rounding_keys := [3]string{"default", "full", "custom"}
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

// props_rounding_row is one "Rounded: Default Full Custom"
// selector row with ids "prop-<page>-round-*"; the active mode is Primary.
props_rounding_row :: proc(s: ^State, page: string, current: ^ui.Button_Rounding, loc := #caller_location) -> (changed: bool) {
	ui.row(&s.ctx, {gap = 8, pad = 0}, loc)
	ui.label(&s.ctx, "Rounded")
	id: [48]u8
	for name, i in rounding_names {
		kind: ui.Button_Kind = .Primary if rounding_values[i] == current^ else .Default
		if ui.button(&s.ctx, name, {id = fmt.bprintf(id[:], "prop-%s-round-%s", page, rounding_keys[i]), kind = kind, align = .Start}) {
			current^ = rounding_values[i]
			changed = true
		}
	}
	ui.end(&s.ctx)
	return changed
}

// props_corner_steppers builds the TL/TR/BR/BL -/+ steppers
// (1px per click) for one Custom corner set: TL+TR on the
// first row, BR+BL on the second, so Properties stay
// compact at 640x420. Their ids are "prop-<page>-corner-*".
props_corner_steppers :: proc(s: ^State, page: string, corners: ^canvas.Corner_Radii, loc := #caller_location) -> (changed: bool) {
	id: [48]u8
	for r in 0..<2 {
		ui.row(&s.ctx, {gap = 8, pad = 0}, loc)
		for k in 0..<2 {
			i := r * 2 + k
			v := corner_of(corners^, i)
			ui.label(&s.ctx, corner_text(s, corner_names[i], v))
			if ui.button(&s.ctx, "-", {id = fmt.bprintf(id[:], "prop-%s-corner-%s-dec", page, corner_keys[i]), align = .Start}) {
				corners^ = with_corner(corners^, i, clamp_corner_value(v - 1))
				changed = true
			}
			if ui.button(&s.ctx, "+", {id = fmt.bprintf(id[:], "prop-%s-corner-%s-inc", page, corner_keys[i]), align = .Start}) {
				corners^ = with_corner(corners^, i, clamp_corner_value(v + 1))
				changed = true
			}
		}
		ui.end(&s.ctx)
	}
	return changed
}

// --- button specimen rounding props (called from props_button) ---

props_button_rounding :: proc(s: ^State) {
	if props_rounding_row(s, "btn", &s.btn_rounding) {
		note(s, "Button rounding: ", rounding_name(s.btn_rounding))
	}
	if s.btn_rounding == .Custom && props_corner_steppers(s, "btn", &s.btn_corners) {
		note(s, "Button corners changed")
	}
}

// --- button-group specimen ---

grp_ids := [3]string{"spec-grp-left", "spec-grp-center", "spec-grp-right"}
grp_labels_h := [3]string{"Left", "Center", "Right"}
grp_labels_v := [3]string{"Top", "Middle", "Bottom"}

specimen_button_group :: proc(s: ^State) {
	ui.button_group(&s.ctx, {
		id = "spec-btn-group", vertical = s.grp_vertical, rounding = s.grp_rounding,
		corners = s.grp_corners, align = .Start,
	})
	for id, i in grp_ids {
		label := grp_labels_v[i] if s.grp_vertical else grp_labels_h[i]
		kind: ui.Button_Kind = .Primary if i == s.grp_selected else .Default
		if ui.button(&s.ctx, label, {id = id, kind = kind, disabled = s.grp_disabled, align = .Start}) {
			s.grp_selected = i
			note(s, "Button group: ", label)
		}
	}
	ui.end(&s.ctx)
}

// --- button-group props ---

grp_orient_ids := [2]string{"prop-grp-horizontal", "prop-grp-vertical"}
grp_orient_names := [2]string{"Horizontal", "Vertical"}
grp_orient_values := [2]bool{false, true}

props_button_group :: proc(s: ^State) {
	ui.row(&s.ctx, {gap = 8, pad = 0})
	ui.label(&s.ctx, "Orientation")
	before := s.grp_vertical
	if prop_choice(s, grp_orient_ids[:], grp_orient_names[:], grp_orient_values[:], &s.grp_vertical) && s.grp_vertical != before {
		note(s, "Button group: ", grp_orient_names[int(s.grp_vertical)])
	}
	ui.end(&s.ctx)
	if props_rounding_row(s, "grp", &s.grp_rounding) {
		note(s, "Button group rounding: ", rounding_name(s.grp_rounding))
	}
	if s.grp_rounding == .Custom && props_corner_steppers(s, "grp", &s.grp_corners) {
		note(s, "Button group corners changed")
	}
	prop_disabled(s, &s.grp_disabled)
}
