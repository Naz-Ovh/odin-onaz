// Wave-3 specimens: spinner, file picker, multi-line text area
// and the ImGui-style color picker, plus the async waiting
// controls on the button specimen (moved here from build.odin
// for the line cap, together with specimen_button/props_button
// and the shared kind selector arrays). Slow animations are
// driven zero-polling: inspector.next_wake_ms arms a 33ms wake
// while the spinner specimen or a loading/async button is
// active, tick_timers advances anim_phase (and resolves the
// simulated async wait at its deadline on the specimen clock),
// and draw itself never advances the phase, so idle frames
// never spin. The color picker is not a ui node: the specimen
// reserves a spacer anchor, paint_color_stamp draws the picker
// over the anchor rect after the base paint, and
// wave3_color_input routes pointer/key events to it before
// the base UI, mirroring the dialog specimen. Default mode
// is a Color Preview Button opening the floating popover
// (draw_popover stamped over the base paint, input_popover
// routing, outside click/Escape closes); Inline embeds the
// picker over the spacer anchor instead. The simulated
// drop dispatches Drop_Hover then File_Drop between frames
// (wave3_before_frame, before frame_begin) so the highlight
// paints for one frame before the drop lands. rect_of moved
// here from inspector.odin (line cap; behaviour unchanged).
package inspector

import "core:strings"
import "onaz:gfx/canvas"
import dl "onaz:gfx/display_list"
import color_picker "onaz:ui/color_picker"
import ui "onaz:ui"

// --- state ---

W3_TICK_MS :: 33
W3_ANIM_STEP :: f32(0.034)
W3_ASYNC_MS :: 2000
W3_COLOR_W :: 320
W3_COLOR_MIN_H :: 120
W3_SPINNER_LABEL :: "Loading"
W3_FP_SAMPLE_PATH :: "/home/user/Downloads/report.pdf"
W3_FP_DROP_PATH :: "/tmp/dropped-photo.png"
W3_TA_SAMPLE :: "Download queue\nSecond line for notes\nThird line for scrolling\nFourth line with an edit\nFifth line ends the sample"
W3_COLOR_INITIAL :: canvas.Color(0xff3a7bd5)

// Wave3_State is intentionally small (two fixed text buffers
// and the color picker state): inspector.State sits just
// under Odin's stack-object vet limit, and this stays well
// inside the remaining headroom with no buffer trims.
Wave3_State :: struct {
	btn_loading: bool,
	btn_loading_kind: int,
	btn_async_waiting: bool,
	btn_async_deadline: u64,
	anim_phase: f32,
	spin_kind: int,
	spin_large: bool,
	spin_label: bool,
	fp_buf: [256]u8,
	fp_len: int,
	fp_disabled: bool,
	fp_sim_stage: int,
	ta: strings.Builder, // over ta_buf
	ta_buf: [512]u8,
	ta_read_only: bool,
	ta_invalid: bool,
	ta_disabled: bool,
	picker: color_picker.State,
	color_bounds: canvas.Rect,
	color_show_alpha: bool,
	color_show_swatches: bool,
	color_disabled: bool,
	color_inline: bool,
}

// rect_of finds a committed node's rect by id. Moved from
// inspector.odin (line cap; behaviour unchanged).
rect_of :: proc(s: ^State, id: string) -> (canvas.Rect, bool) {
	for i in 0..<len(s.ctx.nodes) {
		n := &s.ctx.nodes[i]
		if n.used && !n.staged_new && n.c_id == id {
			return n.c_rect, n.c_rect.w > 0 && n.c_rect.h > 0
		}
	}
	return {}, false
}

// --- defaults ---

reset_wave3_specimens :: proc(s: ^State) {
	s.w3.btn_loading = false
	s.w3.btn_loading_kind = 0
	s.w3.btn_async_waiting = false
	s.w3.btn_async_deadline = 0
	s.w3.anim_phase = 0
	s.w3.spin_kind = 0
	s.w3.spin_large = false
	s.w3.spin_label = true
	s.w3.fp_len = 0
	s.w3.fp_disabled = false
	s.w3.fp_sim_stage = 0
	text_over(&s.w3.ta, s.w3.ta_buf[:], W3_TA_SAMPLE)
	s.w3.ta_read_only = false
	s.w3.ta_invalid = false
	s.w3.ta_disabled = false
	color_picker.init(&s.w3.picker, W3_COLOR_INITIAL)
	s.w3.color_bounds = {}
	s.w3.color_show_alpha = true
	s.w3.color_show_swatches = true
	s.w3.color_disabled = false
	s.w3.color_inline = false
}

