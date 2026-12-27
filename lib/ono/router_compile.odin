package ono

import "core:mem"
import vmem "core:mem/virtual"
import "core:strings"

// MAX_PATTERN_BYTES bounds the pattern text of one router, so that every table index fits in 32 bits.
@(private)
MAX_PATTERN_BYTES :: 1 << 28

// Carver cuts typed slices out of one block. With no block it only adds up the size.
@(private)
Carver :: struct {
	block: []u8,
	used:  int,
}

@(private)
carve :: proc(c: ^Carver, $T: typeid, n: int) -> []T {
	c.used = mem.align_forward_int(c.used, align_of(T))
	start := c.used
	c.used += n * size_of(T)
	if c.block == nil || n == 0 {
		return nil
	}
	return mem.slice_ptr((^T)(&c.block[start]), n)
}

@(private)
tables_carve :: proc(c: ^Carver, f: ^Flat, slots: []Router_Slot, r: ^Router, nkeys: int) -> Router_Tables {
	t: Router_Tables
	t.nodes = carve(c, Router_Node, len(f.nodes))
	t.kid_bytes = carve(c, u8, len(f.kid_bytes) + KIDS_PAD if len(f.nodes) > 0 else 0)
	t.edges = carve(c, Router_Edge, len(f.edges))
	t.back = carve(c, Router_Back, len(f.back))
	t.wides = carve(c, Router_Wide, len(f.wides))
	t.leaves = carve(c, Router_Leaf, len(f.leaves))
	t.entries = carve(c, u32, len(f.entries))
	t.routes = carve(c, Router_Route, len(r.defs))
	t.keys = carve(c, string, nkeys)
	t.text = carve(c, u8, len(f.text) + TEXT_PAD)
	t.slots = carve(c, Router_Slot, len(slots))
	t.rules = carve(c, Router_Rule, len(r.rules))
	ntrans := 0
	for rule in r.rules {
		ntrans += len(rule.dfa.trans)
	}
	t.rule_trans = carve(c, u16, ntrans)
	t.rule_cls = carve(c, u8, 256 * len(r.rules))
	t.edge_rules = carve(c, u32, len(f.edge_rules))
	return t
}

// tables_fill copies the flat tables, the rules and the names of the routes into the carved block.
@(private)
tables_fill :: proc(out: ^Router_Tables, f: ^Flat, slots: []Router_Slot, r: ^Router) {
	copy(out.nodes, f.nodes[:])
	copy(out.kid_bytes, f.kid_bytes[:])
	copy(out.edges, f.edges[:])
	copy(out.edge_rules, f.edge_rules[:])
	copy(out.back, f.back[:])
	copy(out.wides, f.wides[:])
	copy(out.leaves, f.leaves[:])
	copy(out.entries, f.entries[:])
	copy(out.text, f.text[:])
	copy(out.slots, slots)
	k := 0
	for def, i in r.defs {
		drops := u32(0)
		for name in def.param_names {
			out.keys[k] = name
			drops = ROUTE_DROPS if len(name) == 0 else drops
			k += 1
		}
		out.routes[i] = Router_Route{keys = u32(k - len(def.param_names)) | drops}
	}
	at := 0
	for &rule, i in r.rules {
		copy(out.rule_trans[at:], rule.dfa.trans)
		copy(out.rule_cls[256 * i:], rule.dfa.classes[:])
		out.rules[i] = Router_Rule{
			trans       = u32(at),
			len         = u32(len(rule.dfa.trans)),
			classes     = u32(256 * i),
			ncls        = u32(rule.dfa.ncls),
			start       = u32(rule.dfa.start),
			accept_from = u32(rule.dfa.accept_from),
		}
		at += len(rule.dfa.trans)
	}
	out.customs = r.customs[:]
}

// cut_tokens returns the tokens of a pattern with only its first `kept` optional parameters, where
// required values come before the optional ones. A parameter takes the slash after it, and the
// static text in front of it ends with the slash before it, so that slash goes with the cut.
@(private)
cut_tokens :: proc(tokens: []Router_Token, required, kept: int, allocator: mem.Allocator) -> (cut: []Router_Token, err: mem.Allocator_Error) {
	slot := 0
	for tok, i in tokens {
		if tok.kind == .Static {
			continue
		}
		if slot == required + kept {
			if kept > 0 {
				return tokens[:i - 1], nil // Without the slash between the last kept parameter and the next one.
			}
			return trim_slash(tokens[:i], allocator)
		}
		slot += 1
	}
	return tokens, nil
}

