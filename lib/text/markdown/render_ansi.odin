// ANSI terminal renderer: styled headings, wrapping, lists, code and box tables.
package markdown

import "core:mem"

ANSI_RESET   :: "\x1b[0m"
ANSI_BOLD    :: "\x1b[1m"
ANSI_ITALIC  :: "\x1b[3m"
ANSI_STRIKE  :: "\x1b[9m"
ANSI_DIM     :: "\x1b[2m"
ANSI_LINK    :: "\x1b[4;34m"
ANSI_CODE    :: "\x1b[36m"
ANSI_QUOTE   :: "\x1b[2;36m"
ANSI_TASK_OK :: "\x1b[32m"
ANSI_TASK_NO :: "\x1b[33m"

// to_ansi renders Markdown into a styled ANSI string owned by allocator.
@(require_results)
to_ansi :: proc(
	src: string,
	width := 80,
	opts := DEFAULT_OPTIONS,
	allocator := context.allocator,
) -> (string, Error) {
	buf: [dynamic]u8
	buf.allocator = allocator
	err := to_ansi_into(&buf, src, width, opts, allocator)
	if err != .None {
		delete(buf)
		return "", err
	}
	if len(buf) == 0 {
		delete(buf)
		return "", .None
	}
	return string(buf[:]), .None
}

// to_ansi_into appends terminal-rendered Markdown to dst.
to_ansi_into :: proc(
	dst: ^[dynamic]u8,
	src: string,
	width := 80,
	opts := DEFAULT_OPTIONS,
	allocator := context.allocator,
) -> Error {
	if dst.allocator.procedure == nil {
		dst.allocator = allocator
	}
	events, err := parse_events(src, opts, allocator)
	if err != .None {
		return err
	}
	defer events_destroy(events, allocator)
	st: Ansi_State
	st.dst = dst
	st.width = width
	st.allocator = allocator
	st.lists.allocator = allocator
	st.links.allocator = allocator
	st.images.allocator = allocator
	table_init(&st.table, allocator)
	defer ansi_state_destroy(&st)
	if !render_ansi_events(&st, events) {
		return .Out_Of_Memory
	}
	return .None
}

Ansi_List_Ctx :: struct {
	ordered:  bool,
	next_num: u32,
}

Ansi_Table_Cell :: struct {
	bytes: [dynamic]u8,
}

Ansi_Table_State :: struct {
	rows:        [dynamic][dynamic]Ansi_Table_Cell,
	aligns:      [dynamic]Align,
	header_rows: int,
	has_header:  bool,
}

Ansi_State :: struct {
	dst:           ^[dynamic]u8,
	width:         int,
	col:           int,
	pending_space: bool,
	allocator:     mem.Allocator,
	lists:         [dynamic]Ansi_List_Ctx,
	quote_depth:   int,
	links:         [dynamic]string,
	images:        [dynamic]string,
	in_code:       bool,
	in_image:      int,
	heading:       bool,
	heading_level: u8,
	in_table:      bool,
	table:         Ansi_Table_State,
}

@(private)
table_init :: proc(t: ^Ansi_Table_State, allocator: mem.Allocator) {
	t.rows.allocator = allocator
	t.aligns.allocator = allocator
}

@(private)
table_clear :: proc(t: ^Ansi_Table_State) {
	for &row in t.rows {
		for &cell in row {
			delete(cell.bytes)
		}
		delete(row)
	}
	clear(&t.rows)
	clear(&t.aligns)
	t.header_rows = 0
	t.has_header = false
}

@(private)
ansi_state_destroy :: proc(st: ^Ansi_State) {
	table_clear(&st.table)
	delete(st.table.rows)
	delete(st.table.aligns)
	delete(st.lists)
	delete(st.links)
	delete(st.images)
}

// ansi_out appends raw bytes and tracks terminal column.
@(private, require_results)
ansi_out :: proc(st: ^Ansi_State, s: string) -> bool {
	if len(s) == 0 {
		return true
	}
	if _, err := append(st.dst, ..transmute([]u8)s); err != nil {
		return false
	}
	for i in 0 ..< len(s) {
		if s[i] == '\n' {
			st.col = 0
		} else if (s[i] & 0xC0) != 0x80 {
			st.col += 1
		}
	}
	return true
}

@(private, require_results)
ansi_byte :: proc(st: ^Ansi_State, b: u8) -> bool {
	if _, err := append(st.dst, b); err != nil {
		return false
	}
	if b == '\n' {
		st.col = 0
	} else {
		st.col += 1
	}
	return true
}

