// Core TOML 1.1 document parser: UTF-8 validation, BOM handling, table and
// AOT headers, dotted keys, inline tables (TOML 1.1 multiline/trailing-comma),
// arrays, and 1-based line/column diagnostics.
package toml

import "core:simd"

@(private)
Parser_State :: struct {
	doc:       ^Document,
	src:       string,
	pos:       int,
	err_pos:   int,
	err_msg:   string,
	depth:     u32,
	max_depth: u32,
}

@(private)
ps_fail :: proc(ps: ^Parser_State, status: Status, pos: int, msg: string) -> Status {
	if len(ps.err_msg) == 0 {
		ps.err_pos = pos
		ps.err_msg = msg
	}
	return status
}

@(private)
ps_skip_ws :: proc(ps: ^Parser_State) {
	for ps.pos < len(ps.src) && is_ws(ps.src[ps.pos]) {
		ps.pos += 1
	}
}

@(private, require_results)
validate_utf8 :: proc(src: string) -> (bad_pos: int, ok: bool) {
	n := len(src)
	raw := transmute([]u8)src
	i := 0
	for i < n {
		when simd.HAS_HARDWARE_SIMD {
			hi := simd.u8x16(0x80)
			for i + 16 <= n {
				v := simd.from_slice(simd.u8x16, raw[i : i + 16])
				if transmute(u16)simd.extract_msbs(simd.lanes_lt(v, hi)) != 0xFFFF {
					break
				}
				i += 16
			}
		}
		for i < n && raw[i] < 0x80 {
			i += 1
		}
		if i >= n {
			break
		}
		b0 := raw[i]
		if b0 >= 0xC2 && b0 <= 0xDF {
			if i + 1 >= n || (raw[i + 1] & 0xC0) != 0x80 {
				return i, false
			}
			i += 2
		} else if b0 >= 0xE0 && b0 <= 0xEF {
			if i + 2 >= n || (raw[i + 1] & 0xC0) != 0x80 || (raw[i + 2] & 0xC0) != 0x80 {
				return i, false
			}
			b1 := raw[i + 1]
			if (b0 == 0xE0 && b1 < 0xA0) || (b0 == 0xED && b1 > 0x9F) {
				return i, false
			}
			i += 3
		} else if b0 >= 0xF0 && b0 <= 0xF4 {
			if i + 3 >= n || (raw[i + 1] & 0xC0) != 0x80 || (raw[i + 2] & 0xC0) != 0x80 || (raw[i + 3] & 0xC0) != 0x80 {
				return i, false
			}
			b1 := raw[i + 1]
			if (b0 == 0xF0 && b1 < 0x90) || (b0 == 0xF4 && b1 > 0x8F) {
				return i, false
			}
			i += 4
		} else {
			return i, false
		}
	}
	return 0, true
}

@(private, require_results)
skip_comment :: proc(ps: ^Parser_State) -> Status {
	ps.pos += 1 // skip '#'
	raw := transmute([]u8)ps.src
	for ps.pos < len(ps.src) {
		stop := simd_str_stop(raw[ps.pos:], '\n', 0)
		ps.pos += stop
		if ps.pos >= len(ps.src) {
			return .Ok
		}
		c := ps.src[ps.pos]
		if c == '\n' {
			return .Ok
		}
		if c == '\r' && ps.pos + 1 < len(ps.src) && ps.src[ps.pos + 1] == '\n' {
			return .Ok
		}
		return ps_fail(ps, .Err_Syntax, ps.pos, "invalid control character in comment")
	}
	return .Ok
}

@(private, require_results)
finish_line :: proc(ps: ^Parser_State) -> Status {
	ps_skip_ws(ps)
	if ps.pos >= len(ps.src) {
		return .Ok
	}
	c := ps.src[ps.pos]
	if c == '#' {
		st := skip_comment(ps)
		if st != .Ok {
			return st
		}
		if ps.pos >= len(ps.src) {
			return .Ok
		}
		c = ps.src[ps.pos]
	}
	if c == '\n' {
		ps.pos += 1
		return .Ok
	}
	if c == '\r' && ps.pos + 1 < len(ps.src) && ps.src[ps.pos + 1] == '\n' {
		ps.pos += 2
		return .Ok
	}
	return ps_fail(ps, .Err_Syntax, ps.pos, "expected newline or comment")
}

