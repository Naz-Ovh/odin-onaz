// Headless tests for the wave-3 specimens: spinner (with the
// 33ms animation wake), the async waiting button, the file
// picker (including the simulated hover-then-drop sequence),
// the multi-line text area, and the stamped color picker.
// Shared rig and helpers come from inspector_test.odin.
package inspector

import "core:strings"
import "core:testing"
import "onaz:gfx/canvas"
import color_picker "onaz:ui/color_picker"
import ui "onaz:ui"

@(test)
test_wave3_catalog :: proc(t: ^testing.T) {
	testing.expect(t, COMPONENT_COUNT == 40 && len(component_names) == 40, "40 components")
	testing.expect(t, len(nav_ids) == 40 && len(component_titles) == 40, "40 nav ids and titles")
	for bad in ([]string{"spinners", "filepicker", "textarea", "colorpicker", "colour-picker"}) {
		testing.expect(t, !valid_component(bad), "near-miss name invalid")
	}
	comp, ok := component_from_name("spinner")
	testing.expect(t, ok && comp == .Spinner, "spinner maps")
	comp2, ok2 := component_from_name("file-picker")
	testing.expect(t, ok2 && comp2 == .File_Picker, "file-picker maps")
	comp3, ok3 := component_from_name("text-area")
	testing.expect(t, ok3 && comp3 == .Text_Area, "text-area maps")
	comp4, ok4 := component_from_name("color-picker")
	testing.expect(t, ok4 && comp4 == .Color_Picker, "color-picker maps")
}

@(test)
test_wave3_state_size_budget :: proc(t: ^testing.T) {
	testing.expect(t, size_of(Wave3_State) < 4096, "Wave3_State stays small")
	testing.expect(t, size_of(State) < 262144, "State stays under the 256 KiB stack vet limit")
}

@(test)
test_spinner_specimen_and_wake :: proc(t: ^testing.T) {
	r := rig_make(t, "spinner")
	defer rig_free(r)
	pump(t, r)
	idx := find_node(r.s, "spec-spinner")
	testing.expect(t, idx >= 0, "spinner mounted")
	if idx >= 0 {
		testing.expect(t, r.s.ctx.nodes[idx].c_size == 16, "default size 16")
		testing.expect(t, r.s.ctx.nodes[idx].c_text == W3_SPINNER_LABEL, "label shown by default")
	}
	ms, armed := next_wake_ms(r.s)
	testing.expect(t, armed && ms == W3_TICK_MS, "spinner arms the 33ms wake")
	before := r.s.w3.anim_phase
	testing.expect(t, tick_timers(r.s), "tick advances the spinner phase")
	testing.expect(t, r.s.w3.anim_phase > before, "phase moved")
	pump(t, r)
	click_id(t, r, "prop-spin-kind-dots")
	idx = find_node(r.s, "spec-spinner")
	testing.expect(t, idx >= 0 && r.s.ctx.nodes[idx].c_cols == 1, "Dots kind committed")
	testing.expect(t, event_has(r.s, "Spinner kind: Dots"), "kind event")
	click_id(t, r, "prop-spin-large")
	idx = find_node(r.s, "spec-spinner")
	testing.expect(t, idx >= 0 && r.s.ctx.nodes[idx].c_size == 32, "large size committed")
	click_id(t, r, "prop-spin-label")
	idx = find_node(r.s, "spec-spinner")
	testing.expect(t, idx >= 0 && r.s.ctx.nodes[idx].c_text == "", "label hidden after toggle")
	testing.expect(t, r.s.w3.spin_kind == 1 && r.s.w3.spin_large && !r.s.w3.spin_label, "spinner state landed")
}

