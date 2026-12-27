package server

import "onaz:net/http/parse"
import "onaz:net/loop"

HEADER_INLINE :: 256

// HEADER_KEEP_BYTES is the largest header buffer that a connection keeps for its next answer.
@(private)
HEADER_KEEP_BYTES :: 1024

Resp_State :: struct {
	// Hot framing and state fields come first; the inline scratch buffers are
	// last so a simple response touches only the leading cache lines.
	headers_dyn:           [dynamic]u8,
	pending:               [dynamic]u8,
	declared_length:       u64,
	auto_content_length:   u64,
	body_written:          u64,
	status:                int,
	reason_len:            int,
	headers_total:         int,
	active:                bool,
	ended:                 bool,
	started:               bool,
	head_sent:             bool,
	status_set:            bool,
	has_content_length:    bool,
	has_transfer_encoding: bool,
	user_chunked:          bool,
	has_connection:        bool,
	has_date:              bool,
	use_auto_length:       bool,
	chunked:               bool,
	close_after:           bool,
	is_head:               bool,
	send_file:             File_Stream,
	reason_buf:            [64]u8,
	headers_inline:        [HEADER_INLINE]u8,
}

@(private)
resp_release_buffers :: proc (r: ^Resp_State) {
	release_file_stream(&r.send_file)
	if r.headers_dyn != nil {
		delete(r.headers_dyn)
		r.headers_dyn = {}
	}
	if r.pending != nil {
		delete(r.pending)
		r.pending = {}
	}
}

// resp_headers_clear forgets the headers of an answer. A small buffer stays for the next answer on
// the connection, so an app with many headers does not allocate for each one.
@(private)
resp_headers_clear :: #force_inline proc (r: ^Resp_State) {
	if r.headers_dyn != nil {
		if cap(r.headers_dyn) <= HEADER_KEEP_BYTES {
			clear(&r.headers_dyn)
		} else {
			delete(r.headers_dyn)
			r.headers_dyn = {}
		}
	}
	r.headers_total = 0
}

// resp_reset_state clears every response field and releases big dynamic
// buffers without wiping the inline header/reason arrays: their lengths
// are reset and only written ranges are ever read.
@(private)
resp_reset_state :: proc (r: ^Resp_State) {
	resp_headers_clear(r)
	release_file_stream(&r.send_file)
	if r.pending != nil {
		delete(r.pending)
		r.pending = {}
	}
	r.active = false
	r.ended = false
	r.started = false
	r.head_sent = false
	r.status_set = false
	r.status = 0
	r.reason_len = 0
	r.has_content_length = false
	r.has_transfer_encoding = false
	r.user_chunked = false
	r.has_connection = false
	r.has_date = false
	r.use_auto_length = false
	r.chunked = false
	r.close_after = false
	r.is_head = false
	r.declared_length = 0
	r.auto_content_length = 0
	r.body_written = 0
}

@(private)
map_loop_error :: proc "contextless" (err: loop.Error) -> Response_Error {
	switch err {
	case .None:
		return .None
	case .Backpressure:
		return .Backpressure
	case .Allocation:
		return .Out_Of_Memory
	case .Invalid, .Unsupported, .Permission_Denied, .System, .Capacity, .Closed:
		return .Closed
	}
	return .Closed
}

// response_minor_version returns the HTTP minor version of the active request, or -1 when the
// handle is no longer active.
response_minor_version :: proc(h: Response_Handle) -> int {
	_, _, x, ok := get_resp_conn(h)
	if !ok {
		return -1
	}
	return x.req.minor_version
}

