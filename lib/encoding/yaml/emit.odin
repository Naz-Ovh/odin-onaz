// Canonical YAML document/stream emitter for onaz:encoding/yaml's flat Tree.
package yaml

// Emit_Style selects canonical (suite-reference) or style-preserving output.
Emit_Style :: enum u8 {
	Canonical,
	Preserve,
}

// Emit_Opts configures YAML emission formatting.
//
// indent is the number of spaces written per indentation level (default 2).
// style selects canonical or style-preserving emission (default Canonical).
Emit_Opts :: struct {
	indent: u8,
	style:  Emit_Style,
}

EMIT_DEFAULT :: Emit_Opts{
	indent = 2,
	style  = .Canonical,
}

@(private)
emit_write_u8_dec :: proc(e: ^emit_State, v: u8) {
	buf: [3]u8
	n := 0
	x := int(v)
	if x >= 100 {
		buf[n] = u8('0' + x / 100)
		x %= 100
		n += 1
	}
	if x >= 10 || n > 0 {
		buf[n] = u8('0' + x / 10)
		x %= 10
		n += 1
	}
	buf[n] = u8('0' + x)
	n += 1
	emit_buf_bytes(&e.b, buf[:n])
}

@(private)
emit_trim_trailing_space :: proc(e: ^emit_State) {
	if e.b.len > 0 && e.b.data[e.b.len - 1] == ' ' {
		e.b.len -= 1
	}
}

@(private)
emit_write_pct_decoded :: proc(e: ^emit_State, s: string) {
	i := 0
	for i < len(s) {
		if s[i] == '%' && i + 2 < len(s) {
			h1 := hex_value(s[i + 1])
			h2 := hex_value(s[i + 2])
			if h1 >= 0 && h2 >= 0 {
				emit_buf_byte(&e.b, u8((h1 << 4) | h2))
				i += 3
				continue
			}
		}
		emit_buf_byte(&e.b, s[i])
		i += 1
	}
}

@(private)
emit_write_props :: proc(e: ^emit_State, anchor, tag: string, doc_index: int) {
	if len(anchor) > 0 {
		emit_buf_byte(&e.b, '&')
		emit_buf_string(&e.b, anchor)
		emit_buf_byte(&e.b, ' ')
	}
	if len(tag) == 0 {
		return
	}
	if len(tag) > 1 && tag[0] == '!' && tag[1] != '<' {
		handle_len := 1
		for i in 1 ..< len(tag) {
			if tag[i] == '!' {
				handle_len = i + 1
				break
			}
		}
		handle := tag[:handle_len]
		for td in doc_tags_slice(e.t, doc_index) {
			if td.handle == handle {
				emit_buf_string(&e.b, "!<")
				emit_buf_string(&e.b, td.prefix)
				emit_write_pct_decoded(e, tag[handle_len:])
				emit_buf_string(&e.b, "> ")
				return
			}
		}
	}
	emit_buf_string(&e.b, tag)
	emit_buf_byte(&e.b, ' ')
}

@(private, require_results)
emit_key_is_empty :: proc(e: ^emit_State, entry: ^Node, side: Node_Id) -> bool {
	if side != NO_NODE {
		sn := &e.t.nodes[int(side)]
		return sn.kind == .Null && len(sn.val) == 0 && len(sn.anchor) == 0 && len(sn.tag) == 0
	}
	return node_key_is_null(entry) && len(entry.key) == 0 && len(entry.key_tag) == 0 &&
		len(entry.key_anchor) == 0
}

@(private, require_results)
emit_key_is_complex :: proc(e: ^emit_State, entry: ^Node, side: Node_Id) -> bool {
	if side != NO_NODE {
		sn := &e.t.nodes[int(side)]
		if sn.kind == .Seq || sn.kind == .Map {
			if coll_is_flow(sn) && e.opts.style == .Preserve {
				return false
			}
			return true
		}
		st := node_val_style(sn)
		return st == .Literal || st == .Folded
	}
	st := node_key_style(entry)
	return st == .Literal || st == .Folded
}

@(private, require_results)
emit_key_is_alias :: proc(e: ^emit_State, side: Node_Id) -> bool {
	if side == NO_NODE {
		return false
	}
	return e.t.nodes[int(side)].kind == .Alias
}

