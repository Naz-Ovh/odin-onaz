// Format-preserving single-value YAML editor: replaces only the target scalar
// value span addressed by a dotted key path while keeping all surrounding
// comments, indentation, quoting, flow layout, and CRLF line endings untouched.
package yaml

import "base:runtime"

Edit_Target :: struct {
	id:          Node_Id,
	parent:      Node_Id,
	parent_kind: Node_Kind,
	flow:        bool,
}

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
edit_parse_index :: proc(text: string) -> (idx: u64, ok: bool) {
	if len(text) == 0 {
		return 0, false
	}
	v: u64 = 0
	for i in 0 ..< len(text) {
		c := text[i]
		if c < '0' || c > '9' {
			return 0, false
		}
		d := u64(c - '0')
		if v > (max(u64) - d) / 10 {
			return 0, false
		}
		v = v * 10 + d
	}
	return v, true
}

@(private, require_results)
edit_find_target :: proc(tree: ^Tree, keypath: string) -> (target: Edit_Target, err: Error) {
	cur := doc_root(tree, 0)
	if cur == NO_NODE {
		return {}, Error{code = .Syntax, msg = "keypath not found"}
	}
	pos := 0
	in_flow := false
	for {
		comp, next_pos, sok := edit_split_next(keypath, pos)
		if !sok {
			return {}, Error{code = .Syntax, msg = "keypath not found"}
		}
		kind := node_kind(tree, cur)
		if kind != .Map && kind != .Seq {
			return {}, Error{code = .Syntax, msg = "keypath not found"}
		}
		cur_flow := in_flow || coll_is_flow(&tree.nodes[int(cur)])
		matched := NO_NODE
		if kind == .Map {
			for ch := first_child(tree, cur); ch != NO_NODE; ch = next_sibling(tree, ch) {
				if key_text(tree, ch) == comp {
					matched = ch
					break
				}
			}
			if matched == NO_NODE {
				return {}, Error{code = .Syntax, msg = "keypath not found"}
			}
		} else {
			idx, iok := edit_parse_index(comp)
			count := u64(child_count(tree, cur))
			if !iok || idx >= count {
				return {}, Error{code = .Syntax, msg = "sequence index out of range"}
			}
			ch := first_child(tree, cur)
			for _ in 0 ..< int(idx) {
				ch = next_sibling(tree, ch)
			}
			matched = ch
		}
		if matched == NO_NODE {
			return {}, Error{code = .Syntax, msg = "keypath not found"}
		}
		if next_pos >= len(keypath) {
			return Edit_Target{id = matched, parent = cur, parent_kind = kind, flow = cur_flow}, {}
		}
		cur = matched
		in_flow = cur_flow
		pos = next_pos
	}
}

@(private, require_results)
edit_validate_replacement :: proc(replacement: string, allocator: runtime.Allocator) -> Error {
	probe, perr := make([]u8, len(replacement) + 4, allocator)
	if perr != nil {
		return Error{code = .No_Mem, msg = "out of memory"}
	}
	defer delete(probe, allocator)
	copy(probe[:3], "k: ")
	copy(probe[3:], replacement)
	probe[3 + len(replacement)] = '\n'
	tree, err := parse(string(probe), OPTS_DEFAULT, allocator)
	defer tree_destroy(&tree)
	if err.code != .None {
		return err
	}
	if doc_count(&tree) != 1 {
		return Error{code = .Syntax, msg = "replacement must be a single scalar or flow node"}
	}
	root := doc_root(&tree, 0)
	if node_kind(&tree, root) != .Map || child_count(&tree, root) != 1 {
		return Error{code = .Syntax, msg = "replacement must be a single scalar or flow node"}
	}
	entry := first_child(&tree, root)
	if entry == NO_NODE {
		return Error{code = .Syntax, msg = "replacement must be a single scalar or flow node"}
	}
	en := &tree.nodes[int(entry)]
	kind := en.kind
	allowed := false
	if kind == .Null {
		allowed = true
	} else if kind == .Scalar {
		style := node_val_style(en)
		allowed = style != .Literal && style != .Folded
	} else if kind == .Seq || kind == .Map {
		allowed = coll_is_flow(en)
	}
	if !allowed {
		return Error{code = .Syntax, msg = "replacement must be a single scalar or flow node"}
	}
	rep_tree, rep_err := parse(replacement, OPTS_DEFAULT, allocator)
	defer tree_destroy(&rep_tree)
	if rep_err.code != .None {
		return rep_err
	}
	if doc_count(&rep_tree) != 1 {
		return Error{code = .Syntax, msg = "replacement must contain a single value node"}
	}
	rep_root := doc_root(&rep_tree, 0)
	if rep_root == NO_NODE {
		return Error{code = .Syntax, msg = "replacement must contain a single value node"}
	}
	rep_line, rep_col := node_pos(&rep_tree, rep_root)
	rep_off, rep_ok := edit_line_col_offset(replacement, rep_line, rep_col)
	if !rep_ok || rep_off >= len(replacement) {
		return Error{code = .Syntax, msg = "replacement must contain a single value node"}
	}
	return {}
}

