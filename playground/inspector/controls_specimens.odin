// Toggle, radio, slider, separator, context-menu and tooltip
// specimens over onaz:ui controls, onaz:ui/overlay and
// onaz:ui/tooltip. Like the other specimen files, builds only
// record provisional results into s.pend; state lands after a
// committed frame via apply_controls_pending. Context-menu and
// tooltip event handling lives here and is delegated to from
// inspector.odin / overlay_specimens.odin in one or two lines.
package inspector

import "core:time"
import dl "onaz:gfx/display_list"
import overlay "onaz:ui/overlay"
import toast "onaz:ui/toast"
import tooltip "onaz:ui/tooltip"
import dialog "onaz:ui/dialog"
import ui "onaz:ui"

// --- defaults and pending application ---

reset_controls_specimens :: proc(s: ^State) {
	s.tog_on = true
	s.tog_disabled = false
	s.radio_selected = 1
	s.radio_disabled = false
	s.slider_val = 40
	s.slider_stepped = false
	s.slider_disabled = false
	s.sep_size = 16
	s.ctx_disabled = false
	s.ctx_last = -1
	s.ctx_anchor = {}
	s.ctx_anchor_set = false
	s.tt = {}
	s.tt_side = 0
	s.tt_instant = false
	s.tt_now_ms = 0
	s.tt_clock_set = false
	reset_button_specimens(s)
}

apply_controls_pending :: proc(s: ^State, p: Pending) -> bool {
	again := false
	if p.tog_on_set {
		s.tog_on = p.tog_on
		again = true
	}
	if p.radio_sel_set {
		s.radio_selected = clamp(p.radio_sel, 0, 2)
		again = true
	}
	if p.slider_val_set {
		s.slider_val = clamp(p.slider_val, 0, 100)
		again = true
	}
	if p.slider_step_set {
		s.slider_stepped = p.slider_stepped
		again = true
	}
	if p.sep_size_set {
		s.sep_size = clamp(p.sep_size, 4, 32)
		again = true
	}
	if p.tt_side_set {
		s.tt_side = clamp(p.tt_side, 0, 4)
		again = true
	}
	if p.tt_instant_set {
		s.tt_instant = p.tt_instant
		again = true
	}
	if p.ctx_anchor_clear_set {
		s.ctx_anchor = {}
		s.ctx_anchor_set = false
		again = true
	}
	if p.ctx_clear_set {
		s.ctx_last = -1
		again = true
	}
	return again
}

// --- toggle ---

specimen_toggle :: proc(s: ^State) {
	w_open_row(s, "spec-toggle-row", {gap = 8, pad = 0})
	changed, _ := ui.toggle(&s.ctx, "spec-toggle", "Notifications", s.tog_on, {disabled = s.tog_disabled, align = .Start})
	if changed {
		s.pend.tog_on_set = true
		s.pend.tog_on = !s.tog_on
		fb_clear(s)
		fb_add(s, "Toggle: ")
		fb_add(s, fb_bool(!s.tog_on))
	}
	w_label(s, "spec-toggle-value", fb_bool(s.tog_on))
	w_close(s)
}

props_toggle :: proc(s: ^State) {
	prop_disabled(s, s.tog_disabled)
}

// --- radio ---

radio_ids := [3]string{"spec-radio-fast", "spec-radio-balanced", "spec-radio-quiet"}
radio_labels := [3]string{"Fast", "Balanced", "Quiet"}

specimen_radio :: proc(s: ^State) {
	w_open_col(s, "spec-radio-col", {gap = 6, pad = 0})
	for i in 0..<3 {
		selected_now, _ := ui.radio(&s.ctx, radio_ids[i], radio_labels[i], s.radio_selected == i, {disabled = s.radio_disabled, align = .Start})
		if selected_now && i != s.radio_selected {
			s.pend.radio_sel_set = true
			s.pend.radio_sel = i
			fb_clear(s)
			fb_add(s, "Radio selected: ")
			fb_add(s, radio_labels[i])
		}
	}
	w_close(s)
}

props_radio :: proc(s: ^State) {
	prop_disabled(s, s.radio_disabled)
}

// --- slider ---

specimen_slider :: proc(s: ^State) {
	w_open_row(s, "spec-slider-row", {gap = 8, pad = 0})
	step: f32 = 10 if s.slider_stepped else 0
	new_val, changed, _ := ui.slider(&s.ctx, "spec-slider", s.slider_val, {min_val = 0, max_val = 100, step = step, disabled = s.slider_disabled, grow = 1})
	if changed {
		s.pend.slider_val_set = true
		s.pend.slider_val = new_val
		fb_clear(s)
		fb_add(s, "Slider: ")
		fb_add_int(s, i32(new_val + 0.5))
	}
	w_label(s, "spec-slider-value", int_text(s, i32(s.slider_val + 0.5)))
	w_close(s)
}

