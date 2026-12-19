package ws_codec

import "core:mem"
import "core:testing"
import "core:strings"

deflate_client :: proc(c: ^Codec, params: Permessage_Deflate, max_msg: int = 0) -> bool {
	opts := Options{max_message = max_msg, permessage_deflate = true, deflate = params}
	return codec_init(c, .Client, opts) == .None
}

@(test)
test_rfc7692_examples :: proc(t: ^testing.T) {
	// §7.2.3.1 single compressed block: payload f2 48 cd c9 c9 07 00.
	// §7.2.3.2 second message with context takeover: f2 00 11 00 00.
	c: Codec
	defer codec_destroy(&c)
	testing.expect(t, deflate_client(&c, {}))
	stream := []u8{
		0xc1, 0x07, 0xf2, 0x48, 0xcd, 0xc9, 0xc9, 0x07, 0x00,
		0xc1, 0x05, 0xf2, 0x00, 0x11, 0x00, 0x00,
	}
	recs, err := run_stream(&c, stream, 3)
	defer delete_recorded(recs)
	testing.expect(t, err == .None && len(recs) == 2)
	testing.expect(t, string(recs[0].data) == "Hello" && string(recs[1].data) == "Hello")
	// §7.2.3.3 stored block frame (payload length 11).
	{
		c2: Codec
		defer codec_destroy(&c2)
		testing.expect(t, deflate_client(&c2, {}))
		frame := []u8{0xc1, 0x0b, 0x00, 0x05, 0x00, 0xfa, 0xff, 'H', 'e', 'l', 'l', 'o', 0x00}
		recs2, err2 := run_stream(&c2, frame, 64)
		defer delete_recorded(recs2)
		testing.expect(t, err2 == .None && len(recs2) == 1 && string(recs2[0].data) == "Hello")
	}
	// §7.2.3.4 BFINAL block payload f3 48 cd c9 c9 07 00 00.
	{
		c3: Codec
		defer codec_destroy(&c3)
		testing.expect(t, deflate_client(&c3, {}))
		frame := []u8{0xc1, 0x08, 0xf3, 0x48, 0xcd, 0xc9, 0xc9, 0x07, 0x00, 0x00}
		recs3, err3 := run_stream(&c3, frame, 64)
		defer delete_recorded(recs3)
		testing.expect(t, err3 == .None && len(recs3) == 1 && string(recs3[0].data) == "Hello")
	}
}

@(test)
test_deflate_roundtrip_takeover :: proc(t: ^testing.T) {
	srv: Codec
	cli: Codec
	defer codec_destroy(&srv)
	defer codec_destroy(&cli)
	sopts := Options{permessage_deflate = true}
	testing.expect(t, codec_init(&srv, .Server, sopts) == .None)
	testing.expect(t, deflate_client(&cli, {}))
	msg := transmute([]u8)string("HelloHelloHello, permessage-deflate world! HelloHelloHello, permessage-deflate world!")
	dst: [4096]u8
	n1, e1 := encode_message(&srv, dst[:], .Text, msg, {}, true)
	testing.expect(t, e1 == .None && n1 > 2 && dst[0] == 0xc1)
	frame1 := make([]u8, n1)
	copy(frame1, dst[:n1])
	defer delete(frame1)
	n2, e2 := encode_message(&srv, dst[:], .Text, msg, {}, true)
	testing.expect(t, e2 == .None)
	// Context takeover: second compression of the same text is shorter.
	testing.expect(t, n2 < n1)
	stream := concat_frames(frame1, dst[:n2])
	defer delete(stream)
	recs, err := run_stream(&cli, stream, 7)
	defer delete_recorded(recs)
	testing.expect(t, err == .None && len(recs) == 2)
	testing.expect(t, bytes_equal(recs[0].data, msg) && bytes_equal(recs[1].data, msg))
}

