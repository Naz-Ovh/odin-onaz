// Cursor intent through the inspector host contract: transitions
// button/checkbox -> field -> blank, capture drags, leave/focus
// loss and re-entry, and a specimen disabled under a stationary
// pointer. Uses the Rig/send/pump helpers from inspector_test.odin.
package inspector

import "core:testing"
import ui "onaz:ui"

@(test)
test_cursor_nil_and_uninitialized :: proc(t: ^testing.T) {
	testing.expect(t, cursor_kind(nil) == .Default, "nil State is Default")
	s: State
	testing.expect(t, cursor_kind(&s) == .Default, "zero State is Default")
}

@(test)
test_cursor_transitions_button_field_blank :: proc(t: ^testing.T) {
	r := rig_make(t, "button")
	defer rig_free(r)
	pump(t, r)
	testing.expect(t, cursor_kind(r.s) == .Default, "no pointer yet is Default")
	bx, by := center_of(r.s, "spec-btn")
	testing.expect(t, bx >= 0, "specimen button exists")
	send(t, r, ui.Event(ui.Pointer_Move{x = bx, y = by}))
	testing.expect(t, cursor_kind(r.s) == .Pointer, "specimen button is hand")
	tx, ty := center_of(r.s, "prop-btn-label")
	testing.expect(t, tx >= 0, "label field exists")
	send(t, r, ui.Event(ui.Pointer_Move{x = tx, y = ty}))
	testing.expect(t, cursor_kind(r.s) == .Text, "label field is I-beam")
	send(t, r, ui.Event(ui.Pointer_Move{x = 2, y = 2}))
	testing.expect(t, cursor_kind(r.s) == .Default, "blank corner is default")
	send(t, r, ui.Event(ui.Pointer_Move{x = bx, y = by}))
	testing.expect(t, cursor_kind(r.s) == .Pointer, "re-entry restores hand")
}

@(test)
test_cursor_checkbox_field_blank :: proc(t: ^testing.T) {
	r := rig_make(t, "checkbox")
	defer rig_free(r)
	pump(t, r)
	cx, cy := center_of(r.s, "spec-checkbox")
	testing.expect(t, cx >= 0, "specimen checkbox exists")
	send(t, r, ui.Event(ui.Pointer_Move{x = cx, y = cy}))
	testing.expect(t, cursor_kind(r.s) == .Pointer, "specimen checkbox is hand")
	tx, ty := center_of(r.s, "prop-chk-label")
	testing.expect(t, tx >= 0, "label field exists")
	send(t, r, ui.Event(ui.Pointer_Move{x = tx, y = ty}))
	testing.expect(t, cursor_kind(r.s) == .Text, "label field is I-beam")
	send(t, r, ui.Event(ui.Pointer_Move{x = 2, y = 2}))
	testing.expect(t, cursor_kind(r.s) == .Default, "blank is default")
}

@(test)
test_cursor_capture_leave_focusloss_reentry :: proc(t: ^testing.T) {
	r := rig_make(t, "button")
	defer rig_free(r)
	pump(t, r)
	bx, by := center_of(r.s, "spec-btn")
	tx, ty := center_of(r.s, "prop-btn-label")
	send(t, r, ui.Event(ui.Pointer_Down{x = bx, y = by, button = 1, serial = 9}))
	testing.expect(t, cursor_kind(r.s) == .Pointer, "pressed button is hand")
	send(t, r, ui.Event(ui.Pointer_Move{x = tx, y = ty}))
	testing.expect(t, cursor_kind(r.s) == .Pointer, "capture drag over field keeps hand")
	send(t, r, ui.Event(ui.Pointer_Move{x = 2, y = 2}))
	testing.expect(t, cursor_kind(r.s) == .Pointer, "capture drag over blank keeps hand")
	// Lost grab / leave while captured: Cancel, never a fake up.
	send(t, r, ui.Event(ui.Cancel{}))
	testing.expect(t, cursor_kind(r.s) == .Default, "cancelled grab drops to default")
	send(t, r, ui.Event(ui.Pointer_Move{x = bx, y = by}))
	testing.expect(t, cursor_kind(r.s) == .Pointer, "re-entry after cancel restores hand")
	// Release over the field ends capture; hit-test cursor resumes.
	send(t, r, ui.Event(ui.Pointer_Down{x = bx, y = by, button = 1, serial = 10}))
	send(t, r, ui.Event(ui.Pointer_Up{x = tx, y = ty, button = 1, serial = 10}))
	testing.expect(t, cursor_kind(r.s) == .Text, "release over field gives I-beam")
	pump(t, r)
	// Window focus loss clears cursor and hover until the next move.
	send(t, r, ui.Event(ui.Window_Focus{gained = false}))
	testing.expect(t, cursor_kind(r.s) == .Default, "focus loss is default")
	pump(t, r)
	testing.expect(t, cursor_kind(r.s) == .Default, "commit after focus loss stays default")
	send(t, r, ui.Event(ui.Pointer_Move{x = tx, y = ty}))
	testing.expect(t, cursor_kind(r.s) == .Text, "move after focus loss restores I-beam")
}

@(test)
test_cursor_disabled_stationary_and_text_specimen :: proc(t: ^testing.T) {
	// Text specimen: I-beam on hover, before any click/focus.
	r := rig_make(t, "text-field")
	defer rig_free(r)
	pump(t, r)
	tx, ty := center_of(r.s, "spec-text")
	testing.expect(t, tx >= 0, "specimen field exists")
	send(t, r, ui.Event(ui.Pointer_Move{x = tx, y = ty}))
	testing.expect(t, cursor_kind(r.s) == .Text, "hovered field is I-beam unfocused")
	r.s.text_disabled = true
	pump(t, r)
	testing.expect(t, cursor_kind(r.s) == .Default, "field disabled under stationary pointer is default")
	r.s.text_disabled = false
	pump(t, r)
	testing.expect(t, cursor_kind(r.s) == .Text, "re-enabled field under stationary pointer restores I-beam")
	// Button specimen disabled the same way.
	r2 := rig_make(t, "button")
	defer rig_free(r2)
	pump(t, r2)
	bx, by := center_of(r2.s, "spec-btn")
	send(t, r2, ui.Event(ui.Pointer_Move{x = bx, y = by}))
	testing.expect(t, cursor_kind(r2.s) == .Pointer, "enabled button is hand")
	r2.s.btn_disabled = true
	pump(t, r2)
	testing.expect(t, cursor_kind(r2.s) == .Default, "button disabled under stationary pointer is default")
	r2.s.btn_disabled = false
	pump(t, r2)
	testing.expect(t, cursor_kind(r2.s) == .Pointer, "re-enabled button under stationary pointer restores hand")
}
