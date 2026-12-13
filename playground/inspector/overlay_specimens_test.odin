// Scripted interaction tests for the overlay specimens
// (dropdown/select/popover/popup): committed-open only, modal
// capture with no press-through, keyboard choice, persistence,
// dismissal feedback, disabled triggers, stable idle pixels,
// and the single-column scroll nav at 640x420. Written against the
// onaz:ui/overlay contract (verified here with a scratch stub).
package inspector

import "core:strings"
import "core:testing"
import "onaz:gfx/canvas"
import overlay "onaz:ui/overlay"
import ui "onaz:ui"

trigger_text_of :: proc(s: ^State, id: string) -> string {
	idx := find_node(s, id)
	if idx < 0 {
		return ""
	}
	return s.ctx.nodes[idx].c_text
}

@(test)
test_dropdown_choose_and_persist :: proc(t: ^testing.T) {
	r := rig_make(t, "dropdown")
	defer rig_free(r)
	pump(t, r)
	testing.expect(t, strings.contains(trigger_text_of(r.s, "spec-dropdown-trigger"), "Actions"), "trigger says Actions")
	testing.expect(t, trigger_text_of(r.s, "prop-dd-current") == "None", "no last action initially")
	click_id(t, r, "spec-dropdown-trigger")
	testing.expect(t, overlay.is_open(&r.s.ov), "dropdown opens on committed click")
	testing.expect(t, cursor_kind(r.s) == overlay.cursor_kind(&r.s.ov), "cursor delegates to overlay while open")
	testing.expect(t, event_has(r.s, "Dropdown opened"), "open event")
	testing.expect(t, drag_region(r.s) == canvas.Rect{}, "no drag region while modal")
	key(t, r, .Down)
	key(t, r, .Enter)
	testing.expect(t, !overlay.is_open(&r.s.ov), "dropdown closes on choice")
	testing.expect(t, r.s.dd_selected == 1, "choice landed")
	testing.expect(t, event_has(r.s, "Dropdown action: Download"), "action event")
	testing.expect(t, strings.contains(trigger_text_of(r.s, "spec-dropdown-trigger"), "Actions"), "trigger still says Actions")
	testing.expect(t, trigger_text_of(r.s, "prop-dd-current") == "Download", "last action property updated")
	testing.expect(t, cursor_kind(r.s) == ui.cursor_kind(&r.s.ctx), "cursor back to base after close")
	click_id(t, r, "prop-dd-reset")
	testing.expect(t, trigger_text_of(r.s, "prop-dd-current") == "None", "clear last action works")
	testing.expect(t, event_has(r.s, "Dropdown last action cleared"), "clear event")
	click_id(t, r, "spec-dropdown-trigger")
	key(t, r, .Down)
	key(t, r, .Enter)
	testing.expect(t, r.s.dd_last == 1, "last action recorded again")
	click_id(t, r, "nav-0")
	click_id(t, r, "nav-8")
	testing.expect(t, r.s.dd_selected == 1, "choice survives component switch")
	testing.expect(t, trigger_text_of(r.s, "prop-dd-current") == "Download", "last action survives switch")
}

@(test)
test_dropdown_no_press_through :: proc(t: ^testing.T) {
	r := rig_make(t, "dropdown")
	defer rig_free(r)
	pump(t, r)
	click_id(t, r, "spec-dropdown-trigger")
	testing.expect(t, overlay.is_open(&r.s.ov), "dropdown open")
	// Clicking a nav button under the modal must not press it.
	click_id(t, r, "nav-1")
	testing.expect(t, r.s.comp == .Dropdown, "no press-through to nav while open")
	testing.expect(t, !overlay.is_open(&r.s.ov), "outside click dismisses")
	testing.expect(t, event_has(r.s, "Dropdown dismissed"), "dismiss event")
}