@(test)
test_idle_wake_and_button_loading :: proc(t: ^testing.T) {
	r := rig_make(t, "button")
	defer rig_free(r)
	pump(t, r)
	_, armed := next_wake_ms(r.s)
	testing.expect(t, !armed, "plain button never wakes the host")
	testing.expect(t, !tick_timers(r.s), "idle tick is a no-op")
	click_id(t, r, "prop-btn-loading")
	pump(t, r)
	ms, armed2 := next_wake_ms(r.s)
	testing.expect(t, armed2 && ms == W3_TICK_MS, "loading button arms the 33ms wake")
	idx := find_node(r.s, "spec-btn")
	testing.expect(t, idx >= 0 && r.s.ctx.nodes[idx].c_value, "loading flag committed to node")
	before := r.s.w3.anim_phase
	testing.expect(t, tick_timers(r.s), "tick advances while loading")
	testing.expect(t, r.s.w3.anim_phase > before, "loading phase moved")
	click_id(t, r, "spec-btn")
	testing.expect(t, !event_has(r.s, "Button activated"), "loading button blocks clicks")
	click_id(t, r, "prop-btn-loading")
	pump(t, r)
	_, armed3 := next_wake_ms(r.s)
	testing.expect(t, !armed3, "clearing loading disarms the wake")

	r2 := rig_make(t, "text-field")
	defer rig_free(r2)
	pump(t, r2)
	_, armed4 := next_wake_ms(r2.s)
	testing.expect(t, !armed4, "text-field idle wake disarmed")
}

@(test)
test_button_async_wait_and_resolve :: proc(t: ^testing.T) {
	r := rig_make(t, "button")
	defer rig_free(r)
	pump(t, r)
	r.s.tt_clock_set = true
	r.s.tt_now_ms = 1000
	click_id(t, r, "prop-btn-sim-async")
	testing.expect(t, r.s.w3.btn_async_waiting, "async wait started")
	testing.expect(t, r.s.w3.btn_async_deadline == 3000, "deadline is now + 2s")
	testing.expect(t, event_has(r.s, "Async started"), "async start event")
	ms, armed := next_wake_ms(r.s)
	testing.expect(t, armed && ms == W3_TICK_MS, "async wait arms the 33ms wake")
	click_id(t, r, "spec-btn")
	testing.expect(t, event_has(r.s, "Async started"), "clicks blocked while waiting")
	resolved := false
	for _ in 0..<80 {
		r.s.tt_now_ms += 33
		_ = tick_timers(r.s)
		if !r.s.w3.btn_async_waiting {
			resolved = true
			break
		}
	}
	testing.expect(t, resolved, "async wait resolved at the deadline")
	pump(t, r)
	testing.expect(t, event_has(r.s, "Done!"), "resolve reports Done!")
	testing.expect(t, r.s.w3.anim_phase > 0, "phase advanced during the wait")
	_, armed2 := next_wake_ms(r.s)
	testing.expect(t, !armed2, "wake disarmed after resolve")
	click_id(t, r, "spec-btn")
	testing.expect(t, event_has(r.s, "Button activated"), "clicks resume after resolve")
}

