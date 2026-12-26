// UI refresh specimen (UIS): every new primitive on one page
// in light and dark, reachable as component "refresh". The
// sidebar list is frozen at the first forty components (its
// pixels belong to the snapshot pages), so this page opens by
// name: just playground refresh.
package inspector

import "core:strings"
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
	step_val:       int,
	search:         strings.Builder, // over search_buf
	search_buf:     [TEXT_MAX]u8,
	// UIF text-field specimen (leading icon).
	name:           strings.Builder, // over name_buf
	name_buf:       [TEXT_MAX]u8,
	// The shared-height row's field and search box.
	row_text:       strings.Builder, // over row_text_buf
	row_text_buf:   [TEXT_MAX]u8,
	row_search:     strings.Builder, // over row_search_buf
	row_search_buf: [TEXT_MAX]u8,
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

reset_refresh_specimens :: proc(s: ^State) {
	sel_dd := s.refresh.sel_dd
	s.refresh = {}
	s.refresh.sel_dd = sel_dd
	s.refresh.switch_on = true
	s.refresh.step_val = 3
	s.refresh.seg_none_active = -1
	s.refresh.tree_check = {.Partial, .Checked, .Unchecked, .Checked}
	s.refresh.tree_expanded = {true, false, false, false}
	text_over(&s.refresh.search, s.refresh.search_buf[:], "")
	text_over(&s.refresh.name, s.refresh.name_buf[:], "")
	text_over(&s.refresh.row_text, s.refresh.row_text_buf[:], "")
	text_over(&s.refresh.row_search, s.refresh.row_search_buf[:], "")
}

// Folder choices for the select list (UIM M9/M4): leading
// icons, plus one danger row to specimen the red ink.
refresh_sel_items := [4]overlay.Menu_Item{
	{label = "Downloads", icon_ref = canvas.Icon.Folder},
	{label = "Desktop", icon_ref = canvas.Icon.File},
	{label = "Documents", icon_ref = canvas.Icon.Files},
	{label = "Remove folder", danger = true, icon_ref = canvas.Icon.Trash},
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
	ui.label(&s.ctx, "Files (check tree)", {muted = true})
	none := -1
	res := ui.table(&s.ctx, refresh_tree_cols[:], 4, &none, s, nil, {id = "r-tree", rich_cell = refresh_tree_cell, row_height = 28, sort_col = -1, style = {height = 26 + 4 * 28}})
	if r := res.cell_clicked_row; r >= 0 && r < 4 {
		#partial switch res.cell_part {
		case .Check:
			s.refresh.tree_check[r] = .Unchecked if res.check_state == .Checked else .Checked
			note(s, "Refresh: tree check row ", int_text(s, i32(r)))
		case .Chevron:
			s.refresh.tree_expanded[r] = !s.refresh.tree_expanded[r]
			note(s, "Refresh: tree expand row ", int_text(s, i32(r)))
		}
	}
}

refresh_row_style :: proc() -> ui.Style {
	return ui.Style{pad_x = 16, pad_y = 11}
}

tool_icons := [4]canvas.Icon{.Play, .Trash, .Settings, .Search}
tool_names := [4]string{"Resume", "Remove", "Settings", "Search"}
tool_ids := [4]string{"r-ib-play", "r-ib-trash", "r-ib-gear", "r-ib-search"}
chip_names := [3]string{"All", "Active", "Video"}
chip_counts := [3]i32{8, 3, 2}
chip_ids := [3]string{"r-chip-all", "r-chip-active", "r-chip-video"}
seg_labels := [3]string{"List", "Grid", "Map"}
nav_names := [4]string{"All downloads", "Unfinished", "Finished", "App icon row"}
nav_icons := [4]ui.Icon_Ref{canvas.Icon.Files, canvas.Icon.Play, canvas.Icon.Settings, &refresh_app_icon}
nav_counts := [4]i32{8, 5, 3, 1}
nav_row_ids := [4]string{"r-nav-all", "r-nav-unf", "r-nav-fin", "r-nav-app"}

