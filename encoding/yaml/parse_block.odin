// Block context parser: direct recursive descent over lines, with no token
// queue. Block map keys are discovered by scanning the scalar/flow node and
// looking ahead for ': ' on the same line (rapidyaml _maybe_scan_following_colon).
package yaml

Node_Ctx :: struct {
	flow:             bool,
	parent_indent:    int,
	line_indent:      int,
	indentless_ok:    bool,
	root:             bool,
	inline_line:      u32,
	tab_before_token: bool,
}

Key_Info :: struct {
	simple:   bool,
	key_node: Node_Id,
	text:     string,
	style:    Scalar_Style,
	tag:      string,
	anchor:   string,
	is_null:  bool,
	line:     u32,
	col:      u32,
}

@(private, require_results)
enter_depth :: proc(p: ^Parser) -> bool {
	if p.opts.max_depth > 0 && p.depth >= p.opts.max_depth {
		p_fail(p, .Limit, "Maximum nesting depth exceeded")
		return false
	}
	p.depth += 1
	return true
}

@(private)
leave_depth :: proc(p: ^Parser) {
	if p.depth > 0 {
		p.depth -= 1
	}
}

@(private, require_results)
add_complex_key :: proc(p: ^Parser, entry, key_node: Node_Id) -> bool {
	t := p.tree
	if t.complex_keys.allocator.procedure == nil {
		arr, err := make([dynamic]Complex_Key, 0, 4, t.allocator)
		if err != nil {
			p_fail(p, .No_Mem, "Out of memory")
			return false
		}
		t.complex_keys = arr
	}
	_, aerr := append(&t.complex_keys, Complex_Key{entry = entry, node = key_node})
	if aerr != nil {
		p_fail(p, .No_Mem, "Out of memory")
		return false
	}
	return true
}

@(private, require_results)
complex_key_for :: proc(t: ^Tree, entry: Node_Id) -> Node_Id {
	for ck in t.complex_keys {
		if ck.entry == entry {
			return ck.node
		}
	}
	return NO_NODE
}

@(private, require_results)
make_simple_key :: proc(
	p: ^Parser,
	text: string,
	style: Scalar_Style,
	kprops: Props,
	line, col: u32,
) -> (Key_Info, bool) {
	ct := resolve_tag_in(props_tags_slice(p), kprops.tag)
	if ct == .Map || ct == .Seq {
		p_set_error(p, .Tag, line, col, p.off, "Collection tag cannot apply to scalar key")
		return {}, false
	}
	if ct == .Null || ct == .Bool || ct == .Int || ct == .Float {
		if !validate_core_tagged_scalar(text, ct) {
			p_set_error(p, .Tag, line, col, p.off, "Scalar does not match explicit Core Schema tag")
			return {}, false
		}
	}
	is_null := ct == .None && style == .Plain && is_core_null(text)
	return Key_Info{
		simple = true,
		text   = text,
		style  = style,
		tag    = kprops.tag,
		anchor = kprops.anchor,
		is_null = is_null,
		line   = line,
		col    = col,
	}, true
}

@(private, require_results)
key_from_parsed_node :: proc(p: ^Parser, id: Node_Id) -> Key_Info {
	n := &p.tree.nodes[int(id)]
	if n.kind == .Scalar || n.kind == .Null {
		return Key_Info{
			simple  = true,
			text    = n.val,
			style   = node_val_style(n),
			tag     = n.tag,
			anchor  = n.anchor,
			is_null = n.kind == .Null,
			line    = n.line,
			col     = n.col,
		}
	}
	return Key_Info{
		simple   = false,
		key_node = id,
		text     = n.val if n.kind == .Alias else "",
		style    = .Plain,
		line     = n.line,
		col      = n.col,
	}
}

