package idempotency

import "core:hash/xxhash"
import "core:mem"
import "core:sync"
import "core:time"
import "onaz:net/loop"
import rstore "onaz:ono/middleware/redis_store"

// The memory store of the idempotency middleware. It is shared by all loops and split into shards
// with short locks. Entries live in one flat array with a free list and u32 handles (bucket chain,
// done list). The operations below are the clean place a Redis store would replace: acquire,
// complete, drop, sweep and destroy. The rest of the middleware only calls them.

// Internal: shards of the shared memory store, each with its own lock.
SHARDS :: 16

// Internal: hash buckets per shard.
BUCKETS :: 256

// Internal: entries one sweep may free.
SWEEP_BUDGET :: 8

// Internal: whether a store entry still runs or is complete.
State :: enum u8 {
	In_Progress,
	Done,
}

// Internal: one in-flight or completed keyed request in the memory store.
Entry :: struct {
	live:        bool,
	state:       State,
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

// Internal: one locked part of the memory store, with its buckets and done list.
Shard :: struct {
	mu:        sync.Mutex,
	buckets:   []u32,
	free_head: u32,
	done_head: u32, // Oldest completed entry.
	done_tail: u32, // Newest completed entry.
}

// Internal: the shared memory store of the idempotency middleware.
Store :: struct {
	allocator:        mem.Allocator,
	hash_seed:        u64,
	lifetime_seconds: int,
	max_bytes:        int,
	shard_count:      int,
	bytes_used:       u64, // Atomic: reserved bytes of all entries.
	sweep_turn:       u64, // Atomic: spreads sweep work between loops.
	entries:          [dynamic]Entry,
	shards:           [SHARDS]Shard,
}

// Loop is the per-loop state of the idempotency middleware: a small replay buffer and the
// shared store it sweeps. With a Redis store it also holds the client of this loop.
Loop :: struct {
	data:      ^Data,
	bytes:     [256]u8,
	headers:   [8]Static_Header,
	client:    ^rstore.Client,
	allocator: mem.Allocator,
}

// Internal: the outcome of acquiring a key in the store.
Acquire_Kind :: enum u8 {
	New,
	Replay,
	In_Progress,
	Conflict,
	Full,
	Error,
}

// Internal: the result of acquire: its kind, shard, entry handle and replayed answer.
Acquire :: struct {
	kind:  Acquire_Kind,
	shard: int,
	entry: u32,
	saved: Saved_Response,
}

// Internal: the entry of a u32 handle (0 is none, handles start at 1).
entry_at :: #force_inline proc(store: ^Store, handle: u32) -> ^Entry {
	return &store.entries[int(handle) - 1]
}

// loop_make makes the replay buffer and sweep state of one loop.
loop_make :: proc(data: rawptr, allocator: mem.Allocator) -> rawptr {
	state, err := new(Loop, allocator)
	if err != nil {
		return nil
	}
	state.data = (^Data)(data)
	state.allocator = allocator
	return rawptr(state)
}

// loop_start creates the Redis client of one loop at startup, when a Redis store is set.
@(private)
loop_start :: proc(data: rawptr, state: rawptr, lp: ^loop.Loop) -> loop.Error {
	d := (^Data)(data)
	st := (^Loop)(state)
	if d == nil || d.redis == nil {
		return .None
	}
	client, ok := rstore.client_create(d.redis, lp, st.allocator)
	if !ok {
		return .Allocation
	}
	st.client = client
	return .None
}

// loop_sweep frees a bounded step of expired idempotency entries.
loop_sweep :: proc(data, state: rawptr) {
	_ = data
	if state == nil {
		return
	}
	st := (^Loop)(state)
	if st.data != nil && st.data.redis == nil {
		store_sweep(&st.data.store)
	}
}

// loop_destroy ends the Redis client of one loop and frees the replay buffer of one loop.
loop_destroy :: proc(data, state: rawptr, allocator: mem.Allocator) {
	_ = data
	st := (^Loop)(state)
	if st == nil {
		return
	}
	if st.client != nil {
		rstore.client_destroy(st.client)
		st.client = nil
	}
	free(st, allocator)
}

// Internal: mixes two hashes into one.
mix :: proc(a, b: u64) -> u64 {
	return (a ~ b) * 0x9e3779b97f4a7c15
}

// key_hash hashes the scope and the idempotency key with the secret seed of the store.
key_hash :: proc(store: ^Store, scope, key: string) -> u64 {
	if len(scope) == 0 {
		return xxhash.XXH64(transmute([]u8)key, store.hash_seed)
	}
	h1 := xxhash.XXH64(transmute([]u8)scope, store.hash_seed)
	h2 := xxhash.XXH64(transmute([]u8)key, store.hash_seed)
	return mix(h1, h2)
}

