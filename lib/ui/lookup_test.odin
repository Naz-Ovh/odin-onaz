#+build !js
// Resolve lookup tests: randomized differential checking against
// plain sibling scans, repeated ids, colliding table slots, same
// ids under two parents, rollback and frame-stamp wrap.
package ui

import "core:testing"

// resolve_new is resolve_at for an explicit id, with the frame's error.
resolve_new :: proc(ctx: ^Context, id: string, kind: Kind) -> (i32, Error) {
	idx, _ := resolve_at(ctx, {id = id}, kind, #location())
	return idx, ctx.latched
}

// resolve_ref is resolve by linear scan: the behavioural oracle for
// the differential test (same errors, same nodes). Equal ids match
// in sibling order.
@(require_results)
resolve_ref :: proc(ctx: ^Context, id: string, kind: Kind) -> (i32, Error) {
	if !ctx.in_frame || ctx.latched != nil {
		return -1, latch(ctx, Ui_Error.Frame_Order)
	}
	parent := stack_parent(ctx)
	for c := ctx.nodes[parent].c_first; c >= 0; c = ctx.nodes[c].c_next {
		n := &ctx.nodes[c]
		if n.used && !n.staged_new && n.kind == kind && n.c_id == id && n.seen != ctx.frame_stamp {
			claim_node(ctx, &ctx.nodes[parent], n, c, parent, kind)
			packed, perr := pack_string(ctx, id)
			if perr != nil {
				latch(ctx, perr)
				return c, ctx.latched
			}
			ctx.nodes[c].s_id = packed
			return c, nil
		}
	}
	idx := alloc_slot(ctx)
	if idx < 0 {
		latch(ctx, Ui_Error.Out_Of_Nodes)
		return -1, ctx.latched
	}
	n := &ctx.nodes[idx]
	n.used = true
	n.staged_new = true
	n.prop_changed = true
	n.key = key_of_id(id)
	claim_node(ctx, &ctx.nodes[parent], n, idx, parent, kind)
	packed, perr := pack_string(ctx, id)
	if perr != nil {
		latch(ctx, perr)
		return idx, ctx.latched
	}
	n.s_id = packed
	return idx, nil
}

Test_Rng :: struct {
	state: u64,
}

next_u32 :: proc(rng: ^Test_Rng, mod: u32) -> u32 {
	rng.state = rng.state * 6364136223846793005 + 1442695040888963407
	return u32((rng.state >> 32) % u64(mod))
}

Op_Action :: enum {
	Open,
	Close,
	Resolve,
	Fail,
}

Frame_Op :: struct {
	action: Op_Action,
	id:     string,
	kind:   Kind,
}

test_leaf_ids := [12]string{"a", "b", "c", "d", "e", "f", "g", "h", "i", "j", "k", "l"}
test_sib_ids := [5]string{"z0", "z1", "z2", "z3", "z4"}
test_box_ids := [4]string{"box0", "box1", "box2", "box3"}

pick_leaf :: proc(rng: ^Test_Rng, used: ^[12]bool) -> (string, bool) {
	for _ in 0 ..< 64 {
		i := int(next_u32(rng, 12))
		if !used[i] {
			used[i] = true
			return test_leaf_ids[i], true
		}
	}
	return "", false
}

gen_frame_ops :: proc(rng: ^Test_Rng, frame: int, ops: ^[dynamic]Frame_Op) {
	clear(ops)
	if frame % 11 == 5 {
		// A failing frame: the primitives after the error do nothing.
		append(ops, Frame_Op{action = .Fail}, Frame_Op{action = .Resolve, id = "a", kind = .Label})
		return
	}
	used_root: [12]bool
	root_ids: [6]string
	root_kinds: [6]Kind
	root_n := 0
	box_count := int(next_u32(rng, 3))
	for _ in 0 ..< box_count {
		append(ops, Frame_Op{
			action = .Open,
			id     = test_box_ids[next_u32(rng, 4)],
			kind   = .Container,
		})
		used_box: [12]bool
		n := int(next_u32(rng, 5))
		last_id := ""
		last_kind := Kind.Label
		for _ in 0 ..< n {
			id, ok := pick_leaf(rng, &used_box)
			if !ok {
				break
			}
			kind := Kind.Label if next_u32(rng, 2) == 0 else Kind.Button
			append(ops, Frame_Op{action = .Resolve, id = id, kind = kind})
			last_id, last_kind = id, kind
		}
		if frame % 7 == 3 && len(last_id) > 0 {
			dup_kind := Kind.Button if last_kind == .Label else Kind.Label
			append(ops, Frame_Op{action = .Resolve, id = last_id, kind = dup_kind})
			append(ops, Frame_Op{action = .Resolve, id = last_id, kind = last_kind})
		}
		append(ops, Frame_Op{action = .Close})
	}
	root_want := int(next_u32(rng, 6))
	for _ in 0 ..< root_want {
		id, ok := pick_leaf(rng, &used_root)
		if !ok {
			break
		}
		kind := Kind.Label if next_u32(rng, 2) == 0 else Kind.Button
		append(ops, Frame_Op{action = .Resolve, id = id, kind = kind})
		root_ids[root_n] = id
		root_kinds[root_n] = kind
		root_n += 1
	}
	if frame % 7 == 3 && root_n > 0 {
		dup_kind := Kind.Button if root_kinds[0] == .Label else Kind.Label
		append(ops, Frame_Op{action = .Resolve, id = root_ids[0], kind = dup_kind})
		append(ops, Frame_Op{action = .Resolve, id = root_ids[0], kind = root_kinds[0]})
	}
	if frame % 13 == 7 {
		// Leave one container open so frame_end sees Frame_Order.
		append(ops, Frame_Op{action = .Open, id = "dangling", kind = .Container})
	}
}

stage_minimal :: proc(ctx: ^Context, idx: i32) {
	n := &ctx.nodes[idx]
	n.s_visible = true
	n.s_gap = -1
	n.s_pad = -1
	n.s_align = .Stretch
	n.s_min_width = 0
	n.s_grow = 0
}

compare_same_state :: proc(t: ^testing.T, a, b: ^Rig, frame: int, tag: string) {
	testing.expectf(t, a.ctx.frame_stamp == b.ctx.frame_stamp,
		"frame %d %s frame_stamp a=%d b=%d", frame, tag, a.ctx.frame_stamp, b.ctx.frame_stamp)
	testing.expectf(t, a.ctx.free_head == b.ctx.free_head,
		"frame %d %s free_head a=%d b=%d", frame, tag, a.ctx.free_head, b.ctx.free_head)
	testing.expectf(t, a.ctx.stage_high == b.ctx.stage_high,
		"frame %d %s stage_high a=%d b=%d", frame, tag, a.ctx.stage_high, b.ctx.stage_high)
	testing.expectf(t, a.ctx.commit_high == b.ctx.commit_high,
		"frame %d %s commit_high a=%d b=%d", frame, tag, a.ctx.commit_high, b.ctx.commit_high)
	testing.expectf(t, a.ctx.half_a == b.ctx.half_a,
		"frame %d %s half_a differs", frame, tag)
	testing.expectf(t, a.ctx.stack_len == b.ctx.stack_len,
		"frame %d %s stack_len a=%d b=%d", frame, tag, a.ctx.stack_len, b.ctx.stack_len)
	for i in 0 ..< min(a.ctx.stack_len, b.ctx.stack_len) {
		testing.expectf(t, a.ctx.stack[i] == b.ctx.stack[i],
			"frame %d %s stack[%d] a=%d b=%d", frame, tag, i, a.ctx.stack[i], b.ctx.stack[i])
	}
	for i in 0 ..< len(a.ctx.nodes) {
		na := &a.ctx.nodes[i]
		nb := &b.ctx.nodes[i]
		same := na.used == nb.used && na.staged_new == nb.staged_new &&
			na.generation == nb.generation && na.kind == nb.kind && na.seen == nb.seen &&
			na.c_parent == nb.c_parent && na.c_first == nb.c_first &&
			na.c_last == nb.c_last && na.c_next == nb.c_next &&
			na.s_parent == nb.s_parent && na.s_first == nb.s_first &&
			na.s_last == nb.s_last && na.s_next == nb.s_next &&
			na.free_next == nb.free_next &&
			na.c_id == nb.c_id && na.s_id == nb.s_id &&
			na.c_text == nb.c_text && na.s_text == nb.s_text &&
			na.c_name == nb.c_name && na.s_name == nb.s_name &&
			na.c_visible == nb.c_visible && na.s_visible == nb.s_visible &&
			na.c_gap == nb.c_gap && na.s_gap == nb.s_gap &&
			na.c_pad == nb.c_pad && na.s_pad == nb.s_pad &&
			na.c_align == nb.c_align && na.s_align == nb.s_align &&
			na.c_rect == nb.c_rect && na.s_rect == nb.s_rect &&
			na.c_clip == nb.c_clip && na.s_clip == nb.s_clip &&
			na.prop_changed == nb.prop_changed
		if !same {
			testing.expectf(t, false,
				"frame %d %s node %d differs: used %v/%v staged %v/%v gen %d/%d kind %v/%v seen %d/%d cfirst %d/%d sfirst %d/%d ids %q/%q",
				frame, tag, i, na.used, nb.used, na.staged_new, nb.staged_new,
				na.generation, nb.generation, na.kind, nb.kind, na.seen, nb.seen,
				na.c_first, nb.c_first, na.s_first, nb.s_first, na.c_id, nb.c_id)
			return
		}
	}
}

run_ops_pair :: proc(t: ^testing.T, a, b: ^Rig, ops: []Frame_Op, frame: int) -> (bool, Error) {
	testing.expectf(t, frame_begin(&a.ctx, rig_canvas(a), 200, 200, 1000) == nil,
		"frame %d a begin", frame)
	testing.expectf(t, frame_begin(&b.ctx, rig_canvas(b), 200, 200, 1000) == nil,
		"frame %d b begin", frame)
	for op, oi in ops {
		switch op.action {
		case .Open:
			ia, ea := resolve_new(&a.ctx, op.id, .Container)
			ib, eb := resolve_ref(&b.ctx, op.id, .Container)
			testing.expectf(t, ia == ib && ea == eb,
				"frame %d op %d open %q: a=(%d,%v) b=(%d,%v)", frame, oi, op.id, ia, ea, ib, eb)
			if ea != nil {
				break
			}
			stage_minimal(&a.ctx, ia)
			stage_minimal(&b.ctx, ib)
			a.ctx.stack[a.ctx.stack_len] = ia
			a.ctx.stack_len += 1
			b.ctx.stack[b.ctx.stack_len] = ib
			b.ctx.stack_len += 1
		case .Fail:
			latch(&a.ctx, Ui_Error.Bad_Input)
			latch(&b.ctx, Ui_Error.Bad_Input)
		case .Close:
			if a.ctx.stack_len > 1 {
				a.ctx.stack_len -= 1
			}
			if b.ctx.stack_len > 1 {
				b.ctx.stack_len -= 1
			}
		case .Resolve:
			ia, ea := resolve_new(&a.ctx, op.id, op.kind)
			ib, eb := resolve_ref(&b.ctx, op.id, op.kind)
			testing.expectf(t, ia == ib && ea == eb,
				"frame %d op %d resolve %q %v: a=(%d,%v) b=(%d,%v)",
				frame, oi, op.id, op.kind, ia, ea, ib, eb)
			if ea != nil {
				break
			}
			stage_minimal(&a.ctx, ia)
			stage_minimal(&b.ctx, ib)
		}
	}
	ca, ea := frame_end(&a.ctx)
	cb, eb := frame_end(&b.ctx)
	testing.expectf(t, ca == cb && ea == eb,
		"frame %d end: a=(%v,%v) b=(%v,%v)", frame, ca, ea, cb, eb)
	if context_needs_ack(&a.ctx) {
		testing.expectf(t, context_present_ack(&a.ctx, true) == nil, "frame %d a ack", frame)
	}
	if context_needs_ack(&b.ctx) {
		testing.expectf(t, context_present_ack(&b.ctx, true) == nil, "frame %d b ack", frame)
	}
	compare_same_state(t, a, b, frame, "post")
	return ca, ea
}

@(test)
test_lookup_randomized_matches_reference :: proc(t: ^testing.T) {
	a := rig_make(t, 96, 16384)
	defer rig_free(a)
	b := rig_make(t, 96, 16384)
	defer rig_free(b)
	rng := Test_Rng{state = 0x9e3779b97f4a7c15}
	ops: [dynamic]Frame_Op
	defer delete(ops)
	for frame in 0 ..< 90 {
		gen_frame_ops(&rng, frame, &ops)
		_, _ = run_ops_pair(t, a, b, ops[:], frame)
	}
	// Scripted fast-path misses: first, middle and last committed
	// sibling, each followed by a repeat of a child from this
	// frame (mid/last repeat a child claimed before the miss).
	clear(&ops)
	append(&ops, Frame_Op{action = .Open, id = "pz", kind = .Container})
	for i in 0 ..< 5 {
		id := test_sib_ids[i]
		append(&ops, Frame_Op{action = .Resolve, id = id, kind = .Label})
	}
	append(&ops, Frame_Op{action = .Close})
	ca, ea := run_ops_pair(t, a, b, ops[:], 200)
	testing.expect(t, ca && ea == nil, "scripted sibling tree commits")

	// Miss at the first sibling z0 (new id mismatches cursor z0),
	// then claim z0 via the index and repeat it.
	clear(&ops)
	append(&ops, Frame_Op{action = .Open, id = "pz", kind = .Container})
	append(&ops, Frame_Op{action = .Resolve, id = "znew-first", kind = .Label})
	append(&ops, Frame_Op{action = .Resolve, id = "z0", kind = .Label})
	append(&ops, Frame_Op{action = .Resolve, id = "z0", kind = .Label})
	append(&ops, Frame_Op{action = .Close})
	ca, ea = run_ops_pair(t, a, b, ops[:], 201)
	testing.expect(t, ca && ea == nil, "first-sibling miss then repeat")

	// Miss at the middle sibling z2 after claiming z0/z1, then
	// repeat z0 claimed before the miss.
	clear(&ops)
	append(&ops, Frame_Op{action = .Open, id = "pz", kind = .Container})
	append(&ops, Frame_Op{action = .Resolve, id = "z0", kind = .Label})
	append(&ops, Frame_Op{action = .Resolve, id = "z1", kind = .Label})
	append(&ops, Frame_Op{action = .Resolve, id = "znew-mid", kind = .Label})
	append(&ops, Frame_Op{action = .Resolve, id = "z0", kind = .Label})
	append(&ops, Frame_Op{action = .Close})
	ca, ea = run_ops_pair(t, a, b, ops[:], 202)
	testing.expect(t, ca && ea == nil, "middle-sibling miss then repeat of claimed child")

	// Miss at the last sibling z4 after claiming z0..z3, then
	// repeat z1 claimed before the miss.
	clear(&ops)
	append(&ops, Frame_Op{action = .Open, id = "pz", kind = .Container})
	for i in 0 ..< 4 {
		append(&ops, Frame_Op{action = .Resolve, id = test_sib_ids[i], kind = .Label})
	}
	append(&ops, Frame_Op{action = .Resolve, id = "znew-last", kind = .Label})
	append(&ops, Frame_Op{action = .Resolve, id = "z1", kind = .Label})
	append(&ops, Frame_Op{action = .Close})
	ca, ea = run_ops_pair(t, a, b, ops[:], 203)
	testing.expect(t, ca && ea == nil, "last-sibling miss then repeat of claimed child")
}

@(test)
test_lookup_hidden_duplicate_and_kind_change :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	frame_one :: proc(t: ^testing.T, r: ^Rig) {
		testing.expect(t, frame_begin(&r.ctx, rig_canvas(r), 200, 200, 1000) == nil)
		column(&r.ctx, {id = "box"})
		label(&r.ctx, "A", {id = "a"})
		end(&r.ctx)
		cm, fe := frame_end(&r.ctx)
		testing.expect(t, cm && fe == nil, "label frame commits")
		if context_needs_ack(&r.ctx) {
			testing.expect(t, context_present_ack(&r.ctx, true) == nil, "ack")
		}
	}
	frame_one(t, r)
	old_idx := find_id(&r.ctx, "a")
	old_gen := r.ctx.nodes[old_idx].generation
	old_h := handle_of(&r.ctx, old_idx)
	expect_node_ok :: proc(t: ^testing.T, r: ^Rig, h: Node_Handle, ok: bool) {
		testing.expect(t, node_ok(&r.ctx, i32(h.index), h.generation) == ok, "handle liveness")
	}
	expect_node_ok(t, r, old_h, true)
	// Button "a" is a new node, then label "a" still finds the
	// committed label: kind is part of identity.
	testing.expect(t, frame_begin(&r.ctx, rig_canvas(r), 200, 200, 1000) == nil)
	column(&r.ctx, {id = "box"})
	_ = button(&r.ctx, "A", {id = "a"})
	testing.expect(t, r.ctx.latched == nil, "new button a is accepted")
	label(&r.ctx, "A", {id = "a"})
	testing.expect(t, r.ctx.latched == nil, "the same id of another kind is accepted")
	testing.expect(t, r.ctx.nodes[old_idx].seen == r.ctx.frame_stamp, "label claimed its committed node")
	label(&r.ctx, "")
	testing.expect(t, r.ctx.latched == nil, "no id is fine")
	end(&r.ctx)
	end(&r.ctx) // a stray end fails the frame
	cm, fe := frame_end(&r.ctx)
	testing.expect(t, !cm && fe == Ui_Error.Frame_Order, "failed frame rolls back")
	testing.expect(t, find_id(&r.ctx, "a") == old_idx, "committed label survives rollback")
	expect_node_ok(t, r, old_h, true)
	testing.expect(t, r.ctx.nodes[old_idx].generation == old_gen, "rollback keeps generation")
	// After rollback the old committed label is found again.
	frame_one(t, r)
	testing.expect(t, find_id(&r.ctx, "a") == old_idx, "label claimed by identity after rollback")
	testing.expect(t, r.ctx.nodes[old_idx].generation == old_gen, "identity keeps generation")
	// Kind change drops the node of the old kind.
	testing.expect(t, frame_begin(&r.ctx, rig_canvas(r), 200, 200, 1000) == nil)
	column(&r.ctx, {id = "box"})
	_ = button(&r.ctx, "A", {id = "a"})
	testing.expect(t, r.ctx.latched == nil, "button kind change accepted")
	end(&r.ctx)
	cm2, fe2 := frame_end(&r.ctx)
	testing.expect(t, cm2 && fe2 == nil, "kind change frame commits")
	if context_needs_ack(&r.ctx) {
		testing.expect(t, context_present_ack(&r.ctx, true) == nil, "ack")
	}
	new_idx := find_id(&r.ctx, "a")
	testing.expect(t, new_idx >= 0 && r.ctx.nodes[new_idx].kind == .Button, "a is now a button")
	expect_node_ok(t, r, old_h, false)
}