@(private, require_results)
create_map_entry :: proc(p: ^Parser, key: Key_Info) -> (Node_Id, bool) {
	id := tree_new_node(p, .Null, .Plain, key.line, key.col)
	if id == NO_NODE {
		return NO_NODE, false
	}
	n := &p.tree.nodes[int(id)]
	n.key = key.text
	if key.simple {
		n.key_tag = key.tag
		n.key_anchor = key.anchor
		node_set_key_style(n, key.style)
		node_set_key_null(n, key.is_null)
		if len(key.anchor) > 0 {
			// Keep an anchored key reachable as its own scalar node for aliases,
			// and emit it from events via the complex-key side table.
			kn := Node{
				val       = key.text,
				tag       = key.tag,
				anchor    = key.anchor,
				parent    = id,
				line      = key.line,
				col       = key.col,
				kind      = .Null if key.is_null else .Scalar,
				doc_index = u16(p.doc_index),
			}
			node_set_val_style(&kn, key.style)
			_, aerr := append(&p.tree.nodes, kn)
			if aerr != nil {
				p_fail(p, .No_Mem, "Out of memory")
				return NO_NODE, false
			}
			side := Node_Id(len(p.tree.nodes) - 1)
			if !anchor_set_put(&p.anchors, key.anchor, side) {
				p_fail(p, .No_Mem, "Out of memory")
				return NO_NODE, false
			}
			if !add_complex_key(p, id, side) {
				return NO_NODE, false
			}
		}
		return id, true
	}
	// Complex key node (alias or container): record it for events and copy the
	// resolved scalar fields for duplicate checking.
	if key.key_node != NO_NODE {
		kn := &p.tree.nodes[int(key.key_node)]
		if kn.kind == .Alias {
			tid := deref_alias(p.tree, key.key_node)
			if tid != NO_NODE && (p.tree.nodes[int(tid)].kind == .Scalar || p.tree.nodes[int(tid)].kind == .Null) {
				tn := &p.tree.nodes[int(tid)]
				n.key = tn.val
				n.key_tag = tn.tag
				node_set_key_style(n, node_val_style(tn))
				node_set_key_null(n, tn.kind == .Null)
			} else {
				node_set_key_style(n, KEY_STYLE_CONTAINER)
				n.key = ""
			}
		} else if kn.kind == .Scalar || kn.kind == .Null {
			n.key = kn.val
			n.key_tag = kn.tag
			node_set_key_style(n, node_val_style(kn))
			node_set_key_null(n, kn.kind == .Null)
		} else {
			node_set_key_style(n, KEY_STYLE_CONTAINER)
			n.key = ""
		}
		if !add_complex_key(p, id, key.key_node) {
			return NO_NODE, false
		}
	} else {
		node_set_key_style(n, KEY_STYLE_CONTAINER)
		n.key = ""
	}
	return id, true
}

@(private, require_results)
scan_alias_name :: proc(p: ^Parser) -> (name: string, tok_line, tok_col: u32, ok: bool) {
	tok_line = p.line
	tok_col = p_col(p)
	start_off := p.off
	p.off += 1
	name_start := p.off
	for p.off < len(p.src) {
		c := p.src[p.off]
		if is_blank(c) || is_flow(c) {
			break
		}
		if c < 0x80 {
			if !is_valid_ascii_nb(c) || c == 0x7F {
				p_set_error(p, .Syntax, tok_line, tok_col, start_off, "Invalid character")
				return "", 0, 0, false
			}
			p.off += 1
		} else {
			next, vok := p_scan_char_validate(p, p.off)
			if !vok {
				return "", 0, 0, false
			}
			p.off = next
		}
	}
	name = p.src[name_start:p.off]
	if len(name) == 0 {
		p_set_error(p, .Alias, tok_line, tok_col, start_off, "Empty alias name")
		return "", 0, 0, false
	}
	return name, tok_line, tok_col, true
}

@(private, require_results)
finish_block_node_line :: proc(p: ^Parser, consumes: bool) -> bool {
	if consumes {
		return true
	}
	if !check_line_tail(p) {
		p_fail(p, .Syntax, "Unexpected content after node")
		return false
	}
	if p.off < len(p.src) {
		p_consume_break(p)
	}
	return true
}

