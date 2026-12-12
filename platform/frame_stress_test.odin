package platform

import "core:testing"

// Adversarial stress tests (T2): an independent oracle written from the
// README/design lifecycle rules drives the exported API as a backend
// would. It never reads Frame_Buffers internals. It tracks pool
// generations, per-slot last-token/state and chunk occupancy, predicts
// every result including which error wins, and stops a config at the
// first divergence (seed/step/op/handle in the failure = reproducer).
// Rules: Free -> acquire -> Drawing -> submit -> Held -> release -> Free;
// Drawing -> cancel -> Free; one Drawing per manager across pools;
// pool_begin needs a free chunk and no current pool; retire stops
// acquisition; reclaim needs retired + all Free and frees a chunk.
// Fresh monotonic tokens; wrong pool/token is Stale_Handle; pool 0,
// token 0 or slot >= per_pool is Bad_Handle (checked first); wrong-state
// duplicates (Not_Drawing/Not_Held) change nothing.
@(private)
STRESS_MAX_POOLS :: 256
@(private)
STRESS_MAX_SLOTS :: 8

@(private)
Stress_Slot_State :: enum u8 { Empty, Free, Drawing, Held }

@(private)
Stress_Pool_Model :: struct {
	id: Pool_Id,
	exists: bool,
	retired: bool,
	tokens: [STRESS_MAX_SLOTS]u64,
	states: [STRESS_MAX_SLOTS]Stress_Slot_State,
}

@(private)
Stress_Model :: struct {
	per_pool: int,
	chunks: int,
	used: int,
	current: int,
	pools: [STRESS_MAX_POOLS]Stress_Pool_Model,
	count: int,
	last_pool: u32,
	last_token: u64,
}

@(private)
Stress_Counts :: struct {
	begins_ok: int,
	acquires_ok: int,
	submits_ok: int,
	cancels_ok: int,
	releases_ok: int,
	retires_ok: int,
	reclaims_ok: int,
	storage_exhausted: int,
	stale_or_bad: int,
	wrong_state: int,
}

@(private)
Stress_Op :: enum { Acquire, Submit, Cancel, Release, Begin, Retire, Reclaim, Forged }

@(private)
stress_rand_next :: proc(rng: ^u64) -> u64 {
	x := rng^
	x ~= x >> 12
	x ~= x << 33
	x ~= x >> 27
	rng^ = x
	return x * 0x2545F4914F6CDD1D
}

@(private)
stress_below :: proc(rng: ^u64, n: int) -> int {
	if n <= 1 { return 0 }
	return int(stress_rand_next(rng) % u64(n))
}

@(private)
stress_manager :: proc(t: ^testing.T, slots: int, per_pool: int) -> Frame_Buffers {
	storage := make([]Buffer_Slot, slots, context.temp_allocator)
	mgr: Frame_Buffers
	testing.expect_value(t, init(&mgr, storage, per_pool), Frame_Error.None)
	return mgr
}

@(private)
stress_find :: proc(m: ^Stress_Model, id: Pool_Id) -> int {
	for i in 0 ..< m.count {
		if m.pools[i].exists && m.pools[i].id == id { return i }
	}
	return -1
}

@(private)
stress_resolve :: proc(m: ^Stress_Model, h: Buffer_Handle) -> (int, Frame_Error) {
	if h.pool == 0 || h.token == 0 || u64(h.slot) >= u64(m.per_pool) { return -1, .Bad_Handle }
	idx := stress_find(m, h.pool)
	if idx < 0 { return -1, .Stale_Handle }
	if m.pools[idx].tokens[int(h.slot)] != h.token { return -1, .Stale_Handle }
	return idx, .None
}

@(private)
stress_handle_at :: proc(m: ^Stress_Model, idx: int, slot: int) -> Buffer_Handle {
	return Buffer_Handle{pool = m.pools[idx].id, slot = u32(slot), token = m.pools[idx].tokens[slot]}
}

@(private)
stress_drawing_handle :: proc(m: ^Stress_Model) -> (Buffer_Handle, bool) {
	for i in 0 ..< m.count {
		if m.pools[i].exists {
			for s in 0 ..< m.per_pool {
				if m.pools[i].states[s] == .Drawing { return stress_handle_at(m, i, s), true }
			}
		}
	}
	return {}, false
}

@(private)
stress_pick_held :: proc(m: ^Stress_Model, rng: ^u64) -> (Buffer_Handle, bool) {
	held: [64]Buffer_Handle
	n := 0
	for i in 0 ..< m.count {
		if m.pools[i].exists {
			for s in 0 ..< m.per_pool {
				if m.pools[i].states[s] == .Held && n < len(held) {
					held[n] = stress_handle_at(m, i, s)
					n += 1
				}
			}
		}
	}
	if n == 0 { return {}, false }
	return held[stress_below(rng, n)], true
}