// --- animation clock (33ms host wake while active) ---

wave3_loading_kind :: proc(i: int) -> ui.Loading_Kind {
	switch i {
	case 1:
		return .Dots
	case 2:
		return .Pulse
	}
	return .Spinner
}

// wave3_anim_active gates the 33ms wake: only the spinner
// specimen and a loading or async-waiting button animate.
// Every other specimen stays at zero idle CPU.
wave3_anim_active :: proc(s: ^State) -> bool {
	if s.comp == .Spinner {
		return true
	}
	return s.comp == .Button && (s.w3.btn_loading || s.w3.btn_async_waiting)
}

// wave3_tick advances the shared animation phase by one 33ms
// step while active and resolves a finished simulated async
// wait (Done! in the event bar). Called from tick_timers
// between frames; reports true when a redraw is needed.
wave3_tick :: proc(s: ^State) -> bool {
	changed := false
	if wave3_anim_active(s) {
		s.w3.anim_phase += W3_ANIM_STEP
		if s.w3.anim_phase >= 1 {
			s.w3.anim_phase -= 1
		}
		changed = true
	}
	if s.w3.btn_async_waiting && s.comp == .Button && tooltip_now_ms(s) >= s.w3.btn_async_deadline {
		s.w3.btn_async_waiting = false
		fb_clear(s)
		fb_add(s, "Done!")
		commit_event(s)
		_ = ui.context_damage_all(&s.ctx)
		changed = true
	}
	return changed
}

// wave3_before_frame runs the simulated file drop between
// frames: stage 1 dispatches Drop_Hover (the highlight paints
// this frame), stage 2 dispatches File_Drop (the build then
// reports the dropped path). Runs before frame_begin while
// committed nodes are still valid, like the tooltip tick.
wave3_before_frame :: proc(s: ^State) -> bool {
	if s.w3.fp_sim_stage == 1 {
		s.w3.fp_sim_stage = 2
		if fp, ok := rect_of(s, "spec-file-picker"); ok {
			_, _ = ui.dispatch(&s.ctx, ui.Event(ui.Drop_Hover{x = fp.x + fp.w / 2, y = fp.y + fp.h / 2}))
			return true
		}
		s.w3.fp_sim_stage = 0
		return false
	}
	if s.w3.fp_sim_stage == 2 {
		s.w3.fp_sim_stage = 0
		if fp, ok := rect_of(s, "spec-file-picker"); ok {
			_, _ = ui.dispatch(&s.ctx, ui.Event(ui.File_Drop{x = fp.x + fp.w / 2, y = fp.y + fp.h / 2, path = W3_FP_DROP_PATH}))
			return true
		}
	}
	return false
}

// --- button specimen with async waiting (moved from build.odin) ---

kind_ids := [4]string{"prop-kind-primary", "prop-kind-default", "prop-kind-ghost", "prop-kind-danger"}
kind_names := [4]string{"Primary", "Default", "Ghost", "Danger"}
kind_values := [4]ui.Button_Kind{.Primary, .Default, .Ghost, .Danger}

w3_load_names := [3]string{"Spinner", "Dots", "Pulse"}
w3_load_ids_btn := [3]string{"prop-btn-load-spinner", "prop-btn-load-dots", "prop-btn-load-pulse"}
w3_load_ids_spin := [3]string{"prop-spin-kind-spinner", "prop-spin-kind-dots", "prop-spin-kind-pulse"}

specimen_button :: proc(s: ^State) {
	text := strings.to_string(s.btn_label)
	if ui.button(&s.ctx, text, {
		id = "spec-btn", kind = s.btn_kind, disabled = s.btn_disabled, rounding = s.btn_rounding,
		corners = s.btn_corners, align = .Start,
		loading = s.w3.btn_loading || s.w3.btn_async_waiting, loading_kind = wave3_loading_kind(s.w3.btn_loading_kind),
		loading_label = W3_SPINNER_LABEL, loading_phase = s.w3.anim_phase,
	}) {
		note(s, "Button activated: ", text)
	}
}

w3_load_values := [3]int{0, 1, 2}

kind_name :: proc(kind: ui.Button_Kind) -> string {
	for value, i in kind_values {
		if value == kind {
			return kind_names[i]
		}
	}
	return ""
}

