// Fast paths for single-line plain block scalars and map entries.
package yaml

@(private, require_results)
fast_fill_scalar_node :: proc(
	p: ^Parser,
	target: Node_Id,
	text: string,
	line, col: u32,
) -> (Node_Id, bool) {
	kind := Node_Kind.Null if is_core_null(text) else Node_Kind.Scalar
	id := target
	if id == NO_NODE {
		id = tree_new_node(p, kind, .Plain, line, col)
		if id == NO_NODE {
			return NO_NODE, false
		}
	}
	n := &p.tree.nodes[int(id)]
	n.kind = kind
	n.val = text
	n.tag = ""
	n.anchor = ""
	n.alias_target = NO_NODE
	node_set_val_style(n, .Plain)
	coll_set_flow(n, false)
	n.first_child = NO_NODE
	n.last_child = NO_NODE
	return id, true
}

@(private, require_results)
fast_create_plain_entry :: proc(p: ^Parser, text: string, line, col: u32) -> (Node_Id, bool) {
	id := tree_new_node(p, .Null, .Plain, line, col)
	if id == NO_NODE {
		return NO_NODE, false
	}
	n := &p.tree.nodes[int(id)]
	n.key = text
	n.key_tag = ""
	n.key_anchor = ""
	node_set_key_style(n, .Plain)
	node_set_key_null(n, is_core_null(text))
	return id, true
}

@(private, require_results)
fast_append_map_pair :: proc(
	p: ^Parser,
	key_text, val_text: string,
	key_line, key_col: u32,
) -> Node_Id {
	kind := Node_Kind.Null if is_core_null(val_text) else Node_Kind.Scalar
	n := Node{
		key       = key_text,
		val       = val_text,
		line      = key_line,
		col       = key_col,
		kind      = kind,
		doc_index = u16(p.doc_index),
	}
	if is_core_null(key_text) {
		n.style_bits |= 0x40
	}
	_, aerr := append(&p.tree.nodes, n)
	if aerr != nil {
		p_fail(p, .No_Mem, "Out of memory")
		return NO_NODE
	}
	return Node_Id(len(p.tree.nodes) - 1)
}

@(private, require_results)
finish_fast_tail :: #force_inline proc(p: ^Parser) -> bool {
	if p.off < len(p.src) {
		if p.src[p.off] == '#' {
			if !scan_comment(p) {
				return false
			}
		}
		if p.off < len(p.src) {
			if !is_break(p.src[p.off]) {
				p_fail(p, .Syntax, "Unexpected content after node")
				return false
			}
			p_consume_break(p)
		}
	}
	return true
}

@(private, require_results)
fast_try_map_plain_value :: proc(p: ^Parser, entry: Node_Id, map_indent: int) -> (handled: bool, ok: bool) {
	if p.off >= len(p.src) || is_break(p.src[p.off]) || p.src[p.off] == '#' {
		return false, true
	}
	if !fast_plain_start(p.src[p.off]) {
		return false, true
	}
	fs, can := scan_plain_line_fast(p, p.off, map_indent)
	if !can || fs.stopped_colon {
		return false, true
	}
	line := p.line
	col := p_col(p)
	p.off = fs.stop_off
	_, fok := fast_fill_scalar_node(p, entry, fs.text, line, col)
	if !fok {
		return true, false
	}
	return true, true
}
