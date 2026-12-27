package server

import "onaz:net/loop"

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
