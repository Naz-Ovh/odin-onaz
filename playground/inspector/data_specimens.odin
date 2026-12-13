// Virtualized list, table and dialog specimens, plus the
// paint_separators helper moved here from inspector.odin
// (line cap; behaviour unchanged). Builds record only
// provisional results into s.pend.data; state lands after a
// committed frame via apply_data_pending. Both generators are
// procedural and allocation-free: the ui callbacks write into
// the caller scratch buffer during paint, and only visible
// rows are queried. The dialog is stamped over the base UI by
// paint_dialog_stamp after each committed frame, and
// data_input_dialog / data_cursor_kind route its input and
// cursor ahead of the base widgets while it is open.
package inspector

import "onaz:gfx/canvas"
import dialog "onaz:ui/dialog"
import ui "onaz:ui"

// paint_separators draws 1px theme-border hairlines (below the
// header, right of the nav, above the status strip) from the
// committed layout rects, after the ui paint. It runs on every
// committed draw, so partial repaints that erase a line are
// followed by a redraw here, and buffer switches (full repaint)
// get the lines too. The caller's clip is saved and restored.
paint_separators :: proc(s: ^State, c: ^canvas.Canvas) {
	saved := c.clip
	canvas.set_clip(c, {0, 0, c.width, c.height})
	col := s.th.border
	if top, ok := rect_of(s, "top"); ok {
		canvas.fill_rect(c, {top.x, top.y + top.h - 1, top.w, 1}, col)
	}
	if nav, ok := rect_of(s, "nav"); ok {
		canvas.fill_rect(c, {nav.x + nav.w - 1, nav.y, 1, nav.h}, col)
	}
	if st, ok := rect_of(s, "status"); ok {
		canvas.fill_rect(c, {st.x, st.y, st.w, 1}, col)
	}
	c.clip = saved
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
}

// Data_Pending is the provisional counterpart, embedded in
// Pending as pend.data.
Data_Pending :: struct {
	list_sel_set:      bool,
	list_sel:          int,
	table_sel_set:     bool,
	table_sel:         int,
	table_sort_set:    bool,
	table_sort_col:    int,
	table_sort_desc:   bool,
	table_resize_set:  bool,
	table_col_resized: int,
	table_new_width:   i32,
	dlg_modal_set:     bool,
	dlg_modal:         bool,
	dlg_backdrop_set:  bool,
	dlg_backdrop:      bool,
	dlg_danger_set:    bool,
	dlg_danger:        bool,
	dlg_close_set:     bool,
	dlg_show_close:    bool,
	dlg_open_set:      bool,
}

// --- defaults and pending application ---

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

apply_data_pending :: proc(s: ^State, p: Pending) -> bool {
	again := false
	if p.data.list_sel_set {
		s.data.list_selected = clamp(p.data.list_sel, 0, DATA_LIST_ROWS - 1)
		again = true
	}
	if p.data.table_sel_set {
		s.data.table_selected = clamp(p.data.table_sel, 0, DATA_TABLE_ROWS - 1)
		again = true
	}
	if p.data.table_sort_set {
		s.data.table_sort_col = clamp(p.data.table_sort_col, -1, 3)
		s.data.table_sort_desc = p.data.table_sort_desc && s.data.table_sort_col >= 0
		again = true
	}
	if p.data.table_resize_set && p.data.table_col_resized >= 0 && p.data.table_col_resized < 4 {
		col := &s.data.table_cols[p.data.table_col_resized]
		min_w := col.min_width
		if min_w <= 0 {
			min_w = 48
		}
		col.width = max(p.data.table_new_width, min_w)
		again = true
	}
	if p.data.dlg_modal_set {
		s.data.dlg_modal = p.data.dlg_modal
		again = true
	}
	if p.data.dlg_backdrop_set {
		s.data.dlg_backdrop = p.data.dlg_backdrop
		again = true
	}
	if p.data.dlg_danger_set {
		s.data.dlg_danger = p.data.dlg_danger
		again = true
	}
	if p.data.dlg_close_set {
		s.data.dlg_show_close = p.data.dlg_show_close
		again = true
	}
	if p.data.dlg_open_set {
		// Trap Tab inside the page tree while the modal dialog
		// is open; closing it restores the pre-dialog focus.
		// (This specimen paints text lines in the content rect,
		// so the page root is the honest subtree here.)
		dialog.bind_context(&s.data.dialog, &s.ctx, ui.handle_of_id(&s.ctx, "root"))
		dialog.open(&s.data.dialog, data_dialog_config(s))
		again = true
	}
	return again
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
	res, _ := ui.list(&s.ctx, "spec-list", DATA_LIST_ROWS, s.data.list_selected, &s.data, data_list_row, {
		disabled = s.data.list_disabled, grow = 1, selection = ui.bitset_sel_iface(&s.list_sel),
	})
	if res.changed {
		sel := clamp(res.selected, 0, DATA_LIST_ROWS - 1)
		s.pend.data.list_sel_set = true
		s.pend.data.list_sel = sel
		fb_clear(s)
		fb_add(s, "List selected: ")
		buf: [48]u8
		fb_add(s, data_list_row_text(sel, buf[:]))
		if res.clicks > 1 {
			fb_add(s, " (double-click)")
		}
		if res.button == 3 {
			fb_add(s, " (right-click)")
		}
	}
	if res.activated {
		sel := clamp(res.selected, 0, DATA_LIST_ROWS - 1)
		fb_clear(s)
		fb_add(s, "List activated: ")
		buf: [48]u8
		fb_add(s, data_list_row_text(sel, buf[:]))
	}
}

props_list :: proc(s: ^State) {
	prop_disabled(s, s.data.list_disabled)
}

// --- table specimen ---

