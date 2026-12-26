// The side pool of animation entries (animation.odin): lookup
// through the node's slot, allocation, eviction and release.
package ui

anim_id_hash :: proc(id: string) -> u64 {
	h: u64 = 1469598103934665603
	for i in 0..<len(id) {
		h = h ~ u64(id[i])
		h *= 1099511628211
	}
	return h
}

// anim_entry_for_node returns the entry of n in constant time, or
// nil. A slot since given to another node or generation misses.
anim_entry_for_node :: proc(ctx: ^Context, n: ^Node) -> ^Anim_Entry {
	if ctx == nil || n == nil {
		return nil
	}
	slot := int(n.anim_slot) - 1
	if slot < 0 || slot >= len(ctx.anims) {
		return nil
	}
	e := &ctx.anims[slot]
	if !e.used || e.generation != n.generation || &ctx.nodes[e.index] != n {
		return nil
	}
	return e
}

anim_entry_at :: proc(ctx: ^Context, idx: i32) -> ^Anim_Entry {
	return anim_entry_for_node(ctx, &ctx.nodes[idx])
}

anim_entry_find :: proc(ctx: ^Context, idx: i32, gen: u32, hash: u64) -> ^Anim_Entry {
	e := anim_entry_at(ctx, idx)
	if e == nil || e.generation != gen || e.id_hash != hash {
		return nil
	}
	return e
}

anim_entry_moving :: proc(e: ^Anim_Entry) -> bool {
	return e.from != e.to
}

// anim_entry_settled reports whether an entry has nothing in
// flight (every channel at its target, no scroll flight).
anim_entry_settled :: proc(e: ^Anim_Entry) -> bool {
	return !e.scroll_on && !anim_entry_moving(e)
}

// anim_entry_resting reports whether the entry holds nothing worth
// keeping: settled, painted, not hovered/pressed/focused and no
// wheel history. The value channel needs no memory at rest.
anim_entry_resting :: proc(e: ^Anim_Entry) -> bool {
	return anim_entry_settled(e) && !e.dirty && e.scroll_last_input_ns == 0 &&
		e.to[.Hover] == 0 && e.to[.Press] == 0 && e.to[.Focus] == 0
}

anim_entry_dead :: proc(ctx: ^Context, e: ^Anim_Entry) -> bool {
	if e.index < 0 || int(e.index) >= len(ctx.nodes) {
		return true
	}
	n := &ctx.nodes[e.index]
	return !n.used || n.staged_new || n.generation != e.generation
}

// anim_entry_alloc takes a free slot, else evicts a dead
// node's entry, else the first settled entry, else the first
// used slot (its transition restarts from rest - bounded pool
// behaviour, never a crash). Returns nil for an empty pool.
anim_entry_alloc :: proc(ctx: ^Context, idx: i32, n: ^Node) -> ^Anim_Entry {
	// Node.anim_slot is a u16 holding slot + 1.
	count := min(len(ctx.anims), int(max(u16)))
	if count == 0 {
		return nil
	}
	pick := -1
	for i in 0..<count {
		if !ctx.anims[i].used {
			pick = i
			break
		}
	}
	if pick < 0 {
		for i in 0..<count {
			if anim_entry_dead(ctx, &ctx.anims[i]) {
				pick = i
				break
			}
		}
	}
	if pick < 0 {
		for i in 0..<count {
			if anim_entry_settled(&ctx.anims[i]) {
				pick = i
				break
			}
		}
	}
	if pick < 0 {
		pick = 0
	}
	e := &ctx.anims[pick]
	e^ = {}
	e.used = true
	e.index = idx
	e.generation = n.generation
	e.id_hash = anim_id_hash(n.c_id)
	// The value rests at what is committed (on screen) now: a
	// toggle that loads on must not slide in from off.
	v := anim_value_target(n)
	e.from[.Value], e.to[.Value], e.val[.Value] = v, v, v
	n.anim_slot = u16(pick + 1)
	return e
}

anim_entry_release :: proc(n: ^Node, e: ^Anim_Entry) {
	e^ = {}
	n.anim_slot = 0
}

// anim_hold is called by a widget whose staged value differs from
// the committed one: it records the value still on screen, so the
// sync after commit has something to move from.
anim_hold :: proc(ctx: ^Context, idx: i32) {
	if anim_smooths(ctx) && anim_entry_at(ctx, idx) == nil {
		_ = anim_entry_alloc(ctx, idx, &ctx.nodes[idx])
	}
}
