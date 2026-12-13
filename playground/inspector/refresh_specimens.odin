// UI refresh specimen (UIS): every new primitive on one page
// in light and dark, reachable as component "refresh". The
// sidebar list is frozen at the first forty components (its
// pixels belong to the snapshot pages), so this page opens by
// name: just playground refresh. Results stage into pend and
// land in apply_refresh_pending after a committed frame.
package inspector

import "onaz:gfx/canvas"
import ui "onaz:ui"
import theme "onaz:ui/theme"

Refresh_State :: struct {
	nav_sel:    int,
	seg_active: int,
	chip_sel:   int,
	switch_on:  bool,
	switch2_on: bool,
}

Refresh_Pending :: struct {
	nav_set:    bool,
	nav:        int,
	chip_set:   bool,
	chip:       int,
	seg_set:    bool,
	seg:        int,
	switch_set: bool,
	switch_on:  bool,
	switch2_set: bool,
	switch2_on: bool,
}

reset_refresh_specimens :: proc(s: ^State) {
	s.refresh = {}
	s.refresh.switch_on = true
}

apply_refresh_pending :: proc(s: ^State, p: Pending) -> bool {
	r := p.refresh
	again := false
	if r.nav_set {
		s.refresh.nav_sel = r.nav
		again = true
	}
	if r.chip_set {
		s.refresh.chip_sel = r.chip
		again = true
	}
	if r.seg_set {
		s.refresh.seg_active = r.seg
		again = true
	}
	if r.switch_set {
		s.refresh.switch_on = r.switch_on
		again = true
	}
	if r.switch2_set {
		s.refresh.switch2_on = r.switch2_on
		again = true
	}
	return again
}

refresh_row_style :: proc() -> ui.Style {
	return ui.Style{pad_x = 16, pad_y = 11, has_pad_x = true, has_pad_y = true}
}