specimen_refresh :: proc(s: ^State) {
	ui.label(&s.ctx, "Settings", {id = "r-title", style = {font_size = theme.type_title_of(&s.th), font_weight = 650}})
	ui.label(&s.ctx, "8 items, 8.6 GB total", {muted = true, style = {font_size = theme.type_muted_of(&s.th)}})
	ui.label(&s.ctx, "GENERAL", {style = {font_size = theme.type_upper_of(&s.th), font_weight = 650, ink = theme.faint_of(&s.th)}})
	ui.row(&s.ctx, {gap = 6, pad = 0})
	btn_style := ui.Style{height = 32, pad_x = 14, radius = 8, font_weight = 600}
	if ui.button(&s.ctx, "Add URL", {id = "r-add", kind = .Primary, icon = canvas.Icon.Folder, align = .Start, style = btn_style}) {
		note(s, "Refresh: Add URL")
	}
	tool_style := ui.Style{width = 32, height = 32, radius = 8}
	for name, i in tool_names {
		if ui.icon_button(&s.ctx, tool_icons[i], name, {id = tool_ids[i], kind = .Ghost, disabled = i == 3, align = .Start, style = tool_style}) {
			note(s, "Refresh: ", name)
		}
	}
	if ui.select_button(&s.ctx, "Downloads", {id = "r-sel", align = .Start, style = {width = 180, pad_x = 11}}) {
		note(s, "Refresh: select")
	}
	ui.end(&s.ctx) // actions
	ui.row(&s.ctx, {gap = 6, pad = 0})
	for name, i in chip_names {
		dot: canvas.Color
		if i == 2 {
			dot = theme.tile_color(&s.th, .Video)
		}
		if ui.chip(&s.ctx, name, {id = chip_ids[i], selected = s.refresh.chip_sel == i, dot = dot, count = chip_counts[i], show_count = true, align = .Start, style = {pad_x = 11}}) {
			s.refresh.chip_sel = i
			note(s, "Refresh: chip ", name)
		}
	}
	ui.end(&s.ctx) // chips
	if ui.segmented(&s.ctx, seg_labels[:], &s.refresh.seg_active, {id = "r-seg", align = .Start}) {
		note(s, "Refresh: segment ", seg_labels[s.refresh.seg_active])
	}
	ui.row(&s.ctx, {gap = 12, pad = 0})
	ui.column(&s.ctx, {gap = 2, pad = 0, align = .Start, style = {width = 200}})
	for name, i in nav_names {
		if ui.nav_row(&s.ctx, name, nav_icons[i], s.refresh.nav_sel == i, {id = nav_row_ids[i], count = nav_counts[i], show_count = true}) {
			s.refresh.nav_sel = i
			note(s, "Refresh: nav ", name)
		}
	}
	ui.end(&s.ctx) // nav column
	ui.settings_card(&s.ctx, {id = "r-card", gap = 0, pad = 0, grow = 1})
	ui.settings_row(&s.ctx, "Auto-resume", "Restart interrupted downloads", {pad = 11, style = refresh_row_style()})
	if ui.toggle(&s.ctx, "", &s.refresh.switch_on, {id = "r-sw1", align = .Start}) {
		note(s, "Refresh: switch ", fb_bool(s.refresh.switch_on))
	}
	ui.end(&s.ctx)
	ui.settings_row(&s.ctx, "Download folder", "Where files are saved", {pad = 11, style = refresh_row_style()})
	sel_label := refresh_sel_items[clamp(s.refresh.sel_idx, 0, 3)].label
	if ui.select_button(&s.ctx, sel_label, {id = "r-sel2", align = .Start, style = {width = 150, pad_x = 11}}) {
		s.refresh.sel_open_pending = true
		note(s, "Refresh: folder list")
	}
	ui.end(&s.ctx)
	ui.settings_row(&s.ctx, "Compact rows", "", {id = "r-row3", pad = 11, style = refresh_row_style()})
	if ui.toggle(&s.ctx, "", &s.refresh.switch2_on, {id = "r-sw2", align = .Start}) {
		note(s, "Refresh: switch2 ", fb_bool(s.refresh.switch2_on))
	}
	ui.end(&s.ctx)
	ui.end(&s.ctx) // card
	ui.end(&s.ctx) // body
	// UIM additions: stepper, search field, rich stretch table.
	ui.row(&s.ctx, {gap = 8, pad = 0})
	ui.label(&s.ctx, "Connections")
	if ui.stepper(&s.ctx, &s.refresh.step_val, {id = "r-step", min = 1, max = 8, step = 1, align = .Start}) {
		note(s, "Refresh: connections ", int_text(s, i32(s.refresh.step_val)))
	}
	ui.end(&s.ctx)
	// After the stepper row (not above it) so the rig-fold
	// interaction tests keep their click targets; still in
	// the 800x600 snapshot fold at 100% and 120%.
	specimen_refresh_onztabs(s)
	ui.row(&s.ctx, {gap = 8, pad = 0})
	ui.label(&s.ctx, "Search")
	if ui.search_field(&s.ctx, &s.refresh.search, {id = "r-search", placeholder = "Search downloads", hint = "Ctrl K", grow = 1}) {
		note(s, "Refresh: search ", "cleared" if strings.builder_len(s.refresh.search) == 0 else "updated")
	}
	ui.end(&s.ctx)
	ui.row(&s.ctx, {gap = 8, pad = 0})
	ui.label(&s.ctx, "Folder name")
	if ui.text_field(&s.ctx, &s.refresh.name, {id = "r-name", placeholder = "Downloads", grow = 1, icon = canvas.Icon.Folder}) {
		note(s, "Refresh: folder name updated")
	}
	ui.end(&s.ctx)
	// UIF selection style: translucent wash fill (normal ink
	// kept), left accent marker on the cursor row.
	first := 0
	ui.table(&s.ctx, refresh_rich_cols[:], 4, &first, s, nil, {id = "r-rich", rich_cell = refresh_rich_cell, row_height = 38, grow = 1, style = {bg = theme.accent_sel_of(&s.th), border = theme.accent_ink_of(&s.th)}, sel_marker_w = 3})
	// ONZMENU tri-state check tree (below the rich table so
	// the fixed-height page sections above keep their spots).
	specimen_refresh_tree(s)
	specimen_refresh_uip(s)
}

