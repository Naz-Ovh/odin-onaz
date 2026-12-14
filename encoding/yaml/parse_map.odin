// Block mapping and sequence parsing: explicit/implicit keys, values, compact collections.
package yaml

@(private, require_results)
parse_explicit_key :: proc(p: ^Parser, ctx: Node_Ctx, map_indent: int) -> (Key_Info, bool, bool) {
	q_line := p.line
	q_col := p_col(p)
	tab_before := p_skip_inline_ws_tab(p)
	has_inline := !p_eof(p) && !is_break(p.src[p.off]) && p.src[p.off] != '#'
	if !has_inline {
		if p.off < len(p.src) && p.src[p.off] == '#' {
			if !scan_comment(p) {
				return {}, false, false
			}
		}
		if p.off < len(p.src) {
			p_consume_break(p)
		}
		ind2, has2, ok2 := next_top_content(p, map_indent)
		if !ok2 {
			return {}, false, false
		}
		indentless_key := has2 && ind2 == map_indent && is_block_entry_at(p.src, p.off)
		if !has2 || (ind2 <= map_indent && !indentless_key) {
			return Key_Info{simple = true, text = "", style = .Plain, is_null = true, line = q_line, col = q_col}, true, true
		}
		// Key content on following line(s).
		ctx_key := Node_Ctx{flow = false, parent_indent = map_indent, line_indent = ind2, indentless_ok = indentless_key, root = false, tab_before_token = tab_before}
		nid, consumes, nok := parse_block_into(p, ctx_key, NO_NODE)
		if !nok {
			return {}, false, false
		}
		if !finish_block_node_line(p, consumes) {
			return {}, false, false
		}
		key := key_from_parsed_node(p, nid)
		return key, true, true
	}
	ctx_key := Node_Ctx{flow = false, parent_indent = map_indent, line_indent = p.off - p.line_start, root = false, tab_before_token = tab_before}
	nid, consumes, nok := parse_block_into(p, ctx_key, NO_NODE)
	if !nok {
		return {}, false, false
	}
	if !finish_block_node_line(p, consumes) {
		return {}, false, false
	}
	key := key_from_parsed_node(p, nid)
	return key, true, true
}

@(private, require_results)
parse_map_key_line :: proc(p: ^Parser, ctx: Node_Ctx, map_indent: int) -> (Key_Info, bool) {
	key_ctx := Node_Ctx{
		flow          = false,
		parent_indent = map_indent - 1,
		line_indent   = p.off - p.line_start,
		indentless_ok = false,
		root          = false,
	}
	props, has_content, pok := parse_block_props(p, key_ctx)
	if !pok {
		return {}, false
	}
	if !has_content {
		p_fail(p, .Syntax, "Expected mapping key")
		return {}, false
	}
	c := p.src[p.off]
	tok_line := p.line
	tok_col := p_col(p)
	if c == '\'' || c == '"' {
		res, rok := scan_quoted_scalar(p, c == '\'', map_indent)
		if !rok {
			return {}, false
		}
		p_skip_inline_ws(p)
		if !is_block_colon_at(p.src, p.off) || p.line != tok_line {
			p_fail(p, .Syntax, "Expected ':' after mapping key")
			return {}, false
		}
		return make_simple_key(p, res.text, res.style, props, tok_line, tok_col)
	}
	if c == '[' || c == '{' {
		fid, fok := parse_flow_into(p, NO_NODE, map_indent)
		if !fok {
			return {}, false
		}
		p_skip_inline_ws(p)
		if !is_block_colon_at(p.src, p.off) || p.line != tok_line {
			p_fail(p, .Syntax, "Expected ':' after mapping key")
			return {}, false
		}
		fn := &p.tree.nodes[int(fid)]
		fn.tag = props.tag
		fn.anchor = props.anchor
		if !register_node_anchor(p, fid, props) {
			return {}, false
		}
		return Key_Info{simple = false, key_node = fid, style = .Plain, line = tok_line, col = tok_col}, true
	}
	if c == '*' {
		if props.has_anchor || props.has_tag || props.has_anchor2 || props.has_tag2 {
			p_fail(p, .Syntax, "Alias node cannot have properties")
			return {}, false
		}
		alias_off := p.off
		name, al_line, al_col, anok := scan_alias_name(p)
		if !anok {
			return {}, false
		}
		tid, found := anchor_set_lookup(&p.anchors, name)
		if !found || tid == NO_NODE {
			p_set_error(p, .Alias, al_line, al_col, alias_off, "Undefined alias")
			return {}, false
		}
		p.doc_has_alias = true
		p_skip_inline_ws(p)
		if !is_block_colon_at(p.src, p.off) || p.line != al_line {
			p_fail(p, .Syntax, "Expected ':' after mapping key")
			return {}, false
		}
		fid := tree_new_node(p, .Alias, .Plain, al_line, al_col)
		if fid == NO_NODE {
			return {}, false
		}
		fn := &p.tree.nodes[int(fid)]
		fn.val = name
		fn.anchor = name
		fn.alias_target = tid
		return Key_Info{simple = false, key_node = fid, text = name, style = .Plain, line = al_line, col = al_col}, true
	}
	if is_block_entry_at(p.src, p.off) || is_indicator_blank_at(p.src, p.off, '|') ||
		c == '|' || c == '>' || (is_indicator(c) && c != '-' && c != '?' && c != ':') {
		p_fail(p, .Syntax, "Expected mapping key")
		return {}, false
	}
	res, rok := scan_plain_scalar(p, false, map_indent)
	if !rok {
		return {}, false
	}
	if !is_block_colon_at(p.src, p.off) || p.line != tok_line {
		p_fail(p, .Syntax, "Expected ':' after mapping key")
		return {}, false
	}
	return make_simple_key(p, res.text, res.style, props, tok_line, tok_col)
}