props_slider :: proc(s: ^State) {
	v := w_checkbox(s, "prop-slider-step", "Step 10", s.slider_stepped, {align = .Start})
	if v != s.slider_stepped {
		s.pend.slider_step_set = true
		s.pend.slider_stepped = v
		fb_clear(s)
		fb_add(s, "Slider step 10: ")
		fb_add(s, fb_bool(v))
	}
	prop_disabled(s, s.slider_disabled)
}

// --- separator and spacer ---

specimen_separator :: proc(s: ^State) {
	w_open_col(s, "spec-sep-col", {gap = 8, pad = 0})
	w_label(s, "spec-sep-h-cap", "Horizontal")
	_ = ui.separator(&s.ctx, "spec-sep-h", {})
	_ = ui.spacer(&s.ctx, "spec-sep-spacer", {size = s.sep_size})
	w_label(s, "spec-sep-spacer-cap", "Spacer")
	w_open_row(s, "spec-sep-v-row", {gap = 8, pad = 0})
	w_label(s, "spec-sep-left", "Left")
	_ = ui.separator(&s.ctx, "spec-sep-v", {vertical = true})
	w_label(s, "spec-sep-right", "Right")
	w_close(s)
	w_close(s)
}

props_separator :: proc(s: ^State) {
	w_open_row(s, "prop-sep-row", {gap = 8, pad = 0})
	w_label(s, "prop-sep-cap", "Spacer size")
	if w_button(s, "prop-sep-dec", "-", {align = .Start}) {
		set_sep_size(s, s.sep_size - 1)
	}
	if w_button(s, "prop-sep-inc", "+", {align = .Start}) {
		set_sep_size(s, s.sep_size + 1)
	}
	w_close(s)
}

set_sep_size :: proc(s: ^State, size: i32) {
	v := clamp(size, 4, 32)
	s.pend.sep_size_set = true
	s.pend.sep_size = v
	fb_clear(s)
	fb_add(s, "Spacer size: ")
	fb_add_int(s, v)
	fb_add(s, " px")
}

// --- context menu ---

context_menu_items := [5]overlay.Menu_Item{
	{label = "Copy", shortcut = "Ctrl+C"},
	{label = "Cut", shortcut = "Ctrl+X"},
	{separator = true},
	{label = "Paste", shortcut = "Ctrl+V", disabled = true},
	{label = "Select all", shortcut = "Ctrl+A"},
}

specimen_context_menu :: proc(s: ^State) {
	w_open_col(s, "spec-context-area", {gap = 8, pad = 8})
	w_label(s, "spec-context-cap", "Right-click this area, or press the button")
	if w_button(s, "spec-context-trigger", "Open menu", {disabled = s.ctx_disabled, align = .Start}) {
		s.pend.ov_open_set = true
		s.pend.ctx_anchor_clear_set = true
		fb_clear(s)
		fb_add(s, "Context menu opened")
	}
	w_close(s)
}

context_menu_config :: proc(s: ^State, cfg: ^overlay.Config) {
	cfg.kind = .Context_Menu
	cfg.menu_items = context_menu_items[:]
	cfg.selected = 0
	if s.ctx_anchor_set {
		cfg.anchor = s.ctx_anchor
	} else if r, ok := rect_of(s, "spec-context-trigger"); ok {
		cfg.anchor = {r.x, r.y + r.h, 0, 0}
	}
}

on_context_menu_closed :: proc(s: ^State, res: overlay.Result) {
	if res.accepted {
		idx := clamp(res.index, 0, len(context_menu_items) - 1)
		s.ctx_last = idx
		fb_add(s, "Context menu: ")
		fb_add(s, context_menu_items[idx].label)
	} else {
		fb_add(s, "Context menu dismissed")
	}
	s.ctx_anchor = {}
	s.ctx_anchor_set = false
}

// try_context_menu_right_click opens the menu at a right-button
// press (button 3) inside the specimen area, anchored at the
// press point; the overlay then accepts the matched
// right-click release as the choice (see onaz:ui/overlay). The
// Linux host forwards right-button presses (fixed in T14), so
// live users reach this path with a right-click; the trigger
// button remains the keyboard-accessible alternative, and tests
// also send button 3 directly at the inspector level.
try_context_menu_right_click :: proc(s: ^State, pd: ui.Pointer_Down) -> bool {
	if s.comp != .Context_Menu || pd.button != 3 || overlay.is_open(&s.ov) || s.ctx_disabled {
		return false
	}
	r, ok := rect_of(s, "spec-context-area")
	if !ok {
		return false
	}
	if pd.x < r.x || pd.x >= r.x + r.w || pd.y < r.y || pd.y >= r.y + r.h {
		return false
	}
	s.ctx_anchor = {pd.x, pd.y, 0, 0}
	s.ctx_anchor_set = true
	overlay.open(&s.ov, overlay_config(s))
	fb_clear(s)
	fb_add(s, "Context menu opened")
	commit_event(s)
	return true
}

