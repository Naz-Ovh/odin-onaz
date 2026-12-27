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

conn_allocator :: #force_inline proc(c: ^Conn) -> runtime.Allocator {
	if c.server != nil {
		return c.server.allocator
	}
	if c.ext != nil {
		return c.ext.allocator
	}
	return context.allocator
}

conn_handshake_max :: #force_inline proc(c: ^Conn) -> int {
	if c.server != nil {
		return c.server.opts.handshake_max_bytes
	}
	if c.ext != nil {
		return c.ext.handshake_max
	}
	return DEFAULT_HANDSHAKE_MAX
}

conn_close_timeout :: #force_inline proc(c: ^Conn) -> int {
	if c.server != nil {
		return c.server.opts.close_timeout_secs
	}
	if c.ext != nil {
		return c.ext.close_timeout_secs
	}
	return DEFAULT_CLOSE_TIMEOUT_SECS
}

@(private)
EMPTY_HANDLERS: Handlers

// conn_handlers returns the live handler table for c: the server's
// options table or one given to adopt for server connections, or the
// connection's own copy (inside Conn_Ext) for clients.
conn_handlers :: #force_inline proc(c: ^Conn) -> ^Handlers {
	if c.handlers != nil {
		return c.handlers
	}
	return &EMPTY_HANDLERS
}

// ensure_ext makes sure c.ext exists. Server connections allocate it
// for the handshake and release it again when idle if nothing lives in
// it; any later operation that needs codec/send/sub state calls this.
@(require_results)
ensure_ext :: proc(c: ^Conn) -> bool {
	if c.ext != nil {
		return true
	}
	alloc := conn_allocator(c)
	e, aerr := new(Conn_Ext, alloc)
	if aerr != nil || e == nil {
		return false
	}
	e^ = Conn_Ext{}
	e.allocator = alloc
	c.ext = e
	return true
}

// ensure_codec lazily initializes the codec inside c.ext (no heap work
// for a plain codec_init). Server connections without a negotiated
// extension initialize it on their first received chunk.
@(require_results)
ensure_codec :: proc(c: ^Conn) -> bool {
	if !ensure_ext(c) {
		return false
	}
	e := c.ext
	if e.codec_initialized {
		return true
	}
	max_message := c.ext.max_payload
	if c.server != nil {
		max_message = c.max_payload
	}
	copts := wc.Options{max_message = max_message}
	if cerr := wc.codec_init(&e.codec, c.role, copts, e.allocator); cerr != .None {
		return false
	}
	e.codec_initialized = true
	return true
}

// release_ext frees every resource in c.ext and the extension itself.
release_ext :: proc(c: ^Conn) {
	e := c.ext
	if e == nil {
		return
	}
	a := e.allocator
	if c.handlers == &e.handlers {
		c.handlers = nil
	}
	if e.codec_initialized {
		wc.codec_destroy(&e.codec)
	}
	delete(e.hs_buf, a)
	delete(e.pending, a)
	delete(e.enc_scratch, a)
	delete(e.send_batch, a)
	delete(e.pub_queue, a)
	free_string(e.host, a)
	free_string(e.path, a)
	free_string(e.selected_sp, a)
	for sp in e.offered_sp {
		free_string(sp, a)
	}
	delete(e.offered_sp, a)
	for h in e.offered_hdr {
		free_string(h.name, a)
		free_string(h.value, a)
	}
	delete(e.offered_hdr, a)
	for sub in e.subs {
		free_string(sub, a)
	}
	delete(e.subs, a)
	free(e, a)
	c.ext = nil
}

