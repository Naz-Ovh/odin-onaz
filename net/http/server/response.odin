package server

import "core:mem"
import "onaz:net/http/parse"
import "onaz:net/loop"

HEADER_INLINE :: 256

Resp_State :: struct {
	active:             bool,
	ended:              bool,
	started:            bool,
	head_sent:          bool,
	status_set:         bool,
	status:             int,
	reason_buf:         [64]u8,
	reason_len:         int,
	headers_inline:     [HEADER_INLINE]u8,
	headers_total:      int,
	headers_dyn:        [dynamic]u8,
	has_content_length: bool,
	has_transfer_encoding: bool,
	user_chunked:       bool,
	has_connection:     bool,
	has_date:           bool,
	use_auto_length:    bool,
	chunked:            bool,
	close_after:        bool,
	is_head:            bool,
	declared_length:    u64,
	auto_content_length: u64,
	body_written:       u64,
	pending:            [dynamic]u8,
}

@(private)
resp_release_buffers :: proc (c: ^Conn_State) {
	delete(c.resp.headers_dyn)
	c.resp.headers_dyn = {}
	delete(c.resp.pending)
	c.resp.pending = {}
}

@(private)
resp_reset :: proc (c: ^Conn_State) {
	resp_release_buffers(c)
	c.resp = {}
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

@(private)
get_resp_conn :: proc (h: Response_Handle) -> (srv: ^Server, c: ^Conn_State, ok: bool) {
	if h.server == nil || !h.server.initialized {
		return nil, nil, false
	}
	srv = h.server
	ext := loop.socket_ext(&srv.lp, h.sock)
	if ext == nil {
		return nil, nil, false
	}
	c = cast(^Conn_State)ext
	if c.closed || c.upgraded || c.server != srv || c.seq != h.seq {
		return nil, nil, false
	}
	if !c.resp.active || c.resp.ended {
		return nil, nil, false
	}
	return srv, c, true
}

@(private)
cork_begin :: proc (c: ^Conn_State) -> bool {
	if c.closed || c.in_data || c.in_cork {
		return false
	}
	if loop.cork(&c.server.lp, c.sock) == .None {
		c.in_cork = true
		return true
	}
	return false
}

@(private)
cork_end :: proc (c: ^Conn_State, did: bool) {
	if !did || c.closed {
		return
	}
	c.in_cork = false
	_ = loop.uncork(&c.server.lp, c.sock)
}

@(private)
header_current :: proc (r: ^Resp_State) -> []u8 {
	if len(r.headers_dyn) > 0 || r.headers_total > HEADER_INLINE {
		return r.headers_dyn[:]
	}
	return r.headers_inline[:r.headers_total]
}

@(private)
header_append :: proc (r: ^Resp_State, data: []u8, allocator: mem.Allocator) -> bool {
	if len(data) == 0 {
		return true
	}
	if len(data) > max(int) - r.headers_total {
		return false
	}
	total := r.headers_total + len(data)
	if r.headers_total <= HEADER_INLINE && total <= HEADER_INLINE {
		copy(r.headers_inline[r.headers_total:], data)
		r.headers_total = total
		return true
	}
	if len(r.headers_dyn) == 0 {
		if r.headers_dyn == nil {
			r.headers_dyn = make([dynamic]u8, 0, 0, allocator)
		}
		if r.headers_total > 0 {
			if rerr := resize(&r.headers_dyn, r.headers_total); rerr != nil {
				return false
			}
			copy(r.headers_dyn[:], r.headers_inline[:r.headers_total])
		}
	}
	if rerr := resize(&r.headers_dyn, total); rerr != nil {
		return false
	}
	copy(r.headers_dyn[r.headers_total:], data)
	r.headers_total = total
	return true
}

@(private)
header_append_line :: proc (r: ^Resp_State, name, value: string, allocator: mem.Allocator) -> bool {
	if !header_append(r, transmute([]u8)name, allocator) {
		return false
	}
	if !header_append(r, transmute([]u8)string(": "), allocator) {
		return false
	}
	if !header_append(r, transmute([]u8)value, allocator) {
		return false
	}
	return header_append(r, transmute([]u8)string("\r\n"), allocator)
}

@(private)
out_emit :: proc (c: ^Conn_State, data: []u8) -> bool {
	if len(data) == 0 {
		return true
	}
	if len(c.resp.pending) > 0 {
		return dyn_append_bytes(&c.resp.pending, data, c.server.allocator)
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
		return dyn_append_bytes(&c.resp.pending, data[n:], c.server.allocator)
	}
	return false
}

@(private)
out_emit_str :: proc (c: ^Conn_State, data: string) -> bool {
	return out_emit(c, transmute([]u8)data)
}

@(private)
out_flush :: proc (c: ^Conn_State) -> loop.Error {
	for len(c.resp.pending) > 0 {
		old := len(c.resp.pending)
		n, err := loop.write(&c.server.lp, c.sock, c.resp.pending[:])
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
				copy(c.resp.pending[:remaining], c.resp.pending[n:old])
			}
			if rerr := resize(&c.resp.pending, remaining); rerr != nil {
				return .Allocation
			}
		}
		if err == .Backpressure {
			return .Backpressure
		}
		if n == 0 && len(c.resp.pending) > 0 {
			return .Backpressure
		}
	}
	return .None
}

