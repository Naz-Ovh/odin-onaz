package server

import "base:intrinsics"
import "core:mem"
import "onaz:net/http/parse"

@(private)
low_ascii :: #force_inline proc "contextless" (c: byte) -> byte {
	if c >= 'A' && c <= 'Z' {
		return c + ('a' - 'A')
	}
	return c
}

@(private)
eq_ci :: #force_inline proc "contextless" (a: string, b: string) -> bool {
	if len(a) != len(b) {
		return false
	}
	for i in 0 ..< len(a) {
		if low_ascii(a[i]) != low_ascii(b[i]) {
			return false
		}
	}
	return true
}

@(private)
eq_ci_lit :: proc "contextless" (a: string, lit: string) -> bool {
	return eq_ci(a, lit)
}

// has_ci_token reports whether a comma-separated header value contains
// token, ignoring surrounding SP/HTAB and ASCII case.
@(private)
has_ci_token :: proc "contextless" (value: string, token: string) -> bool {
	start := 0
	for i := 0; i <= len(value); i += 1 {
		if i != len(value) && value[i] != ',' {
			continue
		}
		a := start
		b := i
		for a < b && (value[a] == ' ' || value[a] == '\t') {
			a += 1
		}
		for b > a && (value[b - 1] == ' ' || value[b - 1] == '\t') {
			b -= 1
		}
		if eq_ci(value[a:b], token) {
			return true
		}
		start = i + 1
	}
	return false
}

@(private)
headers_has :: proc "contextless" (headers: []parse.Header, name: string) -> (value: string, ok: bool) {
	return parse.header_get(headers, name)
}

@(private)
Request_Header_Info :: struct {
	content_length:        Maybe(u64),
	content_ok:            bool,
	transfer_present:      bool,
	transfer_chunked:      bool,
	transfer_ok:           bool,
	upgrade_seen:          bool,
	upgrade_present:       bool,
	connection_close:      bool,
	connection_keep_alive: bool,
	expect_continue:       bool,
}

// transfer_tokens_ok accepts only comma-separated "chunked" tokens. Empty
// list items are ignored and a duplicate chunked token is rejected.
@(private)
transfer_tokens_ok :: proc "contextless" (value: string, chunked: ^bool) -> bool {
	start := 0
	for i := 0; i <= len(value); i += 1 {
		if i != len(value) && value[i] != ',' {
			continue
		}
		a, b := start, i
		for a < b && (value[a] == ' ' || value[a] == '\t') {
			a += 1
		}
		for b > a && (value[b - 1] == ' ' || value[b - 1] == '\t') {
			b -= 1
		}
		start = i + 1
		if a == b {
			continue
		}
		if !eq_ci(value[a:b], "chunked") || chunked^ {
			return false
		}
		chunked^ = true
	}
	return true
}

// scan_request_headers classifies framing, connection, Expect and Upgrade
// headers in one pass into info, which the caller owns on its stack: no
// result struct is copied back. Names are grouped by length so other
// headers pay one switch arm instead of a case-insensitive comparison.
@(private)
scan_request_headers_into :: proc "contextless" (
	headers: []parse.Header,
	minor_version: int,
	info: ^Request_Header_Info,
) {
	info^.content_ok = true
	info^.transfer_ok = true
	info^.content_length = nil
	info^.transfer_present = false
	info^.transfer_chunked = false
	info^.upgrade_seen = false
	info^.upgrade_present = false
	info^.connection_close = false
	info^.connection_keep_alive = false
	info^.expect_continue = false
	for h in headers {
		switch len(h.name) {
		case 14:
			if !info^.content_ok || !eq_ci(h.name, "Content-Length") {
				continue
			}
			value, parsed := parse.parse_u64_decimal(h.value)
			if !parsed {
				info^.content_ok = false
				continue
			}
			if existing, has := info^.content_length.(u64); has && existing != value {
				info^.content_ok = false
				continue
			}
			info^.content_length = value
		case 17:
			if !info^.transfer_ok || !eq_ci(h.name, "Transfer-Encoding") {
				continue
			}
			info^.transfer_present = true
			if !transfer_tokens_ok(h.value, &info^.transfer_chunked) {
				info^.transfer_ok = false
			}
		case 10:
			if !eq_ci(h.name, "Connection") {
				continue
			}
			if !info^.connection_close && has_ci_token(h.value, "close") {
				info^.connection_close = true
			} else if minor_version == 0 && !info^.connection_close &&
			          !info^.connection_keep_alive && has_ci_token(h.value, "keep-alive") {
				info^.connection_keep_alive = true
			}
		case 7:
			if info^.upgrade_seen || !eq_ci(h.name, "Upgrade") {
				continue
			}
			info^.upgrade_seen = true
			info^.upgrade_present = len(h.value) > 0
		case 6:
			if minor_version >= 1 && !info^.expect_continue && eq_ci(h.name, "Expect") &&
			   has_ci_token(h.value, "100-continue") {
				info^.expect_continue = true
			}
		}
	}
	if info^.transfer_present && !info^.transfer_chunked {
		info^.transfer_ok = false
	}
}

