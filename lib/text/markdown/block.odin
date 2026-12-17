// Line-oriented block parser. Emits a flat draft stream with inline placeholders
// that are expanded once all reference definitions have been collected.
package markdown


// indent_info counts leading columns (tab stops of four) and returns byte index.
@(private, require_results)
indent_info :: proc(s: string) -> (cols: int, pos: int) {
	i := 0
	for i < len(s) {
		if s[i] == ' ' {
			cols += 1
			i += 1
		} else if s[i] == '\t' {
			cols += 4 - (cols % 4)
			i += 1
		} else {
			break
		}
	}
	return cols, i
}

// strip_columns removes up to cols leading columns from s.
@(private, require_results)
strip_columns :: proc(s: string, cols: int) -> string {
	i := 0
	c := 0
	for i < len(s) && c < cols {
		if s[i] == ' ' {
			c += 1
			i += 1
		} else if s[i] == '\t' {
			w := 4 - (c % 4)
			if c + w > cols {
				break
			}
			c += w
			i += 1
		} else {
			break
		}
	}
	return s[i:]
}

// split_lines slices src into logical lines without CR/LF terminators.
@(private, require_results)
split_lines :: proc(ctx: ^Parse_Ctx, src: string) -> [dynamic]string {
	res: [dynamic]string
	res.allocator = ctx.allocator
	if len(src) == 0 {
		return res
	}
	b := transmute([]u8)src
	start := 0
	for start < len(b) {
		idx := find_newline(b, start)
		if idx >= len(b) {
			if _, err := append(&res, src[start:]); err != nil {
				ctx_fail(ctx, .Out_Of_Memory)
				return res
			}
			break
		}
		end := idx
		next := idx + 1
		if b[idx] == '\r' && idx + 1 < len(b) && b[idx + 1] == '\n' {
			next = idx + 2
		}
		if _, err := append(&res, src[start:end]); err != nil {
			ctx_fail(ctx, .Out_Of_Memory)
			return res
		}
		start = next
	}
	return res
}

// line_offset finds s inside ctx.src as a byte offset.
@(private, require_results)
line_offset :: proc(ctx: ^Parse_Ctx, s: string) -> (int, bool) {
	if len(ctx.src) == 0 || len(s) == 0 {
		return 0, false
	}
	base := uintptr(raw_data(ctx.src))
	p := uintptr(raw_data(s))
	if p < base || p + uintptr(len(s)) > base + uintptr(len(ctx.src)) {
		return 0, false
	}
	return int(p - base), true
}

// make_joined_text joins lines with LF, optionally stripping leading columns.
// Contiguous line ranges borrow src directly.
@(private, require_results)
make_joined_text :: proc(
	ctx: ^Parse_Ctx,
	lines: []string,
	start, end: int,
	strip_cols: int,
	add_trailing_nl: bool,
) -> (string, bool) {
	if start >= end {
		return "", true
	}
	if strip_cols == 0 {
		first_off, ok1 := line_offset(ctx, lines[start])
		last_off, okn := line_offset(ctx, lines[end - 1])
		contig := ok1 && okn
		cur := first_off
		if contig {
			for k in start ..< end {
				off, ok := line_offset(ctx, lines[k])
				if !ok || off != cur {
					contig = false
					break
				}
				cur = off + len(lines[k])
				if k + 1 < end {
					if cur >= len(ctx.src) || ctx.src[cur] != '\n' && ctx.src[cur] != '\r' {
						contig = false
						break
					}
					cur += 1
					if ctx.src[cur - 1] == '\r' {
						if cur >= len(ctx.src) || ctx.src[cur] != '\n' {
							contig = false
							break
						}
						cur += 1
					}
				}
			}
		}
		if contig {
			end_off := last_off + len(lines[end - 1])
			if add_trailing_nl {
				if end_off < len(ctx.src) && ctx.src[end_off] == '\r' &&
					end_off + 1 < len(ctx.src) && ctx.src[end_off + 1] == '\n' {
					end_off += 2
				} else if end_off < len(ctx.src) && ctx.src[end_off] == '\n' {
					end_off += 1
				} else {
					contig = false
				}
			}
			if contig {
				return ctx.src[first_off:end_off], true
			}
		}
	}
	buf: [dynamic]u8
	buf.allocator = ctx.allocator
	for k in start ..< end {
		line := lines[k]
		if strip_cols > 0 && !is_blank_line(line) {
			line = strip_columns(line, strip_cols)
		} else if strip_cols > 0 {
			line = ""
		}
		if _, err := append(&buf, ..transmute([]u8)line); err != nil {
			delete(buf)
			ctx_fail(ctx, .Out_Of_Memory)
			return "", false
		}
		if add_trailing_nl || k + 1 < end {
			if _, err := append(&buf, '\n'); err != nil {
				delete(buf)
				ctx_fail(ctx, .Out_Of_Memory)
			return "", false
			}
		}
	}
	return own_buffer(ctx, &buf)
}

