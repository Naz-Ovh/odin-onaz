package ono

import "core:crypto"
import "core:mem"
import "core:sync"

// Session_Memory is bounded storage shared by request loops. It must not be copied after use.
@(private)
Session_Memory :: struct {
	owned:          bool,
	base_allocator: mem.Allocator,
	max_sessions:   int,
	max_bytes:      int,
	shard_count:    int,
	hash_key:       [2][16]u8,
	shards:         [SESSION_MEMORY_SHARDS]Session_Memory_Shard,
}

// session_memory_setup records limits and keys; storage is allocated on the first write.
@(private, require_results)
session_memory_setup :: proc(
	store: ^Session_Memory,
	max_sessions, max_bytes: int,
	owned: bool,
	allocator: mem.Allocator,
) -> bool {
	if store == nil || max_sessions <= 0 || max_bytes <= 0 {
		return false
	}
	if !owned && allocator.procedure == nil {
		return false
	}
	store^ = {}
	store.owned, store.base_allocator = owned, allocator
	store.max_sessions, store.max_bytes = max_sessions, max_bytes
	shards := 1
	if max_sessions >= SESSION_MEMORY_SHARDS && max_bytes >= SESSION_MEMORY_SHARDS {
		shards = SESSION_MEMORY_SHARDS
	}
	store.shard_count = shards
	// Tag keys and nonces come from the OS secure source through crypto.rand_bytes.
	for &key in store.hash_key {
		crypto.rand_bytes(key[:])
	}
	for i in 0 ..< shards {
		shard := &store.shards[i]
		shard.owned = owned
		shard.max_sessions = max_sessions / shards + (1 if i < max_sessions % shards else 0)
		shard.max_bytes = max_bytes / shards + (1 if i < max_bytes % shards else 0)
		shard.free_records, shard.free_blocks, shard.lru_head, shard.lru_tail = -1, -1, -1, -1
		if !owned {
			shard.allocator = allocator
		}
	}
	return true
}

// session_memory_init records limits with an explicit allocator.
@(private, require_results)
session_memory_init :: proc(store: ^Session_Memory, max_sessions, max_bytes: int, allocator: mem.Allocator) -> bool {
	if allocator.procedure == nil {
		return false
	}
	return session_memory_setup(store, max_sessions, max_bytes, false, allocator)
}

// session_memory_init_owned records limits for storage owned and released per shard.
@(private, require_results)
session_memory_init_owned :: proc(store: ^Session_Memory, max_sessions, max_bytes: int) -> bool {
	return session_memory_setup(store, max_sessions, max_bytes, true, {})
}

// session_memory_destroy frees owned storage after all request loops have stopped.
@(private)
session_memory_destroy :: proc(store: ^Session_Memory) {
	if store == nil {
		return
	}
	for i in 0 ..< store.shard_count {
		shard := &store.shards[i]
		sync.mutex_lock(&shard.lock)
		shard.active_count = 0
		session_memory_shard_free_locked(shard)
		sync.mutex_unlock(&shard.lock)
	}
	store^ = {}
}

// session_memory_get copies one unexpired record and updates its last-use order.
@(private, require_results)
session_memory_get :: proc(store: ^Session_Memory, id: ^[32]u8, now: u64, out: []u8) -> (int, bool) {
	if store == nil || id == nil || store.shard_count <= 0 {
		return 0, false
	}
	tag := session_memory_tag(store, id)
	shard := &store.shards[int(tag[0] & u64(store.shard_count - 1))]
	sync.mutex_lock(&shard.lock)
	defer sync.mutex_unlock(&shard.lock)
	index, _, found := session_memory_table_find(shard, tag, id)
	if !found {
		return 0, false
	}
	rec := &shard.records[index]
	if rec.expires <= now {
		session_memory_remove_locked(shard, index)
		if shard.active_count == 0 {
			session_memory_shard_free_locked(shard)
		}
		return 0, false
	}
	if rec.length > len(out) || !session_memory_blocks_read(shard, rec, out) {
		return 0, false
	}
	length := rec.length
	session_memory_lru_touch(shard, index)
	return length, true
}

