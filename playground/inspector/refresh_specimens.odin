// UI refresh specimen (UIS): every new primitive on one page
// in light and dark, reachable as component "refresh". The
// sidebar list is frozen at the first forty components (its
// pixels belong to the snapshot pages), so this page opens by
// name: just playground refresh. Results stage into pend and
// land in apply_refresh_pending after a committed frame.
package inspector

import "onaz:gfx/canvas"
import overlay "onaz:ui/overlay"
import ui "onaz:ui"
import theme "onaz:ui/theme"

Refresh_State :: struct {
	nav_sel:    int,
	seg_active: int,
	chip_sel:   int,
	switch_on:  bool,
	switch2_on: bool,
	seg_none_active: int,
	// UIM page additions: select list, stepper, search field.
	sel_idx:        int,
	sel_dd:         overlay.Select_Dropdown,
	sel_open_pending: bool,
	step_val:       i32,
	search_buf:     [TEXT_MAX]u8,
	search_len:     int,
	// UIF text-field specimen (leading icon).
	name_buf:       [TEXT_MAX]u8,
	name_len:       int,
	// ONZMENU tree-check specimen: per-row tri-state +
	// expansion for the 6-row files table below.
	tree_check:    [4]ui.Check_State,
	tree_expanded: [4]bool,
	// ONZTABS specimen: underline icon tabs (top/bottom bars)
	// and a segmented control with per-item icons.
	tab_active:     int,
	tab_bot_active: int,
	seg_icon_active: int,
}

Refresh_Pending :: struct {
	sel_open_set: bool,
	sel_set:    bool,
	sel:        int,
	step_set:   bool,
	step:       i32,
	search_set: bool,
	search_value: string, // slice into the ui staging half, same frame only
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
	seg_none_set: bool,
	seg_none:     int,
	name_set:    bool,
	name_value:  string, // slice into the ui staging half, same frame only
	tree_check_set:   bool,
	tree_check_row:   int,
	tree_check_state: ui.Check_State,
	tree_chev_set:    bool,
	tree_chev_row:    int,
	tree_chev_expanded: bool,
	tab_set:      bool,
	tab:          int,
	tab_bot_set:  bool,
	tab_bot:      int,
	seg_icon_set: bool,
	seg_icon:     int,
}

reset_refresh_specimens :: proc(s: ^State) {
	sel_dd := s.refresh.sel_dd
	s.refresh = {}
	s.refresh.sel_dd = sel_dd
	s.refresh.switch_on = true
	s.refresh.step_val = 3
	s.refresh.seg_none_active = -1
	s.refresh.tree_check = {.Partial, .Checked, .Unchecked, .Checked}
	s.refresh.tree_expanded = {true, false, false, false}
}

// Folder choices for the select list (UIM M9/M4): leading
// icons, plus one danger row to specimen the red ink.
refresh_sel_items := [4]overlay.Menu_Item{
	{label = "Downloads", icon_ref = {builtin = .Folder, has_builtin = true}},
	{label = "Desktop", icon_ref = {builtin = .File, has_builtin = true}},
	{label = "Documents", icon_ref = {builtin = .Files, has_builtin = true}},
	{label = "Remove folder", danger = true, icon_ref = {builtin = .Trash, has_builtin = true}},
}

refresh_rich_cols := [3]ui.Table_Column{
	{title = "File", width = 150, min_width = 90, align = .Left, sortable = true, stretch = true},
	{title = "Progress", width = 120, min_width = 80, align = .Left},
	{title = "Size", width = 70, min_width = 60, align = .Right},
}

// App-owned glyph (UIM M3 specimen): a square with a dash,
// in 24-unit design coordinates, stroked at the house width.
refresh_app_pts1 := [4][2]f32{{5, 5}, {19, 5}, {19, 19}, {5, 19}}
refresh_app_pts2 := [2][2]f32{{9, 12}, {15, 12}}
refresh_app_subs := []canvas.Path_Subpath{
	{points = refresh_app_pts1[:], closed = true},
	{points = refresh_app_pts2[:]},
}
refresh_app_icon := ui.App_Icon{subpaths = refresh_app_subs}