// take_task_before_block emits a pending task marker before a non-paragraph block.
@(private, require_results)
take_task_before_block :: proc(ctx: ^Parse_Ctx, task: ^int) -> bool {
	if task^ < 0 {
		return true
	}
	if !emit_task(ctx, task^) {
		return false
	}
	task^ = -1
	return true
}

// emit_atx_block writes one ATX heading and its inline placeholder.
@(private, require_results)
emit_atx_block :: proc(ctx: ^Parse_Ctx, atx: Atx_Heading) -> bool {
	if !emit_event(ctx, Event{kind = .Start, tag = .Heading, level = atx.level}) {
		return false
	}
	if !make_single_piece(ctx, atx.content) {
		return false
	}
	piece_start := len(ctx.pieces) - 1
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
	return emit_event(ctx, Event{kind = .End, tag = .Heading, level = atx.level})
}

// parse_simple_block handles indented code, fences, ATX headings and quotes.
@(private, require_results)
parse_simple_block :: proc(
	ctx: ^Parse_Ctx,
	lines: []string,
	i: int,
	depth: int,
	task: ^int,
) -> (next: int, handled: bool, ok: bool) {
	line := lines[i]
	cols, pos := indent_info(line)
	if cols >= 4 {
		if !take_task_before_block(ctx, task) {
			return 0, true, false
		}
		n, pok := parse_indented_code(ctx, lines, i)
		return n, true, pok
	}
	if pos < len(line) {
		switch line[pos] {
		case '`', '~':
			if fo, fok := parse_fence_open(line); fok {
				if !take_task_before_block(ctx, task) {
					return 0, true, false
				}
				n, pok := parse_fenced_code(ctx, lines, i, fo)
				return n, true, pok
			}
		case '#':
			if atx, aok := parse_atx_heading(line); aok {
				if !emit_atx_block(ctx, atx) {
					return 0, true, false
				}
				return i + 1, true, true
			}
		case '>':
			if _, qok := strip_blockquote(line); qok {
				if !take_task_before_block(ctx, task) {
					return 0, true, false
				}
				n, pok := parse_blockquote(ctx, lines, i, depth)
				return n, true, pok
			}
		}
	}
	return i, false, true
}

// parse_medium_block handles thematic breaks, lists and HTML blocks.
@(private, require_results)
parse_medium_block :: proc(
	ctx: ^Parse_Ctx,
	lines: []string,
	i: int,
	depth: int,
	task: ^int,
) -> (next: int, handled: bool, ok: bool) {
	line := lines[i]
	cols, pos := indent_info(line)
	if cols >= 4 || pos >= len(line) {
		return i, false, true
	}
	c := line[pos]
	if c == '*' || c == '-' || c == '_' {
		if is_thematic_break(line) {
			if !take_task_before_block(ctx, task) {
				return 0, true, false
			}
			return i + 1, true, emit_event(ctx, Event{kind = .Rule, tag = .Document})
		}
	}
	if c == '-' || c == '+' || c == '*' || c >= '0' && c <= '9' {
		if lm, lok := parse_list_marker(line); lok {
			if !take_task_before_block(ctx, task) {
				return 0, true, false
			}
			n, pok := parse_list(ctx, lines, i, lm, depth)
			return n, true, pok
		}
	}
	if c == '<' {
		if hk := html_block_kind(line); hk != .None {
			if !take_task_before_block(ctx, task) {
				return 0, true, false
			}
			n, pok := parse_html_block(ctx, lines, i, hk)
			return n, true, pok
		}
	}
	return i, false, true
}

