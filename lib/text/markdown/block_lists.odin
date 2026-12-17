// List marker parsing, item gathering, tightness and task-list markers.
package markdown

// parse_list_marker recognizes one unordered or ordered list marker.
@(private, require_results)
parse_list_marker :: proc(line: string) -> (List_Marker, bool) {
	cols, pos := indent_info(line)
	if cols > 3 || pos >= len(line) {
		return {}, false
	}
	p := pos
	ordered := false
	start_num: u32 = 1
	delim: u8 = 0
	if line[p] == '-' || line[p] == '+' || line[p] == '*' {
		delim = line[p]
		p += 1
	} else if line[p] >= '0' && line[p] <= '9' {
		ordered = true
		num: u32 = 0
		digits := 0
		for p < len(line) && line[p] >= '0' && line[p] <= '9' && digits < 9 {
			num = num * 10 + u32(line[p] - '0')
			p += 1
			digits += 1
		}
		if digits == 0 || p >= len(line) || (line[p] != '.' && line[p] != ')') {
			return {}, false
		}
		start_num = num
		delim = line[p]
		p += 1
	} else {
		return {}, false
	}
	if p < len(line) && line[p] != ' ' && line[p] != '\t' {
		return {}, false
	}
	ws_start := p
	for p < len(line) && (line[p] == ' ' || line[p] == '\t') {
		p += 1
	}
	if p == len(line) && ws_start == p && len(line) > 0 {
		// marker at end of line is an empty item.
	}
	content_cols := cols + (p - pos)
	return List_Marker{
		ordered = ordered,
		start_num = start_num,
		delim = delim,
		content_pos = p,
		indent = cols,
		content_indent = content_cols,
	}, true
}

// parse_list gathers items, determines tightness and emits list events.
@(private, require_results)
parse_list :: proc(ctx: ^Parse_Ctx, lines: []string, start: int, first: List_Marker, depth: int) -> (int, bool) {
	if depth + 1 > ctx.opts.max_nesting {
		return 0, ctx_fail(ctx, .Limit_Exceeded)
	}
	all_lines: [dynamic]string
	all_lines.allocator = ctx.allocator
	items: [dynamic]List_Item_Raw
	items.allocator = ctx.allocator
	defer delete(all_lines)
	defer delete(items)
	loose := false
	i := start
	for i < len(lines) {
		line := lines[i]
		if is_blank_line(line) {
			i += 1
			continue
		}
		lm, ok := parse_list_marker(line)
		if !ok || lm.ordered != first.ordered || lm.delim != first.delim || lm.indent > 3 {
			break
		}
		item_start := len(all_lines)
		content_indent := lm.content_indent
		first_content := line[lm.content_pos:]
		if _, err := append(&all_lines, first_content); err != nil {
			return 0, ctx_fail(ctx, .Out_Of_Memory)
		}
		i += 1
		item_loose := false
		ok = gather_list_item_lines(ctx, lines, &i, first, content_indent, &all_lines, &item_loose)
		if !ok {
			return 0, false
		}
		if item_loose {
			loose = true
		}
		item_end := len(all_lines)
		task := -1
		if ctx.opts.gfm_task_lists && item_end > item_start {
			checked, rest, has := parse_task_prefix(all_lines[item_start])
			if has {
				task = 1 if checked else 0
				all_lines[item_start] = rest
			}
		}
		if _, err := append(&items, List_Item_Raw{
			start = item_start,
			end = item_end,
			task = task,
		}); err != nil {
			return 0, ctx_fail(ctx, .Out_Of_Memory)
		}
	}
	start_num: u32 = 0
	if first.ordered {
		start_num = first.start_num
	}
	if !emit_event(ctx, Event{
		kind = .Start,
		tag = .List,
		ordered = first.ordered,
		start_num = start_num,
	}) {
		return 0, false
	}
	for item in items {
		if !emit_event(ctx, Event{kind = .Start, tag = .List_Item, checked = item.task == 1}) {
			return 0, false
		}
		if !parse_blocks(ctx, all_lines[item.start:item.end], depth + 1, !loose, item.task) {
			return 0, false
		}
		if !emit_event(ctx, Event{kind = .End, tag = .List_Item}) {
			return 0, false
		}
	}
	if !emit_event(ctx, Event{kind = .End, tag = .List, ordered = first.ordered}) {
		return 0, false
	}
	return i, true
}

// gather_list_item_lines collects continuation, lazy and blank lines for one item.
@(private, require_results)
gather_list_item_lines :: proc(
	ctx: ^Parse_Ctx,
	lines: []string,
	i: ^int,
	first: List_Marker,
	content_indent: int,
	all_lines: ^[dynamic]string,
	loose: ^bool,
) -> bool {
	for i^ < len(lines) {
		l := lines[i^]
		if is_blank_line(l) {
			k := i^
			for k < len(lines) && is_blank_line(lines[k]) {
				k += 1
			}
			if k >= len(lines) {
				i^ = k
				break
			}
			ind, _ := indent_info(lines[k])
			if ind >= content_indent {
				loose^ = true
				if _, err := append(all_lines, ""); err != nil {
					return ctx_fail(ctx, .Out_Of_Memory)
				}
				i^ = k
				continue
			}
			if m2, ok2 := parse_list_marker(lines[k]); ok2 &&
				m2.ordered == first.ordered && m2.delim == first.delim {
				loose^ = true
			}
			i^ = k
			break
		}
		ind, _ := indent_info(l)
		if ind >= content_indent {
			stripped := strip_columns(l, content_indent)
			if _, err := append(all_lines, stripped); err != nil {
				return ctx_fail(ctx, .Out_Of_Memory)
			}
			i^ += 1
			continue
		}
		if m2, ok2 := parse_list_marker(l); ok2 &&
			m2.ordered == first.ordered && m2.delim == first.delim {
			break
		}
		if is_paragraph_interrupt(l) || is_thematic_break(l) {
			break
		}
		lazy := trim_leading_space(l)
		if _, err := append(all_lines, lazy); err != nil {
			return ctx_fail(ctx, .Out_Of_Memory)
		}
		i^ += 1
	}
	return true
}

// parse_task_prefix recognizes GFM [ ] / [x] task markers.
@(private, require_results)
parse_task_prefix :: proc(line: string) -> (checked: bool, rest: string, ok: bool) {
	if len(line) < 3 || line[0] != '[' || line[2] != ']' {
		return false, line, false
	}
	c := line[1]
	if c != ' ' && c != 'x' && c != 'X' {
		return false, line, false
	}
	if len(line) > 3 && line[3] != ' ' && line[3] != '\t' {
		return false, line, false
	}
	p := 3
	if p < len(line) && (line[p] == ' ' || line[p] == '\t') {
		p += 1
	}
	return c != ' ', line[p:], true
}


List_Marker :: struct {
	ordered:        bool,
	start_num:      u32,
	delim:          u8,
	content_pos:    int,
	indent:         int,
	content_indent: int,
}

List_Item_Raw :: struct {
	start: int,
	end:   int,
	task:  int,
}

