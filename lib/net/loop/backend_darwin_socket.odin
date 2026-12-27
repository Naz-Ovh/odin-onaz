#+build darwin
package loop

import "core:c"
import "core:net"
import "core:os"
import "core:sys/posix"

// Darwin has no accept4 or SOCK_NONBLOCK/SOCK_CLOEXEC flags. Set both on every
// descriptor and suppress SIGPIPE per socket with SO_NOSIGPIPE.
@(private = "file", require_results)
set_flags :: proc(fd: posix.FD) -> Error {
	flags := posix.fcntl(fd, .GETFL, 0)
	if flags < 0 {
		return .System
	}
	bits := transmute(posix.O_Flags)flags
	bits += {.NONBLOCK}
	if posix.fcntl(fd, .SETFL, bits) < 0 {
		return .System
	}
	if posix.fcntl(fd, .SETFD, c.int(posix.FD_CLOEXEC)) < 0 {
		return .System
	}
	return .None
}

@(private = "file", require_results)
configure_socket :: proc(fd: posix.FD) -> Error {
	set_flags(fd) or_return
	setsockopt_int(fd, posix.SOL_SOCKET, SO_NOSIGPIPE, 1) or_return
	return .None
}

@(private = "package", require_results)
backend_tcp :: proc(ep: net.Endpoint, listening, reuse: bool) -> (fd: FD, err: Error) {
	addr: posix.sockaddr_storage
	addr_len: posix.socklen_t
	family: posix.AF
	switch ip in ep.address {
	case net.IP4_Address:
		v4 := cast(^posix.sockaddr_in)&addr
		v4^ = posix.sockaddr_in{
			sin_len    = size_of(posix.sockaddr_in),
			sin_family = .INET,
			sin_port   = u16be(ep.port),
			sin_addr   = transmute(posix.in_addr)ip,
		}
		addr_len = posix.socklen_t(size_of(posix.sockaddr_in))
		family = .INET
	case net.IP6_Address:
		v6 := cast(^posix.sockaddr_in6)&addr
		v6^ = posix.sockaddr_in6{
			sin6_len    = size_of(posix.sockaddr_in6),
			sin6_family = .INET6,
			sin6_port   = u16be(ep.port),
			sin6_addr   = transmute(posix.in6_addr)ip,
		}
		addr_len = posix.socklen_t(size_of(posix.sockaddr_in6))
		family = .INET6
	case:
		return {}, .Invalid
	}
	sock := posix.socket(family, .STREAM, .TCP)
	if sock < 0 {
		e := posix.errno()
		if e == .EPERM || e == .EACCES {
			return {}, .Permission_Denied
		}
		return {}, .System
	}
	defer if err != .None {
		posix.close(sock)
	}
	configure_socket(sock) or_return
	setsockopt_int(sock, posix.IPPROTO_TCP, c.int(posix.TCP_NODELAY), 1) or_return
	if listening {
		// An IPv6 listener also takes IPv4 clients, whatever the system default is.
		if family == .INET6 {
			setsockopt_int(sock, c.int(posix.IPPROTO_IPV6), c.int(posix.IPV6_V6ONLY), 0) or_return
		}
		setsockopt_int(sock, posix.SOL_SOCKET, posix.SO_REUSEADDR, 1) or_return
		if reuse {
			setsockopt_int(sock, posix.SOL_SOCKET, SO_REUSEPORT, 1) or_return
		}
		if posix.bind(sock, cast(^posix.sockaddr)&addr, addr_len) != .OK ||
		   posix.listen(sock, 4096) != .OK {
			return {}, .System
		}
	} else if posix.connect(sock, cast(^posix.sockaddr)&addr, addr_len) != .OK {
		e := posix.errno()
		if e != .EINPROGRESS && e != .EINTR && e != .EWOULDBLOCK {
			return {}, .System
		}
	}
	return FD{fd = sock}, .None
}

@(private = "package", require_results)
backend_unix :: proc(path: string, listening: bool) -> (fd: FD, err: Error) {
	addr: posix.sockaddr_un
	if !valid_unix_path(path, len(addr.sun_path)) {
		return {}, .Invalid
	}
	sock := posix.socket(.UNIX, .STREAM, .IP)
	if sock < 0 {
		e := posix.errno()
		if e == .EPERM || e == .EACCES {
			return {}, .Permission_Denied
		}
		return {}, .System
	}
	defer if err != .None {
		posix.close(sock)
	}
	configure_socket(sock) or_return
	addr.sun_len = c.uchar(size_of(posix.sockaddr_un))
	addr.sun_family = .UNIX
	copy(addr.sun_path[:], path)
	addr_len := posix.socklen_t(size_of(posix.sockaddr_un))
	if listening {
		if posix.bind(sock, cast(^posix.sockaddr)&addr, addr_len) != .OK ||
		   posix.listen(sock, 4096) != .OK {
			return {}, .System
		}
	} else if posix.connect(sock, cast(^posix.sockaddr)&addr, addr_len) != .OK {
		e := posix.errno()
		if e != .EINPROGRESS && e != .EINTR && e != .EWOULDBLOCK {
			return {}, .System
		}
	}
	return FD{fd = sock, unix = true}, .None
}