@(private, require_results)
skip_ws_nl_comments :: proc(ps: ^Parser_State) -> Status {
	for ps.pos < len(ps.src) {
		c := ps.src[ps.pos]
		if c == ' ' || c == '\t' || c == '\n' {
			ps.pos += 1
		} else if c == '\r' && ps.pos + 1 < len(ps.src) && ps.src[ps.pos + 1] == '\n' {
			ps.pos += 2
		} else if c == '#' {
			st := skip_comment(ps)
			if st != .Ok {
				return st
			}
		} else {
			break
		}
	}
	return .Ok
}

@(private, require_results)
insert_dotted :: proc(ps: ^Parser_State, start_tbl: ^Node, keys: []string, val: ^Node) -> Status {
	cur := start_tbl
	last_idx := len(keys) - 1
	for i in 0 ..< last_idx {
		k := keys[i]
		h := key_hash(k)
		e, slot := dom_table_probe_slot(cur, h, k)
		if e == nil {
			sub, aok := dom_new_table(ps.doc, {.Dotted})
			if !aok {
				return ps_fail(ps, .Err_Alloc, ps.pos, "out of memory")
			}
			sub.src_off = u32(ps.pos)
			st := dom_table_insert_slot(ps.doc, cur, k, h, sub, slot)
			if st != .Ok {
				return ps_fail(ps, st, ps.pos, "out of memory")
			}
			cur = sub
		} else {
			if e.value.kind != .Table {
				return ps_fail(ps, .Err_Semantic, ps.pos, "cannot extend non-table with dotted key")
			}
			if .Inline in e.value.flags || .Explicit in e.value.flags || .Implicit in e.value.flags {
				return ps_fail(ps, .Err_Semantic, ps.pos, "cannot extend closed table with dotted key")
			}
			cur = e.value
		}
	}
	lk := keys[last_idx]
	lh := key_hash(lk)
	existing, slot := dom_table_probe_slot(cur, lh, lk)
	if existing != nil {
		return ps_fail(ps, .Err_Semantic, ps.pos, "duplicate key")
	}
	st := dom_table_insert_slot(ps.doc, cur, lk, lh, val, slot)
	if st != .Ok {
		return ps_fail(ps, st, ps.pos, "out of memory")
	}
	return .Ok
}

@(private, require_results)
resolve_header :: proc(ps: ^Parser_State, root: ^Node, keys: []string, is_aot: bool) -> (^Node, Status) {
	cur := root
	last_idx := len(keys) - 1
	for i in 0 ..< last_idx {
		k := keys[i]
		h := key_hash(k)
		e, slot := dom_table_probe_slot(cur, h, k)
		if e == nil {
			sub, aok := dom_new_table(ps.doc, {.Implicit})
			if !aok {
				return nil, ps_fail(ps, .Err_Alloc, ps.pos, "out of memory")
			}
			sub.src_off = u32(ps.pos)
			st := dom_table_insert_slot(ps.doc, cur, k, h, sub, slot)
			if st != .Ok {
				return nil, ps_fail(ps, st, ps.pos, "out of memory")
			}
			cur = sub
		} else if e.value.kind == .Table {
			if .Inline in e.value.flags {
				return nil, ps_fail(ps, .Err_Semantic, ps.pos, "cannot extend inline table")
			}
			cur = e.value
		} else if e.value.kind == .Array {
			if !(.Aot in e.value.flags) || e.value.array_len == 0 {
				return nil, ps_fail(ps, .Err_Semantic, ps.pos, "cannot index non-AOT array")
			}
			cur = e.value.items[e.value.array_len - 1]
		} else {
			return nil, ps_fail(ps, .Err_Semantic, ps.pos, "cannot use scalar as table")
		}
	}

	lk := keys[last_idx]
	lh := key_hash(lk)
	e, slot := dom_table_probe_slot(cur, lh, lk)
	if !is_aot {
		if e == nil {
			tbl, aok := dom_new_table(ps.doc, {.Explicit})
			if !aok {
				return nil, ps_fail(ps, .Err_Alloc, ps.pos, "out of memory")
			}
			tbl.src_off = u32(ps.pos)
			st := dom_table_insert_slot(ps.doc, cur, lk, lh, tbl, slot)
			if st != .Ok {
				return nil, ps_fail(ps, st, ps.pos, "out of memory")
			}
			return tbl, .Ok
		}
		if e.value.kind != .Table || .Inline in e.value.flags || .Explicit in e.value.flags || .Dotted in e.value.flags {
			return nil, ps_fail(ps, .Err_Semantic, ps.pos, "table redefinition")
		}
		e.value.flags += {.Explicit}
		return e.value, .Ok
	}

	arr: ^Node
	if e == nil {
		na, aok := dom_new_array(ps.doc, {.Aot})
		if !aok {
			return nil, ps_fail(ps, .Err_Alloc, ps.pos, "out of memory")
		}
		na.src_off = u32(ps.pos)
		st := dom_table_insert_slot(ps.doc, cur, lk, lh, na, slot)
		if st != .Ok {
			return nil, ps_fail(ps, st, ps.pos, "out of memory")
		}
		arr = na
	} else {
		if e.value.kind != .Array || !(.Aot in e.value.flags) {
			return nil, ps_fail(ps, .Err_Semantic, ps.pos, "cannot append array table to non-AOT value")
		}
		arr = e.value
	}
	elem, eok := dom_new_table(ps.doc, {.Explicit})
	if !eok {
		return nil, ps_fail(ps, .Err_Alloc, ps.pos, "out of memory")
	}
	elem.src_off = u32(ps.pos)
	pst := dom_array_push(ps.doc, arr, elem)
	if pst != .Ok {
		return nil, ps_fail(ps, pst, ps.pos, "out of memory")
	}
	return elem, .Ok
}

