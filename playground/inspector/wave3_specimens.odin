// Wave-3 specimens: spinner, file picker, multi-line text area
// and the ImGui-style color picker, plus the async waiting
// controls on the button specimen (moved here from build.odin
// for the line cap, together with specimen_button/props_button
// and the shared kind selector arrays). Builds record only
// provisional results into s.pend.w3; state lands after a
// committed frame via apply_wave3_pending. Slow animations are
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

import "onaz:gfx/canvas"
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
	ta_buf: [512]u8,
	ta_len: int,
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

// Wave3_Pending is the provisional counterpart, embedded in
// Pending as pend.w3.
Wave3_Pending :: struct {
	btn_loading_set: bool,
	btn_loading: bool,
	btn_kind_set: bool,
	btn_kind: int,
	btn_async_set: bool,
	spin_kind_set: bool,
	spin_kind: int,
	spin_large_set: bool,
	spin_large: bool,
	spin_label_set: bool,
	spin_label: bool,
	fp_browse_set: bool,
	fp_clear_set: bool,
	fp_dropped_set: bool,
	fp_dropped_path: string,
	fp_disabled_set: bool,
	fp_disabled: bool,
	fp_sim_set: bool,
	ta_text_set: bool,
	ta_text: string,
	ta_read_only_set: bool,
	ta_read_only: bool,
	ta_invalid_set: bool,
	ta_invalid: bool,
	ta_disabled_set: bool,
	ta_disabled: bool,
	color_alpha_set: bool,
	color_alpha: bool,
	color_swatches_set: bool,
	color_swatches: bool,
	color_disabled_set: bool,
	color_disabled: bool,
	color_inline_set: bool,
	color_inline: bool,
	color_pop_open_set: bool,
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

// --- defaults and pending application ---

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
	s.w3.ta_len = set_buf(s.w3.ta_buf[:], W3_TA_SAMPLE)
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

apply_wave3_pending :: proc(s: ^State, p: Pending) -> bool {
	again := false
	if p.w3.btn_loading_set {
		s.w3.btn_loading = p.w3.btn_loading
		again = true
	}
	if p.w3.btn_kind_set {
		s.w3.btn_loading_kind = clamp(p.w3.btn_kind, 0, 2)
		again = true
	}
	if p.w3.btn_async_set && !s.w3.btn_async_waiting {
		s.w3.btn_async_waiting = true
		s.w3.btn_async_deadline = tooltip_now_ms(s) + W3_ASYNC_MS
		again = true
	}
	if p.w3.spin_kind_set {
		s.w3.spin_kind = clamp(p.w3.spin_kind, 0, 2)
		again = true
	}
	if p.w3.spin_large_set {
		s.w3.spin_large = p.w3.spin_large
		again = true
	}
	if p.w3.spin_label_set {
		s.w3.spin_label = p.w3.spin_label
		again = true
	}
	if p.w3.fp_browse_set {
		s.w3.fp_len = set_buf(s.w3.fp_buf[:], W3_FP_SAMPLE_PATH)
		again = true
	}
	if p.w3.fp_clear_set {
		s.w3.fp_len = 0
		again = true
	}
	if p.w3.fp_dropped_set {
		s.w3.fp_len = set_buf(s.w3.fp_buf[:], p.w3.fp_dropped_path)
		again = true
	}
	if p.w3.fp_disabled_set {
		s.w3.fp_disabled = p.w3.fp_disabled
		again = true
	}
	if p.w3.fp_sim_set && s.w3.fp_sim_stage == 0 {
		s.w3.fp_sim_stage = 1
		again = true
	}
	if p.w3.ta_text_set {
		s.w3.ta_len = set_buf(s.w3.ta_buf[:], p.w3.ta_text)
		again = true
	}
	if p.w3.ta_read_only_set {
		s.w3.ta_read_only = p.w3.ta_read_only
		again = true
	}
	if p.w3.ta_invalid_set {
		s.w3.ta_invalid = p.w3.ta_invalid
		again = true
	}
	if p.w3.ta_disabled_set {
		s.w3.ta_disabled = p.w3.ta_disabled
		again = true
	}
	if p.w3.color_alpha_set {
		s.w3.color_show_alpha = p.w3.color_alpha
		again = true
	}
	if p.w3.color_swatches_set {
		s.w3.color_show_swatches = p.w3.color_swatches
		again = true
	}
	if p.w3.color_disabled_set {
		s.w3.color_disabled = p.w3.color_disabled
		again = true
	}
	if p.w3.color_inline_set {
		s.w3.color_inline = p.w3.color_inline
		if p.w3.color_inline {
			color_picker.close_popover(&s.w3.picker)
		}
		again = true
	}
	if p.w3.color_pop_open_set {
		color_picker.open_popover(&s.w3.picker)
		again = true
	}
	return again
}


// apply_text_target lands one staged text edit. Moved out of
// apply_pending in inspector.odin (procedure line cap;
// behaviour unchanged).
apply_text_target :: proc(s: ^State, p: Pending) -> bool {
	again := false
	switch p.text_target {
	case .None:
	case .Button_Label:
		s.btn_label_len = set_buf(s.btn_label[:], p.text_value)
		again = true
	case .Checkbox_Label:
		s.chk_label_len = set_buf(s.chk_label[:], p.text_value)
		again = true
	case .Text_Value:
		s.text_value_len = set_buf(s.text_value[:], p.text_value)
		again = true
	case .Text_Placeholder:
		s.text_ph_len = set_buf(s.text_ph[:], p.text_value)
		again = true
	case .Label_Text:
		s.label_text_len = set_buf(s.label_text[:], p.text_value)
		again = true
	case .Popover_Body:
		s.pop_body_len = set_buf(s.pop_body[:], p.text_value)
		again = true
	case .Popup_Confirm:
		s.popup_confirm_len = set_buf(s.popup_confirm[:], p.text_value)
		again = true
	}
	return again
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
	text := buf_string(s.btn_label[:], s.btn_label_len)
	loading := s.w3.btn_loading || s.w3.btn_async_waiting
	if w_button(s, "spec-btn", text, {
		kind = s.btn_kind, disabled = s.btn_disabled, rounding = s.btn_rounding,
		corners = s.btn_corners, align = .Start,
		loading = loading, loading_kind = wave3_loading_kind(s.w3.btn_loading_kind),
		loading_label = W3_SPINNER_LABEL, loading_phase = s.w3.anim_phase,
	}) {
		fb_clear(s)
		fb_add(s, "Button activated: ")
		fb_add(s, text)
	}
}

props_button :: proc(s: ^State) {
	prop_text_row(s, "prop-btn-label-row", "prop-btn-label-cap", "prop-btn-label",
		"Label", buf_string(s.btn_label[:], s.btn_label_len), .Button_Label, "Button label changed")
	w_open_row(s, "prop-btn-kind-row", {gap = 8, pad = 0})
	w_label(s, "prop-btn-kind-cap", "Kind")
	for i in 0..<len(kind_ids) {
		kind: ui.Button_Kind = .Primary if kind_values[i] == s.btn_kind else .Default
		if w_button(s, kind_ids[i], kind_names[i], {kind = kind, align = .Start}) {
			s.pend.btn_kind_set = true
			s.pend.btn_kind = kind_values[i]
			fb_clear(s)
			fb_add(s, "Button kind: ")
			fb_add(s, kind_names[i])
		}
	}
	w_close(s)
	w_open_row(s, "prop-btn-load-row", {gap = 8, pad = 0})
	w_label(s, "prop-btn-load-cap", "Anim")
	for i in 0..<len(w3_load_names) {
		kind: ui.Button_Kind = .Primary if i == s.w3.btn_loading_kind else .Default
		if w_button(s, w3_load_ids_btn[i], w3_load_names[i], {kind = kind, align = .Start}) {
			s.pend.w3.btn_kind_set = true
			s.pend.w3.btn_kind = i
			fb_clear(s)
			fb_add(s, "Button anim: ")
			fb_add(s, w3_load_names[i])
		}
	}
	v := w_checkbox(s, "prop-btn-loading", "Loading", s.w3.btn_loading, {align = .Start})
	if v != s.w3.btn_loading {
		s.pend.w3.btn_loading_set = true
		s.pend.w3.btn_loading = v
		fb_clear(s)
		fb_add(s, "Button loading: ")
		fb_add(s, fb_bool(v))
	}
	w_close(s)
	props_button_rounding(s)
	w_open_row(s, "prop-btn-bottom-row", {gap = 8, pad = 0})
	d := w_checkbox(s, "prop-disabled", "Disabled", s.btn_disabled, {align = .Start})
	if d != s.btn_disabled {
		s.pend.disabled_set = true
		s.pend.disabled = d
		fb_clear(s)
		fb_add(s, "Button disabled: ")
		fb_add(s, fb_bool(d))
	}
	if w_button(s, "prop-btn-sim-async", "Simulate async (2s)", {align = .Start, disabled = s.w3.btn_async_waiting}) {
		s.pend.w3.btn_async_set = true
		fb_clear(s)
		fb_add(s, "Async started")
	}
	w_close(s)
}

// --- spinner specimen ---

specimen_spinner :: proc(s: ^State) {
	size: i32 = 32 if s.w3.spin_large else 16
	lbl := W3_SPINNER_LABEL if s.w3.spin_label else ""
	_ = ui.spinner(&s.ctx, "spec-spinner", s.w3.anim_phase, {
		kind = wave3_loading_kind(s.w3.spin_kind), size = size, label = lbl, align = .Start,
	})
}

props_spinner :: proc(s: ^State) {
	w_open_row(s, "prop-spin-kind-row", {gap = 8, pad = 0})
	w_label(s, "prop-spin-kind-cap", "Anim")
	for i in 0..<len(w3_load_names) {
		kind: ui.Button_Kind = .Primary if i == s.w3.spin_kind else .Default
		if w_button(s, w3_load_ids_spin[i], w3_load_names[i], {kind = kind, align = .Start}) {
			s.pend.w3.spin_kind_set = true
			s.pend.w3.spin_kind = i
			fb_clear(s)
			fb_add(s, "Spinner kind: ")
			fb_add(s, w3_load_names[i])
		}
	}
	w_close(s)
	w_open_row(s, "prop-spin-toggles-row", {gap = 8, pad = 0})
	big := w_checkbox(s, "prop-spin-large", "Large (32px)", s.w3.spin_large, {align = .Start})
	if big != s.w3.spin_large {
		s.pend.w3.spin_large_set = true
		s.pend.w3.spin_large = big
		fb_clear(s)
		fb_add(s, "Spinner large: ")
		fb_add(s, fb_bool(big))
	}
	lbl := w_checkbox(s, "prop-spin-label", "Show label", s.w3.spin_label, {align = .Start})
	if lbl != s.w3.spin_label {
		s.pend.w3.spin_label_set = true
		s.pend.w3.spin_label = lbl
		fb_clear(s)
		fb_add(s, "Spinner label: ")
		fb_add(s, fb_bool(lbl))
	}
	w_close(s)
}

// --- file picker specimen ---

specimen_file_picker :: proc(s: ^State) {
	path := buf_string(s.w3.fp_buf[:], s.w3.fp_len)
	res, _ := ui.file_picker(&s.ctx, "spec-file-picker", path, {
		placeholder = "Drop a file here or Browse", accept = ".zip,.pdf",
		disabled = s.w3.fp_disabled, align = .Start,
	})
	if res.dropped {
		s.pend.w3.fp_dropped_set = true
		s.pend.w3.fp_dropped_path = res.dropped_path
		fb_clear(s)
		fb_add(s, "File dropped: ")
		fb_add(s, res.dropped_path)
	} else if res.browse_clicked {
		s.pend.w3.fp_browse_set = true
		fb_clear(s)
		fb_add(s, "File picker: Browse clicked")
	} else if res.cleared {
		s.pend.w3.fp_clear_set = true
		fb_clear(s)
		fb_add(s, "File picker cleared")
	}
}

props_file_picker :: proc(s: ^State) {
	prop_toggle(s, "prop-file-disabled", "Disabled", &s.w3.fp_disabled,
		&s.pend.w3.fp_disabled_set, &s.pend.w3.fp_disabled, "File picker disabled: ")
	w_open_row(s, "prop-file-row", {gap = 8, pad = 0})
	if w_button(s, "prop-file-sim-drop", "Simulate drop", {align = .Start}) {
		s.pend.w3.fp_sim_set = true
		fb_clear(s)
		fb_add(s, "Simulating drop")
	}
	if w_button(s, "prop-file-clear", "Clear", {align = .Start, disabled = s.w3.fp_len == 0}) {
		s.pend.w3.fp_clear_set = true
		fb_clear(s)
		fb_add(s, "File picker cleared")
	}
	w_close(s)
}

// --- text area specimen ---

specimen_text_area :: proc(s: ^State) {
	out, changed, _ := ui.text_area(&s.ctx, "spec-text-area", buf_string(s.w3.ta_buf[:], s.w3.ta_len), {
		placeholder = "Notes...", rows = 5,
		read_only = s.w3.ta_read_only, invalid = s.w3.ta_invalid,
		disabled = s.w3.ta_disabled, grow = 1,
	})
	if changed {
		s.pend.w3.ta_text_set = true
		s.pend.w3.ta_text = out
		fb_clear(s)
		fb_add(s, "Text area changed")
	}
}

props_text_area :: proc(s: ^State) {
	w_open_row(s, "prop-ta-toggles-row", {gap = 8, pad = 0})
	ro := w_checkbox(s, "prop-ta-readonly", "Read-only", s.w3.ta_read_only, {align = .Start})
	if ro != s.w3.ta_read_only {
		s.pend.w3.ta_read_only_set = true
		s.pend.w3.ta_read_only = ro
		fb_clear(s)
		fb_add(s, "Text area read-only: ")
		fb_add(s, fb_bool(ro))
	}
	inv := w_checkbox(s, "prop-ta-invalid", "Invalid", s.w3.ta_invalid, {align = .Start})
	if inv != s.w3.ta_invalid {
		s.pend.w3.ta_invalid_set = true
		s.pend.w3.ta_invalid = inv
		fb_clear(s)
		fb_add(s, "Text area invalid: ")
		fb_add(s, fb_bool(inv))
	}
	dis := w_checkbox(s, "prop-ta-disabled", "Disabled", s.w3.ta_disabled, {align = .Start})
	if dis != s.w3.ta_disabled {
		s.pend.w3.ta_disabled_set = true
		s.pend.w3.ta_disabled = dis
		fb_clear(s)
		fb_add(s, "Text area disabled: ")
		fb_add(s, fb_bool(dis))
	}
	w_close(s)
}

// --- color picker specimen ---

wave3_color_config :: proc(s: ^State) -> color_picker.Config {
	return color_picker.Config{
		bounds = s.w3.color_bounds,
		show_alpha = s.w3.color_show_alpha,
		show_swatches = s.w3.color_show_swatches,
		disabled = s.w3.color_disabled,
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
	if s.w3.color_inline {
		_ = ui.spacer(&s.ctx, "spec-color-anchor", {size = W3_COLOR_MIN_H, grow = 1, align = .Stretch})
		w_open_row(s, "spec-color-value-row", {gap = 8, pad = 0})
		w_label(s, "spec-color-value-cap", "Color")
		buf: [10]u8
		w_label(s, "spec-color-value", wave3_color_hex(color_picker.color(&s.w3.picker), buf[:]), {grow = 1})
		w_close(s)
		return
	}
	// Default mode: a Color Preview Button showing the live
	// hex (the painted swatch chip is stamped inside it by
	// paint_color_stamp). Clicking it opens the floating
	// picker popover (provisional: lands via apply_wave3_pending
	// like the overlay triggers). The row keeps the anchor id
	// the catalog test looks up for this specimen.
	w_open_row(s, "spec-color-anchor", {gap = 8, pad = 0})
	w_label(s, "spec-color-value-cap", "Color")
	buf: [10]u8
	hexs := color_picker.format_hex(color_picker.color(&s.w3.picker), s.w3.color_show_alpha, buf[:])
	if w_button(s, "spec-color-button", hexs, {grow = 1, align = .Start, disabled = s.w3.color_disabled}) && !s.w3.color_disabled {
		s.pend.w3.color_pop_open_set = true
		fb_clear(s)
		fb_add(s, "Color picker opened")
	}
	w_close(s)
}

props_color_picker :: proc(s: ^State) {
	w_open_row(s, "prop-color-toggles-row", {gap = 8, pad = 0})
	a := w_checkbox(s, "prop-color-alpha", "Show alpha", s.w3.color_show_alpha, {align = .Start})
	if a != s.w3.color_show_alpha {
		s.pend.w3.color_alpha_set = true
		s.pend.w3.color_alpha = a
		fb_clear(s)
		fb_add(s, "Color alpha: ")
		fb_add(s, fb_bool(a))
	}
	sw := w_checkbox(s, "prop-color-swatches", "Show swatches", s.w3.color_show_swatches, {align = .Start})
	if sw != s.w3.color_show_swatches {
		s.pend.w3.color_swatches_set = true
		s.pend.w3.color_swatches = sw
		fb_clear(s)
		fb_add(s, "Color swatches: ")
		fb_add(s, fb_bool(sw))
	}
	dis := w_checkbox(s, "prop-color-disabled", "Disabled", s.w3.color_disabled, {align = .Start})
	if dis != s.w3.color_disabled {
		s.pend.w3.color_disabled_set = true
		s.pend.w3.color_disabled = dis
		fb_clear(s)
		fb_add(s, "Color disabled: ")
		fb_add(s, fb_bool(dis))
	}
	inl := w_checkbox(s, "prop-color-inline", "Inline", s.w3.color_inline, {align = .Start})
	if inl != s.w3.color_inline {
		s.pend.w3.color_inline_set = true
		s.pend.w3.color_inline = inl
		fb_clear(s)
		fb_add(s, "Color inline: ")
		fb_add(s, fb_bool(inl))
	}
	w_close(s)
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
		res, closed := color_picker.input_popover(&s.w3.picker, ev, wave3_color_config(s))
		if res.changed {
			buf: [10]u8
			fb_clear(s)
			fb_add(s, "Color changed: ")
			fb_add(s, wave3_color_hex(color_picker.color(&s.w3.picker), buf[:]))
			commit_event(s)
		}
		if res.changed || closed {
			_ = ui.context_damage_all(&s.ctx)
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
		_ = ui.context_damage_all(&s.ctx)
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

// paint_color_button_chip stamps the live rounded color
// swatch inside the Color Preview Button: a border-ringed
// disc at the button's left pad, filled with the current
// color (composited, so translucent colors blend over the
// button face).
paint_color_button_chip :: proc(s: ^State, c: ^canvas.Canvas, btn: canvas.Rect) {
	if btn.w <= 24 || btn.h <= 4 {
		return
	}
	cx := f32(btn.x) + 17
	cy := f32(btn.y) + f32(btn.h) / 2
	canvas.fill_circle(c, cx, cy, 8, s.th.border)
	canvas.fill_circle(c, cx, cy, 7, color_picker.color(&s.w3.picker))
}

// paint_color_stamp stamps the picker over the base paint
// (inspector.draw calls this after the dialog stamp). Inline
// draws over the anchor spacer rect (bounds stored for input
// routing, recomputed from the committed anchor every frame);
// popover mode stamps the button chip and, while open, the
// floating popover anchored at the button rect.
paint_color_stamp :: proc(s: ^State, c: ^canvas.Canvas) {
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
			w = min(anchor.w, W3_COLOR_W), h = anchor.h,
		}
		_ = color_picker.draw(&s.w3.picker, c^, wave3_color_config(s), s.ctx.text, s.th)
		return
	}
	btn, ok := rect_of(s, "spec-color-button")
	if !ok || btn.w <= 0 || btn.h <= 0 {
		s.w3.color_bounds = {}
		return
	}
	s.w3.color_bounds = btn
	paint_color_button_chip(s, c, btn)
	if color_picker.is_popover_open(&s.w3.picker) {
		_ = color_picker.draw_popover(&s.w3.picker, c^, btn, wave3_color_config(s), s.ctx.text, s.th)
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
