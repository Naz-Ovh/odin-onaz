package router

import "base:intrinsics"
import "core:simd"

// The search walks the tree from node 0. tree_search is the straight walk that serves most requests:
// it follows static children and the single parameter edge of a node, in the order of the match
// rules, and returns at the first route that fits. Anything else (a leaf without the wanted method,
// a `*` that is not the only choice, no way on) goes to search_full in router_search_full.odin,
// which starts again from the node where the walk stopped.

// leaf_find returns the entry of the route of leaf for the wanted method bit, or ROUTER_NONE with
// the leaf's methods added to seen. The place of a method in the leaf is the number of lower methods.
// A leaf without the method answers with its `all` route, if it has one: see leaf_all.
@(private)
leaf_find :: #force_inline proc "contextless" (t: ^Router_Tables, leaf: u32, want: u32, seen: ^u32) -> u32 {
	l := &t.leaves[leaf]
	if l.mask & want != 0 {
		low := l.mask & (want - 1)
		if low == 0 {
			return l.first
		}
		return t.entries[int(l.more) + int(intrinsics.count_ones(low)) - 1]
	}
	if l.mask & BIT_ALL != 0 && want != BIT_HEAD {
		return leaf_all(t, l)
	}
	seen^ |= l.mask
	return ROUTER_NONE
}

// leaf_all returns the `all` route of a leaf that has no route of the wanted method.
// The search for HEAD takes no `all` route: the second search of router_match, for GET, finds a GET
// route or else the `all` route of the same leaf. Bit 31 is the highest, so the `all` entry is the last one.
@(private)
leaf_all :: #force_no_inline proc "contextless" (t: ^Router_Tables, l: ^Router_Leaf) -> u32 {
	low := l.mask & ~BIT_ALL
	if low == 0 {
		return l.first
	}
	return t.entries[int(l.more) + int(intrinsics.count_ones(low)) - 1]
}

// kid_index returns which static child of node starts with byte c, or -1.
@(private)
kid_index :: #force_inline proc "contextless" (t: ^Router_Tables, node: ^Router_Node, c: u8) -> int {
	n := int(node.nkids)
	if n <= NARROW_KIDS {
		when simd.HAS_HARDWARE_SIMD {
			// kid_bytes has KIDS_PAD bytes after its last node, so these 16 bytes are readable.
			V :: simd.u8x16
			v := intrinsics.unaligned_load((^V)(raw_data(t.kid_bytes)[node.kids:]))
			// Lanes past the last child are padding; the bit 16 stops the count at 16 when no lane matches.
			bits := u32(transmute(u16)intrinsics.simd_extract_msbs(simd.lanes_eq(v, V(c)))) | 1 << 16
			k := int(intrinsics.count_trailing_zeros(bits))
			return k if k < n else -1
		} else {
			for i in 0 ..< n {
				if t.kid_bytes[int(node.kids) + i] == c {
					return i
				}
			}
			return -1
		}
	}
	w := &t.wides[node.wide]
	word := c >> 6
	bit := u64(1) << (c & 63)
	if w.bits[word] & bit == 0 {
		return -1
	}
	rank := int(intrinsics.count_ones(w.bits[word] & (bit - 1)))
	for i in 0 ..< word {
		rank += int(intrinsics.count_ones(w.bits[i]))
	}
	return rank
}

// tree_search looks for a route of the wanted method bit. It writes the value of each parameter
// it takes to vals and returns the entry of the route found, with the number of values taken,
// or ROUTER_NONE. Methods of the leaves it meets that have no route of the method go to seen.
//
// Bounds checks stay on for slices (turning them off gained under 2%, inside the noise). The reads
// through raw pointers are in range: tables_check proved at compile time that every node, edge, leaf,
// entry and back index stored in the tables is in range and that a path of the tree takes at most
// MAX_PARAMS values. Every byte read is inside the path (q <= plen at each step) or inside the
// padding of the text and kid_bytes tables.
@(private)
tree_search :: proc(t: ^Router_Tables, path: string, want: u32, vals: ^[MAX_PARAMS]Param, seen: ^u32) -> (entry: u32, count: int) {
	nodes := raw_data(t.nodes)
	text := raw_data(t.text)
	p := raw_data(path)
	plen := len(path)
	n, pos := 0, 0
	stage := u32(0) // Where search_full goes on when this walk stops: 0 is at the start of node n.
	for {
		node := &nodes[n]
		q := pos
		if tl := int(node.text_len); tl != 0 {
			if !text_matches(p[q:], text[node.text_off:], plen - q, tl) {
				stage = SEARCH_FAIL
				break
			}
			q += tl
		}
		if q == plen {
			if node.leaf != ROUTER_NONE {
				if e := leaf_find(t, node.leaf, want, seen); e != ROUTER_NONE {
					return e, count
				}
			}
			if node.wild == ROUTER_NONE {
				stage = SEARCH_FAIL
			}
			break // Else search_full enters the node again, for the `*` that matches nothing.
		}
		if node.nkids != 0 {
			if k := kid_index(t, node, p[q]); k >= 0 {
				n, pos = int(node.kids) + k, q
				continue
			}
		}
		pos = q
		if node.nparam == 0 {
			stage = SEARCH_FAIL
			if node.wild != ROUTER_NONE {
				vals[count].value = path[q:]
				if e := leaf_find(t, node.wild, want, seen); e != ROUTER_NONE {
					return e, count + 1
				}
			}
			break
		}
		stage = 1
		if node.nparam != 1 || p[q] == '/' {
			break
		}
		edge := &t.edges[node.param]
		end := find_slash(p, plen, q + 1)
		stage = 2
		if end == plen {
			if edge.leaf != ROUTER_NONE {
				if e := leaf_find(t, edge.leaf, want, seen); e != ROUTER_NONE {
					vals[count].value = path[q:]
					return e, count + 1
				}
			}
			break
		}
		if edge.next == ROUTER_NONE {
			break
		}
		vals[count].value = path[q:end]
		n, pos, count, stage = int(edge.next), end + 1, count + 1, 0
	}
	if stage == SEARCH_FAIL && t.back[n].node == ROUTER_NONE {
		return ROUTER_NONE, 0
	}
	return search_full(t, path, want, vals, seen, n, pos, count, stage)
}
