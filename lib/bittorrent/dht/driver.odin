package dht

// Synchronous RPC plumbing and the iterative lookup driver: pending
// RPC registry keyed by (tx, address), response/error acceptance, and
// the alpha-3 search with a 64-query budget and token announce phase.

import "core:slice"
import "core:time"

pending_find :: proc(node: ^Node, tx: []u8, addr: Address) -> int {
	for i in 0 ..< node.pending_len {
		if slice.equal(node.pending[i].tx[:], tx) && node.pending[i].addr == addr {
			return i
		}
	}
	return -1
}

pending_remove_at :: proc(node: ^Node, index: int) {
	last := node.pending_len - 1
	node.pending[index] = node.pending[last]
	node.pending[last] = Pending{}
	node.pending_len = last
}

lookup_decrement_in_flight :: proc(node: ^Node, pending: Pending) {
	if pending.has_lookup && node.active_lookup != nil && node.active_lookup.id == pending.lookup_id {
		if node.active_lookup.in_flight > 0 {
			node.active_lookup.in_flight -= 1
		}
	}
}

store_last_response :: proc(node: ^Node, msg: ^Message) {
	response_data_destroy(&node.last_response, node.allocator)
	node.last_response = clone_response(msg.response, node.allocator)
	node.has_response = true
	node.has_error = false
	node.last_tx = Pending{}.tx
	copy(node.last_tx[:], msg.tx[:min(len(msg.tx), 8)])
	node.last_tx_len = min(len(msg.tx), 8)
}

node_accept_response :: proc(node: ^Node, msg: ^Message, from: Address) {
	index := pending_find(node, msg.tx, from)
	if index < 0 {
		return
	}
	pending := node.pending[index]
	if pending.has_expected && pending.expected != msg.response.id {
		return
	}
	pending_remove_at(node, index)
	if msg.has_ip {
		_ = node_observe_external_ip(node, node_address_of4(from), msg.ip.ip)
	}
	contact := Contact{id = msg.response.id, addr = from}
	if contact.id == node.id {
		lookup_decrement_in_flight(node, pending)
		return
	}
	verified_contact(&node.table, contact, time.tick_now())
	if node.has_table6 {
		for referred6 in msg.response.nodes6 {
			table6_insert_at(&node.table6, referred6, time.Tick{})
		}
	}
	store_last_response(node, msg)
	if pending.has_lookup {
		if node.active_lookup != nil && node.active_lookup.id == pending.lookup_id {
			lookup_on_response(node.active_lookup, contact, msg.response, pending.announce, node.id, node.allocator)
		}
		return
	}
	if node.active_lookup != nil && !node.active_lookup.announcing {
		lookup_add(node.active_lookup, contact, node.id)
		for referred in msg.response.nodes {
			lookup_add(node.active_lookup, referred, node.id)
		}
	}
}

node_accept_error :: proc(node: ^Node, msg: ^Message, from: Address) {
	index := pending_find(node, msg.tx, from)
	if index < 0 {
		return
	}
	pending := node.pending[index]
	pending_remove_at(node, index)
	lookup_decrement_in_flight(node, pending)
	node.last_error = msg.error_code
	node.has_error = true
	node.has_response = false
	node.last_tx_len = 0
}

// rpc_send registers a pending RPC and transmits it. A failed send is
// still registered with an immediate deadline (counted against the
// caller's budget, as in the Rust scheduler).
rpc_send :: proc(node: ^Node, addr: Address, expected: Node_Id, has_expected: bool, query: Query, lookup_id: u64, has_lookup: bool, announce: bool) -> (tx: [8]u8, ok: bool) {
	if !rate_allow_outgoing(&node.rate, time.tick_now()) {
		return [8]u8{}, false
	}
	if node.pending_len >= MAX_PENDING {
		return [8]u8{}, false
	}
	for attempt in 0 ..< 8 {
		write_u64_be(tx[:], node.next_tx)
		node.next_tx += 1
		if pending_find(node, tx[:], addr) < 0 {
			break
		}
		if attempt == 7 {
			return [8]u8{}, false
		}
	}
	if !encode_query_any(&node.out, tx[:], node.id, query, node.allocator) {
		return [8]u8{}, false
	}
	now := time.tick_now()
	pending := Pending{
		tx = tx,
		addr = addr,
		expected = expected,
		has_expected = has_expected,
		deadline = time.tick_add(now, node.query_timeout),
		lookup_id = lookup_id,
		has_lookup = has_lookup,
		announce = announce,
	}
	node.pending[node.pending_len] = pending
	index := node.pending_len
	node.pending_len += 1
	if !node_send(node, node.out[:], addr) {
		node.pending[index].deadline = now
	}
	return tx, true
}