@(test)
test_lookup_same_id_two_parents_single_claim :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	build :: proc(t: ^testing.T, r: ^Rig, reversed: bool) -> (bool, Error) {
		testing.expect(t, frame_begin(&r.ctx, rig_canvas(r), 200, 200, 1000) == nil)
		ids := [2]string{"p1", "p2"}
		order := [2]int{0, 1}
		if reversed {
			order = [2]int{1, 0}
		}
		for oi in order {
			id := ids[oi]
			column(&r.ctx, {id = id})
			_ = button(&r.ctx, "X", {id = "x"})
			end(&r.ctx)
		}
		cm, fe := frame_end(&r.ctx)
		if context_needs_ack(&r.ctx) {
			_ = context_present_ack(&r.ctx, true)
		}
		return cm, fe
	}
	cm, fe := build(t, r, false)
	testing.expect(t, cm && fe == nil, "first two-parent frame commits")
	// Locate x under each parent by walking the committed tree.
	x1, x2: i32 = -1, -1
	root := &r.ctx.nodes[0]
	for c := root.c_first; c >= 0; c = r.ctx.nodes[c].c_next {
		p := &r.ctx.nodes[c]
		for ch := p.c_first; ch >= 0; ch = r.ctx.nodes[ch].c_next {
			if r.ctx.nodes[ch].c_id == "x" {
				if p.c_id == "p1" {
					x1 = ch
				} else if p.c_id == "p2" {
					x2 = ch
				}
			}
		}
	}
	testing.expect(t, x1 > 0 && x2 > 0 && x1 != x2, "same id under two parents gets distinct nodes")
	g1, g2 := r.ctx.nodes[x1].generation, r.ctx.nodes[x2].generation
	cm2, fe2 := build(t, r, true)
	testing.expect(t, cm2 && fe2 == nil, "reordered two-parent frame commits")
	testing.expect(t, r.ctx.nodes[x1].used && r.ctx.nodes[x1].c_id == "x" && r.ctx.nodes[x1].generation == g1, "x under p1 stable")
	testing.expect(t, r.ctx.nodes[x2].used && r.ctx.nodes[x2].c_id == "x" && r.ctx.nodes[x2].generation == g2, "x under p2 stable")
	// A failed frame with a repeat in one parent touches neither.
	testing.expect(t, frame_begin(&r.ctx, rig_canvas(r), 200, 200, 1000) == nil)
	column(&r.ctx, {id = "p1"})
	_ = button(&r.ctx, "X", {id = "x"})
	testing.expect(t, r.ctx.latched == nil, "first x claims p1")
	_ = button(&r.ctx, "X", {id = "x"})
	testing.expect(t, r.ctx.latched == nil, "second x under p1 is numbered")
	label(&r.ctx, "")
	testing.expect(t, r.ctx.latched == nil, "no id is fine")
	end(&r.ctx)
	end(&r.ctx) // a stray end fails the frame
	cm3, fe3 := frame_end(&r.ctx)
	testing.expect(t, !cm3 && fe3 == Ui_Error.Frame_Order, "bad frame fails")
	testing.expect(t, r.ctx.nodes[x1].used && r.ctx.nodes[x1].generation == g1, "p1 x survives failed frame")
	testing.expect(t, r.ctx.nodes[x2].used && r.ctx.nodes[x2].generation == g2, "p2 x survives failed frame")
}

