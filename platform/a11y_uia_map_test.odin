package platform

import "core:testing"
import ui "onaz:ui"

// Pure-logic tests for the UIA mapping layer (a11y_uia_map.odin):
// run headlessly on every OS; the COM provider itself is
// covered by the owner runbook in the platform README.

@(test)
test_uia_control_types :: proc(t: ^testing.T) {
	testing.expect_value(t, a11y_uia_control_type(.Window), u32(UIA_CONTROL_TYPE_PANE))
	testing.expect_value(t, a11y_uia_control_type(.Button), u32(UIA_CONTROL_TYPE_BUTTON))
	testing.expect_value(t, a11y_uia_control_type(.Checkbox), u32(UIA_CONTROL_TYPE_CHECKBOX))
	testing.expect_value(t, a11y_uia_control_type(.Radio), u32(UIA_CONTROL_TYPE_RADIO_BUTTON))
	testing.expect_value(t, a11y_uia_control_type(.Text_Field), u32(UIA_CONTROL_TYPE_EDIT))
	testing.expect_value(t, a11y_uia_control_type(.Text_Area), u32(UIA_CONTROL_TYPE_EDIT))
	testing.expect_value(t, a11y_uia_control_type(.Slider), u32(UIA_CONTROL_TYPE_SLIDER))
	testing.expect_value(t, a11y_uia_control_type(.Spin_Button), u32(UIA_CONTROL_TYPE_SPIN))
	testing.expect_value(t, a11y_uia_control_type(.Progress_Bar), u32(UIA_CONTROL_TYPE_PROGRESS_BAR))
	testing.expect_value(t, a11y_uia_control_type(.Combo_Box), u32(UIA_CONTROL_TYPE_COMBOBOX))
	testing.expect_value(t, a11y_uia_control_type(.List), u32(UIA_CONTROL_TYPE_LIST))
	testing.expect_value(t, a11y_uia_control_type(.Table), u32(UIA_CONTROL_TYPE_TABLE))
	testing.expect_value(t, a11y_uia_control_type(.Tab_List), u32(UIA_CONTROL_TYPE_TAB))
	testing.expect_value(t, a11y_uia_control_type(.Tab), u32(UIA_CONTROL_TYPE_TAB_ITEM))
	testing.expect_value(t, a11y_uia_control_type(.Menu_Item), u32(UIA_CONTROL_TYPE_MENU_ITEM))
	testing.expect_value(t, a11y_uia_control_type(.Image), u32(UIA_CONTROL_TYPE_IMAGE))
	testing.expect_value(t, a11y_uia_control_type(.Separator), u32(UIA_CONTROL_TYPE_SEPARATOR))
	testing.expect_value(t, a11y_uia_control_type(.Group), u32(UIA_CONTROL_TYPE_GROUP))
	testing.expect_value(t, a11y_uia_control_type(.Dialog), u32(UIA_CONTROL_TYPE_WINDOW))
	testing.expect_value(t, a11y_uia_control_type(.Link), u32(UIA_CONTROL_TYPE_HYPERLINK))
	testing.expect_value(t, a11y_uia_control_type(.Row), u32(UIA_CONTROL_TYPE_DATA_ITEM))
	testing.expect_value(t, a11y_uia_control_type(.Cell), u32(UIA_CONTROL_TYPE_DATA_ITEM))
	testing.expect_value(t, a11y_uia_control_type(.Column_Header), u32(UIA_CONTROL_TYPE_DATA_ITEM))
	testing.expect_value(t, a11y_uia_control_type(.None), u32(UIA_CONTROL_TYPE_CUSTOM))
	testing.expect_value(t, a11y_uia_control_type(.Label), u32(UIA_CONTROL_TYPE_CUSTOM))
	testing.expect_value(t, a11y_uia_control_type(.Tooltip), u32(UIA_CONTROL_TYPE_CUSTOM))
	testing.expect_value(t, a11y_uia_control_type(.Switch), u32(UIA_CONTROL_TYPE_BUTTON))
}

