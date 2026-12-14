// Block sequence parser: dash entries, nested/indentless sequences, compact items.
package yaml

@(private, require_results)
parse_block_seq :: proc(
	p: ^Parser,
	ctx: Node_Ctx,
	seq_id: Node_Id,
	seq_indent: int,
) -> bool {
	for {
		dash_line := p.line
		dash_col := p_col(p)
		p.off += 1
		tab_before := p_skip_inline_ws_tab(p)
		var_item: Node_Id
		if p_eof(p) || is_break(p.src[p.off]) || p.src[p.off] == '#' {
			if p.off < len(p.src) && p.src[p.off] == '#' {
				if !scan_comment(p) {
					return false
				}
			}
			if p.off < len(p.src) {
				p_consume_break(p)
			}
			ind2, has2, ok2 := next_top_content(p, seq_indent)
			if !ok2 {
				return false
			}
			if has2 && ind2 > seq_indent && !(ind2 == 0 && (is_doc_start_at(p.src, p.off) || is_doc_end_at(p.src, p.off))) {
				ctx_item := Node_Ctx{flow = false, parent_indent = seq_indent, line_indent = ind2, root = false}
				id, consumes, iok := parse_block_into(p, ctx_item, NO_NODE)
				if !iok {
					return false
				}
				var_item = id
				if !finish_block_node_line(p, consumes) {
					return false
				}
			} else {
				var_item = tree_new_node(p, .Null, .Plain, dash_line, dash_col)
				if var_item == NO_NODE {
					return false
				}
			}
		} else {
			ctx_item := Node_Ctx{
				flow             = false,
				parent_indent    = seq_indent,
				line_indent      = p.off - p.line_start,
				root             = false,
				tab_before_token = tab_before,
			}
			id, consumes, iok := parse_block_into(p, ctx_item, NO_NODE)
			if !iok {
				return false
			}
			var_item = id
			if !finish_block_node_line(p, consumes) {
				return false
			}
		}
		attach_child(p, seq_id, var_item)
		ind, has, pok := next_top_content(p, seq_indent)
		if !pok {
			return false
		}
		if !has {
			return true
		}
		if ind == 0 && (is_doc_start_at(p.src, p.off) || is_doc_end_at(p.src, p.off) || p.src[p.off] == '%') {
			return true
		}
		if ind < seq_indent {
			return true
		}
		if ind > seq_indent {
			p_fail(p, .Indent, "Invalid indentation in sequence")
			return false
		}
		if !is_block_entry_at(p.src, p.off) {
			if ctx.indentless_ok {
				return true
			}
			p_fail(p, .Syntax, "Expected block sequence entry")
			return false
		}
	}
	return true
}