@(test)
test_select_keyboard_focus_restore_persist :: proc(t: ^testing.T) {
	r := rig_make(t, "select")
	defer rig_free(r)
	pump(t, r)
	testing.expect(t, strings.contains(trigger_text_of(r.s, "spec-select-trigger"), "Week"), "select shows Week")
	// Keyboard open: focus the trigger by pressing on it without
	// releasing, then release to activate (committed open only).
	x, y := center_of(r.s, "spec-select-trigger")
	send(t, r, ui.Event(ui.Pointer_Down{x = x, y = y, button = 1, serial = 5}))
	pump(t, r)
	testing.expect(t, !overlay.is_open(&r.s.ov), "press alone does not open")
	send(t, r, ui.Event(ui.Pointer_Up{x = x, y = y, button = 1, serial = 5}))
	pump(t, r)
	testing.expect(t, overlay.is_open(&r.s.ov), "release commits open")
	key(t, r, .Down)
	key(t, r, .Enter)
	testing.expect(t, !overlay.is_open(&r.s.ov), "select closes on choice")
	testing.expect(t, r.s.sel_selected == 2, "Month landed")
	testing.expect(t, event_has(r.s, "Select changed: Month"), "select event")
	testing.expect(t, strings.contains(trigger_text_of(r.s, "spec-select-trigger"), "Month"), "value label persists")
	// Normal dismissal keeps the trigger usable from the keyboard.
	tidx2 := find_node(r.s, "spec-select-trigger")
	testing.expect(t, tidx2 >= 0 && !r.s.ctx.nodes[tidx2].hovered, "trigger not stuck hovered after dismiss")
	testing.expect(t, int(r.s.ctx.focus_idx) == tidx2, "focus returns to the trigger")
	key(t, r, .Space)
	testing.expect(t, overlay.is_open(&r.s.ov), "Space reopens the focused select")
	send(t, r, ui.Event(ui.Window_Focus{gained = false}))
	pump(t, r)
	testing.expect(t, !overlay.is_open(&r.s.ov) && r.s.ctx.focus_idx == -1, "window focus loss dismisses and clears focus")
	send(t, r, ui.Event(ui.Window_Focus{gained = true}))
	key(t, r, .Space)
	testing.expect(t, !overlay.is_open(&r.s.ov), "Space does not reopen without focus")
	click_id(t, r, "spec-select-trigger")
	testing.expect(t, overlay.is_open(&r.s.ov), "click reopens after dismiss")
	key(t, r, .Escape)
	testing.expect(t, event_has(r.s, "Select dismissed"), "dismiss event")
	testing.expect(t, r.s.sel_selected == 2, "dismiss keeps value")
	testing.expect(t, drag_region(r.s) != canvas.Rect{}, "drag region back after close")
}

@(test)
test_popover_open_dismiss_edit_body :: proc(t: ^testing.T) {
	r := rig_make(t, "popover")
	defer rig_free(r)
	pump(t, r)
	click_id(t, r, "spec-popover-trigger")
	testing.expect(t, overlay.is_open(&r.s.ov), "popover opens")
	testing.expect(t, event_has(r.s, "Popover opened"), "popover open event")
	key(t, r, .Escape)
	testing.expect(t, !overlay.is_open(&r.s.ov), "popover dismisses")
	testing.expect(t, event_has(r.s, "Popover dismissed"), "popover dismiss event")
	type_id(t, r, "prop-pop-body", "!")
	body := buf_string(r.s.pop_body[:], r.s.pop_body_len)
	testing.expect(t, strings.contains(body, "!"), "body edit landed")
	cfg := overlay_config(r.s)
	testing.expect(t, strings.contains(cfg.body, "!"), "config carries edited body")
}

@(test)
test_popup_confirm_dismiss_edit :: proc(t: ^testing.T) {
	r := rig_make(t, "popup")
	defer rig_free(r)
	pump(t, r)
	testing.expect(t, strings.contains(trigger_text_of(r.s, "spec-popup-trigger"), "Clear history"), "safe demo trigger label")
	click_id(t, r, "spec-popup-trigger")
	testing.expect(t, overlay.is_open(&r.s.ov), "popup opens")
	// Popup focus starts on Cancel; Tab moves to Confirm.
	key(t, r, .Tab)
	key(t, r, .Enter)
	testing.expect(t, !overlay.is_open(&r.s.ov), "popup closes on confirm")
	testing.expect(t, event_has(r.s, "Popup confirmed: Clear"), "confirm event")
	click_id(t, r, "spec-popup-trigger")
	key(t, r, .Escape)
	testing.expect(t, event_has(r.s, "Popup dismissed"), "popup dismiss event")
	type_id(t, r, "prop-popup-confirm", "!")
	confirm := buf_string(r.s.popup_confirm[:], r.s.popup_confirm_len)
	testing.expect(t, strings.contains(confirm, "!"), "confirm label edit landed")
	click_id(t, r, "spec-popup-trigger")
	key(t, r, .Tab)
	key(t, r, .Enter)
	testing.expect(t, event_has(r.s, "Popup confirmed:") && event_has(r.s, "!"), "edited confirm label reported")
}

