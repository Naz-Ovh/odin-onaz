// Virtualized list, table and dialog specimens, plus the
// paint_separators helper moved here from inspector.odin
// (line cap; behaviour unchanged). Both generators are
// procedural and allocation-free: the ui callbacks write into
// the caller scratch buffer during paint, and only visible
// rows are queried. The dialog is stamped over the base UI by
// paint_dialog_stamp after each committed frame, and
// data_input_dialog / data_cursor_kind route its input and
// cursor ahead of the base widgets while it is open.
package inspector

import "onaz:gfx/canvas"
import dl "onaz:gfx/display_list"
import dialog "onaz:ui/dialog"
import theme "onaz:ui/theme"
import ui "onaz:ui"

// record_separators records 1px theme-border hairlines into l.
record_separators :: proc(s: ^State, l: ^dl.List) {
	col := s.th.border
	if top, ok := rect_of(s, "top"); ok {
		dl.fill_rect(l, {top.x, top.y + top.h - 1, top.w, 1}, col)
	}
	if nav, ok := rect_of(s, "nav"); ok {
		dl.fill_rect(l, {nav.x + nav.w - 1, nav.y, 1, nav.h}, col)
	}
	if st, ok := rect_of(s, "status"); ok {
		dl.fill_rect(l, {st.x, st.y, st.w, 1}, col)
	}
}

// --- state ---

DATA_LIST_ROWS :: 10000
DATA_TABLE_ROWS :: 2000

// Data_State is intentionally tiny (ints/bools, the four table
// columns and the dialog state): inspector.State sits just
// under Odin's stack-object vet limit. No row storage lives
// here; rows are generated on demand.
Data_State :: struct {
	list_selected:   int,
	list_disabled:   bool,
	table_selected:  int,
	table_disabled:  bool,
	table_sort_col:  int,
	table_sort_desc: bool,
	table_cols:      [4]ui.Table_Column,
	dlg_modal:       bool,
	dlg_backdrop:    bool,
	dlg_danger:      bool,
	dlg_show_close:  bool,
	dialog:          dialog.State,
	dlg_open_pending: bool, // open once the frame has committed
}

// --- defaults ---

reset_data_specimens :: proc(s: ^State) {
	s.data.list_selected = 0
	s.data.list_disabled = false
	s.data.table_selected = 0
	s.data.table_disabled = false
	s.data.table_sort_col = -1
	s.data.table_sort_desc = false
	s.data.table_cols = [4]ui.Table_Column{
		{title = "File", width = 190, min_width = 96, align = .Left, sortable = true},
		{title = "Size", width = 96, min_width = 64, align = .Right, sortable = true},
		{title = "Status", width = 110, min_width = 72, align = .Left, sortable = true},
		{title = "Speed", width = 96, min_width = 64, align = .Right, sortable = true},
	}
	s.data.dlg_modal = true
	s.data.dlg_backdrop = true
	s.data.dlg_danger = false
	s.data.dlg_show_close = true
	dialog.close(&s.data.dialog)
}

// --- procedural text generation (zero allocation) ---

data_put_str :: proc(buf: []u8, pos_in: int, text: string) -> int {
	pos := pos_in
	for i in 0 ..< len(text) {
		if pos >= len(buf) {
			return pos
		}
		buf[pos] = text[i]
		pos += 1
	}
	return pos
}

data_put_int :: proc(buf: []u8, pos_in: int, v_in: int) -> int {
	pos := pos_in
	if v_in < 0 {
		pos = data_put_str(buf, pos, "-")
	}
	u: u64 = u64(-i64(v_in)) if v_in < 0 else u64(v_in)
	rev: [16]u8
	n := 0
	if u == 0 {
		rev[0] = '0'
		n = 1
	}
	for u > 0 {
		rev[n] = u8('0' + u % 10)
		n += 1
		u /= 10
	}
	for i := n - 1; i >= 0; i -= 1 {
		if pos >= len(buf) {
			return pos
		}
		buf[pos] = rev[i]
		pos += 1
	}
	return pos
}

