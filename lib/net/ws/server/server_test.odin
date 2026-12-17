package ws_server

import "core:net"
import "core:testing"
import loop "onaz:net/loop"
import wc "onaz:net/ws/codec"

// ---------------- shared harness ----------------

setup_loop :: proc(l: ^loop.Loop) -> bool {
	return loop.loop_init(l, 4096, size_of(rawptr)) == .None
}

run_until_done :: proc(l: ^loop.Loop, done: ^bool) {
	for _ in 0 ..< 400 {
		if done^ {
			break
		}
		_ = loop.loop_run_once(l, 5)
	}
}

run_a_few :: proc(l: ^loop.Loop, n: int) {
	for _ in 0 ..< n {
		_ = loop.loop_run_once(l, 1)
	}
}

record_text :: proc(buf: []u8, data: []u8) -> int {
	n := min(len(buf), len(data))
	copy(buf, data[:n])
	return n
}

finish_with :: proc(l: ^loop.Loop, srv: ^Server, srv_conn: ^Conn, cli: ^Conn, cli_alive: bool) {
	if srv != nil {
		loop.close(l, server_socket(srv))
	}
	if srv_conn != nil {
		terminate(srv_conn)
	}
	if cli_alive {
		terminate(cli)
	}
}

// ---------------- echo (text+binary, deflate on/off) ----------------

Echo_State :: struct {
	l:        ^loop.Loop,
	srv:      ^Server,
	cli:      ^Conn,
	srv_conn: ^Conn,
	cli_alive: bool,
	done:     bool,
	text_len: int,
	text_buf: [64]u8,
	bin_len:  int,
	bin_ok:   bool,
	srv_msgs: int,
	echo_buffered: int,
	echo_queued:   int,
}

echo_srv_open :: proc(ud: rawptr, c: ^Conn) {
	st := cast(^Echo_State)ud
	st.srv_conn = c
}

echo_srv_msg :: proc(ud: rawptr, c: ^Conn, kind: Message_Kind, data: []u8) {
	st := cast(^Echo_State)ud
	st.srv_msgs += 1
	if kind == .Text {
		_, _ = send_text(c, transmute(string)data)
		// buffered_amount must equal the loop's queued bytes exactly (no
		// package overflow here). The loop may send the first write inside
		// on_data directly, so the queued amount can be 0.
		st.echo_buffered = buffered_amount(c)
		st.echo_queued = loop.queued_bytes(c.loop_ptr, conn_socket(c))
	} else {
		_, _ = send_binary(c, data)
	}
}

echo_cli_msg :: proc(ud: rawptr, c: ^Conn, kind: Message_Kind, data: []u8) {
	st := cast(^Echo_State)ud
	if kind == .Text {
		st.text_len = record_text(st.text_buf[:], data)
	} else {
		st.bin_len = len(data)
		st.bin_ok = len(data) == 300
		for b, i in data {
			if b != u8(i % 251) {
				st.bin_ok = false
				break
			}
		}
	}
	if st.text_len == 5 && st.bin_len == 300 {
		st.done = true
		finish_with(st.l, st.srv, st.srv_conn, c, true)
	}
}

echo_cli_open :: proc(ud: rawptr, c: ^Conn) {
	st := cast(^Echo_State)ud
	st.cli = c
	cli_alive_mark(c, st)
	_, _ = send_text(c, "hello")
	payload: [300]u8
	for i in 0 ..< len(payload) {
		payload[i] = u8(i % 251)
	}
	_, _ = send_binary(c, payload[:])
}

echo_cli_close :: proc(ud: rawptr, c: ^Conn, code: u16, reason: []u8) {
	st := cast(^Echo_State)ud
	_ = code
	_ = reason
	st.cli_alive = false
}

// cli_alive_mark is a tiny indirection so the open handler can set
// the alive flag without exposing Conn fields in the test.
cli_alive_mark :: proc(c: ^Conn, st: ^Echo_State) {
	st.cli_alive = true
	st.cli = c
}