@(private, require_results)
move_node_into_target :: proc(p: ^Parser, src_id, target: Node_Id) -> Node_Id {
	if target == NO_NODE || src_id == target {
		return src_id
	}
	s := p.tree.nodes[int(src_id)]
	d := &p.tree.nodes[int(target)]
	d.kind = s.kind
	d.val = s.val
	d.tag = s.tag
	d.anchor = s.anchor
	d.style_bits = (d.style_bits & 0x78) | (s.style_bits & 0x87)
	d.alias_target = s.alias_target
	d.first_child = s.first_child
	d.last_child = s.last_child
	if s.first_child != NO_NODE {
		for ch := s.first_child; ch != NO_NODE; ch = p.tree.nodes[int(ch)].next_sibling {
			p.tree.nodes[int(ch)].parent = target
		}
	}
	p.tree.nodes[int(src_id)].first_child = NO_NODE
	p.tree.nodes[int(src_id)].last_child = NO_NODE
	p.tree.nodes[int(src_id)].next_sibling = NO_NODE
	return target
}

@(private, require_results)
block_key_error :: proc(p: ^Parser, ctx: Node_Ctx, tok_line: u32) -> bool {
	if ctx.tab_before_token {
		p_fail(p, .Indent, "Tab used as indentation")
		return false
	}
	if ctx.inline_line != 0 && tok_line == ctx.inline_line {
		p_fail(p, .Syntax, "Mapping values are not allowed here")
		return false
	}
	return true
}

@(private, require_results)
props_on_line :: proc(props: Props, line: u32) -> bool {
	if props.has_anchor && props.anchor_line == line { return true }
	if props.has_anchor2 && props.anchor2_line == line { return true }
	if props.has_tag && props.tag_line == line { return true }
	if props.has_tag2 && props.tag2_line == line { return true }
	return false
}

@(private, require_results)
parse_block_quoted :: proc(
	p: ^Parser,
	ctx: Node_Ctx,
	target: Node_Id,
	props: Props,
	single: bool,
) -> (Node_Id, bool, bool) {
	tok_line := p.line
	tok_col := p_col(p)
	res, rok := scan_quoted_scalar(p, single, ctx.parent_indent)
	if !rok {
		return NO_NODE, false, false
	}
	p_skip_inline_ws(p)
	has_colon := false
	if is_block_colon_at(p.src, p.off) {
		if p.line != tok_line {
			p_fail(p, .Syntax, "Multiline scalar cannot be used as a mapping key")
			return NO_NODE, false, false
		}
		has_colon = true
	}
	if has_colon {
		if !block_key_error(p, ctx, tok_line) {
			return NO_NODE, false, false
		}
		outer, inner, sok := split_props_by_line(p, props, tok_line)
		if !sok {
			return NO_NODE, false, false
		}
		key, kok := make_simple_key(p, res.text, res.style, inner, tok_line, tok_col)
		if !kok {
			return NO_NODE, false, false
		}
		map_indent := props.line_first_off - p.line_start
		map_id, ok := parse_block_map_with_first_key(p, ctx, target, outer, key, map_indent)
		return map_id, true, ok
	}
	id, fok := fill_scalar_node(p, target, res.text, res.style, props, tok_line, tok_col)
	if !fok {
		return NO_NODE, false, false
	}
	return id, false, true
}

@(private, require_results)
parse_block_plain :: proc(
	p: ^Parser,
	ctx: Node_Ctx,
	target: Node_Id,
	props: Props,
) -> (Node_Id, bool, bool) {
	tok_line := p.line
	tok_col := p_col(p)
	res, rok := scan_plain_scalar(p, false, ctx.parent_indent)
	if !rok {
		return NO_NODE, false, false
	}
	has_colon := false
	if is_block_colon_at(p.src, p.off) {
		if p.line != tok_line {
			p_fail(p, .Syntax, "Multiline scalar cannot be used as a mapping key")
			return NO_NODE, false, false
		}
		has_colon = true
	}
	if has_colon {
		if !block_key_error(p, ctx, tok_line) {
			return NO_NODE, false, false
		}
		outer, inner, sok := split_props_by_line(p, props, tok_line)
		if !sok {
			return NO_NODE, false, false
		}
		key, kok := make_simple_key(p, res.text, res.style, inner, tok_line, tok_col)
		if !kok {
			return NO_NODE, false, false
		}
		map_indent := props.line_first_off - p.line_start
		map_id, ok := parse_block_map_with_first_key(p, ctx, target, outer, key, map_indent)
		return map_id, true, ok
	}
	id, fok := fill_scalar_node(p, target, res.text, res.style, props, tok_line, tok_col)
	if !fok {
		return NO_NODE, false, false
	}
	return id, false, true
}