@(private, require_results)
parse_array :: proc(ps: ^Parser_State) -> (^Node, Status) {
	if ps.depth >= ps.max_depth {
		return nil, ps_fail(ps, .Err_Depth, ps.pos, "array exceeds max depth")
	}
	ps.depth += 1
	defer { ps.depth -= 1 }

	start := ps.pos
	ps.pos += 1 // '['
	arr, aok := dom_new_array(ps.doc)
	if !aok {
		return nil, ps_fail(ps, .Err_Alloc, ps.pos, "out of memory")
	}
	arr.src_off = u32(start)
	if st := skip_ws_nl_comments(ps); st != .Ok {
		return nil, st
	}
	if ps.pos < len(ps.src) && ps.src[ps.pos] == ']' {
		ps.pos += 1
		return arr, .Ok
	}
	for {
		val, vst := parse_value(ps)
		if vst != .Ok {
			return nil, vst
		}
		if pst := dom_array_push(ps.doc, arr, val); pst != .Ok {
			return nil, ps_fail(ps, pst, ps.pos, "out of memory")
		}
		if st := skip_ws_nl_comments(ps); st != .Ok {
			return nil, st
		}
		if ps.pos >= len(ps.src) {
			return nil, ps_fail(ps, .Err_Syntax, ps.pos, "unterminated array")
		}
		c := ps.src[ps.pos]
		if c == ']' {
			ps.pos += 1
			return arr, .Ok
		}
		if c != ',' {
			return nil, ps_fail(ps, .Err_Syntax, ps.pos, "expected ',' or ']' in array")
		}
		ps.pos += 1
		if st := skip_ws_nl_comments(ps); st != .Ok {
			return nil, st
		}
		if ps.pos < len(ps.src) && ps.src[ps.pos] == ']' {
			ps.pos += 1
			return arr, .Ok
		}
	}
}

@(private, require_results)
parse_inline_table :: proc(ps: ^Parser_State) -> (^Node, Status) {
	if ps.depth >= ps.max_depth {
		return nil, ps_fail(ps, .Err_Depth, ps.pos, "inline table exceeds max depth")
	}
	ps.depth += 1
	defer { ps.depth -= 1 }

	start := ps.pos
	ps.pos += 1 // '{'
	tbl, tok := dom_new_table(ps.doc, {.Inline})
	if !tok {
		return nil, ps_fail(ps, .Err_Alloc, ps.pos, "out of memory")
	}
	tbl.src_off = u32(start)
	if st := skip_ws_nl_comments(ps); st != .Ok {
		return nil, st
	}
	if ps.pos < len(ps.src) && ps.src[ps.pos] == '}' {
		ps.pos += 1
		return tbl, .Ok
	}
	stack_buf: [8]string
	for {
		overflow: [dynamic]string
		keys, kst := parse_key_path(ps, stack_buf[:], &overflow)
		if kst != .Ok {
			delete(overflow)
			return nil, kst
		}
		ps_skip_ws(ps)
		if ps.pos >= len(ps.src) || ps.src[ps.pos] != '=' {
			delete(overflow)
			return nil, ps_fail(ps, .Err_Syntax, ps.pos, "expected '=' in inline table")
		}
		ps.pos += 1
		ps_skip_ws(ps)
		val, vst := parse_value(ps)
		if vst != .Ok {
			delete(overflow)
			return nil, vst
		}
		ist := insert_dotted(ps, tbl, keys, val)
		delete(overflow)
		if ist != .Ok {
			return nil, ist
		}
		if st := skip_ws_nl_comments(ps); st != .Ok {
			return nil, st
		}
		if ps.pos >= len(ps.src) {
			return nil, ps_fail(ps, .Err_Syntax, ps.pos, "unterminated inline table")
		}
		c := ps.src[ps.pos]
		if c == '}' {
			ps.pos += 1
			return tbl, .Ok
		}
		if c != ',' {
			return nil, ps_fail(ps, .Err_Syntax, ps.pos, "expected ',' or '}' in inline table")
		}
		ps.pos += 1
		if st := skip_ws_nl_comments(ps); st != .Ok {
			return nil, st
		}
		if ps.pos < len(ps.src) && ps.src[ps.pos] == '}' {
			ps.pos += 1
			return tbl, .Ok
		}
	}
}

