// Flow collection parser ('[...]' and '{...}'): direct recursive descent,
// whitespace/comments/newlines, implicit single-pair maps in flow sequences,
// duplicate-key checks in flow maps, and scanning depth limits.
package yaml

@(private, require_results)
skip_flow_ws :: proc(p: ^Parser, base_indent: int) -> bool {
	broke := false
	for {
		for p.off < len(p.src) && is_white(p.src[p.off]) {
			p.off += 1
		}
		if p.off < len(p.src) && p.src[p.off] == '#' {
			if !scan_comment(p) {
				return false
			}
			broke = true
		}
		if p.off < len(p.src) && is_break(p.src[p.off]) {
			p_consume_break(p)
			broke = true
			if p.off < len(p.src) {
				if p.off == p.line_start && (is_doc_start_at(p.src, p.off) || is_doc_end_at(p.src, p.off)) {
					p_fail(p, .Syntax, "Document marker in flow context")
					return false
				}
				if base_indent >= 0 && p.src[p.off] == '	' {
					j := p.off
					for j < len(p.src) && (p.src[j] == '	' || p.src[j] == ' ') {
						j += 1
					}
					if j < len(p.src) && !is_break(p.src[j]) {
						p_fail_at(p, .Indent, p.off, "Tab used as indentation")
						return false
					}
				}
			}
			continue
		}
		break
	}
	if broke && base_indent >= 0 && p.off < len(p.src) {
		if p.off == p.line_start && (is_doc_start_at(p.src, p.off) || is_doc_end_at(p.src, p.off)) {
			p_fail(p, .Syntax, "Document marker in flow context")
			return false
		}
		col0 := p.off - p.line_start
		if col0 <= base_indent {
			p_fail(p, .Indent, "Wrong indentation in flow context")
			return false
		}
	}
	return true
}

@(private, require_results)
scan_flow_props :: proc(p: ^Parser, base_indent: int) -> (props: Props, ok: bool) {
	for {
		if !skip_flow_ws(p, base_indent) {
			return {}, false
		}
		if p_eof(p) {
			p_fail(p, .Syntax, "Unexpected end of flow collection")
			return {}, false
		}
		c := p.src[p.off]
		if c == '&' {
			if !scan_anchor_prop(p, &props, '&') {
				return {}, false
			}
			continue
		}
		if c == '!' {
			if !scan_tag_prop(p, &props) {
				return {}, false
			}
			continue
		}
		break
	}
	return props, true
}

@(private, require_results)
parse_flow_alias_node :: proc(p: ^Parser, target: Node_Id, props: Props) -> (Node_Id, bool) {
	if props.has_anchor || props.has_tag || props.has_anchor2 || props.has_tag2 {
		p_fail(p, .Syntax, "Alias node cannot have properties")
		return NO_NODE, false
	}
	alias_off := p.off
	name, al_line, al_col, nok := scan_alias_name(p)
	if !nok {
		return NO_NODE, false
	}
	tid, found := anchor_set_lookup(&p.anchors, name)
	if !found || tid == NO_NODE {
		p_set_error(p, .Alias, al_line, al_col, alias_off, "Undefined alias")
		return NO_NODE, false
	}
	p.doc_has_alias = true
	id := target
	if id == NO_NODE {
		id = tree_new_node(p, .Alias, .Plain, al_line, al_col)
		if id == NO_NODE {
			return NO_NODE, false
		}
	}
	an := &p.tree.nodes[int(id)]
	an.kind = .Alias
	an.val = name
	an.anchor = name
	an.tag = ""
	an.alias_target = tid
	node_set_val_style(an, .Plain)
	coll_set_flow(an, false)
	an.first_child = NO_NODE
	an.last_child = NO_NODE
	return id, true
}