@(test)
test_echo_text_binary_deflate_variants :: proc(t: ^testing.T) {
	for deflate in ([2]bool{false, true}) {
		l: loop.Loop
		testing.expect(t, setup_loop(&l), "loop_init")
		st: Echo_State
		st.l = &l
		srv_opts := Server_Options{
			permessage_deflate = deflate,
			shared_compressor = deflate,
			handlers = Handlers{on_open = echo_srv_open, on_message = echo_srv_msg, user_data = &st},
		}
		srv, serr := listen(&l, net.Endpoint{address = net.IP4_Loopback}, srv_opts)
		testing.expect_value(t, serr, Error.None)
		st.srv = srv
		port, perr := server_local_port(srv)
		testing.expect_value(t, perr, Error.None)
		cli_opts := Client_Options{
			permessage_deflate = deflate,
			handlers = Handlers{on_open = echo_cli_open, on_message = echo_cli_msg, on_close = echo_cli_close, user_data = &st},
		}
		cli, cerr := connect(&l, net.Endpoint{address = net.IP4_Loopback, port = port}, "127.0.0.1", "/echo", cli_opts)
		testing.expect_value(t, cerr, Error.None)
		st.cli = cli
		st.cli_alive = true
		run_until_done(&l, &st.done)
		testing.expect(t, st.done, "echo completed")
		testing.expect_value(t, st.text_len, 5)
		testing.expect_value(t, string(st.text_buf[:st.text_len]), "hello")
		testing.expect(t, st.bin_ok, "binary echo intact")
		testing.expect_value(t, st.echo_buffered, st.echo_queued)
		testing.expect(t, st.echo_buffered >= 0, "buffered amount not negative")
		if st.cli_alive {
			terminate(cli)
		}
		server_destroy(srv)
		loop.loop_destroy(&l)
	}
}

// ---------------- fragmented messages ----------------

Frag_State :: struct {
	l:         ^loop.Loop,
	srv:       ^Server,
	srv_conn:  ^Conn,
	cli_alive: bool,
	done:      bool,
	text_len:  int,
	text_buf:  [64]u8,
	srv_text_len: int,
	srv_text_buf: [64]u8,
}

frag_srv_msg :: proc(ud: rawptr, c: ^Conn, kind: Message_Kind, data: []u8) {
	st := cast(^Frag_State)ud
	st.srv_text_len = record_text(st.srv_text_buf[:], data)
	// Echo fragmented: "H\xe2" then "\x82\xacllo" (split mid-codepoint).
	_, _ = send_fragment(c, .Text, data[:2], false)
	_, _ = send_fragment(c, .Text, data[2:], true)
	_ = kind
}

frag_cli_open :: proc(ud: rawptr, c: ^Conn) {
	st := cast(^Frag_State)ud
	st.cli_alive = true
	part1 := transmute([]u8)string("H\xe2\x82")
	part2 := transmute([]u8)string("\xacllo")
	_, _ = send_fragment(c, .Text, part1, false)
	_, _ = send_fragment(c, .Text, part2, true)
}

frag_cli_msg :: proc(ud: rawptr, c: ^Conn, kind: Message_Kind, data: []u8) {
	st := cast(^Frag_State)ud
	_ = kind
	st.text_len = record_text(st.text_buf[:], data)
	st.done = true
	finish_with(st.l, st.srv, nil, c, true)
}

frag_cli_close :: proc(ud: rawptr, c: ^Conn, code: u16, reason: []u8) {
	st := cast(^Frag_State)ud
	_ = code
	_ = reason
	st.cli_alive = false
}