specimen_table :: proc(s: ^State) {
	res, _ := ui.table(&s.ctx, "spec-table", s.data.table_cols[:], DATA_TABLE_ROWS, s.data.table_selected, &s.data, data_table_cell, {
		disabled = s.data.table_disabled, grow = 1,
		sort_col = s.data.table_sort_col, sort_desc = s.data.table_sort_desc,
		selection = ui.bitset_sel_iface(&s.table_sel),
	})
	if res.changed {
		sel := clamp(res.selected, 0, DATA_TABLE_ROWS - 1)
		s.pend.data.table_sel_set = true
		s.pend.data.table_sel = sel
		under := data_table_display_row(&s.data, sel)
		fb_clear(s)
		fb_add(s, "Table selected: ")
		buf: [64]u8
		fb_add(s, data_table_cell_text(under, 0, buf[:]))
		if res.clicks > 1 {
			fb_add(s, " (double-click)")
		}
		if res.button == 3 {
			fb_add(s, " (right-click)")
		}
	}
	if res.sort_changed && res.sort_col >= 0 && res.sort_col < 4 {
		s.pend.data.table_sort_set = true
		s.pend.data.table_sort_col = res.sort_col
		s.pend.data.table_sort_desc = res.sort_desc
		fb_clear(s)
		fb_add(s, "Table sort: ")
		fb_add(s, s.data.table_cols[res.sort_col].title)
		fb_add(s, " descending" if res.sort_desc else " ascending")
	}
	if res.col_resized >= 0 && res.col_resized < 4 {
		s.pend.data.table_resize_set = true
		s.pend.data.table_col_resized = res.col_resized
		s.pend.data.table_new_width = res.new_col_width
		fb_clear(s)
		fb_add(s, "Table column resized: ")
		fb_add(s, s.data.table_cols[res.col_resized].title)
		fb_add(s, " ")
		fb_add_int(s, res.new_col_width)
		fb_add(s, " px")
	}
}

props_table :: proc(s: ^State) {
	prop_disabled(s, s.data.table_disabled)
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
	}
}

specimen_dialog :: proc(s: ^State) {
	if w_button(s, "spec-dialog-open", "Open dialog", {align = .Start}) {
		s.pend.data.dlg_open_set = true
		fb_clear(s)
		fb_add(s, "Dialog opened")
	}
	w_open_row(s, "spec-dialog-state-row", {gap = 8, pad = 0})
	w_label(s, "spec-dialog-state-cap", "Dialog")
	w_label(s, "spec-dialog-state", "Open" if dialog.is_open(&s.data.dialog) else "Closed")
	w_close(s)
}

prop_data_toggle :: proc(s: ^State, id: string, caption: string, value: ^bool,
	set_flag: ^bool, pend_value: ^bool, fb_prefix: string) {
	v := w_checkbox(s, id, caption, value^, {align = .Start})
	if v != value^ {
		set_flag^ = true
		pend_value^ = v
		fb_clear(s)
		fb_add(s, fb_prefix)
		fb_add(s, fb_bool(v))
	}
}

props_dialog :: proc(s: ^State) {
	prop_data_toggle(s, "prop-dialog-modal", "Modal", &s.data.dlg_modal,
		&s.pend.data.dlg_modal_set, &s.pend.data.dlg_modal, "Dialog modal: ")
	prop_data_toggle(s, "prop-dialog-backdrop", "Dismiss on backdrop", &s.data.dlg_backdrop,
		&s.pend.data.dlg_backdrop_set, &s.pend.data.dlg_backdrop, "Dialog dismiss on backdrop: ")
	prop_data_toggle(s, "prop-dialog-danger", "Danger primary", &s.data.dlg_danger,
		&s.pend.data.dlg_danger_set, &s.pend.data.dlg_danger, "Dialog danger primary: ")
	prop_data_toggle(s, "prop-dialog-close", "Show close (×)", &s.data.dlg_show_close,
		&s.pend.data.dlg_close_set, &s.pend.data.dlg_show_close, "Dialog show close: ")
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
	_ = ui.context_damage_all(&s.ctx)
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

// paint_dialog_stamp draws the open dialog over the base UI
// (inspector.draw calls this after the base paint) and paints
// the specimen's readable content lines inside the returned
// content rect.
paint_dialog_stamp :: proc(s: ^State, c: ^canvas.Canvas) {
	if !dialog.is_open(&s.data.dialog) {
		return
	}
	content, ok := dialog.draw_frame(&s.data.dialog, c^, data_dialog_config(s), s.ctx.text, s.th)
	if !ok {
		return
	}
	paint_dialog_content(s, c, content)
}

paint_dialog_content :: proc(s: ^State, c: ^canvas.Canvas, content: canvas.Rect) {
	if content.w <= 0 || content.h <= 0 {
		return
	}
	lines := [4]string{
		"Download 2 files (48.2 MB) to ~/Downloads.",
		"Resume interrupted transfers automatically.",
		"Verify checksums after each download.",
		"Press Download, or Cancel to dismiss.",
	}
	fs := s.th.font_size
	if fs <= 0 {
		fs = 13
	}
	style := ui.Text_Style{size_px = fs}
	ascent, _, line_h := s.ctx.text.metrics(s.ctx.text.ctx, style)
	if line_h <= 0 {
		line_h = fs * 6 / 5
	}
	saved := c.clip
	canvas.set_clip(c, content)
	baseline := content.y + ascent + 2
	for line in lines {
		if baseline > content.y + content.h {
			break
		}
		_, _ = s.ctx.text.draw(s.ctx.text.ctx, c, content.x + 2, baseline, line, style, s.th.text, content.w - 4)
		baseline += line_h + 4
	}
	c.clip = saved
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