@(private)
get_resp_conn :: proc (h: Response_Handle) -> (srv: ^Server, c: ^Conn_State, x: ^Conn_Extra, ok: bool) {
	if h.server == nil || !h.server.initialized {
		return nil, nil, nil, false
	}
	srv = h.server
	ext := loop.socket_ext(&srv.lp, h.sock)
	if ext == nil {
		return nil, nil, nil, false
	}
	c = cast(^Conn_State)ext
	if c.closed || c.upgraded || c.server != srv || c.seq != h.seq {
		return nil, nil, nil, false
	}
	x = c.extra
	if x == nil || !x.resp.active || x.resp.ended {
		return nil, nil, nil, false
	}
	return srv, c, x, true
}

@(private)
cork_begin :: proc (c: ^Conn_State) -> bool {
	x := c.extra
	if x == nil || c.closed || x.in_data || x.in_cork {
		return false
	}
	if loop.cork(&c.server.lp, c.sock) == .None {
		x.in_cork = true
		return true
	}
	return false
}

@(private)
cork_end :: proc (c: ^Conn_State, did: bool) {
	if !did || c.closed {
		return
	}
	x := c.extra
	if x == nil {
		return
	}
	x.in_cork = false
	_ = loop.uncork(&c.server.lp, c.sock)
}

@(private)
out_emit :: proc (c: ^Conn_State, data: []u8) -> bool {
	if len(data) == 0 {
		return true
	}
	x := c.extra
	if x == nil {
		return false
	}
	if len(x.resp.pending) > 0 {
		return dyn_append_bytes(&x.resp.pending, data, c.server.allocator)
	}
	n, err := loop.write(&c.server.lp, c.sock, data)
	if err == .None {
		return n == len(data)
	}
	if err == .Backpressure {
		if n < 0 {
			n = 0
		}
		if n >= len(data) {
			return true
		}
		return dyn_append_bytes(&x.resp.pending, data[n:], c.server.allocator)
	}
	return false
}

@(private)
out_emit_str :: proc (c: ^Conn_State, data: string) -> bool {
	return out_emit(c, transmute([]u8)data)
}

@(private)
out_flush :: proc (c: ^Conn_State) -> loop.Error {
	x := c.extra
	if x == nil {
		return .Closed
	}
	for len(x.resp.pending) > 0 {
		old := len(x.resp.pending)
		n, err := loop.write(&c.server.lp, c.sock, x.resp.pending[:])
		if err != .None && err != .Backpressure {
			return err
		}
		if n < 0 {
			n = 0
		}
		if n > old {
			n = old
		}
		if n > 0 {
			remaining := old - n
			if remaining > 0 {
				copy(x.resp.pending[:remaining], x.resp.pending[n:old])
			}
			if rerr := resize(&x.resp.pending, remaining); rerr != nil {
				return .Allocation
			}
		}
		if err == .Backpressure {
			return .Backpressure
		}
		if n == 0 && len(x.resp.pending) > 0 {
			return .Backpressure
		}
	}
	return .None
}

@(private)
validate_handle :: proc (h: Response_Handle) -> (^Server, ^Conn_State, ^Conn_Extra, bool) {
	return get_resp_conn(h)
}

// response_status sets the response status and optional reason phrase.
// The reason is copied and must not contain CR/LF.
@(require_results)
response_status :: proc (h: Response_Handle, code: int, reason := "") -> bool {
	_, _, x, ok := validate_handle(h)
	if !ok || x.resp.head_sent || code < 100 || code > 599 {
		return false
	}
	if len(reason) > len(x.resp.reason_buf) || !valid_header_value(reason) {
		return false
	}
	x.resp.status = code
	x.resp.status_set = true
	x.resp.started = true
	x.resp.reason_len = len(reason)
	copy(x.resp.reason_buf[:], transmute([]u8)reason)
	return true
}

@(private)
header_name_ci :: proc "contextless" (name: string, lit: string) -> bool {
	return eq_ci(name, lit)
}

