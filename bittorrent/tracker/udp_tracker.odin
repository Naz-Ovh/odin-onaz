package tracker

// UDP tracker protocol (BEP 15): connect/announce/scrape wire codecs and a
// blocking UDP client over core:net. The client caches the connection id
// for 60 seconds and retries with doubling waits, matching the Rust
// udp.rs behavior with a 15 second initial wait.

import "core:mem"
import "core:net"
import "core:strings"
import "core:time"

UDP_MAGIC :: 0x0417_2710_1980
UDP_INITIAL_WAIT :: 15 * time.Second
UDP_CONNECTION_TTL :: 60 * time.Second
UDP_MAX_ATTEMPTS :: 4
UDP_EXCHANGE_MAX :: 2048

// ---- big-endian wire helpers (bounds-checked by construction) ----

put_u16_be :: proc(packet: []u8, offset: int, value: u16) {
	packet[offset] = u8(value >> 8)
	packet[offset + 1] = u8(value)
}

put_u32_be :: proc(packet: []u8, offset: int, value: u32) {
	packet[offset] = u8(value >> 24)
	packet[offset + 1] = u8(value >> 16)
	packet[offset + 2] = u8(value >> 8)
	packet[offset + 3] = u8(value)
}

put_u64_be :: proc(packet: []u8, offset: int, value: u64) {
	put_u32_be(packet, offset, u32(value >> 32))
	put_u32_be(packet, offset + 4, u32(value))
}

get_u16_be :: proc(data: []u8, offset: int) -> (u16, bool) {
	if offset < 0 || offset + 2 > len(data) {
		return 0, false
	}
	return (u16(data[offset]) << 8) | u16(data[offset + 1]), true
}

get_u32_be :: proc(data: []u8, offset: int) -> (u32, bool) {
	if offset < 0 || offset + 4 > len(data) {
		return 0, false
	}
	return (u32(data[offset]) << 24) | (u32(data[offset + 1]) << 16) | (u32(data[offset + 2]) << 8) | u32(data[offset + 3]), true
}

get_u64_be :: proc(data: []u8, offset: int) -> (u64, bool) {
	hi, ok_hi := get_u32_be(data, offset)
	lo, ok_lo := get_u32_be(data, offset + 4)
	if !ok_hi || !ok_lo {
		return 0, false
	}
	return (u64(hi) << 32) | u64(lo), true
}

// udp_connect_request builds the 16-byte BEP 15 connect request.
udp_connect_request :: proc(transaction: u32) -> [16]u8 {
	packet: [16]u8
	put_u64_be(packet[:], 0, UDP_MAGIC)
	put_u32_be(packet[:], 12, transaction)
	return packet
}

// udp_announce_request builds the 98-byte BEP 15 announce request.
udp_announce_request :: proc(connection: u64, transaction: u32, key: u32, req: Announce_Request) -> [98]u8 {
	packet: [98]u8
	put_u64_be(packet[:], 0, connection)
	put_u32_be(packet[:], 8, 1)
	put_u32_be(packet[:], 12, transaction)
	info_hash := req.info_hash
	copy(packet[16:36], info_hash[:])
	peer_id := req.peer_id
	copy(packet[36:56], peer_id[:])
	put_u64_be(packet[:], 56, req.downloaded)
	put_u64_be(packet[:], 64, req.left)
	put_u64_be(packet[:], 72, req.uploaded)
	event_code: u32
	switch req.event {
	case .None:
		event_code = 0
	case .Completed:
		event_code = 1
	case .Started:
		event_code = 2
	case .Stopped:
		event_code = 3
	}
	put_u32_be(packet[:], 80, event_code)
	put_u32_be(packet[:], 88, key)
	put_u32_be(packet[:], 92, min(req.num_want, u32(2000)))
	put_u16_be(packet[:], 96, req.port)
	return packet
}

