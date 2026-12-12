#+build darwin
package netdial

// Timed TCP connect for macOS: a non-blocking connect waited on
// with poll(2) until the deadline, then the SO_ERROR verdict.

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

@(require_results)
dial_tcp_timed :: proc(endpoint: net.Endpoint, timeout: time.Duration) -> (socket: net.TCP_Socket, err: Dial_Error) {
	if !endpoint_valid(endpoint) {
		return {}, .Invalid
	}
	sock_any, cerr := net.create_socket(net.family_from_endpoint(endpoint), .TCP)
	if cerr != nil {
		return {}, .Io
	}
	tcp := sock_any.(net.TCP_Socket)
	_ = net.set_option(tcp, .Reuse_Address, true)
	fd := posix.FD(tcp)
	if berr := net.set_blocking(tcp, false); berr != nil {
		net.close(tcp)
		return {}, .Io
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
		return {}, .Invalid
	}
	connected := false
	if posix.connect(fd, cast(^posix.sockaddr)(&addr_storage), addr_len) != .OK {
		if posix.errno() == .EINPROGRESS {
			// Wait below.
		} else {
			net.close(tcp)
			return {}, dial_posix_error(posix.errno())
		}
	} else {
		connected = true
	}
	if !connected {
		ms_total := i64(timeout / time.Millisecond)
		if ms_total < 0 {
			ms_total = 0
		}
		if ms_total > i64(max(i32)) {
			ms_total = i64(max(i32))
		}
		ms := i32(ms_total)
		pfd := posix.pollfd{fd = fd, events = {.OUT}}
		ready := posix.poll(cast([^]posix.pollfd)(&pfd), 1, c.int(ms))
		if ready < 0 {
			net.close(tcp)
			return {}, dial_posix_error(posix.errno())
		}
		if ready == 0 {
			net.close(tcp)
			return {}, .Timed_Out
		}
		so_err: posix.Errno
		so_len := posix.socklen_t(size_of(so_err))
		if posix.getsockopt(fd, posix.SOL_SOCKET, .ERROR, &so_err, &so_len) != .OK {
			net.close(tcp)
			return {}, dial_posix_error(posix.errno())
		}
		if so_err != .NONE {
			net.close(tcp)
			return {}, dial_posix_error(so_err)
		}
	}
	if berr := net.set_blocking(tcp, true); berr != nil {
		net.close(tcp)
		return {}, .Io
	}
	if nerr := net.set_option(tcp, .TCP_Nodelay, true); nerr != nil {
		net.close(tcp)
		return {}, .Io
	}
	return tcp, .None
}
