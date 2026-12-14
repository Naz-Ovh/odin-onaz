package ws

// RFC 6455 §4 opening handshake: request writing, Sec-WebSocket-Accept
// derivation (SHA-1 + base64) and strict 101 response validation. Header
// parsing is zero-allocation and slices the response buffer.

import "core:crypto/legacy/sha1"
import "core:encoding/base64"
import "core:strings"
import "onaz:net/http"

ACCEPT_GUID :: "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"
ACCEPT_KEY_LEN :: 28

// Handshake_Request is the data needed to write one client opening
// handshake request.
Handshake_Request :: struct {
	host:         string,   // Host header value, e.g. "example.com:8080"
	path:         string,   // request target (path plus optional ?query)
	key:          string,   // base64 Sec-WebSocket-Key value
	subprotocols: []string, // optional, written comma-separated
	headers:      []Header, // extra headers, written verbatim
}

// Handshake_Response is the parsed subset of a 101 response that the
// client needs. subprotocol slices the response buffer passed to
// handshake_response_check and is only valid while that buffer lives.
Handshake_Response :: struct {
	has_subprotocol: bool,
	subprotocol:     string,
}

is_token_char :: proc "contextless" (c: u8) -> bool {
	if (c >= '0' && c <= '9') || (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') {
		return true
	}
	switch c {
	case 0x21, 0x23, 0x24, 0x25, 0x26, 0x27, 0x2a, 0x2b, 0x2d, 0x2e,
	     0x5e, 0x5f, 0x60, 0x7c, 0x7e:
		return true
	}
	return false
}

is_token_bytes :: proc "contextless" (s: []u8) -> bool {
	if len(s) == 0 {
		return false
	}
	for c in s {
		if !is_token_char(c) {
			return false
		}
	}
	return true
}

is_token_string :: proc "contextless" (s: string) -> bool {
	if len(s) == 0 {
		return false
	}
	for i in 0 ..< len(s) {
		if !is_token_char(s[i]) {
			return false
		}
	}
	return true
}

