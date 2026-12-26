// Text undo/redo (U3): bounded per-widget snapshot history in
// caller storage (Config.undo_snaps), shared by all text widgets.
// Each slot holds one text state of one node, either on that
// node's undo stack or its redo stack; seq orders the stacks
// (highest seq = top). An undo moves its slot to the redo stack
// holding the text being left, a redo moves it back, and a new
// edit drops the node's redo entries. When every slot is used the
// oldest entry is evicted, so recording never stops. Typing
// coalesces into word-sized steps via the last edit kind, kept in
// the kind-scoped c_img_opt_h so size_of(Node) is unchanged.
package ui

UNDO_SNAPS_MAX :: 64
UNDO_BYTES_MAX :: 4096

Undo_Kind :: enum {
	None,
	Insert_Run,
	Delete_Back,
	Delete_Fwd,
	Other,
	Insert_Space, // spaces/punctuation: join the word typed before them
}

Undo_Snap :: struct {
	valid:    bool,
	redo:     bool,
	node_idx: i32,
	node_gen: u32,
	caret:    i32,
	anchor:   i32,
	seq:      i32,
	bytes:    []u8,
	len:      int,
}

undo_enabled :: proc(ctx: ^Context) -> bool {
	return ctx != nil && ctx.initialized && len(ctx.undo_snaps) > 0 && len(ctx.undo_snaps) <= UNDO_SNAPS_MAX
}

// undo_node_idx finds n's slab index by address (constant time);
// -1 when n is not inside ctx.nodes.
undo_node_idx :: proc(ctx: ^Context, n: ^Node) -> i32 {
	if n == nil || len(ctx.nodes) == 0 {
		return -1
	}
	base := uintptr(&ctx.nodes[0])
	addr := uintptr(n)
	if addr < base {
		return -1
	}
	off := addr - base
	if off % size_of(Node) != 0 {
		return -1
	}
	i := int(off / size_of(Node))
	if i >= len(ctx.nodes) {
		return -1
	}
	return i32(i)
}

undo_kind_of :: proc(n: ^Node) -> Undo_Kind {
	return Undo_Kind(n.c_img_opt_h)
}

undo_set_kind :: proc(n: ^Node, kind: Undo_Kind) {
	n.c_img_opt_h = i32(kind)
	n.s_img_opt_h = n.c_img_opt_h
}

@(private = "file")
snap_owned :: proc(s: ^Undo_Snap, idx: i32, n: ^Node) -> bool {
	return s.valid && s.node_idx == idx && s.node_gen == n.generation
}

// undo_top returns the slot of n's newest entry on the undo
// (redo = false) or redo stack, or -1.
undo_top :: proc(ctx: ^Context, n: ^Node, redo: bool) -> i32 {
	idx := undo_node_idx(ctx, n)
	best: i32 = -1
	best_seq: i32 = -1
	for i in 0 ..< len(ctx.undo_snaps) {
		s := &ctx.undo_snaps[i]
		if snap_owned(s, idx, n) && s.redo == redo && s.seq > best_seq {
			best = i32(i)
			best_seq = s.seq
		}
	}
	return best
}

@(private = "file")
drop_redo :: proc(ctx: ^Context, n: ^Node) {
	idx := undo_node_idx(ctx, n)
	for i in 0 ..< len(ctx.undo_snaps) {
		s := &ctx.undo_snaps[i]
		if snap_owned(s, idx, n) && s.redo {
			s.valid = false
		}
	}
}

// alloc_slot returns a free slot, else evicts the oldest entry
// (lowest seq) of any node. Never returns keep.
@(private = "file")
alloc_slot :: proc(ctx: ^Context, keep: i32) -> i32 {
	oldest: i32 = -1
	oldest_seq: i32 = max(i32)
	for i in 0 ..< len(ctx.undo_snaps) {
		s := &ctx.undo_snaps[i]
		if !s.valid {
			return i32(i)
		}
		if i32(i) != keep && s.seq < oldest_seq {
			oldest = i32(i)
			oldest_seq = s.seq
		}
	}
	return oldest
}

@(private = "file")
store :: proc(ctx: ^Context, slot: i32, n: ^Node, idx: i32, text: string, redo: bool) -> bool {
	s := &ctx.undo_snaps[slot]
	if len(s.bytes) < len(text) {
		return false
	}
	copy(s.bytes, transmute([]u8)text)
	s.valid = true
	s.redo = redo
	s.node_idx = idx
	s.node_gen = n.generation
	s.caret = n.caret
	s.anchor = n.anchor
	s.seq = i32(ctx.undo_base)
	s.len = len(text)
	ctx.undo_base += 1
	return true
}