@(test)
test_deflate_roundtrip_no_takeover :: proc(t: ^testing.T) {
	params := Permessage_Deflate{server_no_context_takeover = true, client_no_context_takeover = true}
	srv: Codec
	cli: Codec
	defer codec_destroy(&srv)
	defer codec_destroy(&cli)
	sopts := Options{permessage_deflate = true, deflate = params}
	testing.expect(t, codec_init(&srv, .Server, sopts) == .None)
	testing.expect(t, deflate_client(&cli, params))
	msg := transmute([]u8)string("reset every message reset every message reset every message")
	dst: [512]u8
	n1, e1 := encode_message(&srv, dst[:], .Text, msg, {}, true)
	first := make([]u8, n1)
	copy(first, dst[:n1])
	defer delete(first)
	testing.expect(t, e1 == .None)
	n2, e2 := encode_message(&srv, dst[:], .Text, msg, {}, true)
	testing.expect(t, e2 == .None && bytes_equal(dst[:n2], first))
	stream := concat_frames(first, dst[:n2])
	defer delete(stream)
	recs, err := run_stream(&cli, stream, 5)
	defer delete_recorded(recs)
	testing.expect(t, err == .None && len(recs) == 2 && bytes_equal(recs[0].data, msg))
}

@(test)
test_deflate_fragmented :: proc(t: ^testing.T) {
	big := make([]u8, 5000)
	defer delete(big)
	for i in 0 ..< len(big) {
		big[i] = u8('a' + (i / 13) % 26)
	}
	comp, cerr := compress_permessage(big)
	testing.expect(t, cerr == .None)
	defer delete(comp)
	// Split the compressed payload over three frames.
	third := len(comp) / 3
	dst: [8192]u8
	off := 0
	n1, _ := encode_frame_ex(dst[off:], .Binary, comp[:third], false, true, {}, false)
	off += n1
	n2, _ := encode_frame_ex(dst[off:], .Continuation, comp[third:2 * third], false, false, {}, false)
	off += n2
	n3, _ := encode_frame_ex(dst[off:], .Continuation, comp[2 * third:], true, false, {}, false)
	off += n3
	c: Codec
	defer codec_destroy(&c)
	testing.expect(t, deflate_client(&c, {}))
	recs, err := run_stream(&c, dst[:off], 11)
	defer delete_recorded(recs)
	testing.expect(t, err == .None && len(recs) == 1 && bytes_equal(recs[0].data, big))
}

@(test)
test_deflate_zip_bomb :: proc(t: ^testing.T) {
	big := make([]u8, 1 << 20)
	defer delete(big)
	// zeros: stays zero-filled
	comp, cerr := compress_permessage(big)
	testing.expect(t, cerr == .None)
	defer delete(comp)
	testing.expect(t, len(comp) < 8192)
	// Stateless inflater with a small cap rejects.
	out, derr := decompress_permessage(comp, 4096)
	testing.expect(t, derr == .Too_Large && out == nil)
	// Codec inflater rejects at the same cap, after the header passed.
	frame := make([]u8, len(comp) + 16)
	defer delete(frame)
	fn, ferr := encode_frame_ex(frame, .Binary, comp, true, true, {}, false)
	testing.expect(t, ferr == .None)
	c: Codec
	defer codec_destroy(&c)
	testing.expect(t, deflate_client(&c, {}, 4096))
	_, err := run_stream(&c, frame[:fn], 65536)
	testing.expect(t, err == .Too_Large)
}

@(test)
test_deflate_garbage :: proc(t: ^testing.T) {
	c: Codec
	defer codec_destroy(&c)
	testing.expect(t, deflate_client(&c, {}))
	frame := []u8{0xc2, 0x03, 0xff, 0xff, 0xff}
	_, err := run_stream(&c, frame, 16)
	testing.expect(t, err == .Deflate)
}