// scan_request_headers is scan_request_headers_into returning the info by
// value, for callers off the hot path (tests).
@(private)
scan_request_headers :: proc "contextless" (
	headers: []parse.Header,
	minor_version: int,
) -> (info: Request_Header_Info) {
	scan_request_headers_into(headers, minor_version, &info)
	return info
}

// split_target returns origin-form path and query views into target.
@(private)
split_target :: proc "contextless" (target: string) -> (path: string, query: string) {
	t := target
	if len(t) > 0 && t[0] != '/' && t[0] != '*' {
		// absolute-form: skip scheme://authority
		scheme_end := -1
		for i in 0 ..< len(t) - 2 {
			if t[i] == ':' && t[i + 1] == '/' && t[i + 2] == '/' {
				scheme_end = i + 3
				break
			}
		}
		if scheme_end >= 0 {
			path_start := len(t)
			for i in scheme_end ..< len(t) {
				if t[i] == '/' {
					path_start = i
					break
				}
			}
			if path_start == len(t) {
				path = "/"
				return path, ""
			}
			t = t[path_start:]
		}
	}
	q := -1
	for i in 0 ..< len(t) {
		if t[i] == '?' {
			q = i
			break
		}
	}
	if q >= 0 {
		return t[:q], t[q + 1:]
	}
	return t, ""
}

@(private)
reason_for_status :: proc "contextless" (code: int) -> string {
	switch code {
	case 100: return "Continue"
	case 101: return "Switching Protocols"
	case 200: return "OK"
	case 201: return "Created"
	case 202: return "Accepted"
	case 204: return "No Content"
	case 206: return "Partial Content"
	case 301: return "Moved Permanently"
	case 302: return "Found"
	case 303: return "See Other"
	case 304: return "Not Modified"
	case 307: return "Temporary Redirect"
	case 308: return "Permanent Redirect"
	case 400: return "Bad Request"
	case 401: return "Unauthorized"
	case 403: return "Forbidden"
	case 404: return "Not Found"
	case 405: return "Method Not Allowed"
	case 408: return "Request Timeout"
	case 411: return "Length Required"
	case 413: return "Content Too Large"
	case 414: return "URI Too Long"
	case 431: return "Request Header Fields Too Large"
	case 500: return "Internal Server Error"
	case 501: return "Not Implemented"
	case 503: return "Service Unavailable"
	case 505: return "HTTP Version Not Supported"
	}
	return ""
}

// Bounds proof: callers start pos at 0 and only add lengths checked against
// the same out slice, so 0 <= pos^ <= len(out). The length check below
// guarantees pos^+len(data) <= len(out) before the copy.
@(private)
put_bytes :: proc "contextless" (out: []u8, pos: ^int, data: string) -> bool #no_bounds_check {
	if len(data) > len(out) - pos^ {
		return false
	}
	copy(out[pos^:pos^ + len(data)], data)
	pos^ += len(data)
	return true
}

