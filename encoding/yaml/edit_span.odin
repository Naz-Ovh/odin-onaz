// Source-span location for format-preserving scalar edits.
package yaml

@(private, require_results)
edit_entry_map_indent :: proc(tree: ^Tree, src: string, id: Node_Id, colon_pos: int) -> (indent: int, ok: bool) {
	line, col := node_pos(tree, id)
	ks, kok := edit_line_col_offset(src, line, col)
	if !kok {
		return 0, false
	}
	kls, klok := edit_line_start_offset(src, line)
	if !klok {
		return 0, false
	}
	ls := colon_pos
	for ls > 0 && src[ls - 1] != '\n' && src[ls - 1] != '\r' {
		ls -= 1
	}
	if ls == kls && ks >= kls {
		return int(col) - 1, true
	}
	spaces := 0
	for ls + spaces < len(src) && src[ls + spaces] == ' ' {
		spaces += 1
	}
	return spaces, true
}

@(private, require_results)
edit_skip_prop :: proc(src: string, p_in: int) -> int {
	n := len(src)
	p := p_in
	if p >= n {
		return p
	}
	if src[p] == '&' {
		p += 1
		for p < n && !is_blank(src[p]) && !is_flow(src[p]) {
			p += 1
		}
		return p
	}
	if src[p] == '!' {
		p += 1
		if p < n && src[p] == '<' {
			p += 1
			for p < n && src[p] != '>' && !is_break(src[p]) {
				p += 1
			}
			if p < n && src[p] == '>' {
				p += 1
			}
			return p
		}
		for p < n && !is_blank(src[p]) && !is_flow(src[p]) {
			p += 1
		}
		return p
	}
	return p
}

@(private, require_results)
edit_find_map_value_token :: proc(
	tree: ^Tree,
	src: string,
	id: Node_Id,
	flow: bool,
) -> (token, colon, map_indent: int, is_empty: bool, ok: bool) {
	cpos, cok := edit_find_entry_colon(tree, src, id, flow)
	if !cok {
		return 0, 0, 0, false, false
	}
	colon = cpos
	if !flow {
		mi, miok := edit_entry_map_indent(tree, src, id, colon)
		if !miok {
			return 0, 0, 0, false, false
		}
		map_indent = mi
	}
	n := len(src)
	p := colon + 1
	for {
		for p < n && is_white(src[p]) {
			p += 1
		}
		if p < n && src[p] == '#' {
			for p < n && !is_break(src[p]) {
				p += 1
			}
		}
		if p < n && is_break(src[p]) {
			np := edit_consume_break(src, p)
			next_content := -1
			next_indent := 0
			if flow {
				next_content = np
			} else {
				for np < n {
					q := np
					ind := 0
					for q < n && src[q] == ' ' {
						q += 1
						ind += 1
					}
					if q >= n {
						break
					}
					if is_break(src[q]) {
						np = edit_consume_break(src, q)
						continue
					}
					if src[q] == '#' {
						for q < n && !is_break(src[q]) {
							q += 1
						}
						if q < n {
							np = edit_consume_break(src, q)
							continue
						}
						np = q
						break
					}
					next_content = q
					next_indent = ind
					break
				}
			}
			if next_content < 0 {
				return 0, colon, map_indent, true, true
			}
			if !flow && next_indent <= map_indent {
				return 0, colon, map_indent, true, true
			}
			p = next_content
			continue
		}
		if p < n && (src[p] == '&' || src[p] == '!') {
			q := edit_skip_prop(src, p)
			if q == p {
				break
			}
			p = q
			continue
		}
		break
	}
	if p >= n {
		return 0, colon, map_indent, true, true
	}
	if flow && (src[p] == ',' || src[p] == '}' || src[p] == ']') {
		return 0, colon, map_indent, true, true
	}
	return p, colon, map_indent, false, true
}

