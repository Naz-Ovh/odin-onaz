package cache

import "core:hash/xxhash"
import "core:mem"
import "core:strings"
import "core:sync"
import "core:time"

// The response cache keeps one store per loop, each with its own part of max_bytes and no locks on
// the request path. Entries live in one flat array with a free list; handles and links are u32
// indices. A hash table finds entries and an LRU list picks the entries to evict.

// Internal: entries one sweep may free.
SWEEP_BUDGET :: 8

// Internal: one kept answer in a loop store, linked by hash and LRU lists.
Entry :: struct {
	live:      bool,
	next_free: u32,
	next_hash: u32,
	prev_lru:  u32,
	next_lru:  u32,
	hash:      u64,
	key:       []u8,
	path_off:  int,
	path_len:  int,
	saved:     Saved_Response,
	stored:    time.Tick,
	ttl:       int, // Seconds.
	size:      int, // Bytes counted against max_bytes.
}

// Internal: one loop's response cache store.
Store :: struct {
	allocator:  mem.Allocator,
	hash_seed:  u64,
	max_bytes:  int,
	bytes_used: int,
	buckets:    []u32,
	entries:    [dynamic]Entry,
	free_head:  u32,
	lru_head:   u32,
	lru_tail:   u32,
	sweep_pos:  int,
	key_buf:    [dynamic]u8,
	age_buf:    [24]u8,
	seen_epoch: u64,
}

// Internal: a built cache key and where its path sits inside it.
Key_Info :: struct {
	key:      []u8,
	path_off: int,
	path_len: int,
}

// Internal: the entry of a u32 handle (0 is none, handles start at 1).
entry_at :: #force_inline proc(store: ^Store, handle: u32) -> ^Entry {
	return &store.entries[int(handle) - 1]
}

// store_make builds a loop store sized by the prepared cache data.
store_make :: proc(data: rawptr, allocator: mem.Allocator) -> rawptr {
	d := (^Data)(data)
	store, serr := new(Store, allocator)
	if serr != nil {
		return nil
	}
	store.allocator = allocator
	store.hash_seed = random_seed_u64()
	store.max_bytes = d.max_bytes
	buckets, berr := make([]u32, d.bucket_count, allocator)
	if berr != nil {
		free(store, allocator)
		return nil
	}
	store.buckets = buckets
	store.key_buf, berr = make([dynamic]u8, 0, 128, allocator)
	if berr != nil {
		delete(store.buckets, allocator)
		free(store, allocator)
		return nil
	}
	store.seen_epoch = sync.atomic_load_explicit(&d.purge_epoch, .Acquire)
	return rawptr(store)
}

// store_destroy frees every entry and the store itself.
store_destroy :: proc(data, state: rawptr, allocator: mem.Allocator) {
	_ = data
	if state == nil {
		return
	}
	store := (^Store)(state)
	store_clear(store)
	delete(store.entries)
	delete(store.buckets, allocator)
	delete(store.key_buf)
	free(store, allocator)
}

// key_measure adds the framed length of one key field to total.
key_measure :: proc(total: ^int, text: string) -> bool {
	n := len(text)
	if n < 0 || u64(n) > u64(max(u32)) || total^ > max(int) - (4 + n) {
		return false
	}
	total^ += 4 + n
	return true
}

// key_write writes one length-framed field into buf at off.
key_write :: proc(buf: []u8, off: ^int, text: string) {
	n := len(text)
	v := u32(n)
	at := off^
	buf[at] = u8(v)
	buf[at + 1] = u8(v >> 8)
	buf[at + 2] = u8(v >> 16)
	buf[at + 3] = u8(v >> 24)
	at += 4
	if n > 0 {
		copy(buf[at:at + n], transmute([]u8)text)
		at += n
	}
	off^ = at
}

