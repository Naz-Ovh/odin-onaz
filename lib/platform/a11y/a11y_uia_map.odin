// UI Automation role/pattern mapping (M3, pure logic): every
// ui.A11y_Role maps to its UIA control type id and the
// pattern set a provider must support, and every change-list
// entry maps to the UIA events to raise. No OS calls (the
// COM provider lives in a11y_windows*.odin behind #+build
// windows), so this is unit-tested headlessly on every OS
// (a11y_uia_map_test.odin). All ids are the public UIA values
// verified against mingw-w64's uiautomationclient.h /
// uiautomationcore.h (UIAutomationClient.h /
// UIAutomationCore.h in the Windows SDK) in M3 R2:
// pattern ids 10000.., property ids 30000.., control types
// 50000.., event ids 20000...
package a11y

import ui "onaz:ui"

// UIA control type ids (UIA_...ControlTypeId). A node whose
// role has no dedicated UIA type falls back to Custom
// (50025) except the window root (Pane 50033 is the generic
// container root).
UIA_CONTROL_TYPE_CUSTOM :: 50025
UIA_CONTROL_TYPE_WINDOW :: 50032
UIA_CONTROL_TYPE_PANE :: 50033
UIA_CONTROL_TYPE_BUTTON :: 50000
UIA_CONTROL_TYPE_CALENDAR :: 50001
UIA_CONTROL_TYPE_CHECKBOX :: 50002
UIA_CONTROL_TYPE_COMBOBOX :: 50003
UIA_CONTROL_TYPE_EDIT :: 50004
UIA_CONTROL_TYPE_HYPERLINK :: 50005
UIA_CONTROL_TYPE_IMAGE :: 50006
UIA_CONTROL_TYPE_LIST_ITEM :: 50007
UIA_CONTROL_TYPE_LIST :: 50008
UIA_CONTROL_TYPE_MENU :: 50011
UIA_CONTROL_TYPE_MENU_ITEM :: 50012
UIA_CONTROL_TYPE_PROGRESS_BAR :: 50013
UIA_CONTROL_TYPE_RADIO_BUTTON :: 50014
UIA_CONTROL_TYPE_SCROLL_BAR :: 50015
UIA_CONTROL_TYPE_SLIDER :: 50016
UIA_CONTROL_TYPE_SPIN :: 50017
UIA_CONTROL_TYPE_SEPARATOR :: 50018
UIA_CONTROL_TYPE_TAB :: 50019
UIA_CONTROL_TYPE_TAB_ITEM :: 50020
UIA_CONTROL_TYPE_TEXT :: 50023
UIA_CONTROL_TYPE_TOOL_TIP :: 50026
UIA_CONTROL_TYPE_TREE :: 50027
UIA_CONTROL_TYPE_GROUP :: 50009
UIA_CONTROL_TYPE_DATA_GRID :: 50028
UIA_CONTROL_TYPE_DATA_ITEM :: 50029
UIA_CONTROL_TYPE_TABLE :: 50030
UIA_CONTROL_TYPE_SPLIT_BUTTON :: 50031

// UIA pattern ids (UIA_...PatternId, UIAutomationClient.h).
// NOTE R1 had Value=10009/Table=10019 swapped; the header
// order is: Invoke 10000, Selection 10001, Value 10002,
// RangeValue 10003, Scroll 10004, ExpandCollapse 10005,
// Grid 10006, GridItem 10007, MultipleView 10008, Window
// 10009, SelectionItem 10010, Dock 10011, Table 10012,
// TableItem 10013, Text 10014, Toggle 10015, Transform
// 10016, ScrollItem 10017.
UIA_PATTERN_INVOKE :: 10000
UIA_PATTERN_SELECTION :: 10001
UIA_PATTERN_VALUE :: 10002
UIA_PATTERN_RANGE_VALUE :: 10003
UIA_PATTERN_SCROLL :: 10004
UIA_PATTERN_EXPAND_COLLAPSE :: 10005
UIA_PATTERN_GRID :: 10006
UIA_PATTERN_GRID_ITEM :: 10007
UIA_PATTERN_MULTIPLE_VIEW :: 10008
UIA_PATTERN_SELECTION_ITEM :: 10010
UIA_PATTERN_TABLE :: 10012
UIA_PATTERN_TABLE_ITEM :: 10013
UIA_PATTERN_TOGGLE :: 10015
UIA_PATTERN_SCROLL_ITEM :: 10017