@(private = "package", require_results)
backend_pair :: proc() -> (pair: [2]FD, err: Error) {
	raw: [2]posix.FD
	if posix.socketpair(.UNIX, .STREAM, .IP, &raw) != .OK {
		return {}, .System
	}
	defer if err != .None {
		posix.close(raw[0])
		posix.close(raw[1])
	}
	for fd in raw {
		configure_socket(fd) or_return
	}
	return [2]FD{{fd = raw[0], unix = true}, {fd = raw[1], unix = true}}, .None
}

@(private = "package", require_results)
backend_port :: proc(fd: FD) -> (int, Error) {
	addr: posix.sockaddr_storage
	n := posix.socklen_t(size_of(addr))
	if posix.getsockname(fd.fd, cast(^posix.sockaddr)&addr, &n) != .OK {
		return 0, .System
	}
	#partial switch addr.ss_family {
	case .INET:
		v4 := cast(^posix.sockaddr_in)&addr
		return int(v4.sin_port), .None
	case .INET6:
		v6 := cast(^posix.sockaddr_in6)&addr
		return int(v6.sin6_port), .None
	}
	return 0, .System
}

// backend_peer reads the remote address of a socket: 4 or 16 bytes in network order, or no bytes for Unix.
@(private = "package", require_results)
backend_peer :: proc(fd: FD, raw: ^[16]u8) -> (Peer_Family, Error) {
	if fd.unix {
		return .Unix, .None
	}
	addr: posix.sockaddr_storage
	n := posix.socklen_t(size_of(addr))
	if posix.getpeername(fd.fd, cast(^posix.sockaddr)&addr, &n) != .OK {
		return .Other, .System
	}
	#partial switch addr.ss_family {
	case .INET:
		v4 := cast(^posix.sockaddr_in)&addr
		s_addr := transmute([4]u8)v4.sin_addr.s_addr
		copy(raw[:], s_addr[:])
		return .Ip4, .None
	case .INET6:
		v6 := cast(^posix.sockaddr_in6)&addr
		raw^ = v6.sin6_addr.s6_addr
		return .Ip6, .None
	}
	return .Other, .None
}

@(private = "package", require_results)
backend_connected :: proc(fd: FD) -> bool {
	value: i32
	n := posix.socklen_t(size_of(value))
	if posix.getsockopt(fd.fd, posix.SOL_SOCKET, .ERROR, &value, &n) != .OK {
		return false
	}
	return n == size_of(value) && value == 0
}

@(private = "package", require_results)
backend_accept :: proc(fd: FD) -> (FD, Accept_Result, Error) {
	for {
		client := posix.accept(fd.fd, nil, nil)
		if client >= 0 {
			if e := configure_socket(client); e != .None {
				posix.close(client)
				return {}, .Empty, e
			}
			if !fd.unix {
				if e := setsockopt_int(client, posix.IPPROTO_TCP, c.int(posix.TCP_NODELAY), 1); e != .None {
					posix.close(client)
					return {}, .Empty, e
				}
			}
			return FD{fd = client, unix = fd.unix}, .Taken, .None
		}
		#partial switch posix.errno() {
		case .EINTR, .ECONNABORTED, .EPROTO:
			continue
		case .EAGAIN:
			return {}, .Empty, .None
		// No handle or memory left. The connection still waits in the queue.
		case .EMFILE, .ENFILE, .ENOBUFS, .ENOMEM:
			return {}, .Short, .None
		case:
			return {}, .Empty, .System
		}
	}
}

@(private = "package", require_results)
backend_recv :: proc(fd: FD, data: []u8) -> (int, Error) {
	for {
		n := posix.recv(fd.fd, raw_data(data), c.size_t(len(data)), {})
		if n >= 0 {
			return int(n), .None
		}
		#partial switch posix.errno() {
		case .EINTR:
			continue
		case .EAGAIN:
			return -1, .None
		case:
			return 0, .System
		}
	}
}

