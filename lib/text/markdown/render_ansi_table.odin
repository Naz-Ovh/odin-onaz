// Box-drawn table buffering, cell text capture and width-aware rendering.
package markdown

// table_add_row appends a new cell row to the table buffer.
@(private, require_results)
table_add_row :: proc(st: ^Ansi_State) -> bool {
	row: [dynamic]Ansi_Table_Cell
	row.allocator = st.allocator
	if _, err := append(&st.table.rows, row); err != nil {
		return false
	}
	return true
}

// table_add_cell appends an empty cell and records header alignment.
@(private, require_results)
table_add_cell :: proc(st: ^Ansi_State, align: Align) -> bool {
	if len(st.table.rows) == 0 {
		if !table_add_row(st) {
			return false
		}
	}
	cell: Ansi_Table_Cell
	cell.bytes.allocator = st.allocator
	row := &st.table.rows[len(st.table.rows) - 1]
	if _, err := append(row, cell); err != nil {
		return false
	}
	if !st.table.has_header || st.table.header_rows > 0 || len(st.table.rows) == 1 {
		if len(st.table.aligns) < len(row) {
			if _, err := append(&st.table.aligns, align); err != nil {
				return false
			}
		}
	}
	return true
}

// table_append_text appends inline text to the last cell.
@(private, require_results)
table_append_text :: proc(st: ^Ansi_State, text: string) -> bool {
	if len(st.table.rows) == 0 {
		return true
	}
	row := &st.table.rows[len(st.table.rows) - 1]
	if len(row) == 0 {
		return true
	}
	cell := &row[len(row) - 1]
	if _, err := append(&cell.bytes, ..transmute([]u8)text); err != nil {
		return false
	}
	return true
}

// display_width counts terminal columns for UTF-8 text (wide CJK counts 2).
@(private, require_results)
display_width :: proc(b: []u8) -> int {
	w := 0
	i := 0
	for i < len(b) {
		c := b[i]
		if c < 0x80 {
			w += 1
			i += 1
			continue
		}
		if (c & 0xE0) == 0xC0 {
			i += 2
		} else if (c & 0xF0) == 0xE0 {
			i += 3
		} else {
			i += 4
		}
		w += 2 if c >= 0xE0 else 1
	}
	return w
}

// flush_ansi_table draws a box-drawn table from buffered cells.
@(private, require_results)
flush_ansi_table :: proc(st: ^Ansi_State) -> bool {
	t := &st.table
	ncols := len(t.aligns)
	if len(t.rows) == 0 || ncols == 0 {
		return true
	}
	widths: [dynamic]int
	widths.allocator = st.allocator
	defer delete(widths)
	for c in 0 ..< ncols {
		maxw := 1
		for row in t.rows {
			if c < len(row) {
				w := display_width(row[c].bytes[:])
				if w > maxw {
					maxw = w
				}
			}
		}
		if _, err := append(&widths, maxw); err != nil {
			return false
		}
	}
	if !ansi_style(st, ANSI_DIM) || !write_table_border(st, widths[:], "┌", "┬", "┐") {
		return false
	}
	if !ansi_style(st, ANSI_RESET) {
		return false
	}
	for r in 0 ..< len(t.rows) {
		if r == t.header_rows && t.header_rows > 0 {
			if !ansi_style(st, ANSI_DIM) || !write_table_border(st, widths[:], "├", "┼", "┤") ||
				!ansi_style(st, ANSI_RESET) {
				return false
			}
		}
		if r < t.header_rows {
			if !ansi_style(st, ANSI_BOLD) {
				return false
			}
		}
		if !write_table_row(st, t.rows[r][:], widths[:], t.aligns[:]) {
			return false
		}
		if r < t.header_rows {
			if !ansi_style(st, ANSI_RESET) {
				return false
			}
		}
	}
	if !ansi_style(st, ANSI_DIM) || !write_table_border(st, widths[:], "└", "┴", "┘") ||
		!ansi_style(st, ANSI_RESET) {
		return false
	}
	return true
}

@(private, require_results)
write_repeat :: proc(st: ^Ansi_State, lit: string, count: int) -> bool {
	for _ in 0 ..< count {
		if !ansi_out(st, lit) {
			return false
		}
	}
	return true
}

@(private, require_results)
write_table_border :: proc(st: ^Ansi_State, widths: []int, left, mid, right: string) -> bool {
	if !ansi_out(st, left) {
		return false
	}
	for c in 0 ..< len(widths) {
		if c > 0 && !ansi_out(st, mid) {
			return false
		}
		if !write_repeat(st, "─", widths[c] + 2) {
			return false
		}
	}
	return ansi_out(st, right) && ansi_byte(st, '\n')
}

@(private, require_results)
write_table_row :: proc(st: ^Ansi_State, row: []Ansi_Table_Cell, widths: []int, aligns: []Align) -> bool {
	if !ansi_style(st, ANSI_DIM) || !ansi_out(st, "│") || !ansi_style(st, ANSI_RESET) {
		return false
	}
	for c in 0 ..< len(widths) {
		cell: []u8
		if c < len(row) {
			cell = row[c].bytes[:]
		}
		w := display_width(cell)
		pad := widths[c] - w
		if pad < 0 {
			pad = 0
		}
		al := aligns[c] if c < len(aligns) else Align.None
		left_pad := pad
		right_pad := 0
		if al == .Right {
			left_pad = pad
			right_pad = 0
		} else if al == .Center {
			left_pad = pad / 2
			right_pad = pad - left_pad
		} else if al == .Left || al == .None {
			left_pad = 0
			right_pad = pad
		}
		if !ansi_byte(st, ' ') || !write_repeat(st, " ", left_pad) ||
			!ansi_out(st, string(cell)) || !write_repeat(st, " ", right_pad) ||
			!ansi_byte(st, ' ') {
			return false
		}
		if !ansi_style(st, ANSI_DIM) || !ansi_out(st, "│") || !ansi_style(st, ANSI_RESET) {
			return false
		}
	}
	return ansi_byte(st, '\n')
}
