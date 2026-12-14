// Dropdown, Select, Popover and Popup specimens over onaz:ui/overlay.
// Triggers are real ui.buttons; opening happens only from a
// committed activation (apply_pending -> overlay.open in draw),
// dismissal results land in input() (on_overlay_closed). The
// overlay package owns geometry, item hit-testing and painting;
// this file owns specimen state, Config values (strings valid
// until the next draw), props, feedback and the trigger chevron.
package inspector

import "onaz:gfx/canvas"
import overlay "onaz:ui/overlay"
import ui "onaz:ui"

dropdown_items := [5]string{"Copy link", "Download", "Share", "Rename", "Archive"}
select_items := [3]string{"Day", "Week", "Month"}

trigger_id_of :: proc(c: Component) -> string {
	switch c {
	case .Dropdown:
		return "spec-dropdown-trigger"
	case .Select:
		return "spec-select-trigger"
	case .Popover:
		return "spec-popover-trigger"
	case .Popup:
		return "spec-popup-trigger"
	case .Context_Menu:
		return "spec-context-trigger"
	case .Menu_Bar:
		return "spec-menubar"
	case .Button, .Checkbox, .Text_Field, .Progress, .Label, .Scroll, .Row, .Column, .Toggle, .Radio, .Slider, .Separator, .Tooltip, .Button_Group, .Container, .Card, .Group_Box, .Grid, .Tabs, .Split_Pane, .Icon_Button, .Image, .Center, .Stack, .Toast, .List, .Table, .Dialog, .Spinner, .File_Picker, .Text_Area, .Color_Picker, .Wrap_Text, .Canvas_View, .Refresh, .Number_Input, .Combo_Box, .Tree_View, .Collapsing_Header, .Ime_Preedit:
		return ""
	}
	return ""
}

overlay_kind_of :: proc(c: Component) -> overlay.Kind {
	switch c {
	case .Dropdown:
		return .Dropdown
	case .Select:
		return .Select
	case .Popover:
		return .Popover
	case .Popup:
		return .Popup
	case .Context_Menu:
		return .Context_Menu
	case .Menu_Bar:
		return .Dropdown
	case .Button, .Checkbox, .Text_Field, .Progress, .Label, .Scroll, .Row, .Column, .Toggle, .Radio, .Slider, .Separator, .Tooltip, .Button_Group, .Container, .Card, .Group_Box, .Grid, .Tabs, .Split_Pane, .Icon_Button, .Image, .Center, .Stack, .Toast, .List, .Table, .Dialog, .Spinner, .File_Picker, .Text_Area, .Color_Picker, .Wrap_Text, .Canvas_View, .Refresh, .Number_Input, .Combo_Box, .Tree_View, .Collapsing_Header, .Ime_Preedit:
		return .Dropdown
	}
	return .Dropdown
}

// trigger_text writes item plus trailing spaces into scratch; the
// spaces reserve the trailing strip the chevron is drawn in.
trigger_text :: proc(s: ^State, item: string) -> string {
	n := copy(s.scratch[:], transmute([]u8)item)
	for i := 0; i < 7 && n < len(s.scratch); i += 1 {
		s.scratch[n] = ' '
		n += 1
	}
	s.scratch_len = n
	return string(s.scratch[:n])
}

// overlay_config builds the per-draw Config from specimen state.
// String slices point at static tables or State buffers, so they
// stay valid until the next draw, per the overlay contract.
overlay_config :: proc(s: ^State) -> overlay.Config {
	anchor, _ := rect_of(s, trigger_id_of(s.comp))
	cfg := overlay.Config{kind = overlay_kind_of(s.comp), anchor = anchor}
	switch s.comp {
	case .Dropdown:
		cfg.items = dropdown_items[:]
		cfg.selected = clamp(s.dd_selected, 0, len(dropdown_items) - 1)
		cfg.title = "Choose action"
	case .Select:
		cfg.items = select_items[:]
		cfg.selected = clamp(s.sel_selected, 0, len(select_items) - 1)
		cfg.title = "Choose a value"
	case .Popover:
		cfg.title = "Details"
		cfg.body = buf_string(s.pop_body[:], s.pop_body_len)
	case .Popup:
		cfg.title = "Clear history?"
		cfg.body = "Clear the sample history?"
		cfg.confirm = buf_string(s.popup_confirm[:], s.popup_confirm_len)
	case .Context_Menu:
		context_menu_config(s, &cfg)
	case .Menu_Bar:
		menubar_overlay_config(s, &cfg)
	case .Button, .Checkbox, .Text_Field, .Progress, .Label, .Scroll, .Row, .Column, .Toggle, .Radio, .Slider, .Separator, .Tooltip, .Button_Group, .Container, .Card, .Group_Box, .Grid, .Tabs, .Split_Pane, .Icon_Button, .Image, .Center, .Stack, .Toast, .List, .Table, .Dialog, .Spinner, .File_Picker, .Text_Area, .Color_Picker, .Wrap_Text, .Canvas_View, .Refresh, .Number_Input, .Combo_Box, .Tree_View, .Collapsing_Header, .Ime_Preedit:
	}
	return cfg
}