props_context_menu :: proc(s: ^State) {
	last := "None"
	if s.ctx_last >= 0 && s.ctx_last < len(context_menu_items) {
		last = context_menu_items[s.ctx_last].label
	}
	w_open_row(s, "prop-ctx-row", {gap = 8, pad = 0})
	w_label(s, "prop-ctx-cap", "Last action")
	w_label(s, "prop-ctx-current", last, {grow = 1})
	if w_button(s, "prop-ctx-reset", "Clear last action", {align = .Start}) {
		s.pend.ctx_clear_set = true
		fb_clear(s)
		fb_add(s, "Context menu last action cleared")
	}
	w_close(s)
	prop_disabled(s, s.ctx_disabled)
}

// --- tooltip ---

TT_TEXT :: "Onaz tooltip: hover or focus shows this hint."

tt_side_ids := [5]string{"prop-tt-side-auto", "prop-tt-side-top", "prop-tt-side-bottom", "prop-tt-side-left", "prop-tt-side-right"}
tt_side_names := [5]string{"Auto", "Top", "Bottom", "Left", "Right"}

// tooltip_now_ms is the specimen clock in milliseconds. Tests
// set tt_clock_set and advance tt_now_ms by hand; otherwise the
// monotonic core:time tick is used. Ticking stays zero-polling:
// draw arms/ticks via update_tooltip_before_frame, and between
// frames the host wakes once at next_wake_ms so tick_timers can
// promote a stationary hover at its deadline with no extra input.
tooltip_now_ms :: proc(s: ^State) -> u64 {
	if s.tt_clock_set {
		return s.tt_now_ms
	}
	ns := time.tick_now()._nsec
	if ns <= 0 {
		return 0
	}
	return u64(ns / 1000000)
}

tooltip_side_of :: proc(s: ^State) -> tooltip.Side {
	switch s.tt_side {
	case 1:
		return .Top
	case 2:
		return .Bottom
	case 3:
		return .Left
	case 4:
		return .Right
	}
	return .Auto
}

tt_readout_text :: proc(s: ^State) -> string {
	if tooltip.is_visible(&s.tt) {
		return "Visible"
	}
	_, armed := tooltip.next_deadline_ms(&s.tt)
	if armed {
		return "Armed"
	}
	return "Hidden"
}

// update_tooltip_before_frame arms/ticks/hides the tooltip from
// the last committed hover/focus state. It must run before
// frame_begin, while committed nodes are still valid. It forces
// full damage while visible (so the base repaints under the
// stamp) and on visibility transitions, and reports a
// transition so draw can ask for one more frame to repaint the
// readout label. Idle frames report false.
update_tooltip_before_frame :: proc(s: ^State) -> bool {
	changed := false
	if s.comp != .Tooltip {
		if tooltip.hide(&s.tt) {
			changed = true
		}
		return changed
	}
	idx := node_index_of(s, "spec-tooltip-trigger")
	if idx < 0 {
		if tooltip.hide(&s.tt) {
			changed = true
		}
		return changed
	}
	n := &s.ctx.nodes[idx]
	hovered := n.hovered
	focused := s.ctx.focus_idx == i32(idx)
	if !hovered && !focused {
		if tooltip.hide(&s.tt) {
			changed = true
		}
		return changed
	}
	now := tooltip_now_ms(s)
	delay: u32 = 1 if s.tt_instant else tooltip.DEFAULT_DELAY_MS
	tooltip.arm(&s.tt, n.c_rect, TT_TEXT, now, delay)
	tick_at: u64 = now + 1 if s.tt_instant else now
	if tooltip.tick(&s.tt, tick_at) {
		changed = true
	}
	return changed
}

// next_wake_ms reports how long the host should block before
// the earliest armed deadline (tooltip promotion or toast
// expiry, whichever is sooner) so a stationary pointer promotes
// it without another input event: (remaining_ms, true) while
// armed and not yet visible (clamped to [0, max(i32)]), or
// (0, false) when idle, visible or disarmed, so the host blocks
// indefinitely with zero polling.
next_wake_ms :: proc(s: ^State) -> (ms: i32, armed: bool) {
	if s == nil {
		return 0, false
	}
	deadline, tt_armed := tooltip.next_deadline_ms(&s.tt)
	if d, t_armed := toast.next_deadline_ms(&s.polish.toast); t_armed && (!tt_armed || d < deadline) {
		deadline, tt_armed = d, true
	}
	anim := wave3_anim_active(s)
	if !tt_armed && !anim {
		return 0, false
	}
	if !tt_armed {
		return W3_TICK_MS, true
	}
	now := tooltip_now_ms(s)
	if deadline <= now {
		return 0, true
	}
	remaining := deadline - now
	if anim && remaining > u64(W3_TICK_MS) {
		return W3_TICK_MS, true
	}
	if remaining > u64(max(i32)) {
		return max(i32), true
	}
	return i32(remaining), true
}

