// NSAccessibility role/action mapping (M3, pure logic):
// every ui.A11y_Role maps to its AppKit accessibility role
// string and the action names its element exposes. No OS
// calls (the NSView glue lives in a11y_darwin.odin behind
// #+build darwin), so this is unit-tested headlessly on
// every OS (a11y_ns_map_test.odin). Role strings are the
// public NSAccessibility* values (NSAccessibility.h);
// NSAccessibilityFocusedUIElementChangedNotification etc. are
// posted by the darwin backend.
package a11y

import ui "onaz:ui"

// NSAccessibility role strings.
NS_ROLE_BUTTON :: "AXButton"
NS_ROLE_CHECKBOX :: "AXCheckBox"
NS_ROLE_RADIO_BUTTON :: "AXRadioButton"
NS_ROLE_TEXT_FIELD :: "AXTextField"
NS_ROLE_STATIC_TEXT :: "AXStaticText"
NS_ROLE_GROUP :: "AXGroup"
NS_ROLE_WINDOW :: "AXWindow"
NS_ROLE_IMAGE :: "AXImage"
NS_ROLE_LINK :: "AXLink"
NS_ROLE_LIST :: "AXList"
NS_ROLE_ROW :: "AXRow"
NS_ROLE_CELL :: "AXCell"
NS_ROLE_COLUMN_HEADER :: "AXColumnHeader"
NS_ROLE_TAB :: "AXTab"
NS_ROLE_TAB_GROUP :: "AXTabGroup"
NS_ROLE_MENU :: "AXMenu"
NS_ROLE_MENU_ITEM :: "AXMenuItem"
NS_ROLE_SLIDER :: "AXSlider"
NS_ROLE_INCREMENTOR :: "AXIncrementor"
NS_ROLE_PROGRESS_INDICATOR :: "AXProgressIndicator"
NS_ROLE_POP_UP_BUTTON :: "AXPopUpButton"
NS_ROLE_DIALOG :: "AXWindow"
NS_ROLE_SPLIT_GROUP :: "AXSplitGroup"
NS_ROLE_SCROLL_AREA :: "AXScrollArea"
NS_ROLE_SEPARATOR :: "AXSeparator"
NS_ROLE_UNKNOWN :: "AXUnknown"

// NSAccessibility action names.
NS_ACTION_PRESS :: "AXPress"
NS_ACTION_PICK :: "AXPick"
NS_ACTION_CONFIRM :: "AXConfirm"
NS_ACTION_SHOW_MENU :: "AXShowMenu"
NS_ACTION_SET_VALUE :: "AXSetValue"
NS_ACTION_RAISE :: "AXRaise"

// a11y_ns_role maps a snapshot role to its NSAccessibility
// role string.
@(require_results)
a11y_ns_role :: proc(role: ui.A11y_Role) -> string {
	switch role {
	case .None:
		return NS_ROLE_UNKNOWN
	case .Window:
		return NS_ROLE_WINDOW
	case .Group:
		return NS_ROLE_GROUP
	case .Button:
		return NS_ROLE_BUTTON
	case .Checkbox:
		return NS_ROLE_CHECKBOX
	case .Switch:
		return NS_ROLE_CHECKBOX
	case .Radio:
		return NS_ROLE_RADIO_BUTTON
	case .Text_Field, .Text_Area:
		return NS_ROLE_TEXT_FIELD
	case .Label:
		return NS_ROLE_STATIC_TEXT
	case .Link:
		return NS_ROLE_LINK
	case .List:
		return NS_ROLE_LIST
	case .List_Item:
		return NS_ROLE_ROW
	case .Table:
		return NS_ROLE_GROUP
	case .Row:
		return NS_ROLE_ROW
	case .Cell:
		return NS_ROLE_CELL
	case .Column_Header:
		return NS_ROLE_COLUMN_HEADER
	case .Tab_List:
		return NS_ROLE_TAB_GROUP
	case .Tab:
		return NS_ROLE_TAB
	case .Menu:
		return NS_ROLE_MENU
	case .Menu_Item:
		return NS_ROLE_MENU_ITEM
	case .Slider:
		return NS_ROLE_SLIDER
	case .Spin_Button:
		return NS_ROLE_INCREMENTOR
	case .Progress_Bar:
		return NS_ROLE_PROGRESS_INDICATOR
	case .Combo_Box:
		return NS_ROLE_POP_UP_BUTTON
	case .Dialog:
		return NS_ROLE_DIALOG
	case .Tooltip:
		return NS_ROLE_UNKNOWN
	case .Scroll_Area:
		return NS_ROLE_SCROLL_AREA
	case .Image:
		return NS_ROLE_IMAGE
	case .Separator:
		return NS_ROLE_SEPARATOR
	case .Tree:
		return NS_ROLE_LIST
	case .Tree_Item:
		return NS_ROLE_ROW
	}
	return NS_ROLE_UNKNOWN
}

