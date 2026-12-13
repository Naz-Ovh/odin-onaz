package platform

import "core:testing"
import ui "onaz:ui"

// Pure-logic tests for the AT-SPI mapping layer
// (a11y_atspi_map.odin): run headlessly on every OS; the
// live bus test lives in a11y_linux_test.odin (opt-in).

@(test)
test_atspi_roles :: proc(t: ^testing.T) {
	testing.expect_value(t, a11y_atspi_role(.Window), i32(ATSPI_ROLE_WINDOW))
	testing.expect_value(t, a11y_atspi_role(.Button), i32(ATSPI_ROLE_PUSH_BUTTON))
	testing.expect_value(t, a11y_atspi_role(.Checkbox), i32(ATSPI_ROLE_CHECK_BOX))
	testing.expect_value(t, a11y_atspi_role(.Radio), i32(ATSPI_ROLE_RADIO_BUTTON))
	testing.expect_value(t, a11y_atspi_role(.Text_Field), i32(ATSPI_ROLE_TEXT))
	testing.expect_value(t, a11y_atspi_role(.Text_Area), i32(ATSPI_ROLE_TEXT))
	testing.expect_value(t, a11y_atspi_role(.Label), i32(ATSPI_ROLE_LABEL))
	testing.expect_value(t, a11y_atspi_role(.Slider), i32(ATSPI_ROLE_SLIDER))
	testing.expect_value(t, a11y_atspi_role(.Spin_Button), i32(ATSPI_ROLE_SPIN_BUTTON))
	testing.expect_value(t, a11y_atspi_role(.Progress_Bar), i32(ATSPI_ROLE_PROGRESS_BAR))
	testing.expect_value(t, a11y_atspi_role(.Combo_Box), i32(ATSPI_ROLE_COMBO_BOX))
	testing.expect_value(t, a11y_atspi_role(.List), i32(ATSPI_ROLE_LIST))
	testing.expect_value(t, a11y_atspi_role(.Table), i32(ATSPI_ROLE_TABLE))
	testing.expect_value(t, a11y_atspi_role(.Cell), i32(ATSPI_ROLE_TABLE_CELL))
	testing.expect_value(t, a11y_atspi_role(.Tab), i32(ATSPI_ROLE_PAGE_TAB))
	testing.expect_value(t, a11y_atspi_role(.Menu_Item), i32(ATSPI_ROLE_MENU_ITEM))
	testing.expect_value(t, a11y_atspi_role(.Dialog), i32(ATSPI_ROLE_DIALOG))
	testing.expect_value(t, a11y_atspi_role(.Image), i32(ATSPI_ROLE_IMAGE))
	testing.expect_value(t, a11y_atspi_role(.Separator), i32(ATSPI_ROLE_SEPARATOR))
	testing.expect_value(t, a11y_atspi_role(.None), i32(ATSPI_ROLE_PANEL))
}

@(test)
test_atspi_states :: proc(t: ^testing.T) {
	out: [32]i32
	contains :: proc(list: []i32, v: i32) -> bool {
		for x in list {
			if x == v {
				return true
			}
		}
		return false
	}

	hidden := ui.A11y_Node{role = .Button, states = {.Hidden}}
	n := a11y_atspi_states(hidden, out[:])
	testing.expect_value(t, n, 1)
	testing.expect(t, contains(out[:n], ATSPI_STATE_DEFUNCT), "hidden is defunct")

	chk := ui.A11y_Node{role = .Checkbox, states = {.Checked, .Focusable}}
	n = a11y_atspi_states(chk, out[:])
	testing.expect(t, contains(out[:n], ATSPI_STATE_CHECKED), "checked")
	testing.expect(t, contains(out[:n], ATSPI_STATE_FOCUSABLE), "focusable")
	testing.expect(t, contains(out[:n], ATSPI_STATE_ENABLED), "enabled")
	testing.expect(t, contains(out[:n], ATSPI_STATE_VISIBLE), "visible")

	tab := ui.A11y_Node{role = .Tab, states = {.Selected, .Focused}}
	n = a11y_atspi_states(tab, out[:])
	testing.expect(t, contains(out[:n], ATSPI_STATE_SELECTED), "selected")
	testing.expect(t, contains(out[:n], ATSPI_STATE_FOCUSED), "focused")
	testing.expect(t, contains(out[:n], ATSPI_STATE_ACTIVE), "active")

	mnu := ui.A11y_Node{role = .Menu, actions = {.Expand}}
	n = a11y_atspi_states(mnu, out[:])
	testing.expect(t, contains(out[:n], ATSPI_STATE_COLLAPSED), "collapsed")
	testing.expect(t, contains(out[:n], ATSPI_STATE_EXPANDABLE), "expandable")

	dis := ui.A11y_Node{role = .Button, states = {.Disabled}}
	n = a11y_atspi_states(dis, out[:])
	testing.expect(t, !contains(out[:n], ATSPI_STATE_ENABLED), "disabled not enabled")
	testing.expect(t, !contains(out[:n], ATSPI_STATE_SENSITIVE), "disabled not sensitive")
}

@(test)
test_atspi_servers_and_actions :: proc(t: ^testing.T) {
	btn := ui.A11y_Node{role = .Button, actions = {.Press}}
	s := a11y_atspi_servers(btn)
	testing.expect(t, .Action in s, "button has Action")
	testing.expect(t, .Value not_in s, "button no Value")

	sld := ui.A11y_Node{role = .Slider, actions = {.Set_Value}}
	s = a11y_atspi_servers(sld)
	testing.expect(t, .Value in s, "slider has Value")

	edt := ui.A11y_Node{role = .Text_Field, actions = {.Set_Value}}
	s = a11y_atspi_servers(edt)
	testing.expect(t, .Text in s, "edit has Text")
	testing.expect(t, .Value in s, "edit has Value")

	lst := ui.A11y_Node{role = .List, actions = {.Set_Value}}
	s = a11y_atspi_servers(lst)
	testing.expect(t, .Selection in s, "list has Selection")

	names: [4]string
	n := a11y_atspi_action_names(ui.A11y_Node{actions = {.Press, .Toggle}}, names[:])
	testing.expect_value(t, n, 2)
	testing.expect_value(t, names[0], "click")
	testing.expect_value(t, names[1], "toggle")
}

@(test)
test_atspi_events :: proc(t: ^testing.T) {
	added := ui.A11y_Change{kind = .Added, id = 7, parent = 1}
	testing.expect_value(t, a11y_atspi_events_for(added, {}), A11y_Atspi_EventKind.Children_Changed)

	ch := ui.A11y_Change{kind = .Changed, id = 3}
	testing.expect_value(t,
		a11y_atspi_events_for(ch, ui.A11y_Node{role = .Checkbox, states = {.Checked}}),
		A11y_Atspi_EventKind.State_Changed)
	testing.expect_value(t,
		a11y_atspi_events_for(ch, ui.A11y_Node{role = .Text_Field}),
		A11y_Atspi_EventKind.Text_Changed)
	testing.expect_value(t,
		a11y_atspi_events_for(ch, ui.A11y_Node{role = .Slider, has_value_num = true}),
		A11y_Atspi_EventKind.Value_Changed)
	testing.expect_value(t,
		a11y_atspi_events_for(ch, ui.A11y_Node{role = .Button}),
		A11y_Atspi_EventKind.Name_Changed)
}
