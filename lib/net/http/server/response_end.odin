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

// try_direct_answer writes a whole plain answer (head and body) in one pass
// into the loop cork buffer: one capacity check, no header-buffer or stack
// copy first. It applies only to a fresh, unchunked, unpending answer whose
// body is ready; anything else returns false with nothing committed and no
// response state changed, so the caller falls back to the general path.
// An empty reason asks for the ready status line of a usual code; a code
// without one also falls back. content_type, when given, is written as the
// Content-Type header after the headers already in the response buffer
// (the caller checked its value or checked it by using a trusted send).
@(private)
try_direct_answer :: proc (c: ^Conn_State, r: ^Resp_State, code: int, reason: string, content_type: string, body: []u8, use_auto: bool, auto_length: u64) -> bool {
	if c.closed || r.head_sent || r.is_head || r.chunked || r.has_transfer_encoding ||
	   r.body_written != 0 || len(r.pending) > 0 || code < 100 || code > 599 {
		return false
	}
	ready := len(reason) == 0
	default_reason := ""
	if ready {
		default_reason = reason_for_status(code)
		if len(default_reason) == 0 {
			return false
		}
	}
	date := ""
	if !r.has_date {
		// The cached date of this receive batch needs no call or clock read.
		if c.server.date_fresh && c.server.date_len > 0 {
			date = string(c.server.date_buf[:c.server.date_len])
		} else {
			date = format_http_date(c.server)
			if len(date) == 0 {
				return false
			}
		}
	}
	hbytes := header_current(r)
	need := 0
	if ready {
		need = 15 + len(default_reason)
	} else {
		need = 9 + count_u64_digits(u64(code)) + 1 + len(reason) + 2
	}
	if !r.has_date {
		need += 6 + len(date) + 2
	}
	if use_auto && !r.has_content_length {
		need += len("Content-Length: ") + count_u64_digits(auto_length) + 2
	}
	if r.close_after && !r.has_connection {
		need += len("Connection: close\r\n")
	}
	need += len(hbytes)
	if len(content_type) > 0 {
		need += len("Content-Type: ") + len(content_type) + 2
	}
	need += 2 + len(body)
	if need < len(body) {
		return false
	}
	out, fits := loop.cork_reserve(&c.server.lp, c.sock, need)
	if !fits {
		return false
	}
	// Bounds: len(out) == need, every segment below has exactly the length
	// need counted for it, and pos only grows by those lengths, so every
	// fixed store stays inside out. pos != need at the end refuses to commit
	// if that accounting ever disagrees.
	pos := 0
	if ready {
		if !copy_ready_status_line(out, code) {
			return false
		}
		pos = 15 + len(default_reason)
	} else {
		store_wide(out[pos:], "HTTP/1.1 ")
		pos += 9
		pos = put_u64_at(out, pos, u64(code))
		if pos < 0 {
			return false
		}
		out[pos] = ' '
		pos += 1
		pos = copy_chunks(out, pos, transmute([]u8)reason)
		store_wide(out[pos:], "\r\n")
		pos += 2
	}
	if !r.has_date {
		store_wide(out[pos:], "Date: ")
		pos += 6
		pos = copy_chunks(out, pos, transmute([]u8)date)
		store_wide(out[pos:], "\r\n")
		pos += 2
	}
	if use_auto && !r.has_content_length {
		store_wide(out[pos:], "Content-Length: ")
		pos += 16
		pos = put_u64_at(out, pos, auto_length)
		if pos < 0 {
			return false
		}
		store_wide(out[pos:], "\r\n")
		pos += 2
	}
	if r.close_after && !r.has_connection {
		store_wide(out[pos:], "Connection: close\r\n")
		pos += len("Connection: close\r\n")
	}
	if len(hbytes) > 0 {
		pos = copy_chunks(out, pos, hbytes)
	}
	if len(content_type) > 0 {
		store_wide(out[pos:], "Content-Type: ")
		pos += 14
		pos = copy_chunks(out, pos, transmute([]u8)content_type)
		store_wide(out[pos:], "\r\n")
		pos += 2
	}
	store_wide(out[pos:], "\r\n")
	pos += 2
	if len(body) > 0 {
		pos = copy_chunks(out, pos, body)
	}
	if pos != need || !loop.cork_commit(&c.server.lp, c.sock, pos) {
		return false
	}
	r.head_sent = true
	resp_headers_clear(r)
	r.body_written = u64(len(body))
	return true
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
	// Common case: the whole head and body go straight into the loop cork
	// buffer in one pass, with no intermediate copy.
	if r.body_written == 0 {
		code := r.status if r.status_set else 200
		reason := string(r.reason_buf[:r.reason_len]) if r.reason_len > 0 else ""
		if try_direct_answer(c, r, code, reason, "", body, r.use_auto_length, r.auto_content_length) {
			return complete_wire(c)
		}
	}
	// Next common case: head and body fit in one stack buffer, so the
	// response reaches the loop cork with a single write.
	if r.body_written == 0 {
		head_buf: [512]u8 = ---
		pos, herr, fits := build_head_buffer(c, r, head_buf[:])
		if herr != .None {
			return false
		}
		if fits && len(body) <= len(head_buf) - pos {
			if len(body) > 0 {
				pos = copy_chunks(head_buf[:], pos, body)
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

// send_content_type appends the Content-Type line for response_send_core.
// With checked=true the caller already rejected CR, LF and NUL in the
// value, so only the head-size limit is tested here.
@(private)
send_content_type :: proc (h: Response_Handle, c: ^Conn_State, r: ^Resp_State, content_type: string, checked: bool) -> bool {
	if !checked {
		return response_header(h, "Content-Type", content_type)
	}
	line_len := len("Content-Type") + 2 + len(content_type) + 2
	if line_len > c.server.options.max_head_bytes - r.headers_total {
		return false
	}
	if !header_append_line(r, "Content-Type", content_type, c.server.allocator) {
		return false
	}
	r.started = true
	return true
}

// response_send_core is the body of response_send_checked and
// response_send on an already validated connection. Forced inline: the
// wrappers validate from a handle (by value or by pointer) without copying
// the handle through a stack temporary on the way in.
@(private, require_results)
response_send_core :: #force_inline proc (c: ^Conn_State, x: ^Conn_Extra, status: int, body: []u8, content_type: string, ct_checked: bool) -> bool {
	if x.resp.head_sent || status < 100 || status > 599 {
		return false
	}
	r := &x.resp
	fresh := r.headers_total == 0 && !r.has_transfer_encoding && !r.chunked &&
		!r.is_head && r.body_written == 0 && len(r.pending) == 0 &&
		(len(content_type) == 0 || ct_checked || valid_header_value(content_type)) &&
		(len(content_type) == 0 ||
		 len("Content-Type: ") + len(content_type) + 2 <= c.server.options.max_head_bytes)
	if fresh {
		did := cork_begin(c)
		if try_direct_answer(c, r, status, "", content_type, body, true, u64(len(body))) {
			// Mirror the state the general path sets before it sends.
			r.status = status
			r.status_set = true
			r.started = true
			r.reason_len = 0
			done := complete_wire(c)
			cork_end(c, did)
			if done && !c.closed {
				response_after_end(c)
			}
			return done
		}
		// The general path runs under the cork begun above.
		r.status = status
		r.status_set = true
		r.started = true
		r.reason_len = 0
		if len(content_type) > 0 && !send_content_type(x.req.resp, c, r, content_type, ct_checked) {
			cork_end(c, did)
			return false
		}
		done := end_with_body(c, body)
		cork_end(c, did)
		if done && !c.closed {
			response_after_end(c)
		}
		return done
	}
	r.status = status
	r.status_set = true
	r.started = true
	r.reason_len = 0
	if len(content_type) > 0 && !send_content_type(x.req.resp, c, r, content_type, ct_checked) {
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
// Content-Type header, automatic Content-Length, body and end. A fresh
// answer with no earlier headers goes straight into the loop cork buffer:
// the constant header name is not rechecked, and the value is checked for
// CR, LF and NUL only. Everything else keeps the general path below.
@(require_results)
response_send :: proc (h: Response_Handle, status: int, body: []u8, content_type := "") -> bool {
	_, c, x, ok := validate_handle(h)
	if !ok {
		return false
	}
	return response_send_core(c, x, status, body, content_type, false)
}

// response_send_checked is response_send through a pointer to the handle
// for a caller that already checked content_type for CR, LF and NUL, so
// the value is not checked a second time and the handle is not copied.
// Giving it an unchecked value can inject response headers.
@(require_results)
response_send_checked :: proc (h: ^Response_Handle, status: int, body: []u8, content_type := "") -> bool {
	_, c, x, ok := validate_handle(h^)
	if !ok {
		return false
	}
	return response_send_core(c, x, status, body, content_type, true)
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
