package loop

import "core:os"

// UNIX_SHARED reports that several loops can accept from one Unix_Listener without all waking.
UNIX_SHARED :: ODIN_OS == .Linux

@(private = "package")
UNIX_PATH_BYTES :: 108

// Unix_Listener is a listening Unix socket and its file, owned by no loop. T{} is closed.
Unix_Listener :: struct {
	fd:            FD,
	device, inode: u64, // Identity of the file unix_open made.
	path:          [UNIX_PATH_BYTES]u8, // NUL-terminated.
	length:        int,
	open:          bool,
}

// unix_open listens at path with the given file rights and replaces a socket nobody serves.
// A served socket gives .System; a file that is not a socket gives .Invalid. Neither is touched.
@(require_results)
unix_open :: proc(path: string, mode: os.Permissions) -> (u: Unix_Listener, err: Error) {
	if !valid_unix_path(path, len(u.path)) {
		return {}, .Invalid
	}
	copy(u.path[:], path)
	u.length = len(path)
	if e := backend_unix_open(&u, mode); e != .None {
		return {}, e
	}
	u.open = true
	return u, .None
}

// unix_path borrows the path of a listener.
unix_path :: proc(u: ^Unix_Listener) -> string {
	if u == nil {
		return ""
	}
	return string(u.path[:u.length])
}

// unix_unlink removes the socket file if it is still the one unix_open made.
@(require_results)
unix_unlink :: proc(u: ^Unix_Listener) -> Error {
	if u == nil || !u.open {
		return .Invalid
	}
	return backend_unix_unlink(u)
}

// unix_close removes the file as unix_unlink does, closes the socket and resets u.
// Loops that accept from it keep their own descriptor until they are destroyed.
@(require_results)
unix_close :: proc(u: ^Unix_Listener) -> Error {
	if u == nil || !u.open {
		return .Invalid
	}
	// The file goes first: while the socket is open, nobody else can take its identity.
	err := backend_unix_unlink(u)
	backend_close(u.fd)
	u^ = {}
	return err
}

// listen_shared accepts from u on this loop. u stays owned by the caller.
// End it early with close_shared, not close.
@(require_results)
listen_shared :: proc(l: ^Loop, ctx: ^Context, u: ^Unix_Listener) -> (s: Socket, err: Error) {
	if !valid_context(l, ctx) || u == nil || !u.open {
		return 0, .Invalid
	}
	fd := backend_share(u.fd) or_return
	s = adopt(l, ctx, fd, .Listener, true) or_return
	if e := backend_exclusive(l, s, lookup(l, s)); e != .None {
		close_shared(l, s)
		return 0, e
	}
	return s, .None
}

// close_shared closes a socket made by listen_shared.
close_shared :: proc(l: ^Loop, s: Socket) {
	if p := lookup(l, s); p != nil && p.kind == .Listener {
		// Other descriptors keep the socket alive, so closing this one does not end its events.
		backend_unwatch(l, p)
	}
	close(l, s)
}

// unix_parent writes the directory of path into out as a NUL-terminated string.
@(private = "package")
unix_parent :: proc(path: string, out: ^[UNIX_PATH_BYTES]u8) -> cstring {
	end := len(path) - 1
	for end >= 0 && path[end] != '/' {
		end -= 1
	}
	out^ = {}
	if end < 0 {
		out[0] = '.'
	} else {
		copy(out[:], path[:max(end, 1)])
	}
	return cstring(&out[0])
}
