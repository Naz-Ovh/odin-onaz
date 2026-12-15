package ws_server

// Shared connection core for both roles: loop hooks, codec feed
// processing (zero-copy messages, auto pong, close handshake),
// idle/close timers and connection cleanup. The loop receive
// buffer is mutable and the codec unmasks it in place, exactly as
// in uWebSockets.

import "base:runtime"
import loop "onaz:net/loop"
import wc "onaz:net/ws/codec"

// conn_from_socket returns the Conn stored in the socket extension
// (8 bytes; the loop must be initialised with max_ext_size >= 8),
// or nil when the socket is not ours or is already closed.
conn_from_socket :: proc(l: ^loop.Loop, s: loop.Socket) -> ^Conn {
	ext := loop.socket_ext(l, s)
	if ext == nil {
		return nil
	}
	p := cast(^rawptr)ext
	return cast(^Conn)p^
}

store_conn :: proc(l: ^loop.Loop, s: loop.Socket, c: ^Conn) -> bool {
	ext := loop.socket_ext(l, s)
	if ext == nil {
		return false
	}
	p := cast(^rawptr)ext
	p^ = rawptr(c)
	return true
}

// conn_socket returns the loop handle for c.
conn_socket :: proc(c: ^Conn) -> loop.Socket {
	if c == nil {
		return 0
	}
	return c.sock
}

// conn_is_open reports whether c can currently send data messages.
conn_is_open :: proc(c: ^Conn) -> bool {
	return c != nil && !c.cleaned && !c.dead && !c.close_sent && c.state == .Open
}

// selected_subprotocol returns the negotiated subprotocol (owned by
// the connection; valid until it closes) or "".
selected_subprotocol :: proc(c: ^Conn) -> string {
	if c == nil {
		return ""
	}
	return c.selected_sp
}

arm_timer :: proc(c: ^Conn, purpose: Timer_Purpose, seconds: int) {
	c.timer_purpose = purpose
	if seconds > 0 && !c.cleaned {
		_ = loop.timeout(c.loop_ptr, c.sock, seconds)
	}
}

arm_idle :: proc(c: ^Conn) {
	if c.idle_secs > 0 && !c.cleaned && !c.close_sent {
		arm_timer(c, .Idle, c.idle_secs)
	}
}

on_activity :: proc(c: ^Conn) {
	c.ping_pending = false
	if c.timer_purpose == .Idle {
		arm_idle(c)
	}
}

// notify_close invokes the user's on_close exactly once.
notify_close :: proc(c: ^Conn, code: u16, reason: []u8) {
	if c.notified {
		return
	}
	c.notified = true
	if c.handlers.on_close != nil {
		c.handlers.on_close(c.handlers.user_data, c, code, reason)
	}
}

// codec_fail_code maps a fatal codec error to its close code.
codec_fail_code :: proc(err: wc.Error) -> u16 {
	switch err {
	case .Too_Large:
		return 1009
	case .UTF8:
		return 1007
	case .Protocol, .Handshake, .Deflate, .Invalid_Argument, .Buffer_Too_Small:
		return 1002
	case .Out_Of_Memory:
		return 1011
	case .None, .Need_More:
		return 1002
	}
	return 1002
}

// fail_with_code sends a Close frame (best effort), notifies, and
// starts write-side shutdown once queued bytes flush.
fail_with_code :: proc(c: ^Conn, code: u16) {
	if c.cleaned || c.dead {
		return
	}
	c.dead = true
	if !c.close_sent {
		send_close_frame(c, code, nil)
	}
	notify_close(c, code, nil)
	if len(c.pending) - c.pending_start == 0 {
		_ = loop.shutdown(c.loop_ptr, c.sock)
	} else {
		arm_timer(c, .Close, c.close_timeout_secs)
	}
}

