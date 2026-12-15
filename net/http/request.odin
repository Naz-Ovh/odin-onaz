package http

import "base:runtime"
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

u64_decimal_digits :: proc "contextless" (value: u64) -> int {
	n := 1
	v := value
	for v >= 10 {
		v /= 10
		n += 1
	}
	return n
}

head_length_add :: proc "contextless" (total: ^int, amount: int) -> bool {
	if amount < 0 || total^ > max(int) - amount {
		return false
	}
	total^ += amount
	return true
}

origin_matches :: proc "contextless" (parsed: Parsed_Url, origin: string) -> bool {
	rest := origin
	if len(rest) < len(parsed.scheme) || rest[:len(parsed.scheme)] != parsed.scheme {
		return false
	}
	rest = rest[len(parsed.scheme):]
	if len(rest) < 3 || rest[:3] != "://" {
		return false
	}
	rest = rest[3:]
	if len(rest) < len(parsed.host_header) || rest[:len(parsed.host_header)] != parsed.host_header {
		return false
	}
	rest = rest[len(parsed.host_header):]
	if len(rest) < 2 || rest[0] != ':' {
		return false
	}
	rest = rest[1:]
	if len(rest) > 1 && rest[0] == '0' {
		return false
	}
	value, ok := parse_u64_decimal(rest)
	return ok && value == parsed.port
}

request_head_length :: proc(req: Request, parsed: Parsed_Url, want_decode, caller_accept_encoding: bool) -> (total: int, ok: bool) {
	if !head_length_add(&total, len(method_string(req.method))) {
		return 0, false
	}
	if !head_length_add(&total, 1) {
		return 0, false
	}
	if !head_length_add(&total, len(parsed.path)) {
		return 0, false
	}
	if parsed.has_query {
		if !head_length_add(&total, 1) || !head_length_add(&total, len(parsed.query)) {
			return 0, false
		}
	}
	if !head_length_add(&total, len(" HTTP/1.1\r\nHost: ")) {
		return 0, false
	}
	if !head_length_add(&total, len(parsed.host_header)) {
		return 0, false
	}
	if parsed.explicit_port {
		if !head_length_add(&total, 1) || !head_length_add(&total, u64_decimal_digits(parsed.port)) {
			return 0, false
		}
	}
	if !head_length_add(&total, 2) {
		return 0, false
	}
	for header in req.headers {
		if !head_length_add(&total, len(header.name)) {
			return 0, false
		}
		if !head_length_add(&total, 2) || !head_length_add(&total, len(header.value)) {
			return 0, false
		}
		if !head_length_add(&total, 2) {
			return 0, false
		}
	}
	if want_decode && !caller_accept_encoding {
		if !head_length_add(&total, len("Accept-Encoding: gzip, deflate\r\n")) {
			return 0, false
		}
	}
	if range, has_range := req.range.(Byte_Range); has_range {
		if !head_length_add(&total, len("Range: bytes=")) {
			return 0, false
		}
		if !head_length_add(&total, u64_decimal_digits(range.start)) || !head_length_add(&total, 1) {
			return 0, false
		}
		if end, has_end := range.end.(u64); has_end {
			if !head_length_add(&total, u64_decimal_digits(end)) {
				return 0, false
			}
		}
		if !head_length_add(&total, 2) {
			return 0, false
		}
	}
	if !head_length_add(&total, len("Connection: Keep-Alive\r\n")) {
		return 0, false
	}
	if req.body != nil || method_sends_content_length(req.method) {
		if !head_length_add(&total, len("Content-Length: ")) {
			return 0, false
		}
		if !head_length_add(&total, u64_decimal_digits(u64(len(req.body)))) {
			return 0, false
		}
		if !head_length_add(&total, 2) {
			return 0, false
		}
	}
	if !head_length_add(&total, 2) {
		return 0, false
	}
	return total, true
}

write_request_head :: proc(b: ^strings.Builder, req: Request, parsed: Parsed_Url, want_decode, caller_accept_encoding: bool) {
	strings.write_string(b, method_string(req.method))
	strings.write_byte(b, ' ')
	strings.write_string(b, parsed.path)
	if parsed.has_query {
		strings.write_byte(b, '?')
		strings.write_string(b, parsed.query)
	}
	strings.write_string(b, " HTTP/1.1\r\nHost: ")
	strings.write_string(b, parsed.host_header)
	if parsed.explicit_port {
		strings.write_byte(b, ':')
		write_u64_to_builder(b, parsed.port)
	}
	strings.write_string(b, "\r\n")
	for header in req.headers {
		strings.write_string(b, header.name)
		strings.write_string(b, ": ")
		strings.write_string(b, header.value)
		strings.write_string(b, "\r\n")
	}
	if want_decode && !caller_accept_encoding {
		strings.write_string(b, "Accept-Encoding: gzip, deflate\r\n")
	}
	if range, ok := req.range.(Byte_Range); ok {
		strings.write_string(b, "Range: bytes=")
		write_u64_to_builder(b, range.start)
		strings.write_byte(b, '-')
		if end, has_end := range.end.(u64); has_end {
			write_u64_to_builder(b, end)
		}
		strings.write_string(b, "\r\n")
	}
	strings.write_string(b, "Connection: Keep-Alive\r\n")
	if req.body != nil || method_sends_content_length(req.method) {
		strings.write_string(b, "Content-Length: ")
		write_u64_to_builder(b, u64(len(req.body)))
		strings.write_string(b, "\r\n")
	}
	strings.write_string(b, "\r\n")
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
	if !origin_matches(parsed, conn.origin) {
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
	head_len, len_ok := request_head_length(req, parsed, want_decode, caller_accept_encoding)
	if !len_ok {
		return Http_Error.Head_Too_Large
	}
	head_heap: []u8
	defer if head_heap != nil {
		runtime.delete(head_heap, conn.allocator)
	}
	stack_head: [1024]byte
	head: string
	if head_len <= len(stack_head) {
		b := strings.builder_from_bytes(stack_head[:head_len])
		write_request_head(&b, req, parsed, want_decode, caller_accept_encoding)
		head = strings.to_string(b)
	} else {
		buf, aerr := make([]u8, head_len, conn.allocator)
		if aerr != nil {
			return aerr
		}
		head_heap = buf
		b := strings.builder_from_bytes(buf)
		write_request_head(&b, req, parsed, want_decode, caller_accept_encoding)
		head = strings.to_string(b)
	}
	// The fixed-capacity builder drops bytes past head_len, so a length
	// mismatch would send a truncated head: refuse instead.
	if len(head) != head_len {
		return Http_Error.Bad_State
	}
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
