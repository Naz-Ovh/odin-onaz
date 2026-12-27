package router

import "core:mem"

// Flat collects the tables while the builder tree is turned into them. The tree is walked
// level by level, so the static children of a node land next to each other.
@(private)
Flat :: struct {
	nodes:     [dynamic]Router_Node,
	kid_bytes: [dynamic]u8,
	edges:     [dynamic]Router_Edge,
	edge_rules: [dynamic]u32,
	back:     [dynamic]Router_Back,
	wides:     [dynamic]Router_Wide,
	leaves:    [dynamic]Router_Leaf,
	entries:   [dynamic]u32,
	text:      [dynamic]u8,
	defs:      []Router_Def,
}

// Flat_Item is a builder node waiting for its place in the tables, with the search
// state that the nodes above it hand down.
@(private)
Flat_Item :: struct {
	build: int,
	flat:  u32,
	back:  Router_Back, // Where to go on when the search fails below this node.
	count: u32, // Parameters taken before this node's text.
	base:  u32, // Static bytes since the last parameter's slash, before this node's text.
}

@(private)
flat_init :: proc(f: ^Flat, defs: []Router_Def, allocator: mem.Allocator) -> mem.Allocator_Error {
	f^ = Flat{defs = defs}
	f.nodes = make([dynamic]Router_Node, 0, 16, allocator) or_return
	f.kid_bytes = make([dynamic]u8, 0, 16, allocator) or_return
	f.edges = make([dynamic]Router_Edge, 0, 16, allocator) or_return
	f.edge_rules = make([dynamic]u32, 0, 16, allocator) or_return
	f.back = make([dynamic]Router_Back, 0, 16, allocator) or_return
	f.wides = make([dynamic]Router_Wide, 0, 4, allocator) or_return
	f.leaves = make([dynamic]Router_Leaf, 0, 16, allocator) or_return
	f.entries = make([dynamic]u32, 0, 16, allocator) or_return
	f.text = make([dynamic]u8, 0, 256, allocator) or_return
	return nil
}

// flat_leaf stores the routes of one place, the first of each method, and returns its leaf.
// real comes before synthetic, so a route that ends here wins over a `*` that matches nothing.
// A ref (see router_build.odin) is the packed entry of the tables.
@(private)
flat_leaf :: proc(f: ^Flat, real, synthetic: []int) -> (leaf: u32, err: mem.Allocator_Error) {
	first: [32]int
	for &x in first {
		x = -1
	}
	mask: u32
	for list in ([2][]int{real, synthetic}) {
		for ref in list {
			m := int(f.defs[ref & int(ENTRY_MASK)].bit)
			if first[m] < 0 {
				first[m] = ref
				mask |= u32(1) << u32(m)
			}
		}
	}
	if mask == 0 {
		return ROUTER_NONE, nil
	}
	l := Router_Leaf{mask = mask, more = u32(len(f.entries))}
	have_first := false
	for ref in first {
		if ref < 0 {
			continue
		}
		if !have_first {
			l.first = u32(ref)
			have_first = true
		} else {
			append(&f.entries, u32(ref)) or_return
		}
	}
	append(&f.leaves, l) or_return
	return u32(len(f.leaves) - 1), nil
}

@(private)
flat_new_node :: proc(f: ^Flat) -> (index: u32, err: mem.Allocator_Error) {
	append(&f.nodes, Router_Node{leaf = ROUTER_NONE, wild = ROUTER_NONE, wide = ROUTER_NONE}) or_return
	append(&f.kid_bytes, 0) or_return
	append(&f.back, Router_Back{node = ROUTER_NONE}) or_return
	return u32(len(f.nodes) - 1), nil
}

// flatten_tree writes the tree under the builder root into f, as node 0 and its descendants.
@(private)
flatten_tree :: proc(f: ^Flat, bt: ^Build_Tree, allocator: mem.Allocator) -> mem.Allocator_Error {
	root := &bt.nodes[0]
	if len(root.kids) == 0 {
		return nil
	}
	queue := make([dynamic]Flat_Item, 0, 32, allocator) or_return
	first := flat_new_node(f) or_return
	append(&queue, Flat_Item{build = root.kids[0], flat = first, back = Router_Back{node = ROUTER_NONE}}) or_return
	for head := 0; head < len(queue); head += 1 {
		flatten_node(f, bt, &queue, queue[head]) or_return
	}
	return nil
}