// session_memory_put saves a record, evicting least recently used entries when necessary.
@(private, require_results)
session_memory_put :: proc(
	store: ^Session_Memory,
	id: ^[32]u8,
	expires, now: u64,
	data: []u8,
	only_new := false,
	must_exist := false,
) -> bool {
	if store == nil || id == nil || expires <= now || store.shard_count <= 0 || len(data) > store.max_bytes {
		return false
	}
	tag := session_memory_tag(store, id)
	shard := &store.shards[int(tag[0] & u64(store.shard_count - 1))]
	sync.mutex_lock(&shard.lock)
	defer sync.mutex_unlock(&shard.lock)
	if len(data) > shard.max_bytes {
		return false
	}
	if !shard.allocated {
		if must_exist || !session_memory_shard_allocate_locked(shard) {
			return false
		}
	}
	index, _, found := session_memory_table_find(shard, tag, id)
	if (found && only_new) || (!found && must_exist) {
		return false
	}
	if found {
		session_memory_remove_locked(shard, index)
	}
	needed := session_memory_blocks_needed(len(data))
	for {
		enough := shard.free_records >= 0 && shard.free_block_count >= needed &&
			shard.used_bytes + len(data) <= shard.max_bytes
		if enough {
			break
		}
		tail := shard.lru_tail
		if tail < 0 {
			return false
		}
		session_memory_remove_locked(shard, tail)
	}
	record := shard.free_records
	shard.free_records = shard.records[record].next
	head, blocks_ok := session_memory_blocks_write(shard, data)
	if !blocks_ok {
		shard.records[record].next = shard.free_records
		shard.free_records = record
		return false
	}
	rec := &shard.records[record]
	rec.id = id^
	rec.expires = expires
	rec.head = head
	rec.length = len(data)
	rec.prev, rec.next, rec.slot = -1, -1, -1
	rec.active = true
	shard.used_bytes += len(data)
	shard.active_count += 1
	session_memory_lru_push_head(shard, record)
	if !session_memory_table_insert(shard, tag, record) {
		session_memory_lru_unlink(shard, record)
		if head >= 0 {
			session_memory_blocks_free_chain(shard, head)
		}
		shard.used_bytes -= rec.length
		shard.active_count -= 1
		rec^ = {}
		rec.head, rec.prev, rec.next, rec.slot = -1, -1, -1, -1
		rec.next = shard.free_records
		shard.free_records = record
		return false
	}
	return true
}

// session_memory_delete removes one identifier, if present.
@(private)
session_memory_delete :: proc(store: ^Session_Memory, id: ^[32]u8) {
	if store == nil || id == nil || store.shard_count <= 0 {
		return
	}
	tag := session_memory_tag(store, id)
	shard := &store.shards[int(tag[0] & u64(store.shard_count - 1))]
	sync.mutex_lock(&shard.lock)
	defer sync.mutex_unlock(&shard.lock)
	index, _, found := session_memory_table_find(shard, tag, id)
	if !found {
		return
	}
	session_memory_remove_locked(shard, index)
	if shard.active_count == 0 {
		session_memory_shard_free_locked(shard)
	}
}

// session_memory_sweep checks a small fixed number of records in each shard for expiry.
@(private)
session_memory_sweep :: proc(store: ^Session_Memory, state: ^Session_Loop_State, now: u64) {
	if store == nil || state == nil || store.shard_count <= 0 {
		return
	}
	for i in 0 ..< store.shard_count {
		shard := &store.shards[i]
		sync.mutex_lock(&shard.lock)
		if shard.allocated && len(shard.records) > 0 {
			count := len(shard.records)
			pos := state.cursors[i] % count
			for _ in 0 ..< SESSION_MEMORY_SWEEP_PER_SHARD {
				if pos >= count {
					pos = 0
				}
				rec := &shard.records[pos]
				if rec.active && rec.expires <= now {
					session_memory_remove_locked(shard, pos)
				}
				pos += 1
			}
			state.cursors[i] = pos % count
			if shard.active_count == 0 {
				session_memory_shard_free_locked(shard)
			}
		} else {
			state.cursors[i] = 0
		}
		sync.mutex_unlock(&shard.lock)
	}
}