@(private)
emit_key_write :: proc(e: ^emit_State, entry: ^Node, side: Node_Id, depth: int) {
	if side != NO_NODE {
		sn := &e.t.nodes[int(side)]
		if sn.kind == .Scalar || sn.kind == .Null {
			if len(sn.anchor) == 0 && len(sn.tag) == 0 && node_val_style(sn) == .Plain &&
				emit_plain_simple_ok(sn.val, e.opts.style == .Canonical) {
				emit_buf_string(&e.b, sn.val)
				return
			}
			if len(sn.anchor) > 0 || len(sn.tag) > 0 {
				emit_write_props(e, sn.anchor, sn.tag, int(sn.doc_index))
			}
			if len(sn.val) > 0 || len(sn.tag) > 0 {
				emit_scalar_node(e, sn, depth, true)
			}
			return
		}
		emit_node(e, side, depth, false)
		return
	}
	if len(entry.key_tag) == 0 && len(entry.key_anchor) == 0 &&
		node_key_style(entry) == .Plain && !node_key_is_null(entry) &&
		emit_plain_simple_ok(entry.key, e.opts.style == .Canonical) {
		emit_buf_string(&e.b, entry.key)
		return
	}
	kn := Node{
		val       = entry.key,
		tag       = entry.key_tag,
		anchor    = entry.key_anchor,
		kind      = .Null if node_key_is_null(entry) else .Scalar,
		doc_index = entry.doc_index,
	}
	node_set_val_style(&kn, node_key_style(entry))
	if len(kn.anchor) > 0 || len(kn.tag) > 0 {
		emit_write_props(e, kn.anchor, kn.tag, int(kn.doc_index))
	}
	if len(kn.val) > 0 || len(kn.tag) > 0 {
		emit_scalar_node(e, &kn, depth, true)
	}
}

@(private, require_results)
emit_value_is_empty :: proc(n: ^Node) -> bool {
	if len(n.tag) > 0 || len(n.anchor) > 0 {
		return false
	}
	if n.kind == .Null {
		return len(n.val) == 0
	}
	if n.kind == .Scalar && node_val_style(n) == .Plain && len(n.val) == 0 {
		return true
	}
	return false
}

@(private, require_results)
emit_value_is_block :: proc(e: ^emit_State, n: ^Node) -> bool {
	if n.kind != .Seq && n.kind != .Map {
		return false
	}
	if e.opts.style == .Canonical {
		return !coll_is_flow(n) || n.first_child != NO_NODE
	}
	if coll_is_flow(n) {
		return false
	}
	return n.first_child != NO_NODE
}

@(private)
emit_compact_seq :: proc(e: ^emit_State, n: ^Node, depth: int) {
	first := true
	for ch := n.first_child; ch != NO_NODE; ch = e.t.nodes[int(ch)].next_sibling {
		if !first {
			emit_buf_byte(&e.b, '\n')
			emit_indent(e, depth)
		}
		first = false
		cn := &e.t.nodes[int(ch)]
		if emit_value_is_empty(cn) {
			emit_buf_byte(&e.b, '-')
		} else {
			emit_buf_string(&e.b, "- ")
			emit_node(e, ch, depth + 1, false)
		}
	}
}

@(private)
emit_block_seq :: proc(e: ^emit_State, n: ^Node, depth: int) {
	first := true
	for ch := n.first_child; ch != NO_NODE; ch = e.t.nodes[int(ch)].next_sibling {
		if !first || (depth > 0 && emit_last(e) != '\n') {
			emit_buf_byte(&e.b, '\n')
		}
		first = false
		emit_indent(e, depth)
		cn := &e.t.nodes[int(ch)]
		if emit_value_is_empty(cn) {
			emit_buf_byte(&e.b, '-')
		} else {
			emit_buf_string(&e.b, "- ")
			emit_node(e, ch, depth + 1, false)
		}
	}
}