@(private, require_results)
parse_map_value_after_colon :: proc(
	p: ^Parser,
	ctx: Node_Ctx,
	entry: Node_Id,
	map_indent: int,
	had_tab: bool,
	allow_inline_block: bool,
) -> (bool, bool) {
	colon_line := p.line
	if p.off < len(p.src) && p.src[p.off] == '#' {
		if !scan_comment(p) {
			return false, false
		}
	}
	if p.off < len(p.src) && !is_break(p.src[p.off]) {
		ctx_val := Node_Ctx{
			flow             = false,
			parent_indent    = map_indent,
			line_indent      = p.off - p.line_start,
			indentless_ok    = true,
			root             = false,
			inline_line      = 0 if allow_inline_block else colon_line,
			tab_before_token = had_tab,
		}
		_, consumes, vok := parse_block_into(p, ctx_val, entry)
		if !vok {
			return false, false
		}
		return consumes, true
	}
	if p.off < len(p.src) {
		p_consume_break(p)
	}
	ind2, has2, ok2 := next_top_content(p, map_indent)
	if !ok2 {
		return false, false
	}
	if !has2 {
		return true, true
	}
	if ind2 == 0 && (is_doc_start_at(p.src, p.off) || is_doc_end_at(p.src, p.off) || p.src[p.off] == '%') {
		return true, true
	}
	if ind2 > map_indent {
		ctx_val := Node_Ctx{flow = false, parent_indent = map_indent, line_indent = ind2, indentless_ok = true, root = false}
		_, consumes, vok := parse_block_into(p, ctx_val, entry)
		if !vok {
			return false, false
		}
		return consumes, true
	}
	if ind2 == map_indent && is_block_entry_at(p.src, p.off) {
		ctx_val := Node_Ctx{
			flow          = false,
			parent_indent = map_indent,
			line_indent   = ind2,
			indentless_ok = true,
			root          = false,
		}
		_, consumes, vok := parse_block_into(p, ctx_val, entry)
		if !vok {
			return false, false
		}
		return consumes, true
	}
	return true, true
}

@(private, require_results)
attach_key_entry :: proc(p: ^Parser, ds: ^Dup_Set, map_id: Node_Id, key: Key_Info) -> (Node_Id, bool) {
	entry, eok := create_map_entry(p, key)
	if !eok {
		return NO_NODE, false
	}
	if !dup_check_add(p, ds, entry) {
		return NO_NODE, false
	}
	attach_child(p, map_id, entry)
	return entry, true
}