@(private, require_results)
parse_flow_node :: proc(p: ^Parser, target: Node_Id, base_indent: int) -> (Node_Id, bool) {
	props, pok := scan_flow_props(p, base_indent)
	if !pok {
		return NO_NODE, false
	}
	c := p.src[p.off]
	tok_line := p.line
	tok_col := p_col(p)
	if c == '[' {
		return parse_flow_seq(p, target, base_indent, props)
	}
	if c == '{' {
		return parse_flow_map(p, target, base_indent, props)
	}
	if c == '\'' || c == '"' {
		res, rok := scan_quoted_scalar(p, c == '\'', base_indent)
		if !rok {
			return NO_NODE, false
		}
		id, fok := fill_scalar_node(p, target, res.text, res.style, props, tok_line, tok_col)
		if !fok {
			return NO_NODE, false
		}
		return id, true
	}
	if c == '*' {
		return parse_flow_alias_node(p, target, props)
	}
	has_props := props.has_anchor || props.has_tag || props.has_anchor2 || props.has_tag2
	colon_sep := c == ':' && (p.off + 1 >= len(p.src) || is_blank(p.src[p.off + 1]) || is_flow(p.src[p.off + 1]))
	if is_break(c) || c == ',' || c == ']' || c == '}' || c == '#' || colon_sep {
		if has_props {
			id, fok := fill_scalar_node(p, target, "", .Plain, props, tok_line, tok_col)
			if !fok {
				return NO_NODE, false
			}
			return id, true
		}
		p_fail(p, .Syntax, "Expected flow node")
		return NO_NODE, false
	}
	if (c == '-' || c == '?') && (p.off + 1 >= len(p.src) || is_blank(p.src[p.off + 1]) || is_flow(p.src[p.off + 1])) {
		p_fail(p, .Syntax, "Expected flow node")
		return NO_NODE, false
	}
	if c == '|' || c == '>' {
		p_fail(p, .Syntax, "Block scalar not allowed in flow context")
		return NO_NODE, false
	}
	res, rok := scan_plain_scalar(p, true, base_indent)
	if !rok {
		return NO_NODE, false
	}
	id, fok := fill_scalar_node(p, target, res.text, res.style, props, tok_line, tok_col)
	if !fok {
		return NO_NODE, false
	}
	return id, true
}

@(private, require_results)
flow_comment_adjacent :: proc(p: ^Parser) -> bool {
	if p.off < len(p.src) && p.src[p.off] == '#' {
		p_fail(p, .Syntax, "Comment must be preceded by whitespace")
		return false
	}
	return true
}

@(private, require_results)
flow_expected_sep :: proc(p: ^Parser, base_indent: int, close: u8) -> (at_end: bool, ok: bool) {
	if !skip_flow_ws(p, base_indent) {
		return false, false
	}
	if p_eof(p) {
		p_fail(p, .Syntax, "Unterminated flow collection")
		return false, false
	}
	c := p.src[p.off]
	if c == close {
		p.off += 1
		if !flow_comment_adjacent(p) {
			return false, false
		}
		return true, true
	}
	if c != ',' {
		p_fail(p, .Syntax, "Expected ',' or closing bracket")
		return false, false
	}
	p.off += 1
	if !flow_comment_adjacent(p) {
		return false, false
	}
	if !skip_flow_ws(p, base_indent) {
		return false, false
	}
	if p_eof(p) {
		p_fail(p, .Syntax, "Unterminated flow collection")
		return false, false
	}
	if p.src[p.off] == ',' {
		p_fail(p, .Syntax, "Empty flow entry")
		return false, false
	}
	if p.src[p.off] == close {
		p.off += 1
		if !flow_comment_adjacent(p) {
			return false, false
		}
		return true, true
	}
	return false, true
}

@(private, require_results)
parse_flow_seq_pair :: proc(
	p: ^Parser,
	key: Key_Info,
	colon_present, explicit: bool,
	base_indent: int,
) -> (Node_Id, bool) {
	colon := colon_present
	if explicit && !colon {
		if !skip_flow_ws(p, base_indent) {
			return NO_NODE, false
		}
		if !p_eof(p) && p.src[p.off] == ':' {
			colon = true
			p.off += 1
		}
	}
	map_id := tree_new_node(p, .Map, .Plain, key.line, key.col)
	if map_id == NO_NODE {
		return NO_NODE, false
	}
	mn := &p.tree.nodes[int(map_id)]
	coll_set_flow(mn, true)
	entry, eok := create_map_entry(p, key)
	if !eok {
		return NO_NODE, false
	}
	attach_child(p, map_id, entry)
	if colon {
		if !skip_flow_ws(p, base_indent) {
			return NO_NODE, false
		}
		if !p_eof(p) && p.src[p.off] != ',' && p.src[p.off] != ']' && p.src[p.off] != '}' {
			_, vok := parse_flow_node(p, entry, base_indent)
			if !vok {
				return NO_NODE, false
			}
		}
	}
	return map_id, true
}

