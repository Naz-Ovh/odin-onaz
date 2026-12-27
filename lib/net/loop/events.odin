package loop

import "core:net"

// timeout arms a one-shot in 4-second ticks, rounded up. Zero disables.
@(require_results)
timeout :: proc(l: ^Loop, s: Socket, seconds: int) -> Error {
	p := slot_fast(l, s)
	if p == nil || seconds < 0 || seconds > 1020 {
		return .Invalid
	}
	p.short = u8((seconds + 3) / 4)
	return .None
}

// long_timeout arms a one-shot in minute ticks. Zero disables.
@(require_results)
long_timeout :: proc(l: ^Loop, s: Socket, minutes: int) -> Error {
	p := slot_fast(l, s)
	if p == nil || minutes < 0 || minutes > 255 {
		return .Invalid
	}
	p.long = u8(minutes)
	return .None
}

// sweep also tries paused listeners again. Only that can fail, and it ends the loop.
@(private = "package", require_results)
sweep :: proc(l: ^Loop, ticks: u64) -> (err: Error) {
	// A post whose wake failed is found here, so it waits 4 s at most.
	run_posts(l)
	if l.paused_top != 0 {
		err = resume_listeners(l)
	}
	minutes := ticks / 15 + (l.phase + ticks % 15) / 15
	l.phase = (l.phase + ticks % 15) % 15
	limit := l.used
	for i in 1 ..= limit {
		p := slot(l, u32(i))
		if p.kind == .Free || p.kind == .Closed {
			continue
		}
		s := Socket(u64(p.gen) << 32 | u64(i))
		short := p.short > 0 && ticks >= u64(p.short)
		long := p.long > 0 && minutes >= u64(p.long)
		p.short -= u8(min(ticks, u64(p.short)))
		p.long -= u8(min(minutes, u64(p.long)))
		if short && p.ctx.on_timeout != nil {
			p.ctx.on_timeout(l, s)
		}
		if long && p.kind != .Closed && p.long == 0 && p.ctx.on_long_timeout != nil {
			p.ctx.on_long_timeout(l, s)
		}
		// Reclaim a drained queue held for reuse: a socket still empty at a
		// sweep gives its allocation back, so idle sockets hold none. A
		// callback above that refilled the queue keeps it. Closed and free
		// slots are released by reclaim after dispatch instead.
		if p.kind != .Closed && p.kind != .Free && p.start == p.end && p.queue != nil {
			delete(p.queue, l.allocator)
			p.queue = nil
		}
	}
	if l.on_sweep != nil {
		l.on_sweep(l, l.sweep_data)
	}
	return err
}

// listen opens a nonblocking listener. Port zero requests an ephemeral port.
@(require_results)
listen :: proc(l: ^Loop, ctx: ^Context, ep: net.Endpoint, reuse_port := false) -> (Socket, Error) {
	return start(l, ctx, ep, true, reuse_port)
}

// connect starts a connection to a resolved endpoint. Completion is asynchronous.
@(require_results)
connect :: proc(l: ^Loop, ctx: ^Context, ep: net.Endpoint) -> (Socket, Error) {
	return start(l, ctx, ep, false, false)
}

// listen_unix opens a nonblocking filesystem AF_UNIX stream listener at path.
// Callers unlink a stale socket file before listening and after closing.
@(require_results)
listen_unix :: proc(l: ^Loop, ctx: ^Context, path: string) -> (Socket, Error) {
	return start_unix(l, ctx, path, true)
}

// connect_unix starts a nonblocking filesystem AF_UNIX stream connection to path.
@(require_results)
connect_unix :: proc(l: ^Loop, ctx: ^Context, path: string) -> (Socket, Error) {
	return start_unix(l, ctx, path, false)
}

@(private, require_results)
start :: proc(l: ^Loop, ctx: ^Context, ep: net.Endpoint, listening, reuse: bool) -> (s: Socket, err: Error) {
	if !valid_context(l, ctx) || ep.port < 0 || ep.port > 65535 ||
	   (!listening && ep.port == 0) {
		return 0, .Invalid
	}
	fd := backend_tcp(ep, listening, reuse) or_return
	kind := Kind.Connecting
	if listening {
		kind = .Listener
	}
	return adopt(l, ctx, fd, kind)
}

@(private, require_results)
start_unix :: proc(l: ^Loop, ctx: ^Context, path: string, listening: bool) -> (s: Socket, err: Error) {
	if !valid_context(l, ctx) {
		return 0, .Invalid
	}
	fd := backend_unix(path, listening) or_return
	kind := Kind.Connecting
	if listening {
		kind = .Listener
	}
	return adopt(l, ctx, fd, kind, true)
}

