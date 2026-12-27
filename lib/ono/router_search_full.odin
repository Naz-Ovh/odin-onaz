package ono

// search_full is the whole search, for the cases the straight walk of tree_search leaves to it. It never
// calls itself. A search that fails below a node continues from Router_Back, which names the nearest
// ancestor with a choice not yet tried: the parameter edges and then the `*` of a node, after its static
// child. Each node is entered at most once, so the work is bounded by the number of nodes whose text
// matches the path, never by an attacker's choice of path. The state is a few integers and the ends of
// up to MAX_PARAMS values.

// SEARCH_FAIL is the stage of a search that has nothing left to try at the current node.
@(private)
SEARCH_FAIL :: max(u32)

// DESCENT_FAIL is the position that descend returns when the text of a node does not match.
@(private)
DESCENT_FAIL :: -1

// descend enters node n at pos and follows the static children as long as the text matches. It
// returns the last node entered and the position after its text, or DESCENT_FAIL when its text does
// not match. A result of plen means the path ends there. Else no static child starts with the next byte.
//
// See tree_search for why its reads stay in range.
@(private)
descend :: #force_no_inline proc "contextless" (t: ^Router_Tables, p: [^]u8, plen, first, start: int) -> (n, pos: int) {
	nodes := raw_data(t.nodes)
	text := raw_data(t.text)
	n, pos = first, start
	for {
		node := &nodes[n]
		tl := int(node.text_len)
		if !text_matches(p[pos:], text[node.text_off:], plen - pos, tl) {
			return n, DESCENT_FAIL
		}
		pos += tl
		if pos == plen || node.nkids == 0 {
			return n, pos
		}
		k := kid_index(t, node, p[pos])
		if k < 0 {
			return n, pos
		}
		n = int(node.kids) + k
	}
}

// edge_accepts tells whether the edge takes the segment of n bytes at p: a plain `:param` and a middle `*`
// take any segment, a rule takes the segments it matches. tables_check proved the edge and rule indexes.
@(private)
edge_accepts :: #force_inline proc "contextless" (t: ^Router_Tables, edge: u32, p: [^]u8, n: int) -> bool {
	rule := t.edge_rules[edge]
	return rule >= EDGE_STAR || rule_match(t, rule, p, n)
}

// search_full continues a search at node first, with count values taken in vals. At stage 0 it enters
// the node at position start. At another stage the text of the node is behind start already, and
// the stage is the next choice of the node, as in Router_Back. It returns the entry of the route found
// and the number of values taken, or ROUTER_NONE.
// A value of vals ends where the next one starts, one slash apart, so the ends come from the values.
//
// See tree_search for why its reads stay in range.
@(private)
search_full :: #force_no_inline proc(t: ^Router_Tables, path: string, want: u32, vals: ^[MAX_PARAMS]Param, seen: ^u32, first, start, taken: int, first_stage: u32) -> (entry: u32, count: int) {
	ends: [MAX_PARAMS]int = ---
	nodes := raw_data(t.nodes)
	p := raw_data(path)
	plen := len(path)
	for i in 0 ..< taken {
		v := vals[i].value
		ends[i] = int(uintptr(raw_data(v)) - uintptr(p)) + len(v)
	}
	n, pos := first, start
	count = taken
	stage := first_stage // 0: enter node n. Else: the next choice of node n, as in Router_Back.
	for {
		node := &nodes[n]
		if stage == 0 {
			stage = SEARCH_FAIL
			n, pos = descend(t, p, plen, n, pos)
			node = &nodes[n]
			if pos == plen {
				if node.leaf != ROUTER_NONE {
					if e := leaf_find(t, node.leaf, want, seen); e != ROUTER_NONE {
						return e, count
					}
				}
				if node.wild != ROUTER_NONE {
					vals[count].value = ""
					if e := leaf_find(t, node.wild, want, seen); e != ROUTER_NONE {
						return e, count + 1
					}
				}
			} else if pos != DESCENT_FAIL && (node.nparam != 0 || node.wild != ROUTER_NONE) {
				stage = 1
			}
		}
		if stage != SEARCH_FAIL {
			// Here pos < plen: a node is left for a choice only after a byte of the path was read.
			nedges := u32(node.nparam & NPARAM_COUNT)
			for stage <= nedges {
				edge := &t.edges[node.param + stage - 1]
				if p[pos] != '/' {
					end := find_slash(p, plen, pos + 1)
					// A rule must match the whole segment. A middle `*` takes its segment like a value,
					// and router_found drops it. A plain `:param` takes the segment as it is. Only a node
					// with NPARAM_RULES has an edge with a rule or a `*`, so the others skip the table.
					if node.nparam & NPARAM_RULES == 0 || edge_accepts(t, node.param + stage - 1, p[pos:], end - pos) {
						vals[count].value = path[pos:end]
						ends[count] = end
						if end == plen {
							if edge.leaf != ROUTER_NONE {
								if e := leaf_find(t, edge.leaf, want, seen); e != ROUTER_NONE {
									return e, count + 1
								}
							}
						} else if edge.next != ROUTER_NONE {
							n = int(edge.next)
							pos = end + 1
							count += 1
							stage = 0
							break
						}
					}
				}
				stage += 1
			}
			if stage == 0 {
				continue
			}
			if stage == nedges + 1 && node.wild != ROUTER_NONE {
				vals[count].value = path[pos:]
				if e := leaf_find(t, node.wild, want, seen); e != ROUTER_NONE {
					return e, count + 1
				}
			}
		}
		b := &t.back[n]
		if b.node == ROUTER_NONE {
			return ROUTER_NONE, 0
		}
		n = int(b.node)
		stage = b.stage
		count = int(b.count)
		pos = int(b.runoff)
		if count > 0 {
			pos += ends[count - 1] + 1
		}
	}
}
