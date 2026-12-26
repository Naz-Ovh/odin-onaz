// Keyboard dispatch (review split of dispatch.odin): modifier
// resolution helpers and on_key. Pure move, no behaviour change.
package ui

// mods_of resolves the effective modifier set for a key event:
// the portable mods bits unioned with the legacy flags (meta
// included), so hosts may fill either spelling. Shortcut
// matching compares mods_of values for exact equality.
mods_of :: proc(e: Key) -> Modifiers {
	m := e.mods
	if e.shift {
		m += {.Shift}
	}
	if e.ctrl {
		m += {.Ctrl}
	}
	if e.alt {
		m += {.Alt}
	}
	if e.meta {
		m += {.Meta}
	}
	return m
}

// key_normalized fills both modifier spellings of e from their union,
// so no later reader depends on which one the host filled.
@(private, require_results)
key_normalized :: proc(e: Key) -> Key {
	k := e
	k.mods = mods_of(e)
	k.shift = .Shift in k.mods
	k.ctrl = .Ctrl in k.mods
	k.alt = .Alt in k.mods
	k.meta = .Meta in k.mods
	return k
}

// mods_empty reports whether e carries no modifiers in either
// spelling (plain keys eligible for overlay navigation etc.).
mods_empty :: proc(e: Key) -> bool {
	return mods_of(e) == {}
}

// is_chord_code reports whether code is a letter or digit key
// (contiguous enum ranges): the keys whose plain press types.
is_chord_code :: proc(code: Key_Code) -> bool {
	c := int(code)
	if c >= int(Key_Code.A) && c <= int(Key_Code.Z) {
		return true
	}
	if c >= int(Key_Code.Digit_0) && c <= int(Key_Code.Digit_9) {
		return true
	}
	return false
}

// is_text_bearing_code reports whether a plain (unmodified)
// press of code types text in a text field: letters, digits,
// punctuation, Space, and Enter (which inserts a newline in a
// text_area). Shortcut dispatch never fires a plain chord on
// these keys while a text widget is focused, whatever scope
// registered it; modified chords and non-text keys (F5, Tab
// chords, arrows) still fire.
is_text_bearing_code :: proc(code: Key_Code) -> bool {
	if is_chord_code(code) {
		return true
	}
	#partial switch code {
	case .Comma, .Period, .Slash, .Backslash, .Semicolon, .Apostrophe, .Bracket_Left, .Bracket_Right, .Minus, .Equal, .Grave, .Space, .Enter:
		return true
	case:
		return false
	}
}

