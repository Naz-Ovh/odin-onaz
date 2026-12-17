package smtp

import "core:mem"
import "core:net"
import "onaz:net/loop"

@(private)
Conn_State :: struct {
	server:           ^Server,
	sock:             loop.Socket,
	session:          ^Server_Session,
	out_sent:         int,
	shutdown_started: bool,
	peer_ended:       bool,
	closed:           bool,
}

// Server is one single-threaded SMTP server owning an onaz:net/loop instance.
// Initialize, listen and run it on the loop owner thread; stop it with
// server_stop from any thread and destroy it on the owner thread.
Server :: struct {
	lp:          loop.Loop,
	ctx:         loop.Context,
	options:     Server_Options,
	callbacks:   Server_Callbacks,
	allocator:   mem.Allocator,
	sessions:    [dynamic]^Server_Session,
	listener:    loop.Socket,
	initialized: bool,
	listening:   bool,
}

// server_init initializes a loop-backed SMTP server on the calling thread.
@(require_results)
server_init :: proc(s: ^Server, options: Server_Options, callbacks: Server_Callbacks, allocator := context.allocator) -> loop.Error {
	if s == nil || s.initialized {
		return .Invalid
	}
	opt, ok := normalize_server_options(options)
	if !ok {
		return .Invalid
	}
	s^ = Server{}
	s.options = opt
	s.callbacks = callbacks
	s.allocator = allocator
	if err := loop.loop_init(&s.lp, opt.capacity, size_of(Conn_State), allocator); err != .None {
		return err
	}
	s.sessions = make([dynamic]^Server_Session, 0, 0, allocator)
	s.ctx = loop.Context{
		ext_size = size_of(Conn_State),
		max_backpressure = opt.max_backpressure,
		on_open = conn_open,
		on_data = conn_data,
		on_writable = conn_writable,
		on_close = conn_close,
		on_end = conn_end,
	}
	s.lp.user_data = s
	s.initialized = true
	return .None
}

// server_listen binds the SMTP endpoint. Port zero picks an ephemeral port.
@(require_results)
server_listen :: proc(s: ^Server, ep: net.Endpoint, reuse_port := false) -> loop.Error {
	if s == nil || !s.initialized || s.listening {
		return .Invalid
	}
	sock, err := loop.listen(&s.lp, &s.ctx, ep, reuse_port)
	if err != .None {
		return err
	}
	s.listener = sock
	s.listening = true
	return .None
}

// server_start initializes and listens in one call; run it with server_run.
@(require_results)
server_start :: proc(s: ^Server, options: Server_Options, callbacks: Server_Callbacks, ep: net.Endpoint, allocator := context.allocator, reuse_port := false) -> loop.Error {
	if err := server_init(s, options, callbacks, allocator); err != .None {
		return err
	}
	if err := server_listen(s, ep, reuse_port); err != .None {
		server_destroy(s)
		return err
	}
	return .None
}

// server_local_port reports the port bound by server_listen.
@(require_results)
server_local_port :: proc(s: ^Server) -> (int, loop.Error) {
	if s == nil || !s.initialized || !s.listening {
		return 0, .Invalid
	}
	return loop.local_port(&s.lp, s.listener)
}

// server_run blocks on the loop until server_stop or no work remains.
@(require_results)
server_run :: proc(s: ^Server) -> loop.Error {
	if s == nil || !s.initialized {
		return .Invalid
	}
	return loop.loop_run(&s.lp)
}

@(private)
stop_job :: proc(l: ^loop.Loop, data: rawptr) {
	_ = data
	loop.loop_stop(l)
}

// server_stop is thread-safe: it defers loop_stop to the owner thread.
@(require_results)
server_stop :: proc(s: ^Server) -> loop.Error {
	if s == nil || !s.initialized {
		return .Invalid
	}
	return loop.loop_defer(&s.lp, stop_job, nil)
}

// server_loop exposes the underlying loop for timers and deferred jobs.
server_loop :: proc(s: ^Server) -> ^loop.Loop {
	if s == nil || !s.initialized {
		return nil
	}
	return &s.lp
}

// server_connection_count reports live accepted connections on the owner thread.
@(require_results)
server_connection_count :: proc(s: ^Server) -> int {
	if s == nil || !s.initialized {
		return 0
	}
	return len(s.sessions)
}

// server_destroy releases remaining sessions, the loop and all buffers. Call
// after server_run returns, on the owner thread.
server_destroy :: proc(s: ^Server) {
	if s == nil || !s.initialized {
		return
	}
	alloc := s.allocator
	for sess in s.sessions {
		if sess != nil {
			server_session_destroy(sess)
			free(sess, alloc)
		}
	}
	if s.sessions != nil {
		delete(s.sessions)
	}
	loop.loop_destroy(&s.lp)
	s^ = {}
}

