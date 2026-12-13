package platform

import "core:testing"
import ui "onaz:ui"

// Pure-logic tests for the NSAccessibility mapping layer
// (a11y_ns_map.odin): run headlessly on every OS.

@(test)
test_ns_roles :: proc(t: ^testing.T) {
	testing.expect_value(t, a11y_ns_role(.Window), NS_ROLE_WINDOW)
	testing.expect_value(t, a11y_ns_role(.Button), NS_ROLE_BUTTON)
	testing.expect_value(t, a11y_ns_role(.Checkbox), NS_ROLE_CHECKBOX)
	testing.expect_value(t, a11y_ns_role(.Radio), NS_ROLE_RADIO_BUTTON)
	testing.expect_value(t, a11y_ns_role(.Text_Field), NS_ROLE_TEXT_FIELD)
	testing.expect_value(t, a11y_ns_role(.Label), NS_ROLE_STATIC_TEXT)
	testing.expect_value(t, a11y_ns_role(.Slider), NS_ROLE_SLIDER)
	testing.expect_value(t, a11y_ns_role(.Spin_Button), NS_ROLE_INCREMENTOR)
	testing.expect_value(t, a11y_ns_role(.Progress_Bar), NS_ROLE_PROGRESS_INDICATOR)
	testing.expect_value(t, a11y_ns_role(.Combo_Box), NS_ROLE_POP_UP_BUTTON)
	testing.expect_value(t, a11y_ns_role(.List), NS_ROLE_LIST)
	testing.expect_value(t, a11y_ns_role(.Tab), NS_ROLE_TAB)
	testing.expect_value(t, a11y_ns_role(.Tab_List), NS_ROLE_TAB_GROUP)
	testing.expect_value(t, a11y_ns_role(.Menu_Item), NS_ROLE_MENU_ITEM)
	testing.expect_value(t, a11y_ns_role(.Image), NS_ROLE_IMAGE)
	testing.expect_value(t, a11y_ns_role(.Separator), NS_ROLE_SEPARATOR)
	testing.expect_value(t, a11y_ns_role(.None), NS_ROLE_UNKNOWN)
	testing.expect_value(t, a11y_ns_role(.Group), NS_ROLE_GROUP)
	testing.expect_value(t, a11y_ns_role(.Link), NS_ROLE_LINK)
	testing.expect_value(t, a11y_ns_role(.Cell), NS_ROLE_CELL)
	testing.expect_value(t, a11y_ns_role(.Column_Header), NS_ROLE_COLUMN_HEADER)
}

@(test)
test_ns_actions_and_values :: proc(t: ^testing.T) {
	buf: [64]u8
	e := ui.A11y_Node{has_value_num = true, value_num = 50}
	testing.expect_value(t, a11y_ns_value_text(e, buf[:]), "50")

	e2 := ui.A11y_Node{has_value_text = true, value_text = "hello"}
	testing.expect_value(t, a11y_ns_value_text(e2, buf[:]), "hello")

	e3 := ui.A11y_Node{has_value_num = true, value_num = 0.5}
	testing.expect_value(t, a11y_ns_value_text(e3, buf[:]), "0.5")

	e4 := ui.A11y_Node{has_value_num = true, value_num = -3}
	testing.expect_value(t, a11y_ns_value_text(e4, buf[:]), "-3")

	empty := ui.A11y_Node{}
	testing.expect_value(t, a11y_ns_value_text(empty, buf[:]), "")

	names: [4]string
	n := a11y_ns_actions(ui.A11y_Node{actions = {.Press}, states = {.Focusable}}, names[:])
	testing.expect_value(t, n, 2)
	testing.expect_value(t, names[0], NS_ACTION_PRESS)

	added := ui.A11y_Change{kind = .Added, id = 7, parent = 1}
	testing.expect_value(t, a11y_ns_events_for(added, {}), A11y_Ns_EventKind.Children_Changed)
	ch := ui.A11y_Change{kind = .Changed, id = 3}
	testing.expect_value(t,
		a11y_ns_events_for(ch, ui.A11y_Node{role = .Slider, has_value_num = true}),
		A11y_Ns_EventKind.Value_Changed)
	testing.expect(t, a11y_ns_is_focused(ui.A11y_Node{states = {.Focused}}))
}