on_key :: proc(ctx: ^Context, e: Key) -> bool {
	if e.code == .Tab && e.down {
		return move_focus(ctx, -1 if e.shift else 1)
	}
	if e.down && (e.code == .F10 || e.code == .Alt) && menubar_focus_first(ctx) {
		return true
	}
	if shortcut_try(ctx, e) {
		return true
	}
	if ctx.focus_idx < 0 || !node_ok(ctx, ctx.focus_idx, ctx.focus_gen) {
		return false
	}
	n := &ctx.nodes[ctx.focus_idx]
	// IME composition owns the next editing key: Escape
	// cancels it (consumed); any other non-modifier press
	// cancels first, then applies normally below.
	if ctx.ime_active && ctx.ime_idx == ctx.focus_idx && e.down {
		#partial switch e.code {
		case .Shift, .Ctrl, .Alt, .Meta, .Caps_Lock:
		case .Escape:
			ime_clear(ctx)
			return true
		case:
			ime_clear(ctx)
		}
	}
	if n.kind == .Canvas_View {
		if canvas_deliver(ctx, ctx.focus_idx, Canvas_Event{kind = .Key, key = e}) {
			return true
		}
		return false
	}
	switch e.code {
	case .Escape:
		if e.down && n.kind == .Combo_Box && n.c_value {
			return combo_key(ctx, n, e)
		}
		if e.down && n.kind == .Menu_Bar && menubar_open_committed(n) >= 0 {
			menubar_set_open(ctx, n, -1)
			return true
		}
		if e.down {
			set_focus(ctx, -1)
			return true
		}
	case .Enter, .Space:
		if e.down && n.kind == .Collapsing_Header {
			collapsing_press(ctx, n)
			return true
		}
		if e.down && n.kind == .Number_Input && e.code == .Enter {
			return number_key(ctx, n, e)
		}
		if e.down && n.kind == .Combo_Box && e.code == .Enter {
			if combo_key(ctx, n, e) {
				return true
			}
		}
		if e.down && n.kind == .Text_Area && e.code == .Enter {
			return ta_enter(ctx, n)
		}
		if e.down && (n.kind == .Tabs || n.kind == .Segmented) {
			return tabs_key(ctx, n, e)
		}
		if e.down && n.kind == .Menu_Bar {
			return menubar_key(ctx, n, e)
		}
		if e.down && n.kind == .Tree_View {
			return tree_key(ctx, n, e)
		}
		if e.down && n.kind == .List {
			set_pending_click(n, 0, 1)
			n.pending_act = true
			return true
		}
		if e.down && n.kind == .Button && n.c_value {
			return true // loading: Enter/Space cannot submit
		}
		if e.down && n.kind == .File_Picker {
			set_pending_click(n, 0, 1)
			n.pending_act = true
			return true
		}
		if e.down && (n.kind == .Button || n.kind == .Checkbox || n.kind == .Toggle || n.kind == .Radio || n.kind == .Icon_Button || n.kind == .Chip || n.kind == .Select_Button || n.kind == .Nav_Row || n.kind == .Toggle_Switch) {
			set_pending_click(n, 0, 1)
			n.pending_act = true
			return true
		}
	case .Left, .Right, .Up, .Down, .Home, .End, .Page_Up, .Page_Down, .Backspace, .Delete, .Insert, .A, .B, .C, .D, .E, .F, .G, .H, .I, .J, .K, .L, .M, .N, .O, .P, .Q, .R, .S, .T, .U, .V, .W, .X, .Y, .Z, .Comma, .Period, .Unknown, .Shift, .Ctrl, .Alt, .Meta, .Caps_Lock, .Num_Lock, .Print_Screen, .Scroll_Lock, .Pause, .Menu, .F1, .F2, .F3, .F4, .F5, .F6, .F7, .F8, .F9, .F10, .F11, .F12, .Digit_0, .Digit_1, .Digit_2, .Digit_3, .Digit_4, .Digit_5, .Digit_6, .Digit_7, .Digit_8, .Digit_9, .Slash, .Backslash, .Semicolon, .Apostrophe, .Bracket_Left, .Bracket_Right, .Minus, .Equal, .Grave:
		if n.kind == .Menu_Bar && e.down {
			return menubar_key(ctx, n, e)
		}
		if n.kind == .Combo_Box && e.down && (e.code == .Up || e.code == .Down) {
			return combo_key(ctx, n, e)
		}
		if n.kind == .Number_Input && e.down && (e.code == .Up || e.code == .Down || e.code == .Page_Up || e.code == .Page_Down) {
			return number_key(ctx, n, e)
		}
		if n.kind == .Tree_View && e.down {
			return tree_key(ctx, n, e)
		}
		if is_text_edit_kind(n.kind) {
			return text_key(ctx, n, e)
		}
		if n.kind == .Stepper && e.down {
			return stepper_key(ctx, n, e)
		}
		if n.kind == .Text_Area {
			return ta_text_key(ctx, n, e)
		}
		if n.kind == .Scroll_Area && e.down {
			return scroll_key(ctx, n, e)
		}
		if n.kind == .Slider && e.down {
			return slider_key(ctx, n, e)
		}
		if (n.kind == .Tabs || n.kind == .Segmented) && e.down {
			return tabs_key(ctx, n, e)
		}
		if (n.kind == .List || n.kind == .Table) && e.down {
			return lt_key(ctx, n, e)
		}
		if n.kind == .Split_Pane && e.down {
			return split_key(ctx, n, e)
		}
	case .Tab, .None:
	}
	return false
}

