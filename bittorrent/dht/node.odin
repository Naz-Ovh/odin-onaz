package dht

// UDP node: owns a core:net UDP socket, the routing table, tokens and
// peer store; answers incoming KRPC queries, validates responses
// against pending RPCs, and drives synchronous iterative lookups.
// node_run_loop serves a node on its own thread; the lookup drivers
// (node_ping, node_find_node, node_get_peers, node_announce) run on
// the caller's thread and pump the same socket.

import "core:crypto"
import "core:mem"
import "core:net"
import "core:sync"
import "core:time"

MAX_PENDING :: 64
RECV_BUFFER_SIZE :: 65536
SERVE_TIMEOUT :: 5 * time.Millisecond

Pending :: struct {
	tx:           [8]u8,
	addr:         Address,
	expected:     Node_Id,
	has_expected: bool,
	deadline:     time.Tick,
	lookup_id:    u64,
	has_lookup:   bool,
	announce:     bool,
}

// Node is the zero value until node_init; close it with node_close.
// A Node is single-threaded: one owner thread drives node_run_loop
// (or node_serve_once) and all synchronous lookups (node_ping,
// node_get_peers, node_announce) on the same thread. There is no
// locking; calling drivers concurrently with the run loop races on
// the socket, out buffer, pending table and routing table.
Node :: struct {
	id:            Node_Id,
	socket:        net.UDP_Socket,
	has_socket:    bool,
	bound:         Address,
	allocator:     mem.Allocator,
	table:         Table,
	tokens:        Token_Manager,
	store:         Peer_Store,
	pending:       [MAX_PENDING]Pending,
	pending_len:   int,
	out:           [dynamic]u8,
	recv_buf:      []u8,
	query_timeout: time.Duration,
	next_tx:       u64,
	next_lookup:   u64,
	active_lookup: ^Lookup,
	last_response: Response_Data,
	has_response:  bool,
	last_error:    i64,
	has_error:     bool,
	stop_flag:     u32,
	last_tx:       [8]u8,
	last_tx_len:   int,
	ready:         bool,
}

// node_init binds a UDP socket (port 0 picks an ephemeral port) and
// starts the table, tokens and store. query_timeout <= 0 means 3s.
node_init :: proc(node: ^Node, id: Node_Id, bind: Address, query_timeout: time.Duration, allocator := context.allocator) -> (bound: Address, ok: bool) {
	if node == nil || node.ready {
		return Address{}, false
	}
	socket, serr := net.make_bound_udp_socket(bind.ip, int(bind.port))
	if serr != nil {
		return Address{}, false
	}
	ep, eperr := net.bound_endpoint(socket)
	if eperr != nil {
		net.close(socket)
		return Address{}, false
	}
	ep_bound, bound_ok := address_of_endpoint_allow_zero_port(ep)
	bound = ep_bound
	if !bound_ok {
		net.close(socket)
		return Address{}, false
	}
	node.id = id
	node.socket = socket
	node.has_socket = true
	node.bound = bound
	node.allocator = allocator
	node.query_timeout = query_timeout if query_timeout > 0 else 3 * time.Second
	node.ready = true
	_ = net.set_option(socket, net.Socket_Option.Receive_Timeout, SERVE_TIMEOUT)
	now := time.tick_now()
	if !table_init(&node.table, id, now, allocator) || !token_manager_init(&node.tokens, now) ||
	   !peer_store_init(&node.store, allocator) {
		node_close(node)
		return Address{}, false
	}
	node.out = make([dynamic]u8, 0, allocator)
	node.recv_buf = make([]u8, RECV_BUFFER_SIZE, allocator)
	tx_bytes: [8]u8
	crypto.rand_bytes(tx_bytes[:])
	node.next_tx = read_u64_be(tx_bytes[:])
	return bound, true
}

// address_of_endpoint_allow_zero_port accepts an ephemeral bound port.
address_of_endpoint_allow_zero_port :: proc(ep: net.Endpoint) -> (addr: Address, ok: bool) {
	ip4, is4 := ep.address.(net.IP4_Address)
	if !is4 || ep.port <= 0 || ep.port > int(max(u16)) {
		return Address{}, false
	}
	return Address{ip = ip4, port = u16(ep.port)}, true
}

// node_close releases the socket and every owned buffer, and resets
// the node to its zero (not ready) state.
node_close :: proc(node: ^Node) {
	if node == nil {
		return
	}
	if node.has_socket {
		net.close(node.socket)
	}
	table_destroy(&node.table)
	peer_store_destroy(&node.store)
	response_data_destroy(&node.last_response, node.allocator)
	if node.out != nil {
		delete(node.out)
	}
	if node.recv_buf != nil {
		delete(node.recv_buf, node.allocator)
	}
	node^ = Node{}
}

// response_data_destroy frees a Response_Data's owned slices.
response_data_destroy :: proc(resp: ^Response_Data, allocator := context.allocator) {
	if resp == nil {
		return
	}
	if len(resp.nodes) > 0 {
		delete(resp.nodes, allocator)
	}
	if len(resp.peers) > 0 {
		delete(resp.peers, allocator)
	}
	if len(resp.token) > 0 {
		delete(resp.token, allocator)
	}
	resp^ = Response_Data{}
}

