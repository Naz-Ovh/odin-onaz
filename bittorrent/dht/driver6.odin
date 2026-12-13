package dht

// IPv6 client driver (BEP 32): pending-RPC registry for the IPv6
// socket mirroring driver.odin, plus a level-synchronous iterative
// search over Contact6 used by find_closest6, get_peers6 and
// announce6. Queries always carry want=[n6]; responses may still
// teach IPv4 contacts, which enter the IPv4 table Questionable.

import "core:mem"
import "core:slice"
import "core:time"

Pending6 :: struct {
	tx:           [8]u8,
	addr:         Address6,
	expected:     Node_Id,
	has_expected: bool,
	deadline:     time.Tick,
}

pending6_find :: proc(node: ^Node, tx: []u8, addr: Address6) -> int {
	for i in 0 ..< node.pending6_len {
		if slice.equal(node.pending6[i].tx[:], tx) && node.pending6[i].addr == addr {
			return i
		}
	}
	return -1
}

pending6_remove_at :: proc(node: ^Node, index: int) {
	last := node.pending6_len - 1
	node.pending6[index] = node.pending6[last]
	node.pending6[last] = Pending6{}
	node.pending6_len = last
}

store_last_response6 :: proc(node: ^Node, msg: ^Message) {
	response_data_destroy(&node.last_response6, node.allocator)
	node.last_response6 = clone_response(msg.response, node.allocator)
	node.has_response6 = true
	node.has_error6 = false
	copy(node.last_tx6[:], msg.tx[:min(len(msg.tx), 8)])
	node.last_tx_len6 = min(len(msg.tx), 8)
}

node_accept_response6 :: proc(node: ^Node, msg: ^Message, from: Address6) {
	index := pending6_find(node, msg.tx, from)
	if index < 0 {
		return
	}
	pending := node.pending6[index]
	if pending.has_expected && pending.expected != msg.response.id {
		return
	}
	pending6_remove_at(node, index)
	if msg.has_ip {
		_ = node_observe_external_ip(node, node_address_of6(from), msg.ip.ip)
	}
	contact := Contact6{id = msg.response.id, addr = from}
	if contact.id == node.id {
		return
	}
	now := time.tick_now()
	verified_contact6(&node.table6, contact, now)
	for referred in msg.response.nodes {
		table_insert_at(&node.table, referred, time.Tick{})
	}
	store_last_response6(node, msg)
}

node_accept_error6 :: proc(node: ^Node, msg: ^Message, from: Address6) {
	index := pending6_find(node, msg.tx, from)
	if index < 0 {
		return
	}
	pending6_remove_at(node, index)
	node.last_error6 = msg.error_code
	node.has_error6 = true
	node.has_response6 = false
	node.last_tx_len6 = 0
}