// core_headers reads the fixed request headers of a cache key in one header pass.
core_headers :: proc(r: ^Request) -> (host, accept, auth, cookie: string) {
	has_host, has_accept, has_auth, has_cookie := false, false, false, false
	for h in r.req_headers {
		if !has_host && eq_ci_ascii(h.name, "Host") {
			host, has_host = h.value, true
		} else if !has_accept && eq_ci_ascii(h.name, "Accept-Encoding") {
			accept, has_accept = h.value, true
		} else if !has_auth && eq_ci_ascii(h.name, "Authorization") {
			auth, has_auth = h.value, true
		} else if !has_cookie && eq_ci_ascii(h.name, "Cookie") {
			cookie, has_cookie = h.value, true
		}
	}
	return host, accept, auth, cookie
}

// key_build builds the lookup key in the loop scratch buffer. It holds the method, host,
// full path, query, the encoding and private headers, the custom key and the vary headers.
key_build :: proc(store: ^Store, d: ^Data, r: ^Request) -> (info: Key_Info, ok: bool) {
	host, accept, auth, cookie := core_headers(r)
	path := full_path(r)
	query := r.query
	custom := d.key(r) if d.key != nil else ""
	total := 0
	if !key_measure(&total, "GET") || !key_measure(&total, host) ||
	   !key_measure(&total, path) || !key_measure(&total, query) ||
	   !key_measure(&total, accept) || !key_measure(&total, auth) ||
	   !key_measure(&total, cookie) || !key_measure(&total, custom) {
		return {}, false
	}
	for name in d.vary {
		if !key_measure(&total, req_header(r, name)) {
			return {}, false
		}
	}
	if rerr := resize(&store.key_buf, total); rerr != nil {
		return {}, false
	}
	buf := store.key_buf[:]
	off := 0
	key_write(buf, &off, "GET")
	key_write(buf, &off, host)
	info.path_off = off + 4
	info.path_len = len(path)
	key_write(buf, &off, path)
	key_write(buf, &off, query)
	key_write(buf, &off, accept)
	key_write(buf, &off, auth)
	key_write(buf, &off, cookie)
	key_write(buf, &off, custom)
	for name in d.vary {
		key_write(buf, &off, req_header(r, name))
	}
	info.key = buf
	return info, true
}

// Internal: the hash bucket of hash in store (0 when there are no buckets).
bucket_index :: proc(store: ^Store, hash: u64) -> int {
	if len(store.buckets) == 0 {
		return 0
	}
	return int(hash & u64(len(store.buckets) - 1))
}

// Internal: tells whether entry is past its ttl at now. A non-positive ttl is expired.
entry_expired :: proc(entry: ^Entry, now: time.Tick) -> bool {
	if entry.ttl <= 0 {
		return true
	}
	if u64(entry.ttl) > u64(max(i64) / i64(time.Second)) {
		return false
	}
	return time.tick_diff(entry.stored, now) >= time.Duration(entry.ttl) * time.Second
}

// lru_remove takes a handle off the LRU list.
lru_remove :: proc(store: ^Store, handle: u32) {
	entry := entry_at(store, handle)
	if entry.prev_lru != 0 {
		entry_at(store, entry.prev_lru).next_lru = entry.next_lru
	} else if store.lru_head == handle {
		store.lru_head = entry.next_lru
	}
	if entry.next_lru != 0 {
		entry_at(store, entry.next_lru).prev_lru = entry.prev_lru
	} else if store.lru_tail == handle {
		store.lru_tail = entry.prev_lru
	}
	entry.prev_lru, entry.next_lru = 0, 0
}

// lru_push_front puts a handle at the most recently used end of the LRU list.
lru_push_front :: proc(store: ^Store, handle: u32) {
	entry := entry_at(store, handle)
	entry.prev_lru = 0
	entry.next_lru = store.lru_head
	if store.lru_head != 0 {
		entry_at(store, store.lru_head).prev_lru = handle
	} else {
		store.lru_tail = handle
	}
	store.lru_head = handle
}

// lru_move_front marks a handle as most recently used.
lru_move_front :: proc(store: ^Store, handle: u32) {
	if store.lru_head == handle {
		return
	}
	lru_remove(store, handle)
	lru_push_front(store, handle)
}