// trim_slash returns tokens without their last slash: the pattern "/a/" becomes "/a". The root stays "/".
@(private)
trim_slash :: proc(tokens: []Router_Token, allocator: mem.Allocator) -> (out: []Router_Token, err: mem.Allocator_Error) {
	last := len(tokens) - 1
	text := tokens[last].text
	if last == 0 && text == "/" {
		return tokens, nil
	}
	if last > 0 && text == "/" {
		return tokens[:last], nil // The slash behind a parameter.
	}
	out = make([]Router_Token, len(tokens), allocator) or_return
	copy(out, tokens)
	out[last].text = text[:len(text) - 1]
	return out, nil
}

// slash_alias returns the tokens of the pattern with its trailing slash toggled, or nil when there
// is none: the root, and a pattern that ends in `*`.
@(private)
slash_alias :: proc(tokens: []Router_Token, allocator: mem.Allocator) -> (out: []Router_Token, err: mem.Allocator_Error) {
	last := tokens[len(tokens) - 1]
	switch last.kind {
	case .Wild:
		return nil, nil
	case .Static:
		if len(tokens) == 1 && last.text == "/" {
			return nil, nil
		}
		if last.text[len(last.text) - 1] == '/' {
			return trim_slash(tokens, allocator)
		}
		out = make([]Router_Token, len(tokens), allocator) or_return
		copy(out, tokens)
		out[len(out) - 1].text = strings.concatenate({last.text, "/"}, allocator) or_return
		return out, nil
	case .Param, .Star:
		out = make([]Router_Token, len(tokens) + 1, allocator) or_return
		copy(out, tokens)
		out[len(tokens)] = Router_Token{kind = .Static, text = "/", rule = -1}
		return out, nil
	}
	return nil, nil
}

// build_def adds the routes of one definition: the whole pattern, the shorter patterns that leave
// optional parameters out, and, when a trailing slash is ignored, each of them with the slash toggled.
@(private)
build_def :: proc(bt: ^Build_Tree, r: ^Router, index: int, allocator: mem.Allocator) -> mem.Allocator_Error {
	def := &r.defs[index]
	tokens := pattern_tokens(def.pattern, r.rules[:], allocator) or_return
	slots := len(def.param_names)
	optional := int(def.optional)
	for kept in 0 ..= optional {
		shown := tokens[:]
		ref := build_ref(index, slots)
		if kept < optional {
			shown = cut_tokens(tokens[:], slots - optional, kept, allocator) or_return
			ref = build_ref(index, slots - optional + kept)
		}
		build_add(bt, ref, shown, kept < optional) or_return
		if r.ignore_slash {
			alias := slash_alias(shown, allocator) or_return
			if len(alias) > 0 {
				build_add(bt, ref, alias, true) or_return
			}
		}
	}
	return nil
}

// compile_tables builds the tables of r from its definitions into one block of r's allocator.
@(private)
compile_tables :: proc(r: ^Router) -> mem.Allocator_Error {
	total := len(r.defs)
	nkeys := 0
	for def in r.defs {
		total += len(def.pattern)
		nkeys += len(def.param_names)
	}
	if total > MAX_PATTERN_BYTES {
		return .Invalid_Argument
	}
	arena: vmem.Arena
	vmem.arena_init_growing(&arena) or_return
	defer vmem.arena_destroy(&arena)
	scratch := vmem.arena_allocator(&arena)

	bt: Build_Tree
	build_tree_init(&bt, scratch) or_return
	for i in 0 ..< len(r.defs) {
		build_def(&bt, r, i, scratch) or_return
	}
	f: Flat
	flat_init(&f, r.defs[:], scratch) or_return
	flatten_tree(&f, &bt, scratch) or_return
	t: Router_Tables
	slots := make([dynamic]Router_Slot, 0, 8, scratch) or_return
	flatten_statics(&f, &bt, &t, &slots, scratch) or_return
	for def in r.defs {
		t.methods |= u32(1) << u32(def.bit)
	}

	size := Carver{}
	_ = tables_carve(&size, &f, slots[:], r, nkeys)
	block := mem.alloc_bytes(size.used, 64, router_allocator(r)) or_return
	c := Carver{block = block}
	out := tables_carve(&c, &f, slots[:], r, nkeys)
	out.block = block
	out.static_n, out.static_min, out.static_max = t.static_n, t.static_min, t.static_max
	out.slot_mask, out.seed, out.max_probe, out.methods = t.slot_mask, t.seed, t.max_probe, t.methods
	tables_fill(&out, &f, slots[:], r)
	if !tables_check(&out, scratch) {
		mem.free_bytes(block, router_allocator(r))
		return .Invalid_Argument
	}
	r.tables = out
	return nil
}

// tables_release frees the block of the compiled tables.
@(private)
tables_release :: proc(r: ^Router) {
	if r.tables.block != nil {
		mem.free_bytes(r.tables.block, router_allocator(r))
	}
	r.tables = {}
}

// router_compiled_bytes returns the size of the compiled tables, or 0 before router_compile.
router_compiled_bytes :: proc(r: ^Router) -> int {
	if r == nil {
		return 0
	}
	return len(r.tables.block)
}
