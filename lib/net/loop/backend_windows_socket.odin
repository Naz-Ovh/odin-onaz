#+build windows
#+private package
package loop

import "core:io"
import "core:net"
import "core:os"
import win "core:sys/windows"

@(require_results)
win_configure :: proc(sock: win.SOCKET) -> Error {
	on: u32 = 1
	// The ioctl command is the same 32 bits declared unsigned in FIONBIO
	// and signed in ioctlsocket. Neither representation contains a pointer.
	if win.ioctlsocket(sock, transmute(i32)win.FIONBIO, &on) != 0 ||
	   win.setsockopt(sock, win.IPPROTO_TCP, win.TCP_NODELAY, &on, size_of(on)) != 0 {
		return .System
	}
	return .None
}

@(require_results)
backend_tcp :: proc(ep: net.Endpoint, listening, reuse: bool) -> (fd: FD, err: Error) {
	addr: Win_Address
	n: i32
	// start checked the port. The IP arrays and native address fields are
	// identical 4/16-byte network-order values, copied without aliasing.
	switch ip in ep.address {
	case net.IP4_Address:
		addr.v4 = {
			sin_family = u16(win.AF_INET), sin_port = u16be(ep.port),
			sin_addr = transmute(win.in_addr)ip,
		}
		n = size_of(addr.v4)
	case net.IP6_Address:
		addr.v6 = {
			sin6_family = u16(win.AF_INET6), sin6_port = u16be(ep.port),
			sin6_addr = transmute(win.in6_addr)ip,
		}
		n = size_of(addr.v6)
	case:
		return {}, .Invalid
	}
	flags :: win.WSA_FLAG_OVERLAPPED | win.WSA_FLAG_NO_HANDLE_INHERIT
	sock := win.WSASocketW(i32(addr.storage.ss_family), win.SOCK_STREAM, win.IPPROTO_TCP, nil, 0, flags)
	if sock == win.INVALID_SOCKET {
		if win.WSAGetLastError() == win.WSAEACCES {
			return {}, .Permission_Denied
		}
		return {}, .System
	}
	defer if err != .None {
		_ = win.closesocket(sock)
	}
	if e := win_configure(sock); e != .None {
		return {}, e
	}
	if listening {
		// Windows SO_REUSEADDR permits another process to hijack a bind.
		// Keep exclusive ownership even when portable callers request reuse.
		// An IPv6 listener also takes IPv4 clients; Windows defaults to IPv6 only.
		if i32(addr.storage.ss_family) == i32(win.AF_INET6) {
			off: i32
			if win.setsockopt(sock, win.IPPROTO_IPV6, win.IPV6_V6ONLY, &off, size_of(off)) != 0 {
				return {}, .System
			}
		}
		one: i32 = 1
		if win.setsockopt(sock, win.SOL_SOCKET, win.SO_EXCLUSIVEADDRUSE, &one, size_of(one)) != 0 ||
		   win.bind(sock, &addr.storage, n) != 0 || win.listen(sock, 4096) != 0 {
			return {}, .System
		}
	} else if win.connect(sock, &addr.storage, n) != 0 {
		switch win.WSAGetLastError() {
		case win.WSAEWOULDBLOCK, win.WSAEINPROGRESS, win.WSAEALREADY:
			// AFD_SEND or AFD_CONNECT_FAIL will drive the SO_ERROR check.
		case:
			return {}, .System
		}
	}
	return FD{sock = sock}, .None
}

@(require_results)
backend_unix :: proc(path: string, listening: bool) -> (fd: FD, err: Error) {
	_ = path
	_ = listening
	return {}, .Unsupported
}

@(require_results)
backend_unix_open :: proc(u: ^Unix_Listener, mode: os.Permissions) -> Error {
	_, _ = u, mode
	return .Unsupported
}

@(require_results)
backend_unix_unlink :: proc(u: ^Unix_Listener) -> Error {
	_ = u
	return .Unsupported
}

@(require_results)
backend_share :: proc(fd: FD) -> (FD, Error) {
	_ = fd
	return {}, .Unsupported
}

@(require_results)
backend_exclusive :: proc(l: ^Loop, s: Socket, p: ^Slot) -> Error {
	_, _, _ = l, s, p
	return .Unsupported
}

backend_unwatch :: proc(l: ^Loop, p: ^Slot) {
	_, _ = l, p
}

@(require_results)
backend_port :: proc(fd: FD) -> (int, Error) {
	addr: Win_Address
	n: i32 = size_of(addr)
	if win.getsockname(fd.sock, &addr.storage, &n) == 0 {
		switch addr.storage.ss_family {
		case u16(win.AF_INET):
			if n == size_of(addr.v4) {
				return int(addr.v4.sin_port), .None
			}
		case u16(win.AF_INET6):
			if n == size_of(addr.v6) {
				return int(addr.v6.sin6_port), .None
			}
		}
	}
	return 0, .System
}

