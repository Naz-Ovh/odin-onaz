// High-level blocking resolver over core:net UDP/TCP and Happy Eyeballs
// address ordering.
package dns

import "core:net"
import "core:time"

next_family_address :: proc(addresses: []net.Address, pos: ^int, want6: bool) -> (net.Address, bool) {
	for pos^ < len(addresses) {
		addr := addresses[pos^]
		pos^ += 1
		is6 := false
		#partial switch _ in addr {
		case net.IP4_Address:
			is6 = false
		case net.IP6_Address:
			is6 = true
		}
		if is6 == want6 {
			return addr, true
		}
	}
	return nil, false
}

// interleave_families writes addresses into out alternating IPv6 and IPv4,
// IPv6 first (RFC 8305 section 4), preserving each family's order. It returns
// the number of addresses written.
@(require_results)
interleave_families :: proc(addresses: []net.Address, out: []net.Address) -> int {
	written := 0
	pos6 := 0
	pos4 := 0
	for written < len(out) {
		if addr, ok := next_family_address(addresses, &pos6, true); ok {
			out[written] = addr
			written += 1
		}
		if written >= len(out) {
			break
		}
		if addr, ok := next_family_address(addresses, &pos4, false); ok {
			out[written] = addr
			written += 1
		}
	}
	return written
}

// order_addresses returns a new slice with IPv6/IPv4 interleaved, IPv6 first,
// suitable for Happy Eyeballs racing (RFC 8305 / RFC 6724 simplified).
@(require_results)
order_addresses :: proc(addresses: []net.Address, allocator := context.allocator) -> ([]net.Address, Error) {
	if len(addresses) == 0 {
		return nil, .Host_Not_Found
	}
	out, merr := make([]net.Address, len(addresses), allocator)
	if merr != nil {
		return nil, .No_Memory
	}
	written := interleave_families(addresses, out)
	return out[:written], .None
}

ensure_udp_socket :: proc(sock: ^net.UDP_Socket, have: ^bool, family: net.Address_Family) -> bool {
	if have^ {
		return true
	}
	created, serr := net.make_unbound_udp_socket(family)
	if serr != nil {
		return false
	}
	sock^ = created
	have^ = true
	return true
}

recv_exact_tcp :: proc(sock: net.TCP_Socket, buf: []u8) -> bool {
	got := 0
	for got < len(buf) {
		n, rerr := net.recv_tcp(sock, buf[got:])
		if rerr != nil || n <= 0 {
			return false
		}
		got += n
	}
	return true
}

tcp_exchange :: proc(
	server: net.Endpoint,
	packet: []u8,
	timeout: time.Duration,
	reply_buf: []u8,
) -> (n: int, ok: bool) {
	if len(packet) <= 0 || len(packet) > 0xffff || len(reply_buf) < 2 {
		return 0, false
	}
	sock, derr := net.dial_tcp_from_endpoint(server)
	if derr != nil {
		return 0, false
	}
	defer net.close(sock)
	_ = net.set_option(sock, .Receive_Timeout, timeout)
	_ = net.set_option(sock, .Send_Timeout, timeout)
	frame: [MAX_QUERY_PACKET + 2]u8
	write_u16(frame[:], 0, u16(len(packet)))
	copy(frame[2:2 + len(packet)], packet)
	sent, serr := net.send_tcp(sock, frame[:2 + len(packet)])
	if serr != nil || sent != 2 + len(packet) {
		return 0, false
	}
	prefix: [2]u8
	if !recv_exact_tcp(sock, prefix[:]) {
		return 0, false
	}
	dns_len := int((u16(prefix[0]) << 8) | u16(prefix[1]))
	if dns_len == 0 || dns_len > len(reply_buf) {
		return 0, false
	}
	if !recv_exact_tcp(sock, reply_buf[:dns_len]) {
		return 0, false
	}
	return dns_len, true
}