// maybe_release_idle_ext drops a server connection's extension after
// its handshake when nothing in it is still live: no negotiated
// deflate/subprotocol, no leftover codec, send buffer, subscription or
// queued publication. The Conn core stays valid and re-allocates the
// extension lazily on the next data/send/subscribe.
maybe_release_idle_ext :: proc(c: ^Conn) {
	if c.role != .Server || c.deflate_on {
		return
	}
	e := c.ext
	if e == nil {
		return
	}
	if e.codec_initialized || e.pending != nil || e.enc_scratch != nil ||
	   e.send_batch != nil || e.pub_queue != nil || len(e.subs) > 0 ||
	   len(e.selected_sp) > 0 || e.batch_active || len(e.hs_key) > 0 {
		return
	}
	release_ext(c)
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
	if c == nil || c.ext == nil {
		return ""
	}
	return c.ext.selected_sp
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
	h := conn_handlers(c)
	if h.on_close != nil {
		h.on_close(h.user_data, c, code, reason)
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
	// Flush the receive-chunk batch (earlier responses plus the Close
	// frame) before deciding whether the socket can shut down now.
	_ = flush_batch(c)
	notify_close(c, code, nil)
	if c.ext == nil || len(c.ext.pending) - c.ext.pending_start == 0 {
		_ = loop.shutdown(c.loop_ptr, c.sock)
	} else {
		arm_timer(c, .Close, conn_close_timeout(c))
	}
}

// process_feed runs the codec over one received chunk, in place.
process_feed :: proc(c: ^Conn, data: []u8) {
	if !ensure_codec(c) {
		fail_with_code(c, 1011)
		return
	}
	// Batch all writes produced while consuming this receive chunk
	// (echo responses, pongs, close replies) into one buffer and hand
	// it to the loop once at the chunk boundary; a large backlog
	// flushes earlier at BATCH_FLUSH_LIMIT.
	e := c.ext
	h := conn_handlers(c)
	e.batch_active = true
	e.batch_wrote_loop = false
	defer {
		e.batch_active = false
		if e.send_batch_len > 0 {
			if !c.cleaned {
				_ = flush_batch(c)
			} else {
				e.send_batch_len = 0
			}
		}
	}
	off := 0
	for off < len(data) {
		if c.cleaned || c.dead {
			return
		}
		consumed, ev, err := wc.feed(&e.codec, data[off:])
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
			if h.on_message != nil {
				kind := Message_Kind.Text if e.kind == .Text else Message_Kind.Binary
				h.on_message(h.user_data, c, kind, e.data)
			}
		case wc.Ping:
			on_activity(c)
			if !c.close_sent {
				write_control(c, .Pong, e.data)
			}
		case wc.Pong:
			on_activity(c)
			if h.on_pong != nil {
				h.on_pong(h.user_data, c, e.data)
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
			_ = flush_batch(c)
			notify_close(c, e.code, e.reason)
			if c.ext != nil && len(c.ext.pending) - c.ext.pending_start == 0 && !c.cleaned {
				_ = loop.shutdown(c.loop_ptr, c.sock)
			} else if !c.cleaned {
				arm_timer(c, .Close, conn_close_timeout(c))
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
	nc := new_server_conn(srv, l, s)
	if nc == nil {
		loop.close(l, s)
		return
	}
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
	if !ensure_ext(c) {
		loop.close(l, s)
		return
	}
	e := c.ext
	prev_len := len(e.hs_buf)
	grown, ok := buf_append(e.hs_buf, data, conn_allocator(c))
	e.hs_buf = grown
	if !ok || len(e.hs_buf) > conn_handshake_max(c) && len(e.hs_buf) > prev_len {
		// Bounded: only the head counts; an over-long accumulation
		// without a complete head is a 400. The parsers below also
		// enforce the cap and report Too_Large.
		if len(e.hs_buf) > conn_handshake_max(c) {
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
	c^ = Conn{loop_ptr = l, sock = s, state = .Handshake}
	return c
}

// new_server_conn allocates the Conn of a server socket in handshake state, with the server's settings.
new_server_conn :: proc(srv: ^Server, l: ^loop.Loop, s: loop.Socket) -> ^Conn {
	nc := new_conn(l, s, srv.allocator)
	if nc == nil {
		return nil
	}
	nc.server = srv
	nc.role = .Server
	nc.handlers = &srv.opts.handlers
	nc.max_payload = srv.opts.max_payload
	nc.bp_limit = srv.opts.max_backpressure
	nc.close_on_bp = srv.opts.close_on_backpressure_limit
	nc.idle_secs = srv.opts.idle_timeout_secs
	nc.ping_on_idle = srv.opts.ping_on_idle
	return nc
}

free_conn :: proc(c: ^Conn) {
	if c == nil {
		return
	}
	allocator := conn_allocator(c)
	free_owned_conn_buffers(c)
	free(c, allocator)
}

free_owned_conn_buffers :: proc(c: ^Conn) {
	release_ext(c)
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
		if c.ext != nil {
			for topic_name in c.ext.subs {
				topic_remove_sub(srv, topic_name, c)
			}
		}
		remove_client(srv, c)
		if c.ext != nil {
			// Drop this connection's queued publication references (the
			// shared frames are owned by the Server batch) and unregister
			// from the dirty list before the Conn can be reaped.
			delete(c.ext.pub_queue, srv.allocator)
			c.ext.pub_queue = nil
			c.ext.pub_queue_len = 0
			remove_dirty(srv, c)
		}
	}
	if c.codec_ready {
		if c.ext != nil && c.ext.codec_initialized {
			wc.codec_destroy(&c.ext.codec)
			c.ext.codec_initialized = false
		}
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