// udp_scrape_request builds the 36-byte BEP 15 scrape request.
udp_scrape_request :: proc(connection: u64, transaction: u32, info_hash: [20]u8) -> [36]u8 {
	packet: [36]u8
	put_u64_be(packet[:], 0, connection)
	put_u32_be(packet[:], 8, 2)
	put_u32_be(packet[:], 12, transaction)
	hash_copy := info_hash
	copy(packet[16:36], hash_copy[:])
	return packet
}

// udp_check_header classifies one reply packet. ok=false with a None error
// means "ignore this packet" (short, wrong transaction, wrong action).
// An action-3 error packet returns a Tracker error with an owned message
// that the caller frees with tracker_error_destroy.
udp_check_header :: proc(data: []u8, transaction: u32, action: u32, allocator := context.allocator) -> (bool, Tracker_Error) {
	if len(data) < 8 {
		return false, Tracker_Error{}
	}
	reply_transaction, ok := get_u32_be(data, 4)
	if !ok || reply_transaction != transaction {
		return false, Tracker_Error{}
	}
	reply_action, ok2 := get_u32_be(data, 0)
	if !ok2 {
		return false, Tracker_Error{}
	}
	if reply_action == 3 {
		if len(data) - 8 > MAX_TEXT {
			return false, invalid_error("udp tracker failure message is too long")
		}
		text, cloned := clone_lossy_text(data[8:], allocator)
		if !cloned {
			return false, out_of_memory_error()
		}
		return false, Tracker_Error{kind = .Tracker, message = text, message_owned = true}
	}
	if reply_action == action {
		return true, Tracker_Error{}
	}
	return false, Tracker_Error{}
}

// udp_parse_connect_response reads the connection id from a connect reply.
udp_parse_connect_response :: proc(data: []u8) -> (u64, Tracker_Error) {
	connection, ok := get_u64_be(data, 8)
	if !ok {
		return 0, invalid_error("truncated udp connect reply")
	}
	return connection, Tracker_Error{}
}

// udp_parse_announce_response parses an announce reply: 20-byte header
// (interval, leechers, seeds) followed by compact peers.
udp_parse_announce_response :: proc(data: []u8, ipv6: bool, allocator := context.allocator) -> (Announce_Response, Tracker_Error) {
	interval, ok_interval := get_u32_be(data, 8)
	if !ok_interval {
		return {}, invalid_error("truncated udp tracker reply")
	}
	if interval == 0 {
		return {}, invalid_error("tracker interval must be positive")
	}
	leechers, ok_leechers := get_u32_be(data, 12)
	seeds, ok_seeds := get_u32_be(data, 16)
	if !ok_leechers || !ok_seeds {
		return {}, invalid_error("truncated udp tracker reply")
	}
	peers := make([dynamic]Peer_Addr, 0, 16, allocator)
	if perr := parse_compact_peers(data[20:], ipv6, &peers); perr.kind != .None {
		delete(peers)
		return {}, perr
	}
	sorted := sort_dedup_peers_slice(peers[:])
	exact := make([]Peer_Addr, len(sorted), allocator)
	copy(exact, sorted)
	delete(peers)
	return Announce_Response{
		interval = u64(interval),
		complete = seeds,
		incomplete = leechers,
		peers = exact,
	}, Tracker_Error{}
}

// udp_parse_scrape_response parses one-hash scrape reply (20 bytes).
udp_parse_scrape_response :: proc(data: []u8) -> (Scrape_Response, Tracker_Error) {
	complete, ok1 := get_u32_be(data, 8)
	downloaded, ok2 := get_u32_be(data, 12)
	incomplete, ok3 := get_u32_be(data, 16)
	if !ok1 || !ok2 || !ok3 {
		return {}, invalid_error("truncated udp tracker reply")
	}
	return Scrape_Response{complete = complete, incomplete = incomplete, downloaded = downloaded}, Tracker_Error{}
}

// ---- live UDP client ----