// a11y_ns_actions lists the NSAccessibility action names
// for an entry (at most 4; AXPress only when Press is
// invocable, AXRaise always for focusable content).
@(require_results)
a11y_ns_actions :: proc(e: ui.A11y_Node, out: []string) -> int {
	n := 0
	if .Press in e.actions && n < len(out) {
		out[n] = NS_ACTION_PRESS
		n += 1
	}
	if .Expand in e.actions && n < len(out) {
		out[n] = NS_ACTION_SHOW_MENU
		n += 1
	}
	if .Set_Value in e.actions && n < len(out) {
		out[n] = NS_ACTION_SET_VALUE
		n += 1
	}
	if (.Focusable in e.states || .Focused in e.states) && n < len(out) {
		out[n] = NS_ACTION_RAISE
		n += 1
	}
	return n
}

// a11y_ns_value_text returns the accessibility value string
// for an entry (text value, else formatted number, else "").
// Password fields report "" (the snapshot hides them).
@(require_results)
a11y_ns_value_text :: proc(e: ui.A11y_Node, buf: []u8) -> string {
	if e.has_value_text {
		return e.value_text
	}
	if !e.has_value_num {
		return ""
	}
	// Integer-like values print without a fraction so VoiceOver
	// reads "50 percent" rather than "50.000000".
	v := e.value_num
	if v == f32(i32(v)) && v >= -1000000 && v <= 1000000 {
		return itoa_i64(buf, i64(i32(v)))
	}
	return ftoa_short(buf, f64(v))
}

// itoa_i64 formats v decimal into buf (truncation-safe: a
// short buffer yields a truncated prefix, never an overflow).
@(private, require_results)
itoa_i64 :: proc(buf: []u8, v: i64) -> string {
	if len(buf) == 0 {
		return ""
	}
	neg := v < 0
	uv := u64(v)
	if neg {
		uv = u64(-(v + 1)) + 1
	}
	tmp: [20]u8
	n := 0
	if uv == 0 {
		tmp[0] = '0'
		n = 1
	} else {
		for uv > 0 && n < len(tmp) {
			tmp[n] = '0' + u8(uv % 10)
			uv /= 10
			n += 1
		}
	}
	out := 0
	if neg && out < len(buf) {
		buf[out] = '-'
		out += 1
	}
	for i := n - 1; i >= 0 && out < len(buf); i -= 1 {
		buf[out] = tmp[i]
		out += 1
	}
	return string(buf[:out])
}

// ftoa_short formats v with up to 3 fractional digits into
// buf (zero-cost rounding, never scientific notation: screen
// readers read the digits better than an exponent).
@(private, require_results)
ftoa_short :: proc(buf: []u8, v: f64) -> string {
	if len(buf) == 0 {
		return ""
	}
	neg := v < 0
	av := v
	if neg {
		av = -v
	}
	scaled := i64(av * 1000 + 0.5)
	int_part := scaled / 1000
	frac := scaled % 1000
	whole := itoa_i64(buf, i64(int_part))
	if frac == 0 {
		if neg && len(whole) > 0 && whole[0] != '-' {
			// Re-emit with the sign: itoa of a non-negative
			// part dropped it for v in (-1, 0).
			s := itoa_i64(buf, -i64(int_part))
			return s
		}
		return whole
	}
	// Append .ddd (trimming trailing zeros) after the whole
	// part; buf already holds whole, continue in place.
	pos := len(whole)
	if pos >= len(buf) {
		return whole
	}
	buf[pos] = '.'
	pos += 1
	digits: [3]u8
	digits[0] = '0' + u8(frac / 100 % 10)
	digits[1] = '0' + u8(frac / 10 % 10)
	digits[2] = '0' + u8(frac % 10)
	last := 3
	for last > 0 && digits[last - 1] == '0' {
		last -= 1
	}
	for i in 0..<last {
		if pos < len(buf) {
			buf[pos] = digits[i]
			pos += 1
		}
	}
	return string(buf[:pos])
}

// a11y_ns_is_focused reports the accessibility-focused bit.
@(require_results)
a11y_ns_is_focused :: proc(e: ui.A11y_Node) -> bool {
	return .Focused in e.states
}

// A11y_Ns_EventKind classifies one change entry for
// NSAccessibility notification posting.
A11y_Ns_EventKind :: enum {
	None,
	Children_Changed,
	Value_Changed,
	Focused_Changed,
	Selected_Changed,
}

// a11y_ns_events_for maps a change entry to its notification
// kind (attribute-changed vs focused-element vs children).
@(require_results)
a11y_ns_events_for :: proc(ch: ui.A11y_Change, e: ui.A11y_Node) -> A11y_Ns_EventKind {
	switch ch.kind {
	case .Added, .Removed:
		return .Children_Changed
	case .Changed:
		if .Selected in e.states && (e.role == .Tab || e.role == .List_Item) {
			return .Selected_Changed
		}
		if e.has_value_text || e.has_value_num {
			return .Value_Changed
		}
		return .None
	}
	return .None
}