clone_response :: proc(resp: Response_Data, allocator: mem.Allocator) -> Response_Data {
	out: Response_Data
	out.id = resp.id
	if len(resp.nodes) > 0 {
		out.nodes = make([]Contact, len(resp.nodes), allocator)
		copy(out.nodes, resp.nodes)
	}
	if len(resp.peers) > 0 {
		out.peers = make([]Address, len(resp.peers), allocator)
		copy(out.peers, resp.peers)
	}
	out.token = clone_bytes(resp.token, allocator)
	return out
}

// node_request_stop asks node_run_loop to exit. The flag is Seq_Cst:
// the store must be visible to the serving thread before it loops.
node_request_stop :: proc(node: ^Node) {
	if node != nil {
		sync.atomic_store(&node.stop_flag, u32(1))
	}
}

// node_run_loop serves packets until node_request_stop. Run it on its
// own thread (core:thread) for a peer node; drives no lookups.
node_run_loop :: proc(node: ^Node) {
	if node == nil {
		return
	}
	// Acquire load: pairs with the Seq_Cst store in node_request_stop so
	// the loop observes the stop request promptly between recv timeouts.
	for sync.atomic_load(&node.stop_flag) == 0 {
		node_serve_once(node)
	}
}

// node_serve_once receives and handles at most one datagram. True when
// a datagram arrived (even if dropped as malformed).
node_serve_once :: proc(node: ^Node) -> bool {
	if node == nil || !node.ready || !node.has_socket {
		return false
	}
	n, ep, rerr := net.recv_udp(node.socket, node.recv_buf)
	if rerr != nil {
		return false
	}
	from, from_ok := address_of_endpoint(ep)
	if !from_ok {
		return true
	}
	node_handle_packet(node, node.recv_buf[:n], from)
	return true
}

node_send :: proc(node: ^Node, data: []u8, to: Address) -> bool {
	if node == nil || !node.ready || !node.has_socket {
		return false
	}
	written, serr := net.send_udp(node.socket, data, endpoint_of(to))
	return serr == nil && written == len(data)
}

// node_handle_packet processes one datagram from from (also used
// directly by tests with a bound node). Malformed packets are dropped.
node_handle_packet :: proc(node: ^Node, packet: []u8, from: Address) -> bool {
	if node == nil || !node.ready || !valid_address(from) {
		return false
	}
	msg, ok := decode_message(packet, node.allocator)
	if !ok {
		return false
	}
	defer message_destroy(&msg, node.allocator)
	switch msg.kind {
	case .Query_Message:
		return node_answer_query(node, &msg, from)
	case .Response_Message:
		node_accept_response(node, &msg, from)
	case .Error_Message:
		node_accept_error(node, &msg, from)
	}
	return true
}

node_answer_query :: proc(node: ^Node, msg: ^Message, from: Address) -> bool {
	now := time.tick_now()
	sender := Contact{id = msg.sender, addr = from}
	if !msg.read_only && !seen_query(&node.table, sender, now) {
		node_probe(node, sender)
	}
	scratch_nodes: [BUCKET_K]Contact
	scratch_peers: [STORE_PEERS_OUT]Address
	token_buf: [TOKEN_SIZE]u8
	switch msg.query.kind {
	case .Ping:
		return send_response(node, msg.tx, from, nil, nil, nil, false)
	case .Find_Node:
		count := closest_nodes(&node.table, msg.query.target, now, true, scratch_nodes[:])
		return send_response(node, msg.tx, from, scratch_nodes[:count], nil, nil, false)
	case .Get_Peers:
		node_count := closest_nodes(&node.table, msg.query.hash, now, true, scratch_nodes[:])
		peer_count := peer_store_peers(&node.store, msg.query.hash, now, scratch_peers[:])
		has_token := token_issue(&node.tokens, from.ip, now, token_buf[:])
		return send_response(node, msg.tx, from, scratch_nodes[:node_count], scratch_peers[:peer_count], token_buf[:], has_token)
	case .Announce_Peer:
		port := from.port if msg.query.implied_port else msg.query.port
		if port != 0 && token_verify(&node.tokens, from.ip, msg.query.token, now) {
			peer_store_insert(&node.store, msg.query.hash, Address{ip = from.ip, port = port}, now)
			return send_response(node, msg.tx, from, nil, nil, nil, false)
		}
		return send_error(node, msg.tx, from, 203, "Invalid token or port")
	case .Unknown:
		return send_error(node, msg.tx, from, 204, "Method unknown")
	}
	return false
}

node_probe :: proc(node: ^Node, contact: Contact) {
	if contact.id == node.id {
		return
	}
	for i in 0 ..< node.pending_len {
		if node.pending[i].addr == contact.addr {
			return
		}
	}
	_, _ = rpc_send(node, contact.addr, contact.id, true, ping_query(), 0, false, false)
}

send_response :: proc(node: ^Node, tx: []u8, to: Address, nodes: []Contact, peers: []Address, token: []u8, has_token: bool) -> bool {
	if !encode_response(&node.out, tx, node.id, nodes, peers, token, has_token, node.allocator) {
		return false
	}
	return node_send(node, node.out[:], to)
}

send_error :: proc(node: ^Node, tx: []u8, to: Address, code: i64, text: string) -> bool {
	if !encode_error(&node.out, tx, code, text, node.allocator) {
		return false
	}
	return node_send(node, node.out[:], to)
}