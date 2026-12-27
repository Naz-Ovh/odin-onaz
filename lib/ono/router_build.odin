package ono

import "core:mem"

// The builder is the pointer-free-ish tree that router_compile fills from the
// definitions and then flattens. It lives in a scratch arena and is thrown away.

// Build_Edge is a parameter segment below a node. The parameter takes the slash after
// it, so next is the node for the text behind that slash. It starts with no text.
@(private)
Build_Edge :: struct {
	next:   int,
	leaf:   [dynamic]int, // Definitions that end with this parameter.
	leaf_w: [dynamic]int, // Definitions with a `*` after it. They also match when the `*` is empty.
}

@(private)
Build_Node :: struct {
	text:   string,
	kids:   [dynamic]int, // Static children, sorted by first byte.
	edges:  [dynamic]Build_Edge,
	leaf:   [dynamic]int, // Definitions that end after text.
	leaf_w: [dynamic]int, // Definitions with a `*` after text. They also match when the `*` is empty.
	wild:   [dynamic]int, // Definitions with a `*` after text.
}

// Build_Static is a route that one whole path decides: a route with no parameter,
// or the path in front of a `*` that has no parameter before it.
@(private)
Build_Static :: struct {
	key:       string,
	def:       int,
	synthetic: bool, // The key is the path in front of a `*`; the route answers when the `*` is empty.
}

@(private)
Build_Tree :: struct {
	nodes:     [dynamic]Build_Node, // Node 0 has no text and one child: the root.
	statics:   [dynamic]Build_Static,
	allocator: mem.Allocator,
}

@(private)
build_tree_init :: proc(bt: ^Build_Tree, allocator: mem.Allocator) -> mem.Allocator_Error {
	bt^ = Build_Tree{allocator = allocator}
	bt.nodes = make([dynamic]Build_Node, 0, 16, allocator) or_return
	bt.statics = make([dynamic]Build_Static, 0, 16, allocator) or_return
	_ = build_new_node(bt, "") or_return
	return nil
}

@(private)
build_new_node :: proc(bt: ^Build_Tree, text: string) -> (index: int, err: mem.Allocator_Error) {
	a := bt.allocator
	node := Build_Node{
		text   = text,
		kids   = make([dynamic]int, 0, 0, a) or_return,
		edges  = make([dynamic]Build_Edge, 0, 0, a) or_return,
		leaf   = make([dynamic]int, 0, 0, a) or_return,
		leaf_w = make([dynamic]int, 0, 0, a) or_return,
		wild   = make([dynamic]int, 0, 0, a) or_return,
	}
	append(&bt.nodes, node) or_return
	return len(bt.nodes) - 1, nil
}

// build_find_kid returns where the child of node with first byte c is, or would be inserted.
@(private)
build_find_kid :: proc(bt: ^Build_Tree, node: int, c: u8) -> (pos: int, found: bool) {
	kids := bt.nodes[node].kids
	for kid, i in kids {
		first := bt.nodes[kid].text[0]
		if first == c {
			return i, true
		}
		if first > c {
			return i, false
		}
	}
	return len(kids), false
}

@(private)
common_prefix_len :: proc(a, b: string) -> int {
	n := min(len(a), len(b))
	i := 0
	for i < n && a[i] == b[i] {
		i += 1
	}
	return i
}

// build_static follows text from node, splitting a child where the text leaves it,
// and returns the node that ends exactly at the end of text.
@(private)
build_static :: proc(bt: ^Build_Tree, from: int, text: string) -> (node: int, err: mem.Allocator_Error) {
	node = from
	rest := text
	for len(rest) > 0 {
		pos, found := build_find_kid(bt, node, rest[0])
		if !found {
			kid := build_new_node(bt, rest) or_return
			inject_at(&bt.nodes[node].kids, pos, kid) or_return
			return kid, nil
		}
		kid := bt.nodes[node].kids[pos]
		kid_text := bt.nodes[kid].text
		l := common_prefix_len(kid_text, rest)
		if l < len(kid_text) {
			// The new text leaves this child in the middle: the front becomes a node of its own.
			mid := build_new_node(bt, kid_text[:l]) or_return
			bt.nodes[kid].text = kid_text[l:]
			append(&bt.nodes[mid].kids, kid) or_return
			bt.nodes[node].kids[pos] = mid
			kid = mid
		}
		node = kid
		rest = rest[l:]
	}
	return node, nil
}

// build_edge returns the parameter edge of node, which it creates on first use.
// A node has one edge for now; it is a list so that edges with their own rules fit later.
@(private)
build_edge :: proc(bt: ^Build_Tree, node: int) -> (edge: int, err: mem.Allocator_Error) {
	if len(bt.nodes[node].edges) > 0 {
		return 0, nil
	}
	a := bt.allocator
	next := build_new_node(bt, "") or_return
	e := Build_Edge{
		next   = next,
		leaf   = make([dynamic]int, 0, 0, a) or_return,
		leaf_w = make([dynamic]int, 0, 0, a) or_return,
	}
	append(&bt.nodes[node].edges, e) or_return
	return 0, nil
}

// build_add inserts one definition. A pattern of static text only is kept apart, for the hash table.
@(private)
build_add :: proc(bt: ^Build_Tree, def: int, pattern: string, tokens: []Router_Token) -> mem.Allocator_Error {
	if len(tokens) == 1 {
		append(&bt.statics, Build_Static{key = pattern, def = def}) or_return
		return nil
	}
	cur := 0
	owner, edge := -1, -1 // The edge that the parameter before cur came from.
	last := len(tokens) - 1
	for i := 0; i <= last; i += 1 {
		tok := tokens[i]
		switch tok.kind {
		case .Static:
			// Static text behind a parameter starts with the slash that the parameter takes.
			text := tok.text if i == 0 else tok.text[1:]
			if i < last && tokens[i + 1].kind == .Wild {
				return build_wild(bt, def, cur, owner, edge, text)
			}
			cur = build_static(bt, cur, text) or_return
			if i == last {
				append(&bt.nodes[cur].leaf, def) or_return
			}
		case .Param:
			edge = build_edge(bt, cur) or_return
			owner = cur
			cur = bt.nodes[owner].edges[edge].next
			if i == last {
				append(&bt.nodes[owner].edges[edge].leaf, def) or_return
			}
		case .Wild:
			// Never reached: the static text in front of a `*` handles it.
			return .Invalid_Argument
		}
	}
	return nil
}

// build_wild adds a definition whose last token is a `*`; text is the static text in front of it and
// ends with a slash, except behind a parameter that took the only slash. The `*` also matches nothing,
// so the path without that last slash reaches the definition as well: a hash entry when no parameter
// comes before, else a second leaf of the node (or edge) in front of the slash.
@(private)
build_wild :: proc(bt: ^Build_Tree, def: int, cur, owner, edge: int, text: string) -> mem.Allocator_Error {
	if owner < 0 {
		base_text := text[:len(text) - 1]
		// The pattern `//*` has one empty segment before its `*`. No path has exactly that, as "/" has none.
		if base_text != "/" {
			key := base_text if len(base_text) > 0 else "/"
			append(&bt.statics, Build_Static{key = key, def = def, synthetic = true}) or_return
		}
	} else if len(text) == 0 {
		append(&bt.nodes[owner].edges[edge].leaf_w, def) or_return
	} else {
		base := build_static(bt, cur, text[:len(text) - 1]) or_return
		append(&bt.nodes[base].leaf_w, def) or_return
	}
	node := build_static(bt, cur, text) or_return
	append(&bt.nodes[node].wild, def) or_return
	return nil
}