// edge_next returns the builder node that a parameter edge enters, skipping an empty node that
// only has one static child, or -1 when nothing follows the parameter.
@(private)
edge_next :: proc(bt: ^Build_Tree, e: ^Build_Edge) -> int {
	nb := &bt.nodes[e.next]
	if len(nb.leaf) + len(nb.leaf_w) + len(nb.wild) + len(nb.edges) > 0 {
		return e.next
	}
	switch len(nb.kids) {
	case 0:
		return -1
	case 1:
		return nb.kids[0]
	}
	return e.next
}

// flatten_node fills one node and queues its children and the nodes behind its parameter edges.
@(private)
flatten_node :: proc(f: ^Flat, bt: ^Build_Tree, queue: ^[dynamic]Flat_Item, it: Flat_Item) -> mem.Allocator_Error {
	bn := &bt.nodes[it.build]
	f.back[it.flat] = it.back
	node := Router_Node{
		text_off = u32(len(f.text)),
		text_len = u32(len(bn.text)),
		leaf = ROUTER_NONE,
		wild = ROUTER_NONE,
		wide = ROUTER_NONE,
	}
	if len(bn.text) > 0 {
		f.kid_bytes[it.flat] = bn.text[0]
	}
	append(&f.text, ..transmute([]u8)bn.text) or_return
	here := Router_Back{node = it.flat, runoff = it.base + node.text_len, count = it.count}

	nedges := len(bn.edges)
	node.leaf = flat_leaf(f, bn.leaf[:], bn.leaf_w[:]) or_return
	node.wild = flat_leaf(f, bn.wild[:], nil) or_return
	if it.count + 1 > MAX_PARAMS && (nedges > 0 || node.wild != ROUTER_NONE) {
		return .Invalid_Argument // A pattern has at most MAX_PARAMS parameters, the `*` included.
	}
	node.param = u32(len(f.edges))
	node.nparam = u16(nedges)
	for e in bn.edges {
		edge_leaf := flat_leaf(f, e.leaf[:], e.leaf_w[:]) or_return
		rule := EDGE_PLAIN
		switch e.rule {
		case RULE_PLAIN:
		case RULE_STAR:
			rule = EDGE_STAR
			node.nparam |= NPARAM_RULES
		case:
			rule = u32(e.rule)
			node.nparam |= NPARAM_RULES
		}
		append(&f.edges, Router_Edge{leaf = edge_leaf, next = ROUTER_NONE}) or_return
		append(&f.edge_rules, rule) or_return
	}

	// What a search falls back to after leaving by a static child: the first parameter edge, else the `*`.
	after_static := it.back
	if nedges > 0 || node.wild != ROUTER_NONE {
		after_static = here
		after_static.stage = 1
	}
	node.nkids = u16(len(bn.kids))
	node.kids = u32(len(f.nodes))
	for kid in bn.kids {
		child := flat_new_node(f) or_return
		append(queue, Flat_Item{build = kid, flat = child, back = after_static, count = it.count, base = here.runoff}) or_return
	}
	flatten_kid_index(f, bt, bn.kids[:], &node) or_return

	for &e, k in bn.edges {
		next_build := edge_next(bt, &e)
		if next_build < 0 {
			continue
		}
		next := flat_new_node(f) or_return
		f.edges[int(node.param) + k].next = next
		after_edge := it.back
		if k + 1 < nedges {
			after_edge = here
			after_edge.stage = u32(2 + k)
		} else if node.wild != ROUTER_NONE {
			after_edge = here
			after_edge.stage = u32(1 + nedges)
		}
		append(queue, Flat_Item{build = next_build, flat = next, back = after_edge, count = it.count + 1}) or_return
	}
	f.nodes[it.flat] = node
	return nil
}

// flatten_kid_index sets how a node finds a static child: a bitmap when there are many.
@(private)
flatten_kid_index :: proc(f: ^Flat, bt: ^Build_Tree, kids: []int, node: ^Router_Node) -> mem.Allocator_Error {
	if len(kids) <= NARROW_KIDS {
		return nil
	}
	w: Router_Wide
	for kid in kids {
		c := bt.nodes[kid].text[0]
		w.bits[c >> 6] |= u64(1) << (c & 63)
	}
	node.wide = u32(len(f.wides))
	append(&f.wides, w) or_return
	return nil
}