// ansi_style writes escape sequences without advancing the column.
@(private, require_results)
ansi_style :: proc(st: ^Ansi_State, seq: string) -> bool {
	if _, err := append(st.dst, ..transmute([]u8)seq); err != nil {
		return false
	}
	return true
}

// ansi_indent writes list and quote indentation for a continuation line.
@(private, require_results)
ansi_indent_cont :: proc(st: ^Ansi_State) -> bool {
	for _ in 0 ..< len(st.lists) {
		if !ansi_out(st, "  ") {
			return false
		}
	}
	for _ in 0 ..< st.quote_depth {
		if !ansi_out(st, "│ ") {
			return false
		}
	}
	return true
}

// ansi_indent_item writes indentation for a new list item marker.
@(private, require_results)
ansi_indent_item :: proc(st: ^Ansi_State) -> bool {
	n := len(st.lists)
	if n > 0 {
		n -= 1
	}
	for _ in 0 ..< n {
		if !ansi_out(st, "  ") {
			return false
		}
	}
	for _ in 0 ..< st.quote_depth {
		if !ansi_out(st, "│ ") {
			return false
		}
	}
	return true
}

// ansi_bare_newline terminates a line without indentation.
@(private, require_results)
ansi_bare_newline :: proc(st: ^Ansi_State) -> bool {
	st.pending_space = false
	return ansi_byte(st, '\n')
}

// ansi_newline terminates a line and indents continuation lines.
@(private, require_results)
ansi_newline :: proc(st: ^Ansi_State) -> bool {
	st.pending_space = false
	if !ansi_byte(st, '\n') {
		return false
	}
	return ansi_indent_cont(st)
}

// ansi_ensure_newline ends a non-empty line.
@(private, require_results)
ansi_ensure_newline :: proc(st: ^Ansi_State) -> bool {
	if st.col > 0 {
		return ansi_bare_newline(st)
	}
	return true
}

// ansi_wrapped writes text with width-aware word wrapping.
@(private, require_results)
ansi_wrapped :: proc(st: ^Ansi_State, s: string, style: string) -> bool {
	if len(s) == 0 {
		return true
	}
	if len(style) > 0 && !ansi_style(st, style) {
		return false
	}
	start := 0
	for start < len(s) {
		c := s[start]
		if c == ' ' || c == '\t' || c == '\n' {
			if c != '\n' {
				st.pending_space = true
			} else if !ansi_newline(st) {
				return false
			}
			start += 1
			continue
		}
		end := start
		for end < len(s) && s[end] != ' ' && s[end] != '\t' && s[end] != '\n' {
			end += 1
		}
		word := s[start:end]
		extra := 1 if st.pending_space && st.col > 0 else 0
		if st.width > 0 && st.col > 0 && st.col + extra + len(word) > st.width {
			if !ansi_newline(st) {
				return false
			}
			extra = 0
		}
		if extra > 0 {
			if !ansi_byte(st, ' ') {
				return false
			}
		}
		st.pending_space = false
		if !ansi_out(st, word) {
			return false
		}
		start = end
	}
	if len(style) > 0 {
		return ansi_style(st, ANSI_RESET)
	}
	return true
}

// render_ansi_events walks the flat event stream and writes ANSI output.
@(private, require_results)
render_ansi_events :: proc(st: ^Ansi_State, events: []Event) -> bool {
	for ev in events {
		switch ev.kind {
		case .Start:
			if !ansi_start(st, ev) {
				return false
			}
		case .End:
			if !ansi_end(st, ev) {
				return false
			}
		case .Text:
			if st.in_table {
				if !table_append_text(st, ev.text) {
					return false
				}
			} else if st.in_code {
				if !ansi_out(st, ev.text) {
					return false
				}
			} else if !ansi_wrapped(st, ev.text, ansi_current_style(st)) {
				return false
			}
		case .Code:
			if st.in_table {
				if !table_append_text(st, ev.text) {
					return false
				}
			} else if !ansi_wrapped(st, ev.text, ANSI_CODE) {
				return false
			}
		case .Html:
			continue
		case .Soft_Break:
			if st.in_table {
				if !table_append_text(st, " ") {
					return false
				}
			} else if !ansi_newline(st) {
				return false
			}
		case .Hard_Break:
			if st.in_table {
				if !table_append_text(st, " ") {
					return false
				}
			} else if !ansi_newline(st) {
				return false
			}
		case .Rule:
			if !ansi_ensure_newline(st) || !ansi_style(st, ANSI_DIM) {
				return false
			}
			n := st.width if st.width > 0 else 40
			if n > 40 {
				n = 40
			}
			for _ in 0 ..< n {
				if !ansi_out(st, "─") {
					return false
				}
			}
			if !ansi_style(st, ANSI_RESET) || !ansi_byte(st, '\n') {
				return false
			}
		case .Task_Marker:
			if st.in_table {
				if !table_append_text(st, "[x] " if ev.checked else "[ ] ") {
					return false
				}
				continue
			}
			if !ansi_style(st, ANSI_TASK_OK if ev.checked else ANSI_TASK_NO) {
				return false
			}
			if !ansi_out(st, "[x] " if ev.checked else "[ ] ") ||
				!ansi_style(st, ANSI_RESET) {
				return false
			}
		}
	}
	return true
}

