#+build !js
// overlay accessibility snapshot tests (U10): menu panel and
// rows as ui.A11y_Node entries, invoke through real input.
package overlay

import "core:testing"
import "onaz:gfx/canvas"
import ui "onaz:ui"

@(test)
test_overlay_a11y_snapshot_and_invoke :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	cfg := Config{
		kind = .Dropdown,
		anchor = {10, 10, 80, 24},
		items = []string{"One", "Two", "Three"},
		selected = 0,
	}
	open(&r.st, cfg)
	testing.expect(t, draw_cfg(r, cfg), "overlay draws")
	out: [16]ui.A11y_Node
	n := a11y_snapshot(&r.st, cfg, out[:])
	testing.expect(t, n >= 4, "panel plus three rows")
	testing.expect_value(t, out[0].role, ui.A11y_Role.Menu)
	testing.expect_value(t, out[1].name, "One")
	testing.expect_value(t, out[2].name, "Two")
	testing.expect(t, out[1].parent == out[0].id && out[2].parent == out[0].id, "row parents")
	testing.expect(t, .Focused in out[1].states, "highlighted row focused")
	testing.expect(t, .Press in out[2].actions, "row pressable")
	testing.expect(t, out[1].bounds.w > 0 && out[2].bounds.y >= out[1].bounds.y + out[1].bounds.h, "row bounds tile")

	res, ok := a11y_invoke(&r.st, cfg, out[2].id, .Press)
	testing.expect(t, ok && res.closed && res.accepted, "invoke activates row")
	testing.expect_value(t, res.index, 1)
	testing.expect(t, !is_open(&r.st), "overlay closed by invoke")

	// Closed control: snapshot and invoke are clean no-ops.
	testing.expect_value(t, a11y_snapshot(&r.st, cfg, out[:]), 0)
	_, ok2 := a11y_invoke(&r.st, cfg, out[2].id, .Press)
	testing.expect(t, !ok2, "invoke on closed overlay fails clean")
}

@(test)
test_overlay_a11y_item_states :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	items := [4]Menu_Item{
		{label = "Plain", shortcut = "Ctrl+P"},
		{label = "Checked", checkable = true, checked = true},
		{label = "Off", disabled = true},
		{separator = true},
	}
	cfg := Config{
		kind = .Context_Menu,
		anchor = {20, 20, 100, 24},
		menu_items = items[:],
	}
	open(&r.st, cfg)
	testing.expect(t, draw_cfg(r, cfg), "context menu draws")
	out: [16]ui.A11y_Node
	n := a11y_snapshot(&r.st, cfg, out[:])
	testing.expect(t, n >= 5, "panel plus four rows")
	testing.expect_value(t, out[1].description, "Ctrl+P")
	checked_e := out[2]
	testing.expect(t, .Checked in checked_e.states && .Toggle in checked_e.actions, "checkable row checked")
	testing.expect(t, .Disabled in out[3].states && .Press not_in out[3].actions, "disabled row")
	testing.expect_value(t, out[4].role, ui.A11y_Role.Separator)

	res, ok := a11y_invoke(&r.st, cfg, checked_e.id, .Toggle)
	testing.expect(t, ok && res.closed, "toggle invoke closes")
	testing.expect(t, res.checked == false && items[1].checked == false, "check toggled off in caller slice")
	_ = canvas.Rect{}
}