// Rich-table demo rows (UIM M1/M2 specimen).
refresh_row_names := [4]string{"movie.mp4", "report-final.pdf", "backup-2026.zip", "song-live.mp3"}
refresh_row_metas := [4]string{"4.2 GB", "18 MB", "1.1 GB", "9 MB"}
refresh_row_speeds := [4]string{"8.4 MB/s", "done", "paused", "1.2 MB/s"}
refresh_row_fracs := [4]f32{0.62, 1, 0.31, 0.85}
refresh_row_kinds := [4]theme.Tile_Kind{.Video, .Document, .Archive, .Music}
refresh_row_labels := [4]string{"MP4", "PDF", "ZIP", "MP3"}
refresh_row_sizes := [4]string{"4.2 GB", "18 MB", "1.1 GB", "9 MB"}

refresh_rich_cell :: proc(user: rawptr, row: int, col: int, buf: []u8) -> ui.Table_Cell {
	_ = buf
	s := cast(^State)user
	r := clamp(row, 0, 3)
	switch col {
	case 0:
		return {kind = .Tile, text = refresh_row_names[r], meta = refresh_row_metas[r],
			tile_color = theme.tile_color(&s.th, refresh_row_kinds[r]), tile_label = refresh_row_labels[r]}
	case 1:
		return {kind = .Progress, frac = refresh_row_fracs[r], meta = refresh_row_speeds[r]}
	}
	return {kind = .Text, text = refresh_row_sizes[r]}
}

// Tree-check specimen rows (ONZMENU): folder rows carry a
// chevron in the check column; files are indented in Name.
refresh_tree_names := [4]string{"Music", "  Rock.mp3", "  Jazz.mp3", "Photos"}
refresh_tree_sizes := [4]string{"12 items", "4.2 MB", "3.8 MB", "38 items"}
refresh_tree_folder := [4]bool{true, false, false, true}
refresh_tree_cols := [3]ui.Table_Column{
	{title = "", width = 64, min_width = 48, align = .Left},
	{title = "Name", width = 160, min_width = 96, align = .Left, stretch = true, grow = 1},
	{title = "Size", width = 80, min_width = 56, align = .Right},
}

refresh_tree_cell :: proc(user: rawptr, row: int, col: int, buf: []u8) -> ui.Table_Cell {
	_ = buf
	s := cast(^State)user
	if s == nil || row < 0 || row >= 4 || col < 0 || col >= 3 {
		return {}
	}
	switch col {
	case 0:
		chev: ui.Chevron_State = .None
		if refresh_tree_folder[row] {
			chev = .Down if s.refresh.tree_expanded[row] else .Right
		}
		return {kind = .Check, check = s.refresh.tree_check[row], chevron = chev}
	case 1:
		return {kind = .Text, text = refresh_tree_names[row]}
	case 2:
		return {kind = .Text, text = refresh_tree_sizes[row]}
	}
	return {}
}