data_put_padded :: proc(buf: []u8, pos_in: int, v: int, width: int) -> int {
	digits: [16]u8
	n := 0
	x := v
	if x == 0 {
		digits[0] = '0'
		n = 1
	}
	for x > 0 {
		digits[n] = u8('0' + x % 10)
		n += 1
		x /= 10
	}
	pos := pos_in
	for _ in n ..< width {
		if pos >= len(buf) {
			return pos
		}
		buf[pos] = '0'
		pos += 1
	}
	for i := n - 1; i >= 0; i -= 1 {
		if pos >= len(buf) {
			return pos
		}
		buf[pos] = digits[i]
		pos += 1
	}
	return pos
}

data_list_row_text :: proc(row: int, buf: []u8) -> string {
	r := clamp(row, 0, DATA_LIST_ROWS - 1)
	n := data_put_str(buf, 0, "Download item #")
	n = data_put_int(buf, n, r + 1)
	return string(buf[:n])
}

data_list_row :: proc(user: rawptr, row: int, buf: []u8) -> string {
	_ = user
	return data_list_row_text(row, buf)
}

// Table sort keys are modular permutations of 0..<DATA_TABLE_ROWS
// (multipliers coprime with 2000), so the display row for a sort
// is an O(1) inverse mapping instead of stored rows: File sorts
// by its zero-padded number, Size/Speed by their key (displayed
// values are monotonic in the key), Status cycles every 4 rows.
DATA_FILE_MULT :: 1543
DATA_FILE_INV :: 407
DATA_SIZE_MULT :: 997
DATA_SIZE_INV :: 333
DATA_SPEED_MULT :: 1559
DATA_SPEED_INV :: 839

data_table_display_row :: proc(st: ^Data_State, row: int) -> int {
	d := clamp(row, 0, DATA_TABLE_ROWS - 1)
	col := st.table_sort_col
	if col == 2 {
		group := d / 500
		if st.table_sort_desc {
			group = 3 - group
		}
		return group + (d % 500) * 4
	}
	if col < 0 || col > 3 {
		return d
	}
	target := d
	if st.table_sort_desc {
		target = DATA_TABLE_ROWS - 1 - d
	}
	switch col {
	case 0:
		return (target * DATA_FILE_INV) % DATA_TABLE_ROWS
	case 1:
		return (target * DATA_SIZE_INV) % DATA_TABLE_ROWS
	case 3:
		return (target * DATA_SPEED_INV) % DATA_TABLE_ROWS
	}
	return d
}

data_table_cell_text :: proc(i: int, col: int, buf: []u8) -> string {
	statuses := [4]string{"Queued", "Downloading", "Paused", "Done"}
	exts := [4]string{".zip", ".iso", ".mp4", ".bin"}
	switch col {
	case 0:
		file_no := (i * DATA_FILE_MULT) % DATA_TABLE_ROWS
		n := data_put_str(buf, 0, "download_")
		n = data_put_padded(buf, n, file_no, 4)
		n = data_put_str(buf, n, exts[file_no % 4])
		return string(buf[:n])
	case 1:
		kb := 128 + ((i * DATA_SIZE_MULT) % DATA_TABLE_ROWS) * 19
		n := data_put_int(buf, 0, kb / 1024)
		n = data_put_str(buf, n, ".")
		n = data_put_int(buf, n, (kb % 1024) * 10 / 1024)
		n = data_put_str(buf, n, " MB")
		return string(buf[:n])
	case 2:
		return statuses[i % 4]
	case 3:
		kbps := 12 + ((i * DATA_SPEED_MULT) % DATA_TABLE_ROWS) * 3
		n := data_put_int(buf, 0, kbps)
		n = data_put_str(buf, n, " KB/s")
		return string(buf[:n])
	}
	return ""
}

data_table_cell :: proc(user: rawptr, row: int, col: int, buf: []u8) -> string {
	st := cast(^Data_State)user
	if st == nil {
		return ""
	}
	return data_table_cell_text(data_table_display_row(st, row), col, buf)
}

// --- list specimen ---

specimen_list :: proc(s: ^State) {
	res := ui.list(&s.ctx, DATA_LIST_ROWS, &s.data.list_selected, &s.data, data_list_row, {
		id = "spec-list", disabled = s.data.list_disabled, grow = 1, selection = ui.bitset_sel_iface(&s.list_sel),
	})
	buf: [48]u8
	if res.changed {
		note(s, "List selected: ", data_list_row_text(s.data.list_selected, buf[:]),
			" (double-click)" if res.clicks > 1 else "", " (right-click)" if res.button == 3 else "")
	}
	if res.activated {
		note(s, "List activated: ", data_list_row_text(s.data.list_selected, buf[:]))
	}
}

