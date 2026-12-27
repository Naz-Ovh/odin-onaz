package ono

import "core:hash/xxhash"
import "core:mem"
import "core:sync"
import "core:time"

// The memory store of the idempotency middleware. It is shared by all loops and split into shards
// with short locks. Entries live in one flat array with a free list and u32 handles (bucket chain,
// done list). The operations below are the clean place a Redis store would replace: acquire,
// complete, drop, sweep and destroy. The rest of the middleware only calls them.

@(private)
IDEM_SHARDS :: 16

@(private)
IDEM_BUCKETS :: 256

@(private)
IDEM_SWEEP_BUDGET :: 8

@(private)
Idem_State :: enum u8 {
	In_Progress,
	Done,
}

@(private)
Idem_Entry :: struct {
	live:        bool,
	state:       Idem_State,
	next_free:   u32,
	next_hash:   u32,
	prev_done:   u32,
	next_done:   u32,
	hash:        u64,
	fingerprint: u64,
	scope:       []u8,
	key:         []u8,
	done_at:     time.Tick,
	saved:       Saved_Response,
	size:        int, // Bytes reserved against max_bytes.
}

@(private)
Idem_Shard :: struct {
	mu:        sync.Mutex,
	buckets:   []u32,
	free_head: u32,
	done_head: u32, // Oldest completed entry.
	done_tail: u32, // Newest completed entry.
}

@(private)
Idem_Store :: struct {
	allocator:        mem.Allocator,
	hash_seed:        u64,
	lifetime_seconds: int,
	max_bytes:        int,
	shard_count:      int,
	bytes_used:       u64, // Atomic: reserved bytes of all entries.
	sweep_turn:       u64, // Atomic: spreads sweep work between loops.
	entries:          [dynamic]Idem_Entry,
	shards:           [IDEM_SHARDS]Idem_Shard,
}

// Idem_Loop is the per-loop state of the idempotency middleware: a small replay buffer and the
// shared store it sweeps.
@(private)
Idem_Loop :: struct {
	data:    ^Idem_Data,
	bytes:   [256]u8,
	headers: [8]Static_Header,
}

@(private)
Idem_Acquire_Kind :: enum u8 {
	New,
	Replay,
	In_Progress,
	Conflict,
	Full,
	Error,
}

@(private)
Idem_Acquire :: struct {
	kind:  Idem_Acquire_Kind,
	shard: int,
	entry: u32,
	saved: Saved_Response,
}

@(private)
idem_entry_at :: #force_inline proc(store: ^Idem_Store, handle: u32) -> ^Idem_Entry {
	return &store.entries[int(handle) - 1]
}

// idem_loop_make makes the replay buffer and sweep state of one loop.
@(private)
idem_loop_make :: proc(data: rawptr, allocator: mem.Allocator) -> rawptr {
	loop, err := new(Idem_Loop, allocator)
	if err != nil {
		return nil
	}
	loop.data = (^Idem_Data)(data)
	return rawptr(loop)
}

// idem_loop_sweep frees a bounded step of expired idempotency entries.
@(private)
idem_loop_sweep :: proc(data, state: rawptr) {
	_ = data
	if state == nil {
		return
	}
	loop := (^Idem_Loop)(state)
	if loop.data != nil {
		idem_store_sweep(&loop.data.store)
	}
}

// idem_loop_destroy frees the replay buffer of one loop.
@(private)
idem_loop_destroy :: proc(data, state: rawptr, allocator: mem.Allocator) {
	_ = data
	if state != nil {
		free(state, allocator)
	}
}

@(private)
idem_mix :: proc(a, b: u64) -> u64 {
	return (a ~ b) * 0x9e3779b97f4a7c15
}

// idem_key_hash hashes the scope and the idempotency key with the secret seed of the store.
@(private)
idem_key_hash :: proc(store: ^Idem_Store, scope, key: string) -> u64 {
	if len(scope) == 0 {
		return xxhash.XXH64(transmute([]u8)key, store.hash_seed)
	}
	h1 := xxhash.XXH64(transmute([]u8)scope, store.hash_seed)
	h2 := xxhash.XXH64(transmute([]u8)key, store.hash_seed)
	return idem_mix(h1, h2)
}