// Udp_Client is one UDP tracker session: a bound socket, the resolved
// tracker endpoint and the cached BEP 15 connection id.
Udp_Client :: struct {
	socket:         net.UDP_Socket,
	endpoint:       net.Endpoint,
	ipv6:           bool,
	open:           bool,
	connection_id:  u64,
	has_connection: bool,
	expires:        time.Time,
	attempts:       u8,
	initial_wait:   time.Duration,
	buffer:         []u8,
	allocator:      mem.Allocator,
}

// udp_client_destroy closes the socket and frees the reply buffer.
udp_client_destroy :: proc(client: ^Udp_Client, allocator := context.allocator) {
	if client == nil {
		return
	}
	if client.open {
		net.close(client.socket)
	}
	if len(client.buffer) > 0 {
		delete(client.buffer, allocator)
	}
	client^ = Udp_Client{}
}

random_word :: proc() -> u32 {
	// Time-seeded splitmix64, the same no-dependency approach as
	// onaz:download/mux. Transaction ids only need to vary between calls.
	state := u64(time.time_to_unix_nano(time.now()))
	state += 0x9e37_79b9_7f4a_7c15
	z := state
	z = (z ~ (z >> 30)) * 0xbf58_476d_1ce4_e5b9
	z = (z ~ (z >> 27)) * 0x94d0_49bb_1331_11eb
	z = z ~ (z >> 31)
	return u32(z >> 32)
}

// udp_client_open resolves a udp:// tracker URL and binds a UDP socket.
udp_client_open :: proc(url: string, attempts: u8, allocator := context.allocator) -> (Udp_Client, Tracker_Error) {
	if attempts == 0 || attempts > UDP_MAX_ATTEMPTS {
		return {}, invalid_error("udp attempts must be 1 to 4")
	}
	endpoint, ap_err := parse_udp_url(url)
	if ap_err.kind != .None {
		return {}, ap_err
	}
	socket, serr := make_udp_socket(endpoint)
	if serr.kind != .None {
		return {}, serr
	}
	buffer := make([]u8, 65536, allocator)
	client := Udp_Client{
		socket = socket,
		endpoint = endpoint,
		ipv6 = peer_is_ipv6(peer_from_endpoint(endpoint)),
		open = true,
		attempts = attempts,
		initial_wait = UDP_INITIAL_WAIT,
		buffer = buffer,
		allocator = allocator,
	}
	return client, Tracker_Error{}
}

make_udp_socket :: proc(endpoint: net.Endpoint) -> (net.UDP_Socket, Tracker_Error) {
	bind_address: net.Address = net.IP4_Any
	if _, is6 := endpoint.address.(net.IP6_Address); is6 {
		bind_address = net.IP6_Any
	}
	socket, err := net.make_bound_udp_socket(bind_address, 0)
	if err != nil {
		return {}, net_wrap(net.Network_Error(err))
	}
	return socket, Tracker_Error{}
}

