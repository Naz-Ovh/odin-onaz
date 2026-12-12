package dht

// Peer store: announced peers per info-hash, with a 20-minute TTL and
// the Rust store's bounds (1000 hashes, 64 peers per hash, 8192 total).
// Fixed per-hash arrays keep inserts allocation-free within bounds.

import "core:mem"
import "core:time"

STORE_TTL :: 20 * time.Minute
STORE_MAX_HASHES :: 1000
STORE_MAX_PER_HASH :: 64
STORE_MAX_TOTAL :: 8192
STORE_PEERS_OUT :: 50

Store_Entry :: struct {
	hash:    Node_Id,
	peers:   [STORE_MAX_PER_HASH]Address,
	seen_at: [STORE_MAX_PER_HASH]time.Tick,
	len:     int,
}

// Peer_Store is owned by its allocator; destroy with peer_store_destroy.
Peer_Store :: struct {
	entries:   [dynamic]Store_Entry,
	count:     int,
	allocator: mem.Allocator,
	ready:     bool,
}

peer_store_init :: proc(store: ^Peer_Store, allocator := context.allocator) -> bool {
	if store == nil || store.ready {
		return false
	}
	store.entries = make([dynamic]Store_Entry, 0, allocator)
	store.allocator = allocator
	store.ready = true
	return true
}

peer_store_destroy :: proc(store: ^Peer_Store) {
	if store == nil {
		return
	}
	if store.entries != nil {
		delete(store.entries)
	}
	store^ = Peer_Store{}
}

store_find :: proc(store: ^Peer_Store, hash: Node_Id) -> int {
	for i in 0 ..< len(store.entries) {
		if store.entries[i].hash == hash {
			return i
		}
	}
	return -1
}

// peer_store_expire drops peers older than the TTL and recounts.
peer_store_expire :: proc(store: ^Peer_Store, now: time.Tick) {
	if store == nil || !store.ready {
		return
	}
	count := 0
	write := 0
	for read in 0 ..< len(store.entries) {
		entry := &store.entries[read]
		kept := 0
		for i in 0 ..< entry.len {
			age := time.tick_diff(entry.seen_at[i], now)
			if age >= 0 && age < STORE_TTL {
				entry.peers[kept] = entry.peers[i]
				entry.seen_at[kept] = entry.seen_at[i]
				kept += 1
			}
		}
		entry.len = kept
		if kept > 0 {
			if write != read {
				store.entries[write] = store.entries[read]
			}
			write += 1
			count += kept
		}
	}
	resize(&store.entries, write)
	store.count = count
}

// peer_store_insert records peer for hash (refreshing its timestamp).
peer_store_insert :: proc(store: ^Peer_Store, hash: Node_Id, peer: Address, now: time.Tick) -> bool {
	if store == nil || !store.ready {
		return false
	}
	peer_store_expire(store, now)
	index := store_find(store, hash)
	if index < 0 {
		if len(store.entries) >= STORE_MAX_HASHES {
			return false
		}
		entry := Store_Entry{hash = hash}
		entry.peers[0] = peer
		entry.seen_at[0] = now
		entry.len = 1
		if _, err := append(&store.entries, entry); err != nil {
			return false
		}
		store.count += 1
		return true
	}
	entry := &store.entries[index]
	for i in 0 ..< entry.len {
		if entry.peers[i] == peer {
			entry.seen_at[i] = now
			return true
		}
	}
	if entry.len >= STORE_MAX_PER_HASH || store.count >= STORE_MAX_TOTAL {
		return false
	}
	entry.peers[entry.len] = peer
	entry.seen_at[entry.len] = now
	entry.len += 1
	store.count += 1
	return true
}

// peer_store_peers fills out with up to STORE_PEERS_OUT stored peers.
peer_store_peers :: proc(store: ^Peer_Store, hash: Node_Id, now: time.Tick, out: []Address) -> int {
	if store == nil || !store.ready {
		return 0
	}
	peer_store_expire(store, now)
	index := store_find(store, hash)
	if index < 0 {
		return 0
	}
	entry := &store.entries[index]
	count := min(min(entry.len, len(out)), STORE_PEERS_OUT)
	for i in 0 ..< count {
		out[i] = entry.peers[i]
	}
	return count
}

// peer_store_count is the live peer count after the last expire/insert.
peer_store_count :: proc(store: ^Peer_Store) -> int {
	if store == nil {
		return 0
	}
	return store.count
}