@(private)
stress_pick_pool_id :: proc(m: ^Stress_Model, rng: ^u64) -> Pool_Id {
	roll := stress_below(rng, 10)
	if roll == 0 { return 0 }
	if roll == 1 { return Pool_Id(u32(7777 + stress_below(rng, 100))) }
	ids: [STRESS_MAX_POOLS]Pool_Id
	n := 0
	for i in 0 ..< m.count {
		// roll<6 may name a reclaimed pool (stale); otherwise live only.
		if roll < 6 || m.pools[i].exists {
			ids[n] = m.pools[i].id
			n += 1
		}
	}
	if n == 0 { return Pool_Id(1) }
	return ids[stress_below(rng, n)]
}

@(private)
stress_forged_handle :: proc(m: ^Stress_Model, rng: ^u64) -> Buffer_Handle {
	switch stress_below(rng, 6) {
	case 0:
		return {}
	case 1:
		return Buffer_Handle{pool = stress_pick_pool_id(m, rng), slot = u32(m.per_pool), token = 1}
	case 2:
		return Buffer_Handle{pool = stress_pick_pool_id(m, rng), slot = 0, token = 0}
	case 3:
		// Bounded runs (<1000 steps) can never issue this token.
		return Buffer_Handle{pool = stress_pick_pool_id(m, rng), slot = u32(stress_below(rng, m.per_pool)), token = 999983}
	case 4:
		return Buffer_Handle{pool = Pool_Id(u32(8888 + stress_below(rng, 50))), slot = 0, token = 1}
	case 5:
		h, ok := stress_drawing_handle(m)
		if !ok { h, ok = stress_pick_held(m, rng) }
		if ok { return Buffer_Handle{pool = h.pool, slot = h.slot, token = h.token + 99} }
		return {}
	}
	return {}
}

@(private)
stress_pick_handle :: proc(m: ^Stress_Model, history: ^[dynamic]Buffer_Handle, rng: ^u64, prefer: int) -> Buffer_Handle {
	if prefer == 0 {
		if h, ok := stress_drawing_handle(m); ok && stress_below(rng, 100) < 80 { return h }
	}
	if prefer == 1 {
		if h, ok := stress_pick_held(m, rng); ok && stress_below(rng, 100) < 80 { return h }
	}
	if prefer == 3 || stress_below(rng, 100) < 18 { return stress_forged_handle(m, rng) }
	if len(history^) > 0 { return history^[stress_below(rng, len(history^))] }
	return stress_forged_handle(m, rng)
}

@(private)
stress_reclaimable_model :: proc(m: ^Stress_Model, idx: int) -> bool {
	if idx < 0 || !m.pools[idx].exists || !m.pools[idx].retired { return false }
	for s in 0 ..< m.per_pool {
		if m.pools[idx].states[s] != .Free { return false }
	}
	return true
}

@(private)
stress_check_pool :: proc(t: ^testing.T, mgr: ^Frame_Buffers, m: ^Stress_Model, idx: int, step: int) -> bool {
	id := m.pools[idx].id
	got := pool_reclaimable(mgr, id)
	want := stress_reclaimable_model(m, idx)
	if got != want {
		testing.expectf(t, false, "step %d pool %v reclaimable got %v want %v", step, id, got, want)
		return false
	}
	slot := (step + idx) % m.per_pool
	h, err := buffer_handle(mgr, id, u32(slot))
	want_h := stress_handle_at(m, idx, slot)
	if err != .None || h != want_h {
		testing.expectf(t, false, "step %d buffer_handle pool %v slot %d got (%v,%v) want (%v,None)", step, id, slot, h, err, want_h)
		return false
	}
	return true
}

@(private)
stress_sweep :: proc(t: ^testing.T, mgr: ^Frame_Buffers, m: ^Stress_Model, step: int) -> bool {
	for i in 0 ..< m.count {
		if m.pools[i].exists && !stress_check_pool(t, mgr, m, i, step) { return false }
	}
	_, err_stale := buffer_handle(mgr, Pool_Id(7777), 0)
	if !testing.expect_value(t, err_stale, Frame_Error.Stale_Handle) { return false }
	_, err_bad := buffer_handle(mgr, 0, 0)
	return testing.expect_value(t, err_bad, Frame_Error.Bad_Handle)
}