@(private, require_results)
edit_target_token_start :: proc(tree: ^Tree, src: string, id: Node_Id) -> (token: int, ok: bool) {
	line, col := node_pos(tree, id)
	off, ook := edit_line_col_offset(src, line, col)
	if !ook || off > len(src) {
		return 0, false
	}
	n := len(src)
	p := off
	for p < n && (src[p] == '&' || src[p] == '!') {
		q := edit_skip_prop(src, p)
		if q == p {
			break
		}
		p = q
		for p < n && is_white(src[p]) {
			p += 1
		}
	}
	return p, true
}

@(private, require_results)
edit_plain_segment_end :: proc(
	src: string,
	start, off_in: int,
	end: ^int,
	flow: bool,
) -> (off: int, ok: bool) {
	n := len(src)
	off = off_in
	if flow {
		for off < n {
			c := src[off]
			if c > ' ' && c < 0x7F && c != ':' && c != '#' && !is_flow(c) {
				off += 1
				end^ = off
				continue
			}
			if c == ' ' || c == '\t' {
				off += 1
				continue
			}
			if is_break(c) {
				break
			}
			if c == '#' {
				if off > start && is_white(src[off - 1]) {
					break
				}
				off += 1
				end^ = off
				continue
			}
			if is_flow(c) {
				break
			}
			if c == ':' {
				nx := src[off + 1] if off + 1 < n else u8(0)
				if nx == 0 || is_blank(nx) || is_flow(nx) {
					break
				}
				off += 1
				end^ = off
				continue
			}
			if c < 0x20 || c == 0x7F {
				return off, false
			}
			off += 1
			end^ = off
		}
		return off, true
	}
	for off < n {
		c := src[off]
		if c > ' ' && c < 0x7F {
			if c == ':' {
				nx := src[off + 1] if off + 1 < n else u8(0)
				if nx == 0 || is_white(nx) || is_break(nx) {
					break
				}
			} else if c == '#' && off > start && is_white(src[off - 1]) {
				break
			}
			off += 1
			end^ = off
			continue
		}
		if c == ' ' || c == '\t' {
			off += 1
			continue
		}
		if is_break(c) {
			break
		}
		if c < 0x20 || c == 0x7F {
			return off, false
		}
		off += 1
		end^ = off
	}
	return off, true
}

@(private, require_results)
edit_plain_flow_continuation :: proc(src: string, save_off: int) -> (next_off: int, keep: bool) {
	n := len(src)
	off := edit_consume_break(src, save_off)
	saw_comment := false
	for off < n {
		for off < n && is_white(src[off]) {
			off += 1
		}
		if off < n && src[off] == '#' {
			for off < n && !is_break(src[off]) {
				off += 1
			}
			saw_comment = true
		}
		if off < n && is_break(src[off]) {
			off = edit_consume_break(src, off)
			continue
		}
		break
	}
	if saw_comment || off >= n {
		return save_off, false
	}
	nc := src[off]
	if is_flow(nc) || (nc == ':' && (off + 1 >= n || is_blank(src[off + 1]))) {
		return save_off, false
	}
	return off, true
}

@(private, require_results)
edit_plain_block_continuation :: proc(src: string, save_off: int, base_indent: int) -> (next_off: int, keep: bool) {
	n := len(src)
	off := edit_consume_break(src, save_off)
	for off < n && is_break(src[off]) {
		off = edit_consume_break(src, off)
	}
	spaces := 0
	for off < n && src[off] == ' ' {
		off += 1
		spaces += 1
	}
	if off >= n || spaces <= base_indent {
		return save_off, false
	}
	if spaces == 0 && (is_doc_start_at(src, off) || is_doc_end_at(src, off)) {
		return save_off, false
	}
	return off, true
}