// parse_udp_url parses udp://host:port with an explicit nonzero port and
// no userinfo or fragment, resolving host names (IPv4 preferred).
parse_udp_url :: proc(url: string) -> (net.Endpoint, Tracker_Error) {
	if len(url) == 0 || len(url) > MAX_TEXT {
		return {}, invalid_error("invalid tracker url")
	}
	if strings.contains(url, "#") {
		return {}, invalid_error("invalid tracker url")
	}
	scheme_at := strings.index(url, "://")
	if scheme_at < 0 || !eq_ignore_case_tracker(url[:scheme_at], "udp") {
		return {}, invalid_error("invalid tracker url")
	}
	rest := url[scheme_at + 3:]
	authority_end := len(rest)
	if slash := strings.index_byte(rest, '/'); slash >= 0 && slash < authority_end {
		authority_end = slash
	}
	if quest := strings.index_byte(rest, '?'); quest >= 0 && quest < authority_end {
		authority_end = quest
	}
	authority := rest[:authority_end]
	if len(authority) == 0 || strings.contains(authority, "@") {
		return {}, invalid_error("invalid tracker url")
	}
	host, port, perr := split_host_port(authority)
	if perr.kind != .None {
		return {}, perr
	}
	if addr4, ok4 := net.parse_ip4_address(host); ok4 {
		return net.Endpoint{address = addr4, port = port}, Tracker_Error{}
	}
	if addr6, ok6 := net.parse_ip6_address(host); ok6 {
		return net.Endpoint{address = addr6, port = port}, Tracker_Error{}
	}
	hostport := strings.concatenate([]string{host, ":", port_text(u16(port))}, context.temp_allocator)
	if ep4, err4 := net.resolve_ip4(hostport); err4 == nil {
		return net.Endpoint{address = ep4.address, port = port}, Tracker_Error{}
	}
	if ep6, err6 := net.resolve_ip6(hostport); err6 == nil {
		return net.Endpoint{address = ep6.address, port = port}, Tracker_Error{}
	}
	return {}, Tracker_Error{kind = .Network, message = "no such host is known"}
}

split_host_port :: proc(authority: string) -> (string, int, Tracker_Error) {
	host := ""
	port_text_part := ""
	if strings.has_prefix(authority, "[") {
		close_at := strings.index_byte(authority, ']')
		if close_at < 0 || close_at + 1 >= len(authority) || authority[close_at + 1] != ':' {
			return "", 0, invalid_error("udp tracker requires a port")
		}
		host = authority[1:close_at]
		port_text_part = authority[close_at + 2:]
	} else {
		colon := strings.last_index_byte(authority, ':')
		if colon < 0 {
			return "", 0, invalid_error("udp tracker requires a port")
		}
		host = authority[:colon]
		port_text_part = authority[colon + 1:]
	}
	if len(host) == 0 || len(port_text_part) == 0 {
		return "", 0, invalid_error("invalid tracker url")
	}
	port_value := 0
	for c in port_text_part {
		if c < '0' || c > '9' {
			return "", 0, invalid_error("invalid tracker url")
		}
		port_value = port_value * 10 + int(c - '0')
		if port_value > 65535 {
			return "", 0, invalid_error("invalid tracker url")
		}
	}
	if port_value == 0 {
		return "", 0, invalid_error("udp tracker requires a port")
	}
	return host, port_value, Tracker_Error{}
}

eq_ignore_case_tracker :: proc "contextless" (a, b: string) -> bool {
	if len(a) != len(b) {
		return false
	}
	for i in 0 ..< len(a) {
		ca := a[i]
		cb := b[i]
		if ca >= 'A' && ca <= 'Z' {
			ca += 'a' - 'A'
		}
		if cb >= 'A' && cb <= 'Z' {
			cb += 'a' - 'A'
		}
		if ca != cb {
			return false
		}
	}
	return true
}

// udp_client_connect returns a live connection id, performing the BEP 15
// connect exchange when the cached id is missing or expired.
udp_client_connect :: proc(client: ^Udp_Client) -> (u64, Tracker_Error) {
	if client.has_connection && time.diff(time.now(), client.expires) > 0 {
		return client.connection_id, Tracker_Error{}
	}
	transaction := random_word()
	request := udp_connect_request(transaction)
	length, rerr := udp_roundtrip(client, request[:], transaction, 0, client.initial_wait)
	wait := client.initial_wait
	attempts_left := int(client.attempts) - 1
	for attempts_left > 0 && rerr.kind == .Timeout {
		wait *= 2
		length, rerr = udp_roundtrip(client, request[:], transaction, 0, wait)
		attempts_left -= 1
	}
	if rerr.kind != .None {
		return 0, rerr
	}
	connection, perr := udp_parse_connect_response(client.buffer[:length])
	if perr.kind != .None {
		return 0, perr
	}
	client.connection_id = connection
	client.has_connection = true
	client.expires = time.time_add(time.now(), UDP_CONNECTION_TTL)
	return connection, Tracker_Error{}
}

