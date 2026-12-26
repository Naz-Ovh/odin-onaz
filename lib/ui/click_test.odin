#+build !js
// Pointer button + click-count tests: right-click and
// double-click detection through button_ex, activation_of
// and List_Result, driven by host timestamps (ui_test rig).
package ui

import "core:testing"

// press_at dispatches one down/up pair with a host timestamp.
press_at :: proc(t: ^testing.T, r: ^Rig, x: i32, y: i32, button: i32, time_ms: u64) {
	_, derr := dispatch(&r.ctx, Event(Pointer_Down{x = x, y = y, button = button, serial = 7, time_ms = time_ms}))
	testing.expect(t, derr == nil, "dispatch down")
	_, uerr := dispatch(&r.ctx, Event(Pointer_Up{x = x, y = y, button = button, serial = 7, time_ms = time_ms}))
	testing.expect(t, uerr == nil, "dispatch up")
}

// Click_Read is what one frame reported about the button.
Click_Read :: struct {
	clicked:        bool,
	button, clicks: i32,
}

// button_frame builds one frame reading the click into res.
button_frame :: proc(t: ^testing.T, r: ^Rig, res: ^Click_Read) {
	testing.expect(t, frame_begin(&r.ctx, rig_canvas(r), 200, 200, 1000) == nil)
	column(&r.ctx, {id = "root", gap = 4, pad = 8})
	res.clicked = button(&r.ctx, "OK", {id = "ok"})
	res.button, res.clicks = last_click(&r.ctx)
	end(&r.ctx)
	committed, ferr := frame_end(&r.ctx)
	testing.expect(t, committed && ferr == nil)
	if context_needs_ack(&r.ctx) {
		testing.expect(t, context_present_ack(&r.ctx, true) == nil)
	}
}

// button_center builds the idle button frame and returns its center.
button_center :: proc(t: ^testing.T, r: ^Rig) -> (i32, i32) {
	res: Click_Read
	button_frame(t, r, &res)
	idx := find_id(&r.ctx, "ok")
	testing.expect(t, idx >= 0, "button exists")
	return center_of(r.ctx.nodes[idx].c_rect)
}

@(test)
test_button_right_click :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	cx, cy := button_center(t, r)
	press_at(t, r, cx, cy, 3, 1000)
	res: Click_Read
	button_frame(t, r, &res)
	testing.expect(t, res.clicked && res.button == 3 && res.clicks == 1, "right-click reports button 3, one click")
	// Idle frame after commit: nothing pending any more.
	button_frame(t, r, &res)
	testing.expect(t, !res.clicked && res.button == 0 && res.clicks == 0, "idle frame reports no press")
}

@(test)
test_button_double_click_thresholds :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	cx, cy := button_center(t, r)
	res: Click_Read
	press_at(t, r, cx, cy, 1, 1000)
	button_frame(t, r, &res)
	testing.expect(t, res.clicked && res.button == 1 && res.clicks == 1, "first press is a single click")
	press_at(t, r, cx, cy, 1, 1200)
	button_frame(t, r, &res)
	testing.expect(t, res.clicked && res.clicks == 2, "repeat within 400 ms / 4 px is a double-click")
	press_at(t, r, cx, cy, 1, 1700)
	button_frame(t, r, &res)
	testing.expect(t, res.clicked && res.clicks == 1, "repeat past 400 ms restarts at one")
	press_at(t, r, cx + 10, cy, 1, 1900)
	button_frame(t, r, &res)
	testing.expect(t, res.clicked && res.clicks == 1, "repeat past 4 px restarts at one")
	press_at(t, r, cx + 10, cy, 3, 2000)
	button_frame(t, r, &res)
	testing.expect(t, res.clicked && res.button == 3 && res.clicks == 1, "a different button restarts the count")
}

@(test)
test_button_mismatched_release :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	cx, cy := button_center(t, r)
	_, derr := dispatch(&r.ctx, Event(Pointer_Down{x = cx, y = cy, button = 1, serial = 7, time_ms = 1000}))
	testing.expect(t, derr == nil)
	_, uerr := dispatch(&r.ctx, Event(Pointer_Up{x = cx, y = cy, button = 3, serial = 7, time_ms = 1010}))
	testing.expect(t, uerr == nil)
	res: Click_Read
	button_frame(t, r, &res)
	testing.expect(t, !res.clicked, "release with a different button does not activate")
}

@(test)
test_last_click_describes_actions_only :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	// Idle build creates the checkbox and shows no activation.
	box_frame :: proc(t: ^testing.T, r: ^Rig, btn: ^i32, clicks: ^i32, ok: ^bool) {
		testing.expect(t, frame_begin(&r.ctx, rig_canvas(r), 200, 200, 1000) == nil)
		column(&r.ctx, {id = "root", gap = 4, pad = 8})
		checked := false
		ok^ = checkbox(&r.ctx, "Agree", &checked, {id = "agree"})
		btn^, clicks^ = last_click(&r.ctx)
		end(&r.ctx)
		committed, ferr := frame_end(&r.ctx)
		testing.expect(t, committed && ferr == nil)
		if context_needs_ack(&r.ctx) {
			testing.expect(t, context_present_ack(&r.ctx, true) == nil)
		}
	}
	btn, clicks: i32
	ok: bool
	box_frame(t, r, &btn, &clicks, &ok)
	testing.expect(t, !ok, "idle checkbox has no pending activation")
	idx := find_id(&r.ctx, "agree")
	cx, cy := center_of(r.ctx.nodes[idx].c_rect)
	press_at(t, r, cx, cy, 3, 500)
	box_frame(t, r, &btn, &clicks, &ok)
	testing.expect(t, ok && btn == 0 && clicks == 0, "a value widget reports changed and no click")
}

@(test)
test_list_row_button_and_clicks :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	st: LT_App
	lt_reset_app(&st)
	lt_frame_list(t, r, &st)
	idx := find_id(&r.ctx, "list")
	rect := r.ctx.nodes[idx].c_rect
	row1_x, row1_y := rect.x + 20, rect.y + 24 + 12
	// Right-click row 1: selection lands, button reported.
	press_at(t, r, row1_x, row1_y, 3, 1000)
	lt_frame_list(t, r, &st)
	testing.expect(t, st.sel == 1 && st.res.button == 3 && st.res.clicks == 1, "list row right-click reports button 3")
	// Double-click the same row with the primary button.
	press_at(t, r, row1_x, row1_y, 1, 1100)
	lt_frame_list(t, r, &st)
	testing.expect(t, st.res.button == 1 && st.res.clicks == 1, "first primary press on the row counts once")
	press_at(t, r, row1_x, row1_y, 1, 1300)
	lt_frame_list(t, r, &st)
	testing.expect(t, st.res.button == 1 && st.res.clicks == 2, "second primary press within thresholds counts two")
	// Past the time threshold the count restarts.
	press_at(t, r, row1_x, row1_y, 1, 1900)
	lt_frame_list(t, r, &st)
	testing.expect(t, st.res.clicks == 1, "press past 400 ms restarts at one")
}