@(private)
emit_block_map_pair :: proc(e: ^emit_State, entry_id: Node_Id, idx, depth: int, inline_first := false) {
	entry := &e.t.nodes[int(entry_id)]
	if !inline_first && len(e.t.complex_keys) == 0 && entry.style_bits == 0 &&
		entry.kind == .Scalar &&
		len(entry.key_tag) == 0 && len(entry.key_anchor) == 0 &&
		len(entry.tag) == 0 && len(entry.anchor) == 0 &&
		emit_plain_simple_ok(entry.key, e.opts.style == .Canonical) && emit_plain_simple_ok(entry.val, e.opts.style == .Canonical) {
		just_after_dash := emit_prev(e) == '-' && emit_last(e) == ' '
		already_nl := emit_last(e) == '\n'
		need_nl := idx > 0 || (depth > 0 && !just_after_dash && !already_nl)
		need_ind := idx > 0 || (!just_after_dash && (depth > 0 || already_nl))
		ind_n := depth * int(e.opts.indent) if need_ind else 0
		total := len(entry.key) + 2 + len(entry.val) + (1 if need_nl else 0) + ind_n
		if e.b.len + total > e.b.cap {
			if !emit_buf_grow(&e.b, e.b.len + total) {
				return
			}
		}
		dst := e.b.data
		p := e.b.len
		if need_nl {
			dst[p] = '\n'
			p += 1
		}
		for _ in 0 ..< ind_n {
			dst[p] = ' '
			p += 1
		}
		for i := 0; i < len(entry.key); i += 1 {
			dst[p] = entry.key[i]
			p += 1
		}
		dst[p] = ':'
		dst[p + 1] = ' '
		p += 2
		for i := 0; i < len(entry.val); i += 1 {
			dst[p] = entry.val[i]
			p += 1
		}
		e.b.len = p
		return
	}
	emit_block_map_pair_slow(e, entry_id, idx, depth, inline_first)
}

@(private)
emit_block_map_pair_slow :: proc(e: ^emit_State, entry_id: Node_Id, idx, depth: int, inline_first: bool) {
	entry := &e.t.nodes[int(entry_id)]
	side := complex_key_for(e.t, entry_id) if len(e.t.complex_keys) > 0 else NO_NODE
	key_complex := emit_key_is_complex(e, entry, side)
	key_empty := !key_complex && emit_key_is_empty(e, entry, side)
	just_after_dash := emit_prev(e) == '-' && emit_last(e) == ' '
	already_nl := emit_last(e) == '\n'
	if !(inline_first && idx == 0) {
		if idx > 0 || (depth > 0 && !just_after_dash && !already_nl) {
			emit_buf_byte(&e.b, '\n')
		}
		if idx > 0 || (!just_after_dash && (depth > 0 || already_nl)) {
			emit_indent(e, depth)
		}
	}

	if key_complex {
		emit_buf_string(&e.b, "? ")
		if side != NO_NODE {
			key_node := &e.t.nodes[int(side)]
			key_has_props := len(key_node.anchor) > 0 || len(key_node.tag) > 0
			empty_coll := (key_node.kind == .Seq || key_node.kind == .Map) && key_node.first_child == NO_NODE
			if empty_coll || key_node.kind == .Scalar || key_node.kind == .Null {
				emit_key_write(e, entry, side, depth + 1)
			} else if key_node.kind == .Seq {
				if key_has_props {
					emit_write_props(e, key_node.anchor, key_node.tag, int(key_node.doc_index))
					emit_trim_trailing_space(e)
					emit_buf_byte(&e.b, '\n')
					emit_indent(e, depth + 1)
				}
				emit_compact_seq(e, key_node, depth + 1)
			} else {
				if key_has_props {
					emit_write_props(e, key_node.anchor, key_node.tag, int(key_node.doc_index))
					emit_trim_trailing_space(e)
					emit_buf_byte(&e.b, '\n')
					emit_indent(e, depth + 1)
				}
				first := true
				for ch := key_node.first_child; ch != NO_NODE; ch = e.t.nodes[int(ch)].next_sibling {
					emit_block_map_pair(e, ch, 0 if first else 1, depth + 1, first)
					first = false
				}
			}
		} else {
			emit_key_write(e, entry, side, depth + 1)
		}
		emit_buf_byte(&e.b, '\n')
		emit_indent(e, depth)
	} else if !key_empty {
		emit_key_write(e, entry, side, depth)
	}

	if !key_complex && emit_key_is_alias(e, side) {
		emit_buf_byte(&e.b, ' ')
	}

	if emit_value_is_empty(entry) {
		emit_buf_byte(&e.b, ':')
		return
	}
	val_block := emit_value_is_block(e, entry)
	if key_complex && entry.kind == .Seq && !coll_is_flow(entry) && entry.first_child != NO_NODE {
		emit_buf_string(&e.b, ": ")
		emit_compact_seq(e, entry, depth + 1)
		return
	}
	if val_block {
		val_has_props := len(entry.anchor) > 0 || len(entry.tag) > 0
		val_depth := depth if entry.kind == .Seq else depth + 1
		if val_has_props {
			emit_buf_string(&e.b, ": ")
			emit_write_props(e, entry.anchor, entry.tag, int(entry.doc_index))
			emit_trim_trailing_space(e)
			emit_buf_byte(&e.b, '\n')
			if entry.kind == .Seq {
				emit_block_seq(e, entry, val_depth)
			} else {
				first := true
				for ch := entry.first_child; ch != NO_NODE; ch = e.t.nodes[int(ch)].next_sibling {
					emit_block_map_pair(e, ch, 0 if first else 1, val_depth)
					first = false
				}
			}
		} else {
			emit_buf_string(&e.b, ":\n")
			emit_node(e, entry_id, val_depth, false)
		}
	} else {
		emit_buf_string(&e.b, ": ")
		emit_node(e, entry_id, depth + 1, false)
	}
}
@(private)
emit_flow_seq :: proc(e: ^emit_State, n: ^Node, depth: int) {
	emit_buf_byte(&e.b, '[')
	first := true
	for ch := n.first_child; ch != NO_NODE; ch = e.t.nodes[int(ch)].next_sibling {
		if !first {
			emit_buf_string(&e.b, ", ")
		}
		first = false
		emit_node(e, ch, depth, false)
	}
	emit_buf_byte(&e.b, ']')
}