@(private)
stress_do_begin :: proc(t: ^testing.T, mgr: ^Frame_Buffers, m: ^Stress_Model, counts: ^Stress_Counts, step: int, seed: u64) -> (Pool_Id, bool) {
	expected := Frame_Error.None
	if m.current >= 0 {
		expected = .Pool_Active
	} else if m.used >= m.chunks {
		expected = .Storage_Exhausted
	}
	id, err := pool_begin(mgr)
	if err != expected {
		testing.expectf(t, false, "seed %v step %d begin expected %v got %v", seed, step, expected, err)
		return 0, false
	}
	if expected == .Storage_Exhausted { counts.storage_exhausted += 1 }
	if expected != .None {
		testing.expectf(t, id == 0, "seed %v step %d failed begin returned pool %v", seed, step, id)
		return 0, true
	}
	if u32(id) == 0 || (m.last_pool != 0 && u32(id) <= m.last_pool) || m.count >= STRESS_MAX_POOLS {
		testing.expectf(t, false, "seed %v step %d begin id %v not fresh/monotonic (last %v)", seed, step, id, m.last_pool)
		return id, false
	}
	rec := Stress_Pool_Model{id = id, exists = true}
	for s in 0 ..< m.per_pool { rec.states[s] = .Free }
	m.pools[m.count] = rec
	m.current = m.count
	m.count += 1
	m.used += 1
	m.last_pool = u32(id)
	counts.begins_ok += 1
	return id, true
}

@(private)
stress_do_acquire :: proc(t: ^testing.T, mgr: ^Frame_Buffers, m: ^Stress_Model, history: ^[dynamic]Buffer_Handle, counts: ^Stress_Counts, step: int, seed: u64) -> (Buffer_Handle, bool) {
	expected := Frame_Error.None
	_, has_drawing := stress_drawing_handle(m)
	if m.current < 0 {
		expected = .No_Pool
	} else if has_drawing {
		expected = .Frame_In_Progress
	} else {
		has_free := false
		for s in 0 ..< m.per_pool {
			if m.pools[m.current].states[s] == .Free { has_free = true }
		}
		if !has_free { expected = .No_Free_Buffer }
	}
	h, err := acquire(mgr)
	if err != expected {
		testing.expectf(t, false, "seed %v step %d acquire expected %v got %v handle %v", seed, step, expected, err, h)
		return {}, false
	}
	if expected != .None {
		testing.expectf(t, h == Buffer_Handle{}, "seed %v step %d failed acquire returned %v", seed, step, h)
		return {}, true
	}
	idx := m.current
	slot_ok := u64(h.slot) < u64(m.per_pool)
	if !slot_ok {
		testing.expectf(t, false, "seed %v step %d acquire slot oob %v", seed, step, h)
		return h, false
	}
	if h.pool != m.pools[idx].id || h.token == 0 || m.pools[idx].states[int(h.slot)] != .Free {
		testing.expectf(t, false, "seed %v step %d acquire unsafe reuse %v pool %v", seed, step, h, m.pools[idx].id)
		return h, false
	}
	if m.last_token != 0 && h.token <= m.last_token {
		testing.expectf(t, false, "seed %v step %d acquire token %v not > %v", seed, step, h.token, m.last_token)
		return h, false
	}
	for old in history^ {
		if old.token == h.token {
			testing.expectf(t, false, "seed %v step %d acquire reissued token %v (%v)", seed, step, h.token, old)
			return h, false
		}
	}
	m.pools[idx].states[int(h.slot)] = .Drawing
	m.pools[idx].tokens[int(h.slot)] = h.token
	m.last_token = h.token
	append(history, h)
	counts.acquires_ok += 1
	return h, true
}

@(private)
stress_do_handle_op :: proc(t: ^testing.T, mgr: ^Frame_Buffers, m: ^Stress_Model, counts: ^Stress_Counts, op: Stress_Op, h: Buffer_Handle, step: int, seed: u64) -> bool {
	idx, rerr := stress_resolve(m, h)
	expected := rerr
	if expected == .None {
		state := m.pools[idx].states[int(h.slot)]
		if op == .Submit {
			if state != .Drawing {
				expected = .Not_Drawing
			} else if m.pools[idx].retired {
				expected = .Pool_Retired
			}
		} else if op == .Cancel {
			if state != .Drawing { expected = .Not_Drawing }
		} else if op == .Release {
			if state != .Held { expected = .Not_Held }
		} else {
			expected = .Bad_Handle
		}
	}
	got := Frame_Error.Bad_Input
	if op == .Submit { got = submit(mgr, h) }
	if op == .Cancel { got = cancel(mgr, h) }
	if op == .Release { got = release(mgr, h) }
	if got != expected {
		testing.expectf(t, false, "seed %v step %d op %v handle %v expected %v got %v", seed, step, op, h, expected, got)
		return false
	}
	if expected == .Stale_Handle || expected == .Bad_Handle { counts.stale_or_bad += 1 }
	if expected == .Not_Drawing || expected == .Not_Held || expected == .Pool_Retired { counts.wrong_state += 1 }
	if expected != .None { return true }
	slot := int(h.slot)
	if op == .Submit {
		m.pools[idx].states[slot] = .Held
		counts.submits_ok += 1
	} else if op == .Cancel {
		m.pools[idx].states[slot] = .Free
		counts.cancels_ok += 1
	} else if op == .Release {
		m.pools[idx].states[slot] = .Free
		counts.releases_ok += 1
	}
	return true
}

