// Node properties (&anchor, !tag), block whitespace/gap handling, and
// scalar/container node finalization with explicit-tag validation.
package yaml

Props :: struct {
	anchor:        string,
	tag:           string,
	anchor_line:   u32,
	tag_line:      u32,
	has_anchor:    bool,
	has_tag:       bool,
	anchor2:       string,
	tag2:          string,
	anchor2_line:  u32,
	tag2_line:     u32,
	has_anchor2:   bool,
	has_tag2:      bool,
	line_first_off: int,
}

@(private, require_results)
props_tags_slice :: proc(p: ^Parser) -> []Tag_Directive {
	off := int(p.doc_tags_off)
	cnt := int(p.doc_tag_count)
	if off < 0 || cnt < 0 || off + cnt > len(p.tree.tags) {
		return nil
	}
	return p.tree.tags[off : off + cnt]
}

@(private, require_results)
is_block_colon_at :: proc(src: string, idx: int) -> bool {
	if idx >= len(src) || src[idx] != ':' {
		return false
	}
	if idx + 1 >= len(src) {
		return true
	}
	nx := src[idx + 1]
	return nx == ' ' || nx == '\t' || nx == '\n' || nx == '\r'
}

@(private, require_results)
is_block_entry_at :: proc(src: string, idx: int) -> bool {
	if idx >= len(src) || src[idx] != '-' {
		return false
	}
	if idx + 1 >= len(src) {
		return true
	}
	nx := src[idx + 1]
	return nx == ' ' || nx == '\t' || nx == '\n' || nx == '\r'
}

@(private, require_results)
is_indicator_blank_at :: proc(src: string, idx: int, ind: u8) -> bool {
	if idx >= len(src) || src[idx] != ind {
		return false
	}
	if idx + 1 >= len(src) {
		return true
	}
	nx := src[idx + 1]
	return nx == ' ' || nx == '\t' || nx == '\n' || nx == '\r'
}

@(private, require_results)
validate_tag_handle :: proc(p: ^Parser, tag: string, off: int) -> bool {
	if len(tag) <= 1 || tag[0] != '!' || tag[len(tag) - 1] == '>' || tag[1] == '<' {
		return true
	}
	handle_len := 1
	if len(tag) >= 2 && tag[1] == '!' {
		handle_len = 2
	} else {
		for i in 1 ..< len(tag) {
			if tag[i] == '!' {
				handle_len = i + 1
				break
			}
		}
	}
	if handle_len <= 2 || tag[handle_len - 1] != '!' {
		return true
	}
	handle := tag[:handle_len]
	for td in props_tags_slice(p) {
		if td.handle == handle {
			return true
		}
	}
	p_fail_at(p, .Tag, off, "Undefined tag handle")
	return false
}

@(private, require_results)
scan_anchor_prop :: proc(p: ^Parser, props: ^Props, byte_start: u8) -> bool {
	start_off := p.off
	start_line := p.line
	start_col := p_col(p)
	code: Error_Code = .Anchor if byte_start == '&' else .Alias
	p.off += 1
	name_start := p.off
	for p.off < len(p.src) {
		c := p.src[p.off]
		if is_blank(c) || is_flow(c) {
			break
		}
		if c < 0x80 {
			if !is_valid_ascii_nb(c) || c == 0x7F {
				p_set_error(p, .Syntax, start_line, start_col, start_off, "Invalid character")
				return false
			}
			p.off += 1
		} else {
			next, ok := p_scan_char_validate(p, p.off)
			if !ok {
				return false
			}
			p.off = next
		}
	}
	name := p.src[name_start:p.off]
	if len(name) == 0 {
		msg := "Empty anchor name" if byte_start == '&' else "Empty alias name"
		p_set_error(p, code, start_line, start_col, start_off, msg)
		return false
	}
	if byte_start == '&' {
		if !props.has_anchor {
			props.anchor = name
			props.anchor_line = start_line
			props.has_anchor = true
		} else if !props.has_anchor2 {
			props.anchor2 = name
			props.anchor2_line = start_line
			props.has_anchor2 = true
		} else {
			p_set_error(p, .Anchor, start_line, start_col, start_off, "Node cannot have multiple anchors")
			return false
		}
	}
	return true
}

