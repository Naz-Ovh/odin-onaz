// AT-SPI2 role/state/event mapping (M3, pure logic): every
// ui.A11y_Role maps to its AT-SPI Role integer and the
// interface set served on its object path, and every
// change-list entry maps to the org.a11y.atspi.Event.Object
// signal detail to emit. No OS/D-Bus calls (the bus server
// lives in a11y_linux.odin behind #+build linux), so this is
// unit-tested headlessly on every OS (a11y_atspi_map_test.odin).
// Role/state integers are the public AT-SPI2 values
// (atspi-types.h; cross-checked against PyGObject's Atspi
// enums and the live bus on this desktop).
package a11y

import ui "onaz:ui"

// AT-SPI Role integers (atspi-types.h, enum AtspiRole).
ATSPI_ROLE_INVALID :: 0
ATSPI_ROLE_PUSH_BUTTON :: 43
ATSPI_ROLE_CHECK_BOX :: 7
ATSPI_ROLE_RADIO_BUTTON :: 44
ATSPI_ROLE_LABEL :: 29
ATSPI_ROLE_LIST :: 31
ATSPI_ROLE_LIST_ITEM :: 32
ATSPI_ROLE_TABLE :: 55
ATSPI_ROLE_TABLE_CELL :: 56
ATSPI_ROLE_PAGE_TAB :: 37
ATSPI_ROLE_PAGE_TAB_LIST :: 38
ATSPI_ROLE_MENU :: 33
ATSPI_ROLE_MENU_ITEM :: 35
ATSPI_ROLE_SLIDER :: 51
ATSPI_ROLE_SPIN_BUTTON :: 52
ATSPI_ROLE_PROGRESS_BAR :: 42
ATSPI_ROLE_COMBO_BOX :: 11
ATSPI_ROLE_TEXT :: 61
ATSPI_ROLE_PASSWORD_TEXT :: 40
ATSPI_ROLE_SCROLL_PANE :: 49
ATSPI_ROLE_IMAGE :: 27
ATSPI_ROLE_SEPARATOR :: 50
ATSPI_ROLE_DIALOG :: 16
ATSPI_ROLE_TOOL_TIP :: 64
ATSPI_ROLE_WINDOW :: 69
ATSPI_ROLE_APPLICATION :: 75
ATSPI_ROLE_GROUPING :: 99
ATSPI_ROLE_PANEL :: 39
ATSPI_ROLE_LINK :: 88
ATSPI_ROLE_TABLE_ROW :: 90
ATSPI_ROLE_COLUMN_HEADER :: 10
ATSPI_ROLE_SWITCH :: 130
ATSPI_ROLE_TOGGLE_BUTTON :: 62
ATSPI_ROLE_TREE :: 65
ATSPI_ROLE_TREE_ITEM :: 91

// AT-SPI StateType integers (atspi-types.h, enum
// AtspiStateType). Only the states the snapshot can carry
// are named; the value is a bit in the StateSet map.
ATSPI_STATE_ACTIVE :: 1
ATSPI_STATE_CHECKED :: 4
ATSPI_STATE_COLLAPSED :: 5
ATSPI_STATE_EDITABLE :: 7
ATSPI_STATE_ENABLED :: 8
ATSPI_STATE_EXPANDABLE :: 9
ATSPI_STATE_EXPANDED :: 10
ATSPI_STATE_FOCUSABLE :: 11
ATSPI_STATE_FOCUSED :: 12
ATSPI_STATE_INDETERMINATE :: 32
ATSPI_STATE_MODAL :: 16
ATSPI_STATE_MULTI_LINE :: 17
ATSPI_STATE_PRESSED :: 20
ATSPI_STATE_READ_ONLY :: 43
ATSPI_STATE_REQUIRED :: 33
ATSPI_STATE_SELECTABLE :: 22
ATSPI_STATE_SELECTED :: 23
ATSPI_STATE_SENSITIVE :: 24
ATSPI_STATE_SINGLE_LINE :: 26
ATSPI_STATE_VISIBLE :: 30
ATSPI_STATE_DEFUNCT :: 6