// parse_leaf_block handles tables, reference definitions and paragraphs.
@(private, require_results)
parse_leaf_block :: proc(
	ctx: ^Parse_Ctx,
	lines: []string,
	i: int,
	suppress_para: bool,
	task: ^int,
) -> (next: int, ok: bool) {
	if ctx.opts.gfm_tables && i + 1 < len(lines) {
		next_line := lines[i + 1]
		if next_line != "" {
			_, npos := indent_info(next_line)
			if npos < len(next_line) {
				nc := next_line[npos]
				if nc == '-' || nc == ':' || nc == '|' {
					if aligns, tok := table_header_ok(ctx, lines[i], next_line); tok {
						if !take_task_before_block(ctx, task) {
							return 0, false
						}
						return parse_table(ctx, lines, i, aligns)
					}
				}
			}
		}
	}
	_, rpos := indent_info(lines[i])
	if rpos < len(lines[i]) && lines[i][rpos] == '[' {
		if consumed, rok := parse_ref_definition(ctx, lines, i); rok {
			return i + consumed, true
		}
	}
	return parse_paragraph(ctx, lines, i, suppress_para, task)
}

// parse_blocks parses lines recursively into draft events.
@(private, require_results)
parse_blocks :: proc(
	ctx: ^Parse_Ctx,
	lines: []string,
	depth: int,
	suppress_para: bool,
	task_checked: int,
) -> bool {
	if depth > ctx.opts.max_nesting {
		return ctx_fail(ctx, .Limit_Exceeded)
	}
	task := task_checked
	i := 0
	for i < len(lines) {
		if is_blank_line(lines[i]) {
			i += 1
			continue
		}
		if next, handled, ok := parse_simple_block(ctx, lines, i, depth, &task); handled {
			if !ok {
				return false
			}
			i = next
			continue
		}
		if next, handled, ok := parse_medium_block(ctx, lines, i, depth, &task); handled {
			if !ok {
				return false
			}
			i = next
			continue
		}
		next, ok := parse_leaf_block(ctx, lines, i, suppress_para, &task)
		if !ok {
			return false
		}
		i = next
	}
	if task >= 0 {
		return emit_task(ctx, task)
	}
	return true
}

// make_single_piece pushes one piece for a pending inline block.
@(private, require_results)
make_single_piece :: proc(ctx: ^Parse_Ctx, s: string) -> bool {
	if _, err := append(&ctx.pieces, s); err != nil {
		return ctx_fail(ctx, .Out_Of_Memory)
	}
	return true
}

// emit_task appends one task marker event.
@(private, require_results)
emit_task :: proc(ctx: ^Parse_Ctx, checked: int) -> bool {
	return emit_event(ctx, Event{kind = .Task_Marker, tag = .List_Item, checked = checked != 0})
}

// emit_content_placeholder pushes pieces from lines[start:end] and a placeholder.
@(private, require_results)
emit_content_placeholder :: proc(ctx: ^Parse_Ctx, lines: []string, start, end: int) -> bool {
	return append_pending(ctx, lines, start, end, true)
}

// parse_paragraph gathers paragraph lines and handles setext headings.
@(private, require_results)
parse_paragraph :: proc(
	ctx: ^Parse_Ctx,
	lines: []string,
	start: int,
	suppress_para: bool,
	task_checked: ^int,
) -> (int, bool) {
	j := start + 1
	setext: u8 = 0
	for j < len(lines) {
		line := lines[j]
		if is_blank_line(line) {
			break
		}
		if lvl, ok := parse_setext_underline(line); ok {
			setext = lvl
		}
		if setext != 0 {
			break
		}
		if is_paragraph_interrupt(line) {
			break
		}
		j += 1
	}
	content_end := j
	consume := j
	if setext != 0 {
		consume = j + 1
	}
	if setext != 0 {
		if !emit_event(ctx, Event{kind = .Start, tag = .Heading, level = setext}) {
			return 0, false
		}
		if task_checked^ >= 0 {
			if !emit_task(ctx, task_checked^) {
				return 0, false
			}
			task_checked^ = -1
		}
		if !emit_content_placeholder(ctx, lines, start, content_end) {
			return 0, false
		}
		if !emit_event(ctx, Event{kind = .End, tag = .Heading, level = setext}) {
			return 0, false
		}
		return consume, true
	}
	if !suppress_para {
		if !emit_event(ctx, Event{kind = .Start, tag = .Paragraph}) {
			return 0, false
		}
	}
	if task_checked^ >= 0 {
		if !emit_task(ctx, task_checked^) {
			return 0, false
		}
		task_checked^ = -1
	}
	if !emit_content_placeholder(ctx, lines, start, content_end) {
		return 0, false
	}
	if !suppress_para {
		if !emit_event(ctx, Event{kind = .End, tag = .Paragraph}) {
			return 0, false
		}
	}
	return consume, true
}

