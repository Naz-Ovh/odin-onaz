package http

import "core:strings"

is_forbidden_request_header :: proc "contextless" (name: string) -> bool {
	return eq_ignore_case(name, "Host") || eq_ignore_case(name, "Content-Length") || eq_ignore_case(name, "Range")
}

// method_sends_content_length reports whether an empty request body still
// emits Content-Length: 0: methods whose semantics expect content (RFC 9110
// 8.6; Go's net/http does the same for POST/PUT/PATCH). DELETE does not.
method_sends_content_length :: proc "contextless" (method: Method) -> bool {
	switch method {
	case .POST, .PUT, .PATCH, .QUERY:
		return true
	case .GET, .HEAD, .DELETE, .OPTIONS, .TRACE, .CONNECT:
		return false
	}
	return false
}

header_field_valid :: proc "contextless" (header: Header) -> bool {
	if len(header.name) == 0 {
		return false
	}
	for i in 0 ..< len(header.name) {
		c := header.name[i]
		if c <= ' ' || c == 127 || c == ':' {
			return false
		}
	}
	for i in 0 ..< len(header.value) {
		c := header.value[i]
		if (c < ' ' && c != '\t') || c == 127 {
			return false
		}
	}
	return true
}

// send writes one request (head then body). The connection must be open,
// unbroken, pointed at the request's origin, and drained of any previous
// body. Call read_head next to parse the response.
@(require_results)
send :: proc(conn: ^Conn, req: Request) -> Error {
	if conn == nil || !conn.open || conn.broken {
		return Http_Error.Closed
	}
	if !conn.body_done {
		conn.reusable = false
		return Http_Error.Bad_State
	}
	parsed, perr := parse_url(req.url)
	if perr != nil {
		return perr
	}
	expected_origin, oerr := origin_of(parsed, context.temp_allocator)
	if oerr != nil {
		return oerr
	}
	if expected_origin != conn.origin {
		return Http_Error.Bad_State
	}
	for header in req.headers {
		if is_forbidden_request_header(header.name) || !header_field_valid(header) {
			return Http_Error.Bad_Header
		}
	}
	_, has_range := req.range.(Byte_Range)
	caller_accept_encoding := false
	for header in req.headers {
		if eq_ignore_case(header.name, "Accept-Encoding") {
			caller_accept_encoding = true
		}
	}
	// Decoding is opt-in at this tier and never combined with a Range
	// request: a ranged download must stay byte-exact.
	want_decode := req.decode_content_encoding && !has_range
	b := strings.builder_make(context.temp_allocator)
	defer strings.builder_destroy(&b)
	strings.write_string(&b, method_string(req.method))
	strings.write_byte(&b, ' ')
	strings.write_string(&b, parsed.path)
	if parsed.has_query {
		strings.write_byte(&b, '?')
		strings.write_string(&b, parsed.query)
	}
	strings.write_string(&b, " HTTP/1.1\r\nHost: ")
	strings.write_string(&b, parsed.host_header)
	if parsed.explicit_port {
		strings.write_byte(&b, ':')
		write_u64_to_builder(&b, parsed.port)
	}
	strings.write_string(&b, "\r\n")
	for header in req.headers {
		strings.write_string(&b, header.name)
		strings.write_string(&b, ": ")
		strings.write_string(&b, header.value)
		strings.write_string(&b, "\r\n")
	}
	if want_decode && !caller_accept_encoding {
		strings.write_string(&b, "Accept-Encoding: gzip, deflate\r\n")
	}
	if range, ok := req.range.(Byte_Range); ok {
		strings.write_string(&b, "Range: bytes=")
		write_u64_to_builder(&b, range.start)
		strings.write_byte(&b, '-')
		if end, has_end := range.end.(u64); has_end {
			write_u64_to_builder(&b, end)
		}
		strings.write_string(&b, "\r\n")
	}
	strings.write_string(&b, "Connection: Keep-Alive\r\n")
	if req.body != nil || method_sends_content_length(req.method) {
		strings.write_string(&b, "Content-Length: ")
		write_u64_to_builder(&b, u64(len(req.body)))
		strings.write_string(&b, "\r\n")
	}
	strings.write_string(&b, "\r\n")
	head := strings.to_string(b)
	conn.received_input = false
	if werr := write_all(conn, transmute([]byte)head); werr != nil {
		return werr
	}
	if len(req.body) > 0 {
		if werr := write_all(conn, req.body); werr != nil {
			return werr
		}
	}
	conn.last_method = req.method
	conn.framing = .None
	conn.reusable = false
	conn.want_decode = want_decode
	conn.max_decoded = req.max_decoded_bytes
	conn.decode_kind = .Identity
	conn.decode_done = false
	conn.received_input = false
	return nil
}