@(test)
test_deflate_stateless_roundtrip :: proc(t: ^testing.T) {
	for size in ([]int{0, 1, 5, 100, 70000}) {
		data := make([]u8, size)
		for i in 0 ..< size {
			data[i] = u8((i * 31 + i / 7) % 251)
		}
		comp, cerr := compress_permessage(data)
		testing.expect(t, cerr == .None)
		out, derr := decompress_permessage(comp, 1 << 20)
		testing.expect(t, derr == .None && bytes_equal(out, data))
		delete(out)
		delete(comp)
		delete(data)
	}
}

@(test)
test_deflate_negotiation :: proc(t: ^testing.T) {
	// Parse a full offer.
	{
		p, found, err := deflate_params_parse(transmute([]u8)string("permessage-deflate; client_max_window_bits=12; server_max_window_bits=11; server_no_context_takeover"))
		testing.expect(t, err == .None && found)
		testing.expect(t, p.client_max_window_bits == 12 && p.server_max_window_bits == 11 && p.server_no_context_takeover && !p.client_no_context_takeover)
	}
	// Parse inside a list, valueless client bits.
	{
		p, found, err := deflate_params_parse(transmute([]u8)string("x-custom; a=1, permessage-deflate; client_max_window_bits"))
		testing.expect(t, err == .None && found && p.client_max_window_bits == -1)
	}
	// Absent.
	{
		_, found, err := deflate_params_parse(transmute([]u8)string("x-custom"))
		testing.expect(t, err == .None && !found)
	}
	// Malformed cases.
	{
		_, _, e1 := deflate_params_parse(transmute([]u8)string("permessage-deflate; server_max_window_bits=7"))
		testing.expect(t, e1 == .Handshake)
		_, _, e2 := deflate_params_parse(transmute([]u8)string("permessage-deflate; server_no_context_takeover=1"))
		testing.expect(t, e2 == .Handshake)
		_, _, e3 := deflate_params_parse(transmute([]u8)string("permessage-deflate; client_max_window_bits=9; client_max_window_bits=10"))
		testing.expect(t, e3 == .Handshake)
	}
	// Format then parse round-trips.
	{
		want := Permessage_Deflate{client_no_context_takeover = true, server_max_window_bits = 12, client_max_window_bits = -1}
		s, ferr := deflate_params_format(want)
		testing.expect(t, ferr == .None)
		got, found, perr := deflate_params_parse(transmute([]u8)s)
		testing.expect(t, perr == .None && found && got == want)
		delete(s)
	}
	// Server negotiation against caps.
	{
		offer := Permessage_Deflate{server_max_window_bits = 12, client_max_window_bits = -1, server_no_context_takeover = true}
		caps := Deflate_Caps{server_no_context_takeover = true}
		resp, err := deflate_negotiate_server(offer, caps)
		testing.expect(t, err == .None)
		testing.expect(t, resp.server_no_context_takeover && resp.server_max_window_bits == 0)
		testing.expect(t, resp.client_max_window_bits == 0) // chosen 15 = omitted
		testing.expect(t, deflate_response_check(offer, resp) == .None)
	}
	{
		// Outbound window below 15 is never agreed (server side): an offer
		// limiting server_max_window_bits to 12 is declined.
		offer := Permessage_Deflate{server_max_window_bits = 12}
		_, derr := deflate_negotiate_server(offer, {})
		testing.expect(t, derr == .Handshake)
		// 15 is the default and is omitted from the response.
		offer15 := Permessage_Deflate{server_max_window_bits = 15}
		resp15, rerr := deflate_negotiate_server(offer15, {})
		testing.expect(t, rerr == .None && resp15.server_max_window_bits == 0)
		testing.expect(t, deflate_response_check(offer15, resp15) == .None)
		// Inbound (client) window of 10 is honoured by the server.
		offer_cli := Permessage_Deflate{client_max_window_bits = 10}
		resp_cli, cerr := deflate_negotiate_server(offer_cli, {})
		testing.expect(t, cerr == .None && resp_cli.client_max_window_bits == 10)
		// Response checks (client side): exceeding the offer, or imposing
		// unoffered takeover, fails; a smaller server window is the server's
		// own promise and passes; limiting our outbound client window to
		// 10 fails because this compressor cannot honour it.
		bad := Permessage_Deflate{server_max_window_bits = 15}
		testing.expect(t, deflate_response_check(Permessage_Deflate{server_max_window_bits = 12}, bad) == .Handshake)
		bad2 := Permessage_Deflate{server_no_context_takeover = true}
		testing.expect(t, deflate_response_check(offer15, bad2) == .Handshake)
		small_srv := Permessage_Deflate{server_max_window_bits = 10}
		testing.expect(t, deflate_response_check(Permessage_Deflate{server_max_window_bits = 12}, small_srv) == .None)
		offer_both := Permessage_Deflate{server_max_window_bits = 15, client_max_window_bits = 12}
		small_cli := Permessage_Deflate{client_max_window_bits = 10}
		testing.expect(t, deflate_response_check(offer_both, small_cli) == .Handshake)
		// Offer without a server bits value is invalid.
		_, nerr := deflate_negotiate_server(Permessage_Deflate{server_max_window_bits = -1}, {})
		testing.expect(t, nerr == .Handshake)
		// Bad caps: out of range, or below 15 for our outbound direction.
		_, berr := deflate_negotiate_server(offer15, Deflate_Caps{server_max_window_bits = 7})
		testing.expect(t, berr == .Invalid_Argument)
		_, berr2 := deflate_negotiate_server(offer15, Deflate_Caps{server_max_window_bits = 10})
		testing.expect(t, berr2 == .Invalid_Argument)
	}
}

