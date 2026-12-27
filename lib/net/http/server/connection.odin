package server

import "onaz:net/http/parse"
import "onaz:net/loop"

Input_State :: enum u8 {
	Head,
	Body_Length,
	Body_Chunked,
	Wait_Response,
	Paused_Length,
	Paused_Chunked,
	Held_Length,
	Held_Chunked,
	Discard,
}

Timer_Kind :: enum u8 {
	None,
	Idle,
	Header,
	Body,
}

// Conn_Extra holds per-request parse and response state. Connections acquire
// one from the server pool when data arrives and return it once idle, so an
// idle keep-alive connection only occupies the loop slot and Conn_State.
Conn_Extra :: struct {
	next_free:      ^Conn_Extra,
	// tail is set for a request with an Upgrade header: the bytes after its head in the buffer
	// being parsed. Only response_take_over reads it, while on_request runs.
	tail:           []u8,
	resp:           Resp_State,
	req:            Request,
	handler:        Handler,
	head_buf:       [dynamic]u8,
	carry:          [dynamic]u8,
	body_remaining: u64,
	body_bytes:     u64,
	input_state:    Input_State,
	in_feed:        bool,
	in_data:        bool,
	in_cork:        bool,
	body_present:   bool,
	body_complete:  bool,
	body_last_sent: bool,
	chunk_dec:      parse.Chunked_Decoder,
}

// Conn_State is the small persistent socket extension. It stays resident for
// the whole connection; request-sized state lives in Conn_Extra.
Conn_State :: struct {
	server:            ^Server,
	sock:              loop.Socket,
	list_index:        int,
	extra:             ^Conn_Extra,
	upgrade_user_data: rawptr,
	seq:               u64,
	timer_kind:        Timer_Kind,
	closed:            bool,
	upgraded:          bool,
	peer_ended:        bool,
	shutdown_started:  bool,
	shutdown_pending:  bool,
	draining:          bool, // The server drains: every request that starts here ends the connection.
	peer_addr:         [16]u8,
	peer_kind:         Peer_Cache_Kind,
}

@(private)
free_conn_buffers :: proc (x: ^Conn_Extra) {
	if x == nil {
		return
	}
	if x.head_buf != nil {
		delete(x.head_buf)
		x.head_buf = {}
	}
	if x.carry != nil {
		delete(x.carry)
		x.carry = {}
	}
	resp_release_buffers(&x.resp)
}

@(private)
acquire_extra :: proc (c: ^Conn_State) -> (x: ^Conn_Extra, ok: bool) {
	if c.extra != nil {
		return c.extra, true
	}
	srv := c.server
	if srv == nil {
		return nil, false
	}
	if srv.extra_free != nil {
		x = srv.extra_free
		srv.extra_free = x.next_free
		x.next_free = nil
	} else {
		x = new(Conn_Extra, srv.allocator)
		if x == nil {
			return nil, false
		}
		x^ = {}
		if _, aerr := append(&srv.extras, x); aerr != nil {
			free(x, srv.allocator)
			return nil, false
		}
	}
	c.extra = x
	return x, true
}

@(private)
release_extra :: proc (c: ^Conn_State) {
	x := c.extra
	if x == nil {
		return
	}
	c.extra = nil
	extra_reset_idle(x)
	if c.server != nil {
		x.next_free = c.server.extra_free
		c.server.extra_free = x
	}
}

@(private)
extra_reset_idle :: proc (x: ^Conn_Extra) {
	free_conn_buffers(x)
	x.input_state = .Head
	x.body_remaining = 0
	x.chunk_dec = {}
	x.body_present = false
	x.body_complete = false
	x.body_last_sent = false
	x.body_bytes = 0
	x.in_feed = false
	x.in_data = false
	x.in_cork = false
	x.handler = {}
	resp_reset_state(&x.resp)
}