// undo_snapshot records n's text before an edit of kind. A run of
// the same non-Other kind records only its first edit.
undo_snapshot :: proc(ctx: ^Context, n: ^Node, kind: Undo_Kind) {
	if !undo_enabled(ctx) || n.c_read_only {
		return
	}
	idx := undo_node_idx(ctx, n)
	if idx < 0 {
		return
	}
	prev := undo_kind_of(n)
	has_top := undo_top(ctx, n, false) >= 0
	if has_top && kind != .Other && kind == prev {
		return
	}
	// "word " is one step: a space after a typed word keeps the step
	// open; the next word then starts a new one.
	if has_top && kind == .Insert_Space && prev == .Insert_Run {
		undo_set_kind(n, .Insert_Space)
		return
	}
	text := committed_text(ctx, n)
	if len(text) > UNDO_BYTES_MAX {
		return
	}
	drop_redo(ctx, n)
	slot := alloc_slot(ctx, -1)
	if slot < 0 || !store(ctx, slot, n, idx, text, false) {
		return
	}
	undo_set_kind(n, kind)
}

undo_restore :: proc(ctx: ^Context, n: ^Node, snap_text: string, caret: i32, anchor: i32) -> bool {
	if n.c_read_only {
		return false
	}
	half := committed_half(ctx)
	new_len := len(snap_text)
	if new_len <= n.edit_cap {
		seg := half[n.edit_start:n.edit_start + n.edit_cap]
		copy(seg, transmute([]u8)snap_text)
	} else {
		new_start := ctx.commit_high
		if new_start + new_len > len(half) {
			return false
		}
		dst := half[new_start:new_start + new_len]
		copy(dst, transmute([]u8)snap_text)
		n.edit_start = new_start
		n.edit_cap = new_len
		ctx.commit_high = new_start + new_len
	}
	n.edit_len = new_len
	n.caret = snap_boundary(ctx, snap_text, clamp(caret, 0, i32(new_len)))
	n.anchor = snap_boundary(ctx, snap_text, clamp(anchor, 0, i32(new_len)))
	n.pending_text = true
	return true
}

// undo_step pops the top of one stack (redo = false: undo) and
// pushes the text being left onto the other stack in the same slot.
@(private = "file")
undo_step :: proc(ctx: ^Context, n: ^Node, from_redo: bool) -> bool {
	if !undo_enabled(ctx) {
		return false
	}
	idx := undo_node_idx(ctx, n)
	top := undo_top(ctx, n, from_redo)
	if idx < 0 || top < 0 {
		return false
	}
	cur := committed_text(ctx, n)
	if len(cur) > UNDO_BYTES_MAX {
		return false
	}
	s := &ctx.undo_snaps[top]
	if s.len > text_room(n) {
		return false // the builder shrank: keep the text whole
	}
	buf: [UNDO_BYTES_MAX]u8
	tlen := s.len
	copy(buf[:], s.bytes[:tlen])
	tcaret, tanchor := s.caret, s.anchor
	// The slot now holds the state being left, on the other stack.
	if !store(ctx, top, n, idx, cur, !from_redo) {
		return false
	}
	if !undo_restore(ctx, n, string(buf[:tlen]), tcaret, tanchor) {
		return false
	}
	// Break coalescing: the next typed run starts a new step.
	undo_set_kind(n, .Other)
	if n.kind == .Text_Area {
		ta_after_edit(ctx, n)
	}
	return true
}

undo_do :: proc(ctx: ^Context, n: ^Node) -> bool {
	return undo_step(ctx, n, false)
}

undo_redo :: proc(ctx: ^Context, n: ^Node) -> bool {
	return undo_step(ctx, n, true)
}

undo_key :: proc(ctx: ^Context, n: ^Node, e: Key) -> bool {
	if !e.down || !e.ctrl || e.alt {
		return false
	}
	if e.code == .Z && !e.shift {
		return undo_do(ctx, n)
	}
	if e.code == .Z && e.shift {
		return undo_redo(ctx, n)
	}
	if e.code == .Y && !e.shift {
		return undo_redo(ctx, n)
	}
	return false
}

undo_insert_kind :: proc(ctx: ^Context, text: string, off: i32) -> Undo_Kind {
	if off < 0 || off >= i32(len(text)) {
		return .Insert_Run
	}
	cp, _ := decode_rune_at(text, off)
	switch classify_rune(cp) {
	case .Word:
		return .Insert_Run
	case .Space:
		return .Insert_Space
	case .Punct:
		return .Insert_Space
	}
	return .Insert_Run
}