props_list :: proc(s: ^State) {
	prop_disabled(s, &s.data.list_disabled)
}

// --- table specimen ---

specimen_table :: proc(s: ^State) {
	res := ui.table(&s.ctx, s.data.table_cols[:], DATA_TABLE_ROWS, &s.data.table_selected, &s.data, data_table_cell, {
		id = "spec-table", disabled = s.data.table_disabled, grow = 1,
		sort_col = s.data.table_sort_col, sort_desc = s.data.table_sort_desc,
		selection = ui.bitset_sel_iface(&s.table_sel),
	})
	if res.changed {
		under := data_table_display_row(&s.data, s.data.table_selected)
		buf: [64]u8
		note(s, "Table selected: ", data_table_cell_text(under, 0, buf[:]),
			" (double-click)" if res.clicks > 1 else "", " (right-click)" if res.button == 3 else "")
	}
	if res.sort_changed && res.sort_col >= 0 && res.sort_col < 4 {
		s.data.table_sort_col = res.sort_col
		s.data.table_sort_desc = res.sort_desc
		note(s, "Table sort: ", s.data.table_cols[res.sort_col].title, " descending" if res.sort_desc else " ascending")
	}
	if res.col_resized >= 0 && res.col_resized < 4 {
		col := &s.data.table_cols[res.col_resized]
		col.width = max(res.new_col_width, col.min_width if col.min_width > 0 else 48)
		note(s, "Table column resized: ", col.title, " ", int_text(s, res.new_col_width), " px")
	}
}

props_table :: proc(s: ^State) {
	prop_disabled(s, &s.data.table_disabled)
}

// --- dialog specimen ---

data_dialog_config :: proc(s: ^State) -> dialog.Config {
	return dialog.Config{
		title = "Confirm download",
		width = 420, height = 260,
		modal = s.data.dlg_modal, dismiss_on_backdrop = s.data.dlg_backdrop,
		show_close = s.data.dlg_show_close,
		primary_label = "Download", secondary_label = "Cancel",
		danger_primary = s.data.dlg_danger,
		scale = ui.scale_of(&s.ctx),
	}
}

specimen_dialog :: proc(s: ^State) {
	if ui.button(&s.ctx, "Open dialog", {id = "spec-dialog-open", align = .Start}) {
		s.data.dlg_open_pending = true
		note(s, "Dialog opened")
	}
	ui.row(&s.ctx, {gap = 8, pad = 0})
	ui.label(&s.ctx, "Dialog")
	ui.label(&s.ctx, "Open" if dialog.is_open(&s.data.dialog) else "Closed", {id = "spec-dialog-state"})
	ui.end(&s.ctx)
}

props_dialog :: proc(s: ^State) {
	prop_toggle(s, "prop-dialog-modal", "Modal", &s.data.dlg_modal, "Dialog modal: ")
	prop_toggle(s, "prop-dialog-backdrop", "Dismiss on backdrop", &s.data.dlg_backdrop, "Dialog dismiss on backdrop: ")
	prop_toggle(s, "prop-dialog-danger", "Danger primary", &s.data.dlg_danger, "Dialog danger primary: ")
	prop_toggle(s, "prop-dialog-close", "Show close (×)", &s.data.dlg_show_close, "Dialog show close: ")
}

data_action_name :: proc(act: dialog.Action) -> string {
	switch act {
	case .Primary:
		return "Primary"
	case .Secondary:
		return "Secondary"
	case .Close:
		return "Close"
	case .Escape:
		return "Escape"
	case .Backdrop:
		return "Backdrop"
	case .None:
	}
	return "None"
}

on_dialog_result :: proc(s: ^State, res: dialog.Result) {
	fb_clear(s)
	fb_add(s, "Dialog closed: ")
	fb_add(s, data_action_name(res.action))
	commit_event(s)
}