@(test)
test_window_bits_outbound_codec :: proc(t: ^testing.T) {
	// Server codec must not accept an outbound (server) window below 15,
	// unless no-context takeover removes the window.
	{
		c: Codec
		opts := Options{permessage_deflate = true, deflate = Permessage_Deflate{server_max_window_bits = 10}}
		testing.expect(t, codec_init(&c, .Server, opts) == .Invalid_Argument)
		opts2 := Options{permessage_deflate = true, deflate = Permessage_Deflate{server_max_window_bits = 10, server_no_context_takeover = true}}
		testing.expect(t, codec_init(&c, .Server, opts2) == .None)
		codec_destroy(&c)
		// Inbound client window of 10 is fine for a server codec.
		opts3 := Options{permessage_deflate = true, deflate = Permessage_Deflate{client_max_window_bits = 10}}
		testing.expect(t, codec_init(&c, .Server, opts3) == .None)
		codec_destroy(&c)
	}
	// Client codec must not accept an outbound (client) window below 15.
	{
		c: Codec
		opts := Options{permessage_deflate = true, deflate = Permessage_Deflate{client_max_window_bits = 10}}
		testing.expect(t, codec_init(&c, .Client, opts) == .Invalid_Argument)
		opts2 := Options{permessage_deflate = true, deflate = Permessage_Deflate{client_max_window_bits = 10, client_no_context_takeover = true}}
		testing.expect(t, codec_init(&c, .Client, opts2) == .None)
		codec_destroy(&c)
		// Inbound server window of 10 is fine for a client codec.
		opts3 := Options{permessage_deflate = true, deflate = Permessage_Deflate{server_max_window_bits = 10}}
		testing.expect(t, codec_init(&c, .Client, opts3) == .None)
		codec_destroy(&c)
	}
}