// release_idle_extra returns an extra whose reset_for_next already ran: it
// only drops retained buffer capacity and clears the per-callback flags.
@(private)
release_idle_extra :: proc (c: ^Conn_State) {
	x := c.extra
	if x == nil {
		return
	}
	c.extra = nil
	if x.head_buf != nil {
		delete(x.head_buf)
		x.head_buf = {}
	}
	if x.carry != nil {
		delete(x.carry)
		x.carry = {}
	}
	x.in_feed = false
	x.in_data = false
	x.in_cork = false
	if c.server != nil {
		x.next_free = c.server.extra_free
		c.server.extra_free = x
	}
}

@(private)
maybe_release_extra :: proc (c: ^Conn_State) {
	x := c.extra
	if x == nil {
		return
	}
	if c.closed || c.upgraded || c.shutdown_started || c.peer_ended || c.shutdown_pending {
		return
	}
	if x.in_feed || x.in_data || x.in_cork || x.input_state != .Head ||
	   len(x.head_buf) > 0 || len(x.carry) > 0 || x.resp.active ||
	   len(x.resp.pending) > 0 || x.resp.ended {
		return
	}
	release_idle_extra(c)
}

@(private)
add_conn :: proc (srv: ^Server, c: ^Conn_State) -> bool {
	idx := len(srv.conns)
	if _, aerr := append(&srv.conns, c); aerr != nil {
		return false
	}
	c.list_index = idx
	return true
}

@(private)
remove_conn :: proc (srv: ^Server, c: ^Conn_State) {
	idx := c.list_index
	if idx < 0 || idx >= len(srv.conns) {
		c.list_index = -1
		return
	}
	last := len(srv.conns) - 1
	if idx != last {
		moved := srv.conns[last]
		srv.conns[idx] = moved
		moved.list_index = idx
	}
	if rerr := resize(&srv.conns, last); rerr != nil {
		// Shrinking cannot fail; keep the length consistent if it did.
	}
	c.list_index = -1
}

@(private)
arm_timer :: proc (c: ^Conn_State, kind: Timer_Kind, seconds: int) {
	if seconds <= 0 || c.closed {
		c.timer_kind = .None
		return
	}
	if loop.timeout(&c.server.lp, c.sock, seconds) == .None {
		c.timer_kind = kind
	} else {
		c.timer_kind = .None
	}
}

@(private)
cancel_timer :: proc (c: ^Conn_State) {
	if c.timer_kind == .None || c.closed {
		c.timer_kind = .None
		return
	}
	c.timer_kind = .None
	_ = loop.timeout(&c.server.lp, c.sock, 0)
}

@(private)
arm_header_timer :: proc (c: ^Conn_State) {
	if c.timer_kind == .Header || c.closed {
		return
	}
	cancel_timer(c)
	arm_timer(c, .Header, c.server.options.header_timeout_seconds)
}

// The sweep may tick right after arming, so one extra 4 s tick keeps the whole gap allowed.
@(private)
arm_body_timer :: proc (c: ^Conn_State) {
	seconds := c.server.options.body_timeout_seconds
	if seconds > 0 {
		arm_timer(c, .Body, min(seconds + 4, 1020))
	}
}

// arm_unread_body times a body that will be discarded because the server already shut down.
// unread counts received bytes the parser did not consume.
@(private)
arm_unread_body :: proc (c: ^Conn_State, unread: int) {
	if c.closed || !c.shutdown_started {
		return
	}
	x := c.extra
	if x == nil || x.body_last_sent {
		return
	}
	#partial switch x.input_state {
	case .Body_Length:
		if x.body_remaining > u64(unread) {
			arm_body_timer(c)
		}
	case .Body_Chunked:
		arm_body_timer(c)
	case .Discard:
		discard_after_shutdown(c, unread)
	}
}

// discard_after_shutdown bounds reads after a rejected body has been answered.
@(private)
discard_after_shutdown :: proc(c: ^Conn_State, count: int) {
	x := c.extra
	if x == nil || c.closed {
		return
	}
	if u64(count) >= x.body_remaining {
		loop.close(&c.server.lp, c.sock)
		return
	}
	x.body_remaining -= u64(count)
	arm_body_timer(c)
}