@(private, require_results)
parse_value :: proc(ps: ^Parser_State) -> (^Node, Status) {
	if ps.pos >= len(ps.src) {
		return nil, ps_fail(ps, .Err_Syntax, ps.pos, "expected value")
	}
	start := ps.pos
	c := ps.src[start]
	switch c {
	case '"', '\'':
		s, st := parse_string(ps, true)
		if st != .Ok {
			return nil, st
		}
		n, aok := dom_new_node(ps.doc, .String)
		if !aok {
			return nil, ps_fail(ps, .Err_Alloc, ps.pos, "out of memory")
		}
		n.src_off = u32(start)
		n.str = s
		return n, .Ok
	case '[':
		return parse_array(ps)
	case '{':
		return parse_inline_table(ps)
	case 't':
		if ps.pos + 4 <= len(ps.src) && ps.src[ps.pos : ps.pos + 4] == "true" {
			if ps.pos + 4 == len(ps.src) || is_num_delim(ps.src[ps.pos + 4]) {
				n, aok := dom_new_node(ps.doc, .Boolean)
				if !aok {
					return nil, ps_fail(ps, .Err_Alloc, ps.pos, "out of memory")
				}
				n.src_off = u32(start)
				n.b = true
				ps.pos += 4
				return n, .Ok
			}
		}
		return nil, ps_fail(ps, .Err_Syntax, ps.pos, "invalid token")
	case 'f':
		if ps.pos + 5 <= len(ps.src) && ps.src[ps.pos : ps.pos + 5] == "false" {
			if ps.pos + 5 == len(ps.src) || is_num_delim(ps.src[ps.pos + 5]) {
				n, aok := dom_new_node(ps.doc, .Boolean)
				if !aok {
					return nil, ps_fail(ps, .Err_Alloc, ps.pos, "out of memory")
				}
				n.src_off = u32(start)
				n.b = false
				ps.pos += 5
				return n, .Ok
			}
		}
		return nil, ps_fail(ps, .Err_Syntax, ps.pos, "invalid token")
	}
	if datetime_lookahead(ps.src, ps.pos) {
		dt, k, st := parse_datetime_at(ps)
		if st != .Ok {
			return nil, st
		}
		n, aok := dom_new_node(ps.doc, k)
		if !aok {
			return nil, ps_fail(ps, .Err_Alloc, ps.pos, "out of memory")
		}
		n.src_off = u32(start)
		n.dt = dt
		return n, .Ok
	}
	if is_dec(c) || c == '+' || c == '-' || c == 'i' || c == 'n' {
		return parse_number(ps)
	}
	return nil, ps_fail(ps, .Err_Syntax, ps.pos, "unexpected character in value")
}

@(private, require_results)
parse_header_line :: proc(ps: ^Parser_State, root: ^Node) -> (^Node, Status) {
	ps.pos += 1 // skip first '['
	is_aot := false
	if ps.pos < len(ps.src) && ps.src[ps.pos] == '[' {
		is_aot = true
		ps.pos += 1
	}
	ps_skip_ws(ps)
	stack_buf: [8]string
	overflow: [dynamic]string
	defer delete(overflow)
	keys, kst := parse_key_path(ps, stack_buf[:], &overflow)
	if kst != .Ok {
		return nil, kst
	}
	ps_skip_ws(ps)
	if ps.pos >= len(ps.src) || ps.src[ps.pos] != ']' {
		return nil, ps_fail(ps, .Err_Syntax, ps.pos, "expected ']' closing header")
	}
	ps.pos += 1
	if is_aot {
		if ps.pos >= len(ps.src) || ps.src[ps.pos] != ']' {
			return nil, ps_fail(ps, .Err_Syntax, ps.pos, "expected ']]' closing array table header")
		}
		ps.pos += 1
	}
	if st := finish_line(ps); st != .Ok {
		return nil, st
	}
	return resolve_header(ps, root, keys, is_aot)
}

