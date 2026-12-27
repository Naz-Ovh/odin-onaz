package server

// Prepared_Header is one fixed header line ("Name: value\r\n") that was checked once, at startup.
// Make it only with prepared_header_make; a hand-made one skips the check.
Prepared_Header :: struct {
	line:     string,
	name_len: int,
}

// prepared_header_make checks a fixed header and builds its line in allocator. It refuses a bad name or
// value, and the names that the engine tracks for framing (Content-Length, Transfer-Encoding, Connection, Date).
@(require_results)
prepared_header_make :: proc (name, value: string, allocator := context.allocator) -> (p: Prepared_Header, ok: bool) {
	if !valid_header_name(name) || !valid_header_value(value) {
		return {}, false
	}
	if header_name_ci(name, "Content-Length") || header_name_ci(name, "Transfer-Encoding") ||
	   header_name_ci(name, "Connection") || header_name_ci(name, "Date") {
		return {}, false
	}
	buf, err := make([]u8, len(name) + 2 + len(value) + 2, allocator)
	if err != nil {
		return {}, false
	}
	copy(buf, name)
	copy(buf[len(name):], ": ")
	copy(buf[len(name) + 2:], value)
	copy(buf[len(buf) - 2:], "\r\n")
	return Prepared_Header{line = string(buf), name_len = len(name)}, true
}

// prepared_header_name returns the name part of a prepared header.
prepared_header_name :: proc "contextless" (p: Prepared_Header) -> string {
	return p.line[:p.name_len]
}

// prepared_header_value returns the value part of a prepared header.
prepared_header_value :: proc "contextless" (p: Prepared_Header) -> string {
	return p.line[p.name_len + 2:len(p.line) - 2]
}

// response_header_prepared appends a header that was checked at startup, as one copy and with no check
// of its bytes. It fails when the handle is not live, the head was sent or the head would grow too big.
@(require_results)
response_header_prepared :: proc (h: Response_Handle, p: Prepared_Header) -> bool {
	_, c, x, ok := validate_handle(h)
	if !ok || x.resp.head_sent || len(p.line) == 0 {
		return false
	}
	if len(p.line) > c.server.options.max_head_bytes - x.resp.headers_total {
		return false
	}
	if !header_append(&x.resp, transmute([]u8)p.line, c.server.allocator) {
		return false
	}
	x.resp.started = true
	return true
}

// response_headers_prepared appends a list of prepared headers in one call, with one bounds check and
// one copy when they fit in the inline room. It fails when the handle is not live, the head was sent
// or the head would grow too big.
@(require_results)
response_headers_prepared :: proc (h: Response_Handle, list: []Prepared_Header) -> bool {
	_, c, x, ok := validate_handle(h)
	if !ok || x.resp.head_sent {
		return false
	}
	r := &x.resp
	if r.headers_total <= HEADER_INLINE {
		pos := r.headers_total
		fits := true
		for p in list {
			if len(p.line) == 0 {
				continue
			}
			if len(p.line) > HEADER_INLINE - pos {
				fits = false
				break
			}
			copy(r.headers_inline[pos:], transmute([]u8)p.line)
			pos += len(p.line)
		}
		if fits && pos <= c.server.options.max_head_bytes {
			if pos > r.headers_total {
				r.started = true
			}
			r.headers_total = pos
			return true
		}
	}
	total := 0
	for p in list {
		if len(p.line) == 0 {
			continue
		}
		if len(p.line) > max(int) - total {
			return false
		}
		total += len(p.line)
	}
	if total == 0 {
		return true
	}
	if total > c.server.options.max_head_bytes - r.headers_total {
		return false
	}
	for p in list {
		if len(p.line) > 0 && !header_append(r, transmute([]u8)p.line, c.server.allocator) {
			return false
		}
	}
	r.started = true
	return true
}