props_button :: proc(s: ^State) {
	prop_text_row(s, "prop-btn-label", "Label", &s.btn_label, "Button label changed")
	ui.row(&s.ctx, {gap = 8, pad = 0})
	ui.label(&s.ctx, "Kind")
	if prop_choice(s, kind_ids[:], kind_names[:], kind_values[:], &s.btn_kind) {
		note(s, "Button kind: ", kind_name(s.btn_kind))
	}
	ui.end(&s.ctx)
	ui.row(&s.ctx, {gap = 8, pad = 0})
	ui.label(&s.ctx, "Anim")
	if prop_choice(s, w3_load_ids_btn[:], w3_load_names[:], w3_load_values[:], &s.w3.btn_loading_kind) {
		note(s, "Button anim: ", w3_load_names[s.w3.btn_loading_kind])
	}
	prop_toggle(s, "prop-btn-loading", "Loading", &s.w3.btn_loading, "Button loading: ")
	ui.end(&s.ctx)
	props_button_rounding(s)
	ui.row(&s.ctx, {gap = 8, pad = 0})
	prop_toggle(s, "prop-disabled", "Disabled", &s.btn_disabled, "Button disabled: ")
	if ui.button(&s.ctx, "Simulate async (2s)", {id = "prop-btn-sim-async", align = .Start, disabled = s.w3.btn_async_waiting}) {
		s.w3.btn_async_waiting = true
		s.w3.btn_async_deadline = tooltip_now_ms(s) + W3_ASYNC_MS
		note(s, "Async started")
	}
	ui.end(&s.ctx)
}

// --- spinner specimen ---

specimen_spinner :: proc(s: ^State) {
	ui.spinner(&s.ctx, s.w3.anim_phase, {
		id = "spec-spinner", kind = wave3_loading_kind(s.w3.spin_kind), size = 32 if s.w3.spin_large else 16,
		label = W3_SPINNER_LABEL if s.w3.spin_label else "", align = .Start,
	})
}

props_spinner :: proc(s: ^State) {
	ui.row(&s.ctx, {gap = 8, pad = 0})
	ui.label(&s.ctx, "Anim")
	if prop_choice(s, w3_load_ids_spin[:], w3_load_names[:], w3_load_values[:], &s.w3.spin_kind) {
		note(s, "Spinner kind: ", w3_load_names[s.w3.spin_kind])
	}
	ui.end(&s.ctx)
	ui.row(&s.ctx, {gap = 8, pad = 0})
	prop_toggle(s, "prop-spin-large", "Large (32px)", &s.w3.spin_large, "Spinner large: ")
	prop_toggle(s, "prop-spin-label", "Show label", &s.w3.spin_label, "Spinner label: ")
	ui.end(&s.ctx)
}

// --- file picker specimen ---

specimen_file_picker :: proc(s: ^State) {
	res := ui.file_picker(&s.ctx, buf_string(s.w3.fp_buf[:], s.w3.fp_len), {
		id = "spec-file-picker", placeholder = "Drop a file here or Browse", accept = ".zip,.pdf",
		disabled = s.w3.fp_disabled, align = .Start,
	})
	if res.dropped {
		note(s, "File dropped: ", res.dropped_path)
		s.w3.fp_len = set_buf(s.w3.fp_buf[:], res.dropped_path)
	} else if res.browse_clicked {
		s.w3.fp_len = set_buf(s.w3.fp_buf[:], W3_FP_SAMPLE_PATH)
		note(s, "File picker: Browse clicked")
	} else if res.cleared {
		s.w3.fp_len = 0
		note(s, "File picker cleared")
	}
}

props_file_picker :: proc(s: ^State) {
	prop_toggle(s, "prop-file-disabled", "Disabled", &s.w3.fp_disabled, "File picker disabled: ")
	ui.row(&s.ctx, {gap = 8, pad = 0})
	if ui.button(&s.ctx, "Simulate drop", {id = "prop-file-sim-drop", align = .Start}) {
		if s.w3.fp_sim_stage == 0 {
			s.w3.fp_sim_stage = 1
		}
		note(s, "Simulating drop")
	}
	if ui.button(&s.ctx, "Clear", {align = .Start, disabled = s.w3.fp_len == 0}) {
		s.w3.fp_len = 0
		note(s, "File picker cleared")
	}
	ui.end(&s.ctx)
}

// --- text area specimen ---

specimen_text_area :: proc(s: ^State) {
	if ui.text_area(&s.ctx, &s.w3.ta, {
		id = "spec-text-area", placeholder = "Notes...", rows = 5,
		read_only = s.w3.ta_read_only, invalid = s.w3.ta_invalid,
		disabled = s.w3.ta_disabled, grow = 1,
	}) {
		note(s, "Text area changed")
	}
}

