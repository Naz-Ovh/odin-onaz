package server

import "onaz:net/loop"

@(private)
append_trailer :: proc (c: ^Conn_State) -> bool {
	return out_emit_str(c, "0\r\n\r\n")
}

@(private)
complete_wire :: proc (c: ^Conn_State) -> bool {
	x := c.extra
	if x == nil {
		return false
	}
	r := &x.resp
	r.ended = true
	r.active = false
	err := out_flush(c)
	if err == .Backpressure {
		return true
	}
	if err != .None {
		return false
	}
	return true
}

// Forced inline: it has two callers, and the call on the response path must not become a real one.
@(private)
finish_response :: #force_inline proc (c: ^Conn_State) -> bool {
	x := c.extra
	if x == nil {
		return false
	}
	r := &x.resp
	if !r.head_sent {
		if r.is_head {
			if !r.has_content_length && !r.has_transfer_encoding {
				r.use_auto_length = true
				r.auto_content_length = r.body_written
				r.chunked = false
			} else if r.has_transfer_encoding {
				r.chunked = r.user_chunked
			} else {
				r.chunked = false
			}
		} else if r.has_content_length {
			r.chunked = false
		} else if r.has_transfer_encoding {
			if !r.user_chunked {
				return false
			}
			r.chunked = true
		} else {
			r.use_auto_length = true
			r.auto_content_length = 0
			r.chunked = false
		}
		herr := flush_head(c)
		if herr != .None {
			return false
		}
	}
	need_trailer := r.chunked && !r.is_head
	if need_trailer && !append_trailer(c) {
		return false
	}
	if !r.is_head {
		if r.has_content_length && r.body_written != r.declared_length {
			r.close_after = true
		} else if !r.has_content_length && r.use_auto_length && r.body_written != r.auto_content_length {
			r.close_after = true
		}
	}
	return complete_wire(c)
}

@(private)
response_after_end :: proc (c: ^Conn_State) {
	if c.closed || c.upgraded {
		return
	}
	x := c.extra
	if x == nil {
		return
	}
	if len(x.resp.pending) > 0 {
		return
	}
	if x.resp.close_after || c.peer_ended {
		if x.input_state == .Discard && x.body_remaining == 0 {
			loop.close(&c.server.lp, c.sock)
			return
		}
		#force_no_inline begin_shutdown(c)
		return
	}
	if x.input_state == .Wait_Response {
		if x.in_feed {
			return
		}
		reset_for_next(c)
		resume_input(c)
	}
}

// response_end finishes the response. If no body was written it emits an
// automatic Content-Length: 0; a chunked body gets its terminating chunk.
@(require_results)
response_end :: proc (h: Response_Handle) -> bool {
	_, c, _, ok := validate_handle(h)
	if !ok {
		return false
	}
	did := cork_begin(c)
	done := finish_response(c)
	cork_end(c, did)
	if done && !c.closed {
		response_after_end(c)
	}
	return done
}

@(private)
end_with_body :: proc (c: ^Conn_State, body: []u8) -> bool {
	x := c.extra
	if x == nil {
		return false
	}
	r := &x.resp
	if r.head_sent {
		return false
	}
	if r.has_transfer_encoding {
		return false
	}
	if r.has_content_length {
		if r.declared_length != u64(len(body)) {
			return false
		}
		r.chunked = false
	} else {
		r.use_auto_length = true
		r.auto_content_length = u64(len(body))
		r.chunked = false
	}
	if r.is_head {
		if flush_head(c) != .None {
			return false
		}
		return complete_wire(c)
	}
	// Common case: the whole head and body fit in one stack buffer, so the
	// response reaches the loop cork with a single write.
	if r.body_written == 0 {
		head_buf: [512]u8 = ---
		pos, herr, fits := build_head_buffer(c, r, head_buf[:])
		if herr != .None {
			return false
		}
		if fits && len(body) <= len(head_buf) - pos {
			if len(body) > 0 {
				copy(head_buf[pos:], body)
				pos += len(body)
			}
			if !out_emit(c, head_buf[:pos]) {
				return false
			}
			if c.extra != x {
				return false
			}
			r.head_sent = true
			resp_headers_clear(r)
			r.body_written = u64(len(body))
			return complete_wire(c)
		}
	}
	if flush_head(c) != .None {
		return false
	}
	if len(r.pending) > 0 {
		if ferr := out_flush(c); ferr != .None && ferr != .Backpressure {
			return false
		}
	}
	if len(body) > 0 {
		written, werr := write_fixed_body(c, body)
		if werr == .Out_Of_Memory {
			return false
		}
		if werr == .Invalid {
			return false
		}
		if written < len(body) {
			if !dyn_append_bytes(&r.pending, body[written:], c.server.allocator) {
				return false
			}
			r.body_written, _ = checked_add_u64(r.body_written, u64(len(body) - written))
		}
	}
	return complete_wire(c)
}

// response_end_with_body sends the current status/headers plus body with
// an automatic Content-Length (when none was set). For large streaming
// bodies use response_write and response_end instead.
@(require_results)
response_end_with_body :: proc (h: Response_Handle, body: []u8) -> bool {
	_, c, _, ok := validate_handle(h)
	if !ok {
		return false
	}
	did := cork_begin(c)
	done := end_with_body(c, body)
	cork_end(c, did)
	if done && !c.closed {
		response_after_end(c)
	}
	return done
}

// response_send is the high-level one-call response: status code, optional
// Content-Type header, automatic Content-Length, body and end.
@(require_results)
response_send :: proc (h: Response_Handle, status: int, body: []u8, content_type := "") -> bool {
	_, c, x, ok := validate_handle(h)
	if !ok || x.resp.head_sent || status < 100 || status > 599 {
		return false
	}
	x.resp.status = status
	x.resp.status_set = true
	x.resp.started = true
	x.resp.reason_len = 0
	if len(content_type) > 0 {
		if !response_header(h, "Content-Type", content_type) {
			return false
		}
	}
	did := cork_begin(c)
	done := end_with_body(c, body)
	cork_end(c, did)
	if done && !c.closed {
		response_after_end(c)
	}
	return done
}

@(private)
send_simple :: proc (c: ^Conn_State, code: int, allow := "") -> bool {
	buf: [256]u8 = ---
	text, ok := build_simple_response(c.server, buf[:], code, allow)
	if !ok {
		return false
	}
	data := transmute([]u8)text
	n, err := loop.write(&c.server.lp, c.sock, data)
	if err != .None && err != .Backpressure {
		return false
	}
	if err == .Backpressure && n < len(data) {
		_ = loop.shutdown(&c.server.lp, c.sock)
		return false
	}
	return true
}

// response_reject_body sends a final response and closes without consuming the remaining body.
@(require_results)
response_reject_body :: proc(h: Response_Handle, status: int, body: []u8, content_type := "") -> bool {
	_, c, x, ok := validate_handle(h)
	if !ok || x.resp.started || x.resp.ended {
		return false
	}
	cancel_timer(c)
	x.handler = {}
	x.resp.close_after = true
	return response_send(h, status, body, content_type)
}