// Bounds proof: a u64 has at most 20 digits, min_digits is checked against
// the 20-byte scratch, and the same monotonic pos^ invariant as put_bytes
// holds; n bytes are written only after n <= len(out)-pos^ is checked.
@(private)
put_uint :: proc "contextless" (out: []u8, pos: ^int, value: u64, min_digits: int) -> bool #no_bounds_check {
	if min_digits > 20 {
		return false
	}
	if value < 10 && min_digits <= 1 {
		if len(out) - pos^ < 1 {
			return false
		}
		out[pos^] = byte('0' + value)
		pos^ += 1
		return true
	}
	if value < 1000 && min_digits <= 3 {
		// Small values (status codes, short lengths) skip the scratch buffer.
		digits := 1
		if value >= 100 {
			digits = 3
		} else if value >= 10 {
			digits = 2
		}
		if min_digits > digits {
			digits = min_digits
		}
		if digits > len(out) - pos^ {
			return false
		}
		v := value
		for i := digits - 1; i >= 0; i -= 1 {
			out[pos^ + i] = byte('0' + v % 10)
			v /= 10
		}
		pos^ += digits
		return true
	}
	buf: [20]u8 = ---
	n := 0
	v := value
	for {
		buf[n] = byte('0' + v % 10)
		n += 1
		v /= 10
		if v == 0 {
			break
		}
	}
	for n < min_digits {
		buf[n] = '0'
		n += 1
	}
	if n > len(out) - pos^ {
		return false
	}
	for i := 0; i < n; i += 1 {
		out[pos^ + i] = buf[n - 1 - i]
	}
	pos^ += n
	return true
}

// count_u64_digits returns the decimal digit count of value (value 0 needs one).
@(private)
count_u64_digits :: #force_inline proc "contextless" (value: u64) -> int {
	n := 1
	v := value
	for v >= 10 {
		v /= 10
		n += 1
	}
	return n
}

// Bounds proof: value is 0..99, the remaining-length check guarantees two
// bytes, and pos^ follows the same 0..len(out) invariant.
@(private)
put_two :: proc "contextless" (out: []u8, pos: ^int, value: int) -> bool #no_bounds_check {
	if value < 0 || value > 99 {
		return false
	}
	if len(out) - pos^ < 2 {
		return false
	}
	out[pos^] = byte('0' + value / 10)
	out[pos^ + 1] = byte('0' + value % 10)
	pos^ += 2
	return true
}

@(private)
format_hex_lower :: proc "contextless" (out: []u8, value: u64) -> int {
	digits := "0123456789abcdef"
	buf: [16]u8 = ---
	n := 0
	v := value
	for {
		buf[n] = digits[v & 15]
		n += 1
		v >>= 4
		if v == 0 {
			break
		}
	}
	if n > len(out) {
		return 0
	}
	for i := 0; i < n; i += 1 {
		out[i] = buf[n - 1 - i]
	}
	return n
}

// token_table marks the RFC 9110 tchar bytes; one lookup per byte, no call.
@(private, rodata)
token_table := [256]u8{
	0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
	0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
	0, 1, 0, 1, 1, 1, 1, 1, 0, 0, 1, 1, 0, 1, 1, 0,
	1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 0, 0, 0, 0, 0, 0,
	0, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1,
	1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 0, 0, 0, 1, 1,
	1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1,
	1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 0, 1, 0, 1, 0,
	0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
	0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
	0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
	0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
	0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
	0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
	0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
	0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
}

@(private)
is_token_char :: #force_inline proc "contextless" (c: byte) -> bool {
	return token_table[c] != 0
}

@(private)
valid_header_name :: proc "contextless" (name: string) -> bool {
	if len(name) == 0 {
		return false
	}
	for c in transmute([]u8)name {
		if token_table[c] == 0 {
			return false
		}
	}
	return true
}

