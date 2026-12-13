package dht

// BEP 44 item store: received get/put values held locally, bounded
// by count and by a 2-hour TTL (BEP 44 expiration), with LRU
// eviction. Mutable update rules live here: a put must carry a
// higher seq than what is stored (equal seq with the same value
// refreshes the TTL), and a cas must match the stored seq.

import "core:mem"
import "core:time"

ITEM_STORE_MAX :: 256
ITEM_TTL :: 2 * time.Hour

// Item_Put_Result distinguishes why a put was accepted or refused;
// the server maps these to BEP 44 error codes (205/206/207/301/302).
Item_Put_Result :: enum {
	Stored,
	Too_Big,
	Bad_Salt,
	Bad_Signature,
	Cas_Mismatch,
	Seq_Stale,
	Invalid,
}

Item_Entry :: struct {
	item:      Stored_Item,
	stored_at: time.Tick,
	used_at:   u64,
}

// Item_Store is owned by its allocator; destroy with item_store_destroy.
Item_Store :: struct {
	entries:   [dynamic]Item_Entry,
	allocator: mem.Allocator,
	clock:     u64,
	ready:     bool,
}

item_store_init :: proc(store: ^Item_Store, allocator := context.allocator) -> bool {
	if store == nil || store.ready {
		return false
	}
	store.entries = make([dynamic]Item_Entry, 0, allocator)
	store.allocator = allocator
	store.ready = true
	return true
}

item_store_destroy :: proc(store: ^Item_Store) {
	if store == nil {
		return
	}
	for i in 0 ..< len(store.entries) {
		item_destroy(&store.entries[i].item, store.allocator)
	}
	if store.entries != nil {
		delete(store.entries)
	}
	store^ = Item_Store{}
}

item_store_find :: proc(store: ^Item_Store, target: Node_Id) -> int {
	for i in 0 ..< len(store.entries) {
		if store.entries[i].item.target == target {
			return i
		}
	}
	return -1
}

// item_store_expire drops entries older than the TTL and recounts.
item_store_expire :: proc(store: ^Item_Store, now: time.Tick) {
	if store == nil || !store.ready {
		return
	}
	write := 0
	for read in 0 ..< len(store.entries) {
		age := time.tick_diff(store.entries[read].stored_at, now)
		if age >= 0 && age < ITEM_TTL {
			if write != read {
				store.entries[write] = store.entries[read]
			}
			write += 1
		} else {
			item_destroy(&store.entries[read].item, store.allocator)
		}
	}
	resize(&store.entries, write)
}

item_store_touch :: proc(store: ^Item_Store, index: int) {
	store.clock += 1
	store.entries[index].used_at = store.clock
}

// item_store_evict_lru frees the least recently used entry.
item_store_evict_lru :: proc(store: ^Item_Store) {
	oldest := -1
	oldest_used: u64 = max(u64)
	for i in 0 ..< len(store.entries) {
		if store.entries[i].used_at < oldest_used {
			oldest_used = store.entries[i].used_at
			oldest = i
		}
	}
	if oldest >= 0 {
		item_destroy(&store.entries[oldest].item, store.allocator)
		ordered_remove(&store.entries, oldest)
	}
}

// item_store_put validates and stores item (copied), applying the
// BEP 44 seq/cas rules against any existing entry for its target.
// The caller supplies the expected target so mutable salt hashing is
// checked against what was signed, never trusted from the wire.
item_store_put :: proc(store: ^Item_Store, item: Stored_Item, target: Node_Id, has_cas: bool, cas: i64, now: time.Tick) -> Item_Put_Result {
	if store == nil || !store.ready {
		return .Invalid
	}
	if len(item.value) == 0 || len(item.value) > ITEM_VALUE_MAX {
		return .Too_Big
	}
	if item.mutable {
		if len(item.salt) > ITEM_SALT_MAX {
			return .Bad_Salt
		}
		if item.seq < 0 {
			return .Invalid
		}
		if !item_verify(item, target, item.salt) {
			return .Bad_Signature
		}
	} else {
		got, ok := item_target_immutable(item.value)
		if !ok || got != target {
			return .Invalid
		}
	}
	item_store_expire(store, now)
	index := item_store_find(store, target)
	if index >= 0 {
		existing := store.entries[index].item
		if item.mutable && existing.mutable {
			if has_cas && cas != existing.seq {
				return .Cas_Mismatch
			}
			if item.seq < existing.seq {
				return .Seq_Stale
			}
			if item.seq == existing.seq {
				if slice_bytes_equal(existing.value, item.value) {
					store.entries[index].stored_at = now
					item_store_touch(store, index)
					return .Stored
				}
				return .Seq_Stale
			}
		} else if has_cas {
			return .Cas_Mismatch
		}
		item_destroy(&store.entries[index].item, store.allocator)
		store.entries[index] = Item_Entry{item = item_clone(item, store.allocator), stored_at = now}
		item_store_touch(store, index)
		return .Stored
	}
	if has_cas && item.mutable {
		// No current value: the cas field is ignored (BEP 44).
	}
	for len(store.entries) >= ITEM_STORE_MAX {
		item_store_evict_lru(store)
	}
	entry := Item_Entry{item = item_clone(item, store.allocator), stored_at = now}
	if _, err := append(&store.entries, entry); err != nil {
		item_destroy(&entry.item, store.allocator)
		return .Invalid
	}
	item_store_touch(store, len(store.entries) - 1)
	return .Stored
}

slice_bytes_equal :: proc(a, b: []u8) -> bool {
	if len(a) != len(b) {
		return false
	}
	for i in 0 ..< len(a) {
		if a[i] != b[i] {
			return false
		}
	}
	return true
}

// item_store_get copies the item for target into out (owned; free
// with item_destroy). Marks the entry recently used.
item_store_get :: proc(store: ^Item_Store, target: Node_Id, now: time.Tick, out: ^Stored_Item) -> bool {
	if store == nil || !store.ready || out == nil {
		return false
	}
	item_store_expire(store, now)
	index := item_store_find(store, target)
	if index < 0 {
		return false
	}
	item_store_touch(store, index)
	out^ = item_clone(store.entries[index].item, store.allocator)
	return true
}

// item_store_seq returns the stored mutable seq for target, if any.
item_store_seq :: proc(store: ^Item_Store, target: Node_Id, now: time.Tick) -> (seq: i64, has_seq: bool) {
	if store == nil || !store.ready {
		return 0, false
	}
	item_store_expire(store, now)
	index := item_store_find(store, target)
	if index < 0 || !store.entries[index].item.mutable {
		return 0, false
	}
	return store.entries[index].item.seq, true
}

// item_store_count is the live entry count after the last expire.
item_store_count :: proc(store: ^Item_Store) -> int {
	if store == nil {
		return 0
	}
	return len(store.entries)
}