@(test)
test_fragmented_messages :: proc(t: ^testing.T) {
	l: loop.Loop
	testing.expect(t, setup_loop(&l), "loop_init")
	st: Frag_State
	st.l = &l
	srv_opts := Server_Options{
		handlers = Handlers{on_message = frag_srv_msg, user_data = &st},
	}
	srv, serr := listen(&l, net.Endpoint{address = net.IP4_Loopback}, srv_opts)
	testing.expect_value(t, serr, Error.None)
	st.srv = srv
	port, _ := server_local_port(srv)
	cli_opts := Client_Options{
		handlers = Handlers{on_open = frag_cli_open, on_message = frag_cli_msg, on_close = frag_cli_close, user_data = &st},
	}
	cli, cerr := connect(&l, net.Endpoint{address = net.IP4_Loopback, port = port}, "127.0.0.1", "/frag", cli_opts)
	testing.expect_value(t, cerr, Error.None)
	run_until_done(&l, &st.done)
	testing.expect(t, st.done, "fragmented echo completed")
	testing.expect_value(t, string(st.srv_text_buf[:st.srv_text_len]), "H\u20acllo")
	testing.expect_value(t, string(st.text_buf[:st.text_len]), "H\u20acllo")
	if st.cli_alive {
		terminate(cli)
	}
	server_destroy(srv)
	loop.loop_destroy(&l)
}

// ---------------- ping/pong ----------------

Ping_State :: struct {
	l:         ^loop.Loop,
	srv:       ^Server,
	srv_conn:  ^Conn,
	cli_alive: bool,
	done:      bool,
	cli_pong_len: int,
	cli_pong_buf: [16]u8,
	srv_pong_len: int,
	srv_pong_buf: [16]u8,
	pinged_srv: bool,
}

ping_srv_open :: proc(ud: rawptr, c: ^Conn) {
	st := cast(^Ping_State)ud
	st.srv_conn = c
}

ping_srv_msg :: proc(ud: rawptr, c: ^Conn, kind: Message_Kind, data: []u8) {
	st := cast(^Ping_State)ud
	_ = kind
	_, _ = send_ping(c, transmute([]u8)string("srv"))
	st.pinged_srv = true
}

ping_check_done :: proc(st: ^Ping_State) {
	if st.cli_pong_len == 2 && string(st.cli_pong_buf[:2]) == "hi" && st.srv_pong_len == 3 && string(st.srv_pong_buf[:3]) == "srv" {
		st.done = true
		finish_with(st.l, st.srv, st.srv_conn, nil, false)
	}
}

ping_srv_pong :: proc(ud: rawptr, c: ^Conn, data: []u8) {
	st := cast(^Ping_State)ud
	st.srv_pong_len = record_text(st.srv_pong_buf[:], data)
	_ = c
	ping_check_done(st)
}

ping_cli_open :: proc(ud: rawptr, c: ^Conn) {
	st := cast(^Ping_State)ud
	st.cli_alive = true
	_, _ = send_ping(c, transmute([]u8)string("hi"))
	_, _ = send_text(c, "go")
}

ping_cli_pong :: proc(ud: rawptr, c: ^Conn, data: []u8) {
	st := cast(^Ping_State)ud
	st.cli_pong_len = record_text(st.cli_pong_buf[:], data)
	_ = c
	ping_check_done(st)
}

ping_cli_close :: proc(ud: rawptr, c: ^Conn, code: u16, reason: []u8) {
	st := cast(^Ping_State)ud
	_ = code
	_ = reason
	st.cli_alive = false
}

