// Shortcut registry (U1): caller-registered chords matched in
// dispatch before focused-widget key handling. Storage lives in
// Config.shortcuts (borrowed slice, never grown); scoping is by
// focus subtree via Node_Handle roots. Menus display the chord
// text for an action id through shortcut_text_of.
package ui

// Shortcuts_Max caps the registry (caller storage is bounded by
// len(Config.shortcuts) anyway; registration past the cap fails).
SHORTCUTS_MAX :: 128

// Shortcut is one registry row: an exact chord (code + mods,
// equality matched) firing action (borrowed string). scope is
// the subtree root handle; the zero handle means global.
Shortcut :: struct {
	code:   Key_Code,
	mods:   Modifiers,
	action: string,
	scope:  Node_Handle,
}

// shortcut_register adds (code, mods, action) globally.
// Returns false for an uninitialised context, empty/full
// storage, an empty action, or code None/Unknown.
@(require_results)
shortcut_register :: proc(ctx: ^Context, code: Key_Code, mods: Modifiers, action: string) -> bool {
	return shortcut_register_scoped(ctx, code, mods, action, {})
}

// shortcut_register_scoped adds a chord scoped to root's subtree
// (zero root = global). Duplicate (code, mods, scope) replaces
// the action in place instead of growing the registry.
@(require_results)
shortcut_register_scoped :: proc(ctx: ^Context, code: Key_Code, mods: Modifiers, action: string, scope: Node_Handle) -> bool {
	if ctx == nil || !ctx.initialized || len(action) == 0 {
		return false
	}
	if code == .None || code == .Unknown {
		return false
	}
	if ctx.shortcut_n < len(ctx.shortcuts) && ctx.shortcut_n < SHORTCUTS_MAX {
		for i in 0..<ctx.shortcut_n {
			s := &ctx.shortcuts[i]
			if s.code == code && s.mods == mods && s.scope == scope {
				s.action = action
				return true
			}
		}
		ctx.shortcuts[ctx.shortcut_n] = Shortcut{code = code, mods = mods, action = action, scope = scope}
		ctx.shortcut_n += 1
		return true
	}
	return false
}

// shortcut_unregister removes every row for action. Returns the
// number removed. Scoped and global rows both match.
@(require_results)
shortcut_unregister :: proc(ctx: ^Context, action: string) -> int {
	if ctx == nil || !ctx.initialized || len(action) == 0 {
		return 0
	}
	n := 0
	i := 0
	for i < ctx.shortcut_n {
		if ctx.shortcuts[i].action == action {
			ctx.shortcut_n -= 1
			ctx.shortcuts[i] = ctx.shortcuts[ctx.shortcut_n]
			n += 1
			continue
		}
		i += 1
	}
	return n
}

// shortcut_count reports registered rows.
shortcut_count :: proc(ctx: ^Context) -> int {
	if ctx == nil || !ctx.initialized {
		return 0
	}
	return ctx.shortcut_n
}

// shortcut_try matches a key-down against the registry and, on
// a hit, latches the action as pending (read via
// shortcut_pending, cleared at commit). Scoped rows beat global
// rows; among scoped rows the deepest containing scope wins.
// While a text widget is focused, a plain chord (no modifiers)
// on a text-bearing code never fires: typing reaches the field.
shortcut_try :: proc(ctx: ^Context, e: Key) -> bool {
	if !e.down || ctx.shortcut_n <= 0 || e.code == .None || e.code == .Unknown {
		return false
	}
	mods := mods_of(e)
	focused_text := false
	if ctx.focus_idx >= 0 && node_ok(ctx, ctx.focus_idx, ctx.focus_gen) {
		fk := ctx.nodes[ctx.focus_idx].kind
		focused_text = is_text_edit_kind(fk) || fk == .Text_Area
	}
	if focused_text && mods == {} && is_text_bearing_code(e.code) {
		return false
	}
	best: i32 = -1
	best_depth: i32 = -1
	for i in 0..<ctx.shortcut_n {
		s := &ctx.shortcuts[i]
		if s.code != e.code || s.mods != mods {
			continue
		}
		if s.scope.index == 0 && s.scope.generation == 0 {
			if best < 0 {
				best = i32(i)
				best_depth = -1
			}
			continue
		}
		if ctx.focus_idx < 0 || !node_ok(ctx, ctx.focus_idx, ctx.focus_gen) {
			continue
		}
		si := i32(s.scope.index)
		if !node_ok(ctx, si, s.scope.generation) {
			continue
		}
		if !in_modal_subtree(ctx, ctx.focus_idx, si) {
			continue
		}
		d := subtree_depth(ctx, si)
		if d > best_depth {
			best = i32(i)
			best_depth = d
		}
	}
	if best < 0 {
		return false
	}
	ctx.pending_shortcut = ctx.shortcuts[best].action
	ctx.pending_shortcut_set = true
	return true
}