// hash_remove takes a handle out of its bucket chain.
hash_remove :: proc(store: ^Store, handle: u32) {
	if len(store.buckets) == 0 {
		return
	}
	entry := entry_at(store, handle)
	idx := bucket_index(store, entry.hash)
	prev, cur := u32(0), store.buckets[idx]
	for cur != 0 {
		if cur == handle {
			next := entry_at(store, cur).next_hash
			if prev == 0 {
				store.buckets[idx] = next
			} else {
				entry_at(store, prev).next_hash = next
			}
			entry.next_hash = 0
			return
		}
		prev = cur
		cur = entry_at(store, cur).next_hash
	}
}

// entry_alloc takes a free handle or appends one to the flat array.
entry_alloc :: proc(store: ^Store) -> (u32, bool) {
	if store.free_head != 0 {
		handle := store.free_head
		entry := entry_at(store, handle)
		store.free_head = entry.next_free
		entry^ = Entry{live = true}
		return handle, true
	}
	if _, err := append(&store.entries, Entry{live = true}); err != nil {
		return 0, false
	}
	return u32(len(store.entries)), true
}

// entry_release frees the owned slices of a handle and puts it on the free list.
entry_release :: proc(store: ^Store, handle: u32) {
	entry := entry_at(store, handle)
	if len(entry.key) > 0 {
		delete(entry.key, store.allocator)
	}
	saved_response_free(&entry.saved, store.allocator)
	entry^ = Entry{next_free = store.free_head}
	store.free_head = handle
}

// store_remove unlinks and frees one entry.
store_remove :: proc(store: ^Store, handle: u32) {
	if handle == 0 || handle > u32(len(store.entries)) {
		return
	}
	entry := entry_at(store, handle)
	if !entry.live {
		return
	}
	hash_remove(store, handle)
	lru_remove(store, handle)
	store.bytes_used -= entry.size
	if store.bytes_used < 0 {
		store.bytes_used = 0
	}
	entry_release(store, handle)
}

// store_clear removes every entry of the store.
store_clear :: proc(store: ^Store) {
	for store.lru_head != 0 {
		store_remove(store, store.lru_head)
	}
	for i in 0 ..< len(store.buckets) {
		store.buckets[i] = 0
	}
	store.bytes_used = 0
}

// store_purge_prefix removes the entries whose full path starts with prefix.
store_purge_prefix :: proc(store: ^Store, prefix: string) {
	handle := store.lru_head
	for handle != 0 {
		entry := entry_at(store, handle)
		next := entry.next_lru
		if entry.path_off >= 0 && entry.path_len >= 0 &&
		   entry.path_off + entry.path_len <= len(entry.key) &&
		   strings.has_prefix(string(entry.key[entry.path_off:entry.path_off + entry.path_len]), prefix) {
			store_remove(store, handle)
		}
		handle = next
	}
}

// find_handle returns the live entry of a hash and key, or 0.
find_handle :: proc(store: ^Store, hash: u64, key: []u8) -> u32 {
	idx := bucket_index(store, hash)
	cur := store.buckets[idx]
	target := string(key)
	for cur != 0 {
		entry := entry_at(store, cur)
		if entry.live && entry.hash == hash && string(entry.key) == target {
			return cur
		}
		cur = entry.next_hash
	}
	return 0
}

// store_lookup finds a live entry for the key and marks it recently used. An expired entry
// is removed and reported as a miss.
store_lookup :: proc(store: ^Store, info: Key_Info, now: time.Tick) -> (u32, bool) {
	hash := xxhash.XXH64(info.key, store.hash_seed)
	handle := find_handle(store, hash, info.key)
	if handle == 0 {
		return 0, false
	}
	entry := entry_at(store, handle)
	if entry_expired(entry, now) {
		store_remove(store, handle)
		return 0, false
	}
	lru_move_front(store, handle)
	return handle, true
}