@(test)
test_ping_pong_both_ways :: proc(t: ^testing.T) {
	l: loop.Loop
	testing.expect(t, setup_loop(&l), "loop_init")
	st: Ping_State
	st.l = &l
	srv_opts := Server_Options{
		handlers = Handlers{on_open = ping_srv_open, on_message = ping_srv_msg, on_pong = ping_srv_pong, user_data = &st},
	}
	srv, serr := listen(&l, net.Endpoint{address = net.IP4_Loopback}, srv_opts)
	testing.expect_value(t, serr, Error.None)
	st.srv = srv
	port, _ := server_local_port(srv)
	cli_opts := Client_Options{
		handlers = Handlers{on_open = ping_cli_open, on_pong = ping_cli_pong, on_close = ping_cli_close, user_data = &st},
	}
	cli, cerr := connect(&l, net.Endpoint{address = net.IP4_Loopback, port = port}, "127.0.0.1", "/ping", cli_opts)
	testing.expect_value(t, cerr, Error.None)
	// The done flag is set from the client pong; the server pong
	// ("srv") races it, so also wait briefly after done for the
	// server record before asserting.
	run_until_done(&l, &st.done)
	run_a_few(&l, 20)
	testing.expect(t, st.done, "client received pong")
	testing.expect_value(t, string(st.cli_pong_buf[:st.cli_pong_len]), "hi")
	testing.expect_value(t, string(st.srv_pong_buf[:st.srv_pong_len]), "srv")
	if st.cli_alive {
		terminate(cli)
	}
	server_destroy(srv)
	loop.loop_destroy(&l)
}

// ---------------- close handshake both ways ----------------

Close_State :: struct {
	l:             ^loop.Loop,
	srv:           ^Server,
	srv_conn:      ^Conn,
	cli_alive:     bool,
	done:          bool,
	srv_close_code: u16,
	srv_reason_len: int,
	srv_reason_buf: [32]u8,
	cli_close_code: u16,
	cli_sock: loop.Socket,
	server_initiates: bool,
}

close_srv_open_maybe_end :: proc(ud: rawptr, c: ^Conn) {
	st := cast(^Close_State)ud
	st.srv_conn = c
	if st.server_initiates {
		_ = end(c, 1001, "going away")
	}
}

close_srv_close :: proc(ud: rawptr, c: ^Conn, code: u16, reason: []u8) {
	st := cast(^Close_State)ud
	st.srv_close_code = code
	st.srv_reason_len = record_text(st.srv_reason_buf[:], reason)
	_ = c
	if st.server_initiates {
		st.done = true
		finish_with(st.l, st.srv, c, nil, false)
	}
}

close_cli_open_maybe_end :: proc(ud: rawptr, c: ^Conn) {
	st := cast(^Close_State)ud
	st.cli_alive = true
	if !st.server_initiates {
		_ = end(c, 1000, "bye")
	}
}

close_cli_close :: proc(ud: rawptr, c: ^Conn, code: u16, reason: []u8) {
	st := cast(^Close_State)ud
	st.cli_close_code = code
	_ = reason
	st.cli_alive = false
	if !st.server_initiates {
		st.done = true
		finish_with(st.l, st.srv, st.srv_conn, c, false)
	}
}

@(test)
test_close_handshake_both_ways :: proc(t: ^testing.T) {
	for server_initiates in ([2]bool{false, true}) {
		l: loop.Loop
		testing.expect(t, setup_loop(&l), "loop_init")
		st: Close_State
		st.l = &l
		st.server_initiates = server_initiates
		srv_opts := Server_Options{
			handlers = Handlers{on_open = close_srv_open_maybe_end, on_close = close_srv_close, user_data = &st},
		}
		srv, serr := listen(&l, net.Endpoint{address = net.IP4_Loopback}, srv_opts)
		testing.expect_value(t, serr, Error.None)
		st.srv = srv
		port, _ := server_local_port(srv)
		cli_opts := Client_Options{
			handlers = Handlers{on_open = close_cli_open_maybe_end, on_close = close_cli_close, user_data = &st},
		}
		cli, cerr := connect(&l, net.Endpoint{address = net.IP4_Loopback, port = port}, "127.0.0.1", "/close", cli_opts)
		testing.expect_value(t, cerr, Error.None)
		st.cli_sock = conn_socket(cli)
		run_until_done(&l, &st.done)
		// Let the FIN exchange finish closing both sockets (the
		// done flag fires at Close-frame time, before that), then
		// close any remainder by handle (generation-checked).
		run_a_few(&l, 10)
		loop.close(&l, st.cli_sock)
		run_a_few(&l, 5)
		if !server_initiates {
			testing.expect_value(t, st.srv_close_code, u16(1000))
			testing.expect_value(t, string(st.srv_reason_buf[:st.srv_reason_len]), "bye")
			testing.expect_value(t, st.cli_close_code, u16(1000))
		} else {
			testing.expect_value(t, st.cli_close_code, u16(1001))
			testing.expect_value(t, st.srv_close_code, u16(1001))
		}
		testing.expect(t, st.done, "close completed")
		if st.cli_alive {
			terminate(cli)
		}
		server_destroy(srv)
		loop.loop_destroy(&l)
	}
}

