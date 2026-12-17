package http

// Windows checkout health probe: WSAPoll with a zero timeout (one
// cheap syscall on the live idle path) plus a MSG_PEEK recv only when
// readable. Readable with 0 bytes is a peer close; readable with
// bytes is desync (or a TLS close_notify/frame); not readable is
// alive.

import "core:c"
import "core:net"
import win "core:sys/windows"

@(private)
pool_probe_tcp :: proc(tcp: net.TCP_Socket) -> pool_probe_result {
	sock := win.SOCKET(tcp)
	pfd := win.WSA_POLLFD{fd = sock, events = c.short(win.POLLIN)}
	res := win.WSAPoll(&pfd, 1, 0)
	if res < 0 {
		return .Closed
	}
	if res == 0 {
		return .Alive
	}
	buf: [1]u8
	n := win.recv(sock, raw_data(buf[:]), c.int(len(buf)), win.MSG_PEEK)
	if n > 0 {
		return .Data
	}
	if n == 0 {
		return .Closed
	}
	if win.WSAGetLastError() == win.WSAEWOULDBLOCK {
		return .Alive
	}
	return .Closed
}