@(private, require_results)
scan_tag_prop :: proc(p: ^Parser, props: ^Props) -> bool {
	start_off := p.off
	start_line := p.line
	start_col := p_col(p)
	p.off += 1
	if p.off < len(p.src) && p.src[p.off] == '<' {
		p.off += 1
		for p.off < len(p.src) && p.src[p.off] != '>' {
			c := p.src[p.off]
			if is_break(c) {
				p_set_error(p, .Tag, start_line, start_col, start_off, "Unterminated verbatim tag")
				return false
			}
			if c < 0x80 {
				if !is_valid_ascii_nb(c) || c == 0x7F {
					p_set_error(p, .Syntax, start_line, start_col, start_off, "Invalid character")
					return false
				}
				p.off += 1
			} else {
				next, ok := p_scan_char_validate(p, p.off)
				if !ok {
					return false
				}
				p.off = next
			}
		}
		if p_eof(p) || p.src[p.off] != '>' {
			p_set_error(p, .Tag, start_line, start_col, start_off, "Unterminated verbatim tag")
			return false
		}
		p.off += 1
	} else {
		for p.off < len(p.src) {
			c := p.src[p.off]
			if is_blank(c) || is_flow(c) {
				break
			}
			if c < 0x80 {
				if !is_valid_ascii_nb(c) || c == 0x7F {
					p_set_error(p, .Syntax, start_line, start_col, start_off, "Invalid character")
					return false
				}
				p.off += 1
			} else {
				next, ok := p_scan_char_validate(p, p.off)
				if !ok {
					return false
				}
				p.off = next
			}
		}
	}
	tag := p.src[start_off:p.off]
	if !validate_tag_handle(p, tag, start_off) {
		return false
	}
	if !props.has_tag {
		props.tag = tag
		props.tag_line = start_line
		props.has_tag = true
	} else if !props.has_tag2 {
		props.tag2 = tag
		props.tag2_line = start_line
		props.has_tag2 = true
	} else {
		p_set_error(p, .Tag, start_line, start_col, start_off, "Node cannot have multiple tags")
		return false
	}
	return true
}

@(private, require_results)
prop_gap_content_ok :: proc(p: ^Parser, ctx: Node_Ctx, ind: int) -> bool {
	if ind == 0 {
		if is_doc_start_at(p.src, p.off) || is_doc_end_at(p.src, p.off) || p.src[p.off] == '%' {
			return false
		}
	}
	if ctx.root {
		return true
	}
	if ind > ctx.parent_indent {
		return true
	}
	if ctx.indentless_ok && ind == ctx.parent_indent && is_block_entry_at(p.src, p.off) {
		return true
	}
	return false
}

@(private, require_results)
scan_prop_run :: proc(
	p: ^Parser,
	props: ^Props,
) -> (last_off: int, last_line: u32, last_line_start: int, has_any: bool, ok: bool) {
	last_off = p.off
	last_line = p.line
	last_line_start = p.line_start
	p_skip_inline_ws(p)
	for {
		if p_eof(p) {
			break
		}
		c := p.src[p.off]
		if is_break(c) || c == '#' {
			break
		}
		if c == '&' {
			if !scan_anchor_prop(p, props, '&') {
				return 0, 0, 0, has_any, false
			}
		} else if c == '!' {
			if !scan_tag_prop(p, props) {
				return 0, 0, 0, has_any, false
			}
		} else {
			break
		}
		has_any = true
		last_off = p.off
		last_line = p.line
		last_line_start = p.line_start
		p_skip_inline_ws(p)
	}
	return last_off, last_line, last_line_start, has_any, true
}

@(private)
restore_prop_pos :: #force_inline proc(p: ^Parser, off: int, line: u32, line_start: int) {
	p.off = off
	p.line = line
	p.line_start = line_start
}

