package ono

import "core:mem"
import vmem "core:mem/virtual"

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
tables_carve :: proc(c: ^Carver, f: ^Flat, slots: []Router_Slot, defs: []Router_Def, nkeys: int) -> Router_Tables {
	t: Router_Tables
	t.nodes = carve(c, Router_Node, len(f.nodes))
	t.kid_bytes = carve(c, u8, len(f.kid_bytes) + KIDS_PAD if len(f.nodes) > 0 else 0)
	t.edges = carve(c, Router_Edge, len(f.edges))
	t.back = carve(c, Router_Back, len(f.back))
	t.wides = carve(c, Router_Wide, len(f.wides))
	t.leaves = carve(c, Router_Leaf, len(f.leaves))
	t.entries = carve(c, u32, len(f.entries))
	t.routes = carve(c, Router_Route, len(defs))
	t.keys = carve(c, string, nkeys)
	t.text = carve(c, u8, len(f.text) + TEXT_PAD)
	t.slots = carve(c, Router_Slot, len(slots))
	return t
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
		return .Out_Of_Memory
	}
	arena: vmem.Arena
	vmem.arena_init_growing(&arena) or_return
	defer vmem.arena_destroy(&arena)
	scratch := vmem.arena_allocator(&arena)

	bt: Build_Tree
	build_tree_init(&bt, scratch) or_return
	for def, i in r.defs {
		tokens := pattern_tokens(def.pattern, scratch) or_return
		build_add(&bt, i, def.pattern, tokens[:]) or_return
	}
	f: Flat
	flat_init(&f, r.defs[:], scratch) or_return
	flatten_tree(&f, &bt, scratch) or_return
	t: Router_Tables
	slots := make([dynamic]Router_Slot, 0, 8, scratch) or_return
	flatten_statics(&f, &bt, &t, &slots, scratch) or_return
	for def in r.defs {
		t.methods |= u16(1) << u16(def.method)
	}

	size := Carver{}
	_ = tables_carve(&size, &f, slots[:], r.defs[:], nkeys)
	block := mem.alloc_bytes(size.used, 64, router_allocator(r)) or_return
	c := Carver{block = block}
	out := tables_carve(&c, &f, slots[:], r.defs[:], nkeys)
	out.block = block
	out.static_n, out.static_min, out.static_max = t.static_n, t.static_min, t.static_max
	out.slot_mask, out.seed, out.max_probe, out.methods = t.slot_mask, t.seed, t.max_probe, t.methods
	copy(out.nodes, f.nodes[:])
	copy(out.kid_bytes, f.kid_bytes[:])
	copy(out.edges, f.edges[:])
	copy(out.back, f.back[:])
	copy(out.wides, f.wides[:])
	copy(out.leaves, f.leaves[:])
	copy(out.entries, f.entries[:])
	copy(out.text, f.text[:])
	copy(out.slots, slots[:])
	k := 0
	for def, i in r.defs {
		out.routes[i] = Router_Route{keys = u32(k)}
		for name in def.param_names {
			out.keys[k] = name
			k += 1
		}
	}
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