@(private)
arm_idle_after_input :: proc (c: ^Conn_State) {
	if c.closed || c.upgraded || c.shutdown_started {
		return
	}
	if x := c.extra; x != nil {
		if x.input_state != .Head || len(x.head_buf) > 0 || len(x.carry) > 0 ||
		   x.resp.active || len(x.resp.pending) > 0 || x.resp.ended {
			if x.input_state == .Body_Length || x.input_state == .Body_Chunked {
				arm_body_timer(c)
			}
			return
		}
	}
	if c.timer_kind != .Header {
		arm_timer(c, .Idle, c.server.options.idle_timeout_seconds)
	}
}

@(private)
conn_open :: proc (l: ^loop.Loop, s: loop.Socket) {
	srv := server_of(l)
	ext := loop.socket_ext(l, s)
	if ext == nil {
		return
	}
	// loop.adopt zeroed the extension; set only the persistent fields.
	c := cast(^Conn_State)ext
	c.server = srv
	c.sock = s
	c.list_index = -1
	c.peer_kind = .Unknown
	if !add_conn(srv, c) {
		loop.close(l, s)
		return
	}
	arm_idle_after_input(c)
}

@(private)
conn_close :: proc (l: ^loop.Loop, s: loop.Socket) {
	srv := server_of(l)
	ext := loop.socket_ext(l, s)
	if ext == nil {
		return
	}
	c := cast(^Conn_State)ext
	// The listener shares the context; its empty state (no server) is not a connection.
	if c.closed || c.server == nil {
		return
	}
	c.closed = true
	if c.upgraded {
		if srv.upgrade.on_close != nil {
			srv.upgrade.on_close(srv, s, c.upgrade_user_data)
		}
	} else if x := c.extra; x != nil && x.resp.active && !x.resp.ended &&
	          x.handler.on_aborted != nil {
		x.handler.on_aborted(srv, &x.req)
	}
	if !c.upgraded {
		live_closed(c)
	}
	release_extra(c)
	remove_conn(srv, c)
}

@(private)
begin_shutdown :: proc (c: ^Conn_State) {
	if c.closed || c.upgraded || c.shutdown_started {
		return
	}
	if x := c.extra; x != nil && len(x.resp.pending) > 0 {
		c.shutdown_pending = true
		return
	}
	c.shutdown_started = true
	_ = loop.shutdown(&c.server.lp, c.sock)
}

@(private)
send_error_close :: proc (c: ^Conn_State, code: int, allow := "") {
	if c.closed {
		return
	}
	cancel_timer(c)
	c.shutdown_started = true
	ok := send_simple(c, code, allow)
	if c.closed {
		return
	}
	if !ok {
		loop.close(&c.server.lp, c.sock)
		return
	}
	_ = loop.shutdown(&c.server.lp, c.sock)
}

@(private)
reject_request :: proc (c: ^Conn_State, code: int) {
	if c.closed {
		return
	}
	cancel_timer(c)
	if x := c.extra; x != nil && x.resp.active && !x.resp.ended {
		// A half-sent answer can only be cut off; conn_close tells the handler.
		if x.resp.started {
			loop.close(&c.server.lp, c.sock)
		} else {
			reject_unanswered(c, x, code)
		}
		return
	}
	send_error_close(c, code)
}

// reject_unanswered answers for the handler, then tells it the request is over.
@(private)
reject_unanswered :: proc (c: ^Conn_State, x: ^Conn_Extra, code: int) {
	// Detaching first stops every later callback, including a second abort from conn_close.
	on_aborted := x.handler.on_aborted
	x.handler = {}
	x.resp.close_after = true
	if !response_send(x.req.resp, code, nil) && !c.closed {
		loop.close(&c.server.lp, c.sock)
	}
	// Pooled extras outlive a close, so the request is still readable here.
	if on_aborted != nil {
		on_aborted(c.server, &x.req)
	}
}

@(private)
conn_timeout :: proc (l: ^loop.Loop, s: loop.Socket) {
	ext := loop.socket_ext(l, s)
	if ext == nil {
		return
	}
	c := cast(^Conn_State)ext
	if c.closed || c.upgraded {
		c.timer_kind = .None
		return
	}
	kind := c.timer_kind
	c.timer_kind = .None
	switch kind {
	case .None:
	case .Idle:
		loop.close(l, s)
	case .Header:
		send_error_close(c, 408)
	case .Body:
		// A finished answer, or a connection already shutting down, gets no second response.
		if x := c.extra; x != nil && x.resp.active && !x.resp.ended && !c.shutdown_started {
			reject_request(c, 408)
		}
		// A FIN alone would let a silent client keep the connection.
		loop.close(l, s)
	}
}