// backend_peer reads the remote address of a socket: 4 or 16 bytes in network order.
@(require_results)
backend_peer :: proc(fd: FD, raw: ^[16]u8) -> (Peer_Family, Error) {
	addr: Win_Address
	n: i32 = size_of(addr)
	if win.getpeername(fd.sock, &addr.storage, &n) != 0 {
		return .Other, .System
	}
	switch addr.storage.ss_family {
	case u16(win.AF_INET):
		s_addr := transmute([4]u8)addr.v4.sin_addr.s_addr
		copy(raw[:], s_addr[:])
		return .Ip4, .None
	case u16(win.AF_INET6):
		raw^ = addr.v6.sin6_addr.s6_addr
		return .Ip6, .None
	}
	return .Other, .None
}

@(require_results)
backend_connected :: proc(fd: FD) -> bool {
	return win_socket_error(fd.sock)
}

@(require_results)
backend_accept :: proc(fd: FD) -> (FD, Accept_Result, Error) {
	for {
		sock := win.accept(fd.sock, nil, nil)
		if sock != win.INVALID_SOCKET {
			if e := win_configure(sock); e != .None {
				_ = win.closesocket(sock)
				return {}, .Empty, e
			}
			return FD{sock = sock}, .Taken, .None
		}
		switch win.WSAGetLastError() {
		case win.WSAEINTR, win.WSAECONNRESET, win.WSAECONNABORTED:
			continue
		case win.WSAEWOULDBLOCK:
			return {}, .Empty, .None
		// No socket handle or buffer space left. The connection still waits in the queue.
		case win.WSAEMFILE, win.WSAENOBUFS:
			return {}, .Short, .None
		case:
			return {}, .Empty, .System
		}
	}
}

@(require_results)
backend_recv :: proc(fd: FD, data: []u8) -> (int, Error) {
	for {
		n := win.recv(fd.sock, raw_data(data), i32(min(len(data), int(max(i32)))), 0)
		if n >= 0 {
			return int(n), .None
		}
		switch win.WSAGetLastError() {
		case win.WSAEINTR:
			continue
		case win.WSAEWOULDBLOCK:
			return -1, .None
		case:
			return 0, .System
		}
	}
}

@(require_results)
backend_send :: proc(p: ^Slot, data: []u8, more: bool, prefix: []u8 = nil) -> (int, Error) {
	// No MSG_MORE. Flush the cork and optional body in a single WSASend.
	return win_send(p.fd.sock, prefix, data)
}

@(require_results)
backend_shutdown :: proc(fd: FD) -> Error {
	if win.shutdown(fd.sock, win.SD_SEND) != 0 {
		if win.WSAGetLastError() == win.WSAEACCES {
			return .Permission_Denied
		}
		return .System
	}
	return .None
}

// Windows has no portable sendfile path here. A fixed stack buffer copies
// file bytes through the loop writer with zero heap allocation and constant
// memory, preserving backpressure and partial-offset semantics.
@(require_results)
backend_sendfile :: proc(l: ^Loop, s: Socket, p: ^Slot, file: ^os.File, offset: ^i64, count: int) -> (int, Error) {
	_ = p
	if l == nil || file == nil || offset == nil || offset^ < 0 || count <= 0 {
		return 0, .Invalid
	}
	buf: [64 * 1024]u8 = ---
	take := min(count, len(buf))
	n, rerr := os.read_at(file, buf[:take], offset^)
	if n <= 0 {
		if rerr == nil || rerr == io.Error.EOF {
			return 0, .None
		}
		return 0, .System
	}
	if rerr != nil && rerr != io.Error.EOF {
		return 0, .System
	}
	written, werr := write(l, s, buf[:n])
	if written < 0 {
		written = 0
	}
	if written > n {
		written = n
	}
	offset^ += i64(written)
	if werr == .Backpressure {
		return written, .Backpressure
	}
	if werr != .None {
		return written, werr
	}
	return written, .None
}

@(require_results)
backend_set_tcp_cork :: proc(p: ^Slot, enabled: bool) -> Error {
	_ = p
	_ = enabled
	return .None
}

// Winsock lacks socketpair. Establish a private TCP pair on an ephemeral
// loopback port, checking the peer before either socket enters the loop.
@(require_results)
backend_pair :: proc() -> (pair: [2]FD, err: Error) {
	ep := net.Endpoint{address = net.IP4_Loopback}
	listener := backend_tcp(ep, true, false) or_return
	defer backend_close(listener)
	ep.port = backend_port(listener) or_return
	client := backend_tcp(ep, false, false) or_return
	defer if err != .None {
		backend_close(client)
	}
	// Only pair construction is synchronous. Bound this one setup wait and
	// keep the listener, client and accepted socket nonblocking throughout.
	ready := win.WSA_POLLFD{fd = listener.sock, events = win.POLLRDNORM}
	if win.WSAPoll(&ready, 1, 5000) != 1 || ready.revents & win.POLLRDNORM == 0 {
		return {}, .System
	}
	peer, got := backend_accept(listener) or_return
	if got != .Taken {
		return {}, .System
	}
	defer if err != .None {
		backend_close(peer)
	}
	local, remote: Win_Address
	n, m := i32(size_of(local)), i32(size_of(remote))
	if win.getsockname(client.sock, &local.storage, &n) != 0 ||
	   win.getpeername(peer.sock, &remote.storage, &m) != 0 ||
	   n != size_of(local.v4) || m != n || local.v4.sin_addr != remote.v4.sin_addr ||
	   local.v4.sin_port != remote.v4.sin_port || !backend_connected(client) {
		return {}, .System
	}
	return {client, peer}, .None
}