@(private, require_results)
edit_same_node :: proc(
	a: ^Tree, aid: Node_Id,
	b: ^Tree, bid: Node_Id,
	skip_a, skip_b: Node_Id,
) -> bool {
	if aid == NO_NODE || bid == NO_NODE {
		return aid == NO_NODE && bid == NO_NODE
	}
	if (aid == skip_a) != (bid == skip_b) {
		return false
	}
	if aid == skip_a {
		return true
	}
	if node_kind(a, aid) != node_kind(b, bid) {
		return false
	}
	if key_text(a, aid) != key_text(b, bid) {
		return false
	}
	ca := first_child(a, aid)
	cb := first_child(b, bid)
	for ca != NO_NODE || cb != NO_NODE {
		if ca == NO_NODE || cb == NO_NODE {
			return false
		}
		if !edit_same_node(a, ca, b, cb, skip_a, skip_b) {
			return false
		}
		ca = next_sibling(a, ca)
		cb = next_sibling(b, cb)
	}
	return true
}

@(private, require_results)
edit_validate_structure :: proc(
	orig: ^Tree,
	edited: ^Tree,
	target_orig, target_new: Node_Id,
) -> bool {
	if doc_count(orig) != doc_count(edited) {
		return false
	}
	for d in 0 ..< doc_count(orig) {
		ra := doc_root(orig, d)
		rb := doc_root(edited, d)
		sa := target_orig if d == 0 else NO_NODE
		sb := target_new if d == 0 else NO_NODE
		if !edit_same_node(orig, ra, edited, rb, sa, sb) {
			return false
		}
	}
	return true
}

// edit_scalar replaces the scalar value at keypath inside YAML src with
// replacement while preserving surrounding comments, indentation, quoting, and
// CRLF. The returned string is owned by allocator.
@(require_results)
edit_scalar :: proc(src, keypath, replacement: string, allocator := context.allocator) -> (string, Error) {
	if len(keypath) == 0 || len(replacement) == 0 {
		return "", Error{code = .Syntax, msg = "empty keypath or replacement"}
	}
	if rerr := edit_validate_replacement(replacement, allocator); rerr.code != .None {
		return "", rerr
	}
	tree, err := parse(src, OPTS_DEFAULT, allocator)
	defer tree_destroy(&tree)
	if err.code != .None {
		return "", err
	}
	target, terr := edit_find_target(&tree, keypath)
	if terr.code != .None {
		return "", terr
	}
	span, serr := edit_compute_span(&tree, src, target)
	if serr.code != .None {
		return "", serr
	}
	if span.start < 0 || span.end < span.start || span.end > len(src) {
		return "", Error{code = .Syntax, msg = "could not locate target scalar"}
	}
	sp_len := 1 if span.need_space else 0
	out_len := span.start + sp_len + len(replacement) + (len(src) - span.end)
	out, oerr := make([]u8, out_len, allocator)
	if oerr != nil {
		return "", Error{code = .No_Mem, msg = "out of memory"}
	}
	copy(out[:span.start], src[:span.start])
	w := span.start
	if span.need_space {
		out[w] = ' '
		w += 1
	}
	copy(out[w : w + len(replacement)], replacement)
	w += len(replacement)
	copy(out[w:], src[span.end:])
	out_str := string(out)

	edited, eerr := parse(out_str, OPTS_DEFAULT, allocator)
	defer tree_destroy(&edited)
	if eerr.code != .None {
		delete(out, allocator)
		return "", eerr
	}
	new_target, nterr := edit_find_target(&edited, keypath)
	if nterr.code != .None {
		delete(out, allocator)
		return "", Error{code = .Syntax, msg = "replacement altered document structure"}
	}
	nk := node_kind(&edited, new_target.id)
	if nk == .Alias {
		delete(out, allocator)
		return "", Error{code = .Syntax, msg = "replacement altered document structure"}
	}
	if (nk == .Seq || nk == .Map) && !coll_is_flow(&edited.nodes[int(new_target.id)]) {
		delete(out, allocator)
		return "", Error{code = .Syntax, msg = "replacement altered document structure"}
	}
	if !edit_validate_structure(&tree, &edited, target.id, new_target.id) {
		delete(out, allocator)
		return "", Error{code = .Syntax, msg = "replacement altered document structure"}
	}
	return out_str, {}
}
