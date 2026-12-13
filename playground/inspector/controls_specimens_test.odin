// Headless tests for the toggle/radio/slider/separator,
// context-menu and tooltip specimens: scripted pointer, key
// and right-button events against committed state, plus a
// hand-advanced tooltip clock (tt_clock_set / tt_now_ms).
package inspector

import "core:testing"
import overlay "onaz:ui/overlay"
import tooltip "onaz:ui/tooltip"
import ui "onaz:ui"

click_at :: proc(t: ^testing.T, r: ^Rig, x: i32, y: i32) {
	send(t, r, ui.Event(ui.Pointer_Down{x = x, y = y, button = 1, serial = 7}))
	send(t, r, ui.Event(ui.Pointer_Up{x = x, y = y, button = 1, serial = 7}))
	pump(t, r)
}

@(test)
test_toggle_specimen :: proc(t: ^testing.T) {
	r := rig_make(t, "toggle")
	defer rig_free(r)
	pump(t, r)
	testing.expect(t, r.s.tog_on, "toggle starts on")
	idx := find_node(r.s, "spec-toggle")
	testing.expect(t, idx >= 0 && r.s.ctx.nodes[idx].c_value, "toggle node committed on")
	click_id(t, r, "spec-toggle")
	testing.expect(t, !r.s.tog_on, "toggle flips off after commit")
	testing.expect(t, event_has(r.s, "Toggle: Off"), "toggle off event")
	click_id(t, r, "spec-toggle")
	testing.expect(t, r.s.tog_on, "toggle flips back on")
	testing.expect(t, event_has(r.s, "Toggle: On"), "toggle on event")
	click_id(t, r, "prop-disabled")
	click_id(t, r, "spec-toggle")
	testing.expect(t, r.s.tog_on, "disabled toggle does not change")
	click_id(t, r, "reset")
	testing.expect(t, r.s.tog_on && !r.s.tog_disabled, "reset restores toggle default")
}

@(test)
test_radio_specimen :: proc(t: ^testing.T) {
	r := rig_make(t, "radio")
	defer rig_free(r)
	pump(t, r)
	testing.expect(t, r.s.radio_selected == 1, "Balanced selected by default")
	idx := find_node(r.s, "spec-radio-balanced")
	testing.expect(t, idx >= 0 && r.s.ctx.nodes[idx].c_value, "balanced node selected")
	fast := find_node(r.s, "spec-radio-fast")
	testing.expect(t, fast >= 0 && !r.s.ctx.nodes[fast].c_value, "fast node not selected")
	click_id(t, r, "spec-radio-quiet")
	testing.expect(t, r.s.radio_selected == 2, "quiet selected after click")
	testing.expect(t, event_has(r.s, "Radio selected: Quiet"), "radio event")
	qidx := find_node(r.s, "spec-radio-quiet")
	testing.expect(t, qidx >= 0 && r.s.ctx.nodes[qidx].c_value, "quiet node selected")
	click_id(t, r, "prop-disabled")
	click_id(t, r, "spec-radio-fast")
	testing.expect(t, r.s.radio_selected == 2, "disabled radio does not change selection")
}

@(test)
test_slider_specimen :: proc(t: ^testing.T) {
	r := rig_make(t, "slider")
	defer rig_free(r)
	pump(t, r)
	testing.expect(t, find_node(r.s, "spec-slider-value") >= 0, "slider readout exists")
	idx := find_node(r.s, "spec-slider")
	testing.expect(t, idx >= 0, "slider node exists")
	if idx < 0 {
		return
	}
	rect := r.s.ctx.nodes[idx].c_rect
	click_at(t, r, rect.x + rect.w - 4, rect.y + rect.h / 2)
	testing.expect(t, r.s.slider_val > 90, "click near right end raises value past 90")
	testing.expect(t, event_has(r.s, "Slider: "), "slider event")
	before := r.s.slider_val
	key(t, r, .Right)
	if before < 100 {
		testing.expect(t, r.s.slider_val > before, "Right key increases focused slider")
	} else {
		testing.expect(t, r.s.slider_val == 100, "Right key clamps at max")
	}
	click_id(t, r, "prop-slider-step")
	testing.expect(t, r.s.slider_stepped, "step 10 enabled")
	testing.expect(t, event_has(r.s, "Slider step 10: On"), "step event")
	idx2 := find_node(r.s, "spec-slider")
	rect2 := r.s.ctx.nodes[idx2].c_rect
	click_at(t, r, rect2.x + i32(f32(rect2.w) * 0.73), rect2.y + rect2.h / 2)
	v := r.s.slider_val
	rounded := f32(i32(v / 10 + 0.5) * 10)
	diff := v - rounded
	if diff < 0 {
		diff = -diff
	}
	testing.expect(t, diff < 0.6, "stepped value is a multiple of 10")
	click_id(t, r, "prop-disabled")
	before2 := r.s.slider_val
	idx3 := find_node(r.s, "spec-slider")
	rect3 := r.s.ctx.nodes[idx3].c_rect
	click_at(t, r, rect3.x + rect3.w - 4, rect3.y + rect3.h / 2)
	testing.expect(t, r.s.slider_val == before2, "disabled slider does not change")
}