@(test)
test_handshake_helpers :: proc(t: ^testing.T) {
	// accept_key RFC vector.
	{
		out: [ACCEPT_KEY_LEN]u8
		n, err := accept_key("dGhlIHNhbXBsZSBub25jZQ==", out[:])
		testing.expect(t, err == .None && n == 28 && string(out[:n]) == "s3pPLMBiTxaQ9kYGzzhZRbK+xOo=")
		_, e2 := accept_key("dGhlIHNhbXBsZSBub25jZQ==", out[:8])
		testing.expect(t, e2 == .Buffer_Too_Small)
	}
	// status line checks.
	testing.expect(t, status_line_is_101(transmute([]u8)string("HTTP/1.1 101 Switching Protocols")))
	testing.expect(t, status_line_is_101(transmute([]u8)string("HTTP/1.1 101")))
	testing.expect(t, !status_line_is_101(transmute([]u8)string("HTTP/1.1 1000")))
	testing.expect(t, !status_line_is_101(transmute([]u8)string("HTTP/1.1 200 OK")))
	// Client request writing.
	{
		b := strings.builder_make()
		defer strings.builder_destroy(&b)
		extra := []Header{{name = transmute([]u8)string("X-Test"), value = transmute([]u8)string("yes")}}
		req := Client_Request{
			host         = "example.com:8080",
			path         = "/chat?room=1",
			key          = "dGhlIHNhbXBsZSBub25jZQ==",
			subprotocols = []string{"chat", "super"},
			extensions   = transmute([]u8)string("permessage-deflate; client_max_window_bits"),
			headers      = extra,
		}
		testing.expect(t, client_request_write(&b, req) == .None)
		head := strings.to_string(b)
		testing.expect(t, strings.contains(head, "GET /chat?room=1 HTTP/1.1\r\n"))
		testing.expect(t, strings.contains(head, "Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\n"))
		testing.expect(t, strings.contains(head, "Sec-WebSocket-Protocol: chat, super\r\n"))
		testing.expect(t, strings.contains(head, "Sec-WebSocket-Extensions: permessage-deflate"))
		testing.expect(t, strings.contains(head, "X-Test: yes\r\n"))
		// Rejections: bad key, bad host, reserved override, bad token.
		b2 := strings.builder_make()
		defer strings.builder_destroy(&b2)
		bad := req
		bad.key = "short"
		testing.expect(t, client_request_write(&b2, bad) == .Handshake)
		bad = req
		bad.host = "exa mple.com"
		testing.expect(t, client_request_write(&b2, bad) == .Handshake)
		bad = req
		bad.subprotocols = []string{"not a token"}
		testing.expect(t, client_request_write(&b2, bad) == .Handshake)
		bad = req
		bad.headers = []Header{{name = transmute([]u8)string("Connection"), value = transmute([]u8)string("close")}}
		testing.expect(t, client_request_write(&b2, bad) == .Handshake)
	}
	// Server request validation.
	{
		hdrs := []Header{
			{name = transmute([]u8)string("Host"), value = transmute([]u8)string("example.com")},
			{name = transmute([]u8)string("Upgrade"), value = transmute([]u8)string("websocket")},
			{name = transmute([]u8)string("Connection"), value = transmute([]u8)string("keep-alive, Upgrade")},
			{name = transmute([]u8)string("Sec-WebSocket-Key"), value = transmute([]u8)string("dGhlIHNhbXBsZSBub25jZQ==")},
			{name = transmute([]u8)string("Sec-WebSocket-Version"), value = transmute([]u8)string("13")},
			{name = transmute([]u8)string("Sec-WebSocket-Protocol"), value = transmute([]u8)string("chat")},
		}
		sreq, err := server_request_validate(hdrs)
		testing.expect(t, err == .None && string(sreq.key) == "dGhlIHNhbXBsZSBub25jZQ==" && runes_eq(sreq.protocols, "chat"))
		// Duplicate Host.
		dup := make([]Header, len(hdrs) + 1)
		copy(dup, hdrs)
		dup[len(hdrs)] = hdrs[0]
		_, derr := server_request_validate(dup)
		testing.expect(t, derr == .Handshake)
		delete(dup)
		// Short key (decodes to fewer than 16 bytes).
		short := make([]Header, len(hdrs))
		copy(short, hdrs)
		short[3].value = transmute([]u8)string("aGk=")
		_, serr := server_request_validate(short)
		testing.expect(t, serr == .Handshake)
		delete(short)
	}
	// Client response validation.
	{
		hdrs := []Header{
			{name = transmute([]u8)string("Upgrade"), value = transmute([]u8)string("websocket")},
			{name = transmute([]u8)string("Connection"), value = transmute([]u8)string("Upgrade")},
			{name = transmute([]u8)string("Sec-WebSocket-Accept"), value = transmute([]u8)string("s3pPLMBiTxaQ9kYGzzhZRbK+xOo=")},
			{name = transmute([]u8)string("Sec-WebSocket-Protocol"), value = transmute([]u8)string("chat")},
		}
		res, err := client_response_validate(hdrs, "dGhlIHNhbXBsZSBub25jZQ==")
		testing.expect(t, err == .None && res.has_subprotocol && string(res.subprotocol) == "chat")
		// Wrong accept value.
		wrong := make([]Header, len(hdrs))
		copy(wrong, hdrs)
		wrong[2].value = transmute([]u8)string("AAAAAAAAAAAAAAAAAAAAAAAAAAA=")
		_, werr := client_response_validate(wrong, "dGhlIHNhbXBsZSBub25jZQ==")
		testing.expect(t, werr == .Handshake)
		delete(wrong)
	}
	// Server 101 response writing.
	{
		b := strings.builder_make()
		defer strings.builder_destroy(&b)
		testing.expect(t, server_response_write(&b, "s3pPLMBiTxaQ9kYGzzhZRbK+xOo=", "chat", transmute([]u8)string("permessage-deflate")) == .None)
		head := strings.to_string(b)
		testing.expect(t, strings.has_prefix(head, "HTTP/1.1 101 Switching Protocols\r\n"))
		testing.expect(t, strings.contains(head, "Sec-WebSocket-Accept: s3pPLMBiTxaQ9kYGzzhZRbK+xOo=\r\n"))
		testing.expect(t, strings.contains(head, "Sec-WebSocket-Extensions: permessage-deflate\r\n"))
		testing.expect(t, server_response_write(&b, "short", "", nil) == .Handshake)
		testing.expect(t, server_response_write(&b, "s3pPLMBiTxaQ9kYGzzhZRbK+xOo=", "not a token", nil) == .Handshake)
	}
}