@(private)
conn_end :: proc (l: ^loop.Loop, s: loop.Socket) {
	srv := server_of(l)
	ext := loop.socket_ext(l, s)
	if ext == nil {
		return
	}
	c := cast(^Conn_State)ext
	if c.closed {
		return
	}
	c.peer_ended = true
	if c.upgraded {
		if srv.upgrade.on_end != nil {
			srv.upgrade.on_end(srv, s, c.upgrade_user_data)
		} else {
			loop.close(l, s)
		}
		return
	}
	cancel_timer(c)
	if x := c.extra; x != nil {
		if x.resp.active && !x.resp.ended {
			// A body that can no longer complete: close now, and conn_close tells the handler.
			// A live answer closes too, so that a client that left does not stay.
			if _, live := live_state(c); !x.body_complete || live {
				loop.close(l, s)
			}
			return
		}
		if len(x.resp.pending) > 0 {
			c.shutdown_pending = true
			return
		}
	}
	begin_shutdown(c)
}

@(private)
conn_data :: proc (l: ^loop.Loop, s: loop.Socket, data: []u8) {
	srv := server_of(l)
	ext := loop.socket_ext(l, s)
	if ext == nil {
		return
	}
	c := cast(^Conn_State)ext
	if c.closed {
		return
	}
	if c.upgraded {
		if srv.upgrade.on_data != nil {
			srv.upgrade.on_data(srv, s, data, c.upgrade_user_data)
		}
		return
	}
	if c.shutdown_started {
		if x := c.extra; x != nil && x.input_state == .Discard {
			discard_after_shutdown(c, len(data))
			return
		}
		// Discarded bytes still show that the upload is moving.
		if c.timer_kind == .Body {
			arm_body_timer(c)
		}
		return
	}
	was_idle := c.timer_kind == .Idle
	x, ok := acquire_extra(c)
	if !ok {
		loop.close(l, s)
		return
	}
	x.in_data = true
	// One clock read covers every pipelined answer of this receive batch.
	date_refresh(srv)
	// TLS ingress insertion point: plaintext reaches feed_incoming here.
	feed_incoming(c, data)
	srv.date_fresh = false
	if c.extra != nil {
		c.extra.in_data = false
	}
	if was_idle && c.timer_kind == .Idle && !c.closed && !c.upgraded {
		if y := c.extra; y != nil &&
		   (y.input_state != .Head || len(y.head_buf) > 0 || len(y.carry) > 0 ||
		    y.resp.active || len(y.resp.pending) > 0 || y.resp.ended) {
			cancel_timer(c)
		}
	}
	maybe_release_extra(c)
}

@(private)
append_carry :: proc (c: ^Conn_State, data: []u8) -> bool {
	x := c.extra
	if x == nil {
		return false
	}
	limit := c.server.options.max_carry_bytes
	#partial switch x.input_state {
	case .Paused_Length, .Paused_Chunked, .Held_Length, .Held_Chunked:
		// A pause stops reads only after the piece that is here, which fills one receive buffer at most.
		limit = max(limit, loop.RECEIVE_CAPACITY)
	}
	if len(data) > limit - len(x.carry) {
		return false
	}
	return dyn_append_bytes(&x.carry, data, c.server.allocator)
}

