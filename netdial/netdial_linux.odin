#+build linux
package netdial

// Timed TCP connect for Linux: a non-blocking connect waited on
// with poll(2) until the deadline, then the SO_ERROR verdict.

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
	fd := linux.Fd(tcp)
	if berr := net.set_blocking(tcp, false); berr != nil {
		net.close(tcp)
		return {}, .Io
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
		return {}, .Invalid
	}
	connected := false
	cerr_no := linux.connect(fd, &addr)
	if cerr_no == .NONE {
		connected = true
	} else if cerr_no != .EINPROGRESS {
		net.close(tcp)
		return {}, dial_errno_error(cerr_no)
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
		fds := [1]linux.Poll_Fd{{fd = fd, events = {.OUT}}}
		ready, perr := linux.poll(fds[:], ms)
		if perr != .NONE {
			net.close(tcp)
			return {}, dial_errno_error(perr)
		}
		if ready == 0 {
			net.close(tcp)
			return {}, .Timed_Out
		}
		so_err: i32
		_, gerr := linux.getsockopt_base(fd, int(linux.Socket_API_Level.SOCKET), .ERROR, &so_err)
		if gerr != .NONE {
			net.close(tcp)
			return {}, dial_errno_error(gerr)
		}
		if so_err != 0 {
			net.close(tcp)
			return {}, dial_errno_error(linux.Errno(so_err))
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