// tick_timers ticks the tooltip timers against the current
// clock (the same arm/tick/hide pass draw runs before a frame)
// and reports true when visibility changed, so the caller can
// redraw immediately. It is safe between frames: committed nodes
// from the last frame are still valid, and a tooltip that is
// not due reports false.
// now_ms is the inspector specimen clock (tooltip_now_ms):
// host-side monotonic ms for ui animation deadlines.
now_ms :: proc(s: ^State) -> u64 {
	if s == nil {
		return 0
	}
	return tooltip_now_ms(s)
}

// panels_opening reports a panel that was last drawn on its way in.
panels_opening :: proc(s: ^State) -> bool {
	return overlay.opening(&s.ov) || overlay.opening(&s.refresh.sel_dd.ov) ||
	       dialog.opening(&s.data.dialog) || toast.opening(&s.polish.toast) || tooltip.opening(&s.tt)
}

// tick_animation ticks the ui animation clock to now and
// reports whether a transition, scroll flight or panel opening is
// still in flight (the host must keep asking for frames). Idle is
// false: no timers, no wakeups.
tick_animation :: proc(s: ^State) -> bool {
	if s == nil || !s.initialized {
		return false
	}
	moving := ui.context_tick(&s.ctx, tooltip_now_ms(s))
	return panels_opening(s) || moving
}

// animation_next_frame_at forwards the ui wake contract:
// (at_ms, true) while animating, (0, false) when idle. The
// host arms a one-shot timeout of at_ms-now (host.
// wake_delay_ms) and asks the platform for a frame; on the
// Timer wake it calls tick_animation and redraws.
animation_next_frame_at :: proc(s: ^State) -> (u64, bool) {
	if s == nil || !s.initialized {
		return 0, false
	}
	at, active := ui.context_next_frame_at(&s.ctx)
	if panels_opening(s) {
		next := tooltip_now_ms(s) + ui.ANIM_FRAME_MS
		return min(at, next) if active else next, true
	}
	return at, active
}

tick_timers :: proc(s: ^State) -> (redraw: bool) {
	if s == nil {
		return false
	}
	tt := update_tooltip_before_frame(s)
	to := update_toast_before_frame(s)
	w3 := wave3_tick(s)
	return tt || to || w3
}

// record_tooltip_stamp records the visible tooltip into l.
record_tooltip_stamp :: proc(s: ^State, l: ^dl.List, width, height: i32) {
	if !tooltip.is_visible(&s.tt) {
		return
	}
	anchor, _ := rect_of(s, "spec-tooltip-trigger")
	delay: u32 = 1 if s.tt_instant else tooltip.DEFAULT_DELAY_MS
	cfg := tooltip.Config{text = TT_TEXT, anchor = anchor, side = tooltip_side_of(s), delay_ms = delay, max_width = 0}
	_ = tooltip.record(&s.tt, l, width, height, cfg, s.ctx.text, s.th, ui.motion_clock(&s.ctx))
}

specimen_tooltip :: proc(s: ^State) {
	w_open_row(s, "spec-tooltip-row", {gap = 8, pad = 0})
	if w_button(s, "spec-tooltip-trigger", "Hover or focus me", {align = .Start}) {
		fb_clear(s)
		fb_add(s, "Tooltip button activated")
	}
	w_label(s, "spec-tooltip-value", tt_readout_text(s))
	w_close(s)
}

props_tooltip :: proc(s: ^State) {
	w_open_row(s, "prop-tt-side-row", {gap = 8, pad = 0})
	w_label(s, "prop-tt-side-cap", "Side")
	for i in 0..<5 {
		kind: ui.Button_Kind = .Primary if i == s.tt_side else .Default
		if w_button(s, tt_side_ids[i], tt_side_names[i], {kind = kind, align = .Start}) {
			s.pend.tt_side_set = true
			s.pend.tt_side = i
			fb_clear(s)
			fb_add(s, "Tooltip side: ")
			fb_add(s, tt_side_names[i])
		}
	}
	w_close(s)
	v := w_checkbox(s, "prop-tt-instant", "Instant", s.tt_instant, {align = .Start})
	if v != s.tt_instant {
		s.pend.tt_instant_set = true
		s.pend.tt_instant = v
		fb_clear(s)
		fb_add(s, "Tooltip instant: ")
		fb_add(s, fb_bool(v))
	}
}