// expire_lookup_pending drops this lookup's timed-out RPCs, marks the
// expected contacts failed, and releases their in-flight slots.
expire_lookup_pending :: proc(node: ^Node, lookup_id: u64, now: time.Tick) {
	index := 0
	for index < node.pending_len {
		pending := node.pending[index]
		if pending.has_lookup && pending.lookup_id == lookup_id &&
		   time.tick_diff(pending.deadline, now) >= 0 {
			if pending.has_expected {
				mark_failed(&node.table, Contact{id = pending.expected, addr = pending.addr}, now)
			}
			pending_remove_at(node, index)
			lookup_decrement_in_flight(node, pending)
			continue
		}
		index += 1
	}
}

remove_pending_tx :: proc(node: ^Node, tx: [8]u8) {
	for i in 0 ..< node.pending_len {
		if node.pending[i].tx == tx {
			pending_remove_at(node, i)
			return
		}
	}
}

// rpc_call sends one query and pumps the socket until its response,
// an error, or the timeout. The returned Response_Data is owned.
rpc_call :: proc(node: ^Node, addr: Address, expected: Node_Id, has_expected: bool, query: Query, timeout: time.Duration) -> (resp: Response_Data, ok: bool) {
	response_data_destroy(&node.last_response, node.allocator)
	node.has_response = false
	node.has_error = false
	node.last_tx_len = 0
	tx, sent := rpc_send(node, addr, expected, has_expected, query, 0, false, false)
	if !sent {
		return Response_Data{}, false
	}
	effective_timeout := timeout
	if effective_timeout <= 0 {
		effective_timeout = node.query_timeout
	}
	deadline := time.tick_add(time.tick_now(), effective_timeout)
	for time.tick_diff(time.tick_now(), deadline) > 0 {
		if node.has_response && node.last_tx_len == 8 && node.last_tx == tx {
			resp = node.last_response
			node.last_response = Response_Data{}
			node.has_response = false
			node.last_tx_len = 0
			return resp, true
		}
		if node.has_error && node.last_tx_len == 0 {
			// Errors carry no stored tx; a pending removal already
			// happened in node_accept_error for the matching RPC.
			if pending_find(node, tx[:], addr) < 0 {
				node.has_error = false
				return Response_Data{}, false
			}
		}
		node_serve_once(node)
	}
	remove_pending_tx(node, tx)
	node.has_error = false
	return Response_Data{}, false
}

// node_ping verifies a contact with one ping round-trip.
node_ping :: proc(node: ^Node, contact: Contact, timeout: time.Duration) -> bool {
	resp, ok := rpc_call(node, contact.addr, contact.id, true, ping_query(), timeout)
	if ok {
		response_data_destroy(&resp, node.allocator)
	}
	return ok
}

// node_find_node queries one contact for the nodes closest to target.
// On a dual-stack node it asks for both families (BEP 32 want).
node_find_node :: proc(node: ^Node, contact: Contact, target: Node_Id, timeout: time.Duration, out: ^Response_Data) -> bool {
	if node.has_table6 {
		return node_find_node_ex(node, contact, target, true, true, timeout, out)
	}
	resp, ok := rpc_call(node, contact.addr, contact.id, true, find_node_query(target), timeout)
	if !ok {
		return false
	}
	out^ = resp
	return true
}

// node_find_node_ex is node_find_node with an explicit want list.
node_find_node_ex :: proc(node: ^Node, contact: Contact, target: Node_Id, want_v4: bool, want_v6: bool, timeout: time.Duration, out: ^Response_Data) -> bool {
	resp, ok := rpc_call(node, contact.addr, contact.id, true, find_node_query_want(target, want_v4, want_v6), timeout)
	if !ok {
		return false
	}
	out^ = resp
	return true
}

// node_find_node_any queries an address whose node id is not yet
// known (bootstrap seeds): any responder id is accepted, learned
// by the response path, and returned in out.
node_find_node_any :: proc(node: ^Node, addr: Address, target: Node_Id, timeout: time.Duration, out: ^Response_Data) -> bool {
	query := find_node_query_want(target, true, node.has_table6)
	resp, ok := rpc_call(node, addr, Node_Id{}, false, query, timeout)
	if !ok {
		return false
	}
	out^ = resp
	return true
}
// run_lookup is the iterative driver shared by get_peers and announce:
// alpha-3 queries, referrals folded in, 64-query budget, then (when
// announce_port != 0) announce to up to 8 token holders. Peers found
// are copied to out_peers (caller frees with delete).
run_lookup :: proc(node: ^Node, hash: Node_Id, find_only: bool, announce_port: u16, seeds: []Contact, overall_timeout: time.Duration, out_peers: ^[]Address, allocator := context.allocator) -> (acknowledged: int, ok: bool) {
	state: Lookup
	node.next_lookup += 1
	if !lookup_init(&state, node.next_lookup, hash, find_only, seeds, node.id, allocator) {
		return 0, false
	}
	defer lookup_destroy(&state)
	state.announce_port = announce_port
	scratch: [BUCKET_K]Contact
	now := time.tick_now()
	seed_count := closest_nodes(&node.table, hash, now, false, scratch[:])
	for i in 0 ..< seed_count {
		lookup_add(&state, scratch[i], node.id)
	}
	node.active_lookup = &state
	defer node.active_lookup = nil
	effective_timeout := overall_timeout
	if effective_timeout <= 0 {
		effective_timeout = 4 * node.query_timeout
	}
	deadline := time.tick_add(time.tick_now(), effective_timeout)
	finished := drive_lookup(node, &state, deadline)
	if !finished {
		expire_lookup_pending(node, state.id, time.tick_now())
	}
	if out_peers != nil && len(state.peers) > 0 {
		found := make([]Address, len(state.peers), allocator)
		copy(found, state.peers[:])
		out_peers^ = found
	}
	return state.acknowledged, true
}

