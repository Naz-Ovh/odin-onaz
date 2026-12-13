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
	case .A:
		if .Ctrl in mods {
			return .A, true
		}
	case .C:
		if .Ctrl in mods {
			return .C, true
		}
	case .X:
		if .Ctrl in mods {
			return .X, true
		}
	case .V:
		if .Ctrl in mods {
			return .V, true
		}
	}
	return .None, false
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
