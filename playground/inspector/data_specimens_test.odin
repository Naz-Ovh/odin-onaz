// Headless tests for the data specimens: the virtualized
// list (10,000 procedural rows), the sortable/resizable
// table (2,000 procedural rows) and the dialog frame over
// the base UI. Shared rig and helpers come from
// inspector_test.odin.
package inspector

import "core:testing"
import dialog "onaz:ui/dialog"
import ui "onaz:ui"

@(test)
test_data_catalog :: proc(t: ^testing.T) {
	testing.expect(t, COMPONENT_COUNT == 37 && len(component_names) == 37, "37 components")
	testing.expect(t, len(nav_ids) == 37 && len(component_titles) == 37, "37 nav ids and titles")
	for bad in ([]string{"lists", "tables", "dialogs", "modal"}) {
		testing.expect(t, !valid_component(bad), "near-miss name invalid")
	}
	comp, ok := component_from_name("list")
	testing.expect(t, ok && comp == .List, "list maps")
	comp2, ok2 := component_from_name("table")
	testing.expect(t, ok2 && comp2 == .Table, "table maps")
	comp3, ok3 := component_from_name("dialog")
	testing.expect(t, ok3 && comp3 == .Dialog, "dialog maps")
}

@(test)
test_data_state_size_budget :: proc(t: ^testing.T) {
	testing.expect(t, size_of(Data_State) < 1024, "Data_State stays under ~1 KiB")
	testing.expect(t, size_of(Data_Pending) < 512, "Data_Pending stays small")
}

@(test)
test_data_generators :: proc(t: ^testing.T) {
	buf: [64]u8
	testing.expect(t, data_list_row_text(0, buf[:]) == "Download item #1", "first list row")
	testing.expect(t, data_list_row_text(41, buf[:]) == "Download item #42", "list row 42")
	testing.expect(t, data_list_row_text(9999, buf[:]) == "Download item #10000", "last list row")
	testing.expect(t, data_table_cell_text(0, 0, buf[:]) == "download_0000.zip", "first file cell")
	testing.expect(t, data_table_cell_text(0, 1, buf[:]) == "0.1 MB", "first size cell")
	testing.expect(t, data_table_cell_text(1, 2, buf[:]) == "Downloading", "status cycles")
	testing.expect(t, data_table_cell_text(0, 3, buf[:]) == "12 KB/s", "first speed cell")
	st: Data_State
	st.table_sort_col = -1
	testing.expect(t, data_table_display_row(&st, 123) == 123, "unsorted is identity")
	st.table_sort_col = 1
	testing.expect(t, data_table_display_row(&st, 1) == 333, "size ascending inverse mapping")
	st.table_sort_desc = true
	testing.expect(t, data_table_display_row(&st, 0) == 1667, "size descending inverse mapping")
	st.table_sort_col = 2
	st.table_sort_desc = false
	testing.expect(t, data_table_display_row(&st, 500) == 1, "status ascending groups first Downloading row")
	testing.expect(t, data_table_cell_text(data_table_display_row(&st, 500), 2, buf[:]) == "Downloading", "sorted status cell")
	// Every sortable column is a permutation of the rows.
	for col in 0 ..< 4 {
		seen: [DATA_TABLE_ROWS]bool
		st.table_sort_col = col
		st.table_sort_desc = false
		for d in 0 ..< DATA_TABLE_ROWS {
			u := data_table_display_row(&st, d)
			testing.expect(t, u >= 0 && u < DATA_TABLE_ROWS && !seen[u], "display mapping is a permutation")
			seen[u] = true
		}
	}
}

@(test)
test_list_specimen :: proc(t: ^testing.T) {
	r := rig_make(t, "list")
	defer rig_free(r)
	pump(t, r)
	idx := find_node(r.s, "spec-list")
	testing.expect(t, idx >= 0, "list mounted")
	if idx >= 0 {
		testing.expect(t, r.s.ctx.nodes[idx].content_h == DATA_LIST_ROWS * 24, "content covers all 10000 rows")
	}
	rect, rok := rect_of(r.s, "spec-list")
	testing.expect(t, rok && rect.h > 72, "list viewport is bounded and tall enough")
	click_at(t, r, rect.x + 20, rect.y + 24 + 12)
	testing.expect(t, r.s.data.list_selected == 1, "second row selected")
	testing.expect(t, event_has(r.s, "List selected: Download item #2"), "second row event")
	click_at(t, r, rect.x + 20, rect.y + 2 * 24 + 12)
	testing.expect(t, r.s.data.list_selected == 2, "third row selected")
	testing.expect(t, event_has(r.s, "List selected: Download item #3"), "third row event")
	key(t, r, .Down)
	testing.expect(t, r.s.data.list_selected == 3, "Down moves selection")
	testing.expect(t, event_has(r.s, "List selected: Download item #4"), "keyboard event")
	click_id(t, r, "prop-disabled")
	testing.expect(t, r.s.data.list_disabled, "disabled applies")
	idx = find_node(r.s, "spec-list")
	testing.expect(t, idx >= 0 && r.s.ctx.nodes[idx].c_disabled, "disabled commits to node")
	click_at(t, r, rect.x + 20, rect.y + 12)
	testing.expect(t, r.s.data.list_selected == 3, "disabled list ignores clicks")
	click_id(t, r, "reset")
	testing.expect(t, r.s.data.list_selected == 0 && !r.s.data.list_disabled, "reset restores list defaults")
}

