// Per-frame resolve lookup: an open-addressing hash table kept
// inside the node slab itself, so no allocator or Context growth
// is needed (Node stays 1088 bytes, Context unchanged).
package ui

// Flags packed in Node.lookup_flags, valid while lookup_stamp
// equals ctx.frame_stamp.
LOOKUP_IN_TABLE :: u8(1)
LOOKUP_CHILDREN :: u8(2)
LOOKUP_SCAN :: u8(4)
LOOKUP_SLOTS_PER_NODE :: 2

// lookup_id_hash hashes an id's full bytes (FNV-1a 32). Equality
// is always confirmed by comparing the whole string.
lookup_id_hash :: proc(id: string) -> u32 {
	h: u32 = 2166136261
	for i in 0 ..< len(id) {
		h = (h ~ u32(id[i])) * 16777619
	}
	return h
}

// lookup_key_hash mixes the parent index into the id hash and
// avalanches it so the high bits used by range reduction are well
// mixed (the same id under many parents does not cluster).
lookup_key_hash :: proc(parent: i32, id_hash: u32) -> u32 {
	x := id_hash ~ (u32(parent) * 0x9e37_79b1)
	x ~= x >> 16
	x *= 0x85eb_ca6b
	x ~= x >> 13
	x *= 0xc2b2_ae35
	x ~= x >> 16
	return x
}

// lookup_capacity is two slots per slab node, covering every
// node plus headroom for a low load factor.
lookup_capacity :: proc(ctx: ^Context) -> int {
	return LOOKUP_SLOTS_PER_NODE * len(ctx.nodes)
}

// lookup_slot_get reads a table slot, returning 0 for an empty or
// stale (earlier-frame) cell. The per-slot stamp keeps a stale cell
// from resurrecting when its owner node is re-inserted this frame.
@(require_results)
lookup_slot_get :: proc(ctx: ^Context, slot: int) -> i32 {
	n := &ctx.nodes[slot >> 1]
	i := slot & 1
	if n.lookup_slot_stamp[i] != ctx.frame_stamp {
		return 0
	}
	owner := n.lookup_slot_owner[i]
	if owner <= 0 || int(owner) >= len(ctx.nodes) {
		return 0
	}
	return owner
}

// lookup_slot_set writes table slot s into its owning node field.
lookup_slot_set :: proc(ctx: ^Context, slot: int, owner: i32) {
	n := &ctx.nodes[slot >> 1]
	i := slot & 1
	n.lookup_slot_owner[i] = owner
	n.lookup_slot_stamp[i] = ctx.frame_stamp
}

// lookup_start_slot maps a key hash to its first probe slot with
// multiply-and-shift range reduction (no per-probe 64-bit divide).
@(require_results)
lookup_start_slot :: proc(ctx: ^Context, hash: u32) -> int {
	cap := lookup_capacity(ctx)
	if cap <= 0 {
		return 0
	}
	return int((u64(hash) * u64(cap)) >> 32)
}

// lookup_insert adds node idx to the frame's table (at most once
// per node per frame; the capacity has more slots than nodes).
lookup_insert :: proc(ctx: ^Context, idx: i32, parent: i32) {
	cap := lookup_capacity(ctx)
	if cap <= 0 {
		return
	}
	n := &ctx.nodes[idx]
	if n.lookup_stamp != ctx.frame_stamp {
		n.lookup_stamp = ctx.frame_stamp
		n.lookup_flags = 0
	}
	if n.lookup_flags & LOOKUP_IN_TABLE != 0 {
		return
	}
	n.lookup_flags |= LOOKUP_IN_TABLE
	slot := lookup_start_slot(ctx, lookup_key_hash(parent, n.id_hash))
	for {
		if lookup_slot_get(ctx, slot) == 0 {
			lookup_slot_set(ctx, slot, idx)
			return
		}
		slot += 1
		if slot >= cap {
			slot = 0
		}
	}
}

