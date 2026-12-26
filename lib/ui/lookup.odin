// Per-frame node lookup. An unchanged parent is walked by a cursor
// over its committed children. After the first miss they are indexed
// in an open-addressing table kept inside the node slab, so no
// allocator or Context growth is needed.
package ui

// Node.lookup_scan of a parent whose committed children are indexed.
LOOKUP_INDEXED :: i32(-2)
LOOKUP_SLOTS_PER_NODE :: 2

// lookup_key_hash mixes the parent index into the key and avalanches
// it, so the high bits used by range reduction are well mixed (the
// same key under many parents does not cluster).
lookup_key_hash :: proc(parent: i32, key: u64) -> u32 {
	x := u32(key) ~ u32(key >> 32) ~ (u32(parent) * 0x9e37_79b1)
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

// lookup_cursor returns the committed child p's cursor stands on, or
// nil. The cursor lives until the first miss, so all claims before it
// are the first children in order, and equal keys match in call order.
@(require_results)
lookup_cursor :: #force_inline proc(ctx: ^Context, p: ^Node) -> (i32, ^Node) {
	c := p.lookup_scan
	if c <= 0 {
		return -1, nil
	}
	return c, &ctx.nodes[c]
}

// lookup_find_slot returns the slot of the group (parent, key, kind),
// or the empty slot where it belongs, with that slot's owner.
@(require_results)
lookup_find_slot :: proc(ctx: ^Context, parent: i32, key: u64, kind: Kind) -> (slot: int, owner: i32) {
	cap := lookup_capacity(ctx)
	slot = lookup_start_slot(ctx, lookup_key_hash(parent, key))
	for {
		owner = lookup_slot_get(ctx, slot)
		if owner == 0 {
			return
		}
		n := &ctx.nodes[owner]
		if n.key == key && n.kind == kind && n.c_parent == parent {
			return
		}
		slot += 1
		if slot >= cap {
			slot = 0
		}
	}
}

// lookup_insert adds committed child idx to its group. A group is a
// ring through Node.dup_next in sibling order; its slot holds the
// last member, so the first is one link on.
lookup_insert :: proc(ctx: ^Context, parent: i32, idx: i32, n: ^Node) {
	if lookup_capacity(ctx) <= 0 {
		return
	}
	slot, last := lookup_find_slot(ctx, parent, n.key, n.kind)
	if last == 0 {
		n.dup_next = idx
	} else {
		l := &ctx.nodes[last]
		n.dup_next = l.dup_next
		l.dup_next = idx
	}
	lookup_slot_set(ctx, slot, idx)
}

// lookup_index_children indexes a parent's committed children, once
// per frame, when the cursor misses.
lookup_index_children :: proc(ctx: ^Context, p: ^Node, parent: i32) {
	p.lookup_scan = LOOKUP_INDEXED
	for c := p.c_first; c > 0; {
		n := &ctx.nodes[c]
		lookup_insert(ctx, parent, c, n)
		c = n.c_next
	}
}

// lookup_find_committed returns the first unclaimed committed child
// of an indexed parent with this key and kind, else -1. Claimed
// members leave the ring, so a group is walked once per frame.
@(require_results)
lookup_find_committed :: proc(ctx: ^Context, parent: i32, key: u64, kind: Kind) -> i32 {
	if lookup_capacity(ctx) <= 0 {
		return -1
	}
	_, last := lookup_find_slot(ctx, parent, key, kind)
	if last == 0 {
		return -1
	}
	l := &ctx.nodes[last]
	c := l.dup_next
	for {
		n := &ctx.nodes[c]
		if n.seen != ctx.frame_stamp {
			return c
		}
		if c == last {
			return -1
		}
		c = n.dup_next
		l.dup_next = c
	}
}

// claim_off_cursor claims a node the cursor did not offer: a committed
// child from the index, else a new slot. nil means Out_Of_Nodes.
@(require_results)
claim_off_cursor :: proc(ctx: ^Context, p: ^Node, parent: i32, kind: Kind, key: u64) -> (i32, ^Node) {
	if p.lookup_scan != LOOKUP_INDEXED {
		lookup_index_children(ctx, p, parent)
	}
	if c := lookup_find_committed(ctx, parent, key, kind); c >= 0 {
		n := &ctx.nodes[c]
		claim_node(ctx, p, n, c, parent, kind)
		return c, n
	}
	idx := alloc_slot(ctx)
	if idx < 0 {
		latch(ctx, Ui_Error.Out_Of_Nodes)
		return -1, nil
	}
	n := &ctx.nodes[idx]
	n.used = true
	n.staged_new = true
	n.prop_changed = true
	n.key = key
	claim_node(ctx, p, n, idx, parent, kind)
	return idx, n
}
