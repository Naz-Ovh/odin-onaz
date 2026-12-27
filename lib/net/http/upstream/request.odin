package upstream

import "onaz:net/http/parse"

// Byte classes, built at compile time. TOKEN is the RFC 9110 `tchar`.
@(private, rodata)
TOKEN := [256]bool {
	'0' ..= '9' = true,
	'a' ..= 'z' = true,
	'A' ..= 'Z' = true,
	'!' = true,
	'#' ..= '\'' = true,
	'*' = true,
	'+' = true,
	'-' = true,
	'.' = true,
	'^' = true,
	'_' = true,
	'`' = true,
	'|' = true,
	'~' = true,
}

// VALUE_OK is every byte a header value may hold: HTAB, space, visible ASCII and bytes of 128 and up.
@(private, rodata)
VALUE_OK := [256]bool {
	9 = true,
	32 ..= 126 = true,
	128 ..= 255 = true,
}

// PATH_OK is every byte of a request target: no space, no control byte.
@(private, rodata)
PATH_OK := [256]bool {
	33 ..= 126 = true,
	128 ..= 255 = true,
}

// The longest request head the client writes.
@(private)
MAX_REQUEST_HEAD :: 256 * 1024

@(private)
Hop :: enum u8 {
	Keep,
	Drop, // Never copied.
	Host,
	Connection, // Never copied, and it names more headers to drop.
}

// eq_fold compares a name with a lower-case word. The name must be a token.
@(private)
eq_fold :: #force_inline proc(name, lower: string) -> bool {
	if len(name) != len(lower) {
		return false
	}
	for i in 0 ..< len(name) {
		if name[i] | 0x20 != lower[i] {
			return false
		}
	}
	return true
}

// hop_class tells what the client does with a header of the caller. The name must be a token.
@(private)
hop_class :: proc(name: string) -> Hop {
	switch len(name) {
	case 2:
		if eq_fold(name, "te") {
			return .Drop
		}
	case 4:
		if eq_fold(name, "host") {
			return .Host
		}
	case 7:
		if eq_fold(name, "trailer") || eq_fold(name, "upgrade") {
			return .Drop
		}
	case 10:
		if eq_fold(name, "connection") {
			return .Connection
		}
		if eq_fold(name, "keep-alive") {
			return .Drop
		}
	case 14:
		if eq_fold(name, "content-length") {
			return .Drop
		}
	case 16:
		if eq_fold(name, "proxy-connection") {
			return .Drop
		}
	case 17:
		if eq_fold(name, "transfer-encoding") {
			return .Drop
		}
	}
	return .Keep
}

@(private)
fold_equal :: proc(a, b: string) -> bool {
	if len(a) != len(b) {
		return false
	}
	for i in 0 ..< len(a) {
		x, y := a[i], b[i]
		if x >= 'A' && x <= 'Z' {
			x += 'a' - 'A'
		}
		if y >= 'A' && y <= 'Z' {
			y += 'a' - 'A'
		}
		if x != y {
			return false
		}
	}
	return true
}

// next_token splits the next comma-separated item off list and trims blanks around it.
@(private)
next_token :: proc(list: ^string) -> (token: string) {
	s := list^
	end := len(s)
	for i in 0 ..< len(s) {
		if s[i] == ',' {
			end = i
			break
		}
	}
	token = s[:end]
	list^ = s[end + 1:] if end < len(s) else ""
	for len(token) > 0 && (token[0] == ' ' || token[0] == '\t') {
		token = token[1:]
	}
	for len(token) > 0 && (token[len(token) - 1] == ' ' || token[len(token) - 1] == '\t') {
		token = token[:len(token) - 1]
	}
	return token
}

// connection_names tells whether a Connection header of the caller names this header.
@(private)
connection_names :: proc(headers: []parse.Header, name: string) -> bool {
	for h in headers {
		if hop_class(h.name) != .Connection {
			continue
		}
		rest := h.value
		for len(rest) > 0 {
			if fold_equal(next_token(&rest), name) {
				return true
			}
		}
	}
	return false
}