// rpc_send6 registers a pending IPv6 RPC and transmits it. A failed
// send is still registered with an immediate deadline.
rpc_send6 :: proc(node: ^Node, addr: Address6, expected: Node_Id, has_expected: bool, query: Query) -> (tx: [8]u8, ok: bool) {
	if !rate_allow_outgoing(&node.rate, time.tick_now()) {
		return [8]u8{}, false
	}
	if node.pending6_len >= MAX_PENDING {
		return [8]u8{}, false
	}
	for attempt in 0 ..< 8 {
		write_u64_be(tx[:], node.next_tx)
		node.next_tx += 1
		if pending6_find(node, tx[:], addr) < 0 {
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
	pending := Pending6{tx = tx, addr = addr, expected = expected, has_expected = has_expected, deadline = time.tick_add(now, node.query_timeout)}
	node.pending6[node.pending6_len] = pending
	index := node.pending6_len
	node.pending6_len += 1
	if !node_send6(node, node.out[:], addr) {
		node.pending6[index].deadline = now
	}
	return tx, true
}

remove_pending6_tx :: proc(node: ^Node, tx: [8]u8) {
	for i in 0 ..< node.pending6_len {
		if node.pending6[i].tx == tx {
			pending6_remove_at(node, i)
			return
		}
	}
}

// rpc_call6 sends one IPv6 query and pumps both sockets until its
// response, an error, or the timeout. The Response_Data is owned.
rpc_call6 :: proc(node: ^Node, addr: Address6, expected: Node_Id, has_expected: bool, query: Query, timeout: time.Duration) -> (resp: Response_Data, ok: bool) {
	response_data_destroy(&node.last_response6, node.allocator)
	node.has_response6 = false
	node.has_error6 = false
	node.last_tx_len6 = 0
	tx, sent := rpc_send6(node, addr, expected, has_expected, query)
	if !sent {
		return Response_Data{}, false
	}
	effective_timeout := timeout
	if effective_timeout <= 0 {
		effective_timeout = node.query_timeout
	}
	deadline := time.tick_add(time.tick_now(), effective_timeout)
	for time.tick_diff(time.tick_now(), deadline) > 0 {
		if node.has_response6 && node.last_tx_len6 == 8 && node.last_tx6 == tx {
			resp = node.last_response6
			node.last_response6 = Response_Data{}
			node.has_response6 = false
			node.last_tx_len6 = 0
			return resp, true
		}
		if node.has_error6 && pending6_find(node, tx[:], addr) < 0 {
			node.has_error6 = false
			return Response_Data{}, false
		}
		node_serve_once(node)
	}
	remove_pending6_tx(node, tx)
	node.has_error6 = false
	return Response_Data{}, false
}

// node_ping6 verifies an IPv6 contact with one ping round-trip.
node_ping6 :: proc(node: ^Node, contact: Contact6, timeout: time.Duration) -> bool {
	resp, ok := rpc_call6(node, contact.addr, contact.id, true, ping_query(), timeout)
	if ok {
		response_data_destroy(&resp, node.allocator)
	}
	return ok
}

// node_find_node6 queries one IPv6 contact (want=[n6] by default).
node_find_node6 :: proc(node: ^Node, contact: Contact6, target: Node_Id, timeout: time.Duration, out: ^Response_Data) -> bool {
	return node_find_node6_ex(node, contact, target, false, true, timeout, out)
}

// node_find_node6_ex is node_find_node6 with an explicit want list.
node_find_node6_ex :: proc(node: ^Node, contact: Contact6, target: Node_Id, want_v4: bool, want_v6: bool, timeout: time.Duration, out: ^Response_Data) -> bool {
	resp, ok := rpc_call6(node, contact.addr, contact.id, true, find_node_query_want(target, want_v4, want_v6), timeout)
	if !ok {
		return false
	}
	out^ = resp
	return true
}

// node_find_node_any6 queries an IPv6 address whose id is unknown
// (bootstrap seeds): any responder id is accepted and learned.
node_find_node_any6 :: proc(node: ^Node, addr: Address6, target: Node_Id, timeout: time.Duration, out: ^Response_Data) -> bool {
	resp, ok := rpc_call6(node, addr, Node_Id{}, false, find_node_query_want(target, false, true), timeout)
	if !ok {
		return false
	}
	out^ = resp
	return true
}

node_probe6 :: proc(node: ^Node, contact: Contact6) {
	if contact.id == node.id {
		return
	}
	for i in 0 ..< node.pending6_len {
		if node.pending6[i].addr == contact.addr {
			return
		}
	}
	_, _ = rpc_send6(node, contact.addr, contact.id, true, ping_query())
}

send_error6 :: proc(node: ^Node, tx: []u8, to: Address6, code: i64, text: string) -> bool {
	if !encode_error(&node.out, tx, code, text, node.allocator) {
		return false
	}
	return node_send6(node, node.out[:], to)
}

// node_handle_packet6 processes one IPv6 datagram from from.
// Malformed or rate-limited packets are dropped.
node_handle_packet6 :: proc(node: ^Node, packet: []u8, from: Address6) -> bool {
	if node == nil || !node.ready || !valid_address6(from) {
		return false
	}
	if !rate_allow_incoming6(&node.rate, from.ip, time.tick_now()) {
		return false
	}
	msg, ok := decode_message(packet, node.allocator)
	if !ok {
		return false
	}
	defer message_destroy(&msg, node.allocator)
	switch msg.kind {
	case .Query_Message:
		return node_answer_query6(node, &msg, from)
	case .Response_Message:
		node_accept_response6(node, &msg, from)
	case .Error_Message:
		node_accept_error6(node, &msg, from)
	}
	return true
}

node_answer_query6 :: proc(node: ^Node, msg: ^Message, from: Address6) -> bool {
	now := time.tick_now()
	sender := Contact6{id = msg.sender, addr = from}
	if !msg.read_only && !seen_query6(&node.table6, sender, now) {
		node_probe6(node, sender)
	}
	want_v4, want_v6 := answer_want(msg.query, true)
	to := node_address_of6(from)
	scratch_nodes: [BUCKET_K]Contact
	scratch_nodes6: [BUCKET_K]Contact6
	scratch_peers6: [STORE_PEERS_OUT]Address6
	token_buf: [TOKEN_SIZE]u8
	switch msg.query.kind {
	case .Ping:
		return send_response_to(node, msg.tx, to, nil, nil, nil, nil, nil, false, want_v4, want_v6, msg.query.has_want)
	case .Find_Node:
		nodes, nodes6 := answer_nodes(node, msg.query.target, now, want_v4, want_v6, scratch_nodes[:], scratch_nodes6[:])
		return send_response_to(node, msg.tx, to, nodes, nodes6, nil, nil, nil, false, want_v4, want_v6, msg.query.has_want)
	case .Get_Peers:
		nodes, nodes6 := answer_nodes(node, msg.query.hash, now, want_v4, want_v6, scratch_nodes[:], scratch_nodes6[:])
		peers6: []Address6
		if want_v6 && node.has_table6 {
			pcount := peer_store6_peers(&node.store6, msg.query.hash, now, scratch_peers6[:])
			peers6 = scratch_peers6[:pcount]
		}
		has_token := token_issue6(&node.tokens, from.ip, now, token_buf[:])
		return send_response_to(node, msg.tx, to, nodes, nodes6, nil, peers6, token_buf[:], has_token, want_v4, want_v6, msg.query.has_want)
	case .Announce_Peer:
		port := from.port if msg.query.implied_port else msg.query.port
		if port != 0 && token_verify6(&node.tokens, from.ip, msg.query.token, now) {
			peer_store6_insert(&node.store6, msg.query.hash, Address6{ip = from.ip, port = port}, now)
			return send_response_to(node, msg.tx, to, nil, nil, nil, nil, nil, false, want_v4, want_v6, msg.query.has_want)
		}
		return send_error6(node, msg.tx, from, 203, "Invalid token or port")
	case .Get_Item, .Put_Item, .Sample_Infohashes:
		return node_answer44(node, msg, to, true)
	case .Unknown:
		return send_error6(node, msg.tx, from, 204, "Method unknown")
	}
	return false
}

SEARCH6_MAX_KNOWN :: 128
SEARCH6_MAX_QUERIES :: 64

Token_Holder6 :: struct {
	contact: Contact6,
	token:   []u8,
}

search6_add :: proc(known: []Contact6, queried: []bool, count: ^int, contact: Contact6, own: Node_Id) {
	if contact.id == own {
		return
	}
	for i in 0 ..< count^ {
		if known[i].id == contact.id || known[i].addr == contact.addr {
			return
		}
	}
	if count^ >= len(known) {
		return
	}
	known[count^] = contact
	queried[count^] = false
	count^ += 1
}

search6_add_peer :: proc(out: ^[dynamic]Address6, addr: Address6) {
	if out == nil {
		return
	}
	for peer in out^ {
		if peer == addr {
			return
		}
	}
	_, err := append(out, addr)
	_ = err
}

search6_add_token :: proc(holders: ^[dynamic]Token_Holder6, contact: Contact6, token: []u8, allocator: mem.Allocator) {
	for holder in holders^ {
		if holder.contact == contact {
			return
		}
	}
	cloned := clone_bytes(token, allocator)
	if cloned == nil {
		return
	}
	if _, err := append(holders, Token_Holder6{contact = contact, token = cloned}); err != nil {
		delete(cloned, allocator)
	}
}

search6_destroy_holders :: proc(holders: ^[dynamic]Token_Holder6, allocator: mem.Allocator) {
	if holders == nil {
		return
	}
	for holder in holders^ {
		if len(holder.token) > 0 {
			delete(holder.token, allocator)
		}
	}
}

// search6 is the sequential iterative IPv6 search: closest-known
// first, referrals folded in, 64-query budget, overall deadline.
// Responders verify themselves into table6 via the response path.
search6 :: proc(node: ^Node, target: Node_Id, seeds: []Contact6, find_only: bool, collect_tokens: bool, timeout: time.Duration, peers6_out: ^[dynamic]Address6, holders_out: ^[dynamic]Token_Holder6) -> bool {
	if node == nil || !node.ready || !node.has_table6 || !node.has_socket6 {
		return false
	}
	known: [SEARCH6_MAX_KNOWN]Contact6
	queried: [SEARCH6_MAX_KNOWN]bool
	count := 0
	for seed in seeds {
		search6_add(known[:], queried[:], &count, seed, node.id)
	}
	scratch: [BUCKET_K]Contact6
	now0 := time.tick_now()
	seed_count := closest_nodes6(&node.table6, target, now0, false, scratch[:])
	for i in 0 ..< seed_count {
		search6_add(known[:], queried[:], &count, scratch[i], node.id)
	}
	effective_timeout := timeout
	if effective_timeout <= 0 {
		effective_timeout = 4 * node.query_timeout
	}
	deadline := time.tick_add(time.tick_now(), effective_timeout)
	budget := SEARCH6_MAX_QUERIES
	timed_out := false
	for budget > 0 {
		now := time.tick_now()
		if time.tick_diff(now, deadline) <= 0 {
			timed_out = true
			break
		}
		sort_contacts6_by_distance(known[:count], target)
		index := -1
		for i in 0 ..< count {
			if !queried[i] {
				index = i
				break
			}
		}
		if index < 0 {
			break
		}
		queried[index] = true
		budget -= 1
		contact := known[index]
		query := find_node_query_want(target, false, true) if find_only else get_peers_query_want(target, false, true)
		remaining := time.tick_diff(now, deadline)
		query_timeout := min(node.query_timeout, remaining)
		resp, okq := rpc_call6(node, contact.addr, contact.id, true, query, query_timeout)
		if !okq {
			continue
		}
		for referred6 in resp.nodes6 {
			search6_add(known[:], queried[:], &count, referred6, node.id)
		}
		if !find_only {
			for peer6 in resp.peers6 {
				search6_add_peer(peers6_out, peer6)
			}
			if collect_tokens && holders_out != nil && len(resp.token) > 0 {
				search6_add_token(holders_out, contact, resp.token, node.allocator)
			}
		}
		response_data_destroy(&resp, node.allocator)
	}
	return !timed_out
}

// node_find_closest6 runs an iterative IPv6 find_node search.
node_find_closest6 :: proc(node: ^Node, target: Node_Id, seeds: []Contact6, timeout: time.Duration) -> bool {
	return search6(node, target, seeds, true, false, timeout, nil, nil)
}

// node_get_peers6 runs an iterative IPv6 get_peers search. Found
// IPv6 peers go to out_peers (owned by allocator).
node_get_peers6 :: proc(node: ^Node, hash: Node_Id, seeds: []Contact6, timeout: time.Duration, out_peers: ^[]Address6, allocator := context.allocator) -> bool {
	peers_dyn := make([dynamic]Address6, 0, allocator)
	defer delete(peers_dyn)
	ok := search6(node, hash, seeds, false, false, timeout, &peers_dyn, nil)
	if out_peers != nil && len(peers_dyn) > 0 {
		found := make([]Address6, len(peers_dyn), allocator)
		copy(found, peers_dyn[:])
		out_peers^ = found
	}
	return ok
}

// node_announce6 searches IPv6 peers, then announces port to up to
// LOOKUP_ANNOUNCE_MAX token holders. Returns acknowledgements.
node_announce6 :: proc(node: ^Node, hash: Node_Id, port: u16, seeds: []Contact6, timeout: time.Duration) -> (acknowledged: int, ok: bool) {
	if port == 0 || node == nil || !node.has_socket6 {
		return 0, false
	}
	holders := make([dynamic]Token_Holder6, 0, node.allocator)
	defer {
		search6_destroy_holders(&holders, node.allocator)
		delete(holders)
	}
	_ = search6(node, hash, seeds, false, true, timeout, nil, &holders)
	ack := 0
	for i in 0 ..< min(len(holders), LOOKUP_ANNOUNCE_MAX) {
		holder := holders[i]
		resp, sent := rpc_call6(node, holder.contact.addr, holder.contact.id, true, announce_peer_query(hash, port, false, holder.token), node.query_timeout)
		if sent {
			ack += 1
			response_data_destroy(&resp, node.allocator)
		}
	}
	return ack, true
}