@(private, require_results)
parse_block_flow :: proc(
	p: ^Parser,
	ctx: Node_Ctx,
	target: Node_Id,
	props: Props,
) -> (Node_Id, bool, bool) {
	tok_line := p.line
	tok_col := p_col(p)
	fid, fok := parse_flow_into(p, NO_NODE, ctx.parent_indent)
	if !fok {
		return NO_NODE, false, false
	}
	p_skip_inline_ws(p)
	has_colon := false
	if is_block_colon_at(p.src, p.off) {
		if p.line != tok_line {
			p_fail(p, .Syntax, "Multiline flow key is invalid")
			return NO_NODE, false, false
		}
		has_colon = true
	}
	if has_colon {
		if !block_key_error(p, ctx, tok_line) {
			return NO_NODE, false, false
		}
		outer, inner, sok := split_props_by_line(p, props, tok_line)
		if !sok {
			return NO_NODE, false, false
		}
		fn := &p.tree.nodes[int(fid)]
		fn.tag = inner.tag
		fn.anchor = inner.anchor
		if !register_node_anchor(p, fid, inner) {
			return NO_NODE, false, false
		}
		key := Key_Info{simple = false, key_node = fid, style = .Plain, line = tok_line, col = tok_col}
		map_indent := props.line_first_off - p.line_start
		map_id, ok := parse_block_map_with_first_key(p, ctx, target, outer, key, map_indent)
		return map_id, true, ok
	}
	fn := &p.tree.nodes[int(fid)]
	fn.tag = props.tag
	fn.anchor = props.anchor
	id := move_node_into_target(p, fid, target)
	if !register_node_anchor(p, id, props) {
		return NO_NODE, false, false
	}
	return id, false, true
}

@(private, require_results)
parse_block_alias :: proc(
	p: ^Parser,
	ctx: Node_Ctx,
	target: Node_Id,
	props: Props,
) -> (Node_Id, bool, bool) {
	alias_off := p.off
	name, tok_line, tok_col, nok := scan_alias_name(p)
	if !nok {
		return NO_NODE, false, false
	}
	target_id, found := anchor_set_lookup(&p.anchors, name)
	if !found || target_id == NO_NODE {
		p_set_error(p, .Alias, tok_line, tok_col, alias_off, "Undefined alias")
		return NO_NODE, false, false
	}
	p.doc_has_alias = true
	p_skip_inline_ws(p)
	has_colon := false
	if is_block_colon_at(p.src, p.off) {
		if p.line != tok_line {
			p_fail(p, .Syntax, "Multiline alias key is invalid")
			return NO_NODE, false, false
		}
		has_colon = true
	}
	if has_colon {
		if !block_key_error(p, ctx, tok_line) {
			return NO_NODE, false, false
		}
		outer, inner, sok := split_props_by_line(p, props, tok_line)
		if !sok {
			return NO_NODE, false, false
		}
		if inner.has_anchor || inner.has_tag {
			p_fail(p, .Syntax, "Alias node cannot have properties")
			return NO_NODE, false, false
		}
		fid := tree_new_node(p, .Alias, .Plain, tok_line, tok_col)
		if fid == NO_NODE {
			return NO_NODE, false, false
		}
		fn := &p.tree.nodes[int(fid)]
		fn.val = name
		fn.anchor = name
		fn.alias_target = target_id
		key := Key_Info{simple = false, key_node = fid, text = name, style = .Plain, line = tok_line, col = tok_col}
		map_indent := props.line_first_off - p.line_start
		map_id, ok := parse_block_map_with_first_key(p, ctx, target, outer, key, map_indent)
		return map_id, true, ok
	}
	if props.has_anchor || props.has_tag {
		p_fail(p, .Syntax, "Alias node cannot have properties")
		return NO_NODE, false, false
	}
	id := target
	if id == NO_NODE {
		id = tree_new_node(p, .Alias, .Plain, tok_line, tok_col)
		if id == NO_NODE {
			return NO_NODE, false, false
		}
	}
	an := &p.tree.nodes[int(id)]
	an.kind = .Alias
	an.val = name
	an.anchor = name
	an.tag = ""
	an.alias_target = target_id
	node_set_val_style(an, .Plain)
	coll_set_flow(an, false)
	an.first_child = NO_NODE
	an.last_child = NO_NODE
	return id, false, true
}

