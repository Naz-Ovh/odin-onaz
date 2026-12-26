// UI3 specimens (U5/U9/U8): wrapped label + soft-wrapped text
// area, menu bar with submenus/checkable/radio items over
// onaz:ui/overlay, and an app-drawn canvas_view.
package inspector

import "onaz:gfx/canvas"
import overlay "onaz:ui/overlay"
import ui "onaz:ui"

// --- wrap-text ---

reset_ui3_specimens :: proc(s: ^State) {
	text_over(&s.ta_wrap, s.ta_wrap_buf[:], "Soft wrap keeps caret motion visual: Down crosses folded lines, Home and End stop at visual edges. Type a long sentence here and watch the caret follow the width.")
	s.mb_open = nil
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

specimen_wrap_text :: proc(s: ^State) {
	ui.label(&s.ctx, "A wrapped label reflows to the width it is given, grows taller instead of clipping, and stops at three lines with an ellipsis when the text runs long.", {wrap = true, max_lines = 3, ellipsis = true, disabled = s.ui3_disabled})
	ui.label(&s.ctx, "Centred wrapped text stays centred on every visual line, even the short last one.", {wrap = true, text_align = .Center, disabled = s.ui3_disabled})
	if ui.text_area(&s.ctx, &s.ta_wrap, {id = "spec-wrap-ta", wrap = true, rows = 5, placeholder = "Wrapped text area", disabled = s.ui3_disabled}) {
		note(s, "Wrapped text edited")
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
	if ui.menu_bar(&s.ctx, mb_titles[:], &s.mb_open, {id = "spec-menubar", disabled = s.ui3_disabled}) {
		if idx, open := s.mb_open.?; open {
			s.ov_open_pending = true
			note(s, "Menu bar opened: ", mb_titles[idx])
		} else {
			note(s, "Menu bar closed")
		}
	}
	state: string = "Closed. Alt or F10 focuses the bar."
	switch s.mb_open.? or_else -1 {
	case 0:
		state = "File menu open."
	case 1:
		state = "Edit menu open."
	case 2:
		state = "View menu open."
	}
	ui.row(&s.ctx, {gap = 8, pad = 0})
	ui.label(&s.ctx, state, {muted = true})
	ui.end(&s.ctx)
	ui.label(&s.ctx, "Hover a submenu parent, or press Right. Left/Escape step back out.", {muted = true})
}

menubar_overlay_config :: proc(s: ^State, cfg: ^overlay.Config) {
	h := ui.handle_of_id(&s.ctx, "spec-menubar")
	if rect, ok := ui.menu_bar_item_rect(&s.ctx, h, s.mb_open.? or_else -1); ok {
		cfg.anchor = rect
	}
	cfg.menu_items = mb_items_for(s.mb_open.? or_else -1)
	cfg.selected = -1
	cfg.shortcut_ctx = &s.ctx
	cfg.shortcut_buf = s.sc_buf[:]
}

on_menubar_closed :: proc(s: ^State, res: overlay.Result) {
	items := mb_items_for(s.mb_open.? or_else -1)
	h := ui.handle_of_id(&s.ctx, "spec-menubar")
	_ = ui.menu_bar_close(&s.ctx, h)
	s.mb_open = nil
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
	ui.canvas_view(&s.ctx, {id = "spec-canvas", user = rawptr(&s.cv_cbs), focusable = true, grow = 1, disabled = s.ui3_disabled})
	ui.row(&s.ctx, {gap = 8, pad = 0})
	ui.label(&s.ctx, "Events", {muted = true})
	ui.label(&s.ctx, int_text(s, i32(s.cv_events)), {grow = 1})
	ui.label(&s.ctx, "last key code", {muted = true})
	ui.label(&s.ctx, int_text(s, i32(s.cv_last_key)))
	ui.end(&s.ctx)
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
	prop_toggle(s, "prop-ui3-disabled", "Disabled", &s.ui3_disabled, "Disabled: ")
}
