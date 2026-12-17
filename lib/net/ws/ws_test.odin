package ws

import "base:runtime"
import "core:net"
import "core:strings"
import "core:testing"
import "core:thread"

Server_Mode :: enum {
	Echo_Flow,
	Server_Close,
	Raw_Masked_Text,
	Raw_Reserved_Bit,
	Raw_Bad_Opcode,
	Raw_Oversized_Control,
	Raw_Bad_Close_Code,
	Raw_Invalid_Utf8,
	Raw_Too_Large,
}

Test_Server :: struct {
	listen:              net.TCP_Socket,
	allocator:           runtime.Allocator,
	mode:                Server_Mode,
	failed:              bool,
	selected_protocol:   string,
	verify_headers:      bool,
	got_pong:            bool,
	got_close_code:      u16,
	got_close_reason_ok: bool,
}

server_send_all :: proc(sock: net.TCP_Socket, data: []u8) -> bool {
	sent := 0
	for sent < len(data) {
		n, err := net.send_tcp(sock, data[sent:])
		if err != nil || n <= 0 {
			return false
		}
		sent += n
	}
	return true
}

server_recv_exact :: proc(sock: net.TCP_Socket, dst: []u8) -> bool {
	got := 0
	for got < len(dst) {
		n, err := net.recv_tcp(sock, dst[got:])
		if err != nil || n <= 0 {
			return false
		}
		got += n
	}
	return true
}

find_header_value :: proc(head: []u8, name: string) -> []u8 {
	pos := 0
	_, first_ok := next_header_line(head, &pos)
	if !first_ok {
		return nil
	}
	for {
		line, ok := next_header_line(head, &pos)
		if !ok || len(line) == 0 {
			return nil
		}
		colon := -1
		for i in 0 ..< len(line) {
			if line[i] == ':' {
				colon = i
				break
			}
		}
		if colon <= 0 {
			continue
		}
		if bytes_eq_ignore_case(line[:colon], name) {
			return trim_ows_bytes(line[colon + 1:])
		}
	}
}

server_handshake :: proc(server: ^Test_Server, client: net.TCP_Socket) -> bool {
	head_buf: [4096]u8
	got := 0
	found := false
	for !found {
		if got >= len(head_buf) {
			return false
		}
		n, err := net.recv_tcp(client, head_buf[got:])
		if err != nil || n <= 0 {
			return false
		}
		got += n
		head := transmute(string)head_buf[:got]
		if strings.contains(head, "\r\n\r\n") {
			found = true
		}
	}
	head := head_buf[:got]
	key := find_header_value(head, "Sec-WebSocket-Key")
	if len(key) == 0 {
		return false
	}
	if server.verify_headers {
		head_str := transmute(string)head
		if !strings.contains(head_str, "\r\nOrigin: https://example.test\r\n") {
			return false
		}
		if !strings.contains(head_str, "\r\nSec-WebSocket-Protocol: chat, superchat\r\n") {
			return false
		}
		if !strings.contains(head_str, "GET /chat?x=1 HTTP/1.1\r\n") {
			return false
		}
	}
	accept: [ACCEPT_KEY_LEN]u8
	n_accept, aerr := accept_key(transmute(string)key, accept[:])
	if aerr != .None {
		return false
	}
	b := strings.builder_make(server.allocator)
	defer strings.builder_destroy(&b)
	strings.write_string(&b, "HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: ")
	strings.write_string(&b, transmute(string)accept[:n_accept])
	strings.write_string(&b, "\r\n")
	if len(server.selected_protocol) > 0 {
		strings.write_string(&b, "Sec-WebSocket-Protocol: ")
		strings.write_string(&b, server.selected_protocol)
		strings.write_string(&b, "\r\n")
	}
	strings.write_string(&b, "\r\n")
	return server_send_all(client, transmute([]u8)strings.to_string(b))
}

server_read_frame :: proc(client: net.TCP_Socket, allocator: runtime.Allocator) -> (hdr: Frame_Header, payload: []u8, ok: bool) {
	first: [2]u8
	if !server_recv_exact(client, first[:]) {
		return {}, nil, false
	}
	len7 := first[1] & 0x7f
	extra := 0
	if len7 == 126 {
		extra = 2
	} else if len7 == 127 {
		extra = 8
	}
	if (first[1] & 0x80) != 0 {
		extra += 4
	}
	header_buf: [14]u8
	copy(header_buf[:2], first[:])
	if extra > 0 && !server_recv_exact(client, header_buf[2:2 + extra]) {
		return {}, nil, false
	}
	decoded, _, derr := frame_header_decode(header_buf[:2 + extra])
	if derr != .None {
		return {}, nil, false
	}
	if decoded.payload_len > u64(max(int)) {
		return {}, nil, false
	}
	body := make([]u8, int(decoded.payload_len), allocator)
	if len(body) > 0 && !server_recv_exact(client, body) {
		delete(body, allocator)
		return {}, nil, false
	}
	if decoded.masked {
		mask_apply(body, decoded.mask_key, 0)
	}
	return decoded, body, true
}