@(test)
test_separator_specimen :: proc(t: ^testing.T) {
	r := rig_make(t, "separator")
	defer rig_free(r)
	pump(t, r)
	testing.expect(t, r.s.sep_size == 16, "spacer defaults to 16")
	hidx := find_node(r.s, "spec-sep-h")
	testing.expect(t, hidx >= 0 && !r.s.ctx.nodes[hidx].c_vertical, "horizontal separator committed")
	vidx := find_node(r.s, "spec-sep-v")
	testing.expect(t, vidx >= 0 && r.s.ctx.nodes[vidx].c_vertical, "vertical separator committed")
	sidx := find_node(r.s, "spec-sep-spacer")
	testing.expect(t, sidx >= 0 && r.s.ctx.nodes[sidx].c_size == r.s.sep_size, "spacer size committed")
	again, ok := draw(r.s, rig_canvas(r))
	testing.expect(t, ok && !again, "idle separator draw does not spin")
	ack(r.s, true)
	free_all(context.temp_allocator)
	click_id(t, r, "prop-sep-inc")
	testing.expect(t, r.s.sep_size == 17, "spacer size increments")
	testing.expect(t, event_has(r.s, "Spacer size: 17 px"), "spacer size event")
	sidx2 := find_node(r.s, "spec-sep-spacer")
	testing.expect(t, sidx2 >= 0 && r.s.ctx.nodes[sidx2].c_size == 17, "spacer follows new size")
}

@(test)
test_context_menu_keyboard :: proc(t: ^testing.T) {
	r := rig_make(t, "context-menu")
	defer rig_free(r)
	pump(t, r)
	click_id(t, r, "spec-context-trigger")
	testing.expect(t, overlay.is_open(&r.s.ov), "trigger button opens context menu")
	testing.expect(t, event_has(r.s, "Context menu opened"), "open event")
	cfg := overlay_config(r.s)
	testing.expect(t, cfg.kind == .Context_Menu, "config kind is context menu")
	has_copy, has_sep, has_disabled := false, false, false
	for it in cfg.menu_items {
		if it.shortcut == "Ctrl+C" {
			has_copy = true
		}
		if it.separator {
			has_sep = true
		}
		if it.disabled {
			has_disabled = true
		}
	}
	testing.expect(t, has_copy && has_sep && has_disabled, "menu has shortcut, separator and disabled rows")
	key(t, r, .Down)
	key(t, r, .Enter)
	testing.expect(t, !overlay.is_open(&r.s.ov), "Enter closes context menu")
	testing.expect(t, event_has(r.s, "Context menu: Cut"), "chosen item event")
	testing.expect(t, r.s.ctx_last == 1, "last action is Cut")
	click_id(t, r, "prop-ctx-reset")
	testing.expect(t, r.s.ctx_last == -1, "clear resets last action")
	testing.expect(t, trigger_text_of(r.s, "prop-ctx-current") == "None", "clear shows None")
	click_id(t, r, "spec-context-trigger")
	testing.expect(t, overlay.is_open(&r.s.ov), "menu reopens")
	key(t, r, .Escape)
	testing.expect(t, !overlay.is_open(&r.s.ov), "Escape closes context menu")
	testing.expect(t, event_has(r.s, "Context menu dismissed"), "dismiss event")
}

