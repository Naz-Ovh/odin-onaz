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
	table6:          Table6,
	has_table6:      bool,
	store6:          Peer_Store6,
	socket6:         net.UDP_Socket,
	has_socket6:     bool,
	bound6:          Address6,
	rate:            Rate_Limiter,
	pending6:        [MAX_PENDING]Pending6,
	pending6_len:    int,
	last_response6:  Response_Data,
	has_response6:   bool,
	last_error6:     i64,
	has_error6:      bool,
	last_tx6:        [8]u8,
	last_tx_len6:    int,
	items:         Item_Store,
	ext_votes:     Ext_Ip_Votes,
	ext_ip:      net.IP4_Address,
	has_ext_ip:    bool,
	ready:         bool,
}

// Node_Options configures node_init_with_options. The zero value is
// valid: IPv4 on the wildcard address with an ephemeral port, no
// IPv6, a 3s query timeout and unlimited rate. Enable IPv6
// explicitly and give bind6 a loopback or wildcard address.
Node_Options :: struct {
	bind4:         Address,
	bind6:         Address6,
	enable_ipv6:   bool,
	query_timeout: time.Duration,
	rate:          Rate_Config,
}

// node_init binds a UDP socket (port 0 picks an ephemeral port) and
// starts the table, tokens and store. query_timeout <= 0 means 3s.
// IPv4 only; use node_init_with_options for dual-stack.
node_init :: proc(node: ^Node, id: Node_Id, bind: Address, query_timeout: time.Duration, allocator := context.allocator) -> (bound: Address, ok: bool) {
	opts := Node_Options{bind4 = bind, query_timeout = query_timeout}
	bound4, _, ok2 := node_init_with_options(node, id, opts, allocator)
	return bound4, ok2
}

// node_init_with_options binds per Node_Options and starts the IPv4
// table/store always, plus the IPv6 table/store/socket when
// enable_ipv6 is set (init fails if IPv6 cannot be bound).
node_init_with_options :: proc(node: ^Node, id: Node_Id, opts: Node_Options, allocator := context.allocator) -> (bound: Address, bound6: Address6, ok: bool) {
	if node == nil || node.ready {
		return Address{}, Address6{}, false
	}
	socket, serr := net.make_bound_udp_socket(opts.bind4.ip, int(opts.bind4.port))
	if serr != nil {
		return Address{}, Address6{}, false
	}
	ep, eperr := net.bound_endpoint(socket)
	if eperr != nil {
		net.close(socket)
		return Address{}, Address6{}, false
	}
	ep_bound, bound_ok := address_of_endpoint_allow_zero_port(ep)
	bound = ep_bound
	if !bound_ok {
		net.close(socket)
		return Address{}, Address6{}, false
	}
	socket6: net.UDP_Socket
	has_socket6 := false
	if opts.enable_ipv6 {
		s6, serr6 := net.make_bound_udp_socket(opts.bind6.ip, int(opts.bind6.port))
		if serr6 != nil {
			net.close(socket)
			return Address{}, Address6{}, false
		}
		ep6, eperr6 := net.bound_endpoint(s6)
		if eperr6 != nil {
			net.close(s6)
			net.close(socket)
			return Address{}, Address6{}, false
		}
		b6, b6_ok := address_of_endpoint6_allow_zero_port(ep6)
		if !b6_ok {
			net.close(s6)
			net.close(socket)
			return Address{}, Address6{}, false
		}
		bound6 = b6
		socket6 = s6
		has_socket6 = true
	}
	node.id = id
	node.socket = socket
	node.has_socket = true
	node.bound = bound
	node.socket6 = socket6
	node.has_socket6 = has_socket6
	node.bound6 = bound6
	node.allocator = allocator
	node.query_timeout = opts.query_timeout if opts.query_timeout > 0 else 3 * time.Second
	node.has_table6 = opts.enable_ipv6
	node.ready = true
	_ = net.set_option(socket, net.Socket_Option.Receive_Timeout, SERVE_TIMEOUT)
	if has_socket6 {
		_ = net.set_option(socket6, net.Socket_Option.Receive_Timeout, SERVE_TIMEOUT)
	}
	now := time.tick_now()
	_ = rate_limiter_init(&node.rate, opts.rate, now)
	init_ok := table_init(&node.table, id, now, allocator) && token_manager_init(&node.tokens, now) && peer_store_init(&node.store, allocator) && peer_store6_init(&node.store6, allocator) && item_store_init(&node.items, allocator)
	if init_ok && opts.enable_ipv6 {
		init_ok = table6_init(&node.table6, id, now, allocator)
	}
	if !init_ok {
		node_close(node)
		return Address{}, Address6{}, false
	}
	node.out = make([dynamic]u8, 0, allocator)
	node.recv_buf = make([]u8, RECV_BUFFER_SIZE, allocator)
	tx_bytes: [8]u8
	crypto.rand_bytes(tx_bytes[:])
	node.next_tx = read_u64_be(tx_bytes[:])
	return bound, bound6, true
}
// address_of_endpoint_allow_zero_port accepts an ephemeral bound port.
address_of_endpoint_allow_zero_port :: proc(ep: net.Endpoint) -> (addr: Address, ok: bool) {
	ip4, is4 := ep.address.(net.IP4_Address)
	if !is4 || ep.port <= 0 || ep.port > int(max(u16)) {
		return Address{}, false
	}
	return Address{ip = ip4, port = u16(ep.port)}, true
}