runes_eq :: proc(s: []u8, want: string) -> bool {
	return string(s) == want
}

@(private)
DIRECT_MSG1 :: "whole compressed frame direct path message one"
@(private)
DIRECT_MSG2 :: "second message with context takeover compression"

@(test)
test_deflate_whole_frame_direct_matches_split :: proc(t: ^testing.T) {
	opts := Options{permessage_deflate = true}
	cli: Codec
	defer codec_destroy(&cli)
	testing.expect(t, codec_init(&cli, .Client, opts) == .None)
	msg1_buf: [len(DIRECT_MSG1)]u8
	copy(msg1_buf[:], DIRECT_MSG1)
	msg1 := msg1_buf[:]
	msg2_buf: [len(DIRECT_MSG2)]u8
	copy(msg2_buf[:], DIRECT_MSG2)
	msg2 := msg2_buf[:]
	buf := make([]u8, 8192)
	defer delete(buf)
	key := [4]u8{1, 2, 3, 4}
	n1, e1 := encode_message(&cli, buf[:], .Text, msg1, key, true)
	testing.expect(t, e1 == .None)
	first := make([]u8, n1)
	defer delete(first)
	copy(first, buf[:n1])
	n2, e2 := encode_message(&cli, buf[:], .Text, msg2, key, true)
	testing.expect(t, e2 == .None)
	stream := concat_frames(first, buf[:n2])
	defer delete(stream)
	sa_buf := make([]u8, len(stream))
	defer delete(sa_buf)
	copy(sa_buf, stream)
	sb_buf := make([]u8, len(stream))
	defer delete(sb_buf)
	copy(sb_buf, stream)
	sa: Codec
	defer codec_destroy(&sa)
	testing.expect(t, codec_init(&sa, .Server, opts) == .None)
	recs_a, ea := run_stream(&sa, sa_buf, len(sa_buf))
	defer delete_recorded(recs_a)
	sb: Codec
	defer codec_destroy(&sb)
	testing.expect(t, codec_init(&sb, .Server, opts) == .None)
	recs_b, eb := run_stream(&sb, sb_buf, 5)
	defer delete_recorded(recs_b)
	testing.expect(t, ea == .None && eb == .None)
	testing.expect(t, len(recs_a) == 2 && recorded_equal(recs_a, recs_b))
	testing.expect(t, bytes_equal(recs_a[0].data, msg1) && bytes_equal(recs_a[1].data, msg2))

	bad_comp, cerr := compress_permessage([]u8{0xff})
	testing.expect(t, cerr == .None)
	defer delete(bad_comp)
	bad_frame := make([]u8, len(bad_comp) + 16)
	defer delete(bad_frame)
	bn, berr := encode_frame_ex(bad_frame, .Text, bad_comp, true, true, {}, false)
	testing.expect(t, berr == .None)
	bad_codec: Codec
	defer codec_destroy(&bad_codec)
	testing.expect(t, codec_init(&bad_codec, .Client, opts) == .None)
	_, _, ferr := feed(&bad_codec, bad_frame[:bn])
	testing.expect_value(t, ferr, Error.UTF8)
}