@(test)
test_lookup_swapped_ids_keep_nodes :: proc(t: ^testing.T) {
	// These two collided under the 32-bit id hash used before keys.
	ids := [2]string{"pxxx191983", "xxxx182330"}
	testing.expect(t, key_of_id(ids[0]) != key_of_id(ids[1]), "keys differ")
	r := rig_make(t)
	defer rig_free(r)
	build :: proc(t: ^testing.T, r: ^Rig, first, second: string) {
		testing.expect(t, frame_begin(&r.ctx, rig_canvas(r), 200, 200, 1000) == nil)
		column(&r.ctx, {id = "box"})
		label(&r.ctx, "one", {id = first})
		label(&r.ctx, "two", {id = second})
		end(&r.ctx)
		cm, fe := frame_end(&r.ctx)
		testing.expect(t, cm && fe == nil, "collision frame commits")
		if context_needs_ack(&r.ctx) {
			testing.expect(t, context_present_ack(&r.ctx, true) == nil, "ack")
		}
	}
	build(t, r, ids[0], ids[1])
	i0 := find_id(&r.ctx, ids[0])
	i1 := find_id(&r.ctx, ids[1])
	testing.expect(t, i0 > 0 && i1 > 0 && i0 != i1, "ids are distinct nodes")
	g0, g1 := r.ctx.nodes[i0].generation, r.ctx.nodes[i1].generation
	build(t, r, ids[1], ids[0])
	testing.expect(t, find_id(&r.ctx, ids[0]) == i0 && r.ctx.nodes[i0].generation == g0, "id0 found by key")
	testing.expect(t, find_id(&r.ctx, ids[1]) == i1 && r.ctx.nodes[i1].generation == g1, "id1 found by key")
	testing.expect(t, frame_begin(&r.ctx, rig_canvas(r), 200, 200, 1000) == nil)
	column(&r.ctx, {id = "box"})
	label(&r.ctx, "one", {id = ids[0]})
	label(&r.ctx, "one", {id = ids[0]})
	label(&r.ctx, "")
	testing.expect(t, r.ctx.latched == nil, "no id is fine")
	end(&r.ctx)
	end(&r.ctx) // a stray end fails the frame
	_, fe := frame_end(&r.ctx)
	testing.expect(t, fe == Ui_Error.Frame_Order, "bad frame fails")
}