props_text_area :: proc(s: ^State) {
	ui.row(&s.ctx, {gap = 8, pad = 0})
	prop_toggle(s, "prop-ta-readonly", "Read-only", &s.w3.ta_read_only, "Text area read-only: ")
	prop_toggle(s, "prop-ta-invalid", "Invalid", &s.w3.ta_invalid, "Text area invalid: ")
	prop_toggle(s, "prop-ta-disabled", "Disabled", &s.w3.ta_disabled, "Text area disabled: ")
	ui.end(&s.ctx)
}

// --- color picker specimen ---

wave3_color_config :: proc(s: ^State) -> color_picker.Config {
	return color_picker.Config{
		bounds = s.w3.color_bounds,
		show_alpha = s.w3.color_show_alpha,
		show_swatches = s.w3.color_show_swatches,
		disabled = s.w3.color_disabled,
		scale = ui.scale_of(&s.ctx),
	}
}

// wave3_color_hex formats c as "#aarrggbb" into buf (>= 9 bytes).
wave3_color_hex :: proc(c: canvas.Color, buf: []u8) -> string {
	if len(buf) < 9 {
		return ""
	}
	digits := "0123456789abcdef"
	v := u32(c)
	n := 1
	buf[0] = '#'
	for i in 0..<8 {
		buf[n] = digits[int((v >> u32(28 - 4 * i)) & 0xf)]
		n += 1
	}
	return string(buf[:n])
}

specimen_color_picker :: proc(s: ^State) {
	buf: [10]u8
	if s.w3.color_inline {
		ui.spacer(&s.ctx, {id = "spec-color-anchor", size = W3_COLOR_MIN_H, grow = 1, align = .Stretch})
		ui.row(&s.ctx, {gap = 8, pad = 0})
		ui.label(&s.ctx, "Color")
		ui.label(&s.ctx, wave3_color_hex(color_picker.color(&s.w3.picker), buf[:]), {grow = 1})
		ui.end(&s.ctx)
		return
	}
	// Default mode: a Color Preview Button showing the live
	// hex (the painted swatch chip is stamped inside it by
	// paint_color_stamp). Clicking it opens the floating
	// picker popover. The row keeps the anchor id
	// the catalog test looks up for this specimen.
	ui.row(&s.ctx, {id = "spec-color-anchor", gap = 8, pad = 0})
	ui.label(&s.ctx, "Color")
	hexs := color_picker.format_hex(color_picker.color(&s.w3.picker), s.w3.color_show_alpha, buf[:])
	if ui.button(&s.ctx, hexs, {id = "spec-color-button", grow = 1, align = .Start, disabled = s.w3.color_disabled, style = {pad_x = COLOR_CHIP_ROOM}}) && !s.w3.color_disabled {
		color_picker.open_popover(&s.w3.picker)
		note(s, "Color picker opened")
	}
	ui.end(&s.ctx)
}

props_color_picker :: proc(s: ^State) {
	ui.row(&s.ctx, {gap = 8, pad = 0})
	prop_toggle(s, "prop-color-alpha", "Show alpha", &s.w3.color_show_alpha, "Color alpha: ")
	prop_toggle(s, "prop-color-swatches", "Show swatches", &s.w3.color_show_swatches, "Color swatches: ")
	prop_toggle(s, "prop-color-disabled", "Disabled", &s.w3.color_disabled, "Color disabled: ")
	if prop_toggle(s, "prop-color-inline", "Inline", &s.w3.color_inline, "Color inline: ") && s.w3.color_inline {
		color_picker.close_popover(&s.w3.picker)
	}
	ui.end(&s.ctx)
}

// wave3_color_popover_open reports the floating picker
// popover state (inspector.draw forces a full repaint while
// it is open, like the overlay and dialog stamps).
wave3_color_popover_open :: proc(s: ^State) -> bool {
	return s != nil && s.comp == .Color_Picker && color_picker.is_popover_open(&s.w3.picker)
}

