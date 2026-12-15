package server

import "onaz:net/http/parse"
import "onaz:net/loop"

Input_State :: enum u8 {
	Head,
	Body_Length,
	Body_Chunked,
	Wait_Response,
}

Timer_Kind :: enum u8 {
	None,
	Idle,
	Header,
}

Conn_State :: struct {
	server:           ^Server,
	sock:             loop.Socket,
	list_index:       int,
	closed:           bool,
	in_feed:          bool,
	in_data:          bool,
	in_cork:          bool,
	upgraded:         bool,
	upgrade_user_data: rawptr,
	peer_ended:       bool,
	shutdown_started: bool,
	shutdown_pending: bool,
	input_state:      Input_State,
	head_buf:         [dynamic]u8,
	carry:            [dynamic]u8,
	body_remaining:   u64,
	chunk_dec:        parse.Chunked_Decoder,
	body_present:     bool,
	body_complete:    bool,
	body_last_sent:   bool,
	body_bytes:       u64,
	req:              Request,
	handler:          Handler,
	seq:              u64,
	timer_kind:       Timer_Kind,
	resp:             Resp_State,
}

@(private)
free_conn_buffers :: proc (c: ^Conn_State) {
	if c == nil {
		return
	}
	delete(c.head_buf)
	c.head_buf = {}
	delete(c.carry)
	c.carry = {}
	resp_release_buffers(c)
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

@(private)
arm_idle_after_input :: proc (c: ^Conn_State) {
	if c.closed || c.upgraded || c.shutdown_started || c.in_feed {
		return
	}
	if c.input_state != .Head || len(c.head_buf) > 0 || len(c.carry) > 0 || c.resp.active {
		return
	}
	if c.timer_kind != .Header {
		arm_timer(c, .Idle, c.server.options.idle_timeout_seconds)
	}
}

@(private)
conn_open :: proc (l: ^loop.Loop, s: loop.Socket) {
	srv := cast(^Server)l.user_data
	ext := loop.socket_ext(l, s)
	if srv == nil || ext == nil {
		return
	}
	c := cast(^Conn_State)ext
	c^ = Conn_State{
		server = srv,
		sock = s,
		list_index = -1,
		input_state = .Head,
	}
	if !add_conn(srv, c) {
		loop.close(l, s)
		return
	}
	arm_idle_after_input(c)
}

@(private)
conn_close :: proc (l: ^loop.Loop, s: loop.Socket) {
	srv := cast(^Server)l.user_data
	ext := loop.socket_ext(l, s)
	if srv == nil || ext == nil {
		return
	}
	c := cast(^Conn_State)ext
	if c.closed {
		return
	}
	c.closed = true
	if c.upgraded {
		if srv.upgrade.on_close != nil {
			srv.upgrade.on_close(srv, s, c.upgrade_user_data)
		}
	} else if c.resp.active && !c.resp.ended && c.handler.on_aborted != nil {
		c.handler.on_aborted(srv, &c.req)
	}
	free_conn_buffers(c)
	remove_conn(srv, c)
}

@(private)
begin_shutdown :: proc (c: ^Conn_State) {
	if c.closed || c.upgraded || c.shutdown_started {
		return
	}
	if len(c.resp.pending) > 0 {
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
	if c.resp.active && !c.resp.started && !c.resp.ended {
		c.resp.close_after = true
		if response_send(c.req.resp, code, nil) {
			return
		}
		if c.closed {
			return
		}
	}
	if c.resp.active && c.resp.started && !c.resp.ended {
		loop.close(&c.server.lp, c.sock)
		return
	}
	send_error_close(c, code)
}

@(private)
conn_timeout :: proc (l: ^loop.Loop, s: loop.Socket) {
	srv := cast(^Server)l.user_data
	ext := loop.socket_ext(l, s)
	if srv == nil || ext == nil {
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
	}
}

@(private)
conn_end :: proc (l: ^loop.Loop, s: loop.Socket) {
	srv := cast(^Server)l.user_data
	ext := loop.socket_ext(l, s)
	if srv == nil || ext == nil {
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
	if c.resp.active && !c.resp.ended {
		return
	}
	if len(c.resp.pending) > 0 {
		c.shutdown_pending = true
		return
	}
	begin_shutdown(c)
}

@(private)
conn_data :: proc (l: ^loop.Loop, s: loop.Socket, data: []u8) {
	srv := cast(^Server)l.user_data
	ext := loop.socket_ext(l, s)
	if srv == nil || ext == nil {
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
		return
	}
	if c.timer_kind == .Idle {
		cancel_timer(c)
	}
	c.in_data = true
	defer {
		c.in_data = false
	}
	// TLS ingress insertion point: plaintext reaches feed_incoming here.
	feed_incoming(c, data)
}

@(private)
append_carry :: proc (c: ^Conn_State, data: []u8) -> bool {
	if len(data) > c.server.options.max_carry_bytes - len(c.carry) {
		return false
	}
	return dyn_append_bytes(&c.carry, data, c.server.allocator)
}

@(private)
feed_incoming :: proc (c: ^Conn_State, data: []u8) {
	if len(c.carry) > 0 {
		old_carry := len(c.carry)
		c.in_feed = true
		used := process_buffer(c, c.carry[:])
		c.in_feed = false
		if c.closed || c.upgraded || c.shutdown_started {
			return
		}
		if used < old_carry {
			if used > 0 {
				remaining := old_carry - used
				copy(c.carry[:remaining], c.carry[used:old_carry])
				if rerr := resize(&c.carry, remaining); rerr != nil {
					loop.close(&c.server.lp, c.sock)
					return
				}
			}
			if !append_carry(c, data) {
				loop.close(&c.server.lp, c.sock)
			}
			return
		}
		clear(&c.carry)
	}
	c.in_feed = true
	used := process_buffer(c, data)
	c.in_feed = false
	if c.closed || c.upgraded || c.shutdown_started {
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
	if c.closed || c.upgraded || c.shutdown_started || c.in_feed {
		return
	}
	if c.input_state == .Head && len(c.carry) > 0 {
		old_carry := len(c.carry)
		c.in_feed = true
		used := process_buffer(c, c.carry[:])
		c.in_feed = false
		if c.closed || c.upgraded || c.shutdown_started {
			return
		}
		if used >= old_carry {
			clear(&c.carry)
		} else if used > 0 {
			remaining := old_carry - used
			copy(c.carry[:remaining], c.carry[used:old_carry])
			if rerr := resize(&c.carry, remaining); rerr != nil {
				loop.close(&c.server.lp, c.sock)
				return
			}
		}
	}
	arm_idle_after_input(c)
}

@(private)
flush_pending_output :: proc (c: ^Conn_State) -> (ok: bool, blocked: bool) {
	if len(c.resp.pending) == 0 {
		return true, false
	}
	did := cork_begin(c)
	err := out_flush(c)
	cork_end(c, did)
	if c.closed {
		return false, false
	}
	if err == .Backpressure || len(c.resp.pending) > 0 {
		return true, true
	}
	if err != .None {
		return false, false
	}
	return true, false
}

@(private)
conn_writable :: proc (l: ^loop.Loop, s: loop.Socket) {
	srv := cast(^Server)l.user_data
	ext := loop.socket_ext(l, s)
	if srv == nil || ext == nil {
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
	if len(c.resp.pending) > 0 {
		ok, blocked := flush_pending_output(c)
		if c.closed || !ok {
			return
		}
		if blocked {
			return
		}
	}
	if c.resp.ended {
		response_after_end(c)
		return
	}
	if c.resp.active {
		c.in_feed = true
		if c.handler.on_writable != nil {
			c.handler.on_writable(srv, &c.req)
		}
		c.in_feed = false
		if c.closed {
			return
		}
		if c.resp.ended && len(c.resp.pending) == 0 {
			response_after_end(c)
		}
	}
}