@(private = "file", require_results)
send_scalar :: proc(fd: posix.FD, data: []u8) -> (int, Error) {
	if len(data) == 0 {
		return 0, .None
	}
	limit := min(len(data), int(max(i32)))
	for {
		n := posix.send(fd, raw_data(data[:limit]), c.size_t(limit), {})
		if n >= 0 {
			return int(n), .None
		}
		#partial switch posix.errno() {
		case .EINTR:
			continue
		case .EAGAIN:
			return 0, .None
		case:
			return 0, .System
		}
	}
}

@(private = "file", require_results)
send_vector :: proc(fd: posix.FD, data, prefix: []u8) -> (int, Error) {
	limit := min(len(data), int(max(i32)))
	v: [2]posix.iovec
	count := 0
	if len(prefix) != 0 {
		v[count] = {iov_base = raw_data(prefix), iov_len = c.size_t(len(prefix))}
		count += 1
	}
	if limit != 0 {
		v[count] = {iov_base = raw_data(data[:limit]), iov_len = c.size_t(limit)}
		count += 1
	}
	if count == 0 {
		return 0, .None
	}
	for {
		n := posix.writev(fd, cast([^]posix.iovec)&v[0], c.int(count))
		if n >= 0 {
			return int(n), .None
		}
		#partial switch posix.errno() {
		case .EINTR:
			continue
		case .EAGAIN:
			return 0, .None
		case:
			return 0, .System
		}
	}
}

// Set or clear TCP_NOPUSH. The state is tracked per socket so the option is
// touched only when corking actually changes, and so a later final send can
// append under NOPUSH before clearing it, pushing one combined segment.
@(private = "file", require_results)
set_nopush :: proc(p: ^Slot, enabled: bool) -> Error {
	if p.fd.nopush == enabled {
		return .None
	}
	value: i32
	if enabled {
		value = 1
	}
	setsockopt_int(p.fd.fd, posix.IPPROTO_TCP, TCP_NOPUSH, value) or_return
	p.fd.nopush = enabled
	return .None
}

@(private = "package", require_results)
backend_send :: proc(p: ^Slot, data: []u8, more: bool, prefix: []u8 = nil) -> (int, Error) {
	if p.local {
		return send_vector(p.fd.fd, data, prefix)
	}
	// macOS has no MSG_MORE. Hold nonfinal cork flushes with TCP_NOPUSH.
	was_nopush := p.fd.nopush
	if more {
		if e := set_nopush(p, true); e != .None {
			return 0, e
		}
	}
	n: int
	err: Error
	if len(prefix) != 0 || (len(data) >= 16384 && !more) {
		n, err = send_vector(p.fd.fd, data, prefix)
	} else {
		n, err = send_scalar(p.fd.fd, data)
	}
	if !more && was_nopush && err == .None {
		err = set_nopush(p, false)
	}
	return n, err
}

@(private = "package", require_results)
backend_shutdown :: proc(fd: FD) -> Error {
	if fd.nopush {
		setsockopt_int(fd.fd, posix.IPPROTO_TCP, TCP_NOPUSH, 0) or_return
	}
	if posix.shutdown(fd.fd, .WR) != .OK {
		e := posix.errno()
		if e == .EPERM || e == .EACCES {
			return .Permission_Denied
		}
		return .System
	}
	return .None
}

@(private = "package")
backend_close :: proc(fd: FD) {
	posix.close(fd.fd)
}

@(private = "package", require_results)
backend_sendfile :: proc(l: ^Loop, s: Socket, p: ^Slot, file: ^os.File, offset: ^i64, count: int) -> (int, Error) {
	_ = l
	_ = s
	fd := os.fd(file)
	if fd == ~uintptr(0) {
		return 0, .Invalid
	}
	off := posix.off_t(offset^)
	length := posix.off_t(count)
	for {
		rc := darwin_sendfile(posix.FD(fd), p.fd.fd, &off, &length, nil, 0)
		sent := int(length)
		if sent < 0 {
			sent = 0
		}
		if sent > count {
			sent = count
		}
		if rc < 0 {
			#partial switch posix.errno() {
			case .EINTR:
				continue
			case .EAGAIN:
				offset^ += i64(sent)
				return sent, .Backpressure
			case:
				return sent, .System
			}
		}
		offset^ += i64(sent)
		return sent, .None
	}
}

@(private = "package", require_results)
backend_set_tcp_cork :: proc(p: ^Slot, enabled: bool) -> Error {
	value: i32
	if enabled {
		value = 1
	}
	// Do not touch fd.nopush: the loop's MSG_MORE emulation clears that
	// option on the next nonfinal send. The explicit file stream owns it.
	return setsockopt_int(p.fd.fd, posix.IPPROTO_TCP, TCP_NOPUSH, value)
}