// indent_info wrappers and block classification helpers.
@(private, require_results)
parse_fence_open :: proc(line: string) -> (Fence_Open, bool) {
	cols, pos := indent_info(line)
	if cols > 3 || pos >= len(line) {
		return {}, false
	}
	c := line[pos]
	if c != '`' && c != '~' {
		return {}, false
	}
	k := pos
	for k < len(line) && line[k] == c {
		k += 1
	}
	n := k - pos
	if n < 3 {
		return {}, false
	}
	info := trim_leading_space(line[k:])
	info = trim_trailing_space(info)
	if c == '`' {
		for q in 0 ..< len(info) {
			if info[q] == '`' {
				return {}, false
			}
		}
	}
	return Fence_Open{char = c, len = n, indent_cols = cols, info = info}, true
}

// parse_fenced_code consumes a fenced code block starting at start.
@(private, require_results)
parse_fenced_code :: proc(ctx: ^Parse_Ctx, lines: []string, start: int, fo: Fence_Open) -> (int, bool) {
	j := start + 1
	for j < len(lines) {
		if fence_closes(lines[j], fo) {
			j += 1
			break
		}
		j += 1
	}
	content_end := j
	if content_end > start + 1 && fence_closes(lines[content_end - 1], fo) {
		content_end -= 1
	}
	content, ok := make_joined_text(ctx, lines, start + 1, content_end, fo.indent_cols, true)
	if !ok {
		return 0, false
	}
	if !emit_event(ctx, Event{kind = .Start, tag = .Code_Block, text = fo.info}) {
		return 0, false
	}
	if len(content) > 0 {
		if !emit_event(ctx, Event{kind = .Text, tag = .Code_Block, text = content}) {
			return 0, false
		}
	}
	if !emit_event(ctx, Event{kind = .End, tag = .Code_Block}) {
		return 0, false
	}
	return j, true
}

@(private, require_results)
fence_closes :: proc(line: string, fo: Fence_Open) -> bool {
	cols, pos := indent_info(line)
	if cols > 3 || pos >= len(line) || line[pos] != fo.char {
		return false
	}
	k := pos
	for k < len(line) && line[k] == fo.char {
		k += 1
	}
	if k - pos < fo.len {
		return false
	}
	for q in k ..< len(line) {
		if line[q] != ' ' && line[q] != '\t' {
			return false
		}
	}
	return true
}

// parse_indented_code consumes an indented code block.
@(private, require_results)
parse_indented_code :: proc(ctx: ^Parse_Ctx, lines: []string, start: int) -> (int, bool) {
	j := start
	end := start
	for j < len(lines) {
		if is_blank_line(lines[j]) {
			j += 1
			continue
		}
		cols, _ := indent_info(lines[j])
		if cols < 4 {
			break
		}
		j += 1
		end = j
	}
	if end <= start {
		return j, true
	}
	content, ok := make_joined_text(ctx, lines, start, end, 4, true)
	if !ok {
		return 0, false
	}
	if !emit_event(ctx, Event{kind = .Start, tag = .Code_Block}) {
		return 0, false
	}
	if len(content) > 0 {
		if !emit_event(ctx, Event{kind = .Text, tag = .Code_Block, text = content}) {
			return 0, false
		}
	}
	if !emit_event(ctx, Event{kind = .End, tag = .Code_Block}) {
		return 0, false
	}
	return j, true
}

// parse_atx_heading parses a # heading line.
@(private, require_results)
parse_atx_heading :: proc(line: string) -> (Atx_Heading, bool) {
	cols, pos := indent_info(line)
	if cols > 3 || pos >= len(line) || line[pos] != '#' {
		return {}, false
	}
	k := pos
	for k < len(line) && line[k] == '#' {
		k += 1
	}
	n := k - pos
	if n < 1 || n > 6 {
		return {}, false
	}
	if k < len(line) && line[k] != ' ' && line[k] != '\t' {
		return {}, false
	}
	content := trim_leading_space(line[k:])
	content = trim_trailing_space(content)
	end := len(content)
	q := end
	for q > 0 && content[q - 1] == '#' {
		q -= 1
	}
	if q < end {
		if q == 0 {
			content = ""
		} else if content[q - 1] == ' ' || content[q - 1] == '\t' {
			content = trim_trailing_space(content[:q])
		}
	}
	return Atx_Heading{level = u8(n), content = content}, true
}