@(private, require_results)
parse_block_block_scalar :: proc(
	p: ^Parser,
	ctx: Node_Ctx,
	target: Node_Id,
	props: Props,
	literal: bool,
) -> (Node_Id, bool, bool) {
	tok_line := p.line
	tok_col := p_col(p)
	res, sok := scan_block_scalar(p, literal, ctx.parent_indent)
	if !sok {
		return NO_NODE, false, false
	}
	id, fok := fill_scalar_node(p, target, res.text, res.style, props, tok_line, tok_col)
	if !fok {
		return NO_NODE, false, false
	}
	return id, true, true
}

@(private, require_results)
parse_block_fast :: proc(
	p: ^Parser,
	ctx: Node_Ctx,
	target: Node_Id,
) -> (id: Node_Id, consumes: bool, ok: bool, handled: bool) {
	if ctx.flow || p.off >= len(p.src) || !fast_plain_start(p.src[p.off]) {
		return NO_NODE, false, false, false
	}
	fs, can := scan_plain_line_fast(p, p.off, ctx.parent_indent)
	if !can {
		return NO_NODE, false, false, false
	}
	start_off := p.off
	tok_line := p.line
	tok_col := p_col(p)
	if fs.stopped_colon {
		if !block_key_error(p, ctx, tok_line) {
			return NO_NODE, false, false, true
		}
		key := Key_Info{
			simple  = true,
			text    = fs.text,
			style   = .Plain,
			is_null = is_core_null(fs.text),
			line    = tok_line,
			col     = tok_col,
		}
		p.off = fs.stop_off
		map_indent := start_off - p.line_start
		map_id, mok := parse_block_map_with_first_key(p, ctx, target, {}, key, map_indent)
		return map_id, true, mok, true
	}
	p.off = fs.stop_off
	sid, fok := fast_fill_scalar_node(p, target, fs.text, tok_line, tok_col)
	return sid, false, fok, true
}

@(private, require_results)
parse_block_seq_start :: proc(
	p: ^Parser,
	ctx: Node_Ctx,
	target: Node_Id,
	props: Props,
) -> (Node_Id, bool, bool) {
	if ctx.tab_before_token {
		p_fail(p, .Indent, "Tab used as indentation")
		return NO_NODE, false, false
	}
	if ctx.inline_line != 0 && p.line == ctx.inline_line {
		p_fail(p, .Syntax, "Block sequence not allowed here")
		return NO_NODE, false, false
	}
	if props_on_line(props, p.line) {
		p_fail(p, .Syntax, "Block sequence not allowed after node properties")
		return NO_NODE, false, false
	}
	if !validate_props_single(p, props) || !enter_depth(p) {
		return NO_NODE, false, false
	}
	defer leave_depth(p)
	seq_id, sok := prepare_container_node(p, target, .Seq, false, props, p.line, p_col(p))
	if !sok {
		return NO_NODE, false, false
	}
	indent := p.off - p.line_start
	ok := parse_block_seq(p, ctx, seq_id, indent)
	return seq_id, true, ok
}