conn_labels := [6]string{"1", "2", "4", "8", "16", "32"}

// UIP specimens: segmented with no preset active (-1),
// progress thickness (default vs 12px), and one row of
// button/select/text/stepper/search at the shared height.
specimen_refresh_uip :: proc(s: ^State) {
	ui.label(&s.ctx, "UIP polish", {muted = true})
	ui.row(&s.ctx, {gap = 8, pad = 0})
	ui.label(&s.ctx, "Max connections (custom 3)")
	if ui.segmented(&s.ctx, conn_labels[:], &s.refresh.seg_none_active, {id = "r-seg-none", align = .Start}) {
		nn := s.refresh.seg_none_active
		note(s, "Refresh: connections preset ", conn_labels[nn] if nn >= 0 else "none")
	}
	ui.end(&s.ctx)
	ui.row(&s.ctx, {gap = 8, pad = 0})
	ui.label(&s.ctx, "Progress")
	ui.progress(&s.ctx, 0.62, {id = "r-prog-def", align = .Start, style = {width = 160}})
	ui.progress(&s.ctx, 0.62, {id = "r-prog-thick", thickness = 12, align = .Start, style = {width = 160}})
	ui.end(&s.ctx)
	ui.row(&s.ctx, {gap = 6, pad = 0})
	ui.button(&s.ctx, "Go", {id = "r-h-btn", align = .Start})
	ui.select_button(&s.ctx, "Downloads", {id = "r-h-sel", align = .Start})
	ui.text_field(&s.ctx, &s.refresh.row_text, {id = "r-h-txt", placeholder = "Name", align = .Start})
	if ui.stepper(&s.ctx, &s.refresh.step_val, {id = "r-h-step", min = 1, max = 8, align = .Start}) {
		s.redraw_due = true
	}
	ui.search_field(&s.ctx, &s.refresh.row_search, {id = "r-h-search", placeholder = "Search", align = .Start})
	ui.end(&s.ctx)
}

tab_labels := [3]string{"Overview", "Peers", "Files"}

// ONZTABS specimen: icon tabs in both underline styles and
// a segmented control with per-item icons. Placed after
// the stepper row so the headless snapshot fold shows it
// without pushing the rig-fold click targets down.
specimen_refresh_onztabs :: proc(s: ^State) {
	ui.row(&s.ctx, {gap = 12, pad = 0})
	ui.label(&s.ctx, "Underline tabs + icons:", {muted = true})
	tab_icons := [3]ui.Icon_Ref{canvas.Icon.Files, canvas.Icon.Play, canvas.Icon.Folder}
	if ui.tabs(&s.ctx, tab_labels[:], &s.refresh.tab_active, {id = "r-tabs-top", align = .Start, tab_style = .Underline_Top, icons = tab_icons[:]}) {
		note(s, "Refresh: top tab ", tab_labels[s.refresh.tab_active])
	}
	if ui.tabs(&s.ctx, tab_labels[:], &s.refresh.tab_bot_active, {id = "r-tabs-bot", align = .Start, tab_style = .Underline_Bottom, icons = tab_icons[:]}) {
		note(s, "Refresh: bottom tab ", tab_labels[s.refresh.tab_bot_active])
	}
	ui.end(&s.ctx)
	seg_icons := [3]ui.Icon_Ref{canvas.Icon.Files, canvas.Icon.Folder, canvas.Icon.Settings}
	if ui.segmented(&s.ctx, tab_labels[:], &s.refresh.seg_icon_active, {id = "r-seg-icons", align = .Start, icons = seg_icons[:]}) {
		note(s, "Refresh: icon segment ", tab_labels[s.refresh.seg_icon_active])
	}
}

props_refresh :: proc(s: ^State) {
	ui.label(&s.ctx, "Dark: top-right toggle. Style lives on each widget opts.", {muted = true})
	ui.label(&s.ctx, "UIM rows: folder select list, connections stepper, search hint/clear, rich stretch table.", {muted = true})
	ui.label(&s.ctx, "UIF rows: icon text field; washed cursor row with left marker (no-selection = -1).", {muted = true})
	ui.label(&s.ctx, "UIP rows: no-hint settings row, progress thickness, segmented none (-1), primary AA ink (dark), shared control heights.", {muted = true})
	ui.label(&s.ctx, "ONZTABS rows: icon tabs, underline top/bottom bars, icon segmented.", {muted = true})
}