// process_feed runs the codec over one received chunk, in place.
process_feed :: proc(c: ^Conn, data: []u8) {
	off := 0
	for off < len(data) {
		if c.cleaned || c.dead {
			return
		}
		consumed, ev, err := wc.feed(&c.codec, data[off:])
		off += consumed
		if err != .None && err != .Need_More {
			fail_with_code(c, codec_fail_code(err))
			return
		}
		if ev == nil {
			// Need_More: partial frame stored in the codec, or a
			// non-final fragment. Continue with the rest, if any.
			if consumed == 0 && off < len(data) {
				return
			}
			continue
		}
		switch e in ev {
		case wc.Message:
			on_activity(c)
			if c.handlers.on_message != nil {
				kind := Message_Kind.Text if e.kind == .Text else Message_Kind.Binary
				c.handlers.on_message(c.handlers.user_data, c, kind, e.data)
			}
		case wc.Ping:
			on_activity(c)
			if !c.close_sent {
				write_control(c, .Pong, e.data)
			}
		case wc.Pong:
			on_activity(c)
			if c.handlers.on_pong != nil {
				c.handlers.on_pong(c.handlers.user_data, c, e.data)
			}
		case wc.Close:
			on_activity(c)
			c.close_received = true
			c.state = .Closing
			if !c.close_sent {
				reply_code: u16 = e.code
				if reply_code == 1005 {
					reply_code = 0
				}
				send_close_frame(c, reply_code, nil)
			}
			notify_close(c, e.code, e.reason)
			if len(c.pending) - c.pending_start == 0 && !c.cleaned {
				_ = loop.shutdown(c.loop_ptr, c.sock)
			} else if !c.cleaned {
				arm_timer(c, .Close, c.close_timeout_secs)
			}
			return
		}
	}
}

// ---------------- loop hooks (shared) ----------------

hook_open :: proc(l: ^loop.Loop, s: loop.Socket) {
	c := conn_from_socket(l, s)
	if c == nil {
		// Client sockets always have their Conn stored by connect
		// before on_open can fire; a nil here means a foreign socket.
		loop.close(l, s)
		return
	}
	c.sock = s
	c.loop_ptr = l
	if c.role == .Client {
		client_write_handshake(c)
	}
}

hook_open_server :: proc(l: ^loop.Loop, s: loop.Socket) {
	// Server connection context hook: accepted sockets (net/loop
	// inherits the listener context) and upgrade_context sockets
	// allocate their pending Conn here. The owning Server comes
	// from the loop hub (see hub.odin). Accepted sockets may also
	// arrive with a Conn already stored; that case is handled first.
	c := conn_from_socket(l, s)
	if c != nil {
		c.sock = s
		c.loop_ptr = l
		return
	}
	srv := server_for_loop(l)
	if srv == nil {
		loop.close(l, s)
		return
	}
	nc := new_conn(l, s, srv.allocator)
	if nc == nil {
		loop.close(l, s)
		return
	}
	nc.server = srv
	nc.role = .Server
	nc.handlers = srv.opts.handlers
	nc.bp_limit = srv.opts.max_backpressure
	nc.close_on_bp = srv.opts.close_on_backpressure_limit
	nc.idle_secs = srv.opts.idle_timeout_secs
	nc.ping_on_idle = srv.opts.ping_on_idle
	nc.close_timeout_secs = srv.opts.close_timeout_secs
	nc.handshake_max = srv.opts.handshake_max_bytes
	if !store_conn(l, s, nc) {
		free_conn(nc)
		loop.close(l, s)
		return
	}
	append_client(srv, nc)
}

hook_data :: proc(l: ^loop.Loop, s: loop.Socket, data: []u8) {
	c := conn_from_socket(l, s)
	if c == nil || c.cleaned {
		return
	}
	if c.state == .Open || c.state == .Closing {
		if c.codec_ready {
			process_feed(c, data)
		}
		return
	}
	// Handshake state: accumulate into the bounded buffer, then try.
	prev_len := len(c.hs_buf)
	grown, ok := buf_append(c.hs_buf, data, c.allocator)
	c.hs_buf = grown
	if !ok || len(c.hs_buf) > c.handshake_max && len(c.hs_buf) > prev_len {
		// Bounded: only the head counts; an over-long accumulation
		// without a complete head is a 400. The parsers below also
		// enforce the cap and report Too_Large.
		if len(c.hs_buf) > c.handshake_max {
			handshake_reject(c)
			return
		}
	}
	if c.role == .Server {
		try_server_handshake(c, prev_len)
	} else {
		try_client_handshake(c, prev_len)
	}
}

hook_writable :: proc(l: ^loop.Loop, s: loop.Socket) {
	c := conn_from_socket(l, s)
	if c == nil || c.cleaned {
		return
	}
	flush_pending(c)
}

hook_close :: proc(l: ^loop.Loop, s: loop.Socket) {
	c := conn_from_socket(l, s)
	if c == nil || c.cleaned {
		return
	}
	cleanup_conn(c, 1006, nil)
}

hook_end :: proc(l: ^loop.Loop, s: loop.Socket) {
	c := conn_from_socket(l, s)
	if c == nil || c.cleaned {
		return
	}
	if c.close_received || c.close_sent {
		_ = loop.shutdown(l, s)
		return
	}
	loop.close(l, s)
}