@(test)
test_context_menu_right_click_and_disabled :: proc(t: ^testing.T) {
	r := rig_make(t, "context-menu")
	defer rig_free(r)
	pump(t, r)
	x, y := center_of(r.s, "spec-context-area")
	testing.expect(t, x >= 0, "context area exists")
	send(t, r, ui.Event(ui.Pointer_Down{x = x, y = y, button = 3, serial = 3}))
	pump(t, r)
	testing.expect(t, overlay.is_open(&r.s.ov), "right-button press opens context menu")
	b := overlay.bounds(&r.s.ov)
	testing.expect(t, b.w > 0 && b.h > 0, "context panel has bounds after draw")
	inside := x >= b.x && x < b.x + b.w && y >= b.y && y < b.y + b.h
	edge := b.x + b.w == x || b.y + b.h == y || b.x == x || b.y == y
	testing.expect(t, inside || edge, "panel anchored at the press point")
	key(t, r, .Escape)
	testing.expect(t, !overlay.is_open(&r.s.ov), "Escape dismisses right-click menu")
	click_id(t, r, "prop-disabled")
	click_id(t, r, "spec-context-trigger")
	testing.expect(t, !overlay.is_open(&r.s.ov), "disabled trigger does not open")
	send(t, r, ui.Event(ui.Pointer_Down{x = x, y = y, button = 3, serial = 4}))
	pump(t, r)
	testing.expect(t, !overlay.is_open(&r.s.ov), "disabled area right-click does not open")
}

@(test)
test_tooltip_hover_delay_and_hide :: proc(t: ^testing.T) {
	r := rig_make(t, "tooltip")
	defer rig_free(r)
	pump(t, r)
	r.s.tt_clock_set = true
	r.s.tt_now_ms = 1000
	cx, cy := center_of(r.s, "spec-tooltip-trigger")
	testing.expect(t, cx >= 0, "tooltip trigger exists")
	send(t, r, ui.Event(ui.Pointer_Move{x = cx, y = cy}))
	pump(t, r)
	testing.expect(t, !tooltip.is_visible(&r.s.tt), "delayed tooltip hidden on hover")
	r.s.tt_now_ms = 1000 + 249
	pump(t, r)
	testing.expect(t, !tooltip.is_visible(&r.s.tt), "tooltip hidden before deadline")
	r.s.tt_now_ms = 1000 + 250
	pump(t, r)
	testing.expect(t, tooltip.is_visible(&r.s.tt), "tooltip visible at deadline")
	b := tooltip.bounds(&r.s.tt)
	testing.expect(t, b.w > 0 && b.h > 0, "tooltip panel has bounds")
	trig, tok := rect_of(r.s, "spec-tooltip-trigger")
	testing.expect(t, tok && b.y < trig.y, "Auto tooltip sits above trigger")
	send(t, r, ui.Event(ui.Pointer_Move{x = 2, y = 2}))
	pump(t, r)
	testing.expect(t, !tooltip.is_visible(&r.s.tt), "tooltip hides when pointer leaves")
}

@(test)
test_tooltip_wake_and_tick_timers :: proc(t: ^testing.T) {
	r := rig_make(t, "tooltip")
	defer rig_free(r)
	pump(t, r)
	r.s.tt_clock_set = true
	r.s.tt_now_ms = 1000
	_, nil_armed := next_wake_ms(nil)
	testing.expect(t, !nil_armed && !tick_timers(nil), "nil state never arms a wake")
	testing.expect(t, !tick_timers(r.s), "idle tick_timers changes nothing")
	ms0, armed0 := next_wake_ms(r.s)
	testing.expect(t, !armed0 && ms0 == 0, "idle has no wake deadline (host blocks indefinitely)")
	cx, cy := center_of(r.s, "spec-tooltip-trigger")
	testing.expect(t, cx >= 0, "tooltip trigger exists")
	send(t, r, ui.Event(ui.Pointer_Move{x = cx, y = cy}))
	pump(t, r)
	testing.expect(t, !tooltip.is_visible(&r.s.tt), "tooltip hidden before the delay")
	ms, armed := next_wake_ms(r.s)
	testing.expect(t, armed && ms > 0 && ms <= 250, "hover arms a wake within the default delay")
	r.s.tt_now_ms = 1249
	testing.expect(t, !tick_timers(r.s), "tick_timers before the deadline changes nothing")
	testing.expect(t, !tooltip.is_visible(&r.s.tt), "still hidden at 249ms")
	ms1, armed1 := next_wake_ms(r.s)
	testing.expect(t, armed1 && ms1 == 1, "one ms remains at 249ms")
	r.s.tt_now_ms = 1250
	testing.expect(t, tick_timers(r.s), "tick_timers at the deadline reports the change")
	testing.expect(t, tooltip.is_visible(&r.s.tt), "stationary hover promotes at 250ms with no extra input")
	_, armed2 := next_wake_ms(r.s)
	testing.expect(t, !armed2, "visible tooltip arms no wake (no polling)")
	testing.expect(t, !tick_timers(r.s), "second tick_timers is a no-op")
	send(t, r, ui.Event(ui.Pointer_Move{x = 2, y = 2}))
	pump(t, r)
	testing.expect(t, !tooltip.is_visible(&r.s.tt), "tooltip hides when pointer leaves")
	_, armed3 := next_wake_ms(r.s)
	testing.expect(t, !armed3, "pointer left disarms the wake")
}

