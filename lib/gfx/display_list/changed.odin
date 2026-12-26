// Change detection between the recorded frame and the last committed
// frame, reported into a caller canvas.Damage.
package display_list

import "onaz:gfx/canvas"

@(private)
MATCHED_BIT :: u32(0x80000000)

@(private)
POSITION_MASK :: u32(0x7fffffff)

@(private)
SLOT_EXHAUSTED :: u32(0xffffffff)

@(private)
add_damage_rect :: proc(d: ^canvas.Damage, r: canvas.Rect, bad: ^bool) {
	if rect_empty(r) {
		return
	}
	if err := canvas.damage_add(d, r); err != .None {
		bad^ = true
	}
}

@(private)
add_command_bounds :: proc(f: ^Frame, index: int, d: ^canvas.Damage, bad: ^bool) {
	b, _ := command_bounds_clip(f, index)
	add_damage_rect(d, b, bad)
}

@(private)
hash_slot :: proc(h: u64, slots: int) -> int {
	return int((h ~ (h >> 32)) & u64(slots - 1))
}

// match_build_index inserts new middle commands into content slots; each
// slot chains equal occurrences in ascending new-local order.
@(private)
match_build_index :: proc(
	new: ^Frame,
	new_start, m: int,
	heads: []u32,
	keys: []u64,
	rep: []u32,
	next: []u32,
) -> bool {
	slots := len(heads)
	for k := m - 1; k >= 0; k -= 1 {
		h := new.hashes[new_start + k]
		slot := hash_slot(h, slots)
		pos := u32(k + 1)
		placed := false
		for _ in 0 ..< slots {
			head := heads[slot]
			if head == 0 {
				heads[slot] = pos
				keys[slot] = h
				rep[slot] = pos
				next[pos] = 0
				placed = true
				break
			}
			if keys[slot] == h {
				rep_local := int(rep[slot]) - 1
				if commands_equal(new, new_start + rep_local, new, new_start + k) {
					next[pos] = head
					heads[slot] = pos
					placed = true
					break
				}
			}
			slot = (slot + 1) & (slots - 1)
		}
		if !placed {
			return false
		}
	}
	return true
}

// match_pair_old consumes the earliest unconsumed equal new occurrence,
// pairing equal commands by occurrence order regardless of positions.
@(private)
match_pair_old :: proc(
	old: ^Frame,
	oi: int,
	new: ^Frame,
	new_start: int,
	h: u64,
	heads: []u32,
	keys: []u64,
	rep: []u32,
	next: []u32,
) -> u32 {
	slots := len(heads)
	slot := hash_slot(h, slots)
	for _ in 0 ..< slots {
		head := heads[slot]
		if head == 0 {
			return 0
		}
		if keys[slot] == h {
			rep_local := int(rep[slot]) - 1
			if commands_equal(old, oi, new, new_start + rep_local) {
				if head == SLOT_EXHAUSTED {
					return 0
				}
				pos := head & POSITION_MASK
				nxt := next[pos] & POSITION_MASK
				heads[slot] = nxt if nxt != 0 else SLOT_EXHAUSTED
				return pos
			}
		}
		slot = (slot + 1) & (slots - 1)
	}
	return 0
}

// match_lis_mark keeps the longest strictly increasing subsequence of
// paired new positions and marks matched old and new positions.
@(private)
match_lis_mark :: proc(
	old_count: int,
	pairs: []u32,
	pred: []u32,
	tails: []u32,
	next: []u32,
) {
	lis_len := 0
	for i in 0 ..< old_count {
		val := pairs[i]
		if val == 0 {
			continue
		}
		lo, hi := 0, lis_len
		for lo < hi {
			mid := (lo + hi) >> 1
			tail_val := pairs[int(tails[mid])] & POSITION_MASK
			if tail_val < val {
				lo = mid + 1
			} else {
				hi = mid
			}
		}
		pred[i] = tails[lo - 1] + 1 if lo > 0 else 0
		tails[lo] = u32(i)
		if lo == lis_len {
			lis_len += 1
		}
	}
	if lis_len == 0 {
		return
	}
	idx := int(tails[lis_len - 1])
	for {
		pairs[idx] |= MATCHED_BIT
		new_pos := int(pairs[idx] & POSITION_MASK)
		next[new_pos] |= MATCHED_BIT
		prev := pred[idx]
		if prev == 0 {
			break
		}
		idx = int(prev) - 1
	}
}