// udp_exchange sends request (patching a refreshed connection id before
// each retry, as the Rust client does) and returns the reply length.
udp_exchange :: proc(client: ^Udp_Client, request: []u8, transaction: u32, action: u32) -> (int, Tracker_Error) {
	if len(request) > UDP_EXCHANGE_MAX || len(request) < 16 {
		return 0, invalid_error("udp request is too long")
	}
	packet: [UDP_EXCHANGE_MAX]u8
	copy(packet[:], request)
	wait := client.initial_wait
	for attempt in 0 ..< int(client.attempts) {
		_ = attempt
		if !client.has_connection || time.diff(time.now(), client.expires) <= 0 {
			connection, cerr := udp_client_connect(client)
			if cerr.kind != .None {
				return 0, cerr
			}
			put_u64_be(packet[:], 0, connection)
		}
		length, rerr := udp_roundtrip(client, packet[:len(request)], transaction, action, wait)
		if rerr.kind == .None {
			return length, Tracker_Error{}
		}
		if rerr.kind != .Timeout {
			return 0, rerr
		}
		wait *= 2
	}
	return 0, Tracker_Error{kind = .Timeout, message = "timed out"}
}

// udp_roundtrip sends one packet and waits for a matching reply. A wait
// expiry comes back as a Timeout error so the caller can retry.
udp_roundtrip :: proc(client: ^Udp_Client, request: []u8, transaction: u32, action: u32, wait: time.Duration) -> (int, Tracker_Error) {
	if serr := net.set_option(client.socket, net.Socket_Option.Receive_Timeout, wait); serr != nil {
		return 0, net_wrap(net.Network_Error(serr))
	}
	sent, send_err := net.send_udp(client.socket, request, client.endpoint)
	if send_err != nil || sent != len(request) {
		err_value: net.Network_Error = nil
		if send_err != nil {
			err_value = net.Network_Error(send_err)
		}
		return 0, net_wrap(err_value)
	}
	for {
		count, _, recv_err := net.recv_udp(client.socket, client.buffer)
		if recv_err != nil {
			return 0, Tracker_Error{kind = .Timeout, message = "timed out"}
		}
		matched, herr := udp_check_header(client.buffer[:count], transaction, action, client.allocator)
		if herr.kind != .None {
			return 0, herr
		}
		if matched {
			return count, Tracker_Error{}
		}
	}
}

// udp_announce performs the connect (when needed) plus announce exchange.
udp_announce :: proc(client: ^Udp_Client, req: Announce_Request, key: u32, allocator := context.allocator) -> (Announce_Response, Tracker_Error) {
	if req.port == 0 {
		return {}, invalid_error("announce listen port must be nonzero")
	}
	connection, cerr := udp_client_connect(client)
	if cerr.kind != .None {
		return {}, cerr
	}
	transaction := random_word()
	request := udp_announce_request(connection, transaction, key, req)
	length, xerr := udp_exchange(client, request[:], transaction, 1)
	if xerr.kind != .None {
		return {}, xerr
	}
	return udp_parse_announce_response(client.buffer[:length], client.ipv6, allocator)
}

// udp_scrape performs the connect (when needed) plus scrape exchange.
udp_scrape :: proc(client: ^Udp_Client, info_hash: [20]u8) -> (Scrape_Response, Tracker_Error) {
	connection, cerr := udp_client_connect(client)
	if cerr.kind != .None {
		return {}, cerr
	}
	transaction := random_word()
	request := udp_scrape_request(connection, transaction, info_hash)
	length, xerr := udp_exchange(client, request[:], transaction, 2)
	if xerr.kind != .None {
		return {}, xerr
	}
	return udp_parse_scrape_response(client.buffer[:length])
}