server_send_frame :: proc(client: net.TCP_Socket, allocator: runtime.Allocator, opcode: Opcode, payload: []u8, fin := true) -> bool {
	buf := make([]u8, 14 + len(payload), allocator)
	defer delete(buf, allocator)
	n, err := frame_encode(buf, opcode, payload, {}, fin, false)
	if err != .None {
		return false
	}
	return server_send_all(client, buf[:n])
}

server_read_and_expect_pong :: proc(server: ^Test_Server, client: net.TCP_Socket) -> bool {
	hdr, payload, ok := server_read_frame(client, server.allocator)
	defer if len(payload) > 0 {
		delete(payload, server.allocator)
	}
	if !ok || hdr.opcode != .Pong || !hdr.masked || !hdr.fin {
		return false
	}
	return string(payload) == "hi"
}

server_echo_flow :: proc(server: ^Test_Server, client: net.TCP_Socket) -> bool {
	if !server_send_frame(client, server.allocator, .Ping, transmute([]u8)string("hi")) {
		return false
	}
	if !server_read_and_expect_pong(server, client) {
		return false
	}
	server.got_pong = true
	part1 := [2]u8{0x61, 0xc3}
	part2 := [2]u8{0xa9, 0x62}
	if !server_send_frame(client, server.allocator, .Text, part1[:], false) {
		return false
	}
	if !server_send_frame(client, server.allocator, .Continuation, part2[:], true) {
		return false
	}
	hdr, payload, ok := server_read_frame(client, server.allocator)
	if !ok || hdr.opcode != .Text || !hdr.masked {
		delete(payload, server.allocator)
		return false
	}
	echo_ok := server_send_frame(client, server.allocator, .Text, payload)
	delete(payload, server.allocator)
	if !echo_ok {
		return false
	}
	hdr2, payload2, ok2 := server_read_frame(client, server.allocator)
	if !ok2 || hdr2.opcode != .Binary || !hdr2.masked || len(payload2) != 4 {
		delete(payload2, server.allocator)
		return false
	}
	bin_ok := server_send_frame(client, server.allocator, .Binary, payload2)
	delete(payload2, server.allocator)
	if !bin_ok {
		return false
	}
	hdr3, payload3, ok3 := server_read_frame(client, server.allocator)
	defer delete(payload3, server.allocator)
	if !ok3 || hdr3.opcode != .Close || !hdr3.masked || len(payload3) < 2 {
		return false
	}
	code := (u16(payload3[0]) << 8) | u16(payload3[1])
	server.got_close_code = code
	server.got_close_reason_ok = string(payload3[2:]) == "bye"
	reply: [5]u8
	reply[0] = payload3[0]
	reply[1] = payload3[1]
	copy(reply[2:5], transmute([]u8)string("bye"))
	return server_send_frame(client, server.allocator, .Close, reply[:])
}

server_server_close :: proc(server: ^Test_Server, client: net.TCP_Socket) -> bool {
	payload := [12]u8{0x03, 0xe9, 'g', 'o', 'i', 'n', 'g', ' ', 'a', 'w', 'a', 'y'}
	if !server_send_frame(client, server.allocator, .Close, payload[:]) {
		return false
	}
	hdr, reply, ok := server_read_frame(client, server.allocator)
	defer delete(reply, server.allocator)
	if !ok || hdr.opcode != .Close || !hdr.masked || len(reply) < 2 {
		return false
	}
	server.got_close_code = (u16(reply[0]) << 8) | u16(reply[1])
	server.got_close_reason_ok = len(reply) == 2
	return true
}

