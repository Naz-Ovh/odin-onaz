package server

import "onaz:net/loop"

// Live answers stay open after the handler has returned. The caller frames the bytes itself
// (see response_live_open) and writes them straight to the socket, so one buffer can serve many
// connections. A connection with a live answer closes when the client closes its side.

// LIVE_CLOSE_SECONDS is what a client that is behind gets to take the end of a live answer that
// closes the connection: 4 to 8 seconds, as the loop counts in ticks of 4.
@(private)
LIVE_CLOSE_SECONDS :: 8

// Live_Hooks are the callbacks of a live answer. Both run on the loop thread. writable runs when
// queued bytes have left. closed runs once, if the connection closes before response_live_end.
Live_Hooks :: struct {
	writable: proc(data: rawptr),
	closed:   proc(data: rawptr),
}

// Live_State is the live answer of a connection, valid while seq names its current request. The
// server keeps these apart, so that a connection without a live answer holds nothing for it.
@(private)
Live_State :: struct {
	hooks: ^Live_Hooks,
	data:  rawptr,
	seq:   u64,
}

// live_state finds the live answer of the current request. A server without one pays one compare.
@(private)
live_state :: #force_inline proc(c: ^Conn_State) -> (Live_State, bool) {
	srv := c.server
	if srv == nil || len(srv.live) == 0 {
		return {}, false
	}
	state, found := srv.live[c.sock]
	return state, found && state.seq == c.seq
}

// live_forget removes the live answer of a socket. A server without any keeps no memory for them.
@(private)
live_forget :: proc(srv: ^Server, sock: loop.Socket) {
	if len(srv.live) == 0 {
		return
	}
	delete_key(&srv.live, sock)
	if len(srv.live) == 0 {
		delete(srv.live)
		srv.live = nil
	}
}

// live_closed tells a live answer that its connection is gone. It runs at most once.
@(private)
live_closed :: proc(c: ^Conn_State) {
	state, found := live_state(c)
	if c.server != nil {
		live_forget(c.server, c.sock)
	}
	if found {
		state.hooks.closed(state.data)
	}
}

// response_live_open turns the started answer into a live one and sends its head. chunked tells
// how the caller has to frame each piece: as an HTTP chunk, or as raw bytes for HTTP/1.0, where
// the end of the connection ends the body. It refuses HEAD and answers with a Content-Length.
@(require_results)
response_live_open :: proc(h: Response_Handle, hooks: ^Live_Hooks, data: rawptr) -> (chunked: bool, ok: bool) {
	srv, c, x, valid := validate_handle(h)
	if !valid || hooks == nil || hooks.writable == nil || hooks.closed == nil {
		return false, false
	}
	r := &x.resp
	if r.is_head || r.has_content_length {
		return false, false
	}
	if !r.head_sent {
		if x.req.minor_version == 0 && !r.has_transfer_encoding {
			r.chunked = false
			r.use_auto_length = false
			r.close_after = true
		} else if !prepare_write_mode(c) {
			return false, false
		}
		did := cork_begin(c)
		err := flush_head(c)
		cork_end(c, did)
		if err != .None || c.closed || c.extra != x {
			return false, false
		}
	}
	r.started = true
	if srv.live == nil {
		srv.live = make(map[loop.Socket]Live_State, srv.allocator)
	}
	if _, err := map_insert(&srv.live, c.sock, Live_State{hooks = hooks, data = data, seq = c.seq}); err != nil {
		return false, false
	}
	return r.chunked, true
}

// response_live_has_header tells if a header with this name and value start waits to be sent.
// It always says false after the head has gone out.
response_live_has_header :: proc(h: Response_Handle, name, value_prefix: string) -> bool {
	_, _, x, ok := validate_handle(h)
	if !ok || x.resp.head_sent {
		return false
	}
	lines := string(header_current(&x.resp))
	for len(lines) > 0 {
		end := 0
		for end < len(lines) && lines[end] != '\n' {
			end += 1
		}
		line := lines[:end]
		lines = lines[min(end + 1, len(lines)):]
		if len(line) >= len(name) + 2 + len(value_prefix) && eq_ci(line[:len(name)], name) &&
		   line[len(name)] == ':' && eq_ci(line[len(name) + 2:][:len(value_prefix)], value_prefix) {
			return true
		}
	}
	return false
}

