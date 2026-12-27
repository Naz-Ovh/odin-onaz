package server

import "onaz:net/loop"

// response_discard_body closes after the answer and reads at most limit further input bytes.
@(require_results)
response_discard_body :: proc(h: Response_Handle, limit: u64) -> bool {
	if h.server == nil || !h.server.initialized {
		return false
	}
	ext := loop.socket_ext(&h.server.lp, h.sock)
	if ext == nil {
		return false
	}
	c := cast(^Conn_State)ext
	if c.closed || c.upgraded || c.server != h.server || c.seq != h.seq {
		return false
	}
	x := c.extra
	if x == nil || x.body_last_sent || x.body_complete || (!x.resp.active && !x.resp.ended) {
		return false
	}
	if x.input_state == .Paused_Length || x.input_state == .Paused_Chunked ||
	   x.input_state == .Held_Length || x.input_state == .Held_Chunked {
		if loop.resume_read(&c.server.lp, c.sock) != .None {
			return false
		}
	}
	x.input_state = .Discard
	x.body_remaining = limit
	x.handler = {}
	x.resp.close_after = true
	if x.resp.ended {
		response_after_end(c)
	}
	return true
}

// response_body_open tells whether body bytes of this request are still to come. It is false once
// the connection closed or went on to the next request.
response_body_open :: proc(h: Response_Handle) -> bool {
	if h.server == nil || !h.server.initialized {
		return false
	}
	ext := loop.socket_ext(&h.server.lp, h.sock)
	if ext == nil {
		return false
	}
	c := cast(^Conn_State)ext
	if c.closed || c.upgraded || c.server != h.server || c.seq != h.seq || c.extra == nil {
		return false
	}
	return !c.extra.body_last_sent && !c.extra.body_complete
}

// response_pause_body stops socket reads and preserves bytes already in the input buffer.
@(require_results)
response_pause_body :: proc(h: Response_Handle) -> bool {
	_, c, x, ok := validate_handle(h)
	if !ok || (x.input_state != .Body_Length && x.input_state != .Body_Chunked) {
		return false
	}
	// A paused body waits on the handler, not the client: the gap timer must not fire.
	if c.timer_kind == .Body {
		cancel_timer(c)
	}
	if loop.pause_read(&c.server.lp, c.sock) != .None {
		return false
	}
	if x.input_state == .Body_Length {
		x.input_state = .Paused_Length
	} else {
		x.input_state = .Paused_Chunked
	}
	return true
}

// response_resume_body resumes a paused body on its server loop.
@(require_results)
response_resume_body :: proc(h: Response_Handle) -> bool {
	_, c, x, ok := validate_handle(h)
	if !ok || (x.input_state != .Paused_Length && x.input_state != .Paused_Chunked) {
		return false
	}
	if loop.resume_read(&c.server.lp, c.sock) != .None {
		return false
	}
	if x.input_state == .Paused_Length {
		x.input_state = .Body_Length
	} else {
		x.input_state = .Body_Chunked
	}
	if x.body_last_sent {
		finish_body_state(c)
	} else if x.input_state == .Body_Length && x.body_remaining == 0 {
		_, _ = step_body_length(c, nil, 0)
	}
	resume_input(c)
	return true
}

// response_hold_body pauses body reads before an asynchronous head decision.
@(require_results)
response_hold_body :: proc(h: Response_Handle) -> bool {
	_, c, x, ok := validate_handle(h)
	if !ok || (x.input_state != .Body_Length && x.input_state != .Body_Chunked) {
		return false
	}
	// A held body waits on the handler, not the client: the gap timer must not fire.
	if c.timer_kind == .Body {
		cancel_timer(c)
	}
	if loop.pause_read(&c.server.lp, c.sock) != .None {
		return false
	}
	if x.input_state == .Body_Length {
		x.input_state = .Held_Length
	} else {
		x.input_state = .Held_Chunked
	}
	return true
}

// response_body_paused tells whether body reads are paused by a handler pause.
response_body_paused :: proc(h: Response_Handle) -> bool {
	_, _, x, ok := validate_handle(h)
	return ok && (x.input_state == .Paused_Length || x.input_state == .Paused_Chunked)
}

// response_peer_ended tells whether the peer sent end of input on this connection.
response_peer_ended :: proc(h: Response_Handle) -> bool {
	_, c, _, ok := validate_handle(h)
	return ok && c.peer_ended
}

// response_body_held tells whether an asynchronous head decision holds this body.
response_body_held :: proc(h: Response_Handle) -> bool {
	_, _, x, ok := validate_handle(h)
	return ok && (x.input_state == .Held_Length || x.input_state == .Held_Chunked)
}

// response_accept_body permits 100 Continue while leaving body reads paused.
@(require_results)
response_accept_body :: proc(h: Response_Handle) -> bool {
	_, c, x, ok := validate_handle(h)
	if !ok || (x.input_state != .Held_Length && x.input_state != .Held_Chunked) {
		return false
	}
	if x.input_state == .Held_Length {
		x.input_state = .Paused_Length
	} else {
		x.input_state = .Paused_Chunked
	}
	return start_100_continue(c)
}