@(private, require_results)
parse_keyval_line :: proc(ps: ^Parser_State, cur_table: ^Node) -> Status {
	stack_buf: [8]string
	overflow: [dynamic]string
	defer delete(overflow)
	keys, kst := parse_key_path(ps, stack_buf[:], &overflow)
	if kst != .Ok {
		return kst
	}
	ps_skip_ws(ps)
	if ps.pos >= len(ps.src) || ps.src[ps.pos] != '=' {
		return ps_fail(ps, .Err_Syntax, ps.pos, "expected '=' after key")
	}
	ps.pos += 1
	ps_skip_ws(ps)
	val, vst := parse_value(ps)
	if vst != .Ok {
		return vst
	}
	if fst := finish_line(ps); fst != .Ok {
		return fst
	}
	return insert_dotted(ps, cur_table, keys, val)
}

@(private)
compute_line_col :: proc(src: string, offset: int) -> (line, col: int) {
	clamped := offset
	if clamped < 0 {
		clamped = 0
	} else if clamped > len(src) {
		clamped = len(src)
	}
	line = 1
	col = 1
	for i := 0; i < clamped; i += 1 {
		b := src[i]
		if b == '\n' {
			line += 1
			col = 1
		} else if (b & 0xC0) != 0x80 {
			col += 1
		}
	}
	return line, col
}

@(private)
record_parse_error :: proc(doc: ^Document, body: string, bom_shift: int, ps: ^Parser_State, st: Status) -> Status {
	line, col := compute_line_col(body, ps.err_pos)
	doc.err = Error{
		status       = st,
		line         = line,
		column       = col,
		message      = ps.err_msg,
		start_offset = bom_shift + ps.err_pos,
		end_offset   = bom_shift + ps.err_pos,
	}
	return st
}

// parse parses a UTF-8 TOML 1.1 source string into an arena-backed Document.
// On failure, Document carries line/column/message error diagnostics; caller
// must still call document_destroy to release any arena blocks.
@(require_results)
parse :: proc(src: string, opts := Options{}, allocator := context.allocator) -> (Document, Status) {
	doc: Document
	arena_init(&doc.arena, allocator)
	max_d := opts.max_depth if opts.max_depth > 0 else DEFAULT_MAX_DEPTH
	doc.max_depth = max_d

	if bad_pos, uok := validate_utf8(src); !uok {
		line, col := compute_line_col(src, bad_pos)
		doc.err = Error{
			status       = .Err_Encoding,
			line         = line,
			column       = col,
			message      = "invalid UTF-8 encoding",
			start_offset = bad_pos,
			end_offset   = bad_pos,
		}
		return doc, .Err_Encoding
	}

	body := src
	bom_shift := 0
	if len(src) >= 3 && src[0] == 0xEF && src[1] == 0xBB && src[2] == 0xBF {
		body = src[3:]
		bom_shift = 3
	}
	doc.src = body

	root, rok := dom_new_table(&doc)
	if !rok {
		doc.err = Error{status = .Err_Alloc, message = "out of memory"}
		return doc, .Err_Alloc
	}
	doc.root = root

	ps := Parser_State{
		doc       = &doc,
		src       = body,
		max_depth = max_d,
	}
	cur_table := root
	for ps.pos < len(ps.src) {
		ps_skip_ws(&ps)
		if ps.pos >= len(ps.src) {
			break
		}
		c := ps.src[ps.pos]
		if c == '\n' {
			ps.pos += 1
		} else if c == '\r' && ps.pos + 1 < len(ps.src) && ps.src[ps.pos + 1] == '\n' {
			ps.pos += 2
		} else if c == '#' {
			if st := skip_comment(&ps); st != .Ok {
				return doc, record_parse_error(&doc, body, bom_shift, &ps, st)
			}
			if ps.pos < len(ps.src) {
				if ps.src[ps.pos] == '\n' {
					ps.pos += 1
				} else if ps.src[ps.pos] == '\r' {
					ps.pos += 2
				}
			}
		} else if c == '[' {
			next_tbl, hst := parse_header_line(&ps, root)
			if hst != .Ok {
				return doc, record_parse_error(&doc, body, bom_shift, &ps, hst)
			}
			cur_table = next_tbl
		} else if kst := parse_keyval_line(&ps, cur_table); kst != .Ok {
			return doc, record_parse_error(&doc, body, bom_shift, &ps, kst)
		}
	}
	return doc, .Ok
}