// valid_unix_path rejects empty, embedded-NUL and over-capacity filesystem paths.
@(private = "package", require_results)
valid_unix_path :: proc(path: string, capacity: int) -> bool {
	if len(path) == 0 || len(path) >= capacity {
		return false
	}
	for i in 0 ..< len(path) {
		if path[i] == 0 {
			return false
		}
	}
	return true
}

// local_port reads the assigned local port, including after listen on port zero.
@(require_results)
local_port :: proc(l: ^Loop, s: Socket) -> (int, Error) {
	p := lookup(l, s)
	if p == nil {
		return 0, .Closed
	}
	return backend_port(p.fd)
}

@(private = "package")
want_read :: proc(l: ^Loop, p: ^Slot) -> bool {
	return !p.ended && p.kind != .Connecting && p.kind != .Paired &&
	       !(p.ctx == &l.echo_server_ctx && p.waiting)
}

@(private, require_results)
receive :: proc(l: ^Loop, s: Socket, p: ^Slot, fault: bool) -> Error {
	if len(l.buffers.receive) == 0 && !alloc_receive_buffer(l) {
		return .Allocation
	}
	buf := l.buffers.receive[RECEIVE_PAD:len(l.buffers.receive) - RECEIVE_PAD]
	if p.ctx == &l.echo_server_ctx {
		// A whole echo must fit even if the kernel accepts zero bytes.
		// The queue limit is the cap, not the lazy allocation length.
		buf = buf[:min(p.ctx.max_backpressure, len(buf))]
	}
	n, err := backend_recv(p.fd, buf)
	if err != .None || (n < 0 && fault) {
		close(l, s)
	} else if n == 0 {
		p.ended = true
		if backend_watch(l, s, p, false) != .None {
			close(l, s)
			return .None
		}
		if p.ctx.on_end != nil {
			p.ctx.on_end(l, s)
		} else if !p.closing {
			_ = shutdown(l, s)
		}
		if p.shut {
			close(l, s)
		}
	} else if n > 0 && p.ctx.on_data != nil {
		auto := l.corked == 0
		if auto {
			l.corked = s
			l.cork_slot = p
			l.cork_auto = true
		}
		// Future TLS ingress transform goes here, before exposing plaintext.
		p.ctx.on_data(l, s, buf[:n])
		if auto && l.corked == s {
			l.corked = 0
			l.cork_slot = nil
			l.cork_auto = false
			if l.cork_len > 0 {
				_ = flush(l, s, p, false)
			}
		}
	}
	return .None
}

@(private, require_results)
dispatch_other :: #force_no_inline proc(l: ^Loop, s: Socket, p: ^Slot,
                                       readable, writable, fault: bool) -> Error {
	_ = readable
	_ = writable
	switch p.kind {
	case .Free, .Closed:
		return .None
	case .Listener:
		if fault {
			close(l, s)
			return .System
		}
		return accept_ready(l, s, p)
	case .Connecting, .Paired:
		if p.kind == .Connecting && !backend_connected(p.fd) {
			if p.ctx.on_connect_error != nil {
				p.ctx.on_connect_error(l, s)
			}
			close(l, s)
			return .None
		}
		p.kind = .Open
		if backend_watch(l, s, p, false) != .None {
			close(l, s)
			return .System
		}
		if p.ctx.on_open != nil {
			p.ctx.on_open(l, s)
		}
	case .Open:
		return .None
	}
	return .None
}

@(private = "package", require_results)
dispatch :: proc(l: ^Loop, s: Socket, readable, writable, fault: bool) -> Error {
	p := lookup(l, s)
	if p == nil {
		return .None
	}
	l.hot_socket = s
	l.hot_slot = p
	// The one slot lookup of this event also fixes the extension address, so
	// later calls for this socket in the event need no index arithmetic.
	if p.ctx.ext_size > 0 {
		l.hot_ext = &l.memory[(int(u32(u64(s) & 0xffff_ffff)) - 1) * l.stride + HEADER]
	} else {
		l.hot_ext = nil
	}
	if p.kind != .Open {
		return dispatch_other(l, s, p, readable, writable, fault)
	}
	if writable && p.waiting {
		drain(l, s, p)
		if p.kind != .Open {
			return .None
		}
	}
	if want_read(l, p) && (readable || fault) {
		if err := receive(l, s, p, fault); err != .None {
			return err
		}
	} else if fault && (!p.paused || PAUSED_FAULT_IS_FATAL) {
		close(l, s)
	}
	return .None
}

// A hang-up on a paused socket keeps the bytes that wait in the kernel, so it does not close the
// socket (see pause_read). On Windows a fault is a reset, which has dropped those bytes already,
// and a poll that reports it again at once would spin: there the socket is closed.
@(private = "file")
PAUSED_FAULT_IS_FATAL :: ODIN_OS == .Windows