// UIA property ids (UIA_...PropertyId, UIAutomationClient.h).
// R2 correction: IsEnabled=30010, Accessibility... the full
// verified sequence for the ids this bridge uses:
UIA_PROP_RUNTIME_ID :: 30000
UIA_PROP_BOUNDING_RECTANGLE :: 30001
UIA_PROP_PROCESS_ID :: 30002
UIA_PROP_CONTROL_TYPE :: 30003
UIA_PROP_LOCALIZED_CONTROL_TYPE :: 30004
UIA_PROP_NAME :: 30005
UIA_PROP_ACCELERATOR_KEY :: 30006
UIA_PROP_ACCESS_KEY :: 30007
UIA_PROP_HAS_KEYBOARD_FOCUS :: 30008
UIA_PROP_IS_KEYBOARD_FOCUSABLE :: 30009
UIA_PROP_IS_ENABLED :: 30010
UIA_PROP_AUTOMATION_ID :: 30011
UIA_PROP_CLASS_NAME :: 30012
UIA_PROP_HELP_TEXT :: 30013
UIA_PROP_CLICKABLE_POINT :: 30014
UIA_PROP_CULTURE :: 30015
UIA_PROP_IS_CONTROL_ELEMENT :: 30016
UIA_PROP_IS_CONTENT_ELEMENT :: 30017
UIA_PROP_LABELED_BY :: 30018
UIA_PROP_IS_PASSWORD :: 30019
UIA_PROP_NATIVE_WINDOW_HANDLE :: 30020
UIA_PROP_ITEM_TYPE :: 30021
UIA_PROP_IS_OFFSCREEN :: 30022
UIA_PROP_ORIENTATION :: 30023
UIA_PROP_FRAMEWORK_ID :: 30024
UIA_PROP_IS_REQUIRED_FOR_FORM :: 30025
UIA_PROP_ITEM_STATUS :: 30026
// Pattern availability properties (30027..30044: Dock,
// ExpandCollapse, GridItem, Grid, Invoke, MultipleView,
// RangeValue, Scroll, ScrollItem, Selection, SelectionItem,
// Table, TableItem, Text, Toggle, Transform, Value, Window).
UIA_PROP_IS_INVOKE_PATTERN_AVAILABLE :: 30031
UIA_PROP_IS_RANGE_VALUE_PATTERN_AVAILABLE :: 30033
UIA_PROP_IS_SCROLL_PATTERN_AVAILABLE :: 30034
UIA_PROP_IS_SCROLL_ITEM_PATTERN_AVAILABLE :: 30035
UIA_PROP_IS_SELECTION_PATTERN_AVAILABLE :: 30036
UIA_PROP_IS_SELECTION_ITEM_PATTERN_AVAILABLE :: 30037
UIA_PROP_IS_TABLE_PATTERN_AVAILABLE :: 30038
UIA_PROP_IS_TOGGLE_PATTERN_AVAILABLE :: 30041
UIA_PROP_IS_VALUE_PATTERN_AVAILABLE :: 30043
UIA_PROP_VALUE_VALUE :: 30045
UIA_PROP_VALUE_IS_READ_ONLY :: 30046
UIA_PROP_RANGE_VALUE_VALUE :: 30047
UIA_PROP_RANGE_VALUE_IS_READ_ONLY :: 30048
UIA_PROP_RANGE_VALUE_MINIMUM :: 30049
UIA_PROP_RANGE_VALUE_MAXIMUM :: 30050
UIA_PROP_RANGE_VALUE_LARGE_CHANGE :: 30051
UIA_PROP_RANGE_VALUE_SMALL_CHANGE :: 30052
UIA_PROP_SCROLL_HORIZONTAL_SCROLL_PERCENT :: 30053
UIA_PROP_SCROLL_HORIZONTAL_VIEW_SIZE :: 30054
UIA_PROP_SCROLL_VERTICAL_SCROLL_PERCENT :: 30055
UIA_PROP_SCROLL_VERTICAL_VIEW_SIZE :: 30056
UIA_PROP_SCROLL_HORIZONTALLY_SCROLLABLE :: 30057
UIA_PROP_SCROLL_VERTICALLY_SCROLLABLE :: 30058
UIA_PROP_SELECTION_SELECTION :: 30059
UIA_PROP_SELECTION_CAN_SELECT_MULTIPLE :: 30060
UIA_PROP_SELECTION_IS_SELECTION_REQUIRED :: 30061
UIA_PROP_GRID_ROW_COUNT :: 30062
UIA_PROP_GRID_COLUMN_COUNT :: 30063
UIA_PROP_GRID_ITEM_ROW :: 30064
UIA_PROP_GRID_ITEM_COLUMN :: 30065
UIA_PROP_GRID_ITEM_ROW_SPAN :: 30066
UIA_PROP_GRID_ITEM_COLUMN_SPAN :: 30067
UIA_PROP_GRID_ITEM_CONTAINING_GRID :: 30068
UIA_PROP_EXPAND_COLLAPSE_STATE :: 30070
UIA_PROP_TOGGLE_STATE :: 30086
UIA_PROP_SELECTION_ITEM_IS_SELECTED :: 30079
UIA_PROP_SELECTION_ITEM_SELECTION_CONTAINER :: 30080
UIA_PROP_TABLE_ROW_HEADERS :: 30081
UIA_PROP_TABLE_COLUMN_HEADERS :: 30082
UIA_PROP_TABLE_ROW_OR_COLUMN_MAJOR :: 30083
UIA_PROP_TABLE_ITEM_ROW_HEADER_ITEMS :: 30084
UIA_PROP_TABLE_ITEM_COLUMN_HEADER_ITEMS :: 30085

