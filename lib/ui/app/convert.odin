// Pure translations between onaz:platform events and onaz:ui
// events/cursors. Coordinates stay in physical (device) pixels on
// both sides. Pointer button timestamps use the caller-supplied
// monotonic now_ms so OS input clocks cannot drift against
// ui.context_tick.
package app

import plat "onaz:platform"
import ui "onaz:ui"

// translate_key maps a portable platform key code to the ui subset.
// Bare modifier keys report false (ui reads them via Key.mods).
@(require_results)
translate_key :: proc(code: plat.Key_Code) -> (ui.Key_Code, bool) {
	switch code {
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
	case .None, .Unknown, .Shift, .Ctrl, .Alt, .Meta, .Caps_Lock, .Num_Lock, .Print_Screen, .Scroll_Lock, .Pause, .Menu:
		return .Unknown, false
	}
	return .Unknown, false
}

// translate_button maps a platform mouse button to ui's button
// number (1 primary, 2 middle, 3 secondary). Extra buttons drop.
@(require_results)
translate_button :: proc(button: plat.Mouse_Button) -> (i32, bool) {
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

// translate_held maps held platform buttons to ui's bitmask
// (1 primary, 2 middle, 4 secondary).
@(require_results)
translate_held :: proc(buttons: plat.Held_Buttons) -> i32 {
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

// translate_mods maps portable modifiers to the ui modifier set.
@(require_results)
translate_mods :: proc(mods: plat.Modifiers) -> ui.Modifiers {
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

// translate_cursor maps a ui cursor intent to the platform cursor.
@(require_results)
translate_cursor :: proc(kind: ui.Cursor_Kind) -> plat.Cursor_Kind {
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

// translate_event converts one single-value platform input event
// into a ui.Event using stamp_ms for pointer button timestamps.
// Multi-event cases (Pointer_Leave -> Move + Cancel, File_Drop ->
// one event per path) and non-UI events (Configure, Frame, etc.)
// return ok=false so the caller handles them explicitly.
@(require_results)
translate_event :: proc(ev: plat.Event, stamp_ms: u64) -> (ui_ev: ui.Event, ok: bool) {
	#partial switch e in ev {
	case plat.Pointer_Enter:
		return ui.Pointer_Move{x = e.x, y = e.y, buttons = translate_held(e.buttons)}, true
	case plat.Pointer_Move:
		return ui.Pointer_Move{x = e.x, y = e.y, buttons = translate_held(e.buttons)}, true
	case plat.Pointer_Button:
		btn, known := translate_button(e.button)
		if !known {
			return nil, false
		}
		mods := translate_mods(e.mods)
		if e.pressed {
			return ui.Pointer_Down{x = e.x, y = e.y, button = btn, serial = u32(e.serial), time_ms = stamp_ms, mods = mods}, true
		}
		return ui.Pointer_Up{x = e.x, y = e.y, button = btn, serial = u32(e.serial), time_ms = stamp_ms, mods = mods}, true
	case plat.Pointer_Wheel:
		return ui.Pointer_Wheel{
			x = e.x, y = e.y,
			dx = e.dx, dy = e.dy,
			dx_120 = e.dx_120, dy_120 = e.dy_120,
			precise = e.precise,
			mods = translate_mods(e.mods),
		}, true
	case plat.Key:
		code, known := translate_key(e.code)
		if !known {
			return nil, false
		}
		return ui.Key{
			code = code, down = e.pressed,
			shift = .Shift in e.mods, ctrl = .Ctrl in e.mods,
			alt = .Alt in e.mods, meta = .Meta in e.mods,
			mods = translate_mods(e.mods),
		}, true
	case plat.Text_Input:
		if len(e.text) == 0 {
			return nil, false
		}
		return ui.Text_Input{bytes = transmute([]u8)e.text}, true
	case plat.Focus_Changed:
		return ui.Window_Focus{gained = e.gained}, true
	}
	return nil, false
}
