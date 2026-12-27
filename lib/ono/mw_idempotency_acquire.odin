package ono

import "core:mem"
import "core:sync"
import "core:time"

// Acquire, complete, drop and sweep are the request-facing operations of the idempotency store.
// They work on u32 handles into the flat entry array of the store.

// idem_recycle_empty_locked returns an allocated but unused handle to its shard free list.
@(private)
idem_recycle_empty_locked :: proc(store: ^Idem_Store, shard: ^Idem_Shard, handle: u32) {
	entry := idem_entry_at(store, handle)
	entry^ = Idem_Entry{next_free = shard.free_head}
	shard.free_head = handle
}

@(private)
idem_clone_saved :: proc(s: Saved_Response, loop: ^Idem_Loop, arena: mem.Allocator) -> (Saved_Response, bool) {
	if loop != nil {
		if cloned, ok := saved_response_clone_inline(s, loop.bytes[:], loop.headers[:]); ok {
			return cloned, true
		}
	}
	return saved_response_clone_arena(s, arena)
}

// idem_acquire handles one request for a key: a new entry, a replay, 409, 422 or a full store.
@(private)
idem_acquire :: proc(
	store: ^Idem_Store,
	scope, key: string,
	fingerprint: u64,
	loop: ^Idem_Loop,
	arena: mem.Allocator,
) -> (result: Idem_Acquire) {
	hash := idem_key_hash(store, scope, key)
	shard_index := int(hash % u64(store.shard_count))
	shard := &store.shards[shard_index]
	now := time.tick_now()
	sync.mutex_lock(&shard.mu)
	handle := idem_find_locked(store, shard, hash, scope, key)
	if handle != 0 && idem_expired(store, idem_entry_at(store, handle), now) {
		idem_remove_locked(store, shard, handle)
		handle = 0
	}
	if handle != 0 {
		entry := idem_entry_at(store, handle)
		if entry.fingerprint != fingerprint {
			sync.mutex_unlock(&shard.mu)
			return Idem_Acquire{kind = .Conflict}
		}
		if entry.state == .In_Progress {
			sync.mutex_unlock(&shard.mu)
			return Idem_Acquire{kind = .In_Progress}
		}
		cloned, copied := idem_clone_saved(entry.saved, loop, arena)
		sync.mutex_unlock(&shard.mu)
		if !copied {
			return Idem_Acquire{kind = .Error}
		}
		return Idem_Acquire{kind = .Replay, saved = cloned}
	}
	sync.mutex_unlock(&shard.mu)

	base := size_of(Idem_Entry) + len(scope) + len(key)
	if !idem_reserve(store, base) {
		return Idem_Acquire{kind = .Full}
	}
	scope_copy, sok := saved_copy_slice(transmute([]u8)scope, store.allocator)
	if !sok {
		idem_release_bytes(store, base)
		return Idem_Acquire{kind = .Full}
	}
	key_copy, kok := saved_copy_slice(transmute([]u8)key, store.allocator)
	if !kok {
		if len(scope_copy) > 0 {
			delete(scope_copy, store.allocator)
		}
		idem_release_bytes(store, base)
		return Idem_Acquire{kind = .Full}
	}
	new_handle, hok := idem_entry_alloc(store, shard_index)
	if !hok {
		if len(scope_copy) > 0 {
			delete(scope_copy, store.allocator)
		}
		if len(key_copy) > 0 {
			delete(key_copy, store.allocator)
		}
		idem_release_bytes(store, base)
		return Idem_Acquire{kind = .Full}
	}
	sync.mutex_lock(&shard.mu)
	existing := idem_find_locked(store, shard, hash, scope, key)
	now = time.tick_now()
	if existing != 0 && idem_expired(store, idem_entry_at(store, existing), now) {
		idem_remove_locked(store, shard, existing)
		existing = 0
	}
	if existing != 0 {
		entry := idem_entry_at(store, existing)
		kind := Idem_Acquire_Kind.Conflict
		replay_saved: Saved_Response
		copied := false
		if entry.fingerprint == fingerprint {
			if entry.state == .In_Progress {
				kind = .In_Progress
			} else {
				replay_saved, copied = idem_clone_saved(entry.saved, loop, arena)
				if !copied {
					kind = .Error
				} else {
					kind = .Replay
				}
			}
		}
		idem_recycle_empty_locked(store, shard, new_handle)
		sync.mutex_unlock(&shard.mu)
		idem_release_bytes(store, base)
		if len(scope_copy) > 0 {
			delete(scope_copy, store.allocator)
		}
		if len(key_copy) > 0 {
			delete(key_copy, store.allocator)
		}
		return Idem_Acquire{kind = kind, saved = replay_saved}
	}
	entry := idem_entry_at(store, new_handle)
	entry.hash = hash
	entry.fingerprint = fingerprint
	entry.state = .In_Progress
	entry.scope = scope_copy
	entry.key = key_copy
	entry.size = base
	idx := idem_bucket_index(shard, hash)
	entry.next_hash = shard.buckets[idx]
	shard.buckets[idx] = new_handle
	sync.mutex_unlock(&shard.mu)
	return Idem_Acquire{kind = .New, shard = shard_index, entry = new_handle}
}

// idem_complete stores the saved answer on an in-progress entry and marks it done.
@(private)
idem_complete :: proc(store: ^Idem_Store, shard_index: int, handle: u32, saved: Saved_Response, added: int) -> bool {
	if handle == 0 || shard_index < 0 || shard_index >= store.shard_count {
		return false
	}
	shard := &store.shards[shard_index]
	sync.mutex_lock(&shard.mu)
	if handle > u32(len(store.entries)) {
		sync.mutex_unlock(&shard.mu)
		return false
	}
	entry := idem_entry_at(store, handle)
	if !entry.live || entry.state != .In_Progress {
		sync.mutex_unlock(&shard.mu)
		return false
	}
	entry.saved = saved
	entry.size += added
	entry.state = .Done
	entry.done_at = time.tick_now()
	idem_done_push_tail(store, shard, handle)
	sync.mutex_unlock(&shard.mu)
	return true
}

// idem_drop removes an in-progress entry when its request failed or streamed its answer.
@(private)
idem_drop :: proc(store: ^Idem_Store, shard_index: int, handle: u32) {
	if handle == 0 || shard_index < 0 || shard_index >= store.shard_count {
		return
	}
	shard := &store.shards[shard_index]
	sync.mutex_lock(&shard.mu)
	if handle <= u32(len(store.entries)) {
		idem_remove_locked(store, shard, handle)
	}
	sync.mutex_unlock(&shard.mu)
}

// idem_store_sweep frees a bounded step of expired completed entries. The done list of each shard
// is ordered by done_at, so expired entries are at its head.
@(private)
idem_store_sweep :: proc(store: ^Idem_Store) {
	if store == nil || store.shard_count <= 0 {
		return
	}
	turn := sync.atomic_add_explicit(&store.sweep_turn, 1, .Relaxed)
	start := int(turn % u64(store.shard_count))
	budget := IDEM_SWEEP_BUDGET
	now := time.tick_now()
	for n in 0 ..< store.shard_count {
		if budget <= 0 {
			return
		}
		shard := &store.shards[(start + n) % store.shard_count]
		if !sync.mutex_try_lock(&shard.mu) {
			continue
		}
		for budget > 0 && shard.done_head != 0 {
			handle := shard.done_head
			entry := idem_entry_at(store, handle)
			if !idem_expired(store, entry, now) {
				break
			}
			idem_remove_locked(store, shard, handle)
			budget -= 1
		}
		sync.mutex_unlock(&shard.mu)
	}
}