@(private)
stress_do_retire_id :: proc(t: ^testing.T, mgr: ^Frame_Buffers, m: ^Stress_Model, counts: ^Stress_Counts, id: Pool_Id, step: int, seed: u64) -> bool {
	idx := stress_find(m, id) if id != 0 else -1
	expected := Frame_Error.None
	if id == 0 {
		expected = .Bad_Handle
	} else if idx < 0 {
		expected = .Stale_Handle
	} else if m.pools[idx].retired {
		expected = .Already_Retired
	}
	got := retire_pool(mgr, id)
	if got != expected {
		testing.expectf(t, false, "seed %v step %d retire pool %v expected %v got %v", seed, step, id, expected, got)
		return false
	}
	if expected == .Stale_Handle || expected == .Bad_Handle { counts.stale_or_bad += 1 }
	if expected != .None { return true }
	m.pools[idx].retired = true
	if m.current == idx { m.current = -1 }
	counts.retires_ok += 1
	return true
}

@(private)
stress_do_reclaim_id :: proc(t: ^testing.T, mgr: ^Frame_Buffers, m: ^Stress_Model, counts: ^Stress_Counts, id: Pool_Id, step: int, seed: u64) -> bool {
	idx := stress_find(m, id) if id != 0 else -1
	expected := Frame_Error.None
	if id == 0 {
		expected = .Bad_Handle
	} else if idx < 0 {
		expected = .Stale_Handle
	} else if !stress_reclaimable_model(m, idx) {
		expected = .Not_Reclaimable
	}
	got := pool_reclaim(mgr, id)
	if got != expected {
		testing.expectf(t, false, "seed %v step %d reclaim pool %v expected %v got %v", seed, step, id, expected, got)
		return false
	}
	if expected == .Stale_Handle || expected == .Bad_Handle { counts.stale_or_bad += 1 }
	if expected != .None { return true }
	testing.expectf(t, m.current != idx, "seed %v step %d reclaiming current pool %v", seed, step, id)
	for s in 0 ..< STRESS_MAX_SLOTS {
		m.pools[idx].tokens[s] = 0
		m.pools[idx].states[s] = .Empty
	}
	m.pools[idx].exists = false
	m.pools[idx].retired = false
	m.used -= 1
	counts.reclaims_ok += 1
	return true
}

@(private)
stress_choose_op :: proc(m: ^Stress_Model, rng: ^u64) -> Stress_Op {
	r := stress_below(rng, 100)
	_, has_drawing := stress_drawing_handle(m)
	if has_drawing {
		// An orphaned Drawing slot (retired pool) must be cancelled or it
		// blocks its chunk forever; submit here exercises Pool_Retired.
		if r < 30 { return .Submit }
		if r < 55 { return .Cancel }
		if r < 63 { return .Release }
		if r < 71 { return .Acquire }
		if r < 79 { return .Retire }
		if r < 86 { return .Begin }
		if r < 93 { return .Reclaim }
		return .Forged
	}
	if m.current < 0 {
		if m.used >= m.chunks {
			// Retry-after-exhaustion: begin fails until a release+reclaim
			// frees a chunk; keep release share high so progress continues.
			if r < 30 { return .Begin }
			if r < 65 { return .Release }
			if r < 85 { return .Reclaim }
			if r < 95 { return .Retire }
			return .Forged
		}
		if r < 45 { return .Begin }
		if r < 60 { return .Release }
		if r < 70 { return .Reclaim }
		if r < 79 { return .Retire }
		return .Forged
	}
	if r < 30 { return .Acquire }
	if r < 46 { return .Release }
		if r < 55 { return .Submit }
	if r < 63 { return .Cancel }
	if r < 72 { return .Retire }
	if r < 80 { return .Begin }
	if r < 88 { return .Reclaim }
	return .Forged
}

@(private)
stress_drain_held :: proc(t: ^testing.T, mgr: ^Frame_Buffers, m: ^Stress_Model, counts: ^Stress_Counts, seed: u64) -> bool {
	if dh, has_drawing := stress_drawing_handle(m); has_drawing {
		if !stress_do_handle_op(t, mgr, m, counts, .Cancel, dh, 9001, seed) { return false }
	}
	held := make([dynamic]Buffer_Handle, context.temp_allocator)
	for i in 0 ..< m.count {
		if m.pools[i].exists {
			for s in 0 ..< m.per_pool {
				if m.pools[i].states[s] == .Held { append(&held, stress_handle_at(m, i, s)) }
			}
		}
	}
	for n := len(held) - 1; n >= 0; n -= 1 {
		h := held[n]
		forged := Buffer_Handle{pool = h.pool, slot = h.slot, token = h.token + 99}
		if !stress_do_handle_op(t, mgr, m, counts, .Release, forged, 9002, seed) { return false }
		if !stress_do_handle_op(t, mgr, m, counts, .Release, h, 9003, seed) { return false }
		if !stress_do_handle_op(t, mgr, m, counts, .Release, h, 9004, seed) { return false }
	}
	return true
}

