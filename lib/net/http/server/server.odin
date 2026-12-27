package server

import "core:net"
import "onaz:net/loop"

@(private)
normalize_options :: proc (raw: Server_Options) -> (out: Server_Options, ok: bool) {
	out = raw
	if out.capacity <= 0 {
		out.capacity = DEFAULT_CAPACITY
	}
	if out.max_backpressure < 0 {
		return out, false
	}
	if out.max_backpressure == 0 {
		out.max_backpressure = DEFAULT_MAX_BACKPRESSURE
	}
	if out.max_head_bytes <= 0 {
		out.max_head_bytes = DEFAULT_MAX_HEAD_BYTES
	}
	if out.max_body_bytes == 0 {
		out.max_body_bytes = DEFAULT_MAX_BODY_BYTES
	}
	if out.max_carry_bytes <= 0 {
		out.max_carry_bytes = DEFAULT_MAX_CARRY_BYTES
	}
	if out.max_pending_bytes <= 0 {
		out.max_pending_bytes = DEFAULT_MAX_PENDING_BYTES
	}
	if out.max_pending_bytes < 64 {
		return out, false
	}
	if out.idle_timeout_seconds == 0 {
		out.idle_timeout_seconds = DEFAULT_IDLE_TIMEOUT_SECONDS
	} else if out.idle_timeout_seconds < 0 {
		out.idle_timeout_seconds = 0
	}
	if out.header_timeout_seconds == 0 {
		out.header_timeout_seconds = DEFAULT_HEADER_TIMEOUT_SECONDS
	} else if out.header_timeout_seconds < 0 {
		out.header_timeout_seconds = 0
	}
	if out.body_timeout_seconds == 0 {
		out.body_timeout_seconds = DEFAULT_BODY_TIMEOUT_SECONDS
	} else if out.body_timeout_seconds < 0 {
		out.body_timeout_seconds = 0
	}
	if out.idle_timeout_seconds > 1020 || out.header_timeout_seconds > 1020 ||
	   out.body_timeout_seconds > 1020 {
		return out, false
	}
	return out, true
}

// server_init initializes a server and its loop on the calling thread.
// The server owns its loop and must be destroyed with server_destroy on
// the same thread after server_run returns.
@(require_results)
server_init :: proc (s: ^Server, options: Server_Options, allocator := context.allocator) -> loop.Error {
	if s == nil || s.initialized {
		return .Invalid
	}
	opt, ok := normalize_options(options)
	if !ok {
		return .Invalid
	}
	s^ = Server{}
	if err := loop.loop_init(&s.lp, opt.capacity, size_of(Conn_State), allocator); err != .None {
		return err
	}
	s.allocator = allocator
	s.options = opt
	s.router = opt.router
	s.handler = opt.handler
	s.upgrade = opt.upgrade
	s.conns = make([dynamic]^Conn_State, 0, 32, allocator)
	s.extras = make([dynamic]^Conn_Extra, 0, 32, allocator)
	s.ctx = loop.Context{
		ext_size = size_of(Conn_State),
		max_backpressure = opt.max_backpressure,
		on_open = conn_open,
		on_data = conn_data,
		on_writable = conn_writable,
		on_close = conn_close,
		on_end = conn_end,
		on_timeout = conn_timeout,
	}
	s.lp.user_data = s
	s.initialized = true
	return .None
}

// server_listen binds the server endpoint. Port zero requests an
// ephemeral port; read it with server_local_port.
@(require_results)
server_listen :: proc (s: ^Server, ep: net.Endpoint, reuse_port := false) -> loop.Error {
	if s == nil || !s.initialized || s.listening {
		return .Invalid
	}
	// TLS insertion point: a future https server would wrap the loop's
	// receive/write transforms (see net/loop README) before HTTP parsing.
	sock, err := loop.listen(&s.lp, &s.ctx, ep, reuse_port)
	if err != .None {
		return err
	}
	s.listener = sock
	s.listening = true
	return .None
}

// server_listen_unix accepts from a listener made by loop.unix_open, which the caller closes
// with loop.unix_close. On Linux several servers, one per thread, may share one listener.
@(require_results)
server_listen_unix :: proc (s: ^Server, listener: ^loop.Unix_Listener) -> loop.Error {
	if s == nil || !s.initialized || s.listening {
		return .Invalid
	}
	sock, err := loop.listen_shared(&s.lp, &s.ctx, listener)
	if err != .None {
		return err
	}
	s.listener = sock
	s.listening = true
	s.local_listener = true
	return .None
}

// server_local_port reports the port bound by server_listen.
@(require_results)
server_local_port :: proc (s: ^Server) -> (int, loop.Error) {
	if s == nil || !s.initialized || !s.listening || s.local_listener {
		return 0, .Invalid
	}
	return loop.local_port(&s.lp, s.listener)
}

// server_run blocks on the loop until server_stop or no work remains. After server_drain that
// is the last connection; an error of the drain's accept is returned then.
@(require_results)
server_run :: proc (s: ^Server) -> loop.Error {
	if s == nil || !s.initialized {
		return .Invalid
	}
	err := loop.loop_run(&s.lp)
	if err == .None {
		err = s.drain_error
	}
	return err
}

@(private)
stop_job :: proc (l: ^loop.Loop, data: rawptr) {
	_ = data
	// A hard stop ends a drain: what is left is closed here, so unfinished requests hear on_aborted.
	if s := cast(^Server)l.user_data; s != nil && s.draining {
		close_all_conns(s)
	}
	loop.loop_stop(l)
}

// server_stop is thread-safe: it queues loop_stop on the owner thread.
@(require_results)
server_stop :: proc (s: ^Server) -> loop.Error {
	if s == nil || !s.initialized {
		return .Invalid
	}
	return loop.loop_defer(&s.lp, stop_job, nil)
}

// server_loop exposes the underlying loop for timers and deferred jobs.
server_loop :: proc (s: ^Server) -> ^loop.Loop {
	if s == nil || !s.initialized {
		return nil
	}
	return &s.lp
}

// server_connection_count reports live accepted connections (including
// upgraded ones) on the owner thread.
@(require_results)
server_connection_count :: proc (s: ^Server) -> int {
	if s == nil || !s.initialized {
		return 0
	}
	return len(s.conns)
}

// server_destroy releases the loop and every connection buffer. Call
// after server_run returns, on the owner thread.
server_destroy :: proc (s: ^Server) {
	if s == nil || !s.initialized {
		return
	}
	for x in s.extras {
		free_conn_buffers(x)
		free(x, s.allocator)
	}
	delete(s.extras)
	delete(s.conns)
	loop.loop_destroy(&s.lp)
	s^ = {}
}

// serve is the high-level one-call server: init, listen (using
// options.reuse_port), run until stopped, destroy. It blocks the calling
// thread; start one thread per core for multi-core reuse_port serving.
@(require_results)
serve :: proc (ep: net.Endpoint, options: Server_Options, allocator := context.allocator) -> loop.Error {
	s: Server
	if err := server_init(&s, options, allocator); err != .None {
		return err
	}
	defer server_destroy(&s)
	if err := server_listen(&s, ep, options.reuse_port); err != .None {
		return err
	}
	return server_run(&s)
}
