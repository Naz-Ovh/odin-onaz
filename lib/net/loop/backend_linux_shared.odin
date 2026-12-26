#+build linux
package loop

import "core:os"
import "core:sys/linux"
import "core:time"

// unix_lock takes an exclusive lock on the socket's directory, so that two starts or stops
// never interleave. It returns -1 when the directory cannot be opened or locked at all.
@(private = "file", require_results)
unix_lock :: proc(u: ^Unix_Listener) -> (FD, Error) {
	parent: [UNIX_PATH_BYTES]u8
	dir, e := linux.open(unix_parent(unix_path(u), &parent), {.DIRECTORY, .CLOEXEC})
	if e != .NONE {
		return -1, .None
	}
	// Bounded: another program holding this lock must not hang the caller.
	for _ in 0 ..< 1000 {
		#partial switch linux.flock(dir, {.EX, .NB}) {
		case .NONE:
			return dir, .None
		case .EAGAIN, .EINTR:
			time.sleep(time.Millisecond)
		case:
			backend_close(dir)
			return -1, .None
		}
	}
	backend_close(dir)
	return -1, .System
}

@(private = "file")
unix_unlock :: proc(dir: FD) {
	if dir >= 0 {
		backend_close(dir)
	}
}

@(private = "file", require_results)
unix_error :: proc(e: linux.Errno) -> Error {
	if e == .EPERM || e == .EACCES || e == .EROFS {
		return .Permission_Denied
	}
	return .System
}

@(private = "file", require_results)
unix_remove :: proc(path: cstring) -> Error {
	e := linux.unlink(path)
	if e != .NONE && e != .ENOENT {
		return unix_error(e)
	}
	return .None
}

// unix_clear_stale removes a socket file that refuses connections; anything else stays.
@(private = "file", require_results)
unix_clear_stale :: proc(path: cstring, addr: ^linux.Sock_Addr_Un) -> Error {
	info: linux.Stat
	if e := linux.lstat(path, &info); e == .ENOENT {
		return .None
	} else if e != .NONE {
		return unix_error(e)
	}
	if !linux.S_ISSOCK(info.mode) {
		return .Invalid
	}
	probe, e := linux.socket(.UNIX, .STREAM, {.NONBLOCK, .CLOEXEC}, .UNSPECIFIED)
	if e != .NONE {
		return unix_error(e)
	}
	defer backend_close(probe)
	#partial switch result := linux.connect(probe, addr); result {
	case .ECONNREFUSED:
		return unix_remove(path)
	case .ENOENT:
		return .None
	case:
		// Connected, a full backlog or another socket type: somebody serves it.
		return unix_error(result)
	}
}

@(private = "package", require_results)
backend_unix_open :: proc(u: ^Unix_Listener, mode: os.Permissions) -> (err: Error) {
	addr := linux.Sock_Addr_Un{sun_family = .UNIX}
	copy(addr.sun_path[:], unix_path(u))
	path := cstring(&u.path[0])
	lock := unix_lock(u) or_return
	defer unix_unlock(lock)
	unix_clear_stale(path, &addr) or_return
	sock, e := linux.socket(.UNIX, .STREAM, {.NONBLOCK, .CLOEXEC}, .UNSPECIFIED)
	if e != .NONE {
		return unix_error(e)
	}
	defer if err != .None {
		backend_close(sock)
	}
	if b := linux.bind(sock, &addr); b != .NONE {
		return unix_error(b)
	}
	defer if err != .None {
		_ = unix_remove(path) // The first error is the one to report.
	}
	// Connections are refused until listen, so nobody gets in with the rights bind gave.
	// The nine permission bits of os.Permissions are those of a file mode.
	if c := linux.chmod(path, transmute(linux.Mode)u32(transmute(u32)mode)); c != .NONE {
		return unix_error(c)
	}
	info: linux.Stat
	if s := linux.lstat(path, &info); s != .NONE {
		return unix_error(s)
	}
	if l := linux.listen(sock, 4096); l != .NONE {
		return unix_error(l)
	}
	u.fd, u.device, u.inode = sock, u64(info.dev), u64(info.ino)
	return .None
}

@(private = "package", require_results)
backend_unix_unlink :: proc(u: ^Unix_Listener) -> Error {
	path := cstring(&u.path[0])
	lock := unix_lock(u) or_return
	defer unix_unlock(lock)
	info: linux.Stat
	if e := linux.lstat(path, &info); e == .ENOENT {
		return .None
	} else if e != .NONE {
		return unix_error(e)
	}
	if !linux.S_ISSOCK(info.mode) || u64(info.dev) != u.device || u64(info.ino) != u.inode {
		return .None
	}
	return unix_remove(path)
}

@(private = "package", require_results)
backend_share :: proc(fd: FD) -> (FD, Error) {
	copy_fd, e := linux.fcntl_dupfd_cloexec(fd, linux.F_DUPFD_CLOEXEC, 0)
	if e != .NONE {
		return 0, .System
	}
	return copy_fd, .None
}

// backend_exclusive registers a shared listener so that one connection wakes one loop.
// EPOLLEXCLUSIVE is accepted only by ADD, and not together with EPOLLRDHUP.
@(private = "package", require_results)
backend_exclusive :: proc(l: ^Loop, s: Socket, p: ^Slot) -> Error {
	event := linux.EPoll_Event{events = {.IN, .EXCLUSIVE}}
	event.data.u64 = u64(s)
	if linux.epoll_ctl(l.backend.epoll, .DEL, p.fd, &event) != .NONE ||
	   linux.epoll_ctl(l.backend.epoll, .ADD, p.fd, &event) != .NONE {
		return .System
	}
	return .None
}

@(private = "package")
backend_unwatch :: proc(l: ^Loop, p: ^Slot) {
	event: linux.EPoll_Event
	// It fails only when there is no registration left to remove.
	_ = linux.epoll_ctl(l.backend.epoll, .DEL, p.fd, &event)
}