// fp_put feeds one length-framed field into a fast seeded hash.
fp_put :: #force_inline proc(seed: u64, text: string) -> u64 {
	x := seed ~ u64(len(text)) * 0x9e3779b97f4a7c15
	for i in 0 ..< len(text) {
		x = (x ~ u64(text[i])) * 0x100000001b3
	}
	return x
}

// Internal: the first Authorization and Cookie header values of r, or "" each.
private_headers :: proc(r: ^Request) -> (auth, cookie: string) {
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

// read_headers reads the key, Authorization and Cookie in one pass over the headers.
read_headers :: proc(r: ^Request, key_header: string) -> (key, auth, cookie: string) {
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

// fingerprint_parts hashes the request fields that must match for the same key. Without a
// scope, Authorization and Cookie belong to the fingerprint, so another user never gets it.
fingerprint_parts :: proc(r: ^Request, seed: u64, auth, cookie: string, include_private: bool) -> u64 {
	h := seed
	path := full_path(r)
	h = fp_put(h, r.method)
	h = fp_put(h, path)
	h = fp_put(h, r.query)
	if include_private {
		h = fp_put(h, auth)
		h = fp_put(h, cookie)
	}
	if len(r.body) >= 64 {
		h = mix(h, xxhash.XXH64(r.body, seed))
		h = mix(h, u64(len(r.body)))
	} else {
		h = fp_put(h, string(r.body))
	}
	return mix(h, seed)
}

// Internal: the fingerprint of r, with private headers when include_private holds.
fingerprint :: proc(r: ^Request, seed: u64, include_private: bool) -> u64 {
	auth, cookie := "", ""
	if include_private {
		auth, cookie = private_headers(r)
	}
	return fingerprint_parts(r, seed, auth, cookie, include_private)
}

// store_prepare sets up the shared store and its bucket tables in the prepare arena.
store_prepare :: proc(store: ^Store, lifetime_seconds, max_bytes: int, env: ^Prepare_Env) -> string {
	allocator := env.app_allocator
	if allocator.procedure == nil {
		allocator = env.allocator
	}
	store.allocator = allocator
	store.hash_seed = random_seed_u64()
	store.lifetime_seconds = lifetime_seconds
	store.max_bytes = max_bytes
	entries, eerr := make([dynamic]Entry, 0, 0, allocator)
	if eerr != nil {
		return "out of memory"
	}
	store.entries = entries
	count := 1
	if max_bytes >= 64 * 1024 {
		count = max_bytes / (64 * 1024)
		if count > SHARDS {
			count = SHARDS
		}
	}
	store.shard_count = count
	for i in 0 ..< count {
		buckets, err := make([]u32, BUCKETS, env.allocator)
		if err != nil {
			return "out of memory"
		}
		store.shards[i].buckets = buckets
	}
	return ""
}

// Internal: frees the owned texts and saved answer of entry. The caller holds its shard lock.
free_entry_fields :: proc(store: ^Store, entry: ^Entry) {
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

// store_destroy frees every entry that is still in the store.
store_destroy :: proc(store: ^Store) {
	if store == nil {
		return
	}
	for i in 0 ..< len(store.entries) {
		entry := &store.entries[i]
		if entry.live {
			free_entry_fields(store, entry)
			entry.live = false
		}
	}
	if len(store.entries) > 0 {
		delete(store.entries)
	}
	store.entries = nil
	sync.atomic_store_explicit(&store.bytes_used, 0, .Relaxed)
}

// Internal: reserves bytes against the store limit without evicting. False when they do not fit.
try_reserve :: proc(store: ^Store, bytes: int) -> bool {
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

// Internal: gives reserved bytes back to the store limit.
release_bytes :: proc(store: ^Store, bytes: int) {
	if bytes <= 0 {
		return
	}
	_ = sync.atomic_sub_explicit(&store.bytes_used, u64(bytes), .Acq_Rel)
}

// reserve reserves bytes, evicting the oldest completed entries when needed.
reserve :: proc(store: ^Store, bytes: int) -> bool {
	if bytes <= 0 || bytes > store.max_bytes {
		return false
	}
	for _ in 0 ..< 4096 {
		if try_reserve(store, bytes) {
			return true
		}
		if !evict_one(store) {
			return false
		}
	}
	return false
}

// evict_one removes the oldest completed entry across all shards. It never touches an entry
// that is still in progress.
evict_one :: proc(store: ^Store) -> bool {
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
				entry := entry_at(store, handle)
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
			remove_locked(store, shard, best_handle)
			sync.mutex_unlock(&shard.mu)
			return true
		}
		sync.mutex_unlock(&shard.mu)
	}
	return false
}

// Internal: the bucket of hash in shard.
bucket_index :: proc(shard: ^Shard, hash: u64) -> int {
	return int((hash >> 32) & u64(len(shard.buckets) - 1))
}

// Internal: the live handle for scope and key in shard, or 0. The caller holds the shard lock.
find_locked :: proc(store: ^Store, shard: ^Shard, hash: u64, scope, key: string) -> u32 {
	idx := bucket_index(shard, hash)
	cur := shard.buckets[idx]
	for cur != 0 {
		entry := entry_at(store, cur)
		if entry.live && entry.hash == hash && string(entry.scope) == scope && string(entry.key) == key {
			return cur
		}
		cur = entry.next_hash
	}
	return 0
}

// Internal: unlinks handle from the done list of shard. The caller holds the shard lock.
done_remove :: proc(store: ^Store, shard: ^Shard, handle: u32) {
	entry := entry_at(store, handle)
	if entry.prev_done != 0 {
		entry_at(store, entry.prev_done).next_done = entry.next_done
	} else if shard.done_head == handle {
		shard.done_head = entry.next_done
	}
	if entry.next_done != 0 {
		entry_at(store, entry.next_done).prev_done = entry.prev_done
	} else if shard.done_tail == handle {
		shard.done_tail = entry.prev_done
	}
	entry.prev_done, entry.next_done = 0, 0
}

// Internal: links handle at the tail (newest) of the done list. The caller holds the shard lock.
done_push_tail :: proc(store: ^Store, shard: ^Shard, handle: u32) {
	entry := entry_at(store, handle)
	entry.prev_done = shard.done_tail
	entry.next_done = 0
	if shard.done_tail != 0 {
		entry_at(store, shard.done_tail).next_done = handle
	} else {
		shard.done_head = handle
	}
	shard.done_tail = handle
}

// Internal: removes handle from its shard and frees its fields. The caller holds the shard lock.
remove_locked :: proc(store: ^Store, shard: ^Shard, handle: u32) {
	entry := entry_at(store, handle)
	if !entry.live {
		return
	}
	if entry.state == .Done {
		done_remove(store, shard, handle)
	}
	idx := bucket_index(shard, entry.hash)
	prev, cur := u32(0), shard.buckets[idx]
	for cur != 0 {
		if cur == handle {
			next := entry_at(store, cur).next_hash
			if prev == 0 {
				shard.buckets[idx] = next
			} else {
				entry_at(store, prev).next_hash = next
			}
			break
		}
		prev = cur
		cur = entry_at(store, cur).next_hash
	}
	release_bytes(store, entry.size)
	free_entry_fields(store, entry)
	entry^ = Entry{next_free = shard.free_head}
	shard.free_head = handle
}

// Internal: tells whether a completed entry is past the store lifetime at now.
expired :: proc(store: ^Store, entry: ^Entry, now: time.Tick) -> bool {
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

// Internal: locks every shard of the store, in order.
lock_all :: proc(store: ^Store) {
	for i in 0 ..< store.shard_count {
		sync.mutex_lock(&store.shards[i].mu)
	}
}

// Internal: unlocks every shard of the store, in reverse order.
unlock_all :: proc(store: ^Store) {
	for i := store.shard_count - 1; i >= 0; i -= 1 {
		sync.mutex_unlock(&store.shards[i].mu)
	}
}

// entry_alloc pops a free handle of the shard or grows the flat array under all shard locks.
entry_alloc :: proc(store: ^Store, shard_index: int) -> (u32, bool) {
	shard := &store.shards[shard_index]
	sync.mutex_lock(&shard.mu)
	if shard.free_head != 0 {
		handle := shard.free_head
		entry := entry_at(store, handle)
		shard.free_head = entry.next_free
		entry^ = Entry{live = true}
		sync.mutex_unlock(&shard.mu)
		return handle, true
	}
	sync.mutex_unlock(&shard.mu)
	lock_all(store)
	shard = &store.shards[shard_index]
	if shard.free_head != 0 {
		handle := shard.free_head
		entry := entry_at(store, handle)
		shard.free_head = entry.next_free
		entry^ = Entry{live = true}
		unlock_all(store)
		return handle, true
	}
	if _, err := append(&store.entries, Entry{live = true}); err != nil {
		unlock_all(store)
		return 0, false
	}
	handle := u32(len(store.entries))
	unlock_all(store)
	return handle, true
}