@(private, require_results)
edit_plain_scalar_end :: proc(src: string, start: int, flow: bool, base_indent: int) -> (end: int, ok: bool) {
	n := len(src)
	off := start
	for {
		seg_off, sok := edit_plain_segment_end(src, start, off, &end, flow)
		if !sok {
			return 0, false
		}
		off = seg_off
		if off >= n || !is_break(src[off]) {
			break
		}
		if flow {
			next_off, keep := edit_plain_flow_continuation(src, off)
			if !keep {
				break
			}
			off = next_off
			continue
		}
		next_off, keep := edit_plain_block_continuation(src, off, base_indent)
		if !keep {
			break
		}
		off = next_off
	}
	return end, true
}

@(private, require_results)
edit_block_indent :: proc(src: string, start: int, base_indent, explicit_indent: int) -> int {
	if explicit_indent > 0 {
		base := base_indent if base_indent >= 0 else 0
		return base + explicit_indent
	}
	block_indent := base_indent + 1
	n := len(src)
	scan := start
	for scan < n {
		spaces := 0
		for scan < n && src[scan] == ' ' {
			scan += 1
			spaces += 1
		}
		if scan < n && is_break(src[scan]) {
			scan = edit_consume_break(src, scan)
			continue
		}
		if scan >= n {
			break
		}
		if spaces > base_indent {
			block_indent = spaces
		}
		break
	}
	return block_indent
}

@(private, require_results)
edit_block_body_end :: proc(src: string, start, block_indent: int) -> (end: int, have_content: bool) {
	n := len(src)
	p := start
	first_line := true
	content_end := 0
	for p < n {
		line_start := p
		indent_spaces := 0
		for p < n && src[p] == ' ' && indent_spaces < block_indent {
			p += 1
			indent_spaces += 1
		}
		if indent_spaces < block_indent {
			if p >= n || is_break(src[p]) {
				if p < n && is_break(src[p]) {
					p = edit_consume_break(src, p)
				}
				continue
			}
			break
		}
		if p < n && is_break(src[p]) {
			p = edit_consume_break(src, p)
			continue
		}
		if p == line_start && (is_doc_start_at(src, p) || is_doc_end_at(src, p)) {
			break
		}
		if p >= n {
			break
		}
		has_content := false
		for p < n && !is_break(src[p]) {
			if src[p] != ' ' {
				has_content = true
			}
			p += 1
		}
		if !has_content && first_line {
			if p < n && is_break(src[p]) {
				p = edit_consume_break(src, p)
			}
			continue
		}
		first_line = false
		content_end = p
		have_content = true
		if p < n && is_break(src[p]) {
			p = edit_consume_break(src, p)
		}
	}
	return content_end, have_content
}

@(private, require_results)
edit_block_scalar_end :: proc(src: string, token: int, base_indent: int) -> (end: int, ok: bool) {
	n := len(src)
	p := token + 1
	explicit_indent := 0
	for p < n && !is_break(src[p]) {
		c := src[p]
		if c == '-' || c == '+' {
			p += 1
		} else if c >= '1' && c <= '9' {
			explicit_indent = int(c - '0')
			p += 1
		} else if is_white(c) {
			p += 1
		} else if c == '#' {
			for p < n && !is_break(src[p]) {
				p += 1
			}
			break
		} else {
			return 0, false
		}
	}
	header_end := p
	if p < n && is_break(src[p]) {
		p = edit_consume_break(src, p)
	}
	block_indent := edit_block_indent(src, p, base_indent, explicit_indent)
	content_end, have_content := edit_block_body_end(src, p, block_indent)
	if !have_content {
		return header_end, true
	}
	return content_end, true
}

