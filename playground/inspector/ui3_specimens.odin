// UI3 specimens (U5/U9/U8): wrapped label + soft-wrapped text
// area, menu bar with submenus/checkable/radio items over
// onaz:ui/overlay, and an app-drawn canvas_view. Build results
// land in Pending and apply only after a committed frame, like
// every other specimen (see inspector.odin frame contract).
package inspector

import "onaz:gfx/canvas"
import overlay "onaz:ui/overlay"
import ui "onaz:ui"

// --- wrap-text ---

reset_ui3_specimens :: proc(s: ^State) {
	s.ta_wrap_len = set_buf(s.ta_wrap_buf[:], "Soft wrap keeps caret motion visual: Down crosses folded lines, Home and End stop at visual edges. Type a long sentence here and watch the caret follow the width.")
	s.mb_open = -1
	s.ui3_disabled = false
	s.ov_now_ms = 0
	s.cv_x = 40
	s.cv_y = 30
	s.cv_events = 0
	s.cv_last_key = 0
	s.cv_cbs = ui.Canvas_Cbs{draw = ui3_cv_draw, event = ui3_cv_event, user = rawptr(s)}
	mb_file_items[2].children = mb_recent[:]
	mb_view_items[0].children = mb_zoom[:]
	mb_edit_items[2].checked = true
	mb_edit_items[3].checked = true
	mb_edit_items[4].checked = false
	mb_view_items[2].checked = true
}

// apply_ui3_pending lands UI3 build results after commit.
apply_ui3_pending :: proc(s: ^State, p: Pending) -> bool {
	again := false
	if p.ta_wrap_set {
		s.ta_wrap_len = copy(s.ta_wrap_buf[:], transmute([]u8)p.ta_wrap_value)
		again = true
	}
	if p.mb_open_set {
		s.mb_open = p.mb_open
		if p.mb_open >= 0 {
			s.ov_open_pending = true
		}
		again = true
	}
	if p.ui3_disabled_set {
		s.ui3_disabled = p.ui3_disabled
		again = true
	}
	return again
}

specimen_wrap_text :: proc(s: ^State) {
	w_label(s, "wrap-label", "A wrapped label reflows to the width it is given, grows taller instead of clipping, and stops at three lines with an ellipsis when the text runs long.", {wrap = true, max_lines = 3, ellipsis = true, disabled = s.ui3_disabled})
	w_label(s, "wrap-label-c", "Centred wrapped text stays centred on every visual line, even the short last one.", {wrap = true, text_align = .Center, disabled = s.ui3_disabled})
	out, changed, _ := ui.text_area(&s.ctx, "spec-wrap-ta", buf_string(s.ta_wrap_buf[:], s.ta_wrap_len), {wrap = true, rows = 5, placeholder = "Wrapped text area", disabled = s.ui3_disabled})
	if changed {
		s.pend.ta_wrap_set = true
		s.pend.ta_wrap_value = out
		fb_clear(s)
		fb_add(s, "Wrapped text edited")
	}
}

// --- menu-bar ---

mb_titles := [3]string{"File", "Edit", "View"}
mb_recent := [2]overlay.Menu_Item{
	{label = "quarterly-report.odin"},
	{label = "downloads.od"},
}
mb_file_items := [5]overlay.Menu_Item{
	{label = "New", shortcut = "Ctrl+N"},
	{label = "Open", shortcut = "Ctrl+O"},
	{label = "Recent"},
	{separator = true},
	{label = "Exit"},
}
mb_edit_items := [5]overlay.Menu_Item{
	{label = "Cut", shortcut = "Ctrl+X"},
	{label = "Copy", shortcut = "Ctrl+C"},
	{label = "Word wrap", checkable = true},
	{label = "Tabs", radio = true, group = 1},
	{label = "Spaces", radio = true, group = 1},
}
mb_zoom := [3]overlay.Menu_Item{
	{label = "Zoom in"},
	{label = "Zoom out"},
	{label = "Reset"},
}
mb_view_items := [3]overlay.Menu_Item{
	{label = "Zoom"},
	{label = "Fullscreen", checkable = true},
	{label = "Status bar", checkable = true},
}

mb_items_for :: proc(idx: int) -> []overlay.Menu_Item {
	switch idx {
	case 0:
		return mb_file_items[:]
	case 1:
		return mb_edit_items[:]
	case 2:
		return mb_view_items[:]
	}
	return nil
}

specimen_menu_bar :: proc(s: ^State) {
	open_idx, changed, _ := ui.menu_bar(&s.ctx, "spec-menubar", mb_titles[:], {disabled = s.ui3_disabled})
	if changed {
		s.pend.mb_open_set = true
		s.pend.mb_open = open_idx
		fb_clear(s)
		if open_idx >= 0 {
			fb_add(s, "Menu bar opened: ")
			fb_add(s, mb_titles[open_idx])
		} else {
			fb_add(s, "Menu bar closed")
		}
	}
	state: string = "Closed. Alt or F10 focuses the bar."
	switch open_idx {
	case 0:
		state = "File menu open."
	case 1:
		state = "Edit menu open."
	case 2:
		state = "View menu open."
	}
	w_open_row(s, "mb-state-row", {gap = 8, pad = 0})
	w_label(s, "mb-state", state, {muted = true})
	w_close(s)
	w_label(s, "mb-hint", "Hover a submenu parent, or press Right. Left/Escape step back out.", {muted = true})
}