// store_insert copies the key and takes ownership of saved on success. A key that is already
// stored replaces the old entry. It evicts the least recently used entries until the new entry
// fits in max_bytes.
store_insert :: proc(
	store: ^Store,
	d: ^Data,
	info: Key_Info,
	saved: Saved_Response,
	ttl: int,
) -> bool {
	size := size_of(Entry) + len(info.key) + saved_response_bytes(saved)
	if size <= 0 || size > d.max_entry_bytes || size > store.max_bytes {
		return false
	}
	hash := xxhash.XXH64(info.key, store.hash_seed)
	key_copy, kerr := make([]u8, len(info.key), store.allocator)
	if kerr != nil {
		return false
	}
	copy(key_copy, info.key)
	handle, hok := entry_alloc(store)
	if !hok {
		delete(key_copy, store.allocator)
		return false
	}
	entry := entry_at(store, handle)
	entry.key = key_copy
	if old := find_handle(store, hash, info.key); old != 0 {
		store_remove(store, old)
		entry = entry_at(store, handle)
	}
	for store.bytes_used + size > store.max_bytes && store.lru_tail != 0 {
		store_remove(store, store.lru_tail)
		entry = entry_at(store, handle)
	}
	if store.bytes_used + size > store.max_bytes {
		entry_release(store, handle)
		return false
	}
	entry.hash = hash
	entry.path_off = info.path_off
	entry.path_len = info.path_len
	entry.saved = saved
	entry.stored = time.tick_now()
	entry.ttl = ttl
	entry.size = size
	idx := bucket_index(store, hash)
	entry.next_hash = store.buckets[idx]
	store.buckets[idx] = handle
	lru_push_front(store, handle)
	store.bytes_used += size
	return true
}

// store_sweep checks a bounded number of entries and removes the expired ones.
store_sweep :: proc(store: ^Store) {
	if len(store.entries) == 0 {
		return
	}
	now := time.tick_now()
	for _ in 0 ..< SWEEP_BUDGET {
		if store.sweep_pos >= len(store.entries) {
			store.sweep_pos = 0
		}
		idx := store.sweep_pos
		store.sweep_pos += 1
		entry := &store.entries[idx]
		if entry.live && entry_expired(entry, now) {
			store_remove(store, u32(idx + 1))
		}
	}
}

// apply_purges applies pending purge requests on the loop thread before a lookup.
apply_purges :: proc(d: ^Data, store: ^Store) {
	epoch := sync.atomic_load_explicit(&d.purge_epoch, .Acquire)
	if epoch == store.seen_epoch {
		return
	}
	sync.mutex_lock(&d.purge_mu)
	for i in 0 ..< d.purge_log_len {
		entry := &d.purge_log[i]
		if entry.seq <= store.seen_epoch {
			continue
		}
		if entry.all {
			store_clear(store)
		} else {
			store_purge_prefix(store, string(entry.prefix[:entry.prefix_len]))
		}
	}
	store.seen_epoch = d.purge_seq
	sync.mutex_unlock(&d.purge_mu)
}

// purge_one records a purge request that every loop applies on its next cache request.
purge_one :: proc(data: rawptr, prefix: string) {
	d := (^Data)(data)
	if d == nil {
		return
	}
	sync.mutex_lock(&d.purge_mu)
	d.purge_seq += 1
	seq := d.purge_seq
	if d.purge_log_len >= len(d.purge_log) {
		d.purge_log[0] = Purge_Entry{seq = seq, all = true}
		d.purge_log_len = 1
	} else {
		entry := &d.purge_log[d.purge_log_len]
		entry^ = Purge_Entry{seq = seq}
		if len(prefix) > PURGE_PREFIX_MAX {
			entry.all = true
		} else {
			entry.prefix_len = len(prefix)
			if len(prefix) > 0 {
				copy(entry.prefix[:], transmute([]u8)prefix)
			}
		}
		d.purge_log_len += 1
	}
	sync.atomic_store_explicit(&d.purge_epoch, seq, .Release)
	sync.mutex_unlock(&d.purge_mu)
}