// word_has_zero reports whether any byte of w is zero (SWAR; endian-free).
@(private)
word_has_zero :: #force_inline proc "contextless" (w: u64) -> bool {
	return (w - 0x0101_0101_0101_0101) & ~w & 0x8080_8080_8080_8080 != 0
}

// Bounds: the 8-byte load runs only when i + 8 <= n, and the tail reads
// bytes[i] only while i < n. The input string outlives the call.
@(private)
valid_header_value :: proc "contextless" (value: string) -> bool #no_bounds_check {
	bytes := transmute([]u8)value
	n := len(bytes)
	i := 0
	for i + 8 <= n {
		w := intrinsics.unaligned_load((^u64)(uintptr(raw_data(bytes)) + uintptr(i)))
		if word_has_zero(w) || word_has_zero(w ~ 0x0d0d_0d0d_0d0d_0d0d) ||
		   word_has_zero(w ~ 0x0a0a_0a0a_0a0a_0a0a) {
			return false
		}
		i += 8
	}
	for ; i < n; i += 1 {
		c := bytes[i]
		if c == '\r' || c == '\n' || c == 0 {
			return false
		}
	}
	return true
}

@(private)
dyn_append_bytes :: proc (d: ^[dynamic]u8, data: []u8, allocator: mem.Allocator) -> bool {
	if d^ == nil {
		d^ = make([dynamic]u8, 0, 0, allocator)
	}
	old := len(d^)
	if len(data) > max(int) - old {
		return false
	}
	if rerr := resize(d, old + len(data)); rerr != nil {
		return false
	}
	copy(d^[old:], data)
	return true
}

@(private)
dyn_append_str :: proc (d: ^[dynamic]u8, data: string, allocator: mem.Allocator) -> bool {
	return dyn_append_bytes(d, transmute([]u8)data, allocator)
}

@(private)
move_overlap_right :: proc (buf: []u8, dst, src, n: int) -> bool {
	if dst < 0 || src < 0 || n < 0 || dst > len(buf) - n || src > len(buf) - n {
		return false
	}
	if dst <= src {
		copy(buf[dst:dst + n], buf[src:src + n])
		return true
	}
	if dst >= src + n {
		copy(buf[dst:dst + n], buf[src:src + n])
		return true
	}
	for i := n - 1; i >= 0; i -= 1 {
		buf[dst + i] = buf[src + i]
	}
	return true
}

// build_simple_response formats a small fixed response with Date and
// Content-Length: 0, Connection: close, and an optional Allow header.
@(private)
build_simple_response :: proc (srv: ^Server, out: []u8, code: int, allow := "") -> (string, bool) {
	pos := 0
	ok := put_bytes(out, &pos, "HTTP/1.1 ") &&
		put_uint(out, &pos, u64(code), 0) &&
		put_bytes(out, &pos, " ") &&
		put_bytes(out, &pos, reason_for_status(code)) &&
		put_bytes(out, &pos, "\r\nDate: ")
	date := format_http_date(srv)
	if len(date) == 0 {
		return "", false
	}
	ok = ok && put_bytes(out, &pos, date) &&
		put_bytes(out, &pos, "\r\nContent-Length: 0\r\nConnection: close\r\n")
	if ok && len(allow) > 0 {
		ok = put_bytes(out, &pos, "Allow: ") && put_bytes(out, &pos, allow) && put_bytes(out, &pos, "\r\n")
	}
	ok = ok && put_bytes(out, &pos, "\r\n")
	if !ok {
		return "", false
	}
	return string(out[:pos]), true
}

@(private)
build_status_line :: proc (out: []u8, code: int, reason: string) -> (string, bool) {
	pos := 0
	ok := put_bytes(out, &pos, "HTTP/1.1 ") &&
		put_uint(out, &pos, u64(code), 0) &&
		put_bytes(out, &pos, " ") &&
		put_bytes(out, &pos, reason) &&
		put_bytes(out, &pos, "\r\n")
	if !ok {
		return "", false
	}
	return string(out[:pos]), true
}