subtree_depth :: proc(ctx: ^Context, idx: i32) -> i32 {
	d: i32 = 0
	for p := ctx.nodes[idx].c_parent; p > 0; p = ctx.nodes[p].c_parent {
		d += 1
	}
	return d
}

// shortcut_pending returns the action latched by the last
// dispatch hit (valid until commit clears it). Read it right
// after dispatch, stage the side effect, apply after commit.
shortcut_pending :: proc(ctx: ^Context) -> (action: string, ok: bool) {
	if ctx == nil || !ctx.initialized || !ctx.pending_shortcut_set {
		return "", false
	}
	return ctx.pending_shortcut, true
}

// shortcut_text_of renders the chord text for action (first
// registration wins), e.g. "Ctrl+Shift+Z". Empty when unknown.
// Writes into buf and returns the string view of it.
shortcut_text_of :: proc(ctx: ^Context, action: string, buf: []u8) -> string {
	if ctx == nil || !ctx.initialized || len(action) == 0 || len(buf) == 0 {
		return ""
	}
	for i in 0..<ctx.shortcut_n {
		s := &ctx.shortcuts[i]
		if s.action != action {
			continue
		}
		n := 0
		put :: proc(buf: []u8, n_in: int, text: string) -> int {
			n := n_in
			for i in 0..<len(text) {
				if n >= len(buf) {
					return n
				}
				buf[n] = text[i]
				n += 1
			}
			return n
		}
		if .Ctrl in s.mods {
			n = put(buf, n, "Ctrl+")
		}
		if .Alt in s.mods {
			n = put(buf, n, "Alt+")
		}
		if .Shift in s.mods {
			n = put(buf, n, "Shift+")
		}
		if .Meta in s.mods {
			n = put(buf, n, "Meta+")
		}
		n = put(buf, n, key_name(s.code))
		return string(buf[:n])
	}
	return ""
}

// key_name is the display name of a key code for menus and
// shortcut_text_of (single letters/digits, F-keys, words).
key_name :: proc(code: Key_Code) -> string {
	#partial switch code {
	case .Escape:
		return "Esc"
	case .Enter:
		return "Enter"
	case .Space:
		return "Space"
	case .Tab:
		return "Tab"
	case .Backspace:
		return "Backspace"
	case .Delete:
		return "Delete"
	case .Insert:
		return "Insert"
	case .Home:
		return "Home"
	case .End:
		return "End"
	case .Page_Up:
		return "PageUp"
	case .Page_Down:
		return "PageDown"
	case .Left:
		return "Left"
	case .Right:
		return "Right"
	case .Up:
		return "Up"
	case .Down:
		return "Down"
	case .F1:
		return "F1"
	case .F2:
		return "F2"
	case .F3:
		return "F3"
	case .F4:
		return "F4"
	case .F5:
		return "F5"
	case .F6:
		return "F6"
	case .F7:
		return "F7"
	case .F8:
		return "F8"
	case .F9:
		return "F9"
	case .F10:
		return "F10"
	case .F11:
		return "F11"
	case .F12:
		return "F12"
	case .Comma:
		return ","
	case .Period:
		return "."
	case .Slash:
		return "/"
	case .Backslash:
		return "\\"
	case .Semicolon:
		return ";"
	case .Apostrophe:
		return "'"
	case .Bracket_Left:
		return "["
	case .Bracket_Right:
		return "]"
	case .Minus:
		return "-"
	case .Equal:
		return "="
	case .Grave:
		return "`"
	}
	c := int(code)
	if c >= int(Key_Code.A) && c <= int(Key_Code.Z) {
		return letter_names[c - int(Key_Code.A)]
	}
	if c >= int(Key_Code.Digit_0) && c <= int(Key_Code.Digit_9) {
		return digit_names[c - int(Key_Code.Digit_0)]
	}
	return ""
}

letter_names := [26]string{"A", "B", "C", "D", "E", "F", "G", "H", "I", "J", "K", "L", "M", "N", "O", "P", "Q", "R", "S", "T", "U", "V", "W", "X", "Y", "Z"}
digit_names := [10]string{"0", "1", "2", "3", "4", "5", "6", "7", "8", "9"}