@(private)
stress_drain_finish :: proc(t: ^testing.T, mgr: ^Frame_Buffers, m: ^Stress_Model, history: ^[dynamic]Buffer_Handle, counts: ^Stress_Counts, seed: u64, last_pool_before: u32) -> bool {
	if m.current >= 0 {
		if !stress_do_retire_id(t, mgr, m, counts, m.pools[m.current].id, 9010, seed) { return false }
	}
	for idx := m.count - 1; idx >= 0; idx -= 1 {
		if m.pools[idx].exists {
			if !stress_check_pool(t, mgr, m, idx, 9011) { return false }
			if !stress_do_reclaim_id(t, mgr, m, counts, m.pools[idx].id, 9012, seed) { return false }
		}
	}
	testing.expectf(t, m.used == 0 && m.current < 0, "seed %v drain left used %d current %d", seed, m.used, m.current)
	id, ok := stress_do_begin(t, mgr, m, counts, 9020, seed)
	if !ok || u32(id) <= last_pool_before {
		testing.expectf(t, false, "seed %v reuse begin id %v not > %v", seed, id, last_pool_before)
		return false
	}
	h, ok2 := stress_do_acquire(t, mgr, m, history, counts, 9021, seed)
	if !ok2 { return false }
	if !stress_do_handle_op(t, mgr, m, counts, .Submit, h, 9022, seed) { return false }
	if !stress_do_handle_op(t, mgr, m, counts, .Release, h, 9023, seed) { return false }
	if !stress_do_retire_id(t, mgr, m, counts, id, 9024, seed) { return false }
	return stress_do_reclaim_id(t, mgr, m, counts, id, 9025, seed)
}

@(private)
stress_fill_all_chunks :: proc(t: ^testing.T, mgr: ^Frame_Buffers, m: ^Stress_Model, history: ^[dynamic]Buffer_Handle, counts: ^Stress_Counts, seed: u64) -> bool {
	for chunk in 0 ..< m.chunks {
		_, ok := stress_do_begin(t, mgr, m, counts, 8000 + chunk, seed)
		if !ok { return false }
		for s in 0 ..< m.per_pool {
			h, ok2 := stress_do_acquire(t, mgr, m, history, counts, 8100 + chunk * 10 + s, seed)
			if !ok2 { return false }
			if !stress_do_handle_op(t, mgr, m, counts, .Submit, h, 8200 + chunk * 10 + s, seed) { return false }
		}
		if !stress_do_retire_id(t, mgr, m, counts, m.pools[m.current].id, 8300 + chunk, seed) { return false }
	}
	_, ok := stress_do_begin(t, mgr, m, counts, 8400, seed)
	if !ok { return false }
	if !stress_drain_held(t, mgr, m, counts, seed) { return false }
	for idx := m.count - 1; idx >= 0; idx -= 1 {
		if m.pools[idx].exists {
			if !stress_do_reclaim_id(t, mgr, m, counts, m.pools[idx].id, 8500, seed) { return false }
		}
	}
	return m.used == 0
}