// a11y_atspi_role maps a snapshot role to its AT-SPI Role.
@(require_results)
a11y_atspi_role :: proc(role: ui.A11y_Role) -> i32 {
	switch role {
	case .None:
		return ATSPI_ROLE_PANEL
	case .Window:
		return ATSPI_ROLE_WINDOW
	case .Group:
		return ATSPI_ROLE_GROUPING
	case .Button:
		return ATSPI_ROLE_PUSH_BUTTON
	case .Checkbox:
		return ATSPI_ROLE_CHECK_BOX
	case .Switch:
		return ATSPI_ROLE_TOGGLE_BUTTON
	case .Radio:
		return ATSPI_ROLE_RADIO_BUTTON
	case .Text_Field:
		return ATSPI_ROLE_TEXT
	case .Text_Area:
		return ATSPI_ROLE_TEXT
	case .Label:
		return ATSPI_ROLE_LABEL
	case .Link:
		return ATSPI_ROLE_LINK
	case .List:
		return ATSPI_ROLE_LIST
	case .List_Item:
		return ATSPI_ROLE_LIST_ITEM
	case .Table:
		return ATSPI_ROLE_TABLE
	case .Row:
		return ATSPI_ROLE_TABLE_ROW
	case .Cell:
		return ATSPI_ROLE_TABLE_CELL
	case .Column_Header:
		return ATSPI_ROLE_COLUMN_HEADER
	case .Tab_List:
		return ATSPI_ROLE_PAGE_TAB_LIST
	case .Tab:
		return ATSPI_ROLE_PAGE_TAB
	case .Menu:
		return ATSPI_ROLE_MENU
	case .Menu_Item:
		return ATSPI_ROLE_MENU_ITEM
	case .Slider:
		return ATSPI_ROLE_SLIDER
	case .Spin_Button:
		return ATSPI_ROLE_SPIN_BUTTON
	case .Progress_Bar:
		return ATSPI_ROLE_PROGRESS_BAR
	case .Combo_Box:
		return ATSPI_ROLE_COMBO_BOX
	case .Dialog:
		return ATSPI_ROLE_DIALOG
	case .Tooltip:
		return ATSPI_ROLE_TOOL_TIP
	case .Scroll_Area:
		return ATSPI_ROLE_SCROLL_PANE
	case .Image:
		return ATSPI_ROLE_IMAGE
	case .Separator:
		return ATSPI_ROLE_SEPARATOR
	case .Tree:
		return ATSPI_ROLE_TREE
	case .Tree_Item:
		return ATSPI_ROLE_TREE_ITEM
	}
	return ATSPI_ROLE_PANEL
}

// a11y_atspi_is_password reports whether a text node is a
// password field (role Password_Text, value hidden). The
// snapshot never carries the text value for passwords.
@(require_results)
a11y_atspi_is_password :: proc(e: ui.A11y_Node) -> bool {
	return (e.role == .Text_Field || e.role == .Text_Area) && !e.has_value_text &&
		len(e.value_text) == 0 && .Read_Only not_in e.states && e.kind == .Text_Field &&
		!a11y_atspi_text_editable(e)
}

// a11y_atspi_text_editable reports the Editable state bit:
// a text node with Set_Value available is editable.
@(require_results)
a11y_atspi_text_editable :: proc(e: ui.A11y_Node) -> bool {
	return (e.role == .Text_Field || e.role == .Text_Area) && .Set_Value in e.actions
}

// a11y_atspi_states collects the AT-SPI state integers for
// one snapshot entry into out (fixed cap; returns count).
// Hidden nodes are Defunct (AT-SPI has no Hidden state; the
// object path itself disappears with the next structure
// event, so Defunct marks only the stale interval).
@(require_results)
a11y_atspi_states :: proc(e: ui.A11y_Node, out: []i32) -> int {
	n := 0
	if .Hidden in e.states {
		if n < len(out) {
			out[n] = ATSPI_STATE_DEFUNCT
			n += 1
		}
		return n
	}
	push := proc(out: []i32, n: ^int, v: i32) {
		if n^ < len(out) {
			out[n^] = v
			n^ += 1
		}
	}
	push(out, &n, ATSPI_STATE_VISIBLE)
	if a11y_is_enabled_state(e) {
		push(out, &n, ATSPI_STATE_SENSITIVE)
		push(out, &n, ATSPI_STATE_ENABLED)
	}
	if .Focused in e.states {
		push(out, &n, ATSPI_STATE_FOCUSED)
		push(out, &n, ATSPI_STATE_ACTIVE)
	}
	if .Focusable in e.states {
		push(out, &n, ATSPI_STATE_FOCUSABLE)
	}
	if .Checked in e.states {
		push(out, &n, ATSPI_STATE_CHECKED)
	}
	if .Mixed in e.states || e.indeterminate {
		push(out, &n, ATSPI_STATE_INDETERMINATE)
	}
	if .Selected in e.states {
		push(out, &n, ATSPI_STATE_SELECTED)
	}
	if e.role == .List || e.role == .Tab_List || e.role == .Radio {
		push(out, &n, ATSPI_STATE_SELECTABLE)
	}
	if .Expanded in e.states {
		push(out, &n, ATSPI_STATE_EXPANDED)
	} else if a11y_atspi_expandable(e) {
		push(out, &n, ATSPI_STATE_COLLAPSED)
	}
	if a11y_atspi_expandable(e) {
		push(out, &n, ATSPI_STATE_EXPANDABLE)
	}
	if .Pressed in e.states {
		push(out, &n, ATSPI_STATE_PRESSED)
	}
	if .Modal in e.states {
		push(out, &n, ATSPI_STATE_MODAL)
	}
	if .Read_Only in e.states {
		push(out, &n, ATSPI_STATE_READ_ONLY)
	}
	if a11y_atspi_text_editable(e) {
		push(out, &n, ATSPI_STATE_EDITABLE)
	}
	if e.role == .Text_Area {
		push(out, &n, ATSPI_STATE_MULTI_LINE)
	}
	if e.role == .Text_Field {
		push(out, &n, ATSPI_STATE_SINGLE_LINE)
	}
	if .Required in e.states {
		push(out, &n, ATSPI_STATE_REQUIRED)
	}
	return n
}