hook_timeout :: proc(l: ^loop.Loop, s: loop.Socket) {
	c := conn_from_socket(l, s)
	if c == nil || c.cleaned {
		return
	}
	switch c.timer_purpose {
	case .Idle:
		if c.close_sent || c.state != .Open {
			return
		}
		if c.ping_on_idle && !c.ping_pending {
			c.ping_pending = true
			write_control(c, .Ping, transmute([]u8)string("ping"))
			arm_idle(c)
			return
		}
		_ = end(c, 1001)
	case .Close:
		loop.close(l, s)
	case .None:
	}
}

hook_connect_error :: proc(l: ^loop.Loop, s: loop.Socket) {
	c := conn_from_socket(l, s)
	if c == nil || c.cleaned {
		return
	}
	c.dead = true
	// The loop closes the socket right after this hook, which runs
	// cleanup (and the 1006 notification) exactly once.
}

// new_conn allocates a zeroed Conn. The codec is initialised at
// handshake completion.
new_conn :: proc(l: ^loop.Loop, s: loop.Socket, allocator: runtime.Allocator) -> ^Conn {
	c, aerr := new(Conn, allocator)
	if aerr != nil || c == nil {
		return nil
	}
	c^ = Conn{loop_ptr = l, sock = s, allocator = allocator, state = .Handshake}
	return c
}

free_conn :: proc(c: ^Conn) {
	if c == nil {
		return
	}
	allocator := c.allocator
	free_owned_conn_buffers(c)
	free(c, allocator)
}

free_owned_conn_buffers :: proc(c: ^Conn) {
	a := c.allocator
	delete(c.hs_buf, a)
	delete(c.pending, a)
	delete(c.enc_scratch, a)
	for p in c.pub_queue {
		delete(p.data, a)
	}
	delete(c.pub_queue, a)
	free_string(c.host, a)
	free_string(c.path, a)
	// hs_key views hs_key_buf inside the Conn; not owned.
	free_string(c.selected_sp, a)
	for sp in c.offered_sp {
		free_string(sp, a)
	}
	delete(c.offered_sp, a)
	for h in c.offered_hdr {
		free_string(h.name, a)
		free_string(h.value, a)
	}
	delete(c.offered_hdr, a)
	for sub in c.subs {
		free_string(sub, a)
	}
	delete(c.subs, a)
}

// cleanup_conn unsubscribes, unregisters, notifies (once) and frees.
// It runs from the loop on_close hook, or directly when a client
// connect fails synchronously before adoption.
cleanup_conn :: proc(c: ^Conn, notify_code: u16, reason: []u8) {
	if c.cleaned {
		return
	}
	c.cleaned = true
	c.state = .Closed
	c.dead = true
	srv := c.server
	if srv != nil {
		for topic_name in c.subs {
			topic_remove_sub(srv, topic_name, c)
		}
		remove_client(srv, c)
		// Free queued publications and unregister from the dirty list
		// before the Conn can be reaped (see hub.odin).
		for p in c.pub_queue {
			delete(p.data, srv.allocator)
		}
		delete(c.pub_queue, srv.allocator)
		c.pub_queue = nil
		remove_dirty(srv, c)
	}
	if c.codec_ready {
		wc.codec_destroy(&c.codec)
		c.codec_ready = false
	}
	notify_close(c, notify_code, reason)
	defer_or_free(c)
}

// append_client registers a server connection (manual slice growth
// with the server allocator; uses context append primitives on a
// dynamic-free slice via reserve+resize through make+copy).
append_client :: proc(srv: ^Server, c: ^Conn) {
	grown, ok := buf_append_conn(srv.clients, c, srv.allocator)
	if ok {
		srv.clients = grown
	}
}

buf_append_conn :: proc(buf: []^Conn, c: ^Conn, allocator: runtime.Allocator) -> ([]^Conn, bool) {
	need := len(buf) + 1
	grown, aerr := make([]^Conn, need, allocator)
	if aerr != nil {
		return buf, false
	}
	copy(grown, buf)
	grown[len(buf)] = c
	delete(buf, allocator)
	return grown, true
}

remove_client :: proc(srv: ^Server, c: ^Conn) {
	for ci in 0 ..< len(srv.clients) {
		if srv.clients[ci] == c {
			srv.clients[ci] = srv.clients[len(srv.clients) - 1]
			srv.clients = srv.clients[:len(srv.clients) - 1]
			return
		}
	}
}