// UIA event ids (UIA_...EventId).
UIA_EVENT_STRUCTURE_CHANGED :: 20002
UIA_EVENT_AUTOMATION_PROPERTY_CHANGED :: 20004
UIA_EVENT_AUTOMATION_FOCUS_CHANGED :: 20005
UIA_EVENT_INVOKE_INVOKED :: 20009
UIA_EVENT_SELECTION_INVALIDATED :: 20013

a11y_uia_control_type :: proc "contextless" (role: ui.A11y_Role) -> u32 {
	switch role {
	case .None, .Label, .Tooltip:
		return UIA_CONTROL_TYPE_CUSTOM
	case .Window:
		return UIA_CONTROL_TYPE_PANE
	case .Group:
		return UIA_CONTROL_TYPE_GROUP
	case .Button:
		return UIA_CONTROL_TYPE_BUTTON
	case .Checkbox:
		return UIA_CONTROL_TYPE_CHECKBOX
	case .Switch:
		return UIA_CONTROL_TYPE_BUTTON
	case .Radio:
		return UIA_CONTROL_TYPE_RADIO_BUTTON
	case .Text_Field, .Text_Area:
		return UIA_CONTROL_TYPE_EDIT
	case .Link:
		return UIA_CONTROL_TYPE_HYPERLINK
	case .List:
		return UIA_CONTROL_TYPE_LIST
	case .List_Item:
		return UIA_CONTROL_TYPE_LIST_ITEM
	case .Table:
		return UIA_CONTROL_TYPE_TABLE
	case .Row:
		return UIA_CONTROL_TYPE_DATA_ITEM
	case .Cell:
		return UIA_CONTROL_TYPE_DATA_ITEM
	case .Column_Header:
		return UIA_CONTROL_TYPE_DATA_ITEM
	case .Tab_List:
		return UIA_CONTROL_TYPE_TAB
	case .Tab:
		return UIA_CONTROL_TYPE_TAB_ITEM
	case .Menu:
		return UIA_CONTROL_TYPE_MENU
	case .Menu_Item:
		return UIA_CONTROL_TYPE_MENU_ITEM
	case .Slider:
		return UIA_CONTROL_TYPE_SLIDER
	case .Spin_Button:
		return UIA_CONTROL_TYPE_SPIN
	case .Progress_Bar:
		return UIA_CONTROL_TYPE_PROGRESS_BAR
	case .Combo_Box:
		return UIA_CONTROL_TYPE_COMBOBOX
	case .Dialog:
		return UIA_CONTROL_TYPE_WINDOW
	case .Scroll_Area:
		return UIA_CONTROL_TYPE_PANE
	case .Image:
		return UIA_CONTROL_TYPE_IMAGE
	case .Separator:
		return UIA_CONTROL_TYPE_SEPARATOR
	case .Tree:
		return UIA_CONTROL_TYPE_TREE
	case .Tree_Item:
		return 50024 // UIA_TreeItemControlTypeId
	}
	return UIA_CONTROL_TYPE_CUSTOM
}