@(private, require_results)
parse_block_map_with_first_key :: proc(
	p: ^Parser,
	ctx: Node_Ctx,
	target: Node_Id,
	outer_props: Props,
	key: Key_Info,
	map_indent: int,
) -> (Node_Id, bool) {
	if !enter_depth(p) {
		return NO_NODE, false
	}
	defer leave_depth(p)
	if !validate_props_single(p, outer_props) {
		return NO_NODE, false
	}
	map_id, mok := prepare_container_node(p, target, .Map, false, outer_props, key.line, key.col)
	if !mok {
		return NO_NODE, false
	}
	ds: Dup_Set
	defer dup_set_destroy(&ds)
	if !is_block_colon_at(p.src, p.off) {
		p_fail(p, .Syntax, "Expected ':' after mapping key")
		return NO_NODE, false
	}
	p.off += 1
	had_tab := p_skip_inline_ws_tab(p)
	entry, eok := attach_key_entry(p, &ds, map_id, key)
	if !eok {
		return NO_NODE, false
	}
	val_fast := false
	vfs: Fast_Plain
	if p.off < len(p.src) && fast_plain_start(p.src[p.off]) {
		if vfs2, vcan := scan_plain_line_fast(p, p.off, map_indent); vcan && !vfs2.stopped_colon {
			vfs = vfs2
			val_fast = true
		}
	}
	if val_fast {
		p.off = vfs.stop_off
		if _, fok := fast_fill_scalar_node(p, entry, vfs.text, key.line, key.col); !fok {
			return NO_NODE, false
		}
		if !finish_fast_tail(p) {
			return NO_NODE, false
		}
	} else {
		consumes, vok := parse_map_value_after_colon(p, ctx, entry, map_indent, had_tab, false)
		if !vok {
			return NO_NODE, false
		}
		if !finish_block_node_line(p, consumes) {
			return NO_NODE, false
		}
	}
	entries_ctx := ctx
	entries_ctx.tab_before_token = false
	entries_ctx.inline_line = 0
	ok := parse_block_map_entries_inner(p, entries_ctx, map_id, map_indent, &ds)
	return map_id, ok
}

@(private, require_results)
parse_block_map_entries :: proc(
	p: ^Parser,
	ctx: Node_Ctx,
	map_id: Node_Id,
	map_indent: int,
) -> bool {
	ds: Dup_Set
	defer dup_set_destroy(&ds)
	return parse_block_map_entries_inner(p, ctx, map_id, map_indent, &ds)
}

@(private, require_results)
parse_map_fast_entry :: proc(
	p: ^Parser,
	ctx: Node_Ctx,
	map_id: Node_Id,
	map_indent: int,
	ds: ^Dup_Set,
) -> (handled: bool, ok: bool) {
	if !fast_plain_start(p.src[p.off]) {
		return false, true
	}
	fs, can := scan_plain_line_fast(p, p.off, map_indent)
	if !can || !fs.stopped_colon {
		return false, true
	}
	if !block_key_error(p, ctx, p.line) {
		return true, false
	}
	key_line := p.line
	key_col := p_col(p)
	p.off = fs.stop_off + 1
	had_tab_v := p_skip_inline_ws_tab(p)
	if p.off < len(p.src) && fast_plain_start(p.src[p.off]) {
		vfs, vcan := scan_plain_line_fast(p, p.off, map_indent)
		if vcan && !vfs.stopped_colon {
			p.off = vfs.stop_off
			entry := fast_append_map_pair(p, fs.text, vfs.text, key_line, key_col)
			if entry == NO_NODE || !dup_check_add(p, ds, entry) {
				return true, false
			}
			attach_child(p, map_id, entry)
			if !finish_fast_tail(p) {
				return true, false
			}
			return true, true
		}
	}
	entry, eok := fast_create_plain_entry(p, fs.text, key_line, key_col)
	if !eok || !dup_check_add(p, ds, entry) {
		return true, false
	}
	attach_child(p, map_id, entry)
	consumes, svok := parse_map_value_after_colon(p, ctx, entry, map_indent, had_tab_v, false)
	if !svok || !finish_block_node_line(p, consumes) {
		return true, false
	}
	return true, true
}

