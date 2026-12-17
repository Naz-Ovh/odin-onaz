package ws

import "core:strings"
import "core:testing"

@(test)
test_rfc6455_accept_key_vector :: proc(t: ^testing.T) {
	key := "dGhlIHNhbXBsZSBub25jZQ=="
	out: [ACCEPT_KEY_LEN]u8
	n, err := accept_key(key, out[:])
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, n, ACCEPT_KEY_LEN)
	testing.expect_value(t, string(out[:n]), "s3pPLMBiTxaQ9kYGzzhZRbK+xOo=")

	small: [10]u8
	_, serr := accept_key(key, small[:])
	testing.expect_value(t, serr, Error.Buffer_Too_Small)
}

@(test)
test_handshake_request_write :: proc(t: ^testing.T) {
	b := strings.builder_make(context.allocator)
	defer strings.builder_destroy(&b)
	req := Handshake_Request{
		host         = "example.com:8080",
		path         = "/chat?x=1",
		key          = "dGhlIHNhbXBsZSBub25jZQ==",
		subprotocols = []string{"chat", "superchat"},
		headers      = []Header{
			{name = "Origin", value = "https://example.test"},
			{name = "User-Agent", value = "onaz-ws-test"},
		},
	}
	err := handshake_request_write(&b, req)
	testing.expect_value(t, err, Error.None)
	got := strings.to_string(b)
	testing.expect(t, strings.has_prefix(got, "GET /chat?x=1 HTTP/1.1\r\n"), "request line")
	testing.expect(t, strings.contains(got, "\r\nHost: example.com:8080\r\n"), "host header")
	testing.expect(t, strings.contains(got, "\r\nUpgrade: websocket\r\n"), "upgrade header")
	testing.expect(t, strings.contains(got, "\r\nConnection: Upgrade\r\n"), "connection header")
	testing.expect(t, strings.contains(got, "\r\nSec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\n"), "key header")
	testing.expect(t, strings.contains(got, "\r\nSec-WebSocket-Version: 13\r\n"), "version header")
	testing.expect(t, strings.contains(got, "\r\nSec-WebSocket-Protocol: chat, superchat\r\n"), "subprotocol header")
	testing.expect(t, strings.contains(got, "\r\nOrigin: https://example.test\r\n"), "extra header")
	testing.expect(t, strings.has_suffix(got, "\r\n\r\n"), "header terminator")

	bad_reserved := req
	bad_reserved.headers = []Header{{name = "Sec-WebSocket-Key", value = "x"}}
	b2 := strings.builder_make(context.allocator)
	defer strings.builder_destroy(&b2)
	testing.expect_value(t, handshake_request_write(&b2, bad_reserved), Error.Handshake)
	bad_sp := req
	bad_sp.subprotocols = []string{"bad token"}
	testing.expect_value(t, handshake_request_write(&b2, bad_sp), Error.Handshake)
	bad_path := req
	bad_path.path = "no-slash"
	testing.expect_value(t, handshake_request_write(&b2, bad_path), Error.Handshake)
	bad_key := req
	bad_key.key = "not base64!"
	testing.expect_value(t, handshake_request_write(&b2, bad_key), Error.Handshake)
}

