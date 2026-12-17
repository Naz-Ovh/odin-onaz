// Alias expansion budget (billion-laughs protection). Run after a document is
// fully parsed and only when that document contains at least one alias.
package yaml

@(private, require_results)
budget_add :: proc(a, b: u64) -> u64 {
	if a >= max(u64) - 1 || b >= max(u64) - 1 {
		return max(u64) - 1
	}
	if a > max(u64) - 1 - b {
		return max(u64) - 1
	}
	return a + b
}

ALIAS_CYCLE_SENTINEL :: max(u64)

@(private, require_results)
measure_expanded_node :: proc(
	t: ^Tree,
	id: Node_Id,
	memo: []u64,
	limit: u64,
) -> (sz: u64, ok: bool) {
	if id == NO_NODE || int(id) >= len(t.nodes) {
		return 0, true
	}
	m := &memo[int(id)]
	if m^ == ALIAS_CYCLE_SENTINEL {
		return 0, false
	}
	if m^ != 0 {
		if limit > 0 && m^ > limit {
			return 0, false
		}
		return m^, true
	}
	m^ = ALIAS_CYCLE_SENTINEL
	n := &t.nodes[int(id)]
	total: u64 = 0
	switch n.kind {
	case .Alias:
		tsz, tok := measure_expanded_node(t, n.alias_target, memo, limit)
		if !tok {
			return 0, false
		}
		total = tsz
	case .Scalar, .Null:
		total = 1
	case .Seq:
		total = 1
		for ch := n.first_child; ch != NO_NODE; ch = t.nodes[int(ch)].next_sibling {
			csz, cok := measure_expanded_node(t, ch, memo, limit)
			if !cok {
				return 0, false
			}
			total = budget_add(total, csz)
			if limit > 0 && total > limit {
				return 0, false
			}
		}
	case .Map:
		total = 1
		for ch := n.first_child; ch != NO_NODE; ch = t.nodes[int(ch)].next_sibling {
			// Each entry accounts for its key scalar plus its value subtree.
			side := complex_key_for(t, ch)
			ksz: u64 = 1
			if side != NO_NODE {
				s, sok := measure_expanded_node(t, side, memo, limit)
				if !sok {
					return 0, false
				}
				ksz = s
			}
			vsz, vok := measure_expanded_node(t, ch, memo, limit)
			if !vok {
				return 0, false
			}
			total = budget_add(total, ksz)
			total = budget_add(total, vsz)
			if limit > 0 && total > limit {
				return 0, false
			}
		}
	}
	m^ = total
	return total, true
}

@(private, require_results)
sum_alias_cost :: proc(
	t: ^Tree,
	id: Node_Id,
	memo: []u64,
	used: ^u64,
	limit: u64,
) -> bool {
	if id == NO_NODE || int(id) >= len(t.nodes) {
		return true
	}
	n := &t.nodes[int(id)]
	switch n.kind {
	case .Alias:
		tsz, tok := measure_expanded_node(t, n.alias_target, memo, limit)
		if !tok {
			return false
		}
		used^ = budget_add(used^, tsz)
		if limit > 0 && used^ > limit {
			return false
		}
		return true
	case .Scalar, .Null:
		return true
	case .Seq:
		for ch := n.first_child; ch != NO_NODE; ch = t.nodes[int(ch)].next_sibling {
			if !sum_alias_cost(t, ch, memo, used, limit) {
				return false
			}
		}
	case .Map:
		for ch := n.first_child; ch != NO_NODE; ch = t.nodes[int(ch)].next_sibling {
			side := complex_key_for(t, ch)
			if side != NO_NODE {
				if !sum_alias_cost(t, side, memo, used, limit) {
					return false
				}
			}
			if !sum_alias_cost(t, ch, memo, used, limit) {
				return false
			}
		}
	}
	return true
}

@(private, require_results)
check_doc_alias_budget :: proc(t: ^Tree, doc_index: int, limit: u32) -> bool {
	if t == nil || doc_index < 0 || doc_index >= len(t.docs) {
		return true
	}
	root := t.docs[doc_index].root
	if root == NO_NODE {
		return true
	}
	if limit == 0 {
		return true
	}
	memo, merr := make([]u64, len(t.nodes), t.allocator)
	if merr != nil {
		return false
	}
	defer delete(memo, t.allocator)
	used: u64 = 0
	return sum_alias_cost(t, root, memo, &used, u64(limit))
}