// parse_block_props scans zero or more node properties on the current line and,
// after properties, across line breaks when the following content belongs to
// this node's indentation scope. Cursor ends at the content token when
// has_content is true; otherwise it is restored to just after the last property
// token so the caller can validate the line tail.
@(private, require_results)
parse_block_props :: proc(p: ^Parser, ctx: Node_Ctx) -> (props: Props, has_content: bool, ok: bool) {
	props = {}
	props.line_first_off = p.off
	last_off, last_line, last_ls, has_any, sok := scan_prop_run(p, &props)
	if !sok {
		return {}, false, false
	}
	if !has_any {
		if !p_eof(p) && !is_break(p.src[p.off]) && p.src[p.off] != '#' {
			return props, true, true
		}
		return props, false, true
	}
	for {
		if p_eof(p) {
			restore_prop_pos(p, last_off, last_line, last_ls)
			return props, false, true
		}
		c := p.src[p.off]
		if c == '#' {
			if !scan_comment(p) {
				return {}, false, false
			}
			c = p.src[p.off] if !p_eof(p) else 0
		}
		if !p_eof(p) && !is_break(c) && c != 0 {
			return props, true, true
		}
		if p_eof(p) {
			restore_prop_pos(p, last_off, last_line, last_ls)
			return props, false, true
		}
		p_consume_break(p)
		ind, has_c, fok := find_content_line(p, ctx.parent_indent)
		if !fok {
			return {}, false, false
		}
		if !has_c || !prop_gap_content_ok(p, ctx, ind) {
			restore_prop_pos(p, last_off, last_line, last_ls)
			return props, false, true
		}
		props.line_first_off = p.off
		l_off, l_line, l_ls, line_had_prop, l_ok := scan_prop_run(p, &props)
		last_off = l_off
		last_line = l_line
		last_ls = l_ls
		if !l_ok {
			return {}, false, false
		}
		if !p_eof(p) && !is_break(p.src[p.off]) && p.src[p.off] != '#' {
			return props, true, true
		}
		if !line_had_prop {
			restore_prop_pos(p, last_off, last_line, last_ls)
			return props, false, true
		}
	}
}

@(private, require_results)
split_props_by_line :: proc(p: ^Parser, props: Props, split_line: u32) -> (outer: Props, inner: Props, ok: bool) {
	if props.has_anchor {
		if props.anchor_line < split_line {
			if outer.has_anchor { p_fail(p, .Anchor, "Node cannot have multiple anchors"); return {}, {}, false }
			outer.anchor = props.anchor
			outer.anchor_line = props.anchor_line
			outer.has_anchor = true
		} else {
			if inner.has_anchor { p_fail(p, .Anchor, "Node cannot have multiple anchors"); return {}, {}, false }
			inner.anchor = props.anchor
			inner.anchor_line = props.anchor_line
			inner.has_anchor = true
		}
	}
	if props.has_anchor2 {
		if props.anchor2_line < split_line {
			if outer.has_anchor { p_fail(p, .Anchor, "Node cannot have multiple anchors"); return {}, {}, false }
			outer.anchor = props.anchor2
			outer.anchor_line = props.anchor2_line
			outer.has_anchor = true
		} else {
			if inner.has_anchor { p_fail(p, .Anchor, "Node cannot have multiple anchors"); return {}, {}, false }
			inner.anchor = props.anchor2
			inner.anchor_line = props.anchor2_line
			inner.has_anchor = true
		}
	}
	if props.has_tag {
		if props.tag_line < split_line {
			if outer.has_tag { p_fail(p, .Tag, "Node cannot have multiple tags"); return {}, {}, false }
			outer.tag = props.tag
			outer.tag_line = props.tag_line
			outer.has_tag = true
		} else {
			if inner.has_tag { p_fail(p, .Tag, "Node cannot have multiple tags"); return {}, {}, false }
			inner.tag = props.tag
			inner.tag_line = props.tag_line
			inner.has_tag = true
		}
	}
	if props.has_tag2 {
		if props.tag2_line < split_line {
			if outer.has_tag { p_fail(p, .Tag, "Node cannot have multiple tags"); return {}, {}, false }
			outer.tag = props.tag2
			outer.tag_line = props.tag2_line
			outer.has_tag = true
		} else {
			if inner.has_tag { p_fail(p, .Tag, "Node cannot have multiple tags"); return {}, {}, false }
			inner.tag = props.tag2
			inner.tag_line = props.tag2_line
			inner.has_tag = true
		}
	}
	outer.line_first_off = props.line_first_off
	inner.line_first_off = props.line_first_off
	return outer, inner, true
}