@(private)
flush_head :: proc (c: ^Conn_State) -> Response_Error {
	r := &c.resp
	if r.head_sent {
		return .None
	}
	code := r.status if r.status_set else 200
	reason := string(r.reason_buf[:r.reason_len]) if r.reason_len > 0 else reason_for_status(code)
	line_buf: [160]u8
	status_line, line_ok := build_status_line(line_buf[:], code, reason)
	if !line_ok {
		return .Invalid
	}
	if !out_emit(c, transmute([]u8)status_line) {
		return .Closed if c.closed else .Out_Of_Memory
	}
	if !r.has_date {
		date_buf: [40]u8
		date := format_http_date(date_buf[:])
		header_buf: [64]u8
		pos := 0
		if len(date) == 0 || !put_bytes(header_buf[:], &pos, "Date: ") ||
		   !put_bytes(header_buf[:], &pos, date) || !put_bytes(header_buf[:], &pos, "\r\n") {
			return .Invalid
		}
		if !out_emit(c, header_buf[:pos]) {
			return .Closed if c.closed else .Out_Of_Memory
		}
	}
	if r.chunked && !r.has_transfer_encoding {
		if !out_emit_str(c, "Transfer-Encoding: chunked\r\n") {
			return .Closed if c.closed else .Out_Of_Memory
		}
	}
	if !r.chunked && !r.has_content_length && r.use_auto_length {
		length_buf: [48]u8
		pos := 0
		if !put_bytes(length_buf[:], &pos, "Content-Length: ") ||
		   !put_uint(length_buf[:], &pos, r.auto_content_length, 0) ||
		   !put_bytes(length_buf[:], &pos, "\r\n") {
			return .Invalid
		}
		if !out_emit(c, length_buf[:pos]) {
			return .Closed if c.closed else .Out_Of_Memory
		}
	}
	if r.close_after && !r.has_connection {
		if !out_emit_str(c, "Connection: close\r\n") {
			return .Closed if c.closed else .Out_Of_Memory
		}
	}
	hbytes := header_current(r)
	if len(hbytes) > 0 && !out_emit(c, hbytes) {
		return .Closed if c.closed else .Out_Of_Memory
	}
	if !out_emit_str(c, "\r\n") {
		return .Closed if c.closed else .Out_Of_Memory
	}
	r.head_sent = true
	delete(r.headers_dyn)
	r.headers_dyn = {}
	r.headers_total = 0
	err := out_flush(c)
	if err != .None && err != .Backpressure {
		return map_loop_error(err)
	}
	return .None
}

