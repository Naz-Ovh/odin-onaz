package http

// macOS checkout health probe: poll(2) with a zero timeout (one cheap
// syscall on the live idle path) plus a PEEK recv only when readable.
// Readable with 0 bytes is a peer close; readable with bytes is
// desync (or a TLS close_notify/frame); not readable is alive.

import "core:c"
import "core:net"
import "core:sys/posix"

@(private)
pool_probe_tcp :: proc(tcp: net.TCP_Socket) -> pool_probe_result {
	fd := posix.FD(tcp)
	pfd := posix.pollfd{fd = fd, events = {.IN}}
	res := posix.poll(&pfd, 1, 0)
	if res < 0 {
		if posix.errno() == .EINTR {
			return .Alive
		}
		return .Closed
	}
	if res == 0 {
		return .Alive
	}
	if .NVAL in pfd.revents {
		return .Closed
	}
	buf: [1]u8
	n := posix.recv(fd, raw_data(buf[:]), c.size_t(len(buf)), {.PEEK})
	if n > 0 {
		return .Data
	}
	if n == 0 {
		return .Closed
	}
	#partial switch posix.errno() {
	case .EAGAIN, .EINTR:
		return .Alive
	case:
		return .Closed
	}
}
