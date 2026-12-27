package server

import "core:mem"

@(private)
header_current :: #force_inline proc (r: ^Resp_State) -> []u8 {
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
	// Grow by doubling, so a big header set costs one allocation and not one per line.
	if total > cap(r.headers_dyn) {
		if r.headers_dyn == nil {
			r.headers_dyn = make([dynamic]u8, 0, 0, allocator)
		}
		if rerr := reserve(&r.headers_dyn, max(total, 2 * cap(r.headers_dyn), 2 * HEADER_INLINE)); rerr != nil {
			return false
		}
	}
	if len(r.headers_dyn) == 0 {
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

// header_append_line writes one "name: value\r\n" line with one capacity
// check: the inline room takes it in place, otherwise the dynamic buffer
// grows once for the whole line.
@(private)
header_append_line :: proc (r: ^Resp_State, name, value: string, allocator: mem.Allocator) -> bool {
	line_len := len(name) + 2 + len(value) + 2
	if line_len < len(name) || line_len > max(int) - r.headers_total {
		return false
	}
	total := r.headers_total + line_len
	if r.headers_total <= HEADER_INLINE && total <= HEADER_INLINE {
		pos := r.headers_total
		copy(r.headers_inline[pos:], name)
		pos += len(name)
		copy(r.headers_inline[pos:], ": ")
		pos += 2
		copy(r.headers_inline[pos:], value)
		pos += len(value)
		copy(r.headers_inline[pos:], "\r\n")
		r.headers_total = total
		return true
	}
	if total > cap(r.headers_dyn) {
		if r.headers_dyn == nil {
			r.headers_dyn = make([dynamic]u8, 0, 0, allocator)
		}
		if rerr := reserve(&r.headers_dyn, max(total, 2 * cap(r.headers_dyn), 2 * HEADER_INLINE)); rerr != nil {
			return false
		}
	}
	if len(r.headers_dyn) == 0 && r.headers_total > 0 {
		if rerr := resize(&r.headers_dyn, r.headers_total); rerr != nil {
			return false
		}
		copy(r.headers_dyn[:], r.headers_inline[:r.headers_total])
	}
	if rerr := resize(&r.headers_dyn, total); rerr != nil {
		return false
	}
	pos := r.headers_total
	copy(r.headers_dyn[pos:], name)
	pos += len(name)
	copy(r.headers_dyn[pos:], ": ")
	pos += 2
	copy(r.headers_dyn[pos:], value)
	pos += len(value)
	copy(r.headers_dyn[pos:], "\r\n")
	r.headers_total = total
	return true
}

@(private)
flush_head_split :: proc (c: ^Conn_State, r: ^Resp_State, status_line, date: string) -> Response_Error {
	if !out_emit(c, transmute([]u8)status_line) {
		return .Closed if c.closed else .Out_Of_Memory
	}
	if !r.has_date {
		header_buf: [64]u8 = ---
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
		length_buf: [48]u8 = ---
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
	return .None
}

// build_head_buffer assembles the common response head in out. It returns
// fits=false when the head exceeds out, leaving the caller to use the split
// emitter. Only bytes in out[:pos] are read; out may be uninitialized.
@(private)
build_head_buffer :: proc (c: ^Conn_State, r: ^Resp_State, out: []u8) -> (pos: int, err: Response_Error, fits: bool) {
	code := r.status if r.status_set else 200
	reason := string(r.reason_buf[:r.reason_len]) if r.reason_len > 0 else reason_for_status(code)
	hbytes := header_current(r)
	need := 15 + len(reason)
	if !r.has_date {
		need += 6 + 29 + 2 // "Date: " + IMF-fixdate + CRLF
	}
	if r.chunked && !r.has_transfer_encoding {
		need += len("Transfer-Encoding: chunked\r\n")
	}
	if !r.chunked && !r.has_content_length && r.use_auto_length {
		need += len("Content-Length: ") + 20 + 2
	}
	if r.close_after && !r.has_connection {
		need += len("Connection: close\r\n")
	}
	need += len(hbytes) + 2
	if need > len(out) {
		return 0, .None, false
	}
	if code == 200 && r.reason_len == 0 && len(hbytes) == 0 &&
	   !r.chunked && !r.has_content_length && r.use_auto_length &&
	   !r.close_after && !r.has_date {
		date := format_http_date(c.server)
		if len(date) == 0 {
			return 0, .Invalid, false
		}
		prefix :: "HTTP/1.1 200 OK\r\nDate: "
		mid :: "\r\nContent-Length: "
		total := len(prefix) + len(date) + len(mid) + 20 + 4
		if total > len(out) {
			return 0, .None, false
		}
		store_wide(out, prefix)
		pos = len(prefix)
		pos = copy_chunks(out, pos, transmute([]u8)date)
		store_wide(out[pos:], mid)
		pos += len(mid)
		pos = put_u64_at(out, pos, r.auto_content_length)
		if pos < 0 {
			return 0, .Invalid, false
		}
		store_wide(out[pos:], "\r\n\r\n")
		pos += 4
		return pos, .None, true
	}
	date := ""
	if !r.has_date {
		date = format_http_date(c.server)
		if len(date) == 0 {
			return 0, .Invalid, false
		}
	}
	ok := put_bytes(out, &pos, "HTTP/1.1 ") &&
		put_uint(out, &pos, u64(code), 0) &&
		put_bytes(out, &pos, " ") &&
		put_bytes(out, &pos, reason) &&
		put_bytes(out, &pos, "\r\n")
	if ok && !r.has_date {
		ok = put_bytes(out, &pos, "Date: ") &&
			put_bytes(out, &pos, date) &&
			put_bytes(out, &pos, "\r\n")
	}
	if ok && r.chunked && !r.has_transfer_encoding {
		ok = put_bytes(out, &pos, "Transfer-Encoding: chunked\r\n")
	}
	if ok && !r.chunked && !r.has_content_length && r.use_auto_length {
		ok = put_bytes(out, &pos, "Content-Length: ") &&
			put_uint(out, &pos, r.auto_content_length, 0) &&
			put_bytes(out, &pos, "\r\n")
	}
	if ok && r.close_after && !r.has_connection {
		ok = put_bytes(out, &pos, "Connection: close\r\n")
	}
	if ok && len(hbytes) > 0 {
		ok = put_bytes(out, &pos, transmute(string)hbytes)
	}
	if ok {
		ok = put_bytes(out, &pos, "\r\n")
	}
	if !ok {
		return 0, .Invalid, false
	}
	return pos, .None, true
}

// flush_head emits the response head in one loop write when it fits in 512
// bytes, falling back to split writes for larger header sets.
@(private)
flush_head :: proc (c: ^Conn_State) -> Response_Error {
	x := c.extra
	if x == nil {
		return .Closed
	}
	r := &x.resp
	if r.head_sent {
		return .None
	}
	head_buf: [512]u8 = ---
	pos, herr, fits := build_head_buffer(c, r, head_buf[:])
	if herr != .None {
		return herr
	}
	if fits {
		if !out_emit(c, head_buf[:pos]) {
			return .Closed if c.closed else .Out_Of_Memory
		}
	} else {
		code := r.status if r.status_set else 200
		reason := string(r.reason_buf[:r.reason_len]) if r.reason_len > 0 else reason_for_status(code)
		line_buf: [160]u8 = ---
		status_line, line_ok := build_status_line(line_buf[:], code, reason)
		if !line_ok {
			return .Invalid
		}
		date := ""
		if !r.has_date {
			date = format_http_date(c.server)
		}
		if e := flush_head_split(c, r, status_line, date); e != .None {
			return e
		}
	}
	if c.extra != x {
		return .Closed
	}
	r.head_sent = true
	resp_headers_clear(r)
	err := out_flush(c)
	if err != .None && err != .Backpressure {
		return map_loop_error(err)
	}
	return .None
}