// response_header appends one response header before the head is sent.
// Content-Length, Transfer-Encoding: chunked and Connection are tracked
// for framing and keep-alive.
@(require_results)
response_header :: proc (h: Response_Handle, name: string, value: string) -> bool {
	_, c, x, ok := validate_handle(h)
	if !ok || x.resp.head_sent {
		return false
	}
	if !valid_header_name(name) || !valid_header_value(value) {
		return false
	}
	line_len := len(name) + 2 + len(value) + 2
	if line_len > c.server.options.max_head_bytes - x.resp.headers_total {
		return false
	}
	if header_name_ci(name, "Content-Length") {
		if x.resp.has_content_length {
			return false
		}
		length, parsed := parse.parse_u64_decimal(value)
		if !parsed {
			return false
		}
		x.resp.has_content_length = true
		x.resp.declared_length = length
		x.resp.use_auto_length = false
		x.resp.chunked = false
	} else if header_name_ci(name, "Transfer-Encoding") {
		if x.resp.has_transfer_encoding || !has_ci_token(value, "chunked") {
			return false
		}
		x.resp.has_transfer_encoding = true
		x.resp.user_chunked = true
		x.resp.chunked = true
		x.resp.use_auto_length = false
	} else if header_name_ci(name, "Connection") {
		x.resp.has_connection = true
		if has_ci_token(value, "close") {
			x.resp.close_after = true
		}
	} else if header_name_ci(name, "Date") {
		x.resp.has_date = true
	}
	if !header_append_line(&x.resp, name, value, c.server.allocator) {
		return false
	}
	x.resp.started = true
	return true
}

@(private)
prepare_write_mode :: proc (c: ^Conn_State) -> bool {
	x := c.extra
	if x == nil {
		return false
	}
	r := &x.resp
	if r.has_content_length {
		r.chunked = false
		r.use_auto_length = false
		return true
	}
	if r.has_transfer_encoding {
		if !r.user_chunked {
			return false
		}
		r.chunked = true
		r.use_auto_length = false
		return true
	}
	r.chunked = true
	r.use_auto_length = false
	return true
}

@(private)
checked_add_u64 :: proc "contextless" (a, b: u64) -> (u64, bool) {
	if b > max(u64) - a {
		return 0, false
	}
	return a + b, true
}

@(private)
write_fixed_body :: proc (c: ^Conn_State, data: []u8) -> (written: int, err: Response_Error) {
	x := c.extra
	if x == nil {
		return 0, .Closed
	}
	r := &x.resp
	declared := r.declared_length
	if r.use_auto_length {
		declared = r.auto_content_length
	}
	if r.body_written > declared || u64(len(data)) > declared - r.body_written {
		return 0, .Invalid
	}
	total := len(data)
	for written < total {
		if len(r.pending) > 0 {
			ferr := out_flush(c)
			if ferr == .Backpressure || len(r.pending) > 0 {
				return written, .Backpressure
			}
			if ferr != .None {
				return written, map_loop_error(ferr)
			}
		}
		piece := total - written
		if piece > c.server.options.max_pending_bytes {
			piece = c.server.options.max_pending_bytes
		}
		n, werr := loop.write(&c.server.lp, c.sock, data[written:written + piece])
		if werr == .None {
			if n <= 0 {
				return written, .Closed
			}
			if n > piece {
				n = piece
			}
			written += n
			r.body_written += u64(n)
			continue
		}
		if werr == .Backpressure {
			if n < 0 {
				n = 0
			}
			if n > piece {
				n = piece
			}
			if n < piece {
				if !dyn_append_bytes(&r.pending, data[written + n:written + piece], c.server.allocator) {
					return written + n, .Out_Of_Memory
				}
			}
			written += piece
			r.body_written += u64(piece)
			ferr := out_flush(c)
			if ferr != .None && ferr != .Backpressure {
				return written, map_loop_error(ferr)
			}
			return written, .Backpressure
		}
		return written, map_loop_error(werr)
	}
	return written, .None
}