// commit_event moves the pending feedback buffer into the event
// line immediately (used from input(), outside a build).
commit_event :: proc(s: ^State) {
	s.event_len = set_buf(s.event_buf[:], buf_string(s.pend_fb[:], s.pend_fb_len))
	s.pend_fb_len = 0
}

// on_overlay_closed applies a closed result: choice and feedback
// land now, the next base frame is fully damaged, stale hover is
// cleared (it referred to pre-overlay pointer positions), and
// keyboard focus returns to the trigger that opened the overlay.
on_overlay_closed :: proc(s: ^State, res: overlay.Result) {
	fb_clear(s)
	switch s.comp {
	case .Dropdown:
		if res.accepted {
			idx := clamp(res.index, 0, len(dropdown_items) - 1)
			s.dd_selected = idx
			s.dd_last = idx
			fb_add(s, "Dropdown action: ")
			fb_add(s, dropdown_items[idx])
		} else {
			fb_add(s, "Dropdown dismissed")
		}
	case .Select:
		if res.accepted {
			idx := clamp(res.index, 0, len(select_items) - 1)
			s.sel_selected = idx
			fb_add(s, "Select changed: ")
			fb_add(s, select_items[idx])
		} else {
			fb_add(s, "Select dismissed")
		}
	case .Popover:
		fb_add(s, "Popover dismissed")
	case .Popup:
		if res.accepted {
			fb_add(s, "Popup confirmed: ")
			fb_add(s, buf_string(s.popup_confirm[:], s.popup_confirm_len))
		} else {
			fb_add(s, "Popup dismissed")
		}
	case .Context_Menu:
		on_context_menu_closed(s, res)
	case .Menu_Bar:
		on_menubar_closed(s, res)
	case .Button, .Checkbox, .Text_Field, .Progress, .Label, .Scroll, .Row, .Column, .Toggle, .Radio, .Slider, .Separator, .Tooltip, .Button_Group, .Container, .Card, .Group_Box, .Grid, .Tabs, .Split_Pane, .Icon_Button, .Image, .Center, .Stack, .Toast, .List, .Table, .Dialog, .Spinner, .File_Picker, .Text_Area, .Color_Picker, .Wrap_Text, .Canvas_View, .Refresh, .Number_Input, .Combo_Box, .Tree_View, .Collapsing_Header, .Ime_Preedit:
		fb_add(s, "Overlay dismissed")
	}
	commit_event(s)
	_ = ui.context_damage_all(&s.ctx)
}

// --- specimens ---

specimen_dropdown :: proc(s: ^State) {
	if w_button(s, "spec-dropdown-trigger", trigger_text(s, "Actions"), {disabled = s.dd_disabled, align = .Start}) {
		s.pend.ov_open_set = true
		fb_clear(s)
		fb_add(s, "Dropdown opened")
	}
}

specimen_select :: proc(s: ^State) {
	idx := clamp(s.sel_selected, 0, len(select_items) - 1)
	if w_button(s, "spec-select-trigger", trigger_text(s, select_items[idx]), {disabled = s.sel_disabled, align = .Start}) {
		s.pend.ov_open_set = true
		fb_clear(s)
		fb_add(s, "Select opened")
	}
}

specimen_popover :: proc(s: ^State) {
	if w_button(s, "spec-popover-trigger", "Details", {disabled = s.pop_disabled, align = .Start}) {
		s.pend.ov_open_set = true
		fb_clear(s)
		fb_add(s, "Popover opened")
	}
}

