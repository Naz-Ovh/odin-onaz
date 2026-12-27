#+build darwin
package loop

import "core:c"
import "core:os"
import "core:sys/posix"
import "core:time"

// unix_lock takes an exclusive lock on the socket's directory, so that two starts or stops
// never interleave. It returns -1 when the directory cannot be opened or locked at all.
@(private = "file", require_results)
unix_lock :: proc(u: ^Unix_Listener) -> (posix.FD, Error) {
	parent: [UNIX_PATH_BYTES]u8
	dir := posix.open(unix_parent(unix_path(u), &parent), {.DIRECTORY, .CLOEXEC})
	if dir < 0 {
		return -1, .None
	}
	// Bounded: another program holding this lock must not hang the caller.
	for _ in 0 ..< 1000 {
		if darwin_flock(dir, LOCK_EX | LOCK_NB) == 0 {
			return dir, .None
		}
		e := posix.errno()
		if e != .EWOULDBLOCK && e != .EINTR {
			posix.close(dir)
			return -1, .None
		}
		time.sleep(time.Millisecond)
	}
	posix.close(dir)
	return -1, .System
}

@(private = "file")
unix_unlock :: proc(dir: posix.FD) {
	if dir >= 0 {
		posix.close(dir)
	}
}

@(private = "file", require_results)
unix_error :: proc() -> Error {
	e := posix.errno()
	if e == .EPERM || e == .EACCES || e == .EROFS {
		return .Permission_Denied
	}
	return .System
}

@(private = "file", require_results)
unix_remove :: proc(path: cstring) -> Error {
	if posix.unlink(path) != .OK && posix.errno() != .ENOENT {
		return unix_error()
	}
	return .None
}

// unix_clear_stale removes a socket file that refuses connections; anything else stays.
// Darwin also refuses when a live listener's backlog is full.
@(private = "file", require_results)
unix_clear_stale :: proc(path: string, name: cstring) -> Error {
	info: posix.stat_t
	if posix.lstat(name, &info) != .OK {
		if posix.errno() == .ENOENT {
			return .None
		}
		return unix_error()
	}
	if !posix.S_ISSOCK(info.st_mode) {
		return .Invalid
	}
	probe, err := backend_unix(path, false)
	if err == .None {
		backend_close(probe)
		return .System
	}
	#partial switch posix.errno() {
	case .ECONNREFUSED:
		return unix_remove(name)
	case .ENOENT:
		return .None
	}
	return err
}

@(private = "package", require_results)
backend_unix_open :: proc(u: ^Unix_Listener, mode: os.Permissions) -> (err: Error) {
	addr: posix.sockaddr_un
	path := unix_path(u)
	if !valid_unix_path(path, len(addr.sun_path)) {
		return .Invalid
	}
	addr.sun_len = c.uchar(size_of(posix.sockaddr_un))
	addr.sun_family = .UNIX
	copy(addr.sun_path[:], path)
	name := cstring(&u.path[0])
	lock := unix_lock(u) or_return
	defer unix_unlock(lock)
	unix_clear_stale(path, name) or_return
	sock := posix.socket(.UNIX, .STREAM, .IP)
	if sock < 0 {
		return unix_error()
	}
	defer if err != .None {
		posix.close(sock)
	}
	if posix.fcntl(sock, .SETFL, posix.O_Flags{.NONBLOCK}) < 0 ||
	   posix.fcntl(sock, .SETFD, c.int(posix.FD_CLOEXEC)) < 0 {
		return .System
	}
	setsockopt_int(sock, posix.SOL_SOCKET, SO_NOSIGPIPE, 1) or_return
	if posix.bind(sock, cast(^posix.sockaddr)&addr, posix.socklen_t(size_of(addr))) != .OK {
		return unix_error()
	}
	defer if err != .None {
		_ = unix_remove(name) // The first error is the one to report.
	}
	// Connections are refused until listen, so nobody gets in with the rights bind gave.
	// The nine permission bits of os.Permissions are those of a file mode.
	if posix.chmod(name, transmute(posix.mode_t)posix._mode_t(transmute(u32)mode)) != .OK {
		return unix_error()
	}
	info: posix.stat_t
	if posix.lstat(name, &info) != .OK || posix.listen(sock, 4096) != .OK {
		return unix_error()
	}
	u.fd = FD{fd = sock, unix = true}
	u.device, u.inode = u64(info.st_dev), u64(info.st_ino)
	return .None
}

@(private = "package", require_results)
backend_unix_unlink :: proc(u: ^Unix_Listener) -> Error {
	name := cstring(&u.path[0])
	lock := unix_lock(u) or_return
	defer unix_unlock(lock)
	info: posix.stat_t
	if posix.lstat(name, &info) != .OK {
		if posix.errno() == .ENOENT {
			return .None
		}
		return unix_error()
	}
	if !posix.S_ISSOCK(info.st_mode) || u64(info.st_dev) != u.device || u64(info.st_ino) != u.inode {
		return .None
	}
	return unix_remove(name)
}

@(private = "package", require_results)
backend_share :: proc(fd: FD) -> (FD, Error) {
	copy_fd := posix.fcntl(fd.fd, .DUPFD_CLOEXEC, c.int(0))
	if copy_fd < 0 {
		return {}, .System
	}
	return FD{fd = posix.FD(copy_fd), unix = fd.unix}, .None
}

// kqueue has no exclusive wake. UNIX_SHARED is false here, so callers run one loop.
@(private = "package", require_results)
backend_exclusive :: proc(l: ^Loop, s: Socket, p: ^Slot) -> Error {
	_, _, _ = l, s, p
	return .None
}

// Closing a descriptor removes its kqueue filters.
@(private = "package")
backend_unwatch :: proc(l: ^Loop, p: ^Slot) {
	_, _ = l, p
}