@(test)
test_handshake_response_check :: proc(t: ^testing.T) {
	key := "dGhlIHNhbXBsZSBub25jZQ=="
	response := "HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: keep-alive, Upgrade\r\nSec-WebSocket-Accept: s3pPLMBiTxaQ9kYGzzhZRbK+xOo=\r\n\r\n"
	res, err := handshake_response_check(transmute([]u8)response, key)
	testing.expect_value(t, err, Error.None)
	testing.expect(t, !res.has_subprotocol, "no subprotocol selected")

	with_proto := "HTTP/1.1 101 Switching Protocols\r\nUpgrade: WebSocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: s3pPLMBiTxaQ9kYGzzhZRbK+xOo=\r\nSec-WebSocket-Protocol: superchat\r\n\r\n"
	pres, perr := handshake_response_check(transmute([]u8)with_proto, key)
	testing.expect_value(t, perr, Error.None)
	testing.expect(t, pres.has_subprotocol, "subprotocol selected")
	testing.expect_value(t, pres.subprotocol, "superchat")

	wrong_accept := "HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: AAAAAAAAAAAAAAAAAAAAAAAAAAA=\r\n\r\n"
	_, e1 := handshake_response_check(transmute([]u8)wrong_accept, key)
	testing.expect_value(t, e1, Error.Handshake)

	wrong_key := "HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: s3pPLMBiTxaQ9kYGzzhZRbK+xOo=\r\n\r\n"
	_, e2 := handshake_response_check(transmute([]u8)wrong_key, "AAAAAAAAAAAAAAAAAAAAAA==")
	testing.expect_value(t, e2, Error.Handshake)

	bad_status := "HTTP/1.1 200 OK\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: s3pPLMBiTxaQ9kYGzzhZRbK+xOo=\r\n\r\n"
	_, e3 := handshake_response_check(transmute([]u8)bad_status, key)
	testing.expect_value(t, e3, Error.Handshake)

	missing_upgrade := "HTTP/1.1 101 Switching Protocols\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: s3pPLMBiTxaQ9kYGzzhZRbK+xOo=\r\n\r\n"
	_, e4 := handshake_response_check(transmute([]u8)missing_upgrade, key)
	testing.expect_value(t, e4, Error.Handshake)

	bad_connection := "HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: close\r\nSec-WebSocket-Accept: s3pPLMBiTxaQ9kYGzzhZRbK+xOo=\r\n\r\n"
	_, e5 := handshake_response_check(transmute([]u8)bad_connection, key)
	testing.expect_value(t, e5, Error.Handshake)

	with_ext := "HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: s3pPLMBiTxaQ9kYGzzhZRbK+xOo=\r\nSec-WebSocket-Extensions: permessage-deflate\r\n\r\n"
	_, e6 := handshake_response_check(transmute([]u8)with_ext, key)
	testing.expect_value(t, e6, Error.Handshake)

	truncated := "HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\n"
	_, e7 := handshake_response_check(transmute([]u8)truncated, key)
	testing.expect_value(t, e7, Error.Handshake)
}

@(test)
test_parse_ws_url_reuse :: proc(t: ^testing.T) {
	parsed, norm, tls, err := parse_ws_url("ws://example.com/chat?x=1", context.allocator)
	testing.expect_value(t, err, Error.None)
	testing.expect(t, !tls, "ws is not tls")
	testing.expect_value(t, norm, "http://example.com/chat?x=1")
	testing.expect_value(t, parsed.port, u64(80))
	testing.expect_value(t, parsed.host, "example.com")
	testing.expect_value(t, parsed.path, "/chat")
	testing.expect_value(t, parsed.query, "x=1")
	delete(norm, context.allocator)

	parsed6, norm6, tls6, err6 := parse_ws_url("WSS://[::1]:8443/socket", context.allocator)
	testing.expect_value(t, err6, Error.None)
	testing.expect(t, tls6, "wss is tls")
	testing.expect_value(t, norm6, "https://[::1]:8443/socket")
	testing.expect_value(t, parsed6.port, u64(8443))
	testing.expect_value(t, parsed6.host, "::1")
	testing.expect(t, parsed6.explicit_port, "explicit port")
	delete(norm6, context.allocator)

	_, _, _, bad_scheme := parse_ws_url("ftp://example.com/x", context.allocator)
	testing.expect_value(t, bad_scheme, Error.Unsupported_Scheme)
	_, _, _, bad_url := parse_ws_url("ws:///no-host", context.allocator)
	testing.expect_value(t, bad_url, Error.Bad_Url)
	_, _, _, no_scheme := parse_ws_url("example.com/x", context.allocator)
	testing.expect_value(t, no_scheme, Error.Bad_Url)
}