// address_of_endpoint6_allow_zero_port accepts an ephemeral bound port.
address_of_endpoint6_allow_zero_port :: proc(ep: net.Endpoint) -> (addr: Address6, ok: bool) {
	ip6, is6 := ep.address.(net.IP6_Address)
	if !is6 || ep.port <= 0 || ep.port > int(max(u16)) {
		return Address6{}, false
	}
	return Address6{ip = ip6, port = u16(ep.port)}, true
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
	if node.has_socket6 {
		net.close(node.socket6)
	}
	table_destroy(&node.table)
	table6_destroy(&node.table6)
	peer_store_destroy(&node.store)
	peer_store6_destroy(&node.store6)
	item_store_destroy(&node.items)
	response_data_destroy(&node.last_response, node.allocator)
	response_data_destroy(&node.last_response6, node.allocator)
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
	if len(resp.nodes6) > 0 {
		delete(resp.nodes6, allocator)
	}
	if len(resp.peers6) > 0 {
		delete(resp.peers6, allocator)
	}
	if len(resp.token) > 0 {
		delete(resp.token, allocator)
	}
	if len(resp.value) > 0 {
		delete(resp.value, allocator)
	}
	if len(resp.samples) > 0 {
		delete(resp.samples, allocator)
	}
	resp^ = Response_Data{}
}

