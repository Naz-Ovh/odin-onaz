// Toggle, radio, slider, separator, context-menu and tooltip
// specimens over onaz:ui controls, onaz:ui/overlay and
// onaz:ui/tooltip. Context-menu and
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

// --- defaults ---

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

// --- toggle ---

specimen_toggle :: proc(s: ^State) {
	ui.row(&s.ctx, {gap = 8, pad = 0})
	if ui.toggle(&s.ctx, "Notifications", &s.tog_on, {id = "spec-toggle", disabled = s.tog_disabled, align = .Start}) {
		note(s, "Toggle: ", fb_bool(s.tog_on))
	}
	ui.label(&s.ctx, fb_bool(s.tog_on))
	ui.end(&s.ctx)
}

props_toggle :: proc(s: ^State) {
	prop_disabled(s, &s.tog_disabled)
}

// --- radio ---

radio_ids := [3]string{"spec-radio-fast", "spec-radio-balanced", "spec-radio-quiet"}
radio_labels := [3]string{"Fast", "Balanced", "Quiet"}

specimen_radio :: proc(s: ^State) {
	ui.column(&s.ctx, {gap = 6, pad = 0})
	for text, i in radio_labels {
		if ui.radio(&s.ctx, text, &s.radio_selected, i, {id = radio_ids[i], disabled = s.radio_disabled, align = .Start}) {
			note(s, "Radio selected: ", text)
		}
	}
	ui.end(&s.ctx)
}

props_radio :: proc(s: ^State) {
	prop_disabled(s, &s.radio_disabled)
}

// --- slider ---

specimen_slider :: proc(s: ^State) {
	ui.row(&s.ctx, {gap = 8, pad = 0})
	step: f32 = 10 if s.slider_stepped else 0
	if ui.slider(&s.ctx, &s.slider_val, 0, 100, {id = "spec-slider", step = step, disabled = s.slider_disabled, grow = 1}) {
		note(s, "Slider: ", int_text(s, i32(s.slider_val + 0.5)))
	}
	ui.label(&s.ctx, int_text(s, i32(s.slider_val + 0.5)), {id = "spec-slider-value"})
	ui.end(&s.ctx)
}

props_slider :: proc(s: ^State) {
	prop_toggle(s, "prop-slider-step", "Step 10", &s.slider_stepped, "Slider step 10: ")
	prop_disabled(s, &s.slider_disabled)
}

// --- separator and spacer ---

specimen_separator :: proc(s: ^State) {
	ui.column(&s.ctx, {gap = 8, pad = 0})
	ui.label(&s.ctx, "Horizontal")
	ui.separator(&s.ctx, {id = "spec-sep-h"})
	ui.spacer(&s.ctx, {id = "spec-sep-spacer", size = s.sep_size})
	ui.label(&s.ctx, "Spacer")
	ui.row(&s.ctx, {gap = 8, pad = 0})
	ui.label(&s.ctx, "Left")
	ui.separator(&s.ctx, {id = "spec-sep-v", vertical = true})
	ui.label(&s.ctx, "Right")
	ui.end(&s.ctx)
	ui.end(&s.ctx)
}

props_separator :: proc(s: ^State) {
	ui.row(&s.ctx, {gap = 8, pad = 0})
	ui.label(&s.ctx, "Spacer size")
	if ui.button(&s.ctx, "-", {align = .Start}) {
		set_sep_size(s, s.sep_size - 1)
	}
	if ui.button(&s.ctx, "+", {id = "prop-sep-inc", align = .Start}) {
		set_sep_size(s, s.sep_size + 1)
	}
	ui.end(&s.ctx)
}

set_sep_size :: proc(s: ^State, size: i32) {
	s.sep_size = clamp(size, 4, 32)
	note(s, "Spacer size: ", int_text(s, s.sep_size), " px")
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
	ui.column(&s.ctx, {id = "spec-context-area", gap = 8, pad = 8})
	ui.label(&s.ctx, "Right-click this area, or press the button")
	if ui.button(&s.ctx, "Open menu", {id = "spec-context-trigger", disabled = s.ctx_disabled, align = .Start}) {
		s.ov_open_pending = true
		s.ctx_anchor = {}
		s.ctx_anchor_set = false
		note(s, "Context menu opened")
	}
	ui.end(&s.ctx)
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
	note(s, "Context menu opened")
	commit_event(s)
	return true
}

props_context_menu :: proc(s: ^State) {
	last := "None"
	if s.ctx_last >= 0 && s.ctx_last < len(context_menu_items) {
		last = context_menu_items[s.ctx_last].label
	}
	ui.row(&s.ctx, {gap = 8, pad = 0})
	ui.label(&s.ctx, "Last action")
	ui.label(&s.ctx, last, {id = "prop-ctx-current", grow = 1})
	if ui.button(&s.ctx, "Clear last action", {id = "prop-ctx-reset", align = .Start}) {
		s.ctx_last = -1
		note(s, "Context menu last action cleared")
	}
	ui.end(&s.ctx)
	prop_disabled(s, &s.ctx_disabled)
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
	cfg := tooltip.Config{text = TT_TEXT, anchor = anchor, side = tooltip_side_of(s), delay_ms = delay, max_width = 0, scale = ui.scale_of(&s.ctx)}
	_ = tooltip.record(&s.tt, l, width, height, cfg, s.ctx.text, s.th, ui.motion_clock(&s.ctx))
}

specimen_tooltip :: proc(s: ^State) {
	ui.row(&s.ctx, {gap = 8, pad = 0})
	if ui.button(&s.ctx, "Hover or focus me", {id = "spec-tooltip-trigger", align = .Start}) {
		note(s, "Tooltip button activated")
	}
	ui.label(&s.ctx, tt_readout_text(s), {id = "spec-tooltip-value"})
	ui.end(&s.ctx)
}

tt_side_values := [5]int{0, 1, 2, 3, 4}

props_tooltip :: proc(s: ^State) {
	ui.row(&s.ctx, {gap = 8, pad = 0})
	ui.label(&s.ctx, "Side")
	if prop_choice(s, tt_side_ids[:], tt_side_names[:], tt_side_values[:], &s.tt_side) {
		note(s, "Tooltip side: ", tt_side_names[s.tt_side])
	}
	ui.end(&s.ctx)
	prop_toggle(s, "prop-tt-instant", "Instant", &s.tt_instant, "Tooltip instant: ")
}