// specimen_refresh_tree is the tri-state check-column table:
// box clicks toggle the row state, chevron clicks expand.
specimen_refresh_tree :: proc(s: ^State) {
	w_label(s, "r-tree-cap", "Files (check tree)", {muted = true})
	res, _ := ui.table_rich(&s.ctx, "r-tree", refresh_tree_cols[:], 4, -1, s, refresh_tree_cell, {row_height = 28, sort_col = -1, style = {has_height = true, height = 26 + 4 * 28}})
	if res.cell_part == .Check && res.cell_clicked_row >= 0 && res.cell_clicked_row < 4 {
		next: ui.Check_State = .Checked
		switch res.check_state {
		case .Checked: next = .Unchecked
		case .Partial, .Unchecked: next = .Checked
		}
		s.pend.refresh.tree_check_set = true
		s.pend.refresh.tree_check_row = res.cell_clicked_row
		s.pend.refresh.tree_check_state = next
		fb_clear(s)
		fb_add(s, "Refresh: tree check row ")
		fb_add_int(s, i32(res.cell_clicked_row))
	}
	if res.cell_part == .Chevron && res.cell_clicked_row >= 0 && res.cell_clicked_row < 4 {
		r := res.cell_clicked_row
		s.pend.refresh.tree_chev_set = true
		s.pend.refresh.tree_chev_row = r
		s.pend.refresh.tree_chev_expanded = !s.refresh.tree_expanded[r]
		fb_clear(s)
		fb_add(s, "Refresh: tree expand row ")
		fb_add_int(s, i32(r))
	}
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
	if r.seg_none_set {
		s.refresh.seg_none_active = r.seg_none
		again = true
	}
	if r.tab_set {
		s.refresh.tab_active = r.tab
		again = true
	}
	if r.tab_bot_set {
		s.refresh.tab_bot_active = r.tab_bot
		again = true
	}
	if r.seg_icon_set {
		s.refresh.seg_icon_active = r.seg_icon
		again = true
	}
	if r.sel_open_set {
		s.refresh.sel_open_pending = true
		again = true
	}
	if r.sel_set {
		s.refresh.sel_idx = r.sel
		again = true
	}
	if r.step_set {
		s.refresh.step_val = r.step
		again = true
	}
	if r.search_set {
		s.refresh.search_len = set_buf(s.refresh.search_buf[:], r.search_value)
		again = true
	}
	if r.name_set {
		s.refresh.name_len = set_buf(s.refresh.name_buf[:], r.name_value)
		again = true
	}
	if r.tree_check_set && r.tree_check_row >= 0 && r.tree_check_row < 4 {
		s.refresh.tree_check[r.tree_check_row] = r.tree_check_state
		again = true
	}
	if r.tree_chev_set && r.tree_chev_row >= 0 && r.tree_chev_row < 4 {
		s.refresh.tree_expanded[r.tree_chev_row] = r.tree_chev_expanded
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
	nav_names := [4]string{"All downloads", "Unfinished", "Finished", "App icon row"}
	nav_icons := [4]canvas.Icon{.Files, .Play, .Settings, .Search}
	nav_counts := [4]i32{8, 5, 3, 1}
	nav_row_ids := [4]string{"r-nav-all", "r-nav-unf", "r-nav-fin", "r-nav-app"}
	for i in 0..<4 {
		nav_opts := ui.Nav_Row_Opts{count = nav_counts[i], show_count = true, has_icon = true}
		if i == 3 {
			nav_opts.icon_ref = ui.icon_ref_app(&refresh_app_icon)
		}
		if w_nav_row(s, nav_row_ids[i], nav_names[i], nav_icons[i], s.refresh.nav_sel == i, nav_opts) {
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
	sel_label := refresh_sel_items[clamp(s.refresh.sel_idx, 0, 3)].label
	if w_select(s, "r-sel2", sel_label, {align = .Start, style = {width = 150, pad_x = 11, has_width = true, has_pad_x = true}}) {
		s.pend.refresh.sel_open_set = true
		fb_clear(s)
		fb_add(s, "Refresh: folder list")
	}
	w_close(s) // r-row2
	_ = ui.settings_row(&s.ctx, "r-row3", "Compact rows", "", {pad = 11, style = refresh_row_style()})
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
	// UIM additions: stepper, search field, rich stretch table.
	w_open_row(s, "r-stepper-row", {gap = 8, pad = 0})
	w_label(s, "r-stepper-cap", "Connections")
	nv, step_changed, _ := ui.stepper(&s.ctx, "r-step", s.refresh.step_val, {min_val = 1, max_val = 8, step = 1, align = .Start})
	if step_changed {
		s.pend.refresh.step_set = true
		s.pend.refresh.step = nv
		fb_clear(s)
		fb_add(s, "Refresh: connections ")
		fb_add_int(s, nv)
	}
	w_close(s) // r-stepper-row
	// After the stepper row (not above it) so the rig-fold
	// interaction tests keep their click targets; still in
	// the 800x600 snapshot fold at 100% and 120%.
	specimen_refresh_onztabs(s)
	w_open_row(s, "r-search-row", {gap = 8, pad = 0})
	w_label(s, "r-search-cap", "Search")
	sres, _ := ui.search_field(&s.ctx, "r-search", buf_string(s.refresh.search_buf[:], s.refresh.search_len), {placeholder = "Search downloads", hint = "Ctrl K", grow = 1})
	if sres.changed {
		s.pend.refresh.search_set = true
		s.pend.refresh.search_value = sres.value
		fb_clear(s)
		fb_add(s, "Refresh: search ")
		if sres.cleared {
			fb_add(s, "cleared")
		} else {
			fb_add(s, "updated")
		}
	}
	w_close(s) // r-search-row
	w_open_row(s, "r-name-row", {gap = 8, pad = 0})
	w_label(s, "r-name-cap", "Folder name")
	nres, _ := ui.text_field(&s.ctx, "r-name", buf_string(s.refresh.name_buf[:], s.refresh.name_len), {placeholder = "Downloads", grow = 1, icon_ref = ui.icon_ref_builtin(.Folder)})
	if nres.changed {
		s.pend.refresh.name_set = true
		s.pend.refresh.name_value = nres.value
		fb_clear(s)
		fb_add(s, "Refresh: folder name updated")
	}
	w_close(s) // r-name-row
	// UIF selection style: translucent wash fill (normal ink
	// kept), left accent marker on the cursor row.
	_, _ = ui.table_rich(&s.ctx, "r-rich", refresh_rich_cols[:], 4, 0, s, refresh_rich_cell, {row_height = 38, grow = 1, style = {bg = theme.accent_sel_of(&s.th), border = theme.accent_ink_of(&s.th)}, sel_marker_w = 3})
	// ONZMENU tri-state check tree (below the rich table so
	// the fixed-height page sections above keep their spots).
	specimen_refresh_tree(s)
	specimen_refresh_uip(s)
}


// UIP specimens: segmented with no preset active (-1),
// progress thickness (default vs 12px), and one row of
// button/select/text/stepper/search at the shared height.
specimen_refresh_uip :: proc(s: ^State) {
	w_label(s, "r-uip-cap", "UIP polish", {muted = true})
	w_open_row(s, "r-segnone-row", {gap = 8, pad = 0})
	w_label(s, "r-segnone-cap", "Max connections (custom 3)")
	conn_labels := [6]string{"1", "2", "4", "8", "16", "32"}
	nn, nch := w_segmented(s, "r-seg-none", conn_labels[:], s.refresh.seg_none_active, {align = .Start})
	if nch {
		s.pend.refresh.seg_none_set = true
		s.pend.refresh.seg_none = nn
		fb_clear(s)
		fb_add(s, "Refresh: connections preset ")
		if nn >= 0 {
			fb_add(s, conn_labels[nn])
		} else {
			fb_add(s, "none")
		}
	}
	w_close(s) // r-segnone-row
	w_open_row(s, "r-prog-row", {gap = 8, pad = 0})
	w_label(s, "r-prog-cap", "Progress")
	_ = ui.progress(&s.ctx, "r-prog-def", 0.62, {align = .Start, style = {width = 160, has_width = true}})
	_ = ui.progress(&s.ctx, "r-prog-thick", 0.62, {thickness = 12, align = .Start, style = {width = 160, has_width = true}})
	w_close(s) // r-prog-row
	w_open_row(s, "r-heights-row", {gap = 6, pad = 0})
	_, _ = ui.button(&s.ctx, "r-h-btn", "Go", {align = .Start})
	_, _ = ui.select_button(&s.ctx, "r-h-sel", "Downloads", {align = .Start})
	_, _ = ui.text_field(&s.ctx, "r-h-txt", "", {placeholder = "Name", align = .Start})
	hv, hch, _ := ui.stepper(&s.ctx, "r-h-step", s.refresh.step_val, {min_val = 1, max_val = 8, align = .Start})
	if hch {
		s.pend.refresh.step_set = true
		s.pend.refresh.step = hv
	}
	_, _ = ui.search_field(&s.ctx, "r-h-search", "", {placeholder = "Search", align = .Start})
	w_close(s) // r-heights-row
}

// ONZTABS specimen: icon tabs in both underline styles and
// a segmented control with per-item icons. Placed after
// the stepper row so the headless snapshot fold shows it
// without pushing the rig-fold click targets down; results
// stage into pend like every other refresh row.
specimen_refresh_onztabs :: proc(s: ^State) {
	w_open_row(s, "r-onztabs-row", {gap = 12, pad = 0})
	w_label(s, "r-onztabs-cap", "Underline tabs + icons:", {muted = true})
	tab_labels := [3]string{"Overview", "Peers", "Files"}
	tab_icons := [3]ui.Icon_Ref{
		{builtin = .Files, has_builtin = true},
		{builtin = .Play, has_builtin = true},
		{builtin = .Folder, has_builtin = true},
	}
	na, ch, _ := ui.tabs(&s.ctx, "r-tabs-top", tab_labels[:], s.refresh.tab_active, {align = .Start, tab_style = .Underline_Top, icons = tab_icons[:]})
	if ch {
		s.pend.refresh.tab_set = true
		s.pend.refresh.tab = na
		fb_clear(s)
		fb_add(s, "Refresh: top tab ")
		fb_add(s, tab_labels[na])
	}
	nb, chb, _ := ui.tabs(&s.ctx, "r-tabs-bot", tab_labels[:], s.refresh.tab_bot_active, {align = .Start, tab_style = .Underline_Bottom, icons = tab_icons[:]})
	w_close(s) // r-onztabs-row
	if chb {
		s.pend.refresh.tab_bot_set = true
		s.pend.refresh.tab_bot = nb
		fb_clear(s)
		fb_add(s, "Refresh: bottom tab ")
		fb_add(s, tab_labels[nb])
	}
	seg_icons := [3]ui.Icon_Ref{
		{builtin = .Files, has_builtin = true},
		{builtin = .Folder, has_builtin = true},
		{builtin = .Settings, has_builtin = true},
	}
	ns, chs, _ := ui.segmented(&s.ctx, "r-seg-icons", tab_labels[:], s.refresh.seg_icon_active, {align = .Start, icons = seg_icons[:]})
	if chs {
		s.pend.refresh.seg_icon_set = true
		s.pend.refresh.seg_icon = ns
		fb_clear(s)
		fb_add(s, "Refresh: icon segment ")
		fb_add(s, tab_labels[ns])
	}
}

props_refresh :: proc(s: ^State) {
	w_label(s, "r-props-note", "Dark: top-right toggle. Style lives on each widget opts.", {muted = true})
	w_label(s, "r-props-uim", "UIM rows: folder select list, connections stepper, search hint/clear, rich stretch table.", {muted = true})
	w_label(s, "r-props-uif", "UIF rows: icon text field; washed cursor row with left marker (no-selection = -1).", {muted = true})
	w_label(s, "r-props-uip", "UIP rows: no-hint settings row, progress thickness, segmented none (-1), primary AA ink (dark), shared control heights.", {muted = true})
	w_label(s, "r-props-onztabs", "ONZTABS rows: icon tabs, underline top/bottom bars, icon segmented.", {muted = true})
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