// is_safe_method: a request that may be sent again without harm (RFC 9110, 9.2.2 and idempotent).
@(private)
is_safe_method :: proc(method: string) -> bool {
	switch method {
	case "GET", "HEAD", "OPTIONS", "PUT", "DELETE":
		return true
	}
	return false
}

// check_request refuses a request that could smuggle a second request or break the head.
// It returns an upper bound for the head size, without the default Host header.
@(private, require_results)
check_request :: proc(x: ^Exchange) -> (size: int, flags: bit_set[Flag; u32], err: Error) {
	if x.on_end == nil || len(x.method) == 0 || len(x.path) == 0 {
		return 0, {}, .Invalid
	}
	for i in 0 ..< len(x.method) {
		if !TOKEN[x.method[i]] {
			return 0, {}, .Invalid
		}
	}
	if x.path[0] != '/' && x.path != "*" {
		return 0, {}, .Invalid
	}
	for i in 0 ..< len(x.path) {
		if !PATH_OK[x.path[i]] {
			return 0, {}, .Invalid
		}
	}
	size = len(x.method) + len(x.path) + 128
	for h in x.headers {
		if len(h.name) == 0 {
			return 0, {}, .Invalid
		}
		for i in 0 ..< len(h.name) {
			if !TOKEN[h.name[i]] {
				return 0, {}, .Invalid
			}
		}
		for i in 0 ..< len(h.value) {
			if !VALUE_OK[h.value[i]] {
				return 0, {}, .Invalid
			}
		}
		switch hop_class(h.name) {
		case .Host:
			// Two Host headers are a way to smuggle: the target and a proxy may pick different ones.
			if .Host_Given in flags {
				return 0, {}, .Invalid
			}
			flags += {.Host_Given}
		case .Connection:
			flags += {.Has_Connection}
		case .Drop, .Keep:
		}
		size += len(h.name) + len(h.value) + 4
		if size > MAX_REQUEST_HEAD {
			return 0, {}, .Too_Large
		}
	}
	return size, flags, .None
}

// Head_Out writes into a buffer that the bound of check_request made big enough.
@(private)
Head_Out :: struct {
	buf: []u8,
	n:   int,
}

@(private)
put :: #force_inline proc(h: ^Head_Out, s: string) {
	h.n += copy(h.buf[h.n:], s)
}

@(private)
put_number :: proc(h: ^Head_Out, v: u64, base: u64) {
	digits: [20]u8 = ---
	i := len(digits)
	v := v
	for {
		i -= 1
		d := u8(v % base)
		digits[i] = '0' + d if d < 10 else 'a' + d - 10
		v /= base
		if v == 0 {
			break
		}
	}
	h.n += copy(h.buf[h.n:], digits[i:])
}

// build_head writes the request head fresh from its parts. Nothing of the caller's framing is kept.
// buf must hold x.head_size plus len(host) plus 16.
@(private)
build_head :: proc(x: ^Exchange, host: string, buf: []u8) -> int {
	h := Head_Out{buf = buf}
	put(&h, x.method)
	put(&h, " ")
	put(&h, x.path)
	put(&h, " HTTP/1.1\r\n")
	if .Host_Given not_in x.flags {
		put(&h, "Host: ")
		put(&h, host)
		put(&h, "\r\n")
	}
	check_names := .Has_Connection in x.flags
	for hd in x.headers {
		switch hop_class(hd.name) {
		case .Drop, .Connection:
			continue
		case .Host:
			// The client needs Host to say which target it means. No Connection token removes it.
		case .Keep:
			if check_names && connection_names(x.headers, hd.name) {
				continue
			}
		}
		put(&h, hd.name)
		put(&h, ": ")
		put(&h, hd.value)
		put(&h, "\r\n")
	}
	switch x.req_mode {
	case .Length:
		put(&h, "Content-Length: ")
		total, _ := x.body_bytes.(u64)
		put_number(&h, total, 10)
		put(&h, "\r\n")
	case .Chunked:
		put(&h, "Transfer-Encoding: chunked\r\n")
	case .None:
		switch x.method {
		case "POST", "PUT", "PATCH":
			put(&h, "Content-Length: 0\r\n")
		}
	}
	put(&h, "\r\n")
	return h.n
}
