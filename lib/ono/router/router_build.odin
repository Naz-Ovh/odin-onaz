package router

import "core:mem"

// The builder is the pointer-free-ish tree that router_compile fills from the
// definitions and then flattens. It lives in a scratch arena and is thrown away.

// A route in the builder is a ref: the definition index, and the number of values a match at that
// place takes above ENTRY_BITS. It is the same number as the packed entry of the tables. A place
// has two lists: the routes that end exactly there, and the synthetic ones, which come second:
// a `*` that matches nothing, an optional parameter that is left out, a trailing slash that is ignored.

// RULE_PLAIN and RULE_STAR are Build_Edge.rule of a plain `:param` and of a middle `*`. A rule is its index.
@(private)
RULE_PLAIN :: -1
@(private)
RULE_STAR :: -2

@(private)
build_ref :: proc(def, values: int) -> int {
	return def | values << ENTRY_BITS
}

// Build_Edge is a parameter segment below a node. The parameter takes the slash after
// it, so next is the node for the text behind that slash. It starts with no text.
@(private)
Build_Edge :: struct {
	next:   int,
	rule:   int, // RULE_PLAIN, RULE_STAR, or the index of a rule.
	leaf:   [dynamic]int, // Routes that end with this parameter.
	leaf_w: [dynamic]int, // Synthetic routes that end with it.
}

@(private)
Build_Node :: struct {
	text:   string,
	kids:   [dynamic]int, // Static children, sorted by first byte.
	edges:  [dynamic]Build_Edge, // Rules in order of registration, then the plain `:param`, then the middle `*`.
	leaf:   [dynamic]int, // Routes that end after text.
	leaf_w: [dynamic]int, // Synthetic routes that end after text.
	wild:   [dynamic]int, // Routes with a `*` after text.
}

// Build_Static is a route that one whole path decides: a route with no parameter,
// or the path in front of a `*` that has no parameter before it.
@(private)
Build_Static :: struct {
	key:       string,
	ref:       int,
	synthetic: bool, // The route answers only if no other one does: see above.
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

// build_edge returns the edge of node for a rule (or RULE_PLAIN, RULE_STAR), which it creates on first use.
// The edges stay in the order of the match rules: rules by registration, the plain `:param`, the `*`.
@(private)
build_edge :: proc(bt: ^Build_Tree, node: int, rule: int) -> (edge: int, err: mem.Allocator_Error) {
	for e, i in bt.nodes[node].edges {
		if e.rule == rule {
			return i, nil
		}
	}
	a := bt.allocator
	next := build_new_node(bt, "") or_return
	e := Build_Edge{
		next   = next,
		rule   = rule,
		leaf   = make([dynamic]int, 0, 0, a) or_return,
		leaf_w = make([dynamic]int, 0, 0, a) or_return,
	}
	edges := &bt.nodes[node].edges
	pos := len(edges)
	for other, i in edges {
		// The new edge goes before the first edge of a later kind.
		if (rule >= 0 && other.rule < 0) || (rule == RULE_PLAIN && other.rule == RULE_STAR) {
			pos = i
			break
		}
	}
	inject_at(edges, pos, e) or_return
	return pos, nil
}

// build_add inserts one route. A pattern of static text only is kept apart, for the hash table.
// synthetic puts the route in the second list of its place.
@(private)
build_add :: proc(bt: ^Build_Tree, ref: int, tokens: []Router_Token, synthetic: bool) -> mem.Allocator_Error {
	if len(tokens) == 1 {
		append(&bt.statics, Build_Static{key = tokens[0].text, ref = ref, synthetic = synthetic}) or_return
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
				return build_wild(bt, ref, cur, owner, edge, text)
			}
			cur = build_static(bt, cur, text) or_return
			if i == last {
				append(&bt.nodes[cur].leaf_w if synthetic else &bt.nodes[cur].leaf, ref) or_return
			}
		case .Param, .Star:
			edge = build_edge(bt, cur, tok.rule if tok.kind == .Param else RULE_STAR) or_return
			owner = cur
			cur = bt.nodes[owner].edges[edge].next
			if i == last {
				e := &bt.nodes[owner].edges[edge]
				append(&e.leaf_w if synthetic else &e.leaf, ref) or_return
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
build_wild :: proc(bt: ^Build_Tree, ref: int, cur, owner, edge: int, text: string) -> mem.Allocator_Error {
	if owner < 0 {
		base_text := text[:len(text) - 1]
		// The pattern `//*` has one empty segment before its `*`. No path has exactly that, as "/" has none.
		if base_text != "/" {
			key := base_text if len(base_text) > 0 else "/"
			append(&bt.statics, Build_Static{key = key, ref = ref, synthetic = true}) or_return
		}
	} else if len(text) == 0 {
		append(&bt.nodes[owner].edges[edge].leaf_w, ref) or_return
	} else {
		base := build_static(bt, cur, text[:len(text) - 1]) or_return
		append(&bt.nodes[base].leaf_w, ref) or_return
	}
	node := build_static(bt, cur, text) or_return
	append(&bt.nodes[node].wild, ref) or_return
	return nil
}