@(test)
test_overlay_disabled_triggers :: proc(t: ^testing.T) {
	for ci in 8..<12 {
		r := rig_make(t, component_names[ci])
		pump(t, r)
		click_id(t, r, "prop-disabled")
		click_id(t, r, specimen_ids[ci])
		testing.expect(t, !overlay.is_open(&r.s.ov), "disabled trigger never opens")
		rig_free(r)
	}
	r := rig_make(t, "context-menu")
	defer rig_free(r)
	pump(t, r)
	click_id(t, r, "prop-disabled")
	click_id(t, r, "spec-context-trigger")
	testing.expect(t, !overlay.is_open(&r.s.ov), "disabled context trigger never opens")
}

@(test)
test_overlay_stable_idle_pixels :: proc(t: ^testing.T) {
	r := rig_make(t, "select")
	defer rig_free(r)
	pump(t, r)
	click_id(t, r, "spec-select-trigger")
	testing.expect(t, overlay.is_open(&r.s.ov), "select open")
	snap := make([]u32, len(r.pixels))
	defer delete(snap)
	copy(snap, r.pixels)
	for _ in 0..<2 {
		again, ok := draw(r.s, rig_canvas(r))
		testing.expect(t, ok && !again, "open idle draw settles without spin")
		ack(r.s, true)
		free_all(context.temp_allocator)
		diff := 0
		for i in 0..<len(snap) {
			if snap[i] != r.pixels[i] {
				diff += 1
			}
		}
		testing.expect(t, diff == 0, "idle pixels stable while open")
	}
}

@(test)
test_nav_single_column_scroll_small :: proc(t: ^testing.T) {
	r := rig_make_size(t, "button", 640, 420)
	defer rig_free(r)
	pump(t, r)
	st, sok := rect_of(r.s, "status")
	testing.expect(t, sok && st.y + st.h == 420, "status exists at small size")
	nav, nok := rect_of(r.s, "nav")
	testing.expect(t, nok && nav.w >= 132 && nav.w <= 160, "single-column scroll nav width")
	vp, vok := rect_of(r.s, "nav-scroll")
	testing.expect(t, vok, "nav scroll viewport exists")
	sidx := find_node(r.s, "nav-scroll")
	testing.expect(t, sidx >= 0 && r.s.ctx.nodes[sidx].content_h > vp.h, "nav content overflows the viewport at 640x420")
	testing.expect(t, r.s.ctx.nodes[sidx].scroll_y == 0, "nav starts scrolled to the top")
	col_x: i32 = -1
	for i in 0..<COMPONENT_COUNT {
		rc, ok := rect_of(r.s, nav_ids[i])
		testing.expect(t, ok, "nav entry exists")
		if col_x < 0 {
			col_x = rc.x
		} else {
			testing.expect(t, rc.x == col_x, "every nav entry in one column")
		}
	}
	last, lok := rect_of(r.s, "nav-32")
	testing.expect(t, lok && last.y + last.h > vp.y + vp.h, "nav-32 starts below the fold")
	send(t, r, ui.Event(ui.Pointer_Wheel{x = vp.x + vp.w / 2, y = vp.y + vp.h / 2, dy = 100000}))
	pump(t, r)
	testing.expect(t, r.s.ctx.nodes[sidx].scroll_y > 0, "wheel scrolled the nav")
	last2, lok2 := rect_of(r.s, "nav-32")
	testing.expect(t, lok2 && last2.y >= vp.y && last2.y + last2.h <= vp.y + vp.h, "scrolling brings nav-32 into view")
}