query_earliest_deadline :: proc(q: ^Query) -> (deadline: time.Tick, has: bool) {
	now := time.tick_now()
	min_remaining: time.Duration = 0
	for i in 0 ..< 2 {
		req := q.requests[i]
		if req.phase != .Awaiting {
			continue
		}
		remaining := time.tick_diff(now, req.deadline)
		if !has || remaining < min_remaining {
			has = true
			min_remaining = remaining
			deadline = req.deadline
		}
	}
	return deadline, has
}

udp_socket_for_server :: proc(
	server: net.Endpoint,
	udp4: ^net.UDP_Socket,
	have4: ^bool,
	udp6: ^net.UDP_Socket,
	have6: ^bool,
) -> (sock: net.UDP_Socket, ok: bool) {
	#partial switch _ in server.address {
	case net.IP4_Address:
		if !ensure_udp_socket(udp4, have4, .IP4) {
			return {}, false
		}
		return udp4^, true
	case net.IP6_Address:
		if !ensure_udp_socket(udp6, have6, .IP6) {
			return {}, false
		}
		return udp6^, true
	}
	return {}, false
}

resolve_active_sockets :: proc(q: ^Query) -> (use4: bool, use6: bool) {
	for i in 0 ..< 2 {
		req := q.requests[i]
		if req.phase != .Awaiting || req.transport != .UDP {
			continue
		}
		if req.server_index < 0 || req.server_index >= len(q.conf.nameservers) {
			continue
		}
		#partial switch _ in q.conf.nameservers[req.server_index].address {
		case net.IP4_Address:
			use4 = true
		case net.IP6_Address:
			use6 = true
		}
	}
	return use4, use6
}

wait_udp_reply :: proc(
	q: ^Query,
	udp4: net.UDP_Socket,
	have4: bool,
	udp6: net.UDP_Socket,
	have6: bool,
	reply_buf: []u8,
	deadline: time.Tick,
) {
	use4, use6 := resolve_active_sockets(q)
	if use4 && !have4 {
		use4 = false
	}
	if use6 && !have6 {
		use6 = false
	}
	if !use4 && !use6 {
		return
	}
	now := time.tick_now()
	remaining := time.tick_diff(now, deadline)
	if remaining <= 0 {
		_ = query_on_timeout(q)
		return
	}
	slice := remaining
	if use4 && use6 && slice > 20 * time.Millisecond {
		slice = 20 * time.Millisecond
	}
	if use4 {
		_ = net.set_option(udp4, .Receive_Timeout, slice)
		n, _, rerr := net.recv_udp(udp4, reply_buf)
		if rerr == nil && n > 0 {
			_, _ = query_on_reply(q, reply_buf[:n])
			return
		}
	}
	if use6 {
		_ = net.set_option(udp6, .Receive_Timeout, slice)
		n, _, rerr := net.recv_udp(udp6, reply_buf)
		if rerr == nil && n > 0 {
			_, _ = query_on_reply(q, reply_buf[:n])
			return
		}
	}
	now2 := time.tick_now()
	if time.tick_diff(now2, deadline) <= 0 {
		_ = query_on_timeout(q)
	}
}

resolve_network :: proc(host: string, conf: ^Config, allocator := context.allocator) -> (records: []Answer_Record, err: Error) {
	q: Query
	_ = query_begin(&q, host, FAMILY_BOTH, conf)
	if q.err != .None {
		return nil, q.err
	}
	udp4: net.UDP_Socket
	udp6: net.UDP_Socket
	have4 := false
	have6 := false
	defer if have4 {
		net.close(udp4)
	}
	defer if have6 {
		net.close(udp6)
	}
	udp_buf: [4096]u8
	tcp_buf: [65535]u8
	for !q.terminal {
		for {
			server, packet, transport, _ := query_next_send(&q)
			if len(packet) == 0 {
				break
			}
			if transport == .UDP {
				sock, ok := udp_socket_for_server(server, &udp4, &have4, &udp6, &have6)
				if !ok {
					_ = query_on_timeout(&q)
					continue
				}
				if _, serr := net.send_udp(sock, packet, server); serr != nil {
					_ = query_on_timeout(&q)
				}
			} else {
				n, ok := tcp_exchange(server, packet, q.timeout, tcp_buf[:])
				if !ok {
					_ = query_on_timeout(&q)
				} else {
					_, _ = query_on_reply(&q, tcp_buf[:n])
				}
			}
		}
		if q.terminal {
			break
		}
		deadline, has := query_earliest_deadline(&q)
		if !has {
			_ = query_on_timeout(&q)
			continue
		}
		wait_udp_reply(&q, udp4, have4, udp6, have6, udp_buf[:], deadline)
	}
	if q.status != .Answered {
		if q.err != .None {
			return nil, q.err
		}
		return nil, .Server_Failure
	}
	out, merr := make([]Answer_Record, q.answer_count, allocator)
	if merr != nil {
		return nil, .No_Memory
	}
	copy(out, q.answers[:q.answer_count])
	return out, .None
}