// wave3_color_input routes one event to the color picker
// while its specimen is active. With the popover open it is
// modal: every event goes to input_popover and nothing
// reaches the base UI (outside click / Escape closes it).
// Inline, handled events (drags, swatch/preview clicks,
// focused arrows) never reach the base UI. A color change
// reports in the event bar at once; popover-mode closed
// leaves events to the base UI so the button can activate.
wave3_color_input :: proc(s: ^State, ev: ui.Event) -> bool {
	if s.comp != .Color_Picker {
		return false
	}
	if color_picker.is_popover_open(&s.w3.picker) {
		res, _ := color_picker.input_popover(&s.w3.picker, ev, wave3_color_config(s))
		if res.changed {
			buf: [10]u8
			fb_clear(s)
			fb_add(s, "Color changed: ")
			fb_add(s, wave3_color_hex(color_picker.color(&s.w3.picker), buf[:]))
			commit_event(s)
		}
		return true
	}
	if !s.w3.color_inline {
		return false
	}
	res := color_picker.input(&s.w3.picker, ev, wave3_color_config(s))
	if res.changed {
		buf: [10]u8
		fb_clear(s)
		fb_add(s, "Color changed: ")
		fb_add(s, wave3_color_hex(color_picker.color(&s.w3.picker), buf[:]))
		commit_event(s)
	}
	return res.handled
}

// wave3_cursor_kind claims the cursor while the specimen is
// active (see cursor.odin): over the popover panel it answers
// for the panel (Pointer over picker hot zones and mid-drag,
// Default elsewhere on the panel), inline over picker hot
// zones, and not at all otherwise.
wave3_cursor_kind :: proc(s: ^State) -> (ui.Cursor_Kind, bool) {
	if s.comp != .Color_Picker {
		return .Default, false
	}
	if color_picker.is_popover_open(&s.w3.picker) {
		cfg := wave3_color_config(s)
		cfg.bounds = color_picker.popover_bounds(&s.w3.picker)
		return color_picker.cursor_kind(&s.w3.picker, cfg), true
	}
	if !s.w3.color_inline {
		return .Default, false
	}
	ck := color_picker.cursor_kind(&s.w3.picker, wave3_color_config(s))
	return ck, ck == .Pointer
}

// COLOR_CHIP_ROOM is the padding that keeps the hex text clear of the disc.
COLOR_CHIP_ROOM :: 32

// record_color_button_chip records the swatch disc inside the Color Preview Button.
record_color_button_chip :: proc(s: ^State, l: ^dl.List, btn: canvas.Rect) {
	scale := ui.scale_of(&s.ctx)
	if btn.w <= ui.scale_at(scale, 24) || btn.h <= ui.scale_at(scale, 4) {
		return
	}
	u := f32(scale) / 1000
	cx := f32(btn.x) + 17 * u
	cy := f32(btn.y) + f32(btn.h) / 2
	dl.fill_circle(l, cx, cy, 8 * u, s.th.border)
	dl.fill_circle(l, cx, cy, 7 * u, color_picker.color(&s.w3.picker))
}

// record_color_stamp records the color picker or popover button chip into l.
record_color_stamp :: proc(s: ^State, l: ^dl.List, width, height: i32) {
	if s.comp != .Color_Picker {
		return
	}
	if s.w3.color_inline {
		anchor, ok := rect_of(s, "spec-color-anchor")
		if !ok || anchor.w <= 0 || anchor.h <= 0 {
			return
		}
		s.w3.color_bounds = canvas.Rect{
			x = anchor.x, y = anchor.y,
			w = min(anchor.w, ui.scale_at(ui.scale_of(&s.ctx), W3_COLOR_W)), h = anchor.h,
		}
		_ = color_picker.record(&s.w3.picker, l, wave3_color_config(s), s.ctx.text, s.th)
		return
	}
	btn, ok := rect_of(s, "spec-color-button")
	if !ok || btn.w <= 0 || btn.h <= 0 {
		s.w3.color_bounds = {}
		return
	}
	s.w3.color_bounds = btn
	record_color_button_chip(s, l, btn)
	if color_picker.is_popover_open(&s.w3.picker) {
		_ = color_picker.record_popover(&s.w3.picker, l, width, height, btn, wave3_color_config(s), s.ctx.text, s.th)
	}
}

// --- dispatch (one call from build.odin per switch) ---

specimen_wave3 :: proc(s: ^State) {
	#partial switch s.comp {
	case .Spinner:
		specimen_spinner(s)
	case .File_Picker:
		specimen_file_picker(s)
	case .Text_Area:
		specimen_text_area(s)
	case .Color_Picker:
		specimen_color_picker(s)
	case:
	}
}

props_wave3 :: proc(s: ^State) {
	#partial switch s.comp {
	case .Spinner:
		props_spinner(s)
	case .File_Picker:
		props_file_picker(s)
	case .Text_Area:
		props_text_area(s)
	case .Color_Picker:
		props_color_picker(s)
	case:
	}
}