@(test)
test_table_specimen_sort_resize_disabled :: proc(t: ^testing.T) {
	r := rig_make(t, "table")
	defer rig_free(r)
	pump(t, r)
	idx := find_node(r.s, "spec-table")
	testing.expect(t, idx >= 0, "table mounted")
	if idx >= 0 {
		testing.expect(t, r.s.ctx.nodes[idx].content_h == DATA_TABLE_ROWS * 24 + 26, "content covers all 2000 rows")
	}
	testing.expect(t, r.s.data.table_cols[0].title == "File" && r.s.data.table_cols[1].title == "Size", "column titles")
	testing.expect(t, r.s.data.table_cols[2].title == "Status" && r.s.data.table_cols[3].title == "Speed", "column titles 2")
	testing.expect(t, r.s.data.table_sort_col == -1, "starts unsorted")
	rect, rok := rect_of(r.s, "spec-table")
	testing.expect(t, rok && rect.h > 50, "table viewport bounded")
	// Size header is the second column (File width 190).
	click_at(t, r, rect.x + 190 + 40, rect.y + 13)
	testing.expect(t, r.s.data.table_sort_col == 1 && !r.s.data.table_sort_desc, "Size sorts ascending")
	testing.expect(t, event_has(r.s, "Table sort: Size ascending"), "sort event")
	click_at(t, r, rect.x + 190 + 40, rect.y + 13)
	testing.expect(t, r.s.data.table_sort_col == 1 && r.s.data.table_sort_desc, "Size flips descending")
	testing.expect(t, event_has(r.s, "Table sort: Size descending"), "sort desc event")
	// Body row click selects (header 26 + row 1).
	click_at(t, r, rect.x + 20, rect.y + 26 + 24 + 12)
	testing.expect(t, r.s.data.table_selected == 1, "second row selected")
	testing.expect(t, event_has(r.s, "Table selected: download_"), "selection event")
	// Divider drag between File and Size grows File by 24px.
	boundary := rect.x + 190
	send(t, r, ui.Event(ui.Pointer_Down{x = boundary, y = rect.y + 13, button = 1, serial = 5}))
	send(t, r, ui.Event(ui.Pointer_Move{x = boundary + 24, y = rect.y + 13, buttons = 1}))
	send(t, r, ui.Event(ui.Pointer_Up{x = boundary + 24, y = rect.y + 13, button = 1, serial = 5}))
	pump(t, r)
	testing.expect(t, r.s.data.table_cols[0].width == 214, "column width persisted in state")
	testing.expect(t, event_has(r.s, "Table column resized: File 214 px"), "resize event")
	click_id(t, r, "prop-disabled")
	testing.expect(t, r.s.data.table_disabled, "table disabled applies")
	click_at(t, r, rect.x + 214 + 40, rect.y + 13)
	testing.expect(t, r.s.data.table_sort_desc, "disabled table ignores headers")
	click_id(t, r, "reset")
	testing.expect(t, r.s.data.table_sort_col == -1 && r.s.data.table_cols[0].width == 190, "reset restores sort and widths")
	testing.expect(t, !r.s.data.table_disabled && r.s.data.table_selected == 0, "reset restores table defaults")
}