@(private)
validate_handle :: proc (h: Response_Handle) -> (^Server, ^Conn_State, bool) {
	return get_resp_conn(h)
}

// response_status sets the response status and optional reason phrase.
// The reason is copied and must not contain CR/LF.
@(require_results)
response_status :: proc (h: Response_Handle, code: int, reason := "") -> bool {
	_, c, ok := validate_handle(h)
	if !ok || c.resp.head_sent || code < 100 || code > 599 {
		return false
	}
	if len(reason) > len(c.resp.reason_buf) || !valid_header_value(reason) {
		return false
	}
	c.resp.status = code
	c.resp.status_set = true
	c.resp.started = true
	c.resp.reason_len = len(reason)
	copy(c.resp.reason_buf[:], transmute([]u8)reason)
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
	_, c, ok := validate_handle(h)
	if !ok || c.resp.head_sent {
		return false
	}
	if !valid_header_name(name) || !valid_header_value(value) {
		return false
	}
	line_len := len(name) + 2 + len(value) + 2
	if line_len > c.server.options.max_head_bytes - c.resp.headers_total {
		return false
	}
	if header_name_ci(name, "Content-Length") {
		if c.resp.has_content_length {
			return false
		}
		length, parsed := parse.parse_u64_decimal(value)
		if !parsed {
			return false
		}
		c.resp.has_content_length = true
		c.resp.declared_length = length
		c.resp.use_auto_length = false
		c.resp.chunked = false
	} else if header_name_ci(name, "Transfer-Encoding") {
		if c.resp.has_transfer_encoding || !has_ci_token(value, "chunked") {
			return false
		}
		c.resp.has_transfer_encoding = true
		c.resp.user_chunked = true
		c.resp.chunked = true
		c.resp.use_auto_length = false
	} else if header_name_ci(name, "Connection") {
		c.resp.has_connection = true
		if has_ci_token(value, "close") {
			c.resp.close_after = true
		}
	} else if header_name_ci(name, "Date") {
		c.resp.has_date = true
	}
	if !header_append_line(&c.resp, name, value, c.server.allocator) {
		return false
	}
	c.resp.started = true
	return true
}

@(private)
prepare_write_mode :: proc (c: ^Conn_State) -> bool {
	r := &c.resp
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
	r := &c.resp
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
	r := &c.resp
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
		hex_buf: [20]u8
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
	r := &c.resp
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
	_, c, ok := validate_handle(h)
	if !ok {
		return 0, .Invalid
	}
	if c.resp.is_head {
		total, add_ok := checked_add_u64(c.resp.body_written, u64(len(data)))
		if !add_ok {
			return 0, .Invalid
		}
		c.resp.body_written = total
		c.resp.started = true
		return len(data), .None
	}
	did := cork_begin(c)
	written, err = write_body(c, data)
	cork_end(c, did)
	return written, err
}

@(private)
append_trailer :: proc (c: ^Conn_State) -> bool {
	return out_emit_str(c, "0\r\n\r\n")
}

@(private)
complete_wire :: proc (c: ^Conn_State) -> bool {
	r := &c.resp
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

@(private)
finish_response :: proc (c: ^Conn_State) -> bool {
	r := &c.resp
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
	if len(c.resp.pending) > 0 {
		return
	}
	if c.resp.close_after || c.peer_ended {
		begin_shutdown(c)
		return
	}
	if c.input_state == .Wait_Response {
		if c.in_feed {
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
	_, c, ok := validate_handle(h)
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
	r := &c.resp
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
	_, c, ok := validate_handle(h)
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
	if !response_status(h, status) {
		return false
	}
	if len(content_type) > 0 {
		if !response_header(h, "Content-Type", content_type) {
			return false
		}
	}
	return response_end_with_body(h, body)
}

@(private)
send_simple :: proc (c: ^Conn_State, code: int, allow := "") -> bool {
	buf: [256]u8
	text, ok := build_simple_response(buf[:], code, allow)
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