// colliding_keys fills out with keys whose probes start at one slot.
colliding_keys :: proc(ctx: ^Context, out: []u64) {
	want := lookup_start_slot(ctx, lookup_key_hash(0, 1))
	key: u64 = 1
	for i := 0; i < len(out); key += 1 {
		if lookup_start_slot(ctx, lookup_key_hash(0, key)) == want {
			out[i] = key
			i += 1
		}
	}
}

// fake_committed links a committed child of the root by hand.
fake_committed :: proc(ctx: ^Context, key: u64, kind: Kind) -> i32 {
	idx := alloc_slot(ctx)
	n := &ctx.nodes[idx]
	n.used = true
	n.kind = kind
	n.key = key
	n.c_parent = 0
	n.c_next = -1
	root := &ctx.nodes[0]
	if root.c_first < 0 {
		root.c_first = idx
	} else {
		ctx.nodes[root.c_last].c_next = idx
	}
	root.c_last = idx
	return idx
}

@(test)
test_lookup_colliding_slots_and_groups :: proc(t: ^testing.T) {
	// Every key starts probing at one slot, and two keys repeat.
	r := rig_make(t, 64)
	defer rig_free(r)
	testing.expect(t, frame_begin(&r.ctx, rig_canvas(r), 200, 200, 1000) == nil)
	keys: [6]u64
	colliding_keys(&r.ctx, keys[:])
	order := [10]int{0, 1, 2, 1, 3, 4, 1, 0, 5, 1}
	idxs: [10]i32
	for k, i in order {
		idxs[i] = fake_committed(&r.ctx, keys[k], .Label)
	}
	root := &r.ctx.nodes[0]
	lookup_index_children(&r.ctx, root, 0)
	// Claim group by group: members come back in sibling order.
	for key, k in keys {
		for want, i in order {
			if want != k {
				continue
			}
			got := lookup_find_committed(&r.ctx, 0, key, .Label)
			testing.expectf(t, got == idxs[i], "key %d member %d: got %d want %d", k, i, got, idxs[i])
			r.ctx.nodes[idxs[i]].seen = r.ctx.frame_stamp
		}
		testing.expect(t, lookup_find_committed(&r.ctx, 0, key, .Label) == -1, "group exhausted")
	}
	testing.expect(t, lookup_find_committed(&r.ctx, 0, max(u64), .Label) == -1, "missing key")
	testing.expect(t, lookup_find_committed(&r.ctx, 0, keys[0], .Button) == -1, "kind filter")
	r.ctx.in_frame = false
}

