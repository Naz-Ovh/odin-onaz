#+build linux
package loop

import "core:mem"
import "core:net"
import "core:os"
import "core:sys/linux"
import "core:sys/posix"

@(private = "package")
FD :: linux.Fd

// backend_now reads the monotonic clock in nanoseconds. libc resolves it through the vDSO,
// so it costs no system call. core:sys/linux would make one.
@(private = "package")
backend_now :: proc "contextless" () -> i64 {
	ts: posix.timespec
	if posix.clock_gettime(.MONOTONIC, &ts) != .OK {
		// Cannot happen: the clock exists and the pointer is valid.
		panic_contextless("clock_gettime failed")
	}
	return i64(ts.tv_sec) * 1_000_000_000 + i64(ts.tv_nsec)
}

// Socket option level and name from <netinet/in.h>.
@(private = "file")
IPPROTO_IPV6 :: 41

@(private = "file")
IPV6_V6ONLY :: 26

@(private = "package")
Backend :: struct {
	epoll, wake, timer: FD,
	events: [1024]linux.EPoll_Event,
}

@(private = "package")
backend_close :: proc(fd: FD) {
	_ = linux.close(fd)
}

@(private = "package", require_results)
backend_init :: proc(b: ^Backend) -> (result: Error) {
	ep, e := linux.epoll_create1({.FDCLOEXEC})
	if e != .NONE {
		return .System
	}
	defer if result != .None {
		backend_close(ep)
	}
	wake, w := linux.eventfd(0, {.CLOEXEC, .NONBLOCK})
	if w != .NONE {
		return .System
	}
	defer if result != .None {
		backend_close(wake)
	}
	timer, t := linux.timerfd_create(.MONOTONIC, {.CLOEXEC, .NONBLOCK})
	if t != .NONE {
		return .System
	}
	defer if result != .None {
		backend_close(timer)
	}
	spec := linux.ITimer_Spec{interval = {time_sec = 4}, value = {time_sec = 4}}
	event := linux.EPoll_Event{events = {.IN}}
	if linux.timerfd_settime(timer, {}, &spec, nil) != .NONE ||
	   linux.epoll_ctl(ep, .ADD, wake, &event) != .NONE {
		return .System
	}
	event.data.u64 = 1
	if linux.epoll_ctl(ep, .ADD, timer, &event) != .NONE {
		return .System
	}
	b.epoll, b.wake, b.timer = ep, wake, timer
	return .None
}

@(private = "package")
backend_destroy :: proc(b: ^Backend) {
	backend_close(b.wake)
	backend_close(b.timer)
	backend_close(b.epoll)
}

@(private = "package", require_results)
backend_wakeup :: proc(b: ^Backend) -> Error {
	value: u64 = 1
	for {
		_, err := linux.write(b.wake, mem.ptr_to_bytes(&value))
		if err == .EINTR {
			continue
		}
		if err != .NONE && err != .EAGAIN {
			return .System
		}
		return .None
	}
}

@(private, require_results)
counter :: proc(fd: FD) -> (u64, Error) {
	value: u64
	for {
		_, err := linux.read(fd, mem.ptr_to_bytes(&value))
		if err == .EINTR {
			continue
		}
		if err != .NONE && err != .EAGAIN {
			return 0, .System
		}
		return value, .None
	}
}

@(private = "package", require_results)
backend_watch :: proc(l: ^Loop, s: Socket, p: ^Slot, add: bool) -> Error {
	event: linux.EPoll_Event
	event.data.u64 = u64(s)
	if want_read(l, p) {
		event.events += {.IN, .RDHUP}
	}
	if p.waiting || p.kind == .Connecting || p.kind == .Paired {
		event.events += {.OUT}
	}
	if p.paused {
		return watch_paused(l, p, &event)
	}
	op := linux.EPoll_Ctl_Opcode.MOD
	if add {
		op = .ADD
	}
	if e := linux.epoll_ctl(l.backend.epoll, op, p.fd, &event); e != .NONE {
		return watch_error(e)
	}
	return .None
}

