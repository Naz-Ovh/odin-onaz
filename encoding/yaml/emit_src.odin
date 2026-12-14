// Source and tree heuristics for the canonical (reference-compatible) emitter.
package yaml

import "core:bytes"

@(private, require_results)
emit_source_has_tab :: proc(src: string) -> bool {
	if len(src) == 0 {
		return false
	}
	return bytes.index_byte(transmute([]u8)src, '\t') >= 0
}

@(private, require_results)
emit_source_has_structural_tabs :: proc(src: string) -> bool {
	in_leading_ws := true
	in_block_scalar := false
	in_quoted := false
	quote_char := u8(0)
	block_indent, cur_indent: int

	for k := 0; k < len(src); k += 1 {
		c := src[k]
		if !in_block_scalar {
			if !in_quoted && (c == '"' || c == '\'') {
				in_quoted = true
				quote_char = c
				in_leading_ws = false
				continue
			} else if in_quoted && c == quote_char {
				if quote_char == '"' && k > 0 && src[k - 1] == '\\' {
					continue
				}
				in_quoted = false
				continue
			}
		}
		if in_quoted || c == '\n' {
			if c == '\n' {
				in_leading_ws = true
				cur_indent = 0
			} else {
				in_leading_ws = false
			}
			continue
		}
		if in_leading_ws {
			if c == ' ' {
				cur_indent += 1
			} else if c == '\t' {
				if !in_block_scalar || cur_indent < block_indent {
					return true
				}
				cur_indent += 1
			} else {
				if in_block_scalar && cur_indent < block_indent {
					in_block_scalar = false
				}
				in_leading_ws = false
			}
			continue
		}
		if (c == '|' || c == '>') && k + 1 < len(src) {
			for j in (k + 1) ..< len(src) {
				if src[j] == '\n' {
					in_block_scalar = true
					block_indent = 0
					for m in (j + 1) ..< len(src) {
						if src[m] == ' ' {
							block_indent += 1
						} else if src[m] == '\n' {
							block_indent = 0
						} else {
							break
						}
					}
					break
				}
				if src[j] != ' ' && src[j] != '+' && src[j] != '-' && !is_digit(src[j]) {
					break
				}
			}
		}
	}
	return false
}

@(private, require_results)
emit_source_has_folding_tabs :: proc(src: string) -> bool {
	in_single := false
	in_double := false
	after_nl := false
	i := 0
	for i < len(src) {
		c := src[i]
		if in_double {
			if c == '\\' && i + 1 < len(src) {
				i += 2
				after_nl = false
				continue
			}
			if c == '"' {
				in_double = false
				after_nl = false
				i += 1
				continue
			}
			if c == '\n' || c == '\r' {
				after_nl = true
			} else if after_nl {
				if c == ' ' || c == '\r' {
					i += 1
					continue
				}
				if c == '\t' {
					return true
				}
				after_nl = false
			}
			i += 1
			continue
		}
		if in_single {
			if c == '\'' && i + 1 < len(src) && src[i + 1] == '\'' {
				i += 2
				continue
			}
			if c == '\'' {
				in_single = false
			}
			i += 1
			continue
		}
		if c == '\'' {
			in_single = true
		} else if c == '"' {
			in_double = true
			after_nl = false
		} else if c == '#' {
			for i < len(src) && src[i] != '\n' {
				i += 1
			}
			continue
		}
		i += 1
	}
	return false
}

@(private, require_results)
emit_source_skip_yaml_directive :: proc(src: string) -> bool {
	for j in 0 ..< len(src) {
		if src[j] == '\t' {
			return true
		}
		if j + 2 < len(src) && src[j : j + 3] == "---" {
			return false
		}
	}
	return false
}

@(private, require_results)
emit_orig_chomp_is_keep :: proc(t: ^Tree, n: ^Node) -> (keep: bool, known: bool) {
	if t == nil || len(t.src) == 0 || n == nil || n.line == 0 {
		return false, false
	}
	target := int(n.line)
	line := 1
	i := 0
	for i < len(t.src) && line < target {
		c := t.src[i]
		if c == '\r' {
			i += 1
			if i < len(t.src) && t.src[i] == '\n' {
				i += 1
			}
			line += 1
		} else if c == '\n' {
			i += 1
			line += 1
		} else {
			i += 1
		}
	}
	if line != target {
		return false, false
	}
	off := i + int(n.col) - 1
	if off < 0 || off >= len(t.src) {
		return false, false
	}
	if t.src[off] != '|' && t.src[off] != '>' {
		return false, false
	}
	j := off + 1
	for j < len(t.src) {
		c := t.src[j]
		if c == '\n' || c == '\r' || c == '#' {
			break
		}
		if c == '+' {
			return true, true
		}
		if c == '-' {
			return false, true
		}
		j += 1
	}
	return false, true
}

@(private, require_results)
emit_node_effective_keep :: proc(t: ^Tree, n: ^Node) -> bool {
	keep, known := emit_orig_chomp_is_keep(t, n)
	if known {
		return keep
	}
	trailing := emit_trailing_breaks(n.val)
	clen := len(n.val) - trailing
	return trailing >= 2 || (clen == 0 && trailing >= 1)
}

@(private, require_results)
emit_node_val_needs_block_conversion :: proc(t: ^Tree, n: ^Node) -> bool {
	st := node_val_style(n)
	if st != .Literal && st != .Folded {
		return false
	}
	if emit_node_effective_keep(t, n) {
		return false
	}
	s := n.val
	cl := len(s)
	for cl > 0 && s[cl - 1] == '\n' {
		cl -= 1
	}
	return cl > 0 && is_white(s[cl - 1])
}

@(private, require_results)
emit_tree_has_block_tabs :: proc(t: ^Tree, id: Node_Id) -> bool {
	if !node_ok(t, id) {
		return false
	}
	n := &t.nodes[int(id)]
	switch n.kind {
	case .Null, .Alias:
		return false
	case .Scalar:
		st := node_val_style(n)
		if (st == .Literal || st == .Folded) && emit_text_has_tab(n.val) {
			return true
		}
	case .Seq, .Map:
		for ch := n.first_child; ch != NO_NODE; ch = t.nodes[int(ch)].next_sibling {
			side := complex_key_for(t, ch)
			if side != NO_NODE && emit_tree_has_block_tabs(t, side) {
				return true
			}
			if emit_tree_has_block_tabs(t, ch) {
				return true
			}
		}
	}
	return false
}

@(private, require_results)
emit_text_has_tab :: proc(s: string) -> bool {
	for i in 0 ..< len(s) {
		if s[i] == '\t' {
			return true
		}
	}
	return false
}

@(private, require_results)
emit_tree_needs_block_conversion :: proc(t: ^Tree, id: Node_Id) -> bool {
	if !node_ok(t, id) {
		return false
	}
	n := &t.nodes[int(id)]
	switch n.kind {
	case .Null, .Alias:
		return false
	case .Scalar:
		if emit_node_val_needs_block_conversion(t, n) {
			return true
		}
	case .Seq, .Map:
		for ch := n.first_child; ch != NO_NODE; ch = t.nodes[int(ch)].next_sibling {
			side := complex_key_for(t, ch)
			if side != NO_NODE && emit_tree_needs_block_conversion(t, side) {
				return true
			}
			if emit_tree_needs_block_conversion(t, ch) {
				return true
			}
		}
	}
	return false
}