clone_response :: proc(resp: Response_Data, allocator: mem.Allocator) -> Response_Data {
	out: Response_Data
	out.id = resp.id
	out.want_v4 = resp.want_v4
	out.want_v6 = resp.want_v6
	out.has_want = resp.has_want
	if len(resp.nodes) > 0 {
		out.nodes = make([]Contact, len(resp.nodes), allocator)
		copy(out.nodes, resp.nodes)
	}
	if len(resp.peers) > 0 {
		out.peers = make([]Address, len(resp.peers), allocator)
		copy(out.peers, resp.peers)
	}
	if len(resp.nodes6) > 0 {
		out.nodes6 = make([]Contact6, len(resp.nodes6), allocator)
		copy(out.nodes6, resp.nodes6)
	}
	if len(resp.peers6) > 0 {
		out.peers6 = make([]Address6, len(resp.peers6), allocator)
		copy(out.peers6, resp.peers6)
	}
	out.token = clone_bytes(resp.token, allocator)
	out.value = clone_bytes(resp.value, allocator)
	out.has_value = resp.has_value
	out.pubkey = resp.pubkey
	out.has_pubkey = resp.has_pubkey
	out.seq = resp.seq
	out.has_seq = resp.has_seq
	out.sig = resp.sig
	out.has_sig = resp.has_sig
	out.interval = resp.interval
	out.num = resp.num
	out.has_num = resp.has_num
	out.samples = clone_bytes(resp.samples, allocator)
	out.has_samples = resp.has_samples
	out.ip = resp.ip
	out.has_ip = resp.has_ip
	out.ip6 = resp.ip6
	out.has_ip6 = resp.has_ip6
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

// node_serve_once receives and handles at most one datagram (IPv4
// socket first, then IPv6 when present). True when a datagram
// arrived (even if dropped as malformed).
node_serve_once :: proc(node: ^Node) -> bool {
	if node == nil || !node.ready || (!node.has_socket && !node.has_socket6) {
		return false
	}
	if node.has_socket && serve_socket4(node) {
		return true
	}
	if node.has_socket6 {
		return serve_socket6(node)
	}
	return false
}

serve_socket4 :: proc(node: ^Node) -> bool {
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

serve_socket6 :: proc(node: ^Node) -> bool {
	n, ep, rerr := net.recv_udp(node.socket6, node.recv_buf)
	if rerr != nil {
		return false
	}
	from, from_ok := address_of_endpoint6(ep)
	if !from_ok {
		return true
	}
	node_handle_packet6(node, node.recv_buf[:n], from)
	return true
}
node_send :: proc(node: ^Node, data: []u8, to: Address) -> bool {
	if node == nil || !node.ready || !node.has_socket {
		return false
	}
	written, serr := net.send_udp(node.socket, data, endpoint_of(to))
	return serr == nil && written == len(data)
}

node_send6 :: proc(node: ^Node, data: []u8, to: Address6) -> bool {
	if node == nil || !node.ready || !node.has_socket6 {
		return false
	}
	written, serr := net.send_udp(node.socket6, data, endpoint_of6(to))
	return serr == nil && written == len(data)
}

// node_handle_packet processes one datagram from from (also used
// directly by tests with a bound node). Malformed packets are dropped.
node_handle_packet :: proc(node: ^Node, packet: []u8, from: Address) -> bool {
	if node == nil || !node.ready || !valid_address(from) {
		return false
	}
	if !rate_allow_incoming4(&node.rate, from.ip, time.tick_now()) {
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

// answer_want resolves the wanted families for a query: an explicit
// BEP 32 want list wins; without one the sender family is wanted.
answer_want :: proc(query: Query, from6: bool) -> (want_v4: bool, want_v6: bool) {
	if query.has_want {
		return query.want_v4, query.want_v6
	}
	return !from6, from6
}

answer_nodes :: proc(node: ^Node, target: Node_Id, now: time.Tick, want_v4: bool, want_v6: bool, scratch4: []Contact, scratch6: []Contact6) -> ([]Contact, []Contact6) {
	nodes: []Contact
	nodes6: []Contact6
	if want_v4 {
		count := closest_nodes(&node.table, target, now, true, scratch4)
		nodes = scratch4[:count]
	}
	if want_v6 && node.has_table6 {
		count6 := closest_nodes6(&node.table6, target, now, true, scratch6)
		nodes6 = scratch6[:count6]
	}
	return nodes, nodes6
}

node_answer_query :: proc(node: ^Node, msg: ^Message, from: Address) -> bool {
	now := time.tick_now()
	sender := Contact{id = msg.sender, addr = from}
	if !msg.read_only && !seen_query(&node.table, sender, now) {
		node_probe(node, sender)
	}
	want_v4, want_v6 := answer_want(msg.query, false)
	to := node_address_of4(from)
	scratch_nodes: [BUCKET_K]Contact
	scratch_nodes6: [BUCKET_K]Contact6
	scratch_peers: [STORE_PEERS_OUT]Address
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
		peers: []Address
		if want_v4 {
			pcount := peer_store_peers(&node.store, msg.query.hash, now, scratch_peers[:])
			peers = scratch_peers[:pcount]
		}
		peers6: []Address6
		if want_v6 && node.has_table6 {
			pcount6 := peer_store6_peers(&node.store6, msg.query.hash, now, scratch_peers6[:])
			peers6 = scratch_peers6[:pcount6]
		}
		has_token := token_issue(&node.tokens, from.ip, now, token_buf[:])
		return send_response_to(node, msg.tx, to, nodes, nodes6, peers, peers6, token_buf[:], has_token, want_v4, want_v6, msg.query.has_want)
	case .Announce_Peer:
		port := from.port if msg.query.implied_port else msg.query.port
		if port != 0 && token_verify(&node.tokens, from.ip, msg.query.token, now) {
			peer_store_insert(&node.store, msg.query.hash, Address{ip = from.ip, port = port}, now)
			return send_response_to(node, msg.tx, to, nil, nil, nil, nil, nil, false, want_v4, want_v6, msg.query.has_want)
		}
		return send_error(node, msg.tx, from, 203, "Invalid token or port")
	case .Get_Item, .Put_Item, .Sample_Infohashes:
		return node_answer44(node, msg, to, false)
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
	return send_response_to(node, tx, node_address_of4(to), nodes, nil, peers, nil, token, has_token, false, false, false)
}

// send_response_to encodes a full BEP 32 response and sends it on
// whichever socket matches the destination family.
send_response_to :: proc(node: ^Node, tx: []u8, to: Node_Address, nodes: []Contact, nodes6: []Contact6, peers: []Address, peers6: []Address6, token: []u8, has_token: bool, want_v4: bool, want_v6: bool, has_want: bool) -> bool {
	ip_bytes: [COMPACT6_PEER_SIZE]u8
	recipient_ip := recipient_ip_bytes(to, &ip_bytes)
	if !encode_response_full(&node.out, tx, node.id, nodes, nodes6, peers, peers6, token, has_token, want_v4, want_v6, has_want, Response_Extra{}, recipient_ip, node.allocator) {
		return false
	}
	switch dest in to {
	case Address:
		return node_send(node, node.out[:], dest)
	case Address6:
		return node_send6(node, node.out[:], dest)
	}
	return false
}

send_error :: proc(node: ^Node, tx: []u8, to: Address, code: i64, text: string) -> bool {
	if !encode_error(&node.out, tx, code, text, node.allocator) {
		return false
	}
	return node_send(node, node.out[:], to)
}