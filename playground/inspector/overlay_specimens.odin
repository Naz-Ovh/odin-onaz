// Dropdown, Select, Popover and Popup specimens over onaz:ui/overlay.
// Triggers are real ui.buttons; opening happens only from a
// committed activation (apply_pending -> overlay.open in draw),
// dismissal results land in input() (on_overlay_closed). The
// overlay package owns geometry, item hit-testing and painting;
// this file owns specimen state, Config values (strings valid
// until the next draw), props, feedback and the trigger chevron.
package inspector

import "core:strings"
import dl "onaz:gfx/display_list"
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
	cfg := overlay.Config{kind = overlay_kind_of(s.comp), anchor = anchor, scale = ui.scale_of(&s.ctx)}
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
		cfg.body = strings.to_string(s.pop_body)
	case .Popup:
		cfg.title = "Clear history?"
		cfg.body = "Clear the sample history?"
		cfg.confirm = strings.to_string(s.popup_confirm)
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
			fb_add(s, strings.to_string(s.popup_confirm))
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
}

// --- specimens ---

specimen_dropdown :: proc(s: ^State) {
	if ui.button(&s.ctx, trigger_text(s, "Actions"), {id = "spec-dropdown-trigger", disabled = s.dd_disabled, align = .Start}) {
		s.ov_open_pending = true
		note(s, "Dropdown opened")
	}
}

specimen_select :: proc(s: ^State) {
	item := select_items[clamp(s.sel_selected, 0, len(select_items) - 1)]
	if ui.button(&s.ctx, trigger_text(s, item), {id = "spec-select-trigger", disabled = s.sel_disabled, align = .Start}) {
		s.ov_open_pending = true
		note(s, "Select opened")
	}
}

specimen_popover :: proc(s: ^State) {
	if ui.button(&s.ctx, "Details", {id = "spec-popover-trigger", disabled = s.pop_disabled, align = .Start}) {
		s.ov_open_pending = true
		note(s, "Popover opened")
	}
}

specimen_popup :: proc(s: ^State) {
	if ui.button(&s.ctx, "Clear history", {id = "spec-popup-trigger", kind = .Primary, disabled = s.popup_disabled, align = .Start}) {
		s.ov_open_pending = true
		note(s, "Popup opened")
	}
}

// --- properties ---

props_dropdown :: proc(s: ^State) {
	last := "None"
	if s.dd_last >= 0 && s.dd_last < len(dropdown_items) {
		last = dropdown_items[s.dd_last]
	}
	ui.row(&s.ctx, {gap = 8, pad = 0})
	ui.label(&s.ctx, "Last action")
	ui.label(&s.ctx, last, {id = "prop-dd-current", grow = 1})
	if ui.button(&s.ctx, "Clear last action", {id = "prop-dd-reset", align = .Start}) {
		s.dd_last = -1
		s.dd_selected = 0
		note(s, "Dropdown last action cleared")
	}
	ui.end(&s.ctx)
	prop_disabled(s, &s.dd_disabled)
}

select_prop_ids := [3]string{"prop-sel-0", "prop-sel-1", "prop-sel-2"}
select_values := [3]int{0, 1, 2}

props_select :: proc(s: ^State) {
	ui.row(&s.ctx, {gap = 8, pad = 0})
	ui.label(&s.ctx, "Value")
	if prop_choice(s, select_prop_ids[:], select_items[:], select_values[:], &s.sel_selected) {
		note(s, "Select changed: ", select_items[s.sel_selected])
	}
	ui.end(&s.ctx)
	prop_disabled(s, &s.sel_disabled)
}

props_popover :: proc(s: ^State) {
	prop_text_row(s, "prop-pop-body", "Body", &s.pop_body, "Popover body changed")
	prop_disabled(s, &s.pop_disabled)
}

props_popup :: proc(s: ^State) {
	prop_text_row(s, "prop-popup-confirm", "Confirm", &s.popup_confirm, "Popup confirm label changed")
	prop_disabled(s, &s.popup_disabled)
}

// --- trigger chevron (dropdown/select trailing strip) ---

// record_trigger_chevrons records the dropdown/select trailing chevron into l.
record_trigger_chevrons :: proc(s: ^State, l: ^dl.List) {
	if s.comp != .Dropdown && s.comp != .Select {
		return
	}
	idx := node_index_of(s, trigger_id_of(s.comp))
	if idx < 0 {
		return
	}
	n := &s.ctx.nodes[idx]
	r := n.c_rect
	scale := ui.scale_of(&s.ctx)
	if r.w < ui.scale_at(scale, 24) {
		return
	}
	// Only the chevron: a filled strip would cut the button corners.
	col := s.th.disabled if n.c_disabled else s.th.text
	u := f32(scale) / 1000
	cx := f32(r.x + r.w) - 10 * u
	cy := f32(r.y + r.h / 2)
	dir: f32 = -u if overlay.is_open(&s.ov) else u
	dl.stroke_line(l, cx - 4 * u, cy - 2 * dir, cx, cy + 2 * dir, 1.5 * u, col)
	dl.stroke_line(l, cx, cy + 2 * dir, cx + 4 * u, cy - 2 * dir, 1.5 * u, col)
}
