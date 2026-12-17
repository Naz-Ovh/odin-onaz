package dht

// Iterative lookup state (the Rust lookup.rs): a distance-sorted,
// bounded candidate set fed by referrals, collected peer addresses,
// per-candidate tokens, and the announce phase once the search phase
// quiescent. The synchronous driver lives in node.odin.

import "core:mem"
import "core:time"

LOOKUP_MAX_CANDIDATES :: 128
LOOKUP_MAX_QUERIES :: 64
LOOKUP_ALPHA :: 3
LOOKUP_MAX_PEERS :: 2000
LOOKUP_ANNOUNCE_MAX :: 8

Candidate :: struct {
	contact:   Contact,
	queried:   bool,
	token:     []u8,
	announced: bool,
	secure:    bool,
}

Lookup :: struct {
	id:            u64,
	target:        Node_Id,
	find_only:     bool,
	announce_port: u16,
	candidates:    [dynamic]Candidate,
	sent:          int,
	in_flight:     int,
	announcing:    bool,
	acknowledged:  int,
	peers:         [dynamic]Address,
	started:       time.Tick,
	allocator:     mem.Allocator,
	ready:         bool,
}

lookup_init :: proc(state: ^Lookup, id: u64, target: Node_Id, find_only: bool, seeds: []Contact, own: Node_Id, allocator := context.allocator) -> bool {
	if state == nil || state.ready {
		return false
	}
	state^ = Lookup{id = id, target = target, find_only = find_only, started = time.tick_now(), allocator = allocator, ready = true}
	state.candidates = make([dynamic]Candidate, 0, allocator)
	state.peers = make([dynamic]Address, 0, allocator)
	for seed in seeds {
		lookup_add(state, seed, own)
	}
	return true
}

lookup_destroy :: proc(state: ^Lookup) {
	if state == nil {
		return
	}
	for i in 0 ..< len(state.candidates) {
		if len(state.candidates[i].token) > 0 {
			delete(state.candidates[i].token, state.allocator)
		}
	}
	if state.candidates != nil {
		delete(state.candidates)
	}
	if state.peers != nil {
		delete(state.peers)
	}
	state^ = Lookup{}
}

candidate_distance_less :: proc(a, b: Candidate, target: Node_Id) -> bool {
	// Secure (BEP 42 compliant or exempt) nodes rank ahead of
	// insecure ones; distance decides within a rank.
	if a.secure != b.secure {
		return a.secure
	}
	return contact_less_than(a.contact, b.contact, target)
}

sort_candidates :: proc(state: ^Lookup) {
	for i in 1 ..< len(state.candidates) {
		key := state.candidates[i]
		j := i
		for j > 0 && candidate_distance_less(key, state.candidates[j - 1], state.target) {
			state.candidates[j] = state.candidates[j - 1]
			j -= 1
		}
		state.candidates[j] = key
	}
}

// lookup_add inserts a referral, deduplicated by id or address. At the
// cap it replaces only a farther unqueried candidate.
lookup_add :: proc(state: ^Lookup, contact: Contact, own: Node_Id) {
	if state == nil || !state.ready || contact.id == own {
		return
	}
	for candidate in state.candidates {
		if candidate.contact.id == contact.id || candidate.contact.addr == contact.addr {
			return
		}
	}
	if len(state.candidates) >= LOOKUP_MAX_CANDIDATES {
		index := -1
		for i in len(state.candidates) - 1 ..= 0 {
			candidate := state.candidates[i]
			if !candidate.queried && contact_less_than(contact, candidate.contact, state.target) {
				index = i
				break
			}
		}
		if index < 0 {
			return
		}
		if len(state.candidates[index].token) > 0 {
			delete(state.candidates[index].token, state.allocator)
		}
		ordered_remove(&state.candidates, index)
	}
	candidate := Candidate{contact = contact, secure = contact_is_secure(contact)}
	if _, err := append(&state.candidates, candidate); err != nil {
		return
	}
	sort_candidates(state)
}

// lookup_add_peer records a peer address once (bounded).
lookup_add_peer :: proc(state: ^Lookup, addr: Address) {
	if len(state.peers) >= LOOKUP_MAX_PEERS {
		return
	}
	for peer in state.peers {
		if peer == addr {
			return
		}
	}
	_, err := append(&state.peers, addr)
	_ = err
}

// lookup_on_response folds a validated response into the search.
// announce=true counts an acknowledgement and nothing else.
lookup_on_response :: proc(state: ^Lookup, contact: Contact, response: Response_Data, announce: bool, own: Node_Id, allocator := context.allocator) {
	if state.in_flight > 0 {
		state.in_flight -= 1
	}
	if announce {
		state.acknowledged += 1
		return
	}
	for i in 0 ..< len(state.candidates) {
		if state.candidates[i].contact == contact {
			if len(state.candidates[i].token) > 0 {
				delete(state.candidates[i].token, state.allocator)
			}
			state.candidates[i].token = clone_bytes(response.token, allocator)
			break
		}
	}
	for node in response.nodes {
		if node.id != own {
			lookup_add(state, node, own)
		}
	}
	for peer in response.peers {
		lookup_add_peer(state, peer)
	}
}

lookup_all_queried :: proc(state: ^Lookup) -> bool {
	for candidate in state.candidates {
		if !candidate.queried {
			return false
		}
	}
	return true
}

lookup_all_announced :: proc(state: ^Lookup) -> bool {
	for candidate in state.candidates {
		if !candidate.announced {
			return false
		}
	}
	return true
}

// lookup_next_candidate is the next candidate to query (or announce to).
lookup_next_candidate :: proc(state: ^Lookup) -> int {
	for i in 0 ..< len(state.candidates) {
		candidate := state.candidates[i]
		if state.announcing {
			if !candidate.announced {
				return i
			}
		} else if !candidate.queried && state.sent < LOOKUP_MAX_QUERIES {
			return i
		}
	}
	return -1
}

// lookup_begin_announce keeps only token holders, closest first (8 max).
lookup_begin_announce :: proc(state: ^Lookup) {
	write := 0
	for read in 0 ..< len(state.candidates) {
		candidate := state.candidates[read]
		if len(candidate.token) > 0 {
			if write != read {
				state.candidates[write] = candidate
			}
			write += 1
		} else {
			// token-less candidates hold no allocation to free.
		}
	}
	// Token holders past the retained window (compacted slots
	// LOOKUP_ANNOUNCE_MAX..<write) lose their tokens to the resize.
	for i in LOOKUP_ANNOUNCE_MAX ..< write {
		if len(state.candidates[i].token) > 0 {
			delete(state.candidates[i].token, state.allocator)
		}
	}
	resize(&state.candidates, min(write, LOOKUP_ANNOUNCE_MAX))
	state.announcing = true
}