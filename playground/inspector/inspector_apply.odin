// Inspector pending application (review split of
// inspector.odin): lands committed build results after a frame.
// Pure move, no behaviour change.
package inspector

import theme "onaz:ui/theme"

apply_scalars :: proc(s: ^State, p: Pending) -> bool {
	again := false
	if p.btn_kind_set {
		s.btn_kind = p.btn_kind
		again = true
	}
	if p.disabled_set {
		switch s.comp {
		case .Button:
			s.btn_disabled = p.disabled
		case .Checkbox:
			s.chk_disabled = p.disabled
		case .Text_Field:
			s.text_disabled = p.disabled
		case .Progress:
			s.progress_disabled = p.disabled
		case .Label:
			s.label_disabled = p.disabled
		case .Dropdown:
			s.dd_disabled = p.disabled
		case .Select:
			s.sel_disabled = p.disabled
		case .Popover:
			s.pop_disabled = p.disabled
		case .Popup:
			s.popup_disabled = p.disabled
		case .Toggle:
			s.tog_disabled = p.disabled
		case .Radio:
			s.radio_disabled = p.disabled
		case .Slider:
			s.slider_disabled = p.disabled
		case .Context_Menu:
			s.ctx_disabled = p.disabled
		case .Button_Group:
			s.grp_disabled = p.disabled
		case .List:
			s.data.list_disabled = p.disabled
		case .Table:
			s.data.table_disabled = p.disabled
		case .Tabs:
			s.w2_tabs_disabled = p.disabled
		case .Icon_Button:
			s.w2_icon_disabled = p.disabled
		case .Number_Input:
			s.uwid.num_disabled = p.disabled
		case .Combo_Box:
			s.uwid.combo_disabled = p.disabled
		case .Tree_View:
			s.uwid.tree_disabled = p.disabled
		case .Collapsing_Header, .Ime_Preedit:
		case .Scroll, .Row, .Column, .Separator, .Toast, .Dialog, .Spinner, .File_Picker, .Text_Area, .Color_Picker, .Wrap_Text, .Menu_Bar, .Canvas_View, .Refresh, .Tooltip, .Container, .Card, .Group_Box, .Grid, .Split_Pane, .Image, .Center, .Stack:
		}
		again = true
	}
	if p.chk_checked_set {
		s.chk_checked = p.chk_checked
		again = true
	}
	if p.label_muted_set {
		s.label_muted = p.label_muted
		again = true
	}
	if p.progress_set {
		s.progress_pct = clamp(p.progress_pct, 0, 100)
		again = true
	}
	if p.scroll_rows_set {
		s.scroll_rows = clamp(p.scroll_rows, 4, 24)
		again = true
	}
	if p.row_gap_set {
		s.row_gap = clamp(p.row_gap, 0, 32)
		again = true
	}
	if p.row_grow_set {
		s.row_grow = p.row_grow
		again = true
	}
	if p.col_gap_set {
		s.col_gap = clamp(p.col_gap, 0, 32)
		again = true
	}
	if p.col_stretch_set {
		s.col_stretch = p.col_stretch
		again = true
	}
	if p.col_checked_set {
		s.col_checked = p.col_checked
		again = true
	}
	return again
}

// apply_pending moves provisional build results into specimen state
// after a committed frame. Any applied change needs one more frame
// to paint its result, except damage the ui core already painted
// this frame (hover, press, caret) which needs none.
apply_pending :: proc(s: ^State) -> bool {
	p := s.pend
	again := false
	if p.reset {
		reset_specimens(s)
		again = true
	}
	if apply_text_target(s, p) {
		again = true
	}
	if apply_scalars(s, p) {
		again = true
	}
	if apply_ui3_pending(s, p) {
		again = true
	}
	if p.comp_set {
		s.comp = p.comp
		again = true
	}
	if p.theme_toggle {
		s.dark = !s.dark
		if s.dark {
			theme.init_dark(&s.th)
		} else {
			theme.init(&s.th)
		}
		s.pending_theme_damage = true
		again = true
	}
	if p.win_action_set {
		s.win_action_pending = p.win_action
		again = true
	}
	if p.ov_open_set {
		s.ov_open_pending = true
		again = true
	}
	if p.dd_clear_set {
		s.dd_last = -1
		s.dd_selected = 0
		again = true
	}
	if p.dd_sel_set {
		s.dd_selected = clamp(p.dd_sel, 0, len(dropdown_items) - 1)
		again = true
	}
	if p.sel_sel_set {
		s.sel_selected = clamp(p.sel_sel, 0, len(select_items) - 1)
		again = true
	}
	if apply_controls_pending(s, p) {
		again = true
	}
	if apply_button_pending(s, p) {
		again = true
	}
	if apply_containers_pending(s, p) {
		again = true
	}
	if apply_wave2_pending(s, p) {
		again = true
	}
	if apply_polish_pending(s, p) {
		again = true
	}
	if apply_data_pending(s, p) {
		again = true
	}
	if apply_wave3_pending(s, p) {
		again = true
	}
	if apply_refresh_pending(s, p) {
		again = true
	}
	if apply_uwid_pending(s, p) {
		again = true
	}
	if p.close_set {
		s.close_requested = true
		again = true
	}
	if s.pend_fb_len > 0 {
		s.event_len = set_buf(s.event_buf[:], buf_string(s.pend_fb[:], s.pend_fb_len))
		again = true
	}
	s.pend = {}
	s.pend_fb_len = 0
	return again
}