drive_lookup :: proc(node: ^Node, state: ^Lookup, deadline: time.Tick) -> bool {
	for _ in 0 ..< 100000 {
		now := time.tick_now()
		if time.tick_diff(now, deadline) <= 0 {
			return false
		}
		expire_lookup_pending(node, state.id, now)
		if lookup_should_announce(state) {
			state.announcing = true
			lookup_begin_announce(state)
		}
		if lookup_is_done(state) {
			return true
		}
		pumped := pump_lookup(node, state)
		if state.in_flight == 0 && !pumped {
			// No RPC outstanding and nothing sendable: the phase
			// transitions above settle it on the next pass, unless
			// the budget is spent with candidates unanswered.
			if state.announcing || state.announce_port == 0 || state.find_only {
				if lookup_next_candidate(state) < 0 {
					return true
				}
			}
		}
		if state.in_flight > 0 || pumped {
			node_serve_once(node)
		} else {
			node_serve_once(node)
		}
	}
	return false
}

lookup_should_announce :: proc(state: ^Lookup) -> bool {
	return !state.announcing && state.announce_port != 0 && !state.find_only &&
		state.in_flight == 0 && (state.sent >= LOOKUP_MAX_QUERIES || lookup_all_queried(state))
}

lookup_is_done :: proc(state: ^Lookup) -> bool {
	if state.in_flight != 0 {
		return false
	}
	if state.announcing {
		return state.announce_port == 0 || lookup_all_announced(state)
	}
	if state.announce_port != 0 && !state.find_only {
		return false
	}
	return state.sent >= LOOKUP_MAX_QUERIES || lookup_all_queried(state)
}

// pump_lookup sends up to alpha queries; true if any were sent.
pump_lookup :: proc(node: ^Node, state: ^Lookup) -> bool {
	sent_any := false
	for state.in_flight < LOOKUP_ALPHA {
		index := lookup_next_candidate(state)
		if index < 0 {
			break
		}
		candidate := state.candidates[index]
		query := lookup_query_for(state, candidate)
		if node.has_table6 && !state.announcing {
			query.want_v4 = true
			query.want_v6 = true
			query.has_want = true
		}
		_, sent := rpc_send(node, candidate.contact.addr, candidate.contact.id, true, query, state.id, true, state.announcing)
		if !sent {
			break
		}
		if state.announcing {
			state.candidates[index].announced = true
		} else {
			state.candidates[index].queried = true
			state.sent += 1
		}
		state.in_flight += 1
		sent_any = true
	}
	return sent_any
}

lookup_query_for :: proc(state: ^Lookup, candidate: Candidate) -> Query {
	if state.announcing {
		return announce_peer_query(state.target, state.announce_port, false, candidate.token)
	}
	if state.find_only {
		return find_node_query(state.target)
	}
	return get_peers_query(state.target)
}

// node_get_peers runs an iterative get_peers search from seeds plus
// the closest table contacts. Found peers go to out_peers (owned).
node_get_peers :: proc(node: ^Node, hash: Node_Id, seeds: []Contact, timeout: time.Duration, out_peers: ^[]Address, allocator := context.allocator) -> bool {
	_, ok := run_lookup(node, hash, false, 0, seeds, timeout, out_peers, allocator)
	return ok
}

// node_announce searches, then announces port to token holders.
// Returns the number of acknowledged announcements.
node_announce :: proc(node: ^Node, hash: Node_Id, port: u16, seeds: []Contact, timeout: time.Duration) -> (acknowledged: int, ok: bool) {
	if port == 0 {
		return 0, false
	}
	return run_lookup(node, hash, false, port, seeds, timeout, nil, node.allocator)
}

// node_find_closest runs a find_node search (self-refresh style).
node_find_closest :: proc(node: ^Node, target: Node_Id, seeds: []Contact, timeout: time.Duration) -> bool {
	_, ok := run_lookup(node, target, true, 0, seeds, timeout, nil, node.allocator)
	return ok
}