// Format-preserving single-value YAML editor: replaces only the target scalar
// value span addressed by a dotted key path while keeping all surrounding
// comments, anchors, key ordering, and CRLF line endings untouched.
package yaml

import "base:runtime"

@(private, require_results)
edit_split_next :: proc(path: string, pos: int) -> (comp: string, next_pos: int, ok: bool) {
	if pos >= len(path) {
		return "", pos, false
	}
	p := pos
	for p < len(path) && is_white(path[p]) {
		p += 1
	}
	quoted := false
	qchar := u8(0)
	start := p
	for p < len(path) {
		c := path[p]
		if !quoted && (c == '\'' || c == '"') {
			quoted = true
			qchar = c
		} else if quoted && c == qchar {
			quoted = false
		} else if !quoted && c == '.' {
			break
		}
		p += 1
	}
	if quoted {
		return "", pos, false
	}
	end := p
	for end > start && is_white(path[end - 1]) {
		end -= 1
	}
	seg := path[start:end]
	if len(seg) >= 2 && ((seg[0] == '"' && seg[len(seg) - 1] == '"') || (seg[0] == '\'' && seg[len(seg) - 1] == '\'')) {
		seg = seg[1 : len(seg) - 1]
	}
	next_pos = p + 1 if (p < len(path) && path[p] == '.') else p
	return seg, next_pos, len(seg) > 0 || (end > start)
}

@(private, require_results)
edit_find_pair :: proc(doc: ^Document, keypath: string, alloc: runtime.Allocator) -> (key_node, val_node: ^Node, ok: bool) {
	cur := doc.root
	pos := 0
	for {
		comp, next_pos, sok := edit_split_next(keypath, pos)
		if !sok || cur == nil || cur.kind != .Map {
			return nil, nil, false
		}
		matched_k: ^Node
		matched_v: ^Node
		for pair in cur.map_pairs {
			if pair.key == nil || pair.key.kind != .Scalar {
				continue
			}
			ks, dok := scalar_string(doc, pair.key, alloc)
			if dok && ks == comp {
				delete(ks, alloc)
				matched_k = pair.key
				matched_v = pair.val
				break
			}
			if dok {
				delete(ks, alloc)
			}
		}
		if matched_v == nil {
			return nil, nil, false
		}
		if next_pos >= len(keypath) {
			return matched_k, matched_v, true
		}
		cur = matched_v
		pos = next_pos
	}
}

@(private, require_results)
line_start_offset :: proc(src: string, target_line: u32) -> (off: int, ok: bool) {
	if target_line <= 1 {
		return 0, true
	}
	cur_line := u32(1)
	for i := 0; i < len(src); i += 1 {
		if src[i] == '\n' {
			cur_line += 1
			if cur_line == target_line {
				return i + 1, true
			}
		}
	}
	return 0, false
}

@(private, require_results)
find_colon_after_key :: proc(src: string, key_node: ^Node) -> (after_colon: int, ok: bool) {
	start := int(key_node.span.off + key_node.span.len)
	if key_node.style == .Single || key_node.style == .Double {
		if start < len(src) {
			start += 1
		}
	}
	p := start
	for p < len(src) && src[p] != '\n' {
		if src[p] == ':' {
			return p + 1, true
		}
		p += 1
	}
	return 0, false
}

@(private, require_results)
compute_edit_span :: proc(src: string, key_node, val_node: ^Node) -> (vs, ve: int, insert_space, ok: bool) {
	if val_node.kind != .Scalar && val_node.kind != .Null && val_node.kind != .None {
		return 0, 0, false, false
	}
	off := int(val_node.span.off)
	slen := int(val_node.span.len)
	if val_node.style == .Single || val_node.style == .Double {
		vs = off - 1
		ve = off + slen + 1
		if vs < 0 || ve > len(src) || src[vs] != src[ve - 1] {
			return 0, 0, false, false
		}
		return vs, ve, false, true
	}
	if val_node.style == .Literal || val_node.style == .Folded {
		ls, lok := line_start_offset(src, val_node.span.start_line)
		if !lok {
			return 0, 0, false, false
		}
		hdr := ls + int(val_node.span.start_col) - 1
		if hdr < 0 || hdr >= len(src) || (src[hdr] != '|' && src[hdr] != '>') {
			return 0, 0, false, false
		}
		if slen > 0 {
			return hdr, off + slen, false, true
		}
		ep := hdr
		for ep < len(src) && src[ep] != '\n' && src[ep] != '\r' {
			ep += 1
		}
		return hdr, ep, false, true
	}
	if slen > 0 && off + slen <= len(src) {
		return off, off + slen, false, true
	}
	colon_end, cok := find_colon_after_key(src, key_node)
	if !cok {
		return 0, 0, false, false
	}
	return colon_end, colon_end, true, true
}

// edit_scalar replaces the value at keypath inside YAML src with replacement
// while preserving surrounding comments, anchors, ordering, and CRLF.
@(require_results)
edit_scalar :: proc(src, keypath, replacement: string, allocator := context.allocator) -> (string, Error) {
	if len(keypath) == 0 || len(replacement) == 0 {
		return "", Error{code = .Syntax, msg = "empty keypath or replacement"}
	}
	probe_buf, perr := make([]u8, len(replacement) + 4, allocator)
	if perr != nil {
		return "", Error{code = .No_Mem, msg = "out of memory"}
	}
	copy(probe_buf[:3], "k: ")
	copy(probe_buf[3:], replacement)
	probe_buf[3 + len(replacement)] = '\n'
	pdoc, p_err := parse(string(probe_buf), OPTS_DEFAULT, allocator)
	document_destroy(&pdoc)
	delete(probe_buf, allocator)
	if p_err.code != .None {
		return "", p_err
	}

	doc, derr := parse(src, OPTS_DEFAULT, allocator)
	defer document_destroy(&doc)
	if derr.code != .None {
		return "", derr
	}
	key_node, val_node, fok := edit_find_pair(&doc, keypath, allocator)
	if !fok {
		return "", Error{code = .Syntax, msg = "keypath not found"}
	}
	vs, ve, need_sp, sok := compute_edit_span(src, key_node, val_node)
	if !sok {
		return "", Error{code = .Syntax, msg = "target node is not an editable scalar"}
	}

	sp_len := 1 if need_sp else 0
	out_len := vs + sp_len + len(replacement) + (len(src) - ve)
	out, oerr := make([]u8, out_len, allocator)
	if oerr != nil {
		return "", Error{code = .No_Mem, msg = "out of memory"}
	}
	copy(out[:vs], src[:vs])
	w := vs
	if need_sp {
		out[w] = ' '
		w += 1
	}
	copy(out[w : w + len(replacement)], replacement)
	w += len(replacement)
	copy(out[w:], src[ve:])
	out_str := string(out)

	vdoc, verr := parse(out_str, OPTS_DEFAULT, allocator)
	document_destroy(&vdoc)
	if verr.code != .None {
		delete(out, allocator)
		return "", verr
	}
	return out_str, {}
}