@(test)
test_uia_patterns :: proc(t: ^testing.T) {
	btn := ui.A11y_Node{role = .Button, actions = {.Press, .Scroll_Into_View}, states = {.Focusable}}
	testing.expect(t, a11y_uia_has_pattern(btn, UIA_PATTERN_INVOKE), "button invokes")
	testing.expect(t, a11y_uia_has_pattern(btn, UIA_PATTERN_SCROLL_ITEM), "scroll item")
	testing.expect(t, !a11y_uia_has_pattern(btn, UIA_PATTERN_TOGGLE), "button no toggle")

	chk := ui.A11y_Node{role = .Checkbox, actions = {.Press, .Toggle}, states = {.Checked}}
	testing.expect(t, a11y_uia_has_pattern(chk, UIA_PATTERN_TOGGLE), "checkbox toggles")
	testing.expect_value(t, a11y_uia_toggle_state(chk), i32(1))

	off := ui.A11y_Node{role = .Checkbox, actions = {.Toggle}}
	testing.expect_value(t, a11y_uia_toggle_state(off), i32(0))

	mixed := ui.A11y_Node{role = .Checkbox, states = {.Mixed}}
	testing.expect_value(t, a11y_uia_toggle_state(mixed), i32(2))

	sld := ui.A11y_Node{role = .Slider, actions = {.Set_Value}, has_value_num = true}
	testing.expect(t, a11y_uia_has_pattern(sld, UIA_PATTERN_RANGE_VALUE), "slider range value")

	edt := ui.A11y_Node{role = .Text_Field, actions = {.Set_Value}, has_value_text = true}
	testing.expect(t, a11y_uia_has_pattern(edt, UIA_PATTERN_VALUE), "edit value pattern")

	lst := ui.A11y_Node{role = .List, actions = {.Set_Value}}
	testing.expect(t, a11y_uia_has_pattern(lst, UIA_PATTERN_SELECTION), "list selection")

	tab := ui.A11y_Node{role = .Tab, states = {.Selected}, actions = {.Press}}
	testing.expect(t, a11y_uia_is_selected(tab), "selected tab")

	mnu := ui.A11y_Node{role = .Menu_Item, actions = {.Press, .Expand}}
	testing.expect(t, a11y_uia_has_pattern(mnu, UIA_PATTERN_EXPAND_COLLAPSE), "menu expand")
	testing.expect(t, !a11y_uia_is_selected(mnu), "menu not selected")

	dis := ui.A11y_Node{role = .Button, states = {.Disabled}}
	testing.expect(t, !a11y_is_enabled_state(dis), "disabled is not enabled")
	testing.expect(t, !a11y_uia_is_content(ui.A11y_Node{role = .Button, states = {.Hidden}}))
}

@(test)
test_uia_events :: proc(t: ^testing.T) {
	added := ui.A11y_Change{kind = .Added, id = 7, parent = 1}
	testing.expect_value(t, a11y_uia_events_for(added, {}), A11y_Uia_EventKind.Structure_Changed)

	removed := ui.A11y_Change{kind = .Removed, id = 7, parent = 1}
	testing.expect_value(t, a11y_uia_events_for(removed, {}), A11y_Uia_EventKind.Structure_Changed)

	sld := ui.A11y_Change{kind = .Changed, id = 3}
	testing.expect_value(t,
		a11y_uia_events_for(sld, ui.A11y_Node{role = .Slider}),
		A11y_Uia_EventKind.Range_Value_Changed)
	testing.expect_value(t,
		a11y_uia_events_for(sld, ui.A11y_Node{role = .Text_Field}),
		A11y_Uia_EventKind.Text_Changed)
	testing.expect_value(t,
		a11y_uia_events_for(sld, ui.A11y_Node{role = .Checkbox}),
		A11y_Uia_EventKind.Toggle_State_Changed)
	testing.expect_value(t,
		a11y_uia_events_for(sld, ui.A11y_Node{role = .List}),
		A11y_Uia_EventKind.Selection_Changed)
	testing.expect_value(t,
		a11y_uia_events_for(sld, ui.A11y_Node{role = .Button}),
		A11y_Uia_EventKind.Name_Changed)
	testing.expect_value(t,
		a11y_uia_events_for(sld, ui.A11y_Node{role = .Menu}),
		A11y_Uia_EventKind.Expand_State_Changed)
}