// watch_paused watches a socket that pause_read stopped. epoll always reports a hang-up, even
// with no interest, so a socket with nothing to wait for leaves epoll and its bytes stay in the
// kernel. It is added again when it has interest: a write that waits, or the resume (the caller
// clears `paused` after this returns).
@(private = "file")
watch_paused :: #force_no_inline proc(l: ^Loop, p: ^Slot, event: ^linux.EPoll_Event) -> Error {
	if event.events == {} {
		if !p.detached {
			if e := linux.epoll_ctl(l.backend.epoll, .DEL, p.fd, event); e != .NONE {
				return .System
			}
			p.detached = true
		}
		return .None
	}
	op := linux.EPoll_Ctl_Opcode.MOD
	if p.detached {
		op = .ADD
	}
	if e := linux.epoll_ctl(l.backend.epoll, op, p.fd, event); e != .NONE {
		return watch_error(e)
	}
	p.detached = false
	return .None
}

// watch_error tells a shortage of kernel memory or watches from a failure that will not heal.
@(private = "file")
watch_error :: proc(e: linux.Errno) -> Error {
	if e == .ENOMEM || e == .ENOSPC {
		return .Allocation
	}
	return .System
}

// backend_pause stops all events of a listener. A shared descriptor is removed from this loop only.
@(private = "package", require_results)
backend_pause :: proc(l: ^Loop, s: Socket, p: ^Slot) -> Error {
	_ = s
	event: linux.EPoll_Event
	if linux.epoll_ctl(l.backend.epoll, .DEL, p.fd, &event) != .NONE {
		return .System
	}
	return .None
}

// backend_resume watches a paused listener again. EPOLLEXCLUSIVE cannot be changed, only added,
// so it is added again here. Every Unix listener may be shared and so comes back exclusive.
// For a descriptor that only this loop watches, that changes nothing.
@(private = "package", require_results)
backend_resume :: proc(l: ^Loop, s: Socket, p: ^Slot) -> Error {
	event := linux.EPoll_Event{events = {.IN, .RDHUP}}
	if p.local {
		event.events = {.IN, .EXCLUSIVE}
	}
	event.data.u64 = u64(s)
	if e := linux.epoll_ctl(l.backend.epoll, .ADD, p.fd, &event); e != .NONE {
		return watch_error(e)
	}
	return .None
}

@(private, require_results)
backend_callback :: #force_no_inline proc(l: ^Loop, marker: u64) -> Error {
	b := &l.backend
	switch marker {
	case 0:
		_ = counter(b.wake) or_return
		run_jobs(l)
	case 1:
		ticks := counter(b.timer) or_return
		return sweep(l, ticks)
	case:
	}
	return .None
}

@(private = "package", require_results)
backend_wait :: proc(l: ^Loop, timeout: i32) -> Error {
	b := &l.backend
	n, err := linux.epoll_wait(b.epoll, &b.events[0], len(b.events), timeout)
	if err == .EINTR {
		return .None
	}
	if err != .NONE {
		return .System
	}
	for event in b.events[:n] {
		marker := event.data.u64
		if marker <= 1 {
			if e := backend_callback(l, marker); e != .None {
				return e
			}
			continue
		}
		f := event.events
		if e := dispatch(l, Socket(marker), .IN in f || .RDHUP in f,
		                 .OUT in f, .ERR in f || .HUP in f); e != .None {
			return e
		}
	}
	return .None
}