// idem_fp_put feeds one length-framed field into a fast seeded hash.
@(private)
idem_fp_put :: #force_inline proc(seed: u64, text: string) -> u64 {
	x := seed ~ u64(len(text)) * 0x9e3779b97f4a7c15
	for i in 0 ..< len(text) {
		x = (x ~ u64(text[i])) * 0x100000001b3
	}
	return x
}

@(private)
idem_private_headers :: proc(r: ^Request) -> (auth, cookie: string) {
	has_auth, has_cookie := false, false
	for h in r.req_headers {
		if !has_auth && eq_ci_ascii(h.name, "Authorization") {
			auth, has_auth = h.value, true
		}
		if !has_cookie && eq_ci_ascii(h.name, "Cookie") {
			cookie, has_cookie = h.value, true
		}
	}
	return auth, cookie
}

// idem_read_headers reads the key, Authorization and Cookie in one pass over the headers.
@(private)
idem_read_headers :: proc(r: ^Request, key_header: string) -> (key, auth, cookie: string) {
	has_key, has_auth, has_cookie := false, false, false
	for h in r.req_headers {
		if !has_key && eq_ci_ascii(h.name, key_header) {
			key, has_key = h.value, true
		}
		if !has_auth && eq_ci_ascii(h.name, "Authorization") {
			auth, has_auth = h.value, true
		}
		if !has_cookie && eq_ci_ascii(h.name, "Cookie") {
			cookie, has_cookie = h.value, true
		}
	}
	return key, auth, cookie
}

// idem_fingerprint_parts hashes the request fields that must match for the same key. Without a
// scope, Authorization and Cookie belong to the fingerprint, so another user never gets it.
@(private)
idem_fingerprint_parts :: proc(r: ^Request, seed: u64, auth, cookie: string, include_private: bool) -> u64 {
	h := seed
	path := full_path(r)
	h = idem_fp_put(h, r.method)
	h = idem_fp_put(h, path)
	h = idem_fp_put(h, r.query)
	if include_private {
		h = idem_fp_put(h, auth)
		h = idem_fp_put(h, cookie)
	}
	if len(r.body) >= 64 {
		h = idem_mix(h, xxhash.XXH64(r.body, seed))
		h = idem_mix(h, u64(len(r.body)))
	} else {
		h = idem_fp_put(h, string(r.body))
	}
	return idem_mix(h, seed)
}

@(private)
idem_fingerprint :: proc(r: ^Request, seed: u64, include_private: bool) -> u64 {
	auth, cookie := "", ""
	if include_private {
		auth, cookie = idem_private_headers(r)
	}
	return idem_fingerprint_parts(r, seed, auth, cookie, include_private)
}

// idem_store_prepare sets up the shared store and its bucket tables in the prepare arena.
@(private)
idem_store_prepare :: proc(store: ^Idem_Store, lifetime_seconds, max_bytes: int, env: ^Prepare_Env) -> string {
	allocator := env.app_allocator
	if allocator.procedure == nil {
		allocator = env.allocator
	}
	store.allocator = allocator
	store.hash_seed = random_seed_u64()
	store.lifetime_seconds = lifetime_seconds
	store.max_bytes = max_bytes
	entries, eerr := make([dynamic]Idem_Entry, 0, 0, allocator)
	if eerr != nil {
		return "out of memory"
	}
	store.entries = entries
	count := 1
	if max_bytes >= 64 * 1024 {
		count = max_bytes / (64 * 1024)
		if count > IDEM_SHARDS {
			count = IDEM_SHARDS
		}
	}
	store.shard_count = count
	for i in 0 ..< count {
		buckets, err := make([]u32, IDEM_BUCKETS, env.allocator)
		if err != nil {
			return "out of memory"
		}
		store.shards[i].buckets = buckets
	}
	return ""
}