// Live_Send is what response_live_send did with a piece.
Live_Send :: enum u8 {
	Ok, // Taken, wholly or in part.
	Full, // Nothing taken: the held bytes and this piece would not fit in room.
	Closed, // The connection can take no more.
}

// response_live_send writes framed bytes. It takes nothing when room (0 or more) is too small for
// what is held plus data. A slow client gets a part; writable runs when the rest can go. unsent
// counts the held bytes that wait for the client to read.
@(require_results)
response_live_send :: proc(h: Response_Handle, data: []u8, room: int) -> (accepted, unsent: int, state: Live_Send) {
	srv, c, x, valid := validate_handle(h)
	if !valid {
		return 0, 0, .Closed
	}
	pending := len(x.resp.pending)
	if room >= 0 && pending + loop.queued_bytes(&srv.lp, c.sock) > room - len(data) {
		// Corked bytes were not offered to the kernel yet: offer them before judging the client.
		if loop.queued_bytes(&srv.lp, c.sock) > loop.queued_unsent(&srv.lp, c.sock) {
			if loop.uncork(&srv.lp, c.sock) != .None || loop.cork(&srv.lp, c.sock) != .None {
				return 0, 0, .Closed
			}
		}
		if pending + loop.queued_bytes(&srv.lp, c.sock) > room - len(data) {
			return 0, pending + loop.queued_unsent(&srv.lp, c.sock), .Full
		}
	}
	if pending > 0 {
		if err := out_flush(c); err != .None && err != .Backpressure {
			return 0, 0, .Closed
		}
		if len(x.resp.pending) > 0 {
			return 0, len(x.resp.pending) + loop.queued_unsent(&srv.lp, c.sock), .Ok
		}
	}
	n, err := loop.write(&srv.lp, c.sock, data)
	if err != .None && err != .Backpressure {
		return 0, 0, .Closed
	}
	return clamp(n, 0, len(data)), loop.queued_unsent(&srv.lp, c.sock), .Ok
}

// response_live_queued counts the bytes held for the client. queued includes bytes that leave when
// the running callback returns; unsent counts only what waits for the client to read.
response_live_queued :: proc(h: Response_Handle) -> (queued, unsent: int) {
	srv, c, x, ok := validate_handle(h)
	if !ok {
		return 0, 0
	}
	held := len(x.resp.pending)
	return held + loop.queued_bytes(&srv.lp, c.sock), held + loop.queued_unsent(&srv.lp, c.sock)
}

// response_live_end ends a live answer in order: tail (the rest of a half sent piece), then the
// end of the body. close_conn also closes the connection: at once when nothing waits, as a drain
// closes an idle one, and after LIVE_CLOSE_SECONDS for a client that is behind. closed does not run.
response_live_end :: proc(h: Response_Handle, tail: []u8, close_conn: bool) -> bool {
	srv, c, x, ok := validate_handle(h)
	if !ok {
		return false
	}
	live_forget(srv, c.sock)
	// A pipelined request behind the answer must not run inside this call, which may come from
	// the handler of another request. Outside its own input the connection closes instead.
	if close_conn || (len(x.carry) > 0 && !x.in_feed) {
		x.resp.close_after = true
	}
	did := cork_begin(c)
	done := (len(tail) == 0 || out_emit(c, tail)) && !c.closed && finish_response(c)
	cork_end(c, did)
	if c.closed {
		return done
	}
	if done {
		response_after_end(c)
		if !close_conn || c.closed {
			return true
		}
		if len(x.resp.pending) > 0 || loop.queued_bytes(&srv.lp, h.sock) > 0 {
			cancel_timer(c)
			arm_timer(c, .Idle, LIVE_CLOSE_SECONDS)
			return true
		}
	}
	loop.close(&srv.lp, h.sock)
	return done
}

// response_live_close drops the connection at once. closed does not run.
response_live_close :: proc(h: Response_Handle) {
	srv, c, _, ok := validate_handle(h)
	if !ok {
		return
	}
	live_forget(srv, c.sock)
	loop.close(&srv.lp, c.sock)
}

// response_live_detach removes the hooks and leaves the answer as it is, for a stopping server.
response_live_detach :: proc(h: Response_Handle) {
	srv, c, _, ok := validate_handle(h)
	if ok {
		live_forget(srv, c.sock)
	}
}