// ---------------- oversized (1009) and invalid UTF-8 (1007) ----------------

Fail_State :: struct {
	l:             ^loop.Loop,
	srv:           ^Server,
	srv_conn:      ^Conn,
	cli_alive:     bool,
	done:          bool,
	srv_close_code: u16,
	cli_close_code: u16,
	mode:          int, // 0 = oversized, 1 = invalid utf8
}

fail_srv_open :: proc(ud: rawptr, c: ^Conn) {
	st := cast(^Fail_State)ud
	st.srv_conn = c
}

fail_srv_close :: proc(ud: rawptr, c: ^Conn, code: u16, reason: []u8) {
	st := cast(^Fail_State)ud
	st.srv_close_code = code
	_ = c
	_ = reason
}

fail_cli_open :: proc(ud: rawptr, c: ^Conn) {
	st := cast(^Fail_State)ud
	st.cli_alive = true
	if st.mode == 0 {
		big := transmute([]u8)string("aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa")
		_, _ = send_text(c, transmute(string)big)
	} else {
		buf: [32]u8
		payload := []u8{0xff, 0xfe}
		n, _ := wc.encode_frame(buf[:], .Text, payload, true, true, [4]u8{1, 2, 3, 4})
		_ = raw_write(c, buf[:n])
	}
}

fail_cli_close :: proc(ud: rawptr, c: ^Conn, code: u16, reason: []u8) {
	st := cast(^Fail_State)ud
	st.cli_close_code = code
	_ = reason
	st.cli_alive = false
	st.done = true
	finish_with(st.l, st.srv, st.srv_conn, c, false)
}

@(test)
test_oversized_and_invalid_utf8_close_codes :: proc(t: ^testing.T) {
	for mode in 0 ..< 2 {
		l: loop.Loop
		testing.expect(t, setup_loop(&l), "loop_init")
		st: Fail_State
		st.l = &l
		st.mode = mode
		max_payload := 16
		srv_opts := Server_Options{
			max_payload = max_payload,
			handlers = Handlers{on_open = fail_srv_open, on_close = fail_srv_close, user_data = &st},
		}
		srv, serr := listen(&l, net.Endpoint{address = net.IP4_Loopback}, srv_opts)
		testing.expect_value(t, serr, Error.None)
		st.srv = srv
		port, _ := server_local_port(srv)
		cli_opts := Client_Options{
			handlers = Handlers{on_open = fail_cli_open, on_close = fail_cli_close, user_data = &st},
		}
		cli, cerr := connect(&l, net.Endpoint{address = net.IP4_Loopback, port = port}, "127.0.0.1", "/fail", cli_opts)
		testing.expect_value(t, cerr, Error.None)
		run_until_done(&l, &st.done)
		want: u16 = 1009 if mode == 0 else 1007
		testing.expect_value(t, st.srv_close_code, want)
		testing.expect_value(t, st.cli_close_code, want)
		if st.cli_alive {
			terminate(cli)
		}
		server_destroy(srv)
		loop.loop_destroy(&l)
	}
}