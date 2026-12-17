#+build linux
package dial

// Per-OS connect primitives for Linux (see netdial.odin for the
// contract): a non-blocking connect started by dial_begin, waited
// on with poll(2) by dial_wait_any, and given its SO_ERROR verdict
// by dial_finish.

import "core:net"
import "core:sys/linux"
import "core:time"

dial_errno_error :: proc "contextless" (errno: linux.Errno) -> Dial_Error {
	#partial switch errno {
	case .ETIMEDOUT:
		return .Timed_Out
	case .ECONNREFUSED:
		return .Refused
	case .EHOSTUNREACH, .ENETUNREACH, .ENETDOWN:
		return .Unreachable
	case:
		return .Io
	}
}

timeout_ms :: proc "contextless" (timeout: time.Duration) -> i32 {
	ms_total := i64(timeout / time.Millisecond)
	if ms_total < 0 {
		ms_total = 0
	}
	if ms_total > i64(max(i32)) {
		ms_total = i64(max(i32))
	}
	return i32(ms_total)
}

finalize_socket :: proc(tcp: net.TCP_Socket) -> Dial_Error {
	if berr := net.set_blocking(tcp, true); berr != nil {
		return .Io
	}
	if nerr := net.set_option(tcp, .TCP_Nodelay, true); nerr != nil {
		return .Io
	}
	return .None
}

@(require_results)
dial_begin :: proc(endpoint: net.Endpoint) -> (socket: net.TCP_Socket, pending: bool, err: Dial_Error) {
	if !endpoint_valid(endpoint) {
		return {}, false, .Invalid
	}
	sock_any, cerr := net.create_socket(net.family_from_endpoint(endpoint), .TCP)
	if cerr != nil {
		return {}, false, .Io
	}
	tcp := sock_any.(net.TCP_Socket)
	_ = net.set_option(tcp, .Reuse_Address, true)
	fd := linux.Fd(tcp)
	if berr := net.set_blocking(tcp, false); berr != nil {
		net.close(tcp)
		return {}, false, .Io
	}
	addr: linux.Sock_Addr_Any
	switch address in endpoint.address {
	case net.IP4_Address:
		addr.ipv4 = {
			sin_family = .INET,
			sin_port = u16be(u16(endpoint.port)),
			sin_addr = ([4]u8)(address),
		}
	case net.IP6_Address:
		addr.ipv6 = {
			sin6_family = .INET6,
			sin6_port = u16be(u16(endpoint.port)),
			sin6_addr = transmute([16]u8)address,
		}
	case:
		net.close(tcp)
		return {}, false, .Invalid
	}
	cerr_no := linux.connect(fd, &addr)
	if cerr_no == .NONE {
		if ferr := finalize_socket(tcp); ferr != .None {
			net.close(tcp)
			return {}, false, ferr
		}
		return tcp, false, .None
	}
	if cerr_no != .EINPROGRESS {
		net.close(tcp)
		return {}, false, dial_errno_error(cerr_no)
	}
	return tcp, true, .None
}

@(require_results)
dial_wait_any :: proc(socks: []net.TCP_Socket, timeout: time.Duration) -> (index: int, ready: bool, err: Dial_Error) {
	n := min(len(socks), MAX_RACE_ENDPOINTS)
	if n == 0 {
		return -1, false, .None
	}
	budget := timeout
	if budget < 0 {
		budget = 0
	}
	deadline := time.tick_add(time.tick_now(), budget)
	fds: [MAX_RACE_ENDPOINTS]linux.Poll_Fd
	for {
		for i in 0 ..< n {
			fds[i] = linux.Poll_Fd{fd = linux.Fd(socks[i]), events = {.OUT}}
		}
		remaining := time.tick_diff(time.tick_now(), deadline)
		if remaining < 0 {
			remaining = 0
		}
		count, perr := linux.poll(fds[:n], timeout_ms(remaining))
		if perr == .EINTR {
			if time.tick_diff(time.tick_now(), deadline) <= 0 {
				return -1, false, .None
			}
			continue
		}
		if perr != .NONE {
			return -1, false, dial_errno_error(perr)
		}
		if count == 0 {
			return -1, false, .None
		}
		for i in 0 ..< n {
			revents := fds[i].revents
			if .OUT in revents || .ERR in revents || .HUP in revents || .NVAL in revents {
				return i, true, .None
			}
		}
		return -1, false, .None
	}
}

@(require_results)
dial_finish :: proc(socket: net.TCP_Socket) -> Dial_Error {
	fd := linux.Fd(socket)
	so_err: i32
	_, gerr := linux.getsockopt_base(fd, int(linux.Socket_API_Level.SOCKET), .ERROR, &so_err)
	if gerr != .NONE {
		return dial_errno_error(gerr)
	}
	if so_err != 0 {
		return dial_errno_error(linux.Errno(so_err))
	}
	return finalize_socket(socket)
}