// lookup_prepare_parent initialises a parent's frame state and its
// sequential scan cursor on the first resolve under that parent.
lookup_prepare_parent :: proc(ctx: ^Context, parent: i32) {
	p := &ctx.nodes[parent]
	if p.lookup_stamp != ctx.frame_stamp {
		p.lookup_stamp = ctx.frame_stamp
		p.lookup_flags = 0
		p.lookup_scan = -1
	}
	if p.lookup_flags & (LOOKUP_CHILDREN | LOOKUP_SCAN) != 0 {
		return
	}
	if !p.staged_new && p.c_first > 0 {
		p.lookup_flags |= LOOKUP_SCAN
		p.lookup_scan = p.c_first
	} else {
		p.lookup_scan = -1
		p.lookup_flags |= LOOKUP_CHILDREN // no committed children
	}
}

// lookup_try_scan matches the next committed sibling in build order:
// the unchanged-frame fast path, one direct string compare per resolve
// with no hash, table probe or table insert.
@(require_results)
lookup_try_scan :: proc(ctx: ^Context, parent: i32, id: string, kind: Kind) -> i32 {
	p := &ctx.nodes[parent]
	if p.lookup_flags & LOOKUP_SCAN == 0 || p.lookup_flags & LOOKUP_CHILDREN != 0 {
		return -1
	}
	c := p.lookup_scan
	if c <= 0 {
		return -1
	}
	n := &ctx.nodes[c]
	if !n.used || n.staged_new || n.seen == ctx.frame_stamp ||
	   n.kind != kind || n.c_id != id {
		return -1
	}
	return c
}

// lookup_index_children inserts a parent's committed children
// once per frame when the sequential fast path misses.
lookup_index_children :: proc(ctx: ^Context, parent: i32) {
	p := &ctx.nodes[parent]
	if p.lookup_stamp != ctx.frame_stamp {
		p.lookup_stamp = ctx.frame_stamp
		p.lookup_flags = 0
		p.lookup_scan = -1
	}
	if p.lookup_flags & LOOKUP_CHILDREN != 0 {
		return
	}
	p.lookup_flags |= LOOKUP_CHILDREN
	if p.staged_new {
		return // a new parent has no committed children
	}
	for c := p.c_first; c > 0; c = ctx.nodes[c].c_next {
		cn := &ctx.nodes[c]
		if !cn.used || cn.staged_new {
			continue
		}
		lookup_insert(ctx, c, parent)
	}
}

// lookup_find_staged returns a child already claimed under
// parent this frame with the same full id, else -1.
@(require_results)
lookup_find_staged :: proc(ctx: ^Context, parent: i32, id: string, id_hash: u32) -> i32 {
	cap := lookup_capacity(ctx)
	if cap <= 0 {
		return -1
	}
	slot := lookup_start_slot(ctx, lookup_key_hash(parent, id_hash))
	for {
		owner := lookup_slot_get(ctx, slot)
		if owner == 0 {
			return -1
		}
		n := &ctx.nodes[owner]
		if n.id_hash == id_hash && n.used && n.seen == ctx.frame_stamp &&
		   n.s_parent == parent && n.s_id == id {
			return owner
		}
		slot += 1
		if slot >= cap {
			slot = 0
		}
	}
}

// lookup_find_committed returns an unclaimed committed child of
// parent with the matching full id and kind, else -1.
@(require_results)
lookup_find_committed :: proc(ctx: ^Context, parent: i32, id: string, kind: Kind, id_hash: u32) -> i32 {
	cap := lookup_capacity(ctx)
	if cap <= 0 {
		return -1
	}
	slot := lookup_start_slot(ctx, lookup_key_hash(parent, id_hash))
	for {
		owner := lookup_slot_get(ctx, slot)
		if owner == 0 {
			return -1
		}
		n := &ctx.nodes[owner]
		if n.id_hash == id_hash && n.used && !n.staged_new && n.seen != ctx.frame_stamp &&
		   n.kind == kind && n.c_parent == parent && n.c_id == id {
			return owner
		}
		slot += 1
		if slot >= cap {
			slot = 0
		}
	}
}