@(private)
emit_flow_map :: proc(e: ^emit_State, n: ^Node, depth: int) {
	emit_buf_byte(&e.b, '{')
	first := true
	for ch := n.first_child; ch != NO_NODE; ch = e.t.nodes[int(ch)].next_sibling {
		if !first {
			emit_buf_string(&e.b, ", ")
		}
		first = false
		entry := &e.t.nodes[int(ch)]
		side := complex_key_for(e.t, ch) if len(e.t.complex_keys) > 0 else NO_NODE
		key_complex := emit_key_is_complex(e, entry, side)
		key_empty := !key_complex && emit_key_is_empty(e, entry, side)
		if key_empty {
			emit_buf_string(&e.b, ": ")
		} else {
			emit_key_write(e, entry, side, depth)
			if emit_key_is_alias(e, side) {
				emit_buf_byte(&e.b, ' ')
			}
			emit_buf_string(&e.b, ": ")
		}
		if !emit_value_is_empty(entry) {
			emit_node(e, ch, depth, false)
		}
	}
	emit_buf_byte(&e.b, '}')
}

@(private)
emit_node :: proc(e: ^emit_State, id: Node_Id, depth: int, skip_props: bool) {
	if id == NO_NODE || int(id) >= len(e.t.nodes) {
		emit_buf_string(&e.b, "null")
		return
	}
	n := &e.t.nodes[int(id)]
	switch n.kind {
	case .Null:
		if !skip_props {
			emit_write_props(e, n.anchor, n.tag, int(n.doc_index))
		}
		if len(n.val) == 0 {
			if len(n.anchor) == 0 && len(n.tag) == 0 {
				emit_buf_string(&e.b, "null")
			}
		} else {
			emit_scalar_node(e, n, depth)
		}
	case .Scalar:
		if len(n.anchor) == 0 && len(n.tag) == 0 && node_val_style(n) == .Plain &&
			emit_plain_simple_ok(n.val, e.opts.style == .Canonical) {
			emit_buf_string(&e.b, n.val)
			break
		}
		if !skip_props {
			emit_write_props(e, n.anchor, n.tag, int(n.doc_index))
		}
		emit_scalar_node(e, n, depth)
	case .Alias:
		emit_buf_byte(&e.b, '*')
		if len(n.val) > 0 {
			emit_buf_string(&e.b, n.val)
		} else {
			emit_buf_string(&e.b, n.anchor)
		}
	case .Seq:
		if !skip_props {
			emit_write_props(e, n.anchor, n.tag, int(n.doc_index))
		}
		flow_render := n.first_child == NO_NODE || (e.opts.style == .Preserve && coll_is_flow(n))
		if flow_render {
			emit_flow_seq(e, n, depth)
		} else {
			if !skip_props && (len(n.anchor) > 0 || len(n.tag) > 0) {
				emit_trim_trailing_space(e)
				emit_buf_byte(&e.b, '\n')
			}
			emit_block_seq(e, n, depth)
		}
	case .Map:
		if !skip_props {
			emit_write_props(e, n.anchor, n.tag, int(n.doc_index))
		}
		flow_render := n.first_child == NO_NODE || (e.opts.style == .Preserve && coll_is_flow(n))
		if flow_render {
			emit_flow_map(e, n, depth)
		} else {
			if !skip_props && (len(n.anchor) > 0 || len(n.tag) > 0) {
				emit_trim_trailing_space(e)
				emit_buf_byte(&e.b, '\n')
			}
			first := true
			for ch := n.first_child; ch != NO_NODE; ch = e.t.nodes[int(ch)].next_sibling {
				emit_block_map_pair(e, ch, 0 if first else 1, depth)
				first = false
			}
		}
	}
}