@(test)
test_deflate_direct_whole_frame_reuses_buffers :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	alloc := mem.tracking_allocator(&track)
	opts := Options{permessage_deflate = true}
	cli: Codec
	srv: Codec
	testing.expect(t, codec_init(&cli, .Client, opts, alloc) == .None)
	testing.expect(t, codec_init(&srv, .Server, opts, alloc) == .None)
	payload := make([]u8, 32 * 1024)
	defer delete(payload)
	x := u32(0x12345678)
	for i in 0 ..< len(payload) {
		x ~= x << 13
		x ~= x >> 17
		x ~= x << 5
		payload[i] = u8(x)
	}
	frame := make([]u8, len(payload) + 256)
	defer delete(frame)
	key := [4]u8{1, 2, 3, 4}
	roundtrip := proc(t: ^testing.T, cli, srv: ^Codec, frame: []u8, payload: []u8, key: [4]u8) {
		n, err := encode_message(cli, frame, .Binary, payload, key, true)
		testing.expect_value(t, err, Error.None)
		consumed, ev, ferr := feed(srv, frame[:n])
		testing.expect_value(t, ferr, Error.None)
		testing.expect_value(t, consumed, n)
		msg, ok := ev.(Message)
		if testing.expect(t, ok, "expected message") {
			testing.expect_value(t, msg.kind, Message_Kind.Binary)
			testing.expect(t, bytes_equal(msg.data, payload))
		}
	}
	for _ in 0 ..< 3 {
		roundtrip(t, &cli, &srv, frame, payload, key)
	}
	testing.expect_value(t, len(cli.comp_out), 0)
	testing.expect_value(t, cap(cli.comp_out), 0)
	testing.expect(t, srv.inf_backing == nil, "slice context must not allocate stream backing")
	testing.expect(t, cli.inf_backing == nil, "sender must not allocate inflate backing")
	before := track.total_allocation_count
	for _ in 0 ..< 8 {
		roundtrip(t, &cli, &srv, frame, payload, key)
	}
	testing.expect_value(t, track.total_allocation_count, before)
	codec_destroy(&srv)
	codec_destroy(&cli)
	testing.expect_value(t, track.current_memory_allocated, i64(0))
	mem.tracking_allocator_destroy(&track)
}

