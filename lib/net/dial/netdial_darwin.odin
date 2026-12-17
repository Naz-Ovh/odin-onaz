#+build darwin
package dial

// Per-OS connect primitives for macOS (see netdial.odin for the
// contract): a non-blocking connect started by dial_begin, waited
// on with poll(2) by dial_wait_any, and given its SO_ERROR verdict
// by dial_finish.

import "core:c"
import "core:net"
import "core:sys/posix"
import "core:time"

dial_posix_error :: proc "contextless" (errno: posix.Errno) -> Dial_Error {
	#partial switch errno {
	case .ETIMEDOUT:
		return .Timed_Out
	case .ECONNREFUSED:
		return .Refused
	case .EHOSTUNREACH:
		return .Unreachable
	case .ENETUNREACH, .ENETDOWN:
		return .Unreachable
	case:
		return .Io
	}
}

timeout_ms :: proc "contextless" (timeout: time.Duration) -> c.int {
	ms_total := i64(timeout / time.Millisecond)
	if ms_total < 0 {
		ms_total = 0
	}
	if ms_total > i64(max(i32)) {
		ms_total = i64(max(i32))
	}
	return c.int(ms_total)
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
	fd := posix.FD(tcp)
	if berr := net.set_blocking(tcp, false); berr != nil {
		net.close(tcp)
		return {}, false, .Io
	}
	addr_len: posix.socklen_t
	addr_storage: posix.sockaddr_storage
	switch address in endpoint.address {
	case net.IP4_Address:
		(^posix.sockaddr_in)(&addr_storage)^ = posix.sockaddr_in{
			sin_len = u8(size_of(posix.sockaddr_in)),
			sin_family = posix.sa_family_t(posix.AF_INET),
			sin_port = u16be(u16(endpoint.port)),
			sin_addr = {s_addr = transmute(posix.in_addr_t)([4]u8)(address)},
		}
		addr_len = posix.socklen_t(size_of(posix.sockaddr_in))
	case net.IP6_Address:
		(^posix.sockaddr_in6)(&addr_storage)^ = posix.sockaddr_in6{
			sin6_len = u8(size_of(posix.sockaddr_in6)),
			sin6_family = posix.sa_family_t(posix.AF_INET6),
			sin6_port = u16be(u16(endpoint.port)),
			sin6_addr = {s6_addr = transmute([16]u8)address},
		}
		addr_len = posix.socklen_t(size_of(posix.sockaddr_in6))
	case:
		net.close(tcp)
		return {}, false, .Invalid
	}
	if posix.connect(fd, cast(^posix.sockaddr)(&addr_storage), addr_len) != .OK {
		if posix.errno() == .EINPROGRESS {
			return tcp, true, .None
		}
		net.close(tcp)
		return {}, false, dial_posix_error(posix.errno())
	}
	if ferr := finalize_socket(tcp); ferr != .None {
		net.close(tcp)
		return {}, false, ferr
	}
	return tcp, false, .None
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
	pfds: [MAX_RACE_ENDPOINTS]posix.pollfd
	for {
		for i in 0 ..< n {
			pfds[i] = posix.pollfd{fd = posix.FD(socks[i]), events = {.OUT}}
		}
		remaining := time.tick_diff(time.tick_now(), deadline)
		if remaining < 0 {
			remaining = 0
		}
		ready_count := posix.poll(cast([^]posix.pollfd)(&pfds[0]), posix.nfds_t(n), timeout_ms(remaining))
		if ready_count < 0 {
			perr := posix.errno()
			if perr == .EINTR && time.tick_diff(time.tick_now(), deadline) > 0 {
				continue
			}
			return -1, false, dial_posix_error(perr)
		}
		if ready_count == 0 {
			return -1, false, .None
		}
		for i in 0 ..< n {
			revents := pfds[i].revents
			if .OUT in revents || .ERR in revents || .HUP in revents || .NVAL in revents {
				return i, true, .None
			}
		}
		return -1, false, .None
	}
}

@(require_results)
dial_finish :: proc(socket: net.TCP_Socket) -> Dial_Error {
	fd := posix.FD(socket)
	so_err: posix.Errno
	so_len := posix.socklen_t(size_of(so_err))
	if posix.getsockopt(fd, posix.SOL_SOCKET, .ERROR, &so_err, &so_len) != .OK {
		return dial_posix_error(posix.errno())
	}
	if so_err != .NONE {
		return dial_posix_error(so_err)
	}
	return finalize_socket(socket)
}