@(private)
idem_free_entry_fields :: proc(store: ^Idem_Store, entry: ^Idem_Entry) {
	if len(entry.scope) > 0 {
		delete(entry.scope, store.allocator)
	}
	if len(entry.key) > 0 {
		delete(entry.key, store.allocator)
	}
	saved_response_free(&entry.saved, store.allocator)
	entry.scope = nil
	entry.key = nil
}

// idem_store_destroy frees every entry that is still in the store.
@(private)
idem_store_destroy :: proc(store: ^Idem_Store) {
	if store == nil {
		return
	}
	for i in 0 ..< len(store.entries) {
		entry := &store.entries[i]
		if entry.live {
			idem_free_entry_fields(store, entry)
			entry.live = false
		}
	}
	if len(store.entries) > 0 {
		delete(store.entries)
	}
	store.entries = nil
	sync.atomic_store_explicit(&store.bytes_used, 0, .Relaxed)
}

@(private)
idem_try_reserve :: proc(store: ^Idem_Store, bytes: int) -> bool {
	if bytes <= 0 || bytes > store.max_bytes {
		return false
	}
	total := u64(store.max_bytes)
	add := u64(bytes)
	for {
		cur := sync.atomic_load_explicit(&store.bytes_used, .Relaxed)
		if cur > total || add > total - cur {
			return false
		}
		_, ok := sync.atomic_compare_exchange_weak_explicit(
			&store.bytes_used,
			cur,
			cur + add,
			.Acq_Rel,
			.Relaxed,
		)
		if ok {
			return true
		}
	}
}

@(private)
idem_release_bytes :: proc(store: ^Idem_Store, bytes: int) {
	if bytes <= 0 {
		return
	}
	_ = sync.atomic_sub_explicit(&store.bytes_used, u64(bytes), .Acq_Rel)
}

// idem_reserve reserves bytes, evicting the oldest completed entries when needed.
@(private)
idem_reserve :: proc(store: ^Idem_Store, bytes: int) -> bool {
	if bytes <= 0 || bytes > store.max_bytes {
		return false
	}
	for _ in 0 ..< 4096 {
		if idem_try_reserve(store, bytes) {
			return true
		}
		if !idem_evict_one(store) {
			return false
		}
	}
	return false
}

// idem_evict_one removes the oldest completed entry across all shards. It never touches an entry
// that is still in progress.
@(private)
idem_evict_one :: proc(store: ^Idem_Store) -> bool {
	if store.shard_count <= 0 {
		return false
	}
	for _ in 0 ..< 4 {
		best_shard := -1
		best_handle := u32(0)
		best_time: time.Tick
		for i in 0 ..< store.shard_count {
			shard := &store.shards[i]
			if !sync.mutex_try_lock(&shard.mu) {
				continue
			}
			handle := shard.done_head
			if handle != 0 {
				entry := idem_entry_at(store, handle)
				if best_shard < 0 || time.tick_diff(best_time, entry.done_at) < 0 {
					best_shard = i
					best_handle = handle
					best_time = entry.done_at
				}
			}
			sync.mutex_unlock(&shard.mu)
		}
		if best_shard < 0 {
			return false
		}
		shard := &store.shards[best_shard]
		sync.mutex_lock(&shard.mu)
		if shard.done_head == best_handle {
			idem_remove_locked(store, shard, best_handle)
			sync.mutex_unlock(&shard.mu)
			return true
		}
		sync.mutex_unlock(&shard.mu)
	}
	return false
}

@(private)
idem_bucket_index :: proc(shard: ^Idem_Shard, hash: u64) -> int {
	return int((hash >> 32) & u64(len(shard.buckets) - 1))
}

@(private)
idem_find_locked :: proc(store: ^Idem_Store, shard: ^Idem_Shard, hash: u64, scope, key: string) -> u32 {
	idx := idem_bucket_index(shard, hash)
	cur := shard.buckets[idx]
	for cur != 0 {
		entry := idem_entry_at(store, cur)
		if entry.live && entry.hash == hash && string(entry.scope) == scope && string(entry.key) == key {
			return cur
		}
		cur = entry.next_hash
	}
	return 0
}