specimen_popup :: proc(s: ^State) {
	if w_button(s, "spec-popup-trigger", "Clear history", {kind = .Primary, disabled = s.popup_disabled, align = .Start}) {
		s.pend.ov_open_set = true
		fb_clear(s)
		fb_add(s, "Popup opened")
	}
}

// --- properties ---

props_dropdown :: proc(s: ^State) {
	last := "None"
	if s.dd_last >= 0 && s.dd_last < len(dropdown_items) {
		last = dropdown_items[s.dd_last]
	}
	w_open_row(s, "prop-dd-row", {gap = 8, pad = 0})
	w_label(s, "prop-dd-cap", "Last action")
	w_label(s, "prop-dd-current", last, {grow = 1})
	if w_button(s, "prop-dd-reset", "Clear last action", {align = .Start}) {
		s.pend.dd_clear_set = true
		fb_clear(s)
		fb_add(s, "Dropdown last action cleared")
	}
	w_close(s)
	prop_disabled(s, s.dd_disabled)
}

props_select :: proc(s: ^State) {
	w_open_row(s, "prop-sel-row", {gap = 8, pad = 0})
	w_label(s, "prop-sel-cap", "Value")
	for i in 0..<len(select_items) {
		kind: ui.Button_Kind = .Primary if i == s.sel_selected else .Default
		if w_button(s, select_prop_ids[i], select_items[i], {kind = kind, align = .Start}) {
			s.pend.sel_sel_set = true
			s.pend.sel_sel = i
			fb_clear(s)
			fb_add(s, "Select changed: ")
			fb_add(s, select_items[i])
		}
	}
	w_close(s)
	prop_disabled(s, s.sel_disabled)
}

select_prop_ids := [3]string{"prop-sel-0", "prop-sel-1", "prop-sel-2"}

props_popover :: proc(s: ^State) {
	prop_text_row(s, "prop-pop-body-row", "prop-pop-body-cap", "prop-pop-body",
		"Body", buf_string(s.pop_body[:], s.pop_body_len), .Popover_Body, "Popover body changed")
	prop_disabled(s, s.pop_disabled)
}

props_popup :: proc(s: ^State) {
	prop_text_row(s, "prop-popup-confirm-row", "prop-popup-confirm-cap", "prop-popup-confirm",
		"Confirm", buf_string(s.popup_confirm[:], s.popup_confirm_len), .Popup_Confirm, "Popup confirm label changed")
	prop_disabled(s, s.popup_disabled)
}

// --- trigger chevron (dropdown/select trailing strip) ---

// paint_trigger_chevrons stamps a down chevron (up while its
// overlay is open) in the reserved trailing strip of the current
// dropdown/select trigger. The strip is reset to a uniform
// surface first, so repeated stamps are pixel-stable. Runs after
// the header chrome and before the overlay paints over it.
paint_trigger_chevrons :: proc(s: ^State, c: ^canvas.Canvas) {
	if s.comp != .Dropdown && s.comp != .Select {
		return
	}
	idx := node_index_of(s, trigger_id_of(s.comp))
	if idx < 0 {
		return
	}
	n := &s.ctx.nodes[idx]
	r := n.c_rect
	if r.w < 24 || r.h <= 2 {
		return
	}
	saved := c.clip
	canvas.set_clip(c, {0, 0, c.width, c.height})
	strip := canvas.Rect{r.x + r.w - 18, r.y + 1, 17, r.h - 2}
	canvas.fill_rect(c, strip, s.th.surface)
	bg := s.th.surface
	if n.c_disabled {
		bg = s.th.disabled
	} else if n.pressed {
		bg = s.th.pressed
	} else if n.hovered {
		bg = s.th.hover
	}
	if bg != s.th.surface {
		canvas.fill_rect(c, strip, bg)
	}
	col := s.th.text
	if n.c_disabled {
		col = s.th.disabled
	}
	cx := f32(strip.x + strip.w / 2)
	cy := f32(r.y + r.h / 2)
	dir: f32 = 1
	if overlay.is_open(&s.ov) {
		dir = -1
	}
	canvas.stroke_line(c, cx - 4, cy - 2 * dir, cx, cy + 2 * dir, f32(3) / 2, col)
	canvas.stroke_line(c, cx, cy + 2 * dir, cx + 4, cy - 2 * dir, f32(3) / 2, col)
	c.clip = saved
}
