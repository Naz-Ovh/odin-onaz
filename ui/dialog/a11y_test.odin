#+build !js
// dialog accessibility snapshot tests (U10): dialog panel
// and footer buttons, invoke through real input.
package dialog

import "core:testing"
import ui "onaz:ui"

@(test)
test_dialog_a11y_snapshot_and_invoke :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	cfg := full_cfg()
	_ = open_draw(r, cfg)
	out: [8]ui.A11y_Node
	n := a11y_snapshot(&r.st, out[:])
	testing.expect_value(t, n, 4)
	testing.expect_value(t, out[0].role, ui.A11y_Role.Dialog)
	testing.expect_value(t, out[0].name, "Settings")
	testing.expect(t, .Modal in out[0].states, "modal panel state")
	testing.expect_value(t, out[1].name, "Close")
	primary := out[2]
	testing.expect_value(t, primary.role, ui.A11y_Role.Button)
	testing.expect_value(t, primary.name, "OK")
	testing.expect(t, primary.parent == out[0].id, "button parent is panel")
	testing.expect(t, .Focused in primary.states, "primary starts focused")
	testing.expect(t, .Press in primary.actions, "primary pressable")

	res, ok := a11y_invoke(&r.st, primary.id, .Press)
	testing.expect(t, ok && res.closed && res.action == .Primary, "invoke activates primary")
	testing.expect(t, !is_open(&r.st), "dialog closed by invoke")
	testing.expect_value(t, a11y_snapshot(&r.st, out[:]), 0)
}

@(test)
test_dialog_a11y_close_invoke :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	cfg := full_cfg()
	_ = open_draw(r, cfg)
	out: [8]ui.A11y_Node
	n := a11y_snapshot(&r.st, out[:])
	testing.expect(t, n >= 2, "panel and close present")
	res, ok := a11y_invoke(&r.st, out[1].id, .Press)
	testing.expect(t, ok && res.closed && res.action == .Close, "invoke activates close")
	_, ok2 := a11y_invoke(&r.st, out[1].id, .Press)
	testing.expect(t, !ok2, "invoke on closed dialog fails clean")
}