// is_thematic_break reports whether line is ---, *** or ___ style.
@(private, require_results)
is_thematic_break :: proc(line: string) -> bool {
	cols, pos := indent_info(line)
	if cols > 3 || pos >= len(line) {
		return false
	}
	c := line[pos]
	if c != '*' && c != '-' && c != '_' {
		return false
	}
	count := 0
	for k in pos ..< len(line) {
		ch := line[k]
		if ch == c {
			count += 1
		} else if ch != ' ' && ch != '\t' {
			return false
		}
	}
	return count >= 3
}

// parse_setext_underline matches ==== or ---- setext underlines.
@(private, require_results)
parse_setext_underline :: proc(line: string) -> (u8, bool) {
	cols, pos := indent_info(line)
	if cols > 3 || pos >= len(line) {
		return 0, false
	}
	c := line[pos]
	if c != '=' && c != '-' {
		return 0, false
	}
	k := pos
	for k < len(line) && line[k] == c {
		k += 1
	}
	for k < len(line) {
		if line[k] != ' ' && line[k] != '\t' {
			return 0, false
		}
		k += 1
	}
	if c == '=' {
		return 1, true
	}
	return 2, true
}

// strip_blockquote removes one > marker and an optional following space.
@(private, require_results)
strip_blockquote :: proc(line: string) -> (string, bool) {
	cols, pos := indent_info(line)
	if cols > 3 || pos >= len(line) || line[pos] != '>' {
		return "", false
	}
	p := pos + 1
	if p < len(line) && (line[p] == ' ' || line[p] == '\t') {
		p += 1
	}
	return line[p:], true
}

// parse_blockquote gathers quote lines and recursively parses them.
@(private, require_results)
parse_blockquote :: proc(ctx: ^Parse_Ctx, lines: []string, start, depth: int) -> (int, bool) {
	if depth + 1 > ctx.opts.max_nesting {
		return 0, ctx_fail(ctx, .Limit_Exceeded)
	}
	child: [dynamic]string
	child.allocator = ctx.allocator
	defer delete(child)
	j := start
	for j < len(lines) {
		if rest, ok := strip_blockquote(lines[j]); ok {
			if _, err := append(&child, rest); err != nil {
				return 0, ctx_fail(ctx, .Out_Of_Memory)
			}
			j += 1
			continue
		}
		if len(child) > 0 && !is_blank_line(child[len(child) - 1]) &&
			!is_blank_line(lines[j]) && !is_paragraph_interrupt(lines[j]) {
			if _, err := append(&child, trim_leading_space(lines[j])); err != nil {
				return 0, ctx_fail(ctx, .Out_Of_Memory)
			}
			j += 1
			continue
		}
		break
	}
	if !emit_event(ctx, Event{kind = .Start, tag = .Block_Quote}) {
		return 0, false
	}
	if !parse_blocks(ctx, child[:], depth + 1, false, -1) {
		return 0, false
	}
	if !emit_event(ctx, Event{kind = .End, tag = .Block_Quote}) {
		return 0, false
	}
	return j, true
}

// is_paragraph_interrupt reports blocks that may end a paragraph.
@(private, require_results)
is_paragraph_interrupt :: proc(line: string) -> bool {
	if _, ok := parse_atx_heading(line); ok {
		return true
	}
	if _, ok := parse_fence_open(line); ok {
		return true
	}
	if _, ok := strip_blockquote(line); ok {
		return true
	}
	if is_thematic_break(line) {
		return true
	}
	if lm, ok := parse_list_marker(line); ok {
		if !lm.ordered || lm.start_num == 1 {
			return true
		}
	}
	if html_block_kind(line) != .None {
		return true
	}
	return false
}

// Internal block helper types.
Fence_Open :: struct {
	char:        u8,
	len:         int,
	indent_cols: int,
	info:        string,
}

Atx_Heading :: struct {
	level:   u8,
	content: string,
}