@(private)
match_middle :: proc(
	l: ^List,
	old: ^Frame,
	old_start, old_end: int,
	new: ^Frame,
	new_start, new_end: int,
	d: ^canvas.Damage,
	bad: ^bool,
) -> bool {
	m_old := old_end - old_start
	m_new := new_end - new_start
	if m_old <= 0 || m_new <= 0 ||
	   m_new > int(POSITION_MASK) / 2 || m_old > int(POSITION_MASK) / 2 {
		return false
	}
	slots := 1
	for slots < m_new * 2 {
		slots <<= 1
	}
	slots = max(slots, 8)
	if !scratch_reset_u32(&l.scratch_heads, slots, true) ||
	   !scratch_reset_u64_nonzero(&l.scratch_keys, slots) ||
	   !scratch_reset_u32(&l.scratch_rep, slots, false) ||
	   !scratch_reset_u32(&l.scratch_next, m_new + 1, false) ||
	   !scratch_reset_u32(&l.scratch_pairs, m_old, false) ||
	   !scratch_reset_u32(&l.scratch_pred, m_old, false) ||
	   !scratch_reset_u32(&l.scratch_tails, min(m_old, m_new), false) {
		return false
	}
	heads := l.scratch_heads[:slots]
	keys := l.scratch_keys[:slots]
	rep := l.scratch_rep[:slots]
	next := l.scratch_next[:m_new + 1]
	pairs := l.scratch_pairs[:m_old]
	pred := l.scratch_pred[:m_old]
	tails := l.scratch_tails[:min(m_old, m_new)]
	if !match_build_index(new, new_start, m_new, heads, keys, rep, next) {
		return false
	}
	for oi in old_start ..< old_end {
		pairs[oi - old_start] = match_pair_old(
			old, oi, new, new_start, old.hashes[oi],
			heads, keys, rep, next)
	}
	match_lis_mark(m_old, pairs, pred, tails, next)
	for i in 0 ..< m_old {
		if pairs[i] & MATCHED_BIT == 0 {
			add_command_bounds(old, old_start + i, d, bad)
		}
	}
	for k in 0 ..< m_new {
		if next[k + 1] & MATCHED_BIT == 0 {
			add_command_bounds(new, new_start + k, d, bad)
		}
	}
	return true
}

// changed adds changed intervals for the recorded frame to d.
changed :: proc(l: ^List, d: ^canvas.Damage) -> Error {
	if l == nil || !l.initialized || !l.active {
		return .Not_Recording
	}
	cur := &l.current
	prev := &l.previous
	full := canvas.Rect{0, 0, cur.width, cur.height}
	bad_damage := false
	if l.record_failed {
		add_damage_rect(d, full, &bad_damage)
		return .Out_Of_Memory
	}
	if l.frame_error || l.stack_depth != 0 || l.layer_depth != 0 {
		add_damage_rect(d, full, &bad_damage)
		return .Unbalanced
	}
	if !l.has_previous || cur.width != prev.width || cur.height != prev.height {
		add_damage_rect(d, full, &bad_damage)
		return .Bad_Damage if bad_damage else .None
	}
	if l.painted_uncommitted {
		add_damage_rect(d, full, &bad_damage)
		return .Bad_Damage if bad_damage else .None
	}
	if frame_exact_equal(prev, cur) {
		return .None
	}
	// A layer whose offset changed conservatively changes its whole
	// visible rectangle for this task (moving pixels comes later).
	for cl in cur.layers {
		for pl in prev.layers {
			if cl.key == pl.key && cl.offset != pl.offset {
				add_damage_rect(d, pl.visible, &bad_damage)
				add_damage_rect(d, cl.visible, &bad_damage)
				break
			}
		}
	}
	n_old := frame_count(prev)
	n_new := frame_count(cur)
	prefix := 0
	limit := min(n_old, n_new)
	for prefix < limit && commands_equal(prev, prefix, cur, prefix) {
		prefix += 1
	}
	old_end := n_old
	new_end := n_new
	for old_end > prefix && new_end > prefix &&
	      commands_equal(prev, old_end - 1, cur, new_end - 1) {
		old_end -= 1
		new_end -= 1
	}
	old_len := old_end - prefix
	new_len := new_end - prefix
	if old_len > 0 && new_len > 0 {
		if !match_middle(l, prev, prefix, old_end, cur, prefix, new_end, d, &bad_damage) {
			add_damage_rect(d, full, &bad_damage)
			return .Out_Of_Memory
		}
	} else {
		for oi in prefix ..< old_end {
			add_command_bounds(prev, oi, d, &bad_damage)
		}
		for ni in prefix ..< new_end {
			add_command_bounds(cur, ni, d, &bad_damage)
		}
	}
	if bad_damage {
		return .Bad_Damage
	}
	return .None
}
