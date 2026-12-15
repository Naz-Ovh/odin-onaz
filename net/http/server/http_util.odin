package server

import "core:mem"
import "core:time"
import "onaz:net/http/parse"

@(private)
low_ascii :: #force_inline proc "contextless" (c: byte) -> byte {
	if c >= 'A' && c <= 'Z' {
		return c + ('a' - 'A')
	}
	return c
}

@(private)
eq_ci :: proc "contextless" (a: string, b: string) -> bool {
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
headers_token :: proc "contextless" (headers: []parse.Header, name: string, token: string) -> bool {
	for h in headers {
		if eq_ci(h.name, name) && has_ci_token(h.value, token) {
			return true
		}
	}
	return false
}

@(private)
headers_has :: proc "contextless" (headers: []parse.Header, name: string) -> (value: string, ok: bool) {
	return parse.header_get(headers, name)
}

// transfer_encoding inspects every Transfer-Encoding header. Only the
// single token "chunked" is accepted; anything else is unsupported.
@(private)
transfer_encoding :: proc "contextless" (headers: []parse.Header) -> (present: bool, chunked: bool, ok: bool) {
	for h in headers {
		if !eq_ci(h.name, "Transfer-Encoding") {
			continue
		}
		present = true
		start := 0
		for i := 0; i <= len(h.value); i += 1 {
			if i != len(h.value) && h.value[i] != ',' {
				continue
			}
			a := start
			b := i
			for a < b && (h.value[a] == ' ' || h.value[a] == '\t') {
				a += 1
			}
			for b > a && (h.value[b - 1] == ' ' || h.value[b - 1] == '\t') {
				b -= 1
			}
			tok := h.value[a:b]
			if len(tok) == 0 {
				start = i + 1
				continue
			}
			if eq_ci(tok, "chunked") {
				if chunked {
					return true, false, false
				}
				chunked = true
			} else {
				return true, false, false
			}
			start = i + 1
		}
	}
	if present && !chunked {
		return true, false, false
	}
	return present, chunked, true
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
	buf: [20]u8
	if min_digits > len(buf) {
		return false
	}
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

// format_http_date returns the cached IMF-fixdate for srv, reformatting only
// when the wall-clock second changes. Callers use the view immediately.
@(private)
format_http_date :: proc "contextless" (srv: ^Server) -> string {
	sec := wall_unix_seconds()
	if sec < 0 {
		sec = time.time_to_unix(time.now())
	}
	if sec == srv.date_sec && srv.date_len > 0 {
		return string(srv.date_buf[:srv.date_len])
	}
	now := time.unix(sec, 0)
	year, month, day := time.date(now)
	hour, min, second := time.clock(now)
	wd := time.weekday(now)
	weekdays := [7]string{"Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"}
	months := [13]string{"", "Jan", "Feb", "Mar", "Apr", "May", "Jun",
		"Jul", "Aug", "Sep", "Oct", "Nov", "Dec"}
	out := srv.date_buf[:]
	pos := 0
	ok := put_bytes(out, &pos, weekdays[int(wd)]) &&
		put_bytes(out, &pos, ", ") &&
		put_two(out, &pos, day) &&
		put_bytes(out, &pos, " ") &&
		put_bytes(out, &pos, months[int(month)]) &&
		put_bytes(out, &pos, " ") &&
		put_uint(out, &pos, u64(max(year, 0)), 4) &&
		put_bytes(out, &pos, " ") &&
		put_two(out, &pos, hour) &&
		put_bytes(out, &pos, ":") &&
		put_two(out, &pos, min) &&
		put_bytes(out, &pos, ":") &&
		put_two(out, &pos, second) &&
		put_bytes(out, &pos, " GMT")
	if !ok {
		srv.date_len = 0
		return ""
	}
	srv.date_sec = sec
	srv.date_len = pos
	return string(out[:pos])
}

@(private)
format_hex_lower :: proc "contextless" (out: []u8, value: u64) -> int {
	digits := "0123456789abcdef"
	buf: [16]u8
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

@(private)
is_token_char :: proc "contextless" (c: byte) -> bool {
	switch c {
	case '!', '#', '$', '%', '&', '\'', '*', '+', '-', '.', '^', '_', '`', '|', '~':
		return true
	}
	return (c >= '0' && c <= '9') || (c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z')
}

@(private)
valid_header_name :: proc "contextless" (name: string) -> bool {
	if len(name) == 0 {
		return false
	}
	for c in transmute([]u8)name {
		if !is_token_char(c) {
			return false
		}
	}
	return true
}

@(private)
valid_header_value :: proc "contextless" (value: string) -> bool {
	for c in transmute([]u8)value {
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