@(test)
test_lookup_frame_stamp_wrap :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	draw :: proc(t: ^testing.T, r: ^Rig, label_text: string) {
		testing.expect(t, frame_begin(&r.ctx, rig_canvas(r), 200, 200, 1000) == nil)
		column(&r.ctx, {id = "box"})
		_ = button(&r.ctx, label_text, {id = "go"})
	testing.expect(t, r.ctx.latched == nil, "button resolve")
		end(&r.ctx)
		cm, fe := frame_end(&r.ctx)
		testing.expect(t, cm && fe == nil, "wrap frame commits")
		if context_needs_ack(&r.ctx) {
			testing.expect(t, context_present_ack(&r.ctx, true) == nil, "ack")
		}
	}
	draw(t, r, "One")
	idx0 := find_id(&r.ctx, "go")
	old_h := handle_of(&r.ctx, idx0)
	// Force the next frame_begin increment to wrap to zero.
	r.ctx.frame_stamp = max(u32)
	draw(t, r, "Two")
	testing.expect(t, r.ctx.frame_stamp == 1, "wrap resets stamp to 1")
	testing.expect(t, !node_ok(&r.ctx, i32(old_h.index), old_h.generation), "wrap invalidates old handles")
	idx1 := find_id(&r.ctx, "go")
	testing.expect(t, idx1 > 0, "button rebuilt after wrap")
	g1 := r.ctx.nodes[idx1].generation
	draw(t, r, "Three")
	testing.expect(t, find_id(&r.ctx, "go") == idx1 && r.ctx.nodes[idx1].generation == g1,
		"lookup works in post-wrap frames")
	// Repeats and rollback still work after init_slab cleared all nodes.
	testing.expect(t, frame_begin(&r.ctx, rig_canvas(r), 200, 200, 1000) == nil)
	column(&r.ctx, {id = "box"})
	_ = button(&r.ctx, "Four", {id = "go"})
	testing.expect(t, r.ctx.latched == nil, "first post-wrap button")
	_ = button(&r.ctx, "Four", {id = "go"})
	testing.expect(t, r.ctx.latched == nil, "post-wrap repeat")
	label(&r.ctx, "")
	testing.expect(t, r.ctx.latched == nil, "no id is fine")
	end(&r.ctx)
	end(&r.ctx) // a stray end fails the frame
	cm, fe := frame_end(&r.ctx)
	testing.expect(t, !cm && fe == Ui_Error.Frame_Order, "post-wrap failure rolls back")
	testing.expect(t, node_ok(&r.ctx, idx1, g1), "post-wrap committed tree survives rollback")
}