@(private, require_results)
parse_flow_seq_entry :: proc(p: ^Parser, base_indent: int) -> (Node_Id, bool) {
	explicit := false
	if is_indicator_blank_at(p.src, p.off, '?') {
		explicit = true
		p.off += 1
		if !skip_flow_ws(p, base_indent) {
			return NO_NODE, false
		}
	}
	colon_sep := p.off < len(p.src) && p.src[p.off] == ':' && (p.off + 1 >= len(p.src) || is_blank(p.src[p.off + 1]) || is_flow(p.src[p.off + 1]))
	entry_line := p.line
	entry_col := p_col(p)
	if colon_sep {
		p.off += 1
		key, _ := make_simple_key(p, "", .Plain, {}, entry_line, entry_col)
		return parse_flow_seq_pair(p, key, true, explicit, base_indent)
	}
	if explicit && (p_eof(p) || p.src[p.off] == ',' || p.src[p.off] == ']') {
		key, _ := make_simple_key(p, "", .Plain, {}, entry_line, entry_col)
		return parse_flow_seq_pair(p, key, false, explicit, base_indent)
	}
	nid, nok := parse_flow_node(p, NO_NODE, base_indent)
	if !nok {
		return NO_NODE, false
	}
	if !skip_flow_ws(p, base_indent) {
		return NO_NODE, false
	}
	if p_eof(p) {
		p_fail(p, .Syntax, "Unterminated flow sequence")
		return NO_NODE, false
	}
	if !explicit && p.src[p.off] != ':' {
		return nid, true
	}
	if !explicit {
		kn := &p.tree.nodes[int(nid)]
		if p.line != kn.line {
			p_fail(p, .Syntax, "Multiline implicit flow key")
			return NO_NODE, false
		}
		p.off += 1
	}
	key := key_from_parsed_node(p, nid)
	return parse_flow_seq_pair(p, key, !explicit, explicit, base_indent)
}

@(private, require_results)
parse_flow_seq :: proc(p: ^Parser, target: Node_Id, base_indent: int, props: Props) -> (Node_Id, bool) {
	if !enter_depth(p) {
		return NO_NODE, false
	}
	defer leave_depth(p)
	tok_line := p.line
	tok_col := p_col(p)
	seq_id, sok := prepare_container_node(p, target, .Seq, true, props, tok_line, tok_col)
	if !sok {
		return NO_NODE, false
	}
	p.off += 1
	if !skip_flow_ws(p, base_indent) {
		return NO_NODE, false
	}
	if p_eof(p) {
		p_fail(p, .Syntax, "Unterminated flow sequence")
		return NO_NODE, false
	}
	if p.src[p.off] == ']' {
		p.off += 1
		if !flow_comment_adjacent(p) {
			return NO_NODE, false
		}
		return seq_id, true
	}
	if p.src[p.off] == ',' {
		p_fail(p, .Syntax, "Leading comma not allowed")
		return NO_NODE, false
	}
	for {
		item_id, eok := parse_flow_seq_entry(p, base_indent)
		if !eok {
			return NO_NODE, false
		}
		attach_child(p, seq_id, item_id)
		at_end, sep_ok := flow_expected_sep(p, base_indent, ']')
		if !sep_ok {
			return NO_NODE, false
		}
		if at_end {
			return seq_id, true
		}
	}
	return seq_id, true
}