base64_key_valid :: proc "contextless" (s: string) -> bool {
	if len(s) == 0 {
		return false
	}
	for i in 0 ..< len(s) {
		c := s[i]
		ok := (c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z') ||
			(c >= '0' && c <= '9') || c == '+' || c == '/' || c == '='
		if !ok {
			return false
		}
	}
	return true
}

header_value_bytes_valid :: proc "contextless" (s: []u8) -> bool {
	for c in s {
		if (c < 0x20 && c != 0x09) || c == 0x7f {
			return false
		}
	}
	return true
}

host_valid :: proc "contextless" (host: string) -> bool {
	if len(host) == 0 {
		return false
	}
	for i in 0 ..< len(host) {
		c := host[i]
		if c <= 0x20 || c == 0x7f {
			return false
		}
	}
	return true
}

path_valid :: proc "contextless" (path: string) -> bool {
	if len(path) == 0 || path[0] != '/' {
		return false
	}
	for i in 0 ..< len(path) {
		c := path[i]
		if c <= 0x20 || c == 0x7f {
			return false
		}
	}
	return true
}

reserved_handshake_header :: proc "contextless" (name: string) -> bool {
	return http.eq_ignore_case(name, "Host") ||
		http.eq_ignore_case(name, "Upgrade") ||
		http.eq_ignore_case(name, "Connection") ||
		http.eq_ignore_case(name, "Sec-WebSocket-Key") ||
		http.eq_ignore_case(name, "Sec-WebSocket-Version") ||
		http.eq_ignore_case(name, "Sec-WebSocket-Protocol") ||
		http.eq_ignore_case(name, "Sec-WebSocket-Extensions")
}

// accept_key writes the RFC 6455 Sec-WebSocket-Accept value for key_b64
// into out (base64 of SHA-1(key + GUID)) and returns its length (28).
// out must have at least 28 bytes.
@(require_results)
accept_key :: proc(key_b64: string, out: []u8) -> (n: int, err: Error) {
	if len(out) < ACCEPT_KEY_LEN {
		return 0, .Buffer_Too_Small
	}
	ctx: sha1.Context
	sha1.init(&ctx)
	key_bytes := transmute([]u8)key_b64
	sha1.update(&ctx, key_bytes)
	guid := ACCEPT_GUID
	guid_bytes := transmute([]u8)guid
	sha1.update(&ctx, guid_bytes)
	digest: [sha1.DIGEST_SIZE]u8
	sha1.final(&ctx, digest[:])
	encoded, berr := base64.encode_into_buf(out[:ACCEPT_KEY_LEN], digest[:])
	if berr != nil {
		return 0, .Out_Of_Memory
	}
	return len(encoded), .None
}

// handshake_request_write appends one complete HTTP/1.1 WebSocket
// upgrade request to b. It validates the host, request target, subprotocol
// tokens and extra headers first, rejecting handshake-critical header
// overrides so the caller cannot emit a malformed upgrade.
@(require_results)
handshake_request_write :: proc(b: ^strings.Builder, req: Handshake_Request) -> Error {
	if b == nil {
		return .Handshake
	}
	if !host_valid(req.host) || !path_valid(req.path) || !base64_key_valid(req.key) {
		return .Handshake
	}
	for sp in req.subprotocols {
		if !is_token_string(sp) {
			return .Handshake
		}
	}
	for header in req.headers {
		if reserved_handshake_header(header.name) || !http.header_field_valid(header) {
			return .Handshake
		}
	}
	strings.write_string(b, "GET ")
	strings.write_string(b, req.path)
	strings.write_string(b, " HTTP/1.1\r\nHost: ")
	strings.write_string(b, req.host)
	strings.write_string(b, "\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Key: ")
	strings.write_string(b, req.key)
	strings.write_string(b, "\r\nSec-WebSocket-Version: 13\r\n")
	if len(req.subprotocols) > 0 {
		strings.write_string(b, "Sec-WebSocket-Protocol: ")
		for sp, i in req.subprotocols {
			if i > 0 {
				strings.write_string(b, ", ")
			}
			strings.write_string(b, sp)
		}
		strings.write_string(b, "\r\n")
	}
	for header in req.headers {
		strings.write_string(b, header.name)
		strings.write_string(b, ": ")
		strings.write_string(b, header.value)
		strings.write_string(b, "\r\n")
	}
	strings.write_string(b, "\r\n")
	return .None
}

trim_ows_bytes :: proc "contextless" (s: []u8) -> []u8 {
	start := 0
	end := len(s)
	for start < end && (s[start] == ' ' || s[start] == '\t') {
		start += 1
	}
	for end > start && (s[end - 1] == ' ' || s[end - 1] == '\t') {
		end -= 1
	}
	return s[start:end]
}

bytes_eq_ignore_case :: proc "contextless" (a: []u8, b: string) -> bool {
	if len(a) != len(b) {
		return false
	}
	for i in 0 ..< len(a) {
		ca := a[i]
		cb := b[i]
		if ca >= 'A' && ca <= 'Z' {
			ca += 'a' - 'A'
		}
		if cb >= 'A' && cb <= 'Z' {
			cb += 'a' - 'A'
		}
		if ca != cb {
			return false
		}
	}
	return true
}

bytes_equal :: proc "contextless" (a, b: []u8) -> bool {
	if len(a) != len(b) {
		return false
	}
	diff: u8
	for i in 0 ..< len(a) {
		diff |= a[i] ~ b[i]
	}
	return diff == 0
}

header_value_has_token :: proc "contextless" (value: []u8, token: string) -> bool {
	start := 0
	for start <= len(value) {
		end := len(value)
		for i in start ..< len(value) {
			if value[i] == ',' {
				end = i
				break
			}
		}
		part := trim_ows_bytes(value[start:end])
		if bytes_eq_ignore_case(part, token) {
			return true
		}
		if end == len(value) {
			break
		}
		start = end + 1
	}
	return false
}

next_header_line :: proc(data: []u8, pos: ^int) -> (line: []u8, ok: bool) {
	if pos^ < 0 || pos^ >= len(data) {
		return nil, false
	}
	start := pos^
	i := start
	for i + 1 < len(data) {
		if data[i] == '\r' && data[i + 1] == '\n' {
			pos^ = i + 2
			return data[start:i], true
		}
		i += 1
	}
	return nil, false
}

header_name_valid :: proc "contextless" (name: []u8) -> bool {
	if len(name) == 0 {
		return false
	}
	for c in name {
		if !is_token_char(c) {
			return false
		}
	}
	return true
}

Parsed_Response_Headers :: struct {
	seen_upgrade:    bool,
	seen_connection: bool,
	seen_accept:     bool,
	seen_protocol:   bool,
	seen_extensions: bool,
	upgrade_value:   []u8,
	connection_value: []u8,
	accept_value:    []u8,
	protocol_value:  []u8,
}

parse_response_headers :: proc(response: []u8, pos: ^int) -> (parsed: Parsed_Response_Headers, err: Error) {
	for {
		line, ok := next_header_line(response, pos)
		if !ok {
			return {}, .Handshake
		}
		if len(line) == 0 {
			break
		}
		colon := -1
		for i in 0 ..< len(line) {
			if line[i] == ':' {
				colon = i
				break
			}
		}
		if colon <= 0 {
			return {}, .Handshake
		}
		name := line[:colon]
		value := trim_ows_bytes(line[colon + 1:])
		if !header_name_valid(name) || !header_value_bytes_valid(value) {
			return {}, .Handshake
		}
		switch {
		case bytes_eq_ignore_case(name, "Upgrade"):
			if parsed.seen_upgrade {
				return {}, .Handshake
			}
			parsed.seen_upgrade = true
			parsed.upgrade_value = value
		case bytes_eq_ignore_case(name, "Connection"):
			if parsed.seen_connection {
				return {}, .Handshake
			}
			parsed.seen_connection = true
			parsed.connection_value = value
		case bytes_eq_ignore_case(name, "Sec-WebSocket-Accept"):
			if parsed.seen_accept {
				return {}, .Handshake
			}
			parsed.seen_accept = true
			parsed.accept_value = value
		case bytes_eq_ignore_case(name, "Sec-WebSocket-Protocol"):
			if parsed.seen_protocol {
				return {}, .Handshake
			}
			parsed.seen_protocol = true
			parsed.protocol_value = value
		case bytes_eq_ignore_case(name, "Sec-WebSocket-Extensions"):
			parsed.seen_extensions = true
		}
	}
	return parsed, .None
}

// handshake_response_check validates an HTTP/1.1 101 response head against
// the client key. It requires status 101, Upgrade: websocket,
// Connection: upgrade, the exact Sec-WebSocket-Accept value, rejects
// unexpected Sec-WebSocket-Extensions, and returns any selected
// subprotocol (the connection layer checks it against what was offered).
@(require_results)
handshake_response_check :: proc(response: []u8, key: string) -> (res: Handshake_Response, err: Error) {
	pos := 0
	status_line, status_ok := next_header_line(response, &pos)
	if !status_ok || len(status_line) < 12 {
		return {}, .Handshake
	}
	if status_line[0] != 'H' || status_line[1] != 'T' || status_line[2] != 'T' ||
	   status_line[3] != 'P' || status_line[4] != '/' || status_line[5] != '1' ||
	   status_line[6] != '.' || status_line[7] != '1' || status_line[8] != ' ' ||
	   status_line[9] != '1' || status_line[10] != '0' || status_line[11] != '1' {
		return {}, .Handshake
	}
	if len(status_line) > 12 && status_line[12] != ' ' {
		return {}, .Handshake
	}
	headers, herr := parse_response_headers(response, &pos)
	if herr != .None {
		return {}, herr
	}
	if !headers.seen_upgrade || !headers.seen_connection || !headers.seen_accept || headers.seen_extensions {
		return {}, .Handshake
	}
	if !header_value_has_token(headers.upgrade_value, "websocket") ||
	   !header_value_has_token(headers.connection_value, "upgrade") {
		return {}, .Handshake
	}
	expected: [ACCEPT_KEY_LEN]u8
	n, aerr := accept_key(key, expected[:])
	if aerr != .None || n != ACCEPT_KEY_LEN {
		return {}, .Handshake
	}
	if !bytes_equal(headers.accept_value, expected[:]) {
		return {}, .Handshake
	}
	if headers.seen_protocol {
		if !is_token_bytes(headers.protocol_value) {
			return {}, .Handshake
		}
		res.has_subprotocol = true
		res.subprotocol = transmute(string)headers.protocol_value
	}
	return res, .None
}
