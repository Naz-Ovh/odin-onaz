package dht

// IPv6 peer store: announced IPv6 peers per info-hash, mirroring
// store.odin (20-minute TTL, same bounds) for Address66 peers.

import "core:mem"
import "core:time"


Store_Entry6 :: struct {
	hash:    Node_Id,
	peers:   [STORE_MAX_PER_HASH]Address6,
	seen_at: [STORE_MAX_PER_HASH]time.Tick,
	len:     int,
}

// Peer_Store6 is owned by its allocator; destroy with peer_store6_destroy.
Peer_Store6 :: struct {
	entries:   [dynamic]Store_Entry6,
	count:     int,
	allocator: mem.Allocator,
	ready:     bool,
}

peer_store6_init :: proc(store: ^Peer_Store6, allocator := context.allocator) -> bool {
	if store == nil || store.ready {
		return false
	}
	store.entries = make([dynamic]Store_Entry6, 0, allocator)
	store.allocator = allocator
	store.ready = true
	return true
}

peer_store6_destroy :: proc(store: ^Peer_Store6) {
	if store == nil {
		return
	}
	if store.entries != nil {
		delete(store.entries)
	}
	store^ = Peer_Store6{}
}

store6_find :: proc(store: ^Peer_Store6, hash: Node_Id) -> int {
	for i in 0 ..< len(store.entries) {
		if store.entries[i].hash == hash {
			return i
		}
	}
	return -1
}

// peer_store6_expire drops peers older than the TTL and recounts.
peer_store6_expire :: proc(store: ^Peer_Store6, now: time.Tick) {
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

// peer_store6_insert records peer for hash (refreshing its timestamp).
peer_store6_insert :: proc(store: ^Peer_Store6, hash: Node_Id, peer: Address6, now: time.Tick) -> bool {
	if store == nil || !store.ready {
		return false
	}
	peer_store6_expire(store, now)
	index := store6_find(store, hash)
	if index < 0 {
		if len(store.entries) >= STORE_MAX_HASHES {
			return false
		}
		entry := Store_Entry6{hash = hash}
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

// peer_store6_peers fills out with up to STORE_PEERS_OUT stored peers.
peer_store6_peers :: proc(store: ^Peer_Store6, hash: Node_Id, now: time.Tick, out: []Address6) -> int {
	if store == nil || !store.ready {
		return 0
	}
	peer_store6_expire(store, now)
	index := store6_find(store, hash)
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

// peer_store6_count is the live peer count after the last expire/insert.
peer_store6_count :: proc(store: ^Peer_Store6) -> int {
	if store == nil {
		return 0
	}
	return store.count
}