// a11y_atspi_expandable reports COLLAPSED/EXPANDED+EXPANDABLE
// applicability (menus, menu items, combo boxes).
@(require_results)
a11y_atspi_expandable :: proc(e: ui.A11y_Node) -> bool {
	return e.role == .Menu || e.role == .Menu_Item || e.role == .Combo_Box ||
		.Expand in e.actions
}

// A11y_Atspi_Servers lists which AT-SPI interfaces a node's
// object path serves (beyond the always-present Accessible,
// Component and D-Bus boilerplate).
A11y_Atspi_Servers :: bit_set[enum { Action, Value, Text, Selection }; u8]

// a11y_atspi_servers decides the interface set from role and
// action bits.
@(require_results)
a11y_atspi_servers :: proc(e: ui.A11y_Node) -> A11y_Atspi_Servers {
	s: A11y_Atspi_Servers = {}
	if .Press in e.actions || .Toggle in e.actions {
		s += {.Action}
	}
	if .Set_Value in e.actions {
		s += {.Value}
		if e.role == .Text_Field || e.role == .Text_Area {
			s += {.Text}
		}
		if e.role == .List || e.role == .Table || e.role == .Tab_List {
			s += {.Selection}
		}
	}
	#partial switch e.role {
	case .Slider, .Spin_Button, .Progress_Bar:
		s += {.Value}
	case .List, .Table, .Tab_List:
		s += {.Selection}
	case .Text_Area:
		s += {.Text}
	}
	return s
}

// a11y_atspi_action_names lists the AT-SPI action names for
// an entry (at most 4; returns count written to out).
@(require_results)
a11y_atspi_action_names :: proc(e: ui.A11y_Node, out: []string) -> int {
	n := 0
	if .Press in e.actions && n < len(out) {
		out[n] = "click"
		n += 1
	}
	if .Toggle in e.actions && n < len(out) {
		out[n] = "toggle"
		n += 1
	}
	if .Expand in e.actions && n < len(out) {
		out[n] = "expand"
		n += 1
	}
	if .Set_Value in e.actions && n < len(out) {
		out[n] = "setValue"
		n += 1
	}
	return n
}

// A11y_Atspi_EventKind classifies one change entry for
// org.a11y.atspi.Event.Object emission.
A11y_Atspi_EventKind :: enum {
	None,
	Children_Changed,
	State_Changed,
	Name_Changed,
	Value_Changed,
	Text_Changed,
	Property_Changed,
}

// a11y_atspi_events_for maps a change entry to the AT-SPI
// event kind (the backend formats detail1/detail2/any_data).
@(require_results)
a11y_atspi_events_for :: proc(ch: ui.A11y_Change, e: ui.A11y_Node) -> A11y_Atspi_EventKind {
	switch ch.kind {
	case .Added:
		return .Children_Changed
	case .Removed:
		return .Children_Changed
	case .Changed:
		if .Checked in e.states || .Mixed in e.states || .Selected in e.states ||
		   .Expanded in e.states || .Disabled in e.states {
			return .State_Changed
		}
		if e.role == .Text_Field || e.role == .Text_Area {
			return .Text_Changed
		}
		if e.has_value_num || e.has_value_text {
			return .Value_Changed
		}
		return .Name_Changed
	}
	return .None
}

// a11y_atspi_detail returns the (detail1) child index for a
// Children_Changed event: the added/removed child's index
// among its siblings, or -1 when unknown (mid-change).
@(require_results)
a11y_atspi_children_detail :: proc(snap: []ui.A11y_Node, id: ui.A11y_Id) -> i32 {
	idx := a11y_child_index(snap, id)
	if idx < 0 {
		return -1
	}
	return i32(idx)
}