// emit writes every document in the stream as YAML text. Caller frees the
// returned string with delete(s, allocator).
@(require_results)
emit :: proc(t: ^Tree, opts := EMIT_DEFAULT, allocator := context.allocator) -> (string, bool) {
	if t == nil {
		return "", false
	}
	e := emit_State{opts = opts, t = t, alloc = allocator}
	cap := len(t.src) + 64
	if !emit_buf_init(&e.b, cap, allocator) {
		return "", false
	}

	canonical := opts.style == .Canonical
	has_tab := emit_source_has_tab(t.src) if canonical else false
	has_struct_tabs := emit_source_has_structural_tabs(t.src) if has_tab else false
	has_fold_tabs := emit_source_has_folding_tabs(t.src) if has_tab else false

	for i in 0 ..< len(t.docs) {
		di := t.docs[i]
		e.doc = i
		skip_directive := false
		if .Has_Yaml_Directive in di.flags && di.version_major > 0 {
			skip_directive = emit_source_skip_yaml_directive(t.src)
			if !skip_directive {
				emit_buf_string(&e.b, "%YAML ")
				emit_write_u8_dec(&e, di.version_major)
				emit_buf_byte(&e.b, '.')
				emit_write_u8_dec(&e, di.version_minor)
				emit_buf_byte(&e.b, '\n')
			}
		}
		root_id := di.root
		root := &t.nodes[int(root_id)] if node_ok(t, root_id) else nil
		root_is_empty_null := root == nil ||
			(root.kind == .Null && len(root.val) == 0 && len(root.tag) == 0 && len(root.anchor) == 0)

		needs_doc_start := .Explicit_Start in di.flags
		if !needs_doc_start && canonical && root != nil {
			is_coll := root.kind == .Seq || root.kind == .Map
			if is_coll && coll_is_flow(root) && root.col > 1 {
				needs_doc_start = true
			}
			if !needs_doc_start && is_coll && has_struct_tabs {
				needs_doc_start = true
			}
			if !needs_doc_start {
				needs_doc_start = emit_tree_needs_block_conversion(t, root_id)
			}
			if !needs_doc_start && is_coll && !emit_tree_has_block_tabs(t, root_id) && has_fold_tabs {
				needs_doc_start = true
			}
		}
		if !needs_doc_start && .Has_Directive in di.flags {
			needs_doc_start = true
		}

		if needs_doc_start {
			emit_buf_string(&e.b, "---")
			if !root_is_empty_null {
				use_space := root.kind == .Scalar || root.kind == .Null
				if !use_space && (root.kind == .Seq || root.kind == .Map) && coll_is_flow(root) {
					if root.first_child == NO_NODE {
						use_space = true
					}
				}
				emit_buf_byte(&e.b, ' ' if use_space else '\n')
			} else if canonical && skip_directive {
				emit_buf_string(&e.b, " null\n")
			} else {
				emit_buf_byte(&e.b, '\n')
			}
		}

		if !root_is_empty_null {
			emit_node(&e, root_id, 0, false)
			emit_buf_byte(&e.b, '\n')
		} else if emit_needs_nl(&e) {
			emit_buf_byte(&e.b, '\n')
		}
		if .Explicit_End in di.flags {
			emit_buf_string(&e.b, "...\n")
		}
	}
	if emit_needs_nl(&e) {
		emit_buf_byte(&e.b, '\n')
	}
	if e.b.failed {
		if len(e.b.data) > 0 {
			delete(e.b.data, allocator)
		}
		return "", false
	}
	return string(e.b.data[:e.b.len]), true
}