@(private = "package", require_results)
backend_tcp :: proc(ep: net.Endpoint, listening, reuse: bool) -> (fd: FD, err: Error) {
	addr: linux.Sock_Addr_Any
	switch ip in ep.address {
	case net.IP4_Address:
		addr.ipv4 = {sin_family = .INET, sin_port = u16be(ep.port), sin_addr = ([4]u8)(ip)}
	case net.IP6_Address:
		addr.ipv6.sin6_family = .INET6
		addr.ipv6.sin6_port = u16be(ep.port)
		// Both arrays are 16 network-order bytes. Copy by value, without aliasing.
		addr.ipv6.sin6_addr = transmute([16]u8)ip
	case:
		return 0, .Invalid
	}
	sock, e := linux.socket(addr.family, .STREAM, {.NONBLOCK, .CLOEXEC}, .TCP)
	if e == .EPERM || e == .EACCES {
		return 0, .Permission_Denied
	}
	if e != .NONE {
		return 0, .System
	}
	defer if err != .None {
		backend_close(sock)
	}
	one: i32 = 1
	if linux.setsockopt(sock, linux.SOL_TCP, .NODELAY, &one) != .NONE {
		return 0, .System
	}
	if listening {
		// An IPv6 listener also takes IPv4 clients, whatever the system default is.
		if addr.family == .INET6 {
			off: i32
			if linux.setsockopt_base(sock, IPPROTO_IPV6, IPV6_V6ONLY, &off) != .NONE {
				return 0, .System
			}
		}
		if linux.setsockopt(sock, linux.SOL_SOCKET, .REUSEADDR, &one) != .NONE ||
		   (reuse && linux.setsockopt(sock, linux.SOL_SOCKET, .REUSEPORT, &one) != .NONE) ||
		   linux.bind(sock, &addr) != .NONE || linux.listen(sock, 4096) != .NONE {
			return 0, .System
		}
	} else {
		result := linux.connect(sock, &addr)
		if result != .NONE && result != .EINPROGRESS && result != .EINTR {
			return 0, .System
		}
	}
	return sock, .None
}

@(private = "package", require_results)
backend_unix :: proc(path: string, listening: bool) -> (fd: FD, err: Error) {
	addr: linux.Sock_Addr_Un
	if !valid_unix_path(path, len(addr.sun_path)) {
		return 0, .Invalid
	}
	sock, e := linux.socket(.UNIX, .STREAM, {.NONBLOCK, .CLOEXEC}, .UNSPECIFIED)
	if e == .EPERM || e == .EACCES {
		return 0, .Permission_Denied
	}
	if e != .NONE {
		return 0, .System
	}
	defer if err != .None {
		backend_close(sock)
	}
	addr.sun_family = .UNIX
	copy(addr.sun_path[:], path)
	if listening {
		if linux.bind(sock, &addr) != .NONE || linux.listen(sock, 4096) != .NONE {
			return 0, .System
		}
	} else {
		result := linux.connect(sock, &addr)
		if result != .NONE && result != .EINPROGRESS && result != .EINTR {
			return 0, .System
		}
	}
	return sock, .None
}

@(private = "package", require_results)
backend_pair :: proc() -> (pair: [2]FD, err: Error) {
	// socketpair takes the descriptor flags in the same word as SOCK_STREAM.
	kind := int(linux.Socket_Type.STREAM) |
	        (1 << uint(linux.Socket_FD_Flags_Bits.NONBLOCK)) |
	        (1 << uint(linux.Socket_FD_Flags_Bits.CLOEXEC))
	if linux.socketpair(.UNIX, linux.Socket_Type(kind), .UNSPECIFIED, &pair) != .NONE {
		return {}, .System
	}
	return pair, .None
}

@(private = "package", require_results)
backend_port :: proc(fd: FD) -> (int, Error) {
	addr: linux.Sock_Addr_Any
	if linux.getsockname(fd, &addr) != .NONE {
		return 0, .System
	}
	return int(addr.port), .None
}

// backend_peer reads the remote address of a socket: 4 or 16 bytes in network order, or no bytes for Unix.
@(private = "package", require_results)
backend_peer :: proc(fd: FD, raw: ^[16]u8) -> (Peer_Family, Error) {
	addr: linux.Sock_Addr_Any
	if linux.getpeername(fd, &addr) != .NONE {
		return .Other, .System
	}
	#partial switch addr.family {
	case .INET:
		copy(raw[:], addr.sin_addr[:])
		return .Ip4, .None
	case .INET6:
		raw^ = addr.sin6_addr
		return .Ip6, .None
	case .UNIX:
		return .Unix, .None
	}
	return .Other, .None
}

@(private = "package", require_results)
backend_connected :: proc(fd: FD) -> bool {
	value: i32
	n, err := linux.getsockopt_base(fd, int(linux.SOL_SOCKET), .ERROR, &value)
	return err == .NONE && n == size_of(value) && value == 0
}