@(private, require_results)
validate_props_single :: proc(p: ^Parser, props: Props) -> bool {
	if props.has_anchor && props.has_anchor2 {
		p_fail(p, .Anchor, "Node cannot have multiple anchors")
		return false
	}
	if props.has_tag && props.has_tag2 {
		p_fail(p, .Tag, "Node cannot have multiple tags")
		return false
	}
	return true
}

@(private)
register_node_anchor :: proc(p: ^Parser, node: Node_Id, props: Props) -> bool {
	if !props.has_anchor || len(props.anchor) == 0 {
		return true
	}
	if !anchor_set_put(&p.anchors, props.anchor, node) {
		p_fail(p, .No_Mem, "Out of memory")
		return false
	}
	return true
}

// fill_scalar_node writes a scalar value into target (or a new node), validates
// explicit Core Schema tags, classifies plain nulls, and registers its anchor.
@(private, require_results)
fill_scalar_node :: proc(
	p: ^Parser,
	target: Node_Id,
	text: string,
	style: Scalar_Style,
	props: Props,
	line, col: u32,
) -> (Node_Id, bool) {
	if !validate_props_single(p, props) {
		return NO_NODE, false
	}
	ct := resolve_tag_in(props_tags_slice(p), props.tag)
	if ct == .Map || ct == .Seq {
		if style == .Plain && len(text) == 0 {
			id := target
			if id == NO_NODE {
				id = tree_new_node(p, .Seq if ct == .Seq else .Map, .Plain, line, col)
				if id == NO_NODE {
					return NO_NODE, false
				}
			}
			n := &p.tree.nodes[int(id)]
			n.kind = .Seq if ct == .Seq else .Map
			n.val = ""
			n.tag = props.tag
			n.anchor = props.anchor
			node_set_val_style(n, .Plain)
			coll_set_flow(n, true)
			n.first_child = NO_NODE
			n.last_child = NO_NODE
			n.alias_target = NO_NODE
			if !register_node_anchor(p, id, props) {
				return NO_NODE, false
			}
			return id, true
		}
		p_set_error(p, .Tag, line, col, p.off, "Collection tag cannot apply to non-empty scalar")
		return NO_NODE, false
	}
	if ct == .Null || ct == .Bool || ct == .Int || ct == .Float {
		if !validate_core_tagged_scalar(text, ct) {
			p_set_error(p, .Tag, line, col, p.off, "Scalar does not match explicit Core Schema tag")
			return NO_NODE, false
		}
	}
	id := target
	if id == NO_NODE {
		id = tree_new_node(p, .Scalar, style, line, col)
		if id == NO_NODE {
			return NO_NODE, false
		}
	}
	n := &p.tree.nodes[int(id)]
	kind := Node_Kind.Scalar
	if ct == .None && style == .Plain && is_core_null(text) {
		kind = .Null
	}
	n.kind = kind
	node_set_val_style(n, style)
	n.val = text
	n.tag = props.tag
	n.anchor = props.anchor
	n.alias_target = NO_NODE
	if !register_node_anchor(p, id, props) {
		return NO_NODE, false
	}
	return id, true
}

// prepare_container_node initializes a Seq/Map node, preserving any key fields
// already present on a mapping entry target.
@(private, require_results)
prepare_container_node :: proc(
	p: ^Parser,
	target: Node_Id,
	kind: Node_Kind,
	flow: bool,
	props: Props,
	line, col: u32,
) -> (Node_Id, bool) {
	if !validate_props_single(p, props) {
		return NO_NODE, false
	}
	id := target
	if id == NO_NODE {
		id = tree_new_node(p, kind, .Plain, line, col)
		if id == NO_NODE {
			return NO_NODE, false
		}
	}
	n := &p.tree.nodes[int(id)]
	n.kind = kind
	n.val = ""
	n.tag = props.tag
	n.anchor = props.anchor
	node_set_val_style(n, .Plain)
	coll_set_flow(n, flow)
	n.first_child = NO_NODE
	n.last_child = NO_NODE
	n.alias_target = NO_NODE
	if !register_node_anchor(p, id, props) {
		return NO_NODE, false
	}
	return id, true
}