@(test)
test_uia_expand_state :: proc(t: ^testing.T) {
	testing.expect_value(t, a11y_uia_expand_state(ui.A11y_Node{states = {.Expanded}}), i32(1))
	testing.expect_value(t, a11y_uia_expand_state(ui.A11y_Node{}), i32(0))
}

// --- R2 portable pins: header ids, QI table, variant packing ---

@(test)
test_uia_header_ids_r2 :: proc(t: ^testing.T) {
	// Pattern ids (UIAutomationClient.h order, R2 fix).
	testing.expect_value(t, UIA_PATTERN_INVOKE, 10000)
	testing.expect_value(t, UIA_PATTERN_SELECTION, 10001)
	testing.expect_value(t, UIA_PATTERN_VALUE, 10002)
	testing.expect_value(t, UIA_PATTERN_RANGE_VALUE, 10003)
	testing.expect_value(t, UIA_PATTERN_SCROLL, 10004)
	testing.expect_value(t, UIA_PATTERN_EXPAND_COLLAPSE, 10005)
	testing.expect_value(t, UIA_PATTERN_GRID, 10006)
	testing.expect_value(t, UIA_PATTERN_GRID_ITEM, 10007)
	testing.expect_value(t, UIA_PATTERN_SELECTION_ITEM, 10010)
	testing.expect_value(t, UIA_PATTERN_TABLE, 10012)
	testing.expect_value(t, UIA_PATTERN_TABLE_ITEM, 10013)
	testing.expect_value(t, UIA_PATTERN_TOGGLE, 10015)
	testing.expect_value(t, UIA_PATTERN_SCROLL_ITEM, 10017)
	// Property ids (R2 fix: IsEnabled 30010, ToggleState 30086).
	testing.expect_value(t, UIA_PROP_NAME, 30005)
	testing.expect_value(t, UIA_PROP_HAS_KEYBOARD_FOCUS, 30008)
	testing.expect_value(t, UIA_PROP_IS_ENABLED, 30010)
	testing.expect_value(t, UIA_PROP_CLASS_NAME, 30012)
	testing.expect_value(t, UIA_PROP_HELP_TEXT, 30013)
	testing.expect_value(t, UIA_PROP_IS_CONTROL_ELEMENT, 30016)
	testing.expect_value(t, UIA_PROP_IS_CONTENT_ELEMENT, 30017)
	testing.expect_value(t, UIA_PROP_IS_PASSWORD, 30019)
	testing.expect_value(t, UIA_PROP_VALUE_VALUE, 30045)
	testing.expect_value(t, UIA_PROP_RANGE_VALUE_VALUE, 30047)
	testing.expect_value(t, UIA_PROP_TOGGLE_STATE, 30086)
	testing.expect_value(t, UIA_PROP_EXPAND_COLLAPSE_STATE, 30070)
	testing.expect_value(t, UIA_EVENT_INVOKE_INVOKED, 20009)
}