server_send_raw_case :: proc(server: ^Test_Server, client: net.TCP_Socket) -> bool {
	switch server.mode {
	case .Raw_Masked_Text:
		frame := [7]u8{}
		n, err := frame_encode(frame[:], .Text, transmute([]u8)string("x"), [4]u8{1, 2, 3, 4}, true, true)
		if err != .None {
			return false
		}
		return server_send_all(client, frame[:n])
	case .Raw_Reserved_Bit:
		raw := [2]u8{0xc1, 0x00}
		return server_send_all(client, raw[:])
	case .Raw_Bad_Opcode:
		raw := [2]u8{0x83, 0x00}
		return server_send_all(client, raw[:])
	case .Raw_Oversized_Control:
		raw := [4]u8{0x89, 0x7e, 0x00, 0x7e}
		return server_send_all(client, raw[:])
	case .Raw_Bad_Close_Code:
		payload := [2]u8{0x03, 0xec}
		return server_send_frame(client, server.allocator, .Close, payload[:])
	case .Raw_Invalid_Utf8:
		payload := [1]u8{0xff}
		return server_send_frame(client, server.allocator, .Text, payload[:])
	case .Raw_Too_Large:
		payload := [10]u8{'0', '1', '2', '3', '4', '5', '6', '7', '8', '9'}
		return server_send_frame(client, server.allocator, .Text, payload[:])
	case .Echo_Flow, .Server_Close:
		return false
	}
	return false
}

ws_server_thread :: proc(data: rawptr) {
	server := (^Test_Server)(data)
	client, _, aerr := net.accept_tcp(server.listen)
	if aerr != nil {
		server.failed = true
		return
	}
	defer net.close(client)
	if !server_handshake(server, client) {
		server.failed = true
		return
	}
	ok := false
	switch server.mode {
	case .Echo_Flow:
		ok = server_echo_flow(server, client)
	case .Server_Close:
		ok = server_server_close(server, client)
	case .Raw_Masked_Text, .Raw_Reserved_Bit, .Raw_Bad_Opcode, .Raw_Oversized_Control,
	     .Raw_Bad_Close_Code, .Raw_Invalid_Utf8, .Raw_Too_Large:
		ok = server_send_raw_case(server, client)
	}
	if !ok {
		server.failed = true
	}
}

ws_url_for_port :: proc(port: int) -> string {
	b := strings.builder_make(context.allocator)
	strings.write_string(&b, "ws://127.0.0.1:")
	write_decimal_to_builder(&b, u64(port))
	strings.write_string(&b, "/chat?x=1")
	return strings.to_string(b)
}

start_ws_server :: proc(t: ^testing.T, mode: Server_Mode, selected_protocol := "", verify_headers := false) -> (server: ^Test_Server, url: string, th: ^thread.Thread) {
	server = new(Test_Server, context.allocator)
	server.allocator = context.allocator
	server.mode = mode
	server.selected_protocol = selected_protocol
	server.verify_headers = verify_headers
	listen, lerr := net.listen_tcp(net.Endpoint{address = net.IP4_Address{127, 0, 0, 1}, port = 0})
	if !testing.expect(t, lerr == nil, "listen failed") {
		free(server)
		testing.fail_now(t, "listen failed")
	}
	server.listen = listen
	ep, eperr := net.bound_endpoint(listen)
	if !testing.expect(t, eperr == nil, "bound_endpoint failed") {
		net.close(listen)
		free(server)
		testing.fail_now(t, "bound_endpoint failed")
	}
	th = thread.create_and_start_with_data(rawptr(server), ws_server_thread)
	url = ws_url_for_port(ep.port)
	return server, url, th
}

stop_ws_server :: proc(t: ^testing.T, server: ^Test_Server, th: ^thread.Thread, expect_failure := false) {
	thread.join(th)
	thread.destroy(th)
	net.close(server.listen)
	if !expect_failure {
		testing.expect(t, !server.failed, "server thread failed")
	}
}