@(private, require_results)
parse_flow_map_entry :: proc(
	p: ^Parser,
	map_id: Node_Id,
	ds: ^Dup_Set,
	base_indent: int,
	first: bool,
) -> (done: bool, ok: bool) {
	if !skip_flow_ws(p, base_indent) {
		return false, false
	}
	if p_eof(p) {
		p_fail(p, .Syntax, "Unterminated flow mapping")
		return false, false
	}
	if p.src[p.off] == '}' {
		p.off += 1
		if !flow_comment_adjacent(p) {
			return false, false
		}
		return true, true
	}
	if p.src[p.off] == ',' {
		p_fail(p, .Syntax, "Leading comma not allowed" if first else "Empty flow entry")
		return false, false
	}
	entry_line := p.line
	entry_col := p_col(p)
	key: Key_Info
	explicit := false
	started_colon := false
	if is_indicator_blank_at(p.src, p.off, '?') {
		explicit = true
		p.off += 1
		if !skip_flow_ws(p, base_indent) {
			return false, false
		}
	}
	if p_eof(p) {
		p_fail(p, .Syntax, "Unterminated flow mapping")
		return false, false
	}
	if p.src[p.off] == ':' {
		if p.off + 1 >= len(p.src) || is_blank(p.src[p.off + 1]) || is_flow(p.src[p.off + 1]) {
			started_colon = true
			p.off += 1
			kk, kok := make_simple_key(p, "", .Plain, {}, entry_line, entry_col)
			if !kok {
				return false, false
			}
			key = kk
		}
	}
	if !started_colon {
		if p.src[p.off] == ',' || p.src[p.off] == '}' {
			if !explicit {
				p_fail(p, .Syntax, "Empty flow mapping entry")
				return false, false
			}
			kk, kok := make_simple_key(p, "", .Plain, {}, entry_line, entry_col)
			if !kok {
				return false, false
			}
			key = kk
		} else {
			node_id, nok := parse_flow_node(p, NO_NODE, base_indent)
			if !nok {
				return false, false
			}
			key = key_from_parsed_node(p, node_id)
		}
	}
	if !skip_flow_ws(p, base_indent) {
		return false, false
	}
	has_colon := started_colon
	if !started_colon && !p_eof(p) && p.src[p.off] == ':' {
		has_colon = true
		p.off += 1
	}
	entry, eok := attach_key_entry(p, ds, map_id, key)
	if !eok {
		return false, false
	}
	if has_colon {
		if !skip_flow_ws(p, base_indent) {
			return false, false
		}
		if !p_eof(p) && p.src[p.off] != ',' && p.src[p.off] != '}' {
			_, vok := parse_flow_node(p, entry, base_indent)
			if !vok {
				return false, false
			}
		}
	}
	return false, true
}

@(private, require_results)
parse_flow_map :: proc(p: ^Parser, target: Node_Id, base_indent: int, props: Props) -> (Node_Id, bool) {
	if !enter_depth(p) {
		return NO_NODE, false
	}
	defer leave_depth(p)
	tok_line := p.line
	tok_col := p_col(p)
	map_id, mok := prepare_container_node(p, target, .Map, true, props, tok_line, tok_col)
	if !mok {
		return NO_NODE, false
	}
	p.off += 1
	ds: Dup_Set
	defer dup_set_destroy(&ds)
	first := true
	for {
		done, ok := parse_flow_map_entry(p, map_id, &ds, base_indent, first)
		if !ok {
			return NO_NODE, false
		}
		if done {
			return map_id, true
		}
		first = false
		if !skip_flow_ws(p, base_indent) {
			return NO_NODE, false
		}
		if p_eof(p) {
			p_fail(p, .Syntax, "Unterminated flow mapping")
			return NO_NODE, false
		}
		if p.src[p.off] == '}' {
			p.off += 1
			if !flow_comment_adjacent(p) {
				return NO_NODE, false
			}
			return map_id, true
		}
		if p.src[p.off] != ',' {
			p_fail(p, .Syntax, "Expected ',' or '}'")
			return NO_NODE, false
		}
		p.off += 1
		if !flow_comment_adjacent(p) {
			return NO_NODE, false
		}
		if !skip_flow_ws(p, base_indent) {
			return NO_NODE, false
		}
		if p_eof(p) {
			p_fail(p, .Syntax, "Unterminated flow mapping")
			return NO_NODE, false
		}
		if p.src[p.off] == ',' {
			p_fail(p, .Syntax, "Empty flow entry")
			return NO_NODE, false
		}
	}
	return map_id, true
}

@(private, require_results)
parse_flow_into :: proc(p: ^Parser, target: Node_Id, base_indent: int) -> (Node_Id, bool) {
	return parse_flow_node(p, target, base_indent)
}