@(test)
test_tooltip_instant_and_focus :: proc(t: ^testing.T) {
	r := rig_make(t, "tooltip")
	defer rig_free(r)
	pump(t, r)
	r.s.tt_clock_set = true
	r.s.tt_now_ms = 1000
	click_id(t, r, "prop-tt-instant")
	testing.expect(t, r.s.tt_instant, "instant enabled")
	testing.expect(t, event_has(r.s, "Tooltip instant: On"), "instant event")
	cx, cy := center_of(r.s, "spec-tooltip-trigger")
	testing.expect(t, cx >= 0, "tooltip trigger exists")
	send(t, r, ui.Event(ui.Pointer_Move{x = cx, y = cy}))
	pump(t, r)
	testing.expect(t, tooltip.is_visible(&r.s.tt), "instant tooltip visible same frame")
	click_id(t, r, "spec-tooltip-trigger")
	testing.expect(t, event_has(r.s, "Tooltip button activated"), "trigger activation event")
	r.s.tt_now_ms = 5000
	send(t, r, ui.Event(ui.Pointer_Move{x = 2, y = 2}))
	pump(t, r)
	testing.expect(t, tooltip.is_visible(&r.s.tt), "focused tooltip stays visible without hover")
}

@(test)
test_tooltip_side_bottom :: proc(t: ^testing.T) {
	r := rig_make(t, "tooltip")
	defer rig_free(r)
	pump(t, r)
	r.s.tt_clock_set = true
	r.s.tt_now_ms = 1000
	click_id(t, r, "prop-tt-side-bottom")
	testing.expect(t, r.s.tt_side == 2, "bottom side selected")
	testing.expect(t, event_has(r.s, "Tooltip side: Bottom"), "side event")
	cx, cy := center_of(r.s, "spec-tooltip-trigger")
	testing.expect(t, cx >= 0, "tooltip trigger exists")
	send(t, r, ui.Event(ui.Pointer_Move{x = cx, y = cy}))
	pump(t, r)
	testing.expect(t, !tooltip.is_visible(&r.s.tt), "tooltip still delayed")
	r.s.tt_now_ms = 1000 + 250
	pump(t, r)
	testing.expect(t, tooltip.is_visible(&r.s.tt), "tooltip visible after delay")
	b := tooltip.bounds(&r.s.tt)
	trig, tok := rect_of(r.s, "spec-tooltip-trigger")
	testing.expect(t, tok && b.w > 0 && b.y > trig.y, "Bottom tooltip sits below trigger")
}

@(test)
test_tooltip_headless_rest :: proc(t: ^testing.T) {
	r := rig_make(t, "tooltip")
	defer rig_free(r)
	pump(t, r)
	testing.expect(t, find_node(r.s, "spec-tooltip-trigger") >= 0, "trigger exists headless")
	testing.expect(t, !tooltip.is_visible(&r.s.tt), "tooltip hidden at rest")
	testing.expect(t, trigger_text_of(r.s, "spec-tooltip-value") == "Hidden", "readout shows Hidden at rest")
}