@(private)
stress_run_config :: proc(t: ^testing.T, slots: int, per_pool: int, steps: int, seed: u64) {
	mgr := stress_manager(t, slots, per_pool)
	model: Stress_Model
	model.per_pool = per_pool
	model.chunks = slots / per_pool
	model.current = -1
	history := make([dynamic]Buffer_Handle, context.temp_allocator)
	counts: Stress_Counts
	rng := seed | 1
	if !stress_fill_all_chunks(t, &mgr, &model, &history, &counts, seed) {
		testing.expectf(t, false, "seed %v slots %d per %d fill-all-chunks prologue diverged", seed, slots, per_pool)
		return
	}
	for step in 0 ..< steps {
		op := stress_choose_op(&model, &rng)
		if op == .Begin && model.count >= STRESS_MAX_POOLS - 1 { op = .Reclaim }
		ok := true
		switch op {
		case .Acquire:
			_, ok = stress_do_acquire(t, &mgr, &model, &history, &counts, step, seed)
		case .Submit, .Cancel, .Release:
			prefer := 1 if op == .Release else 0
			h := stress_pick_handle(&model, &history, &rng, prefer)
			ok = stress_do_handle_op(t, &mgr, &model, &counts, op, h, step, seed)
		case .Begin:
			_, ok = stress_do_begin(t, &mgr, &model, &counts, step, seed)
		case .Retire:
			ok = stress_do_retire_id(t, &mgr, &model, &counts, stress_pick_pool_id(&model, &rng), step, seed)
		case .Reclaim:
			ok = stress_do_reclaim_id(t, &mgr, &model, &counts, stress_pick_pool_id(&model, &rng), step, seed)
		case .Forged:
			h := stress_pick_handle(&model, &history, &rng, 3)
			fop := Stress_Op.Release
			if sub := stress_below(&rng, 3); sub == 0 {
				fop = .Submit
			} else if sub == 1 {
				fop = .Cancel
			}
			ok = stress_do_handle_op(t, &mgr, &model, &counts, fop, h, step, seed)
		}
		if !ok {
			testing.expectf(t, false, "seed %v slots %d per %d diverged at step %d op %v", seed, slots, per_pool, step, op)
			return
		}
		if step % 19 == 0 && !stress_sweep(t, &mgr, &model, step) { return }
	}
	last_pool_before := model.last_pool
	if !stress_drain_held(t, &mgr, &model, &counts, seed) { return }
	if !stress_drain_finish(t, &mgr, &model, &history, &counts, seed, last_pool_before) { return }
	testing.expectf(t, counts.acquires_ok >= 20, "seed %v slots %d per %d acquires_ok %d", seed, slots, per_pool, counts.acquires_ok)
	testing.expectf(t, counts.submits_ok >= 12, "seed %v submits_ok %d", seed, counts.submits_ok)
	testing.expectf(t, counts.releases_ok >= 12, "seed %v releases_ok %d", seed, counts.releases_ok)
	testing.expectf(t, counts.begins_ok >= 6, "seed %v begins_ok %d", seed, counts.begins_ok)
	testing.expectf(t, counts.retires_ok >= 4, "seed %v retires_ok %d", seed, counts.retires_ok)
	testing.expectf(t, counts.reclaims_ok >= 4, "seed %v reclaims_ok %d", seed, counts.reclaims_ok)
	testing.expectf(t, counts.cancels_ok >= 2, "seed %v cancels_ok %d", seed, counts.cancels_ok)
	testing.expectf(t, counts.stale_or_bad >= 20, "seed %v stale_or_bad %d", seed, counts.stale_or_bad)
	testing.expectf(t, counts.wrong_state >= 10, "seed %v wrong_state %d", seed, counts.wrong_state)
	testing.expectf(t, counts.storage_exhausted >= 1, "seed %v storage_exhausted %d", seed, counts.storage_exhausted)
}

@(private)
Stress_Config :: struct { slots: int, per_pool: int, steps: int, seed: u64 }

@(test)
test_stress_oracle_sequences :: proc(t: ^testing.T) {
	configs := [6]Stress_Config{
		{slots = 1, per_pool = 1, steps = 420, seed = 0x9E3779B97F4A7C15},
		{slots = 2, per_pool = 2, steps = 420, seed = 0xC2B2AE3D27D4EB4F},
		{slots = 4, per_pool = 1, steps = 340, seed = 0x165667B19E3779F9},
		{slots = 6, per_pool = 2, steps = 420, seed = 0x85EBCA77C2B2AE63},
		{slots = 6, per_pool = 3, steps = 420, seed = 0x27D4EB2F165667C5},
		{slots = 12, per_pool = 4, steps = 480, seed = 0xD6E8FEB86659FD93},
	}
	for cfg in configs { stress_run_config(t, cfg.slots, cfg.per_pool, cfg.steps, cfg.seed) }
}

@(test)
test_stress_all_release_orders_three_held :: proc(t: ^testing.T) {
	orders := [6][3]int{{0, 1, 2}, {0, 2, 1}, {1, 0, 2}, {1, 2, 0}, {2, 0, 1}, {2, 1, 0}}
	for perm in 0 ..< 6 {
		mgr := stress_manager(t, 6, 2)
		pa, _ := pool_begin(&mgr)
		a1, _ := acquire(&mgr)
		testing.expect_value(t, submit(&mgr, a1), Frame_Error.None)
		testing.expect_value(t, retire_pool(&mgr, pa), Frame_Error.None)
		pb, _ := pool_begin(&mgr)
		b1, _ := acquire(&mgr)
		testing.expect_value(t, submit(&mgr, b1), Frame_Error.None)
		b2, _ := acquire(&mgr)
		testing.expect_value(t, submit(&mgr, b2), Frame_Error.None)
		testing.expect_value(t, retire_pool(&mgr, pb), Frame_Error.None)
		handles := [3]Buffer_Handle{a1, b1, b2}
		released := [3]bool{}
		for step in 0 ..< 3 {
			idx := orders[perm][step]
			h := handles[idx]
			testing.expect_value(t, release(&mgr, h), Frame_Error.None)
			released[idx] = true
			testing.expect_value(t, release(&mgr, h), Frame_Error.Not_Held)
			forged := Buffer_Handle{pool = h.pool, slot = h.slot, token = h.token + 99}
			testing.expect_value(t, release(&mgr, forged), Frame_Error.Stale_Handle)
			testing.expectf(t, pool_reclaimable(&mgr, pa) == released[0], "perm %d step %d pool A reclaimable mismatch", perm, step)
			testing.expectf(t, pool_reclaimable(&mgr, pb) == (released[1] && released[2]), "perm %d step %d pool B reclaimable mismatch", perm, step)
		}
		testing.expect_value(t, pool_reclaim(&mgr, pa), Frame_Error.None)
		testing.expect_value(t, pool_reclaim(&mgr, pb), Frame_Error.None)
		pc, err := pool_begin(&mgr)
		testing.expect_value(t, err, Frame_Error.None)
		testing.expect(t, pc > pb, "reused chunk gets a newer pool id")
		hc, _ := acquire(&mgr)
		testing.expect_value(t, submit(&mgr, hc), Frame_Error.None)
		testing.expect_value(t, release(&mgr, hc), Frame_Error.None)
	}
}