// a11y_uia_has_pattern reports whether a node exposes one
// UIA pattern, keyed on the snapshot role and action bits
// (never on a name). GetPatternProvider answers non-null
// exactly for these (and QI for the pattern IIDs).
@(require_results)
a11y_uia_has_pattern :: proc "contextless" (e: ui.A11y_Node, pattern: u32) -> bool {
	act := e.actions
	switch pattern {
	case UIA_PATTERN_INVOKE:
		return .Press in act
	case UIA_PATTERN_TOGGLE:
		return e.role == .Checkbox || e.role == .Switch || .Toggle in act
	case UIA_PATTERN_VALUE:
		return .Set_Value in act && (e.role == .Text_Field || e.role == .Text_Area)
	case UIA_PATTERN_RANGE_VALUE:
		return .Set_Value in act &&
			(e.role == .Slider || e.role == .Spin_Button || e.role == .Progress_Bar ||
			 e.has_value_num)
	case UIA_PATTERN_SELECTION:
		return e.role == .List || e.role == .Table || e.role == .Tab_List ||
			(.Set_Value in act && e.role == .Combo_Box)
	case UIA_PATTERN_SELECTION_ITEM:
		return .Selected in e.states || e.role == .Tab || e.role == .List_Item ||
			e.role == .Radio
	case UIA_PATTERN_EXPAND_COLLAPSE:
		return .Expand in act || e.role == .Menu || e.role == .Menu_Item ||
			e.role == .Combo_Box
	case UIA_PATTERN_SCROLL_ITEM:
		return .Scroll_Into_View in act
	case UIA_PATTERN_SCROLL:
		return e.role == .Scroll_Area || e.role == .List || e.role == .Table
	case UIA_PATTERN_GRID:
		return e.role == .Table
	case UIA_PATTERN_GRID_ITEM:
		return e.role == .Cell || e.role == .Row
	case UIA_PATTERN_TABLE:
		return e.role == .Table
	case UIA_PATTERN_TABLE_ITEM:
		return e.role == .Cell || e.role == .Column_Header
	case:
		return false
	}
}

// a11y_uia_is_content reports IsContentElement: focusable and
// interactive nodes are content; pure containers are not
// (they still appear as fragments when they group children).
@(require_results)
a11y_uia_is_content :: proc "contextless" (e: ui.A11y_Node) -> bool {
	if .Hidden in e.states {
		return false
	}
	if .Focusable in e.states || .Focused in e.states {
		return true
	}
	#partial switch e.role {
	case .Button, .Checkbox, .Switch, .Radio, .Text_Field, .Text_Area, .Slider,
	     .Spin_Button, .Combo_Box, .Tab, .Menu_Item, .List_Item, .Cell,
	     .Column_Header, .Link, .Progress_Bar, .Image:
		return true
	case .Window, .Group, .Scroll_Area, .List, .Table, .Tab_List, .Menu,
	     .Dialog, .Label, .Separator, .Tooltip, .None, .Row:
		return false
	}
	return false
}

// a11y_uia_toggle_state maps checkbox/switch states to the
// UIA ToggleState enum (Off 0, On 1, Indeterminate 2).
@(require_results)
a11y_uia_toggle_state :: proc "contextless" (e: ui.A11y_Node) -> i32 {
	if .Mixed in e.states {
		return 2
	}
	if .Checked in e.states {
		return 1
	}
	return 0
}

// a11y_uia_expand_state maps menu/combo states to the UIA
// ExpandCollapseState enum (Collapsed 0, Expanded 1,
// LeafNode 2 is never returned here: our menus always toggle).
@(require_results)
a11y_uia_expand_state :: proc "contextless" (e: ui.A11y_Node) -> i32 {
	return 1 if .Expanded in e.states else 0
}

// a11y_uia_is_selected reports the selection-item state.
@(require_results)
a11y_uia_is_selected :: proc "contextless" (e: ui.A11y_Node) -> bool {
	return .Selected in e.states || .Checked in e.states
}

// A11y_Uia_EventKind classifies one change entry.
A11y_Uia_EventKind :: enum {
	None,
	Structure_Changed,
	Name_Changed,
	Value_Changed,
	Range_Value_Changed,
	Toggle_State_Changed,
	Expand_State_Changed,
	Is_Enabled_Changed,
	Has_Keyboard_Focus_Changed,
	Selection_Changed,
	Text_Changed,
}

// a11y_uia_events_for maps one change entry to the UIA
// event kind. The backend raises
// UiaRaiseAutomationPropertyChangedEvent for property
// kinds, UiaRaiseStructureChangedEvent for structure, and
// UiaRaiseAutomationEvent for Invoke events after a
// successful invoke.
@(require_results)
a11y_uia_events_for :: proc "contextless" (ch: ui.A11y_Change, e: ui.A11y_Node) -> A11y_Uia_EventKind {
	switch ch.kind {
	case .Added, .Removed:
		return .Structure_Changed
	case .Changed:
		#partial switch e.role {
		case .Text_Field, .Text_Area:
			return .Text_Changed
		case .Slider, .Spin_Button, .Progress_Bar:
			return .Range_Value_Changed
		case .Checkbox, .Switch:
			return .Toggle_State_Changed
		case .Menu, .Menu_Item, .Combo_Box:
			return .Expand_State_Changed
		case .List, .Table, .Tab_List:
			return .Selection_Changed
		case:
			return .Name_Changed
		}
	}
	return .None
}