// data_input_dialog routes one event to the open dialog. It
// returns true when the event must not reach the base UI: the
// dialog handled or closed on it, the pointer is inside the
// content rect (this specimen paints readable lines there but
// has no inner widgets to forward to), or a key/text event
// arrives while modal. Modeless events outside the panel and
// Cancel fall through to the base UI.
data_input_dialog :: proc(s: ^State, ev: ui.Event) -> bool {
	if !dialog.is_open(&s.data.dialog) {
		return false
	}
	res := dialog.input(&s.data.dialog, ev)
	if res.closed {
		on_dialog_result(s, res)
		return true
	}
	if res.handled {
		return true
	}
	if data_event_in_content(s, ev) {
		return true
	}
	if s.data.dialog.cfg.modal {
		if _, is_key := ev.(ui.Key); is_key {
			return true
		}
		if _, is_text := ev.(ui.Text_Input); is_text {
			return true
		}
	}
	return false
}

data_event_in_content :: proc(s: ^State, ev: ui.Event) -> bool {
	r := dialog.content_rect(&s.data.dialog)
	if r.w <= 0 || r.h <= 0 {
		return false
	}
	has := false
	x: i32 = 0
	y: i32 = 0
	#partial switch e in ev {
	case ui.Pointer_Move:
		x, y, has = e.x, e.y, true
	case ui.Pointer_Down:
		x, y, has = e.x, e.y, true
	case ui.Pointer_Up:
		x, y, has = e.x, e.y, true
	case ui.Pointer_Wheel:
		x, y, has = e.x, e.y, true
	case:
	}
	return has && x >= r.x && x < r.x + r.w && y >= r.y && y < r.y + r.h
}

// data_cursor_kind reports the dialog cursor decision: handled
// is true when the dialog owns the cursor answer (Pointer over
// its buttons, Default anywhere while modal so base widgets
// under the backdrop never light a hand). Modeless dialogs
// only claim the Pointer case; elsewhere the base ui cursor
// stands.
data_cursor_kind :: proc(s: ^State) -> (ui.Cursor_Kind, bool) {
	if !dialog.is_open(&s.data.dialog) {
		return .Default, false
	}
	if ck := dialog.cursor_kind(&s.data.dialog); ck == .Pointer {
		return ck, true
	}
	if s.data.dialog.cfg.modal {
		return .Default, true
	}
	return .Default, false
}

// record_dialog_stamp records the open dialog and its content lines into l.
record_dialog_stamp :: proc(s: ^State, l: ^dl.List, width, height: i32) {
	if !dialog.is_open(&s.data.dialog) {
		return
	}
	content, ok := dialog.record_frame(&s.data.dialog, l, width, height, data_dialog_config(s), s.ctx.text, s.th, ui.motion_clock(&s.ctx))
	if !ok {
		return
	}
	group := dialog.content_begin(&s.data.dialog, l)
	record_dialog_content(s, l, content)
	dialog.content_end(l, group)
}

record_dialog_content :: proc(s: ^State, l: ^dl.List, content: canvas.Rect) {
	if content.w <= 0 || content.h <= 0 {
		return
	}
	lines := [4]string{
		"Download 2 files (48.2 MB) to ~/Downloads.",
		"Resume interrupted transfers automatically.",
		"Verify checksums after each download.",
		"Press Download, or Cancel to dismiss.",
	}
	scale := ui.scale_of(&s.ctx)
	fs := ui.scale_at(scale, s.th.font_size if s.th.font_size > 0 else 13)
	style := ui.Text_Style{size_px = fs}
	ascent, _, line_h := s.ctx.text.metrics(s.ctx.text.ctx, style)
	if line_h <= 0 {
		line_h = fs * 6 / 5
	}
	if !dl.push_clip(l, content) {
		return
	}
	// The dialog leaves its content area to the app.
	dl.fill_rect(l, content, theme.dialog_bg_of(&s.th))
	inset := ui.scale_at(scale, 2)
	baseline := content.y + ascent + inset
	for line in lines {
		if baseline > content.y + content.h {
			break
		}
		ui.record_text(l, s.ctx.text, content.x + inset, baseline, line, style, s.th.text, content.w - 2 * inset)
		baseline += line_h + 2 * inset
	}
	_ = dl.pop_clip(l)
}

// --- dispatch (one call from build.odin per switch) ---

specimen_data :: proc(s: ^State) {
	#partial switch s.comp {
	case .List:
		specimen_list(s)
	case .Table:
		specimen_table(s)
	case .Dialog:
		specimen_dialog(s)
	case:
	}
}

props_data :: proc(s: ^State) {
	#partial switch s.comp {
	case .List:
		props_list(s)
	case .Table:
		props_table(s)
	case .Dialog:
		props_dialog(s)
	case:
	}
}