@(test)
test_stress_resize_during_draw_three_generations :: proc(t: ^testing.T) {
	mgr := stress_manager(t, 6, 2)
	pa, _ := pool_begin(&mgr)
	a1, _ := acquire(&mgr)
	testing.expect_value(t, submit(&mgr, a1), Frame_Error.None)
	a2, _ := acquire(&mgr)
	testing.expect_value(t, retire_pool(&mgr, pa), Frame_Error.None)
	testing.expect_value(t, submit(&mgr, a2), Frame_Error.Pool_Retired)
	testing.expect_value(t, release(&mgr, a2), Frame_Error.Not_Held)
	_, err_no_pool := acquire(&mgr)
	testing.expect_value(t, err_no_pool, Frame_Error.No_Pool)
	pb, _ := pool_begin(&mgr)
	_, err_blocked := acquire(&mgr)
	testing.expect_value(t, err_blocked, Frame_Error.Frame_In_Progress)
	testing.expect_value(t, cancel(&mgr, a2), Frame_Error.None)
	b1, _ := acquire(&mgr)
	testing.expect_value(t, submit(&mgr, b1), Frame_Error.None)
	b2, _ := acquire(&mgr)
	testing.expect_value(t, submit(&mgr, b2), Frame_Error.None)
	testing.expect_value(t, retire_pool(&mgr, pb), Frame_Error.None)
	pc, _ := pool_begin(&mgr)
	c1, _ := acquire(&mgr)
	testing.expect_value(t, retire_pool(&mgr, pc), Frame_Error.None)
	testing.expect_value(t, submit(&mgr, c1), Frame_Error.Pool_Retired)
	_, err_full := pool_begin(&mgr)
	testing.expect_value(t, err_full, Frame_Error.Storage_Exhausted)
	testing.expect_value(t, release(&mgr, b2), Frame_Error.None)
	testing.expect_value(t, release(&mgr, a1), Frame_Error.None)
	testing.expect_value(t, cancel(&mgr, c1), Frame_Error.None)
	testing.expect(t, pool_reclaimable(&mgr, pa), "A drained out of order")
	testing.expect(t, !pool_reclaimable(&mgr, pb), "B still holds b1")
	testing.expect(t, pool_reclaimable(&mgr, pc), "C drained by cancel")
	testing.expect_value(t, pool_reclaim(&mgr, pa), Frame_Error.None)
	testing.expect_value(t, pool_reclaim(&mgr, pc), Frame_Error.None)
	pd, err_d := pool_begin(&mgr)
	testing.expect_value(t, err_d, Frame_Error.None)
	testing.expect(t, pd > pc, "retry after reclaim mints newer pool")
	d1, _ := acquire(&mgr)
	testing.expect_value(t, release(&mgr, a1), Frame_Error.Stale_Handle)
	testing.expect_value(t, submit(&mgr, d1), Frame_Error.None)
	testing.expect_value(t, release(&mgr, b1), Frame_Error.None)
	testing.expect_value(t, pool_reclaim(&mgr, pb), Frame_Error.None)
	testing.expect_value(t, release(&mgr, d1), Frame_Error.None)
	}

