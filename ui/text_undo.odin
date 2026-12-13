// Text undo/redo (U3): bounded per-widget snapshot history in
// caller storage (Config.undo_snaps). Typing coalesces into
// word-sized steps; paste, cut, delete-selection and word
// deletes are single steps. Caret/selection restore with
// the text. Node state rides kind-scoped fields so
// size_of(Node) is unchanged: head slot in c_min_second,
// coalesce kind in c_img_opt_h, slots-used in c_img_opt_w.
package ui

UNDO_SNAPS_MAX :: 64
UNDO_BYTES_MAX :: 4096

Undo_Kind :: enum {
	None,
	Insert_Run,
	Delete_Back,
	Delete_Fwd,
	Other,
}

Undo_Snap :: struct {
	valid:    bool,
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

undo_node_idx :: proc(ctx: ^Context, n: ^Node) -> i32 {
	for i in 0..<len(ctx.nodes) {
		if &ctx.nodes[i] == n {
			return i32(i)
		}
	}
	return -1
}

undo_head :: proc(n: ^Node) -> i32 {
	return n.c_min_second
}

undo_kind_of :: proc(n: ^Node) -> Undo_Kind {
	return Undo_Kind(n.c_img_opt_h)
}

undo_snapshot :: proc(ctx: ^Context, n: ^Node, kind: Undo_Kind) {
	if !undo_enabled(ctx) || n.c_read_only {
		return
	}
	text := committed_text(ctx, n)
	if len(text) > UNDO_BYTES_MAX {
		return
	}
	idx := undo_node_idx(ctx, n)
	if idx < 0 {
		return
	}
	prev_kind := undo_kind_of(n)
	head := undo_head(n)
	if kind != .Other && kind == prev_kind && head >= 0 && head < i32(len(ctx.undo_snaps)) {
		return
	}
	slot := -1
	for i in 0..<len(ctx.undo_snaps) {
		if !ctx.undo_snaps[i].valid {
			slot = i
			break
		}
	}
	if slot < 0 {
		return
	}
	s := &ctx.undo_snaps[slot]
	if len(s.bytes) < len(text) {
		return
	}
	copy(s.bytes, transmute([]u8)text)
	s.valid = true
	s.node_idx = idx
	s.node_gen = n.generation
	s.caret = n.caret
	s.anchor = n.anchor
	s.seq = i32(ctx.undo_base)
	s.len = len(text)
	ctx.undo_base += 1
	n.c_min_second = i32(slot)
	n.c_img_opt_w = i32(slot)
	n.c_img_opt_h = i32(kind)
	n.s_min_second = n.c_min_second
	n.s_img_opt_w = n.c_img_opt_w
	n.s_img_opt_h = n.c_img_opt_h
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
	add_damage(ctx, n.c_rect)
	return true
}

undo_chain_head :: proc(ctx: ^Context, n: ^Node) -> i32 {
	if !undo_enabled(ctx) {
		return -1
	}
	idx := undo_node_idx(ctx, n)
	head := undo_head(n)
	if idx < 0 || head < 0 || head >= i32(len(ctx.undo_snaps)) {
		return -1
	}
	s := &ctx.undo_snaps[head]
	if !s.valid || s.node_idx != idx || s.node_gen != n.generation {
		return -1
	}
	return head
}

undo_prev_slot :: proc(ctx: ^Context, n: ^Node, below_seq: i32) -> i32 {
	idx := undo_node_idx(ctx, n)
	best: i32 = -1
	best_seq: i32 = -1
	for i in 0..<len(ctx.undo_snaps) {
		s := &ctx.undo_snaps[i]
		if !s.valid || s.node_idx != idx || s.node_gen != n.generation {
			continue
		}
		if s.seq < below_seq && s.seq > best_seq {
			best = i32(i)
			best_seq = s.seq
		}
	}
	return best
}

undo_do :: proc(ctx: ^Context, n: ^Node) -> bool {
	head := undo_chain_head(ctx, n)
	if head < 0 {
		return false
	}
	cur := committed_text(ctx, n)
	if len(cur) > UNDO_BYTES_MAX {
		return false
	}
	s := &ctx.undo_snaps[head]
	target := string(s.bytes[:s.len])
	if target == cur {
		return false
	}
	buf: [UNDO_BYTES_MAX]u8
	if len(target) > len(buf) {
		return false
	}
	copy(buf[:], transmute([]u8)target)
	tcaret, tanchor := s.caret, s.anchor
	hseq := s.seq
	copy(s.bytes, transmute([]u8)cur)
	s.caret, s.anchor, s.len = n.caret, n.anchor, len(cur)
	prev := undo_prev_slot(ctx, n, hseq)
	if !undo_restore(ctx, n, string(buf[:len(target)]), tcaret, tanchor) {
		return false
	}
	n.c_img_opt_h = i32(Undo_Kind.Other)
	n.s_img_opt_h = n.c_img_opt_h
	if prev >= 0 {
		n.c_min_second = prev
		n.c_img_opt_w = prev
	} else {
		n.c_min_second = head
		n.c_img_opt_w = head
	}
	n.s_min_second = n.c_min_second
	n.s_img_opt_w = n.c_img_opt_w
	if n.kind == .Text_Area {
		ta_after_edit(ctx, n)
	}
	return true
}

undo_redo :: proc(ctx: ^Context, n: ^Node) -> bool {
	head := undo_chain_head(ctx, n)
	if head < 0 {
		return false
	}
	s := &ctx.undo_snaps[head]
	cur := committed_text(ctx, n)
	target := string(s.bytes[:s.len])
	if target == cur {
		return false
	}
	buf: [UNDO_BYTES_MAX]u8
	if len(target) > len(buf) {
		return false
	}
	copy(buf[:], transmute([]u8)target)
	tcaret, tanchor := s.caret, s.anchor
	copy(s.bytes, transmute([]u8)cur)
	s.caret, s.anchor, s.len = n.caret, n.anchor, len(cur)
	if !undo_restore(ctx, n, string(buf[:len(target)]), tcaret, tanchor) {
		return false
	}
	n.c_img_opt_h = i32(Undo_Kind.Other)
	n.s_img_opt_h = n.c_img_opt_h
	if n.kind == .Text_Area {
		ta_after_edit(ctx, n)
	}
	return true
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
		return .Other
	case .Punct:
		return .Other
	}
	return .Insert_Run
}