@(test)
test_dialog_open_content_cursor_close :: proc(t: ^testing.T) {
	r := rig_make(t, "dialog")
	defer rig_free(r)
	pump(t, r)
	testing.expect(t, find_node(r.s, "spec-dialog-open") >= 0, "trigger mounted")
	testing.expect(t, !dialog.is_open(&r.s.data.dialog), "closed at start")
	testing.expect(t, find_node(r.s, "spec-dialog-state") >= 0, "state readout mounted")
	click_id(t, r, "spec-dialog-open")
	testing.expect(t, dialog.is_open(&r.s.data.dialog), "trigger opens dialog")
	testing.expect(t, event_has(r.s, "Dialog opened"), "open event")
	bounds := dialog.bounds(&r.s.data.dialog)
	content := dialog.content_rect(&r.s.data.dialog)
	testing.expect(t, bounds.w > 0 && bounds.h > 0, "panel bounds laid out")
	testing.expect(t, content.w > 0 && content.h > 0, "content rect laid out")
	testing.expect(t, content.x >= bounds.x && content.y >= bounds.y &&
		content.x + content.w <= bounds.x + bounds.w && content.y + content.h <= bounds.y + bounds.h, "content inside panel")
	ink := 0
	for yy in content.y ..< content.y + content.h {
		for xx in content.x ..< content.x + content.w {
			if pixel_at(r, xx, yy) == u32(r.s.th.text) {
				ink += 1
			}
		}
	}
	testing.expect(t, ink > 0, "readable content lines painted inside content rect")
	prect := r.s.data.dialog.primary_r
	testing.expect(t, prect.w > 0 && prect.h > 0, "primary button geometry stored")
	send(t, r, ui.Event(ui.Pointer_Move{x = prect.x + prect.w / 2, y = prect.y + prect.h / 2}))
	testing.expect(t, cursor_kind(r.s) == .Pointer, "pointer cursor over dialog primary")
	send(t, r, ui.Event(ui.Pointer_Move{x = content.x + content.w / 2, y = content.y + content.h / 2}))
	testing.expect(t, cursor_kind(r.s) == .Default, "default cursor inside content")
	click_at(t, r, prect.x + prect.w / 2, prect.y + prect.h / 2)
	testing.expect(t, !dialog.is_open(&r.s.data.dialog), "primary closes dialog")
	testing.expect(t, event_has(r.s, "Dialog closed: Primary"), "primary event")
	click_id(t, r, "spec-dialog-open")
	testing.expect(t, dialog.is_open(&r.s.data.dialog), "reopened")
	key(t, r, .Escape)
	testing.expect(t, !dialog.is_open(&r.s.data.dialog), "Escape closes dialog")
	testing.expect(t, event_has(r.s, "Dialog closed: Escape"), "escape event")
	click_id(t, r, "spec-dialog-open")
	click_at(t, r, 4, 4)
	testing.expect(t, !dialog.is_open(&r.s.data.dialog), "backdrop dismiss closes dialog")
	testing.expect(t, event_has(r.s, "Dialog closed: Backdrop"), "backdrop event")
}

@(test)
test_dialog_toggles_and_modal_blocking :: proc(t: ^testing.T) {
	r := rig_make(t, "dialog")
	defer rig_free(r)
	pump(t, r)
	testing.expect(t, r.s.data.dlg_modal && r.s.data.dlg_backdrop && r.s.data.dlg_show_close && !r.s.data.dlg_danger, "dialog defaults")
	click_id(t, r, "prop-dialog-danger")
	testing.expect(t, r.s.data.dlg_danger, "danger toggle applies")
	testing.expect(t, event_has(r.s, "Dialog danger primary: On"), "danger event")
	click_id(t, r, "prop-dialog-backdrop")
	testing.expect(t, !r.s.data.dlg_backdrop, "backdrop toggle applies")
	click_id(t, r, "prop-dialog-close")
	testing.expect(t, !r.s.data.dlg_show_close, "close toggle applies")
	click_id(t, r, "spec-dialog-open")
	testing.expect(t, dialog.is_open(&r.s.data.dialog), "dialog open")
	// Modal: the header Reset behind the backdrop must not fire.
	click_id(t, r, "reset")
	testing.expect(t, dialog.is_open(&r.s.data.dialog), "modal backdrop keeps dialog open without dismiss")
	testing.expect(t, r.s.data.dlg_danger, "base Reset did not run under modal dialog")
	// Inside content: no inner widgets, so the click is swallowed.
	content := dialog.content_rect(&r.s.data.dialog)
	click_at(t, r, content.x + content.w / 2, content.y + content.h / 2)
	testing.expect(t, dialog.is_open(&r.s.data.dialog), "content click stays inside dialog")
	key(t, r, .Escape)
	testing.expect(t, !dialog.is_open(&r.s.data.dialog), "escape closes after toggles")
	click_id(t, r, "reset")
	testing.expect(t, r.s.data.dlg_modal && r.s.data.dlg_backdrop && r.s.data.dlg_show_close && !r.s.data.dlg_danger, "reset restores dialog defaults")
}

@(test)
test_dialog_modeless_passthrough_reset :: proc(t: ^testing.T) {
	r := rig_make(t, "dialog")
	defer rig_free(r)
	pump(t, r)
	click_id(t, r, "prop-dialog-modal")
	testing.expect(t, !r.s.data.dlg_modal, "modeless applies")
	click_id(t, r, "spec-dialog-open")
	testing.expect(t, dialog.is_open(&r.s.data.dialog), "modeless dialog open")
	// The header sits above the centred panel, so Reset passes
	// through and its reset closes the dialog again.
	click_id(t, r, "reset")
	testing.expect(t, event_has(r.s, "Reset to defaults"), "modeless outside click reaches base")
	testing.expect(t, !dialog.is_open(&r.s.data.dialog), "reset closes dialog")
	testing.expect(t, r.s.data.dlg_modal, "reset restores modal default")
}