specimen_refresh :: proc(s: ^State) {
	w_label(s, "r-title", "Settings", {style = {font_size = theme.type_title_of(&s.th), font_weight = 650}})
	w_label(s, "r-sub", "8 items, 8.6 GB total", {muted = true, style = {font_size = theme.type_muted_of(&s.th)}})
	w_label(s, "r-upper", "GENERAL", {style = {font_size = theme.type_upper_of(&s.th), font_weight = 650, ink = theme.faint_of(&s.th)}})
	w_open_row(s, "r-actions", {gap = 6, pad = 0})
	btn_style := ui.Style{height = 32, pad_x = 14, radius = 8, font_weight = 600, has_height = true, has_pad_x = true, has_radius = true}
	if w_button(s, "r-add", "Add URL", {kind = .Primary, icon = .Folder, has_icon = true, align = .Start, style = btn_style}) {
		fb_clear(s)
		fb_add(s, "Refresh: Add URL")
	}
	tool_style := ui.Style{width = 32, height = 32, radius = 8, has_width = true, has_height = true, has_radius = true}
	tool_icons := [4]canvas.Icon{.Play, .Trash, .Settings, .Search}
	tool_names := [4]string{"Resume", "Remove", "Settings", "Search"}
	tool_ids := [4]string{"r-ib-play", "r-ib-trash", "r-ib-gear", "r-ib-search"}
	for i in 0..<4 {
		if w_icon_button(s, tool_ids[i], tool_icons[i], tool_names[i], {kind = .Ghost, disabled = i == 3, align = .Start, style = tool_style}) {
			fb_clear(s)
			fb_add(s, "Refresh: ")
			fb_add(s, tool_names[i])
		}
	}
	if w_select(s, "r-sel", "Downloads", {align = .Start, style = {width = 180, pad_x = 11, has_width = true, has_pad_x = true}}) {
		fb_clear(s)
		fb_add(s, "Refresh: select")
	}
	w_close(s) // r-actions
	w_open_row(s, "r-chips", {gap = 6, pad = 0})
	chip_names := [3]string{"All", "Active", "Video"}
	chip_counts := [3]i32{8, 3, 2}
	chip_ids := [3]string{"r-chip-all", "r-chip-active", "r-chip-video"}
	for i in 0..<3 {
		dot: canvas.Color
		if i == 2 {
			dot = theme.tile_color(&s.th, .Video)
		}
		if w_chip(s, chip_ids[i], chip_names[i], {selected = s.refresh.chip_sel == i, dot = dot, count = chip_counts[i], show_count = true, align = .Start, style = {pad_x = 11, has_pad_x = true}}) {
			s.pend.refresh.chip_set = true
			s.pend.refresh.chip = i
			fb_clear(s)
			fb_add(s, "Refresh: chip ")
			fb_add(s, chip_names[i])
		}
	}
	w_close(s) // r-chips
	seg_labels := [3]string{"List", "Grid", "Map"}
	new_seg, seg_changed := w_segmented(s, "r-seg", seg_labels[:], s.refresh.seg_active, {align = .Start})
	if seg_changed {
		s.pend.refresh.seg_set = true
		s.pend.refresh.seg = new_seg
		fb_clear(s)
		fb_add(s, "Refresh: segment ")
		fb_add(s, seg_labels[new_seg])
	}
	w_open_row(s, "r-body", {gap = 12, pad = 0})
	w_open_col(s, "r-navcol", {gap = 2, pad = 0, align = .Start, style = {width = 200, has_width = true}})
	nav_names := [3]string{"All downloads", "Unfinished", "Finished"}
	nav_icons := [3]canvas.Icon{.Files, .Play, .Settings}
	nav_counts := [3]i32{8, 5, 3}
	nav_row_ids := [3]string{"r-nav-all", "r-nav-unf", "r-nav-fin"}
	for i in 0..<3 {
		if w_nav_row(s, nav_row_ids[i], nav_names[i], nav_icons[i], s.refresh.nav_sel == i, {count = nav_counts[i], show_count = true, has_icon = true}) {
			s.pend.refresh.nav_set = true
			s.pend.refresh.nav = i
			fb_clear(s)
			fb_add(s, "Refresh: nav ")
			fb_add(s, nav_names[i])
		}
	}
	w_close(s) // r-navcol
	_ = ui.settings_card(&s.ctx, "r-card", {gap = 0, pad = 0, grow = 1})
	_ = ui.settings_row(&s.ctx, "r-row1", "Auto-resume", "Restart interrupted downloads", {pad = 11, style = refresh_row_style()})
	if w_switch(s, "r-sw1", "", s.refresh.switch_on, {align = .Start}) {
		s.pend.refresh.switch_set = true
		s.pend.refresh.switch_on = !s.refresh.switch_on
		fb_clear(s)
		fb_add(s, "Refresh: switch ")
		fb_add(s, fb_bool(!s.refresh.switch_on))
	}
	w_close(s) // r-row1
	_ = ui.settings_row(&s.ctx, "r-row2", "Download folder", "Where files are saved", {pad = 11, style = refresh_row_style()})
	if w_select(s, "r-sel2", "Downloads", {align = .Start, style = {width = 150, pad_x = 11, has_width = true, has_pad_x = true}}) {
		fb_clear(s)
		fb_add(s, "Refresh: folder select")
	}
	w_close(s) // r-row2
	_ = ui.settings_row(&s.ctx, "r-row3", "Compact rows", "Denser download list", {pad = 11, style = refresh_row_style()})
	if w_switch(s, "r-sw2", "", s.refresh.switch2_on, {align = .Start}) {
		s.pend.refresh.switch2_set = true
		s.pend.refresh.switch2_on = !s.refresh.switch2_on
		fb_clear(s)
		fb_add(s, "Refresh: switch2 ")
		fb_add(s, fb_bool(!s.refresh.switch2_on))
	}
	w_close(s) // r-row3
	w_close(s) // r-card
	w_close(s) // r-body
}

props_refresh :: proc(s: ^State) {
	w_label(s, "r-props-note", "Dark: top-right toggle. Style lives on each widget opts.", {muted = true})
}

w_icon_button :: proc(s: ^State, id: string, icon: canvas.Icon, name: string, opts: ui.Icon_Button_Opts = {}) -> bool {
	clicked, _ := ui.icon_button(&s.ctx, id, icon, name, opts)
	return clicked
}

w_select :: proc(s: ^State, id: string, value: string, opts: ui.Select_Button_Opts = {}) -> bool {
	clicked, _ := ui.select_button(&s.ctx, id, value, opts)
	return clicked
}

w_chip :: proc(s: ^State, id: string, label: string, opts: ui.Chip_Opts = {}) -> bool {
	clicked, _ := ui.chip(&s.ctx, id, label, opts)
	return clicked
}

w_segmented :: proc(s: ^State, id: string, labels: []string, active: int, opts: ui.Segmented_Opts = {}) -> (int, bool) {
	new_active, changed, _ := ui.segmented(&s.ctx, id, labels, active, opts)
	return new_active, changed
}

w_nav_row :: proc(s: ^State, id: string, label: string, icon: canvas.Icon, selected: bool, opts: ui.Nav_Row_Opts = {}) -> bool {
	clicked, _ := ui.nav_row(&s.ctx, id, label, icon, selected, opts)
	return clicked
}

w_switch :: proc(s: ^State, id: string, label: string, on: bool, opts: ui.Toggle_Switch_Opts = {}) -> bool {
	changed, _ := ui.toggle_switch(&s.ctx, id, label, on, opts)
	return changed
}