@(private)
write_chunked_body :: proc (c: ^Conn_State, data: []u8) -> (written: int, err: Response_Error) {
	x := c.extra
	if x == nil {
		return 0, .Closed
	}
	r := &x.resp
	total := len(data)
	max_piece := c.server.options.max_pending_bytes - 24
	if max_piece < 1 {
		max_piece = 1
	}
	for written < total {
		if len(r.pending) > 0 {
			ferr := out_flush(c)
			if ferr == .Backpressure || len(r.pending) > 0 {
				return written, .Backpressure
			}
			if ferr != .None {
				return written, map_loop_error(ferr)
			}
		}
		piece := total - written
		if piece > max_piece {
			piece = max_piece
		}
		if _, ok := checked_add_u64(r.body_written, u64(piece)); !ok {
			return written, .Invalid
		}
		hex_buf: [20]u8 = ---
		hex_n := format_hex_lower(hex_buf[:], u64(piece))
		if hex_n == 0 || !dyn_append_bytes(&r.pending, hex_buf[:hex_n], c.server.allocator) ||
		   !dyn_append_str(&r.pending, "\r\n", c.server.allocator) ||
		   !dyn_append_bytes(&r.pending, data[written:written + piece], c.server.allocator) ||
		   !dyn_append_str(&r.pending, "\r\n", c.server.allocator) {
			return written, .Out_Of_Memory
		}
		written += piece
		r.body_written += u64(piece)
		ferr := out_flush(c)
		if ferr == .Backpressure || len(r.pending) > 0 {
			return written, .Backpressure
		}
		if ferr != .None {
			return written, map_loop_error(ferr)
		}
	}
	return written, .None
}

@(private)
write_body :: proc (c: ^Conn_State, data: []u8) -> (written: int, err: Response_Error) {
	x := c.extra
	if x == nil {
		return 0, .Closed
	}
	r := &x.resp
	if len(data) == 0 {
		return 0, .None
	}
	if !r.head_sent {
		if !prepare_write_mode(c) {
			return 0, .Invalid
		}
		herr := flush_head(c)
		if herr != .None {
			return 0, herr
		}
		if len(r.pending) > 0 {
			ferr := out_flush(c)
			if ferr == .Backpressure || len(r.pending) > 0 {
				return 0, .Backpressure
			}
			if ferr != .None {
				return 0, map_loop_error(ferr)
			}
		}
	}
	if r.chunked {
		return write_chunked_body(c, data)
	}
	return write_fixed_body(c, data)
}

// response_write appends body bytes. If no Content-Length was supplied the
// body is framed as chunked. When the socket backpressures, written is the
// number accepted (including bounded pending bytes); wait for on_writable
// and retry data[written:] when written < len(data).
@(require_results)
response_write :: proc (h: Response_Handle, data: []u8) -> (written: int, err: Response_Error) {
	_, c, x, ok := validate_handle(h)
	if !ok {
		return 0, .Invalid
	}
	if x.resp.is_head {
		total, add_ok := checked_add_u64(x.resp.body_written, u64(len(data)))
		if !add_ok {
			return 0, .Invalid
		}
		x.resp.body_written = total
		x.resp.started = true
		return len(data), .None
	}
	did := cork_begin(c)
	written, err = write_body(c, data)
	cork_end(c, did)
	return written, err
}

// response_flush_head sends a prepared head to the client at once, before any body byte.
// It returns false when nothing is prepared, for a HEAD answer, or when the send failed.
@(require_results)
response_flush_head :: proc (h: Response_Handle) -> bool {
	_, c, x, ok := validate_handle(h)
	if !ok || x.resp.is_head {
		return false
	}
	if x.resp.head_sent {
		return true
	}
	if !prepare_write_mode(c) {
		return false
	}
	did := cork_begin(c)
	err := flush_head(c)
	cork_end(c, did)
	if err != .None || c.closed || c.extra != x {
		return false
	}
	return true
}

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
		begin_shutdown(c)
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