menubar_overlay_config :: proc(s: ^State, cfg: ^overlay.Config) {
	h := ui.handle_of_id(&s.ctx, "spec-menubar")
	if rect, ok := ui.menu_bar_item_rect(&s.ctx, h, s.mb_open); ok {
		cfg.anchor = rect
	}
	cfg.menu_items = mb_items_for(s.mb_open)
	cfg.selected = -1
	cfg.shortcut_ctx = &s.ctx
	cfg.shortcut_buf = s.sc_buf[:]
}

on_menubar_closed :: proc(s: ^State, res: overlay.Result) {
	items := mb_items_for(s.mb_open)
	h := ui.handle_of_id(&s.ctx, "spec-menubar")
	_ = ui.menu_bar_close(&s.ctx, h)
	s.mb_open = -1
	if !res.accepted {
		fb_add(s, "Menu dismissed")
		return
	}
	fb_add(s, "Menu: ")
	for k in 0..<res.path_len {
		idx := res.path[k]
		if idx < 0 || idx >= len(items) {
			break
		}
		if k > 0 {
			fb_add(s, " > ")
		}
		fb_add(s, items[idx].label)
		items = items[idx].children
	}
	if res.checked {
		fb_add(s, " (checked)")
	}
}

// --- canvas-view ---

specimen_canvas :: proc(s: ^State) {
	s.cv_cbs.user = rawptr(s)
	_ = ui.canvas_view(&s.ctx, "spec-canvas", {user = rawptr(&s.cv_cbs), focusable = true, grow = 1, disabled = s.ui3_disabled})
	w_open_row(s, "cv-state-row", {gap = 8, pad = 0})
	w_label(s, "cv-state-cap", "Events", {muted = true})
	w_label(s, "cv-state-n", int_text(s, i32(s.cv_events)), {grow = 1})
	w_label(s, "cv-state-key", "last key code", {muted = true})
	w_label(s, "cv-state-k", int_text(s, i32(s.cv_last_key)))
	w_close(s)
}

ui3_cv_draw :: proc(user: rawptr, c: ^canvas.Canvas, rect: canvas.Rect, damage: []canvas.Rect) {
	_ = damage
	s := cast(^State)user
	saved_clip := c.clip
	c.clip = canvas.intersect(c.clip, rect)
	defer c.clip = saved_clip
	canvas.fill_rect(c, rect, s.th.surface)
	step: i32 = 24
	for gx := rect.x + step; gx < rect.x + rect.w; gx += step {
		canvas.fill_rect(c, {gx, rect.y, 1, rect.h}, s.th.track)
	}
	for gy := rect.y + step; gy < rect.y + rect.h; gy += step {
		canvas.fill_rect(c, {rect.x, gy, rect.w, 1}, s.th.track)
	}
	canvas.stroke_rounded_rect(c, rect, 6, 1, s.th.border)
	cx := rect.x + s.cv_x
	cy := rect.y + s.cv_y
	canvas.fill_rect(c, {cx - 4, cy - 4, 8, 8}, s.th.accent)
	canvas.fill_rect(c, {rect.x, cy, rect.w, 1}, s.th.accent)
	canvas.fill_rect(c, {cx, rect.y, 1, rect.h}, s.th.accent)
}

ui3_cv_damage_cross :: proc(ctx: ^ui.Context, h: ui.Node_Handle, x: i32, y: i32) {
	// The cross spans the full view: one full-length strip per axis
	// (plus the 8x8 centre square's +-4 margin) covers its pixels.
	_ = ui.canvas_view_damage(ctx, h, {x - 4, 0, 9, 100000})
	_ = ui.canvas_view_damage(ctx, h, {0, y - 4, 100000, 9})
}

ui3_cv_event :: proc(user: rawptr, ctx: ^ui.Context, h: ui.Node_Handle, ev: ui.Canvas_Event) {
	s := cast(^State)user
	s.cv_events += 1
	switch ev.kind {
	case .Pointer_Move, .Pointer_Down, .Pointer_Up:
		old_x, old_y := s.cv_x, s.cv_y
		s.cv_x = ev.x
		s.cv_y = ev.y
		ui3_cv_damage_cross(ctx, h, old_x, old_y)
		ui3_cv_damage_cross(ctx, h, s.cv_x, s.cv_y)
	case .Pointer_Wheel:
		_ = ui.canvas_view_damage(ctx, h, {ev.x - 20, ev.y - 5, 40, 10})
	case .Key:
		s.cv_last_key = int(ev.key.code)
		_ = ui.canvas_view_damage(ctx, h, {s.cv_x - 12, s.cv_y - 12, 24, 24})
	case .Text_Input:
		_ = ui.canvas_view_damage(ctx, h, {s.cv_x - 12, s.cv_y - 12, 24, 24})
	case .Focus_Gained, .Focus_Lost:
		_ = ui.canvas_view_damage(ctx, h, {0, 0, 100000, 100000})
	}
}

// --- properties ---

props_ui3 :: proc(s: ^State) {
	v := w_checkbox(s, "prop-ui3-disabled", "Disabled", s.ui3_disabled, {align = .Start})
	if v != s.ui3_disabled {
		s.pend.ui3_disabled_set = true
		s.pend.ui3_disabled = v
		fb_clear(s)
		fb_add(s, "Disabled: ")
		fb_add(s, fb_bool(v))
	}
}