@(test)
test_stress_capacity_one_retry_and_reverse_drain :: proc(t: ^testing.T) {
	mgr := stress_manager(t, 3, 1)
	pa, _ := pool_begin(&mgr)
	a, _ := acquire(&mgr)
	testing.expect_value(t, submit(&mgr, a), Frame_Error.None)
	_, err_full := acquire(&mgr)
	testing.expect_value(t, err_full, Frame_Error.No_Free_Buffer)
	testing.expect_value(t, retire_pool(&mgr, pa), Frame_Error.None)
	pb, _ := pool_begin(&mgr)
	b, _ := acquire(&mgr)
	testing.expect_value(t, submit(&mgr, b), Frame_Error.None)
	testing.expect_value(t, retire_pool(&mgr, pb), Frame_Error.None)
	pc, _ := pool_begin(&mgr)
	c, _ := acquire(&mgr)
	testing.expect_value(t, submit(&mgr, c), Frame_Error.None)
	testing.expect_value(t, retire_pool(&mgr, pc), Frame_Error.None)
	_, err_ex := pool_begin(&mgr)
	testing.expect_value(t, err_ex, Frame_Error.Storage_Exhausted)
	testing.expect_value(t, release(&mgr, c), Frame_Error.None)
	testing.expect_value(t, release(&mgr, c), Frame_Error.Not_Held)
	testing.expect_value(t, pool_reclaim(&mgr, pc), Frame_Error.None)
	pd, err_d := pool_begin(&mgr)
	testing.expect_value(t, err_d, Frame_Error.None)
	testing.expect(t, pd > pc, "capacity-one retry pool is newer")
	d, _ := acquire(&mgr)
	testing.expect_value(t, submit(&mgr, d), Frame_Error.None)
	testing.expect_value(t, release(&mgr, a), Frame_Error.None)
	testing.expect_value(t, release(&mgr, b), Frame_Error.None)
	testing.expect_value(t, pool_reclaim(&mgr, pa), Frame_Error.None)
	testing.expect_value(t, pool_reclaim(&mgr, pb), Frame_Error.None)
	testing.expect_value(t, release(&mgr, d), Frame_Error.None)
	testing.expect_value(t, retire_pool(&mgr, pd), Frame_Error.None)
	testing.expect_value(t, pool_reclaim(&mgr, pd), Frame_Error.None)
	pe, _ := pool_begin(&mgr)
	testing.expect(t, pe > pd, "pool ids keep increasing after full drain")
	e, _ := acquire(&mgr)
	testing.expect(t, e.token != a.token && e.token != b.token && e.token != c.token && e.token != d.token, "drained reuse mints a fresh token")
	testing.expect_value(t, cancel(&mgr, e), Frame_Error.None)
}

// Managers can issue identical handles. This checks the case where
// the second manager has already advanced to a different pool.
@(test)
test_stress_handles_from_unrelated_pool_generations :: proc(t: ^testing.T) {
	a_mgr := stress_manager(t, 4, 2)
	b_mgr := stress_manager(t, 6, 3)
	pa, _ := pool_begin(&a_mgr)
	ha, _ := acquire(&a_mgr)
	testing.expect_value(t, submit(&a_mgr, ha), Frame_Error.None)
	last_b: Pool_Id = 0
	for _ in 0 ..< 3 {
		pb, _ := pool_begin(&b_mgr)
		last_b = pb
		testing.expect_value(t, retire_pool(&b_mgr, pb), Frame_Error.None)
		testing.expect_value(t, pool_reclaim(&b_mgr, pb), Frame_Error.None)
	}
	pb_now, _ := pool_begin(&b_mgr)
	testing.expect(t, pb_now > last_b, "B pool ids advance past A pool")
	testing.expect(t, pb_now != pa, "B live pool is not A pool")
	hb, _ := acquire(&b_mgr)
	testing.expect_value(t, release(&a_mgr, hb), Frame_Error.Stale_Handle)
	testing.expect_value(t, submit(&a_mgr, hb), Frame_Error.Stale_Handle)
	testing.expect_value(t, cancel(&a_mgr, hb), Frame_Error.Stale_Handle)
	testing.expect_value(t, release(&b_mgr, ha), Frame_Error.Stale_Handle)
	_, err_q := buffer_handle(&a_mgr, hb.pool, hb.slot)
	testing.expect_value(t, err_q, Frame_Error.Stale_Handle)
	cross_slot := Buffer_Handle{pool = hb.pool, slot = 2, token = hb.token}
	testing.expect_value(t, release(&a_mgr, cross_slot), Frame_Error.Bad_Handle)
	testing.expect_value(t, submit(&b_mgr, hb), Frame_Error.None)
	testing.expect_value(t, release(&a_mgr, ha), Frame_Error.None)
	testing.expect_value(t, release(&b_mgr, hb), Frame_Error.None)
}

@(test)
test_stress_never_acquired_slot_and_unknown_pool_queries :: proc(t: ^testing.T) {
	mgr := stress_manager(t, 4, 2)
	pool, _ := pool_begin(&mgr)
	for slot in 0 ..< 2 {
		h, err := buffer_handle(&mgr, pool, u32(slot))
		testing.expect_value(t, err, Frame_Error.None)
		testing.expect_value(t, h, Buffer_Handle{pool = pool, slot = u32(slot), token = 0})
	}
	testing.expect(t, !pool_reclaimable(&mgr, pool), "live pool is not reclaimable")
	testing.expect(t, !pool_reclaimable(&mgr, Pool_Id(7777)), "unknown pool is not reclaimable")
	testing.expect(t, !pool_reclaimable(&mgr, 0), "zero pool is not reclaimable")
}