@(private = "package", require_results)
backend_accept :: proc(fd: FD) -> (FD, Accept_Result, Error) {
	addr: linux.Sock_Addr_Any
	for {
		// core:sys/linux.accept uses SYS_accept4. NODELAY is inherited.
		client, err := linux.accept(fd, &addr, {.NONBLOCK, .CLOEXEC})
		#partial switch err {
		case .NONE:
			return client, .Taken, .None
		case .EAGAIN:
			return 0, .Empty, .None
		// No handle or memory left. accept4 fails before it takes the connection, which waits.
		case .EMFILE, .ENFILE, .ENOBUFS, .ENOMEM:
			return 0, .Short, .None
		// These belong to one connection. Linux passes network errors on through accept (see accept(2)).
		case .EINTR, .ECONNABORTED, .EPROTO, .ENETDOWN, .ENOPROTOOPT, .EHOSTDOWN,
		     .ENONET, .EHOSTUNREACH, .EOPNOTSUPP, .ENETUNREACH:
			continue
		case:
			return 0, .Empty, .System
		}
	}
}

@(private = "package", require_results)
backend_recv :: proc(fd: FD, data: []u8) -> (int, Error) {
	for {
		n, err := linux.recv(fd, data, {})
		#partial switch err {
		case .EINTR:
			continue
		case .EAGAIN:
			return -1, .None
		case .NONE:
			return n, .None
		case:
			return 0, .System
		}
	}
}

@(private = "package", require_results)
backend_shutdown :: proc(fd: FD) -> Error {
	err := linux.shutdown(fd, .WR)
	if err == .EPERM || err == .EACCES {
		return .Permission_Denied
	}
	if err != .NONE {
		return .System
	}
	return .None
}

// sendmsg gathers the corked prefix and body in one syscall with
// MSG_NOSIGNAL, without touching the thread signal mask.
@(private, require_results)
vector_send :: proc(fd: FD, data, prefix: []u8) -> (int, linux.Errno) {
	v := [2]linux.IO_Vec{
		{base = raw_data(prefix), len = uint(len(prefix))},
		{base = raw_data(data), len = uint(len(data))},
	}
	first := 0
	if len(prefix) == 0 {
		first = 1
	}
	msg := linux.Msg_Hdr{iov = v[first:]}
	return linux.sendmsg(fd, &msg, {.NOSIGNAL})
}

@(private = "package", require_results)
backend_send :: #force_inline proc(p: ^Slot, data: []u8, more: bool, prefix: []u8 = nil) -> (int, Error) {
	fd := p.fd
	for {
		n: int
		err: linux.Errno
		if p.local {
			// Stream pairs have no TCP cork or segmentation.
			n, err = vector_send(fd, data, prefix)
		} else if more {
			n, err = linux.send(fd, data, {.MORE, .NOSIGNAL})
		} else if len(data) >= 16384 || len(prefix) != 0 {
			n, err = vector_send(fd, data, prefix)
		} else {
			n, err = linux.send(fd, data, {.NOSIGNAL})
		}
		#partial switch err {
		case .EINTR:
			continue
		case .EAGAIN:
			return 0, .None
		case .NONE:
			return n, .None
		case:
			return 0, .System
		}
	}
}

@(private = "package", require_results)
backend_sendfile :: proc(l: ^Loop, s: Socket, p: ^Slot, file: ^os.File, offset: ^i64, count: int) -> (int, Error) {
	_ = l
	_ = s
	fd := os.fd(file)
	if fd == ~uintptr(0) {
		return 0, .Invalid
	}
	for {
		n, errno := linux.sendfile(p.fd, linux.Fd(fd), offset, uint(count))
		#partial switch errno {
		case .EINTR:
			continue
		case .NONE:
			if n < 0 {
				return 0, .System
			}
			return n, .None
		case .EAGAIN:
			return 0, .Backpressure
		case:
			return 0, .System
		}
	}
}

@(private = "package", require_results)
backend_set_tcp_cork :: proc(p: ^Slot, enabled: bool) -> Error {
	value: i32
	if enabled {
		value = 1
	}
	if linux.setsockopt(p.fd, linux.SOL_TCP, .CORK, &value) != .NONE {
		return .System
	}
	return .None
}
