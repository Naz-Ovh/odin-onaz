// GFM table delimiter parsing, cell splitting and table event emission.
package markdown

// Table parsing helpers and emission.
@(private, require_results)
parse_table_delimiter :: proc(ctx: ^Parse_Ctx, line: string) -> (aligns: [dynamic]Align, ok: bool) {
	aligns.allocator = ctx.allocator
	trimmed := trim_leading_space(line)
	trimmed = trim_trailing_space(trimmed)
	if len(trimmed) == 0 {
		delete(aligns)
		return aligns, false
	}
	has_pipe := contains_byte(trimmed, '|')
	if trimmed[0] == '|' {
		trimmed = trimmed[1:]
	}
	if len(trimmed) > 0 && trimmed[len(trimmed) - 1] == '|' {
		trimmed = trimmed[:len(trimmed) - 1]
	}
	start := 0
	col_ok := false
	for start <= len(trimmed) {
		end := start
		for end < len(trimmed) && trimmed[end] != '|' {
			end += 1
		}
		cell := trim_trailing_space(trim_leading_space(trimmed[start:end]))
		if len(cell) == 0 {
			delete(aligns)
			return aligns, false
		}
		left := cell[0] == ':'
		right := cell[len(cell) - 1] == ':'
		dash_start := 1 if left else 0
		dash_end := len(cell) - (1 if right else 0)
		if dash_end <= dash_start {
			delete(aligns)
			return aligns, false
		}
		for q in dash_start ..< dash_end {
			if cell[q] != '-' {
				delete(aligns)
				return aligns, false
			}
		}
		al := Align.None
		if left && right {
			al = .Center
		} else if left {
			al = .Left
		} else if right {
			al = .Right
		}
		if _, err := append(&aligns, al); err != nil {
			delete(aligns)
			return aligns, false
		}
		col_ok = true
		if end == len(trimmed) {
			break
		}
		start = end + 1
	}
	if !col_ok || (len(aligns) == 1 && !has_pipe && !contains_byte(line, '|')) {
		delete(aligns)
		return aligns, false
	}
	return aligns, true
}

@(private, require_results)
contains_byte :: proc(s: string, b: u8) -> bool {
	for i in 0 ..< len(s) {
		if s[i] == b {
			return true
		}
	}
	return false
}

// table_header_ok checks whether lines start a GFM table and returns alignments.
@(private, require_results)
table_header_ok :: proc(ctx: ^Parse_Ctx, header, delim: string) -> ([dynamic]Align, bool) {
	aligns, ok := parse_table_delimiter(ctx, delim)
	if !ok {
		return aligns, false
	}
	if !contains_byte(header, '|') && !contains_byte(delim, '|') {
		delete(aligns)
		return aligns, false
	}
	if count_table_cells(header) != len(aligns) {
		delete(aligns)
		return aligns, false
	}
	return aligns, true
}

// count_table_cells counts pipe-separated cells without allocating.
@(private, require_results)
count_table_cells :: proc(line: string) -> int {
	trimmed := trim_trailing_space(trim_leading_space(line))
	if len(trimmed) == 0 {
		return 0
	}
	if trimmed[0] == '|' {
		trimmed = trimmed[1:]
	}
	if len(trimmed) > 0 && trimmed[len(trimmed) - 1] == '|' {
		q := len(trimmed) - 1
		if q == 0 || trimmed[q - 1] != '\\' {
			trimmed = trimmed[:q]
		}
	}
	if len(trimmed) == 0 {
		return 1
	}
	count := 1
	i := 0
	for i < len(trimmed) {
		if trimmed[i] == '\\' && i + 1 < len(trimmed) {
			i += 2
			continue
		}
		if trimmed[i] == '|' {
			count += 1
		}
		i += 1
	}
	return count
}