@(private, require_results)
edit_seq_base_indent :: proc(tree: ^Tree, src: string, seq_id: Node_Id) -> int {
	if seq_id == NO_NODE || !node_ok(tree, seq_id) {
		return 0
	}
	sn := &tree.nodes[int(seq_id)]
	is_map_entry := sn.parent != NO_NODE && node_kind(tree, sn.parent) == .Map
	if !is_map_entry {
		_, col := node_pos(tree, seq_id)
		if col > 0 {
			return int(col) - 1
		}
	}
	ch := first_child(tree, seq_id)
	if ch != NO_NODE {
		line, _ := node_pos(tree, ch)
		if ls, lsok := edit_line_start_offset(src, line); lsok {
			spaces := 0
			for ls + spaces < len(src) && src[ls + spaces] == ' ' {
				spaces += 1
			}
			return spaces
		}
	}
	_, col := node_pos(tree, seq_id)
	if col > 0 {
		return int(col) - 1
	}
	return 0
}

@(private, require_results)
edit_node_base_indent :: proc(tree: ^Tree, src: string, target: Edit_Target, map_indent: int) -> int {
	if target.parent == NO_NODE {
		return -1
	}
	if target.parent_kind == .Map {
		return map_indent
	}
	if target.parent_kind == .Seq {
		return edit_seq_base_indent(tree, src, target.parent)
	}
	return -1
}

@(private, require_results)
edit_compute_span :: proc(tree: ^Tree, src: string, target: Edit_Target) -> (span: Edit_Span, err: Error) {
	id := target.id
	kind := node_kind(tree, id)
	if kind != .Null && kind != .Scalar {
		return {}, Error{code = .Syntax, msg = "target node is not an editable scalar"}
	}
	val := val_text(tree, id)
	tag := tag_text(tree, id)
	anchor := anchor_text(tree, id)
	implicit_empty := kind == .Null && len(val) == 0 && len(tag) == 0 && len(anchor) == 0
	token := 0
	base_indent := -1
	if target.parent_kind == .Map {
		t, colon, map_indent, is_empty, ok := edit_find_map_value_token(tree, src, id, target.flow)
		if !ok {
			return {}, Error{code = .Syntax, msg = "could not locate target scalar"}
		}
		base_indent = map_indent
		if is_empty || implicit_empty {
			return Edit_Span{start = colon + 1, end = colon + 1, need_space = true}, {}
		}
		token = t
	} else {
		off, ok := edit_target_token_start(tree, src, id)
		if !ok {
			return {}, Error{code = .Syntax, msg = "could not locate target scalar"}
		}
		if implicit_empty {
			if off < len(src) && src[off] == '-' {
				return Edit_Span{start = off + 1, end = off + 1, need_space = true}, {}
			}
			return Edit_Span{start = off, end = off, need_space = true}, {}
		}
		token = off
		base_indent = edit_node_base_indent(tree, src, target, 0)
	}
	if token < 0 || token >= len(src) {
		return {}, Error{code = .Syntax, msg = "could not locate target scalar"}
	}
	c := src[token]
	if c == '\'' || c == '"' {
		end, ok := edit_scan_quoted_end(src, token, c)
		if !ok {
			return {}, Error{code = .Syntax, msg = "could not locate target scalar"}
		}
		return Edit_Span{start = token, end = end}, {}
	}
	if c == '|' || c == '>' {
		end, ok := edit_block_scalar_end(src, token, base_indent)
		if !ok {
			return {}, Error{code = .Syntax, msg = "could not locate target scalar"}
		}
		return Edit_Span{start = token, end = end}, {}
	}
	if c == '[' || c == '{' || c == '*' {
		return {}, Error{code = .Syntax, msg = "target node is not an editable scalar"}
	}
	if len(val) > 0 {
		pv := uintptr(raw_data(val))
		base := uintptr(raw_data(src))
		if pv >= base && pv + uintptr(len(val)) <= base + uintptr(len(src)) {
			off := int(pv - base)
			if off == token {
				return Edit_Span{start = token, end = off + len(val)}, {}
			}
		}
	}
	end, ok := edit_plain_scalar_end(src, token, target.flow, base_indent)
	if !ok {
		return {}, Error{code = .Syntax, msg = "could not locate target scalar"}
	}
	return Edit_Span{start = token, end = end}, {}
}
