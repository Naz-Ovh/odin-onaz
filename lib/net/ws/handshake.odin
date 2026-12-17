package ws

// RFC 6455 section 4 opening handshake, delegating to the shared
// onaz:net/ws/codec helpers. Response heads are parsed with the
// zero-copy onaz:net/http/parse parser; returned string views slice
// the caller's response buffer. The historical behaviour rejects any
// Sec-WebSocket-Extensions header in handshake_response_check; the
// connection layer parses extensions itself when permessage-deflate
// was offered.

import "base:runtime"
import "core:strings"
import parse "onaz:net/http/parse"
import wc "onaz:net/ws/codec"

ACCEPT_GUID :: wc.ACCEPT_GUID
ACCEPT_KEY_LEN :: wc.ACCEPT_KEY_LEN

// Handshake_Request is the data needed to write one client opening
// handshake request. extensions is the raw Sec-WebSocket-Extensions
// header value (may be empty).
Handshake_Request :: struct {
	host:         string,
	path:         string,
	key:          string,
	subprotocols: []string,
	headers:      []Header,
	extensions:   []u8,
}

// Handshake_Response is the parsed subset of a 101 response that the
// client needs. subprotocol slices the response buffer passed to
// handshake_response_check and is only valid while that buffer lives.
Handshake_Response :: struct {
	has_subprotocol: bool,
	subprotocol:     string,
}

// accept_key writes the RFC 6455 Sec-WebSocket-Accept value for key_b64
// into out (base64 of SHA-1(key + GUID)) and returns its length (28).
// out must have at least 28 bytes.
@(require_results)
accept_key :: proc(key_b64: string, out: []u8) -> (n: int, err: Error) {
	nw, cerr := wc.accept_key(key_b64, out)
	if cerr != .None {
		return 0, map_codec_error(cerr)
	}
	return nw, .None
}

to_codec_headers :: proc(headers: []Header, allocator: runtime.Allocator) -> ([]wc.Header, bool) {
	if len(headers) == 0 {
		return nil, true
	}
	out, aerr := make([]wc.Header, len(headers), allocator)
	if aerr != nil {
		return nil, false
	}
	for h, i in headers {
		out[i] = wc.Header{name = transmute([]u8)h.name, value = transmute([]u8)h.value}
	}
	return out, true
}

// handshake_request_write appends one complete HTTP/1.1 WebSocket
// upgrade request to b. It validates the host, request target,
// subprotocol tokens and extra headers first, rejecting
// handshake-critical header overrides so the caller cannot emit a
// malformed upgrade, and requires the key to decode to 16 bytes.
@(require_results)
handshake_request_write :: proc(b: ^strings.Builder, req: Handshake_Request) -> Error {
	converted, ok := to_codec_headers(req.headers, context.allocator)
	if !ok {
		return .Out_Of_Memory
	}
	defer if converted != nil {
		delete(converted, context.allocator)
	}
	creq := wc.Client_Request{
		host         = req.host,
		path         = req.path,
		key          = req.key,
		subprotocols = req.subprotocols,
		extensions   = req.extensions,
		headers      = converted,
	}
	cerr := wc.client_request_write(b, creq)
	if cerr != .None {
		if cerr == .Out_Of_Memory {
			return .Out_Of_Memory
		}
		return .Handshake
	}
	return .None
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

// parse_response_head parses one HTTP response head with
// onaz:net/http/parse, requires status 101, and validates it with
// the codec against key. Extensions are reported, not rejected.
parse_response_head :: proc(response: []u8, key: string) -> (res: wc.Client_Response, err: Error) {
	hdrs: [32]parse.Header
	line: parse.Response_Line
	_, status := parse.parse_response(response, &line, hdrs[:])
	if status != .Complete || line.status != 101 {
		return {}, .Handshake
	}
	converted: [32]wc.Header
	count := line.header_count
	if count < 0 || count > len(converted) {
		return {}, .Handshake
	}
	for i in 0 ..< count {
		converted[i] = wc.Header{
			name = transmute([]u8)hdrs[i].name,
			value = transmute([]u8)hdrs[i].value,
		}
	}
	cres, cerr := wc.client_response_validate(converted[:count], key)
	if cerr != .None {
		return {}, .Handshake
	}
	return cres, .None
}

// handshake_response_check validates an HTTP/1.1 101 response head
// against the client key. It requires status 101, Upgrade: websocket,
// Connection: upgrade, the exact Sec-WebSocket-Accept value, rejects
// unexpected Sec-WebSocket-Extensions, and returns any selected
// subprotocol (the connection layer checks it against what was offered).
@(require_results)
handshake_response_check :: proc(response: []u8, key: string) -> (res: Handshake_Response, err: Error) {
	cres, perr := parse_response_head(response, key)
	if perr != .None {
		return {}, perr
	}
	if cres.has_extensions {
		return {}, .Handshake
	}
	if cres.has_subprotocol {
		res.has_subprotocol = true
		res.subprotocol = transmute(string)cres.subprotocol
	}
	return res, .None
}