@(private, require_results)
parse_block_props_colon_key :: proc(
	p: ^Parser,
	ctx: Node_Ctx,
	target: Node_Id,
	props: Props,
) -> (Node_Id, bool, bool) {
	outer, inner, sok := split_props_by_line(p, props, p.line)
	if !sok {
		return NO_NODE, false, false
	}
	key, kok := make_simple_key(p, "", .Plain, inner, p.line, p_col(p))
	if !kok {
		return NO_NODE, false, false
	}
	map_indent := props.line_first_off - p.line_start
	map_id, ok := parse_block_map_with_first_key(p, ctx, target, outer, key, map_indent)
	return map_id, true, ok
}

@(private, require_results)
parse_block_map_indicator :: proc(
	p: ^Parser,
	ctx: Node_Ctx,
	target: Node_Id,
	props: Props,
) -> (Node_Id, bool, bool) {
	if ctx.tab_before_token {
		p_fail(p, .Indent, "Tab used as indentation")
		return NO_NODE, false, false
	}
	if ctx.inline_line != 0 && p.line == ctx.inline_line {
		p_fail(p, .Syntax, "Block mapping not allowed here")
		return NO_NODE, false, false
	}
	if props_on_line(props, p.line) {
		p_fail(p, .Syntax, "Block mapping not allowed after node properties")
		return NO_NODE, false, false
	}
	if !validate_props_single(p, props) || !enter_depth(p) {
		return NO_NODE, false, false
	}
	defer leave_depth(p)
	map_id, mok := prepare_container_node(p, target, .Map, false, props, p.line, p_col(p))
	if !mok {
		return NO_NODE, false, false
	}
	indent := p.off - p.line_start
	ok := parse_block_map_entries(p, ctx, map_id, indent)
	return map_id, true, ok
}

@(private, require_results)
parse_block_value_dispatch :: proc(
	p: ^Parser,
	ctx: Node_Ctx,
	target: Node_Id,
	props: Props,
	c: u8,
) -> (Node_Id, bool, bool) {
	switch c {
	case '\'', '"':
		return parse_block_quoted(p, ctx, target, props, c == '\'')
	case '[', '{':
		return parse_block_flow(p, ctx, target, props)
	case '*':
		return parse_block_alias(p, ctx, target, props)
	case '|':
		return parse_block_block_scalar(p, ctx, target, props, true)
	case '>':
		return parse_block_block_scalar(p, ctx, target, props, false)
	}
	if is_indicator(c) && c != '-' && c != '?' && c != ':' {
		p_fail(p, .Syntax, "Invalid character")
		return NO_NODE, false, false
	}
	return parse_block_plain(p, ctx, target, props)
}

@(private, require_results)
parse_block_slow_into :: proc(
	p: ^Parser,
	ctx: Node_Ctx,
	target: Node_Id,
) -> (Node_Id, bool, bool) {
	start_line := p.line
	start_col := p_col(p)
	props, has_content, pok := parse_block_props(p, ctx)
	if !pok {
		return NO_NODE, false, false
	}
	if !has_content {
		id, fok := fill_scalar_node(p, target, "", .Plain, props, start_line, start_col)
		return id, false, fok
	}
	if is_block_entry_at(p.src, p.off) {
		return parse_block_seq_start(p, ctx, target, props)
	}
	if is_indicator_blank_at(p.src, p.off, ':') && (props.has_anchor || props.has_tag || props.has_anchor2 || props.has_tag2) {
		return parse_block_props_colon_key(p, ctx, target, props)
	}
	if is_indicator_blank_at(p.src, p.off, '?') || is_indicator_blank_at(p.src, p.off, ':') {
		return parse_block_map_indicator(p, ctx, target, props)
	}
	return parse_block_value_dispatch(p, ctx, target, props, p.src[p.off])
}

@(private, require_results)
parse_block_into :: proc(
	p: ^Parser,
	ctx: Node_Ctx,
	target: Node_Id,
) -> (Node_Id, bool, bool) {
	if fid, consumes, fok, handled := parse_block_fast(p, ctx, target); handled {
		return fid, consumes, fok
	}
	return parse_block_slow_into(p, ctx, target)
}