@(test)
test_file_picker_specimen_and_simulated_drop :: proc(t: ^testing.T) {
	r := rig_make(t, "file-picker")
	defer rig_free(r)
	pump(t, r)
	idx := find_node(r.s, "spec-file-picker")
	testing.expect(t, idx >= 0, "file picker mounted")
	// Simulate the drop by hand so the hover frame is visible:
	// raw down/up commits the pending flag, next draw applies
	// it, the draw after dispatches Drop_Hover (highlight).
	x, y := center_of(r.s, "prop-file-sim-drop")
	testing.expect(t, x >= 0, "simulate button exists")
	send(t, r, ui.Event(ui.Pointer_Down{x = x, y = y, button = 1, serial = 7}))
	send(t, r, ui.Event(ui.Pointer_Up{x = x, y = y, button = 1, serial = 7}))
	again1, ok1 := draw(r.s, rig_canvas(r))
	testing.expect(t, ok1 && again1, "simulate click applies and asks for another frame")
	ack(r.s, true)
	free_all(context.temp_allocator)
	again2, ok2 := draw(r.s, rig_canvas(r))
	testing.expect(t, ok2 && again2, "hover frame asks for another frame")
	ack(r.s, true)
	free_all(context.temp_allocator)
	idx = find_node(r.s, "spec-file-picker")
	testing.expect(t, idx >= 0 && r.s.ctx.nodes[idx].c_value, "drop hover highlight latched")
	testing.expect(t, r.s.w3.fp_len == 0, "no path before the drop lands")
	pump(t, r)
	testing.expect(t, r.s.w3.fp_sim_stage == 0, "simulation finished")
	testing.expect(t, buf_string(r.s.w3.fp_buf[:], r.s.w3.fp_len) == W3_FP_DROP_PATH, "dropped path adopted")
	testing.expect(t, event_has(r.s, "File dropped: " + W3_FP_DROP_PATH), "drop event")
	// Browse (clicking the picker) adopts the sample path.
	click_id(t, r, "spec-file-picker")
	testing.expect(t, buf_string(r.s.w3.fp_buf[:], r.s.w3.fp_len) == W3_FP_SAMPLE_PATH, "browse adopts sample path")
	testing.expect(t, event_has(r.s, "Browse clicked"), "browse event")
	// The clear strip at the right edge clears.
	rect, rok := rect_of(r.s, "spec-file-picker")
	testing.expect(t, rok, "picker rect exists")
	click_at(t, r, rect.x + rect.w - 3, rect.y + rect.h / 2)
	testing.expect(t, r.s.w3.fp_len == 0, "clear strip clears the path")
	testing.expect(t, event_has(r.s, "File picker cleared"), "clear event")
	// Disabled ignores browse and the simulated drop.
	click_id(t, r, "prop-file-disabled")
	idx = find_node(r.s, "spec-file-picker")
	testing.expect(t, idx >= 0 && r.s.ctx.nodes[idx].c_disabled, "disabled committed")
	click_id(t, r, "spec-file-picker")
	testing.expect(t, r.s.w3.fp_len == 0, "disabled picker ignores browse clicks")
	click_id(t, r, "prop-file-sim-drop")
	pump(t, r)
	testing.expect(t, r.s.w3.fp_len == 0, "disabled picker ignores the simulated drop")
	click_id(t, r, "reset")
	testing.expect(t, !r.s.w3.fp_disabled && r.s.w3.fp_len == 0, "reset restores picker defaults")
}

@(test)
test_text_area_specimen :: proc(t: ^testing.T) {
	r := rig_make(t, "text-area")
	defer rig_free(r)
	pump(t, r)
	idx := find_node(r.s, "spec-text-area")
	testing.expect(t, idx >= 0, "text area mounted")
	testing.expect(t, strings.to_string(r.s.w3.ta) == W3_TA_SAMPLE, "sample text pre-filled")
	before_len := strings.builder_len(r.s.w3.ta)
	click_id(t, r, "spec-text-area")
	send(t, r, ui.Event(ui.Text_Input{bytes = transmute([]u8)string("X")}))
	pump(t, r)
	testing.expect(t, strings.builder_len(r.s.w3.ta) == before_len + 1, "typing inserts")
	testing.expect(t, strings.contains(strings.to_string(r.s.w3.ta), "X"), "typed text landed")
	testing.expect(t, event_has(r.s, "Text area changed"), "edit event")
	send(t, r, ui.Event(ui.Key{code = .Enter, down = true}))
	pump(t, r)
	testing.expect(t, strings.builder_len(r.s.w3.ta) == before_len + 2, "Enter inserts a newline")
	key(t, r, .Down)
	key(t, r, .Up)
	testing.expect(t, strings.builder_len(r.s.w3.ta) == before_len + 2, "Up/Down move the caret only")
	// Select all, copy to the in-memory clipboard, delete,
	// then paste back with Ctrl+V.
	send(t, r, ui.Event(ui.Key{code = .A, down = true, ctrl = true}))
	pump(t, r)
	send(t, r, ui.Event(ui.Key{code = .C, down = true, ctrl = true}))
	pump(t, r)
	testing.expect(t, r.s.polish.clip_len == strings.builder_len(r.s.w3.ta), "Ctrl+C copied the selection")
	copied := make([]u8, r.s.polish.clip_len)
	defer delete(copied)
	copy(copied, r.s.polish.clip_buf[:r.s.polish.clip_len])
	send(t, r, ui.Event(ui.Key{code = .Backspace, down = true}))
	pump(t, r)
	after_del := strings.builder_len(r.s.w3.ta)
	testing.expect(t, after_del < len(copied), "Backspace deleted the selection")
	send(t, r, ui.Event(ui.Key{code = .V, down = true, ctrl = true}))
	pump(t, r)
	testing.expect(t, strings.builder_len(r.s.w3.ta) == after_del + len(copied), "Ctrl+V pasted the clipboard")
	testing.expect(t, strings.to_string(r.s.w3.ta) == string(copied), "pasted text matches the clipboard")
	// Read-only blocks typing; Invalid/Disabled commit to the node.
	click_id(t, r, "prop-ta-readonly")
	idx = find_node(r.s, "spec-text-area")
	testing.expect(t, idx >= 0 && r.s.ctx.nodes[idx].c_read_only, "read-only committed")
	ro_len := strings.builder_len(r.s.w3.ta)
	click_id(t, r, "spec-text-area")
	send(t, r, ui.Event(ui.Text_Input{bytes = transmute([]u8)string("Y")}))
	pump(t, r)
	testing.expect(t, strings.builder_len(r.s.w3.ta) == ro_len, "read-only rejects typing")
	click_id(t, r, "prop-ta-invalid")
	idx = find_node(r.s, "spec-text-area")
	testing.expect(t, idx >= 0 && r.s.ctx.nodes[idx].c_invalid, "invalid committed")
	click_id(t, r, "prop-ta-disabled")
	idx = find_node(r.s, "spec-text-area")
	testing.expect(t, idx >= 0 && r.s.ctx.nodes[idx].c_disabled, "disabled committed")
	click_id(t, r, "reset")
	testing.expect(t, strings.to_string(r.s.w3.ta) == W3_TA_SAMPLE, "reset restores the sample")
	testing.expect(t, !r.s.w3.ta_read_only && !r.s.w3.ta_invalid && !r.s.w3.ta_disabled, "reset clears toggles")
}