@(private)
flush_session :: proc(c: ^Conn_State) -> bool {
	sess := c.session
	srv := c.server
	if sess == nil || srv == nil || c.closed {
		return false
	}
	for c.out_sent < len(sess.out) {
		n, err := loop.write(&srv.lp, c.sock, sess.out[c.out_sent:])
		c.out_sent += n
		if err == .Backpressure {
			return true
		}
		if err != .None {
			return false
		}
	}
	if c.out_sent >= len(sess.out) {
		clear(&sess.out)
		c.out_sent = 0
	}
	if c.out_sent == 0 && (sess.closed || sess.starttls_requested || c.peer_ended) && !c.shutdown_started {
		c.shutdown_started = true
		_ = loop.shutdown(&srv.lp, c.sock)
	}
	return true
}

@(private)
conn_open :: proc(l: ^loop.Loop, sock: loop.Socket) {
	srv := cast(^Server)l.user_data
	ext := loop.socket_ext(l, sock)
	if srv == nil || ext == nil {
		loop.close(l, sock)
		return
	}
	c := cast(^Conn_State)ext
	c^ = Conn_State{server = srv, sock = sock}
	sess := new(Server_Session, srv.allocator)
	if sess == nil {
		c.closed = true
		loop.close(l, sock)
		return
	}
	if e := server_session_init(sess, srv.options, srv.callbacks, srv.allocator); e != .None {
		free(sess, srv.allocator)
		c.closed = true
		loop.close(l, sock)
		return
	}
	sess.list_index = len(srv.sessions)
	if _, aerr := append(&srv.sessions, sess); aerr != nil {
		server_session_destroy(sess)
		free(sess, srv.allocator)
		c.closed = true
		loop.close(l, sock)
		return
	}
	c.session = sess
	if !flush_session(c) {
		c.closed = true
		loop.close(l, sock)
	}
}

@(private)
conn_data :: proc(l: ^loop.Loop, sock: loop.Socket, data: []u8) {
	srv := cast(^Server)l.user_data
	ext := loop.socket_ext(l, sock)
	if srv == nil || ext == nil {
		return
	}
	c := cast(^Conn_State)ext
	if c.closed || c.shutdown_started || c.session == nil {
		return
	}
	sess := c.session
	_, err := server_session_feed(sess, data)
	if err != .None {
		c.closed = true
		loop.close(l, sock)
		return
	}
	if len(sess.out) > srv.options.max_output_bytes {
		c.closed = true
		loop.close(l, sock)
		return
	}
	if !flush_session(c) {
		c.closed = true
		loop.close(l, sock)
	}
}

@(private)
conn_writable :: proc(l: ^loop.Loop, sock: loop.Socket) {
	srv := cast(^Server)l.user_data
	ext := loop.socket_ext(l, sock)
	if srv == nil || ext == nil {
		return
	}
	c := cast(^Conn_State)ext
	if c.closed || c.session == nil {
		return
	}
	if !flush_session(c) {
		c.closed = true
		loop.close(l, sock)
	}
}

@(private)
conn_end :: proc(l: ^loop.Loop, sock: loop.Socket) {
	srv := cast(^Server)l.user_data
	ext := loop.socket_ext(l, sock)
	if srv == nil || ext == nil {
		return
	}
	c := cast(^Conn_State)ext
	if c.closed {
		return
	}
	c.peer_ended = true
	if !flush_session(c) {
		c.closed = true
		loop.close(l, sock)
	}
}

@(private)
conn_close :: proc(l: ^loop.Loop, sock: loop.Socket) {
	srv := cast(^Server)l.user_data
	ext := loop.socket_ext(l, sock)
	if ext == nil {
		return
	}
	c := cast(^Conn_State)ext
	c.closed = true
	sess := c.session
	c.session = nil
	if sess == nil {
		return
	}
	if srv != nil {
		idx := sess.list_index
		if idx >= 0 && idx < len(srv.sessions) {
			last := len(srv.sessions) - 1
			if idx != last {
				moved := srv.sessions[last]
				srv.sessions[idx] = moved
				if moved != nil {
					moved.list_index = idx
				}
			}
			if rerr := resize(&srv.sessions, last); rerr != nil {
				// Shrinking cannot fail; keep consistent if it did.
			}
		}
		server_session_destroy(sess)
		free(sess, srv.allocator)
	}
}