// ansi_current_style picks active inline style for text events.
@(private, require_results)
ansi_current_style :: proc(st: ^Ansi_State) -> string {
	if st.heading {
		if st.heading_level <= 6 {
			return ansi_heading_style(st.heading_level)
		}
		return ANSI_BOLD
	}
	if st.in_code {
		return ANSI_DIM
	}
	return ""
}

@(private, require_results)
ansi_heading_style :: proc(level: u8) -> string {
	switch level {
	case 1: return "\x1b[1;4;35m"
	case 2: return "\x1b[1;36m"
	case 3: return "\x1b[1;33m"
	case 4: return "\x1b[1;32m"
	}
	return ANSI_BOLD
}

// ansi_start handles Start events.
@(private, require_results)
ansi_start :: proc(st: ^Ansi_State, ev: Event) -> bool {
	switch ev.tag {
	case .Document:
		return true
	case .Paragraph:
		return true
	case .Heading:
		st.heading = true
		st.heading_level = ev.level
		if !ansi_ensure_newline(st) {
			return false
		}
		return true
	case .Block_Quote:
		st.quote_depth += 1
		if !ansi_ensure_newline(st) {
			return false
		}
		for _ in 0 ..< st.quote_depth {
			if !ansi_out(st, "│ ") {
				return false
			}
		}
		return true
	case .Code_Block:
		st.in_code = true
		if !ansi_ensure_newline(st) {
			return false
		}
		if !ansi_indent_item(st) {
			return false
		}
		return ansi_out(st, "  ") && ansi_style(st, ANSI_DIM)
	case .List:
		if !ansi_ensure_newline(st) {
			return false
		}
		next: u32 = 1
		if ev.ordered {
			next = ev.start_num
		}
		if _, err := append(&st.lists, Ansi_List_Ctx{ordered = ev.ordered, next_num = next}); err != nil {
			return false
		}
		return true
	case .List_Item:
		if !ansi_ensure_newline(st) || !ansi_indent_item(st) {
			return false
		}
		if len(st.lists) > 0 {
			lc := &st.lists[len(st.lists) - 1]
			if lc.ordered {
				if !ansi_out(st, "\x1b[1m") || !ansi_uint(st, lc.next_num) ||
					!ansi_out(st, ".\x1b[0m ") {
					return false
				}
				lc.next_num += 1
			} else {
				if !ansi_style(st, ANSI_BOLD) || !ansi_out(st, "• ") ||
					!ansi_style(st, ANSI_RESET) {
					return false
				}
			}
		}
		return true
	case .Table:
		st.in_table = true
		table_clear(&st.table)
		if !ansi_ensure_newline(st) {
			return false
		}
		return true
	case .Table_Head:
		st.table.has_header = true
		return true
	case .Table_Row:
		return table_add_row(st)
	case .Table_Cell:
		return table_add_cell(st, ev.align)
	case .Emphasis, .Strong, .Strikethrough, .Link, .Image:
		return ansi_start_inline(st, ev)
	}
	return true
}

// ansi_start_inline renders inline style and link/image start events.
@(private, require_results)
ansi_start_inline :: proc(st: ^Ansi_State, ev: Event) -> bool {
	switch ev.tag {
	case .Emphasis:
		if st.in_table || st.in_image > 0 {
			return true
		}
		return ansi_style(st, ANSI_ITALIC)
	case .Strong:
		if st.in_table || st.in_image > 0 {
			return true
		}
		return ansi_style(st, ANSI_BOLD)
	case .Strikethrough:
		if st.in_table || st.in_image > 0 {
			return true
		}
		return ansi_style(st, ANSI_STRIKE)
	case .Link:
		if st.in_table || st.in_image > 0 {
			return true
		}
		if _, err := append(&st.links, ev.url); err != nil {
			return false
		}
		return ansi_style(st, ANSI_LINK)
	case .Image:
		if st.in_table {
			return true
		}
		if _, err := append(&st.images, ev.url); err != nil {
			return false
		}
		if !ansi_style(st, ANSI_DIM) || !ansi_out(st, "[image: ") {
			return false
		}
		st.in_image += 1
		return true
	case .Document, .Paragraph, .Heading, .Block_Quote, .Code_Block, .List,
		.List_Item, .Table, .Table_Head, .Table_Row, .Table_Cell:
		return true
	}
	return true
}