@(test)
test_color_picker_specimen :: proc(t: ^testing.T) {
	r := rig_make(t, "color-picker")
	defer rig_free(r)
	pump(t, r)
	testing.expect(t, find_node(r.s, "spec-color-anchor") >= 0, "anchor row mounted")
	btn_idx := find_node(r.s, "spec-color-button")
	testing.expect(t, btn_idx >= 0, "preview button mounted")
	if btn_idx >= 0 {
	testing.expect(t, r.s.ctx.nodes[btn_idx].c_text == "#3A7BD5FF", "button shows live hex (with alpha)")
	}
	testing.expect(t, !r.s.w3.color_inline && !color_picker.is_popover_open(&r.s.w3.picker), "popover mode default, closed")
	testing.expect(t, color_picker.color(&r.s.w3.picker) == W3_COLOR_INITIAL, "initial color")
	btn, bok := rect_of(r.s, "spec-color-button")
	testing.expect(t, bok && btn.w > 24 && btn.h > 4, "button rect")
	if bok {
		testing.expect(t, pixel_at(r, btn.x + 17, btn.y + btn.h / 2) == u32(W3_COLOR_INITIAL), "button chip paints current color")
	}
		// Clicking the preview button opens the floating popover.
	click_id(t, r, "spec-color-button")
	testing.expect(t, color_picker.is_popover_open(&r.s.w3.picker), "button click opens popover")
	testing.expect(t, event_has(r.s, "Color picker opened"), "open event")
	pop := color_picker.popover_bounds(&r.s.w3.picker)
	testing.expect(t, pop.w > 0 && pop.h > 0 && pop.x >= 12 && pop.y >= 12 && pop.x + pop.w <= W - 12 && pop.y + pop.h <= H - 12, "popover rect inside canvas margin")
	testing.expect(t, r.s.w3.picker.geom_valid, "picker painted inside popover")
		// Dragging inside the popover updates the color live.
	g := r.s.w3.picker.geom
	testing.expect(t, g.valid && g.sv.w > 32, "popover SV geometry laid out")
	send(t, r, ui.Event(ui.Pointer_Down{x = i32(g.cx), y = i32(g.cy), button = 1, serial = 7}))
	pump(t, r)
	testing.expect(t, color_picker.color(&r.s.w3.picker) != W3_COLOR_INITIAL, "popover SV drag changed the color")
	testing.expect(t, event_has(r.s, "Color changed: #"), "color change event")
	send(t, r, ui.Event(ui.Pointer_Up{x = i32(g.cx), y = i32(g.cy), button = 1, serial = 7}))
	pump(t, r)
		// A preset swatch click inside the popover selects it.
	g = r.s.w3.picker.geom
	testing.expect(t, g.preset_n == 16 && g.presets[12].w > 0, "16 presets in popover")
	click_at(t, r, g.presets[12].x + g.presets[12].w / 2, g.presets[12].y + g.presets[12].h / 2)
	testing.expect(t, color_picker.color(&r.s.w3.picker) == canvas.Color(0xff3b82f6), "preset blue selected")
		// An outside click closes the popover.
	click_at(t, r, 5, 5)
	testing.expect(t, !color_picker.is_popover_open(&r.s.w3.picker), "outside click closes popover")
		// Reopen, then Escape closes it again.
	click_id(t, r, "spec-color-button")
	testing.expect(t, color_picker.is_popover_open(&r.s.w3.picker), "popover reopened")
	send(t, r, ui.Event(ui.Key{code = .Escape, down = true}))
	pump(t, r)
	testing.expect(t, !color_picker.is_popover_open(&r.s.w3.picker), "Escape closes popover")
		// Inline mode embeds the picker over the spacer anchor.
	click_id(t, r, "prop-color-inline")
	testing.expect(t, r.s.w3.color_inline, "inline toggle landed")
	testing.expect(t, find_node(r.s, "spec-color-button") < 0, "preview button gone inline")
	anchor, aok := rect_of(r.s, "spec-color-anchor")
	testing.expect(t, aok && anchor.w > 0 && anchor.h > 0, "inline anchor mounted")
	testing.expect(t, r.s.w3.picker.geom_valid, "inline picker painted")
	g = color_picker.compute_geom(wave3_color_config(r.s))
	testing.expect(t, g.valid && g.preset_n == 16, "inline geometry has 16 presets")
	before := color_picker.color(&r.s.w3.picker)
	click_at(t, r, g.sv.x + g.sv.w / 2, g.sv.y + g.sv.h / 2)
	testing.expect(t, color_picker.color(&r.s.w3.picker) != before, "inline SV drag changed the color")
		// Alpha / swatches toggles reshape the geometry.
	click_id(t, r, "prop-color-alpha")
	testing.expect(t, !r.s.w3.color_show_alpha, "alpha toggle landed")
	g = color_picker.compute_geom(wave3_color_config(r.s))
	testing.expect(t, !g.show_alpha, "alpha bar gone from geometry")
	click_id(t, r, "prop-color-swatches")
	g = color_picker.compute_geom(wave3_color_config(r.s))
	testing.expect(t, !r.s.w3.color_show_swatches && g.preset_n == 0, "swatches gone from geometry")
		// Disabled ignores picker input entirely.
	click_id(t, r, "prop-color-disabled")
	before = color_picker.color(&r.s.w3.picker)
	g = color_picker.compute_geom(wave3_color_config(r.s))
	click_at(t, r, g.sv.x + g.sv.w / 2, g.sv.y + g.sv.h / 2)
	testing.expect(t, color_picker.color(&r.s.w3.picker) == before, "disabled picker ignores drags")
		// Reset restores everything, back to popover mode.
	click_id(t, r, "reset")
	testing.expect(t, color_picker.color(&r.s.w3.picker) == W3_COLOR_INITIAL, "reset restores the initial color")
	testing.expect(t, r.s.w3.color_show_alpha && r.s.w3.color_show_swatches && !r.s.w3.color_disabled && !r.s.w3.color_inline, "reset restores toggles")
	testing.expect(t, !color_picker.is_popover_open(&r.s.w3.picker), "reset leaves popover closed")
		// A disabled preview button does not open the popover.
	click_id(t, r, "prop-color-disabled")
	click_id(t, r, "spec-color-button")
	testing.expect(t, !color_picker.is_popover_open(&r.s.w3.picker), "disabled button does not open popover")
}
