package ono

import "base:intrinsics"
import "core:mem"

// tables_check proves that the tables are consistent. The search and router_found read them
// without bounds checks, so every index they follow must be in range: this is that proof, and
// it runs once at the end of router_compile. It also makes sure that the search cannot loop:
// a child always has a higher index than its parent.
@(private)
tables_check :: proc(t: ^Router_Tables, scratch: mem.Allocator) -> bool {
	nn := len(t.nodes)
	text_end := len(t.text) - TEXT_PAD
	if text_end < 0 || len(t.kid_bytes) != (nn + KIDS_PAD if nn > 0 else 0) {
		return false
	}
	if !check_leaves(t) || !check_slots(t, text_end) {
		return false
	}
	// taken[i] is the number of parameters taken on the way to node i: the nodes come in
	// breadth-first order, so a parent is always known before its children.
	taken, err := make([]int, nn, scratch)
	if err != nil {
		return false
	}
	for node, i in t.nodes {
		if int(node.text_off) + int(node.text_len) > text_end || taken[i] < 0 || taken[i] > MAX_PARAMS {
			return false
		}
		if node.leaf != ROUTER_NONE && int(node.leaf) >= len(t.leaves) {
			return false
		}
		if node.wild != ROUTER_NONE && int(node.wild) >= len(t.leaves) {
			return false
		}
		if int(node.param) + int(node.nparam) > len(t.edges) {
			return false
		}
		if (node.nparam > 0 || node.wild != ROUTER_NONE) && taken[i] + 1 > MAX_PARAMS {
			return false
		}
		if !check_kids(t, node, i, taken) {
			return false
		}
		for k in 0 ..< int(node.nparam) {
			edge := t.edges[int(node.param) + k]
			if (edge.leaf != ROUTER_NONE && int(edge.leaf) >= len(t.leaves)) || (edge.next != ROUTER_NONE && (int(edge.next) >= nn || int(edge.next) <= i)) {
				return false
			}
			if edge.next != ROUTER_NONE {
				taken[edge.next] = taken[i] + 1
			}
		}
		if !check_back(t, t.back[i], node) {
			return false
		}
	}
	return true
}

// check_kids checks the static children of node i and passes the parameter count down to them.
@(private)
check_kids :: proc(t: ^Router_Tables, node: Router_Node, i: int, taken: []int) -> bool {
	nkids := int(node.nkids)
	if nkids == 0 {
		return true
	}
	if int(node.kids) + nkids > len(t.nodes) || int(node.kids) <= i {
		return false
	}
	if nkids > NARROW_KIDS {
		if int(node.wide) >= len(t.wides) {
			return false
		}
		ones := 0
		for w in t.wides[node.wide].bits {
			ones += int(intrinsics.count_ones(w))
		}
		if ones != nkids {
			return false
		}
	}
	for k in 0 ..< nkids {
		taken[int(node.kids) + k] = taken[i]
	}
	return true
}

// check_back checks the place a search goes to when it fails below a node.
@(private)
check_back :: proc(t: ^Router_Tables, b: Router_Back, below: Router_Node) -> bool {
	if b.node == ROUTER_NONE {
		return true
	}
	if int(b.node) >= len(t.nodes) || b.count > MAX_PARAMS {
		return false
	}
	alt := t.nodes[b.node]
	if b.stage < 1 || b.stage > u32(alt.nparam) + 1 {
		return false
	}
	return b.stage <= u32(alt.nparam) || alt.wild != ROUTER_NONE
}

@(private)
check_entry :: proc(t: ^Router_Tables, entry: u32) -> bool {
	route := int(entry & ENTRY_MASK)
	n := int(entry >> ENTRY_BITS)
	return route < len(t.routes) && n <= MAX_PARAMS && int(t.routes[route].keys) + n <= len(t.keys)
}

@(private)
check_leaves :: proc(t: ^Router_Tables) -> bool {
	for l in t.leaves {
		ones := int(intrinsics.count_ones(l.mask))
		if ones == 0 || l.mask >= u16(1) << u16(len(Router_Method)) || !check_entry(t, l.first) {
			return false
		}
		if ones > 1 && int(l.more) + ones - 1 > len(t.entries) {
			return false
		}
	}
	for e in t.entries {
		if !check_entry(t, e) {
			return false
		}
	}
	return true
}

@(private)
check_slots :: proc(t: ^Router_Tables, text_end: int) -> bool {
	if t.static_n <= STATIC_LINEAR {
		if len(t.slots) != t.static_n {
			return false
		}
	} else if len(t.slots) < 2 * t.static_n || u64(len(t.slots)) != t.slot_mask + 1 || len(t.slots) & (len(t.slots) - 1) != 0 {
		return false
	}
	used := 0
	for s in t.slots {
		if s.leaf == ROUTER_NONE {
			continue
		}
		used += 1
		if int(s.leaf) >= len(t.leaves) || int(s.key_off) + int(s.key_len) > text_end || int(s.key_len) < t.static_min || int(s.key_len) > t.static_max {
			return false
		}
	}
	// A hash lookup stops at a free slot, so at least half of the slots must be free.
	return used == t.static_n && (t.static_n <= STATIC_LINEAR || 2 * used <= len(t.slots))
}