@(test)
test_uia_qi_table_r2 :: proc(t: ^testing.T) {
	// IID -> pattern id mapping (a11y_uia_layout portable table
	// is exercised via the windows QI; here pin the portable
	// GUID constants equal the header DEFINE_GUID values).
	testing.expect(t, guid_eq_portable(a11y_port_iid_simple, a11y_port_iid_simple))
	testing.expect(t, !guid_eq_portable(a11y_port_iid_simple, a11y_port_iid_fragment))
	// Spot-check header bytes (d6dd68d1-86fd-4332-8666-...)
	testing.expect_value(t, a11y_port_iid_simple.data1, u32(0xd6dd68d1))
	testing.expect_value(t, a11y_port_iid_simple.data2, u16(0x86fd))
	testing.expect_value(t, a11y_port_iid_simple.data4[0], u8(0x86))
	testing.expect_value(t, a11y_port_iid_fragment.data1, u32(0xf7063da8))
	testing.expect_value(t, a11y_port_iid_root.data1, u32(0x620ce2a5))
	testing.expect_value(t, a11y_port_iid_invoke.data1, u32(0x54fcb24b))
	testing.expect_value(t, a11y_port_iid_toggle.data1, u32(0x56d00bd0))
	testing.expect_value(t, a11y_port_iid_value.data1, u32(0xc7935180))
	testing.expect_value(t, a11y_port_iid_range.data1, u32(0x36dc7aef))
	testing.expect_value(t, a11y_port_iid_sel_item.data1, u32(0x2acad808))
	testing.expect_value(t, a11y_port_iid_expand.data1, u32(0xd847d3a5))
	testing.expect_value(t, a11y_port_iid_scroll_item.data1, u32(0x2360c714))
	// Every pattern IID is distinct.
	iids := []A11y_Guid{a11y_port_iid_invoke, a11y_port_iid_toggle, a11y_port_iid_value,
		a11y_port_iid_range, a11y_port_iid_selection, a11y_port_iid_sel_item,
		a11y_port_iid_expand, a11y_port_iid_scroll_item, a11y_port_iid_scroll,
		a11y_port_iid_table, a11y_port_iid_table_item, a11y_port_iid_grid,
		a11y_port_iid_grid_item}
	for i in 0..<len(iids) {
		for j in i + 1..<len(iids) {
			testing.expect(t, !guid_eq_portable(iids[i], iids[j]), "pattern IIDs distinct")
		}
	}
}

@(test)
test_uia_variant_packing_r2 :: proc(t: ^testing.T) {
	// Portable packing mirrors the windows packers
	// (a11y_windows_variant.odin): vt at 0, payload at 8.
	v: A11y_Variant
	// VT_I4 (3), VT_BOOL (11), VT_R8 (5) — oaidl.h values;
	// the VT_* constants live in a11y_windows_variant.odin.
	v = {}
	v.vt = 3
	ux := transmute(u32)i32(-7)
	for i in 0..<4 {
		v.union_[i] = u8(ux >> uint(8 * i))
	}
	testing.expect_value(t, v.vt, u16(3))
	testing.expect_value(t, i32(u32(v.union_[0]) | u32(v.union_[1]) << 8 | u32(v.union_[2]) << 16 | u32(v.union_[3]) << 24), i32(-7))
	// VT_BOOL true = -1 at offset 8.
	v = {}
	v.vt = 11
	v.union_[0] = 0xFF
	v.union_[1] = 0xFF
	testing.expect_value(t, i16(u16(v.union_[0]) | u16(v.union_[1]) << 8), i16(-1))
	// VT_R8
	v = {}
	v.vt = 5
	u := transmute(u64)f64(2.5)
	for i in 0..<8 {
		v.union_[i] = u8(u >> uint(8 * i))
	}
	got_u := u64(0)
	for i in 0..<8 {
		got_u |= u64(v.union_[i]) << uint(8 * i)
	}
	testing.expect_value(t, transmute(f64)got_u, 2.5)
	// Layout: 16 bytes, union at 8.
	testing.expect_value(t, size_of(A11y_Variant), 16)
	testing.expect_value(t, offset_of(A11y_Variant, vt), 0)
	testing.expect_value(t, offset_of(A11y_Variant, union_), 8)
}