resolve_literal :: proc(host: string, allocator := context.allocator) -> (addrs: []net.Address, handled: bool, err: Error) {
	literal := net.parse_address(host)
	if literal == nil {
		return nil, false, .None
	}
	out, merr := make([]net.Address, 1, allocator)
	if merr != nil {
		return nil, true, .No_Memory
	}
	out[0] = literal
	return out, true, .None
}

resolve_hosts_shortcut :: proc(host: string, allocator := context.allocator) -> (addrs: []net.Address, handled: bool, err: Error) {
	hosts, herr := load_hosts(allocator)
	if herr != .None {
		return nil, false, .None
	}
	found, lerr := hosts_lookup(hosts, host, FAMILY_BOTH, allocator)
	hosts_destroy(hosts, allocator)
	if lerr == .Host_Not_Found {
		return nil, false, .None
	}
	if lerr != .None {
		return nil, true, lerr
	}
	ordered, oerr := order_addresses(found, allocator)
	delete(found, allocator)
	if oerr != .None {
		return nil, true, oerr
	}
	return ordered, true, .None
}

resolve_via_conf :: proc(host: string, conf: ^Config, allocator := context.allocator) -> ([]net.Address, Error) {
	records, rerr := resolve_network(host, conf, allocator)
	if rerr != .None {
		return nil, rerr
	}
	defer delete(records, allocator)
	addresses, aerr := make([]net.Address, len(records), allocator)
	if aerr != nil {
		return nil, .No_Memory
	}
	defer delete(addresses, allocator)
	for rec, i in records {
		addresses[i] = rec.address
	}
	return order_addresses(addresses, allocator)
}

// resolve_with_config is the blocking resolver with a caller-provided Config.
// It shares the literal and hosts-file short-circuits with resolve.
@(require_results)
resolve_with_config :: proc(host: string, conf: ^Config, allocator := context.allocator) -> ([]net.Address, Error) {
	if len(host) == 0 {
		return nil, .Invalid_Name
	}
	if addrs, handled, err := resolve_literal(host, allocator); handled {
		return addrs, err
	}
	if addrs, handled, err := resolve_hosts_shortcut(host, allocator); handled {
		return addrs, err
	}
	if conf == nil {
		return nil, .Invalid_Config
	}
	return resolve_via_conf(host, conf, allocator)
}

// resolve is a simple blocking resolver: IP literals and hosts-file entries
// short-circuit the network; otherwise it loads the system config and drives
// the Query state machine over core:net UDP with TCP fallback. Returned
// addresses are interleaved IPv6 first for Happy Eyeballs and allocated with
// allocator.
@(require_results)
resolve :: proc(host: string, allocator := context.allocator) -> ([]net.Address, Error) {
	if len(host) == 0 {
		return nil, .Invalid_Name
	}
	if addrs, handled, err := resolve_literal(host, allocator); handled {
		return addrs, err
	}
	if addrs, handled, err := resolve_hosts_shortcut(host, allocator); handled {
		return addrs, err
	}
	conf, cerr := load_config(allocator)
	if cerr != .None {
		return nil, cerr
	}
	defer config_destroy(&conf, allocator)
	return resolve_via_conf(host, &conf, allocator)
}
