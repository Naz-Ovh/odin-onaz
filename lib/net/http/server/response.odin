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
	// A finished answer already released its file stream; only a live one
	// (file open or corked) needs the close and the zeroing.
	if r.send_file.file != nil || r.send_file.corked {
		release_file_stream(&r.send_file)
	}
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
get_resp_conn :: #force_inline proc (h: Response_Handle) -> (srv: ^Server, c: ^Conn_State, x: ^Conn_Extra, ok: bool) {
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
validate_handle :: #force_inline proc (h: Response_Handle) -> (^Server, ^Conn_State, ^Conn_Extra, bool) {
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
	if len(reason) > 0 {
		copy(x.resp.reason_buf[:], transmute([]u8)reason)
	}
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
	// Framing names are decided by length first, so an ordinary header
	// pays no case-insensitive comparison at all.
	switch len(name) {
	case len("Content-Length"):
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
		}
	case len("Transfer-Encoding"):
		if header_name_ci(name, "Transfer-Encoding") {
			if x.resp.has_transfer_encoding || !has_ci_token(value, "chunked") {
				return false
			}
			x.resp.has_transfer_encoding = true
			x.resp.user_chunked = true
			x.resp.chunked = true
			x.resp.use_auto_length = false
		}
	case len("Connection"):
		if header_name_ci(name, "Connection") {
			x.resp.has_connection = true
			if has_ci_token(value, "close") {
				x.resp.close_after = true
			}
		}
	case len("Date"):
		if header_name_ci(name, "Date") {
			x.resp.has_date = true
		}
	}
	if !header_append_line(&x.resp, name, value, c.server.allocator) {
		return false
	}
	x.resp.started = true
	return true
}