@(private)
idem_done_remove :: proc(store: ^Idem_Store, shard: ^Idem_Shard, handle: u32) {
	entry := idem_entry_at(store, handle)
	if entry.prev_done != 0 {
		idem_entry_at(store, entry.prev_done).next_done = entry.next_done
	} else if shard.done_head == handle {
		shard.done_head = entry.next_done
	}
	if entry.next_done != 0 {
		idem_entry_at(store, entry.next_done).prev_done = entry.prev_done
	} else if shard.done_tail == handle {
		shard.done_tail = entry.prev_done
	}
	entry.prev_done, entry.next_done = 0, 0
}

@(private)
idem_done_push_tail :: proc(store: ^Idem_Store, shard: ^Idem_Shard, handle: u32) {
	entry := idem_entry_at(store, handle)
	entry.prev_done = shard.done_tail
	entry.next_done = 0
	if shard.done_tail != 0 {
		idem_entry_at(store, shard.done_tail).next_done = handle
	} else {
		shard.done_head = handle
	}
	shard.done_tail = handle
}

@(private)
idem_remove_locked :: proc(store: ^Idem_Store, shard: ^Idem_Shard, handle: u32) {
	entry := idem_entry_at(store, handle)
	if !entry.live {
		return
	}
	if entry.state == .Done {
		idem_done_remove(store, shard, handle)
	}
	idx := idem_bucket_index(shard, entry.hash)
	prev, cur := u32(0), shard.buckets[idx]
	for cur != 0 {
		if cur == handle {
			next := idem_entry_at(store, cur).next_hash
			if prev == 0 {
				shard.buckets[idx] = next
			} else {
				idem_entry_at(store, prev).next_hash = next
			}
			break
		}
		prev = cur
		cur = idem_entry_at(store, cur).next_hash
	}
	idem_release_bytes(store, entry.size)
	idem_free_entry_fields(store, entry)
	entry^ = Idem_Entry{next_free = shard.free_head}
	shard.free_head = handle
}

@(private)
idem_expired :: proc(store: ^Idem_Store, entry: ^Idem_Entry, now: time.Tick) -> bool {
	if entry.state != .Done {
		return false
	}
	if store.lifetime_seconds <= 0 {
		return true
	}
	if u64(store.lifetime_seconds) > u64(max(i64) / i64(time.Second)) {
		return false
	}
	return time.tick_diff(entry.done_at, now) >= time.Duration(store.lifetime_seconds) * time.Second
}

@(private)
idem_lock_all :: proc(store: ^Idem_Store) {
	for i in 0 ..< store.shard_count {
		sync.mutex_lock(&store.shards[i].mu)
	}
}

@(private)
idem_unlock_all :: proc(store: ^Idem_Store) {
	for i := store.shard_count - 1; i >= 0; i -= 1 {
		sync.mutex_unlock(&store.shards[i].mu)
	}
}

// idem_entry_alloc pops a free handle of the shard or grows the flat array under all shard locks.
@(private)
idem_entry_alloc :: proc(store: ^Idem_Store, shard_index: int) -> (u32, bool) {
	shard := &store.shards[shard_index]
	sync.mutex_lock(&shard.mu)
	if shard.free_head != 0 {
		handle := shard.free_head
		entry := idem_entry_at(store, handle)
		shard.free_head = entry.next_free
		entry^ = Idem_Entry{live = true}
		sync.mutex_unlock(&shard.mu)
		return handle, true
	}
	sync.mutex_unlock(&shard.mu)
	idem_lock_all(store)
	shard = &store.shards[shard_index]
	if shard.free_head != 0 {
		handle := shard.free_head
		entry := idem_entry_at(store, handle)
		shard.free_head = entry.next_free
		entry^ = Idem_Entry{live = true}
		idem_unlock_all(store)
		return handle, true
	}
	if _, err := append(&store.entries, Idem_Entry{live = true}); err != nil {
		idem_unlock_all(store)
		return 0, false
	}
	handle := u32(len(store.entries))
	idem_unlock_all(store)
	return handle, true
}