@(test)
test_loopback_echo_flow :: proc(t: ^testing.T) {
	server, url, th := start_ws_server(t, .Echo_Flow, "superchat", true)
	defer delete(url, context.allocator)
	opts := Connect_Options{
		subprotocols = []string{"chat", "superchat"},
		headers      = []Header{{name = "Origin", value = "https://example.test"}},
	}
	conn, err := connect(url, opts, context.allocator)
	if !testing.expect(t, err == .None, "connect failed") {
		net.close(server.listen)
		thread.join(th)
		thread.destroy(th)
		free(server)
		testing.fail_now(t, "connect failed")
	}
	defer conn_destroy(&conn)
	testing.expect_value(t, selected_subprotocol(&conn), "superchat")

	msg, rerr := recv(&conn, context.allocator)
	testing.expect_value(t, rerr, Error.None)
	testing.expect_value(t, msg.kind, Message_Kind.Text)
	testing.expect_value(t, transmute(string)msg.data, "aéb")
	delete(msg.data, context.allocator)

	testing.expect_value(t, send_text(&conn, "echo!"), Error.None)
	msg2, rerr2 := recv(&conn, context.allocator)
	testing.expect_value(t, rerr2, Error.None)
	testing.expect_value(t, msg2.kind, Message_Kind.Text)
	testing.expect_value(t, transmute(string)msg2.data, "echo!")
	delete(msg2.data, context.allocator)

	binary := [4]u8{0, 255, 1, 2}
	testing.expect_value(t, send_binary(&conn, binary[:]), Error.None)
	msg3, rerr3 := recv(&conn, context.allocator)
	testing.expect_value(t, rerr3, Error.None)
	testing.expect_value(t, msg3.kind, Message_Kind.Binary)
	expect_bytes(t, msg3.data, binary[:], "binary echo")
	delete(msg3.data, context.allocator)

	testing.expect_value(t, close(&conn, 1000, "bye"), Error.None)
	stop_ws_server(t, server, th)
	testing.expect(t, server.got_pong, "auto pong not observed")
	testing.expect_value(t, server.got_close_code, u16(1000))
	testing.expect(t, server.got_close_reason_ok, "close reason mismatch")
	free(server)
}

@(test)
test_loopback_server_initiated_close :: proc(t: ^testing.T) {
	server, url, th := start_ws_server(t, .Server_Close)
	defer delete(url, context.allocator)
	conn, err := connect(url, CONNECT_DEFAULT, context.allocator)
	if !testing.expect(t, err == .None, "connect failed") {
		net.close(server.listen)
		thread.join(th)
		thread.destroy(th)
		free(server)
		testing.fail_now(t, "connect failed")
	}
	defer conn_destroy(&conn)
	msg, rerr := recv(&conn, context.allocator)
	testing.expect_value(t, rerr, Error.None)
	testing.expect_value(t, msg.kind, Message_Kind.Close)
	testing.expect_value(t, msg.close_code, u16(1001))
	testing.expect_value(t, transmute(string)msg.data, "going away")
	delete(msg.data, context.allocator)
	testing.expect_value(t, close(&conn), Error.None)
	stop_ws_server(t, server, th)
	testing.expect_value(t, server.got_close_code, u16(1001))
	testing.expect(t, server.got_close_reason_ok, "echoed close reason should be empty")
	free(server)
}

@(test)
test_loopback_strict_server_frame_errors :: proc(t: ^testing.T) {
	Case :: struct {
		mode:     Server_Mode,
		want:     Error,
		max_size: u64,
	}
	cases := []Case{
		{.Raw_Masked_Text, .Protocol, 0},
		{.Raw_Reserved_Bit, .Protocol, 0},
		{.Raw_Bad_Opcode, .Protocol, 0},
		{.Raw_Oversized_Control, .Protocol, 0},
		{.Raw_Bad_Close_Code, .Protocol, 0},
		{.Raw_Invalid_Utf8, .UTF8, 0},
		{.Raw_Too_Large, .Too_Large, 8},
	}
	for c in cases {
		server, url, th := start_ws_server(t, c.mode)
		conn, err := connect(url, Connect_Options{max_message_size = c.max_size}, context.allocator)
		delete(url, context.allocator)
		if !testing.expect(t, err == .None, "connect failed") {
			net.close(server.listen)
			thread.join(th)
			thread.destroy(th)
			free(server)
			testing.fail_now(t, "connect failed")
		}
		msg, rerr := recv(&conn, context.allocator)
		testing.expectf(t, rerr == c.want, "mode %v: got %v want %v", c.mode, rerr, c.want)
		if len(msg.data) > 0 {
			delete(msg.data, context.allocator)
		}
		conn_destroy(&conn)
		stop_ws_server(t, server, th)
		free(server)
	}
}

@(test)
test_connect_rejects_bad_urls :: proc(t: ^testing.T) {
	_, e1 := connect("ftp://example.com/socket", CONNECT_DEFAULT, context.allocator)
	testing.expect_value(t, e1, Error.Unsupported_Scheme)
	_, e2 := connect("ws://127.0.0.1:0/socket", CONNECT_DEFAULT, context.allocator)
	testing.expect_value(t, e2, Error.Bad_Url)
	_, e3 := connect("not-a-url", CONNECT_DEFAULT, context.allocator)
	testing.expect_value(t, e3, Error.Bad_Url)
	_, e4 := connect("ws://127.0.0.1:1/socket", CONNECT_DEFAULT, context.allocator)
	testing.expect(t, e4 == .Transport, "refused ws port is transport error")
}