@(private)
feed_incoming :: proc (c: ^Conn_State, data: []u8) {
	x := c.extra
	if x == nil {
		return
	}
	if len(x.carry) > 0 {
		old_carry := len(x.carry)
		x.in_feed = true
		used := process_buffer(c, x.carry[:])
		x.in_feed = false
		if c.closed || c.upgraded || c.shutdown_started || c.extra == nil {
			arm_unread_body(c, old_carry - used + len(data))
			return
		}
		if used < old_carry {
			if used > 0 {
				remaining := old_carry - used
				copy(x.carry[:remaining], x.carry[used:old_carry])
				if rerr := resize(&x.carry, remaining); rerr != nil {
					loop.close(&c.server.lp, c.sock)
					return
				}
			}
			if !append_carry(c, data) {
				loop.close(&c.server.lp, c.sock)
			}
			return
		}
		clear(&x.carry)
	}
	x.in_feed = true
	used := process_buffer(c, data)
	x.in_feed = false
	if c.closed || c.upgraded || c.shutdown_started || c.extra == nil {
		arm_unread_body(c, len(data) - used)
		return
	}
	if used < len(data) {
		if !append_carry(c, data[used:]) {
			loop.close(&c.server.lp, c.sock)
			return
		}
	}
	arm_idle_after_input(c)
}

@(private)
resume_input :: proc (c: ^Conn_State) {
	if c.closed || c.upgraded || c.shutdown_started {
		return
	}
	x := c.extra
	if x == nil {
		return
	}
	if x.in_feed {
		return
	}
	if (x.input_state == .Head || x.input_state == .Body_Length || x.input_state == .Body_Chunked) && len(x.carry) > 0 {
		old_carry := len(x.carry)
		x.in_feed = true
		srv := c.server // The connection may close while its bytes are read.
		date_refresh(srv)
		used := process_buffer(c, x.carry[:])
		srv.date_fresh = false
		x.in_feed = false
		if c.closed || c.upgraded || c.shutdown_started || c.extra == nil {
			arm_unread_body(c, old_carry - used)
			return
		}
		if used >= old_carry {
			if cap(x.carry) > c.server.options.max_carry_bytes {
				// The rest of a paused body was here; the connection does not keep that memory.
				delete(x.carry)
				x.carry = {}
			} else {
				clear(&x.carry)
			}
		} else if used > 0 {
			remaining := old_carry - used
			copy(x.carry[:remaining], x.carry[used:old_carry])
			if rerr := resize(&x.carry, remaining); rerr != nil {
				loop.close(&c.server.lp, c.sock)
				return
			}
		}
	}
	arm_idle_after_input(c)
	maybe_release_extra(c)
}

@(private)
flush_pending_output :: proc (c: ^Conn_State) -> (ok: bool, blocked: bool) {
	x := c.extra
	if x == nil || len(x.resp.pending) == 0 {
		return true, false
	}
	did := cork_begin(c)
	err := out_flush(c)
	cork_end(c, did)
	if c.closed {
		return false, false
	}
	if err == .Backpressure || len(x.resp.pending) > 0 {
		return true, true
	}
	if err != .None {
		return false, false
	}
	return true, false
}

@(private)
conn_writable :: proc (l: ^loop.Loop, s: loop.Socket) {
	srv := server_of(l)
	ext := loop.socket_ext(l, s)
	if ext == nil {
		return
	}
	c := cast(^Conn_State)ext
	if c.closed {
		return
	}
	if c.upgraded {
		if srv.upgrade.on_writable != nil {
			srv.upgrade.on_writable(srv, s, c.upgrade_user_data)
		}
		return
	}
	x := c.extra
	if x == nil {
		return
	}
	if len(x.resp.pending) > 0 {
		ok, blocked := flush_pending_output(c)
		if c.closed || !ok {
			return
		}
		if blocked {
			return
		}
	}
	if x.resp.send_file.file != nil {
		ok, done := resume_send_file(c)
		if c.closed {
			return
		}
		if !ok {
			loop.close(&c.server.lp, c.sock)
			return
		}
		if !done {
			return
		}
		return
	}
	if x.resp.ended {
		response_after_end(c)
		return
	}
	if x.resp.active {
		x.in_feed = true
		if state, live := live_state(c); live {
			state.hooks.writable(state.data)
		} else if x.handler.on_writable != nil {
			x.handler.on_writable(srv, &x.req)
		}
		x.in_feed = false
		if c.closed {
			return
		}
		if x.resp.ended && len(x.resp.pending) == 0 {
			response_after_end(c)
		}
	}
}