@(test)
test_deflate_compress_payload_input_output_alias :: proc(t: ^testing.T) {
	c: Codec
	defer codec_destroy(&c)
	testing.expect(t, codec_init(&c, .Server, Options{permessage_deflate = true}) == .None)
	buf := make([dynamic]u8, 0, 256, context.allocator)
	defer delete(buf)
	want := []u8{'a', 'b', 'c', 'd', 'e', 'f', 'g', 'h', 'i', 'j', 'k', 'l', 'm', 'n', 'o', 'p'}
	expected_len := len(want) * 8
	for _ in 0 ..< 8 {
		append(&buf, ..want)
	}
	testing.expect_value(t, compress_payload(&c, buf[:], &buf), Error.None)
	testing.expect(t, c.comp_sink.out == &c.comp_out, "compress_sink out must be restored")
	out, derr := decompress_permessage(buf[:], 0)
	testing.expect(t, derr == .None && len(out) == expected_len)
	if derr == .None && len(out) == expected_len {
		for i in 0 ..< len(out) {
			testing.expect_value(t, out[i], want[i % len(want)])
		}
	}
	delete(out)
}

@(private)
Fail_Allocator :: struct {
	backing: mem.Allocator,
	fail:    bool,
}

@(private)
fail_allocator_proc :: proc(
	data: rawptr,
	mode: mem.Allocator_Mode,
	size, alignment: int,
	old_memory: rawptr,
	old_size: int,
	loc := #caller_location,
) -> ([]byte, mem.Allocator_Error) {
	state := cast(^Fail_Allocator)data
	if state.fail && (mode == .Alloc || mode == .Alloc_Non_Zeroed || mode == .Resize || mode == .Resize_Non_Zeroed) {
		return nil, .Out_Of_Memory
	}
	return state.backing.procedure(state.backing.data, mode, size, alignment, old_memory, old_size, loc)
}

@(test)
test_deflate_allocation_failures_propagate :: proc(t: ^testing.T) {
	// prepare_inflate_input allocation failure through decompress_permessage.
	{
		state := Fail_Allocator{backing = context.allocator, fail = true}
		alloc := mem.Allocator{data = &state, procedure = fail_allocator_proc}
		comp := []u8{0xf2, 0x48, 0xcd, 0xc9, 0xc9, 0x07, 0x00}
		out, err := decompress_permessage(comp, 0, alloc)
		testing.expect(t, err == .Out_Of_Memory && out == nil)
	}
	// Sink append failure during compression must propagate as OOM.
	{
		state := Fail_Allocator{backing = context.allocator}
		alloc := mem.Allocator{data = &state, procedure = fail_allocator_proc}
		c: Codec
		testing.expect(t, codec_init(&c, .Server, Options{permessage_deflate = true}, alloc) == .None)
		defer codec_destroy(&c)
		out_buf := make([dynamic]u8, 0, 32, alloc)
		defer delete(out_buf)
		small := []u8{'a', 'b', 'c'}
		testing.expect_value(t, compress_payload(&c, small, &out_buf), Error.None)
		big := make([]u8, 4096)
		defer delete(big)
		x := u32(0x9e3779b9)
		for i in 0 ..< len(big) {
			x ~= x << 13
			x ~= x >> 17
			x ~= x << 5
			big[i] = u8(x)
		}
		state.fail = true
		testing.expect_value(t, compress_payload(&c, big, &out_buf), Error.Out_Of_Memory)
		testing.expect(t, c.comp_sink.out == &c.comp_out, "compress_sink out must be restored after failure")
	}
	// Direct whole compressed feed propagates staging allocation failure.
	{
		state := Fail_Allocator{backing = context.allocator, fail = true}
		alloc := mem.Allocator{data = &state, procedure = fail_allocator_proc}
		c: Codec
		testing.expect(t, codec_init(&c, .Client, Options{permessage_deflate = true}, alloc) == .None)
		defer codec_destroy(&c)
		frame := []u8{0xc2, 0x07, 0xf2, 0x48, 0xcd, 0xc9, 0xc9, 0x07, 0x00}
		_, ev, err := feed(&c, frame)
		testing.expect(t, err == .Out_Of_Memory && ev == nil)
	}
}
