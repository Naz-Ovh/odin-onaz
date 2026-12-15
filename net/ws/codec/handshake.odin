package ws_codec

// RFC 6455 §4 opening handshake helpers with no I/O, working on parsed
// []Header slices (borrowed name/value byte slices). The caller owns
// reading and writing the transport and parsing the request/status
// line; status_line_is_101 covers the status-line check. Adapted from
// onaz:net/ws/handshake.odin, extended with the server side.

import "core:crypto/legacy/sha1"
import "core:encoding/base64"
import "core:strings"

ACCEPT_GUID :: "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"
ACCEPT_KEY_LEN :: 28

// Client_Request is the data needed to write one client opening
// handshake request. extensions is the raw Sec-WebSocket-Extensions
// header value (may be empty); headers are extra headers.
Client_Request :: struct {
	host:         string,
	path:         string,
	key:          string, // base64 Sec-WebSocket-Key value (16-byte nonce)
	subprotocols: []string,
	extensions:   []u8,
	headers:      []Header,
}

// Client_Response is the parsed subset of a 101 response the client
// needs. Slices borrow the caller's header buffer.
Client_Response :: struct {
	subprotocol:     []u8,
	has_subprotocol: bool,
	extensions:      []u8,
	has_extensions:  bool,
}

// Server_Request is the parsed subset of an upgrade request the server
// needs, borrowed from the caller's header buffer.
Server_Request :: struct {
	key:            []u8,
	protocols:      []u8,
	has_protocols:  bool,
	extensions:     []u8,
	has_extensions: bool,
}

is_token_char :: proc "contextless" (cc: u8) -> bool {
	if (cc >= '0' && cc <= '9') || (cc >= 'a' && cc <= 'z') || (cc >= 'A' && cc <= 'Z') {
		return true
	}
	switch cc {
	case 0x21, 0x23, 0x24, 0x25, 0x26, 0x27, 0x2a, 0x2b, 0x2d, 0x2e, 0x5e, 0x5f, 0x60, 0x7c, 0x7e:
		return true
	}
	return false
}

