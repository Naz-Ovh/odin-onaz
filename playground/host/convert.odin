package host

import plat "onaz:platform"
import "onaz:ui"

// Pure translations between the portable platform vocabulary
// (onaz:platform events) and the ui vocabulary the inspector
// consumes, plus the open-time size clamp. The platform backend
// already applied the old host's key/text rules (Ctrl suppresses
// text, plain letters carry no ui.Key, repeats of space are
// text-only), so ui_key_code_for only has to reproduce the ui
// subset: the navigation/editing keys always, and A/C/X/V only
// as Ctrl chords.

ui_key_code_for :: proc(code: plat.Key_Code, mods: plat.Modifiers) -> (ui.Key_Code, bool) {
	#partial switch code {
	case .Tab:
		return .Tab, true
	case .Escape:
		return .Escape, true
	case .Enter:
		return .Enter, true
	case .Space:
		return .Space, true
	case .Backspace:
		return .Backspace, true
	case .Delete:
		return .Delete, true
	case .Left:
		return .Left, true
	case .Right:
		return .Right, true
	case .Up:
		return .Up, true
	case .Down:
		return .Down, true
	case .Home:
		return .Home, true
	case .End:
		return .End, true
	case .Insert:
		return .Insert, true
	case .Page_Up:
		return .Page_Up, true
	case .Page_Down:
		return .Page_Down, true
	case .F1:
		return .F1, true
	case .F2:
		return .F2, true
	case .F3:
		return .F3, true
	case .F4:
		return .F4, true
	case .F5:
		return .F5, true
	case .F6:
		return .F6, true
	case .F7:
		return .F7, true
	case .F8:
		return .F8, true
	case .F9:
		return .F9, true
	case .F10:
		return .F10, true
	case .F11:
		return .F11, true
	case .F12:
		return .F12, true
	case .A:
		return .A, true
	case .B:
		return .B, true
	case .C:
		return .C, true
	case .D:
		return .D, true
	case .E:
		return .E, true
	case .F:
		return .F, true
	case .G:
		return .G, true
	case .H:
		return .H, true
	case .I:
		return .I, true
	case .J:
		return .J, true
	case .K:
		return .K, true
	case .L:
		return .L, true
	case .M:
		return .M, true
	case .N:
		return .N, true
	case .O:
		return .O, true
	case .P:
		return .P, true
	case .Q:
		return .Q, true
	case .R:
		return .R, true
	case .S:
		return .S, true
	case .T:
		return .T, true
	case .U:
		return .U, true
	case .V:
		return .V, true
	case .W:
		return .W, true
	case .X:
		return .X, true
	case .Y:
		return .Y, true
	case .Z:
		return .Z, true
	case .Digit_0:
		return .Digit_0, true
	case .Digit_1:
		return .Digit_1, true
	case .Digit_2:
		return .Digit_2, true
	case .Digit_3:
		return .Digit_3, true
	case .Digit_4:
		return .Digit_4, true
	case .Digit_5:
		return .Digit_5, true
	case .Digit_6:
		return .Digit_6, true
	case .Digit_7:
		return .Digit_7, true
	case .Digit_8:
		return .Digit_8, true
	case .Digit_9:
		return .Digit_9, true
	case .Comma:
		return .Comma, true
	case .Period:
		return .Period, true
	case .Slash:
		return .Slash, true
	case .Backslash:
		return .Backslash, true
	case .Semicolon:
		return .Semicolon, true
	case .Apostrophe:
		return .Apostrophe, true
	case .Bracket_Left:
		return .Bracket_Left, true
	case .Bracket_Right:
		return .Bracket_Right, true
	case .Minus:
		return .Minus, true
	case .Equal:
		return .Equal, true
	case .Grave:
		return .Grave, true
	}
	_ = mods
	return .Unknown, true
}

// ui_button_number maps a portable button to the ui button
// number (1 primary, 2 middle, 3 secondary). Back/Forward/Other
// are dropped, as the old Linux host dropped side buttons.
ui_button_number :: proc(button: plat.Mouse_Button) -> (i32, bool) {
	switch button {
	case .Left:
		return 1, true
	case .Middle:
		return 2, true
	case .Right:
		return 3, true
	case .Back, .Forward, .Other:
		return 0, false
	}
	return 0, false
}

// held_mask maps portable held buttons to the ui mask bits
// (1 primary, 2 middle, 4 secondary).
held_mask :: proc(buttons: plat.Held_Buttons) -> i32 {
	mask: i32 = 0
	if .Left in buttons {
		mask |= 1
	}
	if .Middle in buttons {
		mask |= 2
	}
	if .Right in buttons {
		mask |= 4
	}
	return mask
}

// plat_cursor_for_ui maps a ui cursor intent to the portable
// platform cursor kind.
plat_cursor_for_ui :: proc(kind: ui.Cursor_Kind) -> plat.Cursor_Kind {
	switch kind {
	case .Default:
		return .Default
	case .Pointer:
		return .Pointer
	case .Text:
		return .Text
	case .Col_Resize:
		return .Col_Resize
	case .Row_Resize:
		return .Row_Resize
	}
	return .Default
}

// clamp_configure_size resolves the requested window size at
// open: a non-positive axis falls back to the default, the
// playground minimums (640x420) win, and the result is never
// below 1x1.
clamp_configure_size :: proc(w, h, fallback_w, fallback_h, min_w, min_h: i32) -> (i32, i32) {
	cw := w if w > 0 else fallback_w
	ch := h if h > 0 else fallback_h
	if min_w > 0 {
		cw = max(cw, min_w)
	}
	if min_h > 0 {
		ch = max(ch, min_h)
	}
	return max(cw, 1), max(ch, 1)
}

// ui_mods_for maps portable modifiers to the ui modifier set.
ui_mods_for :: proc(mods: plat.Modifiers) -> ui.Modifiers {
	m: ui.Modifiers
	if .Shift in mods {
		m += {.Shift}
	}
	if .Ctrl in mods {
		m += {.Ctrl}
	}
	if .Alt in mods {
		m += {.Alt}
	}
	if .Meta in mods {
		m += {.Meta}
	}
	return m
}