@(private, require_results)
parse_map_explicit_entry :: proc(
	p: ^Parser,
	ctx: Node_Ctx,
	map_id: Node_Id,
	map_indent: int,
	ds: ^Dup_Set,
) -> bool {
	q_line := p.line
	q_col := p_col(p)
	p.off += 1
	key, kok, qok := parse_explicit_key(p, ctx, map_indent)
	if !kok || !qok {
		return false
	}
	if key.col == 0 {
		key.line = q_line
		key.col = q_col
	}
	ind2, has2, ok2 := next_top_content(p, map_indent)
	if !ok2 {
		return false
	}
	if has2 && ind2 == map_indent && is_block_colon_at(p.src, p.off) {
		p.off += 1
		had_tab_e := p_skip_inline_ws_tab(p)
		entry2, eok := attach_key_entry(p, ds, map_id, key)
		if !eok {
			return false
		}
		consumes, vok := parse_map_value_after_colon(p, ctx, entry2, map_indent, had_tab_e, true)
		if !vok || !finish_block_node_line(p, consumes) {
			return false
		}
		return true
	}
	_, eok := attach_key_entry(p, ds, map_id, key)
	return eok
}

@(private, require_results)
parse_map_empty_colon_entry :: proc(
	p: ^Parser,
	ctx: Node_Ctx,
	map_id: Node_Id,
	map_indent: int,
	ds: ^Dup_Set,
) -> bool {
	colon_line := p.line
	colon_col := p_col(p)
	p.off += 1
	had_tab_c := p_skip_inline_ws_tab(p)
	key, kok := make_simple_key(p, "", .Plain, {}, colon_line, colon_col)
	if !kok {
		return false
	}
	entry, eok := attach_key_entry(p, ds, map_id, key)
	if !eok {
		return false
	}
	consumes, vok := parse_map_value_after_colon(p, ctx, entry, map_indent, had_tab_c, false)
	if !vok || !finish_block_node_line(p, consumes) {
		return false
	}
	return true
}

@(private, require_results)
parse_map_regular_entry :: proc(
	p: ^Parser,
	ctx: Node_Ctx,
	map_id: Node_Id,
	map_indent: int,
	ds: ^Dup_Set,
) -> bool {
	key, kok := parse_map_key_line(p, ctx, map_indent)
	if !kok {
		return false
	}
	p.off += 1
	had_tab_k := p_skip_inline_ws_tab(p)
	entry, eok := attach_key_entry(p, ds, map_id, key)
	if !eok {
		return false
	}
	consumes, vok := parse_map_value_after_colon(p, ctx, entry, map_indent, had_tab_k, false)
	if !vok || !finish_block_node_line(p, consumes) {
		return false
	}
	return true
}

@(private, require_results)
parse_block_map_entries_inner :: proc(
	p: ^Parser,
	ctx: Node_Ctx,
	map_id: Node_Id,
	map_indent: int,
	ds: ^Dup_Set,
) -> bool {
	for {
		ind, has, ok := next_top_content(p, map_indent)
		if !ok {
			return false
		}
		if !has {
			return true
		}
		if ind == 0 && (is_doc_start_at(p.src, p.off) || is_doc_end_at(p.src, p.off) || p.src[p.off] == '%') {
			return true
		}
		if ind < map_indent {
			return true
		}
		if ind > map_indent {
			p_fail(p, .Indent, "Invalid indentation in mapping")
			return false
		}
		if is_block_entry_at(p.src, p.off) {
			p_fail(p, .Syntax, "Block sequence entry not allowed in mapping")
			return false
		}
		if handled, fok := parse_map_fast_entry(p, ctx, map_id, map_indent, ds); handled {
			if !fok {
				return false
			}
			continue
		}
		if is_indicator_blank_at(p.src, p.off, '?') {
			if !parse_map_explicit_entry(p, ctx, map_id, map_indent, ds) {
				return false
			}
			continue
		}
		if is_indicator_blank_at(p.src, p.off, ':') {
			if !parse_map_empty_colon_entry(p, ctx, map_id, map_indent, ds) {
				return false
			}
			continue
		}
		if !parse_map_regular_entry(p, ctx, map_id, map_indent, ds) {
			return false
		}
	}
	return true
}