is_token_bytes :: proc "contextless" (s: []u8) -> bool {
	if len(s) == 0 {
		return false
	}
	for cc in s {
		if !is_token_char(cc) {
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

trim_ows :: proc "contextless" (s: []u8) -> []u8 {
	start := 0
	end := len(s)
	for start < end && (s[start] == ' ' || s[start] == '	') {
		start += 1
	}
	for end > start && (s[end - 1] == ' ' || s[end - 1] == '	') {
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
		part := trim_ows(value[start:end])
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

header_field_valid :: proc "contextless" (h: Header) -> bool {
	if !is_token_bytes(h.name) {
		return false
	}
	for cc in h.value {
		if (cc < 0x20 && cc != 0x09) || cc == 0x7f {
			return false
		}
	}
	return true
}

// header_find returns the first value for name (case-insensitive) and
// how many headers carry that name.
header_find :: proc "contextless" (headers: []Header, name: string) -> (value: []u8, count: int, found: bool) {
	for h in headers {
		if bytes_eq_ignore_case(h.name, name) {
			count += 1
			if !found {
				value = h.value
				found = true
			}
		}
	}
	return value, count, found
}

key_is_16_byte_base64 :: proc(key: []u8) -> bool {
	if len(key) == 0 {
		return false
	}
	dst: [24]u8
	decoded, derr := base64.decode_into_buf(dst[:], transmute(string)key)
	if derr != nil {
		return false
	}
	return len(decoded) == 16
}

host_valid_str :: proc "contextless" (host: string) -> bool {
	if len(host) == 0 {
		return false
	}
	for i in 0 ..< len(host) {
		cc := host[i]
		if cc <= 0x20 || cc == 0x7f {
			return false
		}
	}
	return true
}

path_valid_str :: proc "contextless" (path: string) -> bool {
	if len(path) == 0 || path[0] != '/' {
		return false
	}
	for i in 0 ..< len(path) {
		cc := path[i]
		if cc <= 0x20 || cc == 0x7f {
			return false
		}
	}
	return true
}

no_controls :: proc "contextless" (s: []u8) -> bool {
	for cc in s {
		if (cc < 0x20 && cc != 0x09) || cc == 0x7f {
			return false
		}
	}
	return true
}

reserved_handshake_header :: proc "contextless" (name: []u8) -> bool {
	return bytes_eq_ignore_case(name, "Host") ||
		bytes_eq_ignore_case(name, "Upgrade") ||
		bytes_eq_ignore_case(name, "Connection") ||
		bytes_eq_ignore_case(name, "Sec-WebSocket-Key") ||
		bytes_eq_ignore_case(name, "Sec-WebSocket-Version") ||
		bytes_eq_ignore_case(name, "Sec-WebSocket-Protocol") ||
		bytes_eq_ignore_case(name, "Sec-WebSocket-Extensions") ||
		bytes_eq_ignore_case(name, "Sec-WebSocket-Accept")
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
	sha1.update(&ctx, transmute([]u8)key_b64)
	guid := ACCEPT_GUID
	sha1.update(&ctx, transmute([]u8)guid)
	digest: [sha1.DIGEST_SIZE]u8
	sha1.final(&ctx, digest[:])
	encoded, berr := base64.encode_into_buf(out[:ACCEPT_KEY_LEN], digest[:])
	if berr != nil {
		return 0, .Out_Of_Memory
	}
	return len(encoded), .None
}

// status_line_is_101 reports whether an HTTP response status line is
// exactly "HTTP/1.1 101" followed by end-of-line or a space.
status_line_is_101 :: proc "contextless" (line: []u8) -> bool {
	prefix := transmute([]u8)string("HTTP/1.1 101")
	if len(line) < len(prefix) {
		return false
	}
	for i in 0 ..< len(prefix) {
		if line[i] != prefix[i] {
			return false
		}
	}
	return len(line) == len(prefix) || line[len(prefix)] == ' '
}

// client_request_write appends one complete HTTP/1.1 WebSocket upgrade
// request to b. It validates host, target, key, subprotocol tokens and
// extra headers first, rejecting overrides of handshake-critical
// headers so the caller cannot emit a malformed upgrade.
@(require_results)
client_request_write :: proc(b: ^strings.Builder, req: Client_Request) -> Error {
	if b == nil {
		return .Handshake
	}
	if !host_valid_str(req.host) || !path_valid_str(req.path) {
		return .Handshake
	}
	if !key_is_16_byte_base64(transmute([]u8)req.key) {
		return .Handshake
	}
	for sp in req.subprotocols {
		if !is_token_string(sp) {
			return .Handshake
		}
	}
	if len(req.extensions) > 0 && !no_controls(req.extensions) {
		return .Handshake
	}
	for h in req.headers {
		if reserved_handshake_header(h.name) || !header_field_valid(h) {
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
	if len(req.extensions) > 0 {
		strings.write_string(b, "Sec-WebSocket-Extensions: ")
		strings.write_string(b, transmute(string)req.extensions)
		strings.write_string(b, "\r\n")
	}
	for h in req.headers {
		strings.write_string(b, transmute(string)h.name)
		strings.write_string(b, ": ")
		strings.write_string(b, transmute(string)h.value)
		strings.write_string(b, "\r\n")
	}
	strings.write_string(b, "\r\n")
	return .None
}

// server_response_write appends the HTTP/1.1 101 response head to b.
// accept must be a 28-byte Sec-WebSocket-Accept value (see accept_key);
// subprotocol is empty or one token; extensions is the raw
// Sec-WebSocket-Extensions value (may be empty).
@(require_results)
server_response_write :: proc(b: ^strings.Builder, accept: string, subprotocol: string, extensions: []u8) -> Error {
	if b == nil || len(accept) != ACCEPT_KEY_LEN {
		return .Handshake
	}
	for i in 0 ..< len(accept) {
		cc := accept[i]
		ok := (cc >= 'A' && cc <= 'Z') || (cc >= 'a' && cc <= 'z') || (cc >= '0' && cc <= '9') || cc == '+' || cc == '/' || cc == '='
		if !ok {
			return .Handshake
		}
	}
	if len(subprotocol) > 0 && !is_token_string(subprotocol) {
		return .Handshake
	}
	if len(extensions) > 0 && !no_controls(extensions) {
		return .Handshake
	}
	strings.write_string(b, "HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: ")
	strings.write_string(b, accept)
	strings.write_string(b, "\r\n")
	if len(subprotocol) > 0 {
		strings.write_string(b, "Sec-WebSocket-Protocol: ")
		strings.write_string(b, subprotocol)
		strings.write_string(b, "\r\n")
	}
	if len(extensions) > 0 {
		strings.write_string(b, "Sec-WebSocket-Extensions: ")
		strings.write_string(b, transmute(string)extensions)
		strings.write_string(b, "\r\n")
	}
	strings.write_string(b, "\r\n")
	return .None
}

// client_response_validate checks parsed 101 response headers against
// the client key: Upgrade websocket, Connection upgrade, exact
// Sec-WebSocket-Accept, no duplicate singleton headers. Extensions are
// returned raw for deflate_params_parse (the caller checks them against
// its offer with deflate_response_check). The caller must already have
// verified the status line with status_line_is_101.
@(require_results)
client_response_validate :: proc(headers: []Header, key: string) -> (res: Client_Response, err: Error) {
	upg, upg_n, upg_ok := header_find(headers, "Upgrade")
	con, con_n, con_ok := header_find(headers, "Connection")
	acc, acc_n, acc_ok := header_find(headers, "Sec-WebSocket-Accept")
	pro, pro_n, _ := header_find(headers, "Sec-WebSocket-Protocol")
	ext, _, ext_ok := header_find(headers, "Sec-WebSocket-Extensions")
	if !upg_ok || !con_ok || !acc_ok || upg_n != 1 || con_n != 1 || acc_n != 1 || pro_n > 1 {
		return {}, .Handshake
	}
	if !header_value_has_token(trim_ows(upg), "websocket") || !header_value_has_token(trim_ows(con), "upgrade") {
		return {}, .Handshake
	}
	expected: [ACCEPT_KEY_LEN]u8
	n, aerr := accept_key(key, expected[:])
	if aerr != .None || n != ACCEPT_KEY_LEN {
		return {}, .Handshake
	}
	if !bytes_equal(trim_ows(acc), expected[:]) {
		return {}, .Handshake
	}
	if pro_n == 1 {
		pv := trim_ows(pro)
		if !is_token_bytes(pv) {
			return {}, .Handshake
		}
		res.has_subprotocol = true
		res.subprotocol = pv
	}
	if ext_ok {
		res.has_extensions = true
		res.extensions = trim_ows(ext)
	}
	return res, .None
}

// server_request_validate checks parsed upgrade request headers: Host
// present, Upgrade websocket, Connection upgrade, a Sec-WebSocket-Key
// decoding to 16 bytes, and Sec-WebSocket-Version containing 13.
// Singleton duplicates are errors; protocol/extension values are the
// first occurrence. The caller must already have checked the request
// line (method and target).
@(require_results)
server_request_validate :: proc(headers: []Header) -> (req: Server_Request, err: Error) {
	host, host_n, host_ok := header_find(headers, "Host")
	upg, upg_n, upg_ok := header_find(headers, "Upgrade")
	con, con_n, con_ok := header_find(headers, "Connection")
	key, key_n, key_ok := header_find(headers, "Sec-WebSocket-Key")
	ver, ver_n, ver_ok := header_find(headers, "Sec-WebSocket-Version")
	pro, _, pro_ok := header_find(headers, "Sec-WebSocket-Protocol")
	ext, _, ext_ok := header_find(headers, "Sec-WebSocket-Extensions")
	if !host_ok || !upg_ok || !con_ok || !key_ok || !ver_ok {
		return {}, .Handshake
	}
	if host_n != 1 || upg_n != 1 || con_n != 1 || key_n != 1 || ver_n != 1 {
		return {}, .Handshake
	}
	if len(trim_ows(host)) == 0 {
		return {}, .Handshake
	}
	if !header_value_has_token(trim_ows(upg), "websocket") || !header_value_has_token(trim_ows(con), "upgrade") {
		return {}, .Handshake
	}
	if !header_value_has_token(trim_ows(ver), "13") {
		return {}, .Handshake
	}
	kv := trim_ows(key)
	if !key_is_16_byte_base64(kv) {
		return {}, .Handshake
	}
	req.key = kv
	if pro_ok {
		req.has_protocols = true
		req.protocols = trim_ows(pro)
	}
	if ext_ok {
		req.has_extensions = true
		req.extensions = trim_ows(ext)
	}
	return req, .None
}
