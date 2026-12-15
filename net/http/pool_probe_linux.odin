package http

// Linux checkout health probe: one non-blocking MSG_PEEK|MSG_DONTWAIT
// recv on the raw TCP socket. No data ready answers EAGAIN/EWOULDBLOCK
// (alive); 0 bytes or a connection error means the peer closed;
// any byte pending means desync (or a TLS close_notify/frame).

import "core:net"
import "core:sys/linux"

@(private)
pool_probe_tcp :: proc(tcp: net.TCP_Socket) -> pool_probe_result {
	buf: [1]u8
	n, err := linux.recv(linux.Fd(tcp), buf[:], {.PEEK, .DONTWAIT})
	if n > 0 {
		return .Data
	}
	if n == 0 && err == .NONE {
		return .Closed
	}
	#partial switch err {
	case .EAGAIN, .EINTR:
		return .Alive
	case:
		return .Closed
	}
}
