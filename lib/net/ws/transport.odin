package ws

// Transport, URL and buffered-read helpers for the WebSocket client.
// URL parsing is delegated to onaz:net/http; TCP and TLS setup uses its
// dial_with_options path (onaz:net/dial + onaz:crypto/tls12).

import "base:runtime"
import "core:crypto/tls"
import "core:net"
import "core:strings"
import "onaz:net/http"

map_connect_error :: proc(err: http.Error, is_tls: bool) -> Error {
	if err == nil {
		return .None
	}
	#partial switch e in err {
	case runtime.Allocator_Error:
		return .Out_Of_Memory
	case tls.Error:
		return .TLS
	case net.Network_Error:
		return .Transport
	case http.Http_Error:
		#partial switch e {
		case .Bad_Url:
			return .Bad_Url
		case .Timed_Out, .Cancelled, .Closed:
			return .Transport
		case:
			return is_tls ? .TLS : .Transport
		}
	}
	return is_tls ? .TLS : .Transport
}

map_stream_error :: proc(err: http.Error) -> Error {
	if err == nil {
		return .None
	}
	#partial switch e in err {
	case runtime.Allocator_Error:
		return .Out_Of_Memory
	case:
		return .Transport
	}
	return .Transport
}

parse_ws_url :: proc(url: string, allocator: runtime.Allocator) -> (parsed: http.Parsed_Url, normalized: string, is_tls: bool, err: Error) {
	scheme_end := strings.index(url, "://")
	if scheme_end < 0 {
		return {}, "", false, .Bad_Url
	}
	scheme := url[:scheme_end]
	prefix: string
	if http.eq_ignore_case(scheme, "wss") {
		is_tls = true
		prefix = "https"
	} else if http.eq_ignore_case(scheme, "ws") {
		prefix = "http"
	} else {
		return {}, "", false, .Unsupported_Scheme
	}
	norm, cerr := strings.concatenate([]string{prefix, url[scheme_end:]}, allocator)
	if cerr != nil {
		return {}, "", false, .Out_Of_Memory
	}
	p, perr := http.parse_url(norm)
	if perr != nil {
		delete(norm, allocator)
		return {}, "", false, .Bad_Url
	}
	return p, norm, is_tls, .None
}

write_decimal_to_builder :: proc(b: ^strings.Builder, value: u64) {
	digits: [20]u8
	n := 0
	v := value
	if v == 0 {
		digits[0] = '0'
		n = 1
	} else {
		for v > 0 {
			digits[n] = u8('0' + v % 10)
			n += 1
			v /= 10
		}
	}
	for i := n - 1; i >= 0; i -= 1 {
		strings.write_byte(b, digits[i])
	}
}

format_host_header :: proc(parsed: http.Parsed_Url, allocator: runtime.Allocator) -> (host: string, err: Error) {
	b := strings.builder_make(allocator)
	strings.write_string(&b, parsed.host_header)
	if parsed.explicit_port {
		strings.write_byte(&b, ':')
		write_decimal_to_builder(&b, parsed.port)
	}
	return strings.to_string(b), .None
}

format_request_target :: proc(parsed: http.Parsed_Url, allocator: runtime.Allocator) -> (target: string, err: Error) {
	b := strings.builder_make(allocator)
	strings.write_string(&b, parsed.path)
	if parsed.has_query {
		strings.write_byte(&b, '?')
		strings.write_string(&b, parsed.query)
	}
	return strings.to_string(b), .None
}

read_byte_buffered :: proc(c: ^Conn) -> (b: u8, err: Error) {
	if c.rpos >= c.rend {
		if ferr := fill_read_buffer(c); ferr != .None {
			return 0, ferr
		}
	}
	b = c.rbuf[c.rpos]
	c.rpos += 1
	return b, .None
}

fill_read_buffer :: proc(c: ^Conn) -> Error {
	if c.rpos < c.rend {
		return .None
	}
	n, eof, herr := http.read_some(&c.transport, c.rbuf[:])
	if herr != nil {
		return map_stream_error(herr)
	}
	if eof || n <= 0 {
		return .Closed
	}
	c.rpos = 0
	c.rend = n
	return .None
}

read_exact :: proc(c: ^Conn, dst: []u8) -> Error {
	got := 0
	for got < len(dst) {
		if c.rpos < c.rend {
			take := min(len(dst) - got, c.rend - c.rpos)
			copy(dst[got:got + take], c.rbuf[c.rpos:c.rpos + take])
			c.rpos += take
			got += take
			continue
		}
		remaining := len(dst) - got
		if remaining >= READ_BUFFER_SIZE {
			n, eof, herr := http.read_some(&c.transport, dst[got:])
			if herr != nil {
				return map_stream_error(herr)
			}
			if eof || n <= 0 {
				return .Closed
			}
			got += n
			continue
		}
		if ferr := fill_read_buffer(c); ferr != .None {
			return ferr
		}
	}
	return .None
}

transport_write :: proc(c: ^Conn, data: []u8) -> Error {
	herr := http.write_all(&c.transport, data)
	if herr != nil {
		return map_stream_error(herr)
	}
	return .None
}

read_handshake_head :: proc(c: ^Conn, buf: []u8) -> (n: int, err: Error) {
	pattern := "\r\n\r\n"
	matched := 0
	for {
		b, rerr := read_byte_buffered(c)
		if rerr != .None {
			if rerr == .Closed {
				return 0, .Handshake
			}
			return 0, rerr
		}
		if n >= len(buf) {
			return 0, .Handshake
		}
		buf[n] = b
		n += 1
		if b == pattern[matched] {
			matched += 1
			if matched == len(pattern) {
				return n, .None
			}
		} else if b == '\r' {
			matched = 1
		} else {
			matched = 0
		}
	}
}