@(private, require_results)
ansi_uint :: proc(st: ^Ansi_State, v: u32) -> bool {
	tmp: [12]u8
	n := 0
	x := v
	if x == 0 {
		return ansi_byte(st, '0')
	}
	for x > 0 {
		tmp[n] = u8('0' + x % 10)
		x /= 10
		n += 1
	}
	for n > 0 {
		n -= 1
		if !ansi_byte(st, tmp[n]) {
			return false
		}
	}
	return true
}

// ansi_end handles End events.
@(private, require_results)
ansi_end :: proc(st: ^Ansi_State, ev: Event) -> bool {
	switch ev.tag {
	case .Document:
		return true
	case .Paragraph:
		if st.in_code {
			return true
		}
		st.pending_space = false
		if !ansi_ensure_newline(st) {
			return false
		}
		if len(st.lists) == 0 && st.quote_depth == 0 {
			return ansi_byte(st, '\n')
		}
		return true
	case .Heading:
		st.heading = false
		st.pending_space = false
		if !ansi_style(st, ANSI_RESET) {
			return false
		}
		if !ansi_ensure_newline(st) {
			return false
		}
		return ansi_byte(st, '\n')
	case .Block_Quote:
		st.pending_space = false
		if !ansi_ensure_newline(st) {
			return false
		}
		if st.quote_depth > 0 {
			st.quote_depth -= 1
		}
		if st.quote_depth == 0 && len(st.lists) == 0 {
			return ansi_byte(st, '\n')
		}
		return true
	case .Code_Block:
		st.in_code = false
		st.pending_space = false
		if !ansi_style(st, ANSI_RESET) {
			return false
		}
		if !ansi_ensure_newline(st) {
			return false
		}
		if len(st.lists) == 0 && st.quote_depth == 0 {
			return ansi_byte(st, '\n')
		}
		return true
	case .List:
		st.pending_space = false
		if len(st.lists) > 0 {
			pop(&st.lists)
		}
		if !ansi_ensure_newline(st) {
			return false
		}
		if len(st.lists) == 0 && st.quote_depth == 0 {
			return ansi_byte(st, '\n')
		}
		return true
	case .List_Item:
		if !ansi_ensure_newline(st) {
			return false
		}
		return true
	case .Table:
		st.in_table = false
		if !flush_ansi_table(st) {
			return false
		}
		table_clear(&st.table)
		return ansi_byte(st, '\n')
	case .Table_Head:
		st.table.header_rows = len(st.table.rows)
		return true
	case .Table_Row:
		return true
	case .Table_Cell:
		return true
	case .Emphasis, .Strong, .Strikethrough, .Link, .Image:
		return ansi_end_inline(st, ev)
	}
	return true
}

// ansi_end_inline closes inline styles, links and images.
@(private, require_results)
ansi_end_inline :: proc(st: ^Ansi_State, ev: Event) -> bool {
	switch ev.tag {
	case .Emphasis, .Strong, .Strikethrough:
		if st.in_table || st.in_image > 0 {
			return true
		}
		return ansi_style(st, ANSI_RESET)
	case .Link:
		if st.in_table || st.in_image > 0 {
			return true
		}
		if !ansi_style(st, ANSI_RESET) {
			return false
		}
		url := ""
		if len(st.links) > 0 {
			url = pop(&st.links)
		}
		if len(url) > 0 {
			if !ansi_style(st, ANSI_DIM) || !ansi_out(st, " (") || !ansi_out(st, url) ||
				!ansi_out(st, ")") || !ansi_style(st, ANSI_RESET) {
				return false
			}
		}
		return true
	case .Image:
		if st.in_image > 0 {
			st.in_image -= 1
		}
		url := ""
		if len(st.images) > 0 {
			url = pop(&st.images)
		}
		if !ansi_out(st, "]") || !ansi_style(st, ANSI_RESET) {
			return false
		}
		if len(url) > 0 {
			if !ansi_style(st, ANSI_DIM) || !ansi_out(st, " (") || !ansi_out(st, url) ||
				!ansi_out(st, ")") || !ansi_style(st, ANSI_RESET) {
				return false
			}
		}
		return true
	case .Document, .Paragraph, .Heading, .Block_Quote, .Code_Block, .List,
		.List_Item, .Table, .Table_Head, .Table_Row, .Table_Cell:
		return true
	}
	return true
}