// split_table_row splits a pipe row into trimmed cell slices.
@(private, require_results)
split_table_row :: proc(ctx: ^Parse_Ctx, line: string, cells: ^[dynamic]string) -> bool {
	trimmed := trim_leading_space(line)
	trimmed = trim_trailing_space(trimmed)
	if len(trimmed) > 0 && trimmed[0] == '|' {
		trimmed = trimmed[1:]
	}
	if len(trimmed) > 0 && trimmed[len(trimmed) - 1] == '|' {
		q := len(trimmed) - 1
		escaped := q > 0 && trimmed[q - 1] == '\\'
		if !escaped {
			trimmed = trimmed[:q]
		}
	}
	start := 0
	for i := 0; i <= len(trimmed); i += 1 {
		if i < len(trimmed) && trimmed[i] == '\\' && i + 1 < len(trimmed) {
			i += 1
			continue
		}
		if i == len(trimmed) || trimmed[i] == '|' {
			cell := trim_trailing_space(trim_leading_space(trimmed[start:i]))
			if _, err := append(cells, cell); err != nil {
				return ctx_fail(ctx, .Out_Of_Memory)
			}
			start = i + 1
		}
	}
	return true
}

// parse_table emits a Table tree including header and body rows.
@(private, require_results)
parse_table :: proc(ctx: ^Parse_Ctx, lines: []string, start: int, aligns: [dynamic]Align) -> (int, bool) {
	defer delete(aligns)
	ncols := len(aligns)
	header_cells: [dynamic]string
	header_cells.allocator = ctx.allocator
	defer delete(header_cells)
	if !split_table_row(ctx, lines[start], &header_cells) {
		return 0, false
	}
	if len(header_cells) != ncols {
		return start + 2, true
	}
	if !emit_event(ctx, Event{kind = .Start, tag = .Table}) {
		return 0, false
	}
	if !emit_event(ctx, Event{kind = .Start, tag = .Table_Head}) {
		return 0, false
	}
	if !emit_event(ctx, Event{kind = .Start, tag = .Table_Row}) {
		return 0, false
	}
	for c in 0 ..< ncols {
		if !emit_event(ctx, Event{kind = .Start, tag = .Table_Cell, align = aligns[c]}) {
			return 0, false
		}
		if !append_single_pending(ctx, header_cells[c]) {
			return 0, false
		}
		if !emit_event(ctx, Event{kind = .End, tag = .Table_Cell, align = aligns[c]}) {
			return 0, false
		}
	}
	if !emit_event(ctx, Event{kind = .End, tag = .Table_Row}) {
		return 0, false
	}
	if !emit_event(ctx, Event{kind = .End, tag = .Table_Head}) {
		return 0, false
	}
	j := start + 2
	row_cells: [dynamic]string
	row_cells.allocator = ctx.allocator
	defer delete(row_cells)
	for j < len(lines) {
		if is_blank_line(lines[j]) || is_paragraph_interrupt(lines[j]) {
			break
		}
		if ncols > 1 && !contains_byte(lines[j], '|') {
			break
		}
		clear(&row_cells)
		if !split_table_row(ctx, lines[j], &row_cells) {
			return 0, false
		}
		if !emit_event(ctx, Event{kind = .Start, tag = .Table_Row}) {
			return 0, false
		}
		for c in 0 ..< ncols {
			cell := row_cells[c] if c < len(row_cells) else ""
			if !emit_event(ctx, Event{kind = .Start, tag = .Table_Cell, align = aligns[c]}) {
				return 0, false
			}
			if !append_single_pending(ctx, cell) {
				return 0, false
			}
			if !emit_event(ctx, Event{kind = .End, tag = .Table_Cell, align = aligns[c]}) {
				return 0, false
			}
		}
		if !emit_event(ctx, Event{kind = .End, tag = .Table_Row}) {
			return 0, false
		}
		j += 1
	}
	if !emit_event(ctx, Event{kind = .End, tag = .Table}) {
		return 0, false
	}
	return j, true
}

@(private, require_results)
append_single_pending :: proc(ctx: ^Parse_Ctx, cell: string) -> bool {
	piece_start := len(ctx.pieces)
	if _, err := append(&ctx.pieces, cell); err != nil {
		return ctx_fail(ctx, .Out_Of_Memory)
	}
	idx := len(ctx.draft)
	if !emit_event(ctx, Event{kind = .Text}) {
		return false
	}
	if _, err := append(&ctx.pending, Inline_Pending{
		event_index = idx,
		piece_start = piece_start,
		piece_count = 1,
	}); err != nil {
		return ctx_fail(ctx, .Out_Of_Memory)
	}
	return true
}

