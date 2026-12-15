package ws_server

import "base:runtime"
import "core:fmt"
import "core:net"
import "core:testing"
import "core:thread"
import chan "core:sync/chan"
import loop "onaz:net/loop"
import wc "onaz:net/ws/codec"
import bws "onaz:net/ws"

// ---------------- backpressure drop / close ----------------

BP_State :: struct {
	l:             ^loop.Loop,
	srv:           ^Server,
	srv_conn:      ^Conn,
	cli_alive:     bool,
	done:          bool,
	big:           []u8,
	first_res:     Send_Result,
	second_res:    Send_Result,
	second_err:    Error,
	cli_big_len:   int,
	cli_big_ok:    bool,
	cli_close_code: u16,
	srv_close_code: u16,
	close_variant: bool,
}

bp_srv_open :: proc(ud: rawptr, c: ^Conn) {
	st := cast(^BP_State)ud
	st.srv_conn = c
}

bp_srv_msg :: proc(ud: rawptr, c: ^Conn, kind: Message_Kind, data: []u8) {
	st := cast(^BP_State)ud
	_ = kind
	_ = data
	st.first_res, _ = send_binary(c, st.big)
	st.second_res, st.second_err = send_text(c, "x")
	if !st.close_variant {
		st.done = true
		finish_with(st.l, st.srv, c, nil, false)
	}
}

bp_srv_close :: proc(ud: rawptr, c: ^Conn, code: u16, reason: []u8) {
	st := cast(^BP_State)ud
	st.srv_close_code = code
	_ = c
	_ = reason
	if st.close_variant {
		st.done = true
		finish_with(st.l, st.srv, c, nil, false)
	}
}

bp_cli_open :: proc(ud: rawptr, c: ^Conn) {
	st := cast(^BP_State)ud
	st.cli_alive = true
	_, _ = send_text(c, "flood")
}

bp_cli_msg :: proc(ud: rawptr, c: ^Conn, kind: Message_Kind, data: []u8) {
	st := cast(^BP_State)ud
	if kind == .Binary {
		st.cli_big_len = len(data)
		st.cli_big_ok = len(data) == len(st.big)
		if st.cli_big_ok {
			for b, i in data {
				if b != u8(i % 251) {
					st.cli_big_ok = false
					break
				}
			}
		}
	}
}

bp_cli_close :: proc(ud: rawptr, c: ^Conn, code: u16, reason: []u8) {
	st := cast(^BP_State)ud
	st.cli_close_code = code
	_ = reason
	st.cli_alive = false
}

@(test)
test_backpressure_drop_and_close :: proc(t: ^testing.T) {
	for close_variant in ([2]bool{false, true}) {
		l: loop.Loop
		testing.expect(t, setup_loop(&l), "loop_init")
		st: BP_State
		st.l = &l
		st.close_variant = close_variant
		st.big = make([]u8, 8 * 1024 * 1024)
		defer delete(st.big)
		for i in 0 ..< len(st.big) {
			st.big[i] = u8(i % 251)
		}
		srv_opts := Server_Options{
			max_backpressure = 4096,
			close_on_backpressure_limit = close_variant,
			handlers = Handlers{on_open = bp_srv_open, on_message = bp_srv_msg, on_close = bp_srv_close, user_data = &st},
		}
		srv, serr := listen(&l, net.Endpoint{address = net.IP4_Loopback}, srv_opts)
		testing.expect_value(t, serr, Error.None)
		st.srv = srv
		port, _ := server_local_port(srv)
		cli_opts := Client_Options{
			max_backpressure = 4096,
			handlers = Handlers{on_open = bp_cli_open, on_message = bp_cli_msg, on_close = bp_cli_close, user_data = &st},
		}
		cli, cerr := connect(&l, net.Endpoint{address = net.IP4_Loopback, port = port}, "127.0.0.1", "/bp", cli_opts)
		testing.expect_value(t, cerr, Error.None)
		run_until_done(&l, &st.done)
		testing.expect(t, st.done, "backpressure scenario completed")
		testing.expect_value(t, st.first_res, Send_Result.Sent)
		testing.expect_value(t, st.second_res, Send_Result.Dropped)
		testing.expect_value(t, st.second_err, Error.None)
		if close_variant {
			testing.expect_value(t, st.cli_close_code, u16(1013))
			testing.expect_value(t, st.srv_close_code, u16(1013))
			testing.expect_value(t, st.cli_big_len, len(st.big))
			testing.expect(t, st.cli_big_ok, "big payload intact before close")
		}
		run_a_few(&l, 5)
		if st.cli_alive {
			terminate(cli)
			run_a_few(&l, 3)
		}
		server_destroy(srv)
		loop.loop_destroy(&l)
		delete(st.big)
		st.big = nil
	}
}

// ---------------- pub/sub with 1000 subscribers ----------------

Pub_State :: struct {
	l:          ^loop.Loop,
	srv:        ^Server,
	clients:    [1000]^Conn,
	n_clients:  int,
	opened:     int,
	received:   int,
	published:  int,
	done:       bool,
	bytes_ok:   bool,
}

pub_srv_open :: proc(ud: rawptr, c: ^Conn) {
	st := cast(^Pub_State)ud
	st.opened += 1
	_ = subscribe(c, "room")
	if st.opened == 1000 {
		st.published = server_publish(st.srv, "room", "hello-all")
	}
}

pub_cli_msg :: proc(ud: rawptr, c: ^Conn, kind: Message_Kind, data: []u8) {
	st := cast(^Pub_State)ud
	_ = c
	_ = kind
	st.received += 1
	st.bytes_ok = string(data) == "hello-all"
	if st.received == 1000 {
		st.done = true
		for cl in st.clients {
			terminate(cl)
		}
		if st.srv != nil {
			loop.close(st.l, server_socket(st.srv))
		}
	}
}

pub_cli_close :: proc(ud: rawptr, c: ^Conn, code: u16, reason: []u8) {
	_ = c
	_ = code
	_ = reason
}

@(test)
test_pubsub_1000_subscribers :: proc(t: ^testing.T) {
	l: loop.Loop
	testing.expect(t, setup_loop(&l), "loop_init")
	st: Pub_State
	st.l = &l
	st.bytes_ok = true
	srv_opts := Server_Options{
		max_backpressure = 4096,
		handlers = Handlers{on_open = pub_srv_open, user_data = &st},
	}
	srv, serr := listen(&l, net.Endpoint{address = net.IP4_Loopback}, srv_opts)
	testing.expect_value(t, serr, Error.None)
	st.srv = srv
	port, _ := server_local_port(srv)
	cli_opts := Client_Options{
		max_backpressure = 4096,
		handlers = Handlers{on_message = pub_cli_msg, on_close = pub_cli_close, user_data = &st},
	}
	for i in 0 ..< 1000 {
		cli, cerr := connect(&l, net.Endpoint{address = net.IP4_Loopback, port = port}, "127.0.0.1", "/pub", cli_opts)
		testing.expect_value(t, cerr, Error.None)
		st.clients[i] = cli
		st.n_clients += 1
	}
	run_until_done(&l, &st.done)
	testing.expect(t, st.done, "fan-out completed")
	testing.expect_value(t, st.opened, 1000)
	testing.expect_value(t, st.published, 1000)
	testing.expect_value(t, st.received, 1000)
	testing.expect(t, st.bytes_ok, "payload intact")
	run_a_few(&l, 5)
	server_destroy(srv)
	loop.loop_destroy(&l)
}

// ---------------- idle timeout ----------------

Idle_State :: struct {
	l:             ^loop.Loop,
	srv:           ^Server,
	srv_conn:      ^Conn,
	done:          bool,
	cli_close_code: u16,
	srv_close_code: u16,
}

idle_srv_open :: proc(ud: rawptr, c: ^Conn) {
	st := cast(^Idle_State)ud
	st.srv_conn = c
}

idle_srv_close :: proc(ud: rawptr, c: ^Conn, code: u16, reason: []u8) {
	st := cast(^Idle_State)ud
	st.srv_close_code = code
	st.done = true
	loop.close(st.l, server_socket(st.srv))
	_ = c
	_ = reason
}

idle_cli_close :: proc(ud: rawptr, c: ^Conn, code: u16, reason: []u8) {
	st := cast(^Idle_State)ud
	st.cli_close_code = code
	_ = c
	_ = reason
}

@(test)
test_idle_timeout_closes :: proc(t: ^testing.T) {
	l: loop.Loop
	testing.expect(t, setup_loop(&l), "loop_init")
	st: Idle_State
	st.l = &l
	srv_opts := Server_Options{
		idle_timeout_secs = 1,
		handlers = Handlers{on_open = idle_srv_open, on_close = idle_srv_close, user_data = &st},
	}
	srv, serr := listen(&l, net.Endpoint{address = net.IP4_Loopback}, srv_opts)
	testing.expect_value(t, serr, Error.None)
	st.srv = srv
	port, _ := server_local_port(srv)
	cli_opts := Client_Options{
		handlers = Handlers{on_close = idle_cli_close, user_data = &st},
	}
	cli, cerr := connect(&l, net.Endpoint{address = net.IP4_Loopback, port = port}, "127.0.0.1", "/idle", cli_opts)
	testing.expect_value(t, cerr, Error.None)
	// The loop timer sweep ticks every 4 s; idle_secs=1 therefore
	// fires at the next sweep boundary (up to ~4 s).
	for _ in 0 ..< 3000 {
		if st.done {
			break
		}
		_ = loop.loop_run_once(&l, 5)
	}
	testing.expect(t, st.done, "idle timeout fired")
	testing.expect_value(t, st.cli_close_code, u16(1001))
	testing.expect_value(t, st.srv_close_code, u16(1001))
	terminate(cli)
	run_a_few(&l, 3)
	server_destroy(srv)
	loop.loop_destroy(&l)
}

// ---------------- upgrade_socket over a socket pair ----------------

Up_State :: struct {
	l:          ^loop.Loop,
	right_sock: loop.Socket,
	right_open: bool,
	srv_msgs:   int,
	srv_text:   [16]u8,
	srv_text_len: int,
	raw:        [2048]u8,
	raw_len:    int,
	saw_echo:   bool,
}

up_srv_msg :: proc(ud: rawptr, c: ^Conn, kind: Message_Kind, data: []u8) {
	st := cast(^Up_State)ud
	st.srv_msgs += 1
	st.srv_text_len = record_text(st.srv_text[:], data)
	_ = kind
	_, _ = send_text(c, transmute(string)data)
}

// The right-hand context needs the state without going through
// l.user_data (owned by the hub): stash it in a package-level test
// slot set before running the loop. Tests run this scenario
// single-threaded inside one test proc, so a plain var is safe.
up_state: ^Up_State

up_right_open2 :: proc(l: ^loop.Loop, s: loop.Socket) {
	up_state.right_sock = s
	up_state.right_open = true
}

up_right_data :: proc(l: ^loop.Loop, s: loop.Socket, data: []u8) {
	st := up_state
	n := record_text(st.raw[st.raw_len:], data)
	st.raw_len += n
	// Server echo of "hi" is the unmasked frame 81 02 68 69.
	needle := [4]u8{0x81, 0x02, 'h', 'i'}
	for i in 0 ..< st.raw_len {
		if i + 4 <= st.raw_len && st.raw[i] == needle[0] && st.raw[i + 1] == needle[1] && st.raw[i + 2] == needle[2] && st.raw[i + 3] == needle[3] {
			st.saw_echo = true
		}
	}
	_ = l
	_ = s
}

@(test)
test_upgrade_socket_over_pair :: proc(t: ^testing.T) {
	l: loop.Loop
	testing.expect(t, setup_loop(&l), "loop_init")
	st: Up_State
	st.l = &l
	up_state = &st
	defer up_state_nil()
	srv_opts := Server_Options{
		max_backpressure = 4096,
		handlers = Handlers{on_message = up_srv_msg, user_data = &st},
	}
	srv, serr := server_init(&l, srv_opts)
	testing.expect_value(t, serr, Error.None)
	right_ctx := loop.Context{on_open = up_right_open2, on_data = up_right_data}
	a, b, perr := loop.socket_pair(&l, upgrade_context(srv), &right_ctx)
	testing.expect_value(t, perr, loop.Error.None)
	// Wait for the pending server Conn to be allocated by on_open.
	for _ in 0 ..< 200 {
		if conn_from_socket(&l, a) != nil && st.right_open {
			break
		}
		_ = loop.loop_run_once(&l, 2)
	}
	testing.expect(t, conn_from_socket(&l, a) != nil, "pending upgrade conn")
	head := transmute([]u8)string("GET /up HTTP/1.1\r\nHost: 127.0.0.1\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\nSec-WebSocket-Version: 13\r\n\r\n")
	frame_buf: [64]u8
	fn, _ := wc.encode_frame(frame_buf[:], .Text, transmute([]u8)string("hi"), true, true, [4]u8{9, 9, 9, 9})
	stream, smerr := make([]u8, len(head) + fn)
	testing.expect(t, smerr == nil, "stream alloc")
	defer delete(stream)
	copy(stream, head)
	copy(stream[len(head):], frame_buf[:fn])
	uerr := upgrade_socket(&l, a, stream)
	testing.expect_value(t, uerr, Error.None)
	// The frame after the head was fed during the upgrade itself.
	testing.expect_value(t, st.srv_msgs, 1)
	testing.expect_value(t, string(st.srv_text[:st.srv_text_len]), "hi")
	for _ in 0 ..< 200 {
		if st.saw_echo {
			break
		}
		_ = loop.loop_run_once(&l, 2)
	}
	testing.expect(t, st.saw_echo, "echo frame reached the raw peer")
	testing.expect(t, contains_bytes(st.raw[:st.raw_len], "101 Switching Protocols"), "101 written")
	loop.close(&l, a)
	loop.close(&l, b)
	run_a_few(&l, 5)
	server_destroy(srv)
	loop.loop_destroy(&l)
}

up_state_nil :: proc() {
	up_state = nil
}

contains_bytes :: proc(hay: []u8, needle: string) -> bool {
	for i in 0 ..< len(hay) {
		if i + len(needle) <= len(hay) && string(hay[i:i + len(needle)]) == needle {
			return true
		}
	}
	return false
}

// ---------------- blocking client against our server ----------------

Block_State :: struct {
	allocator:  runtime.Allocator,
	l:          ^loop.Loop,
	srv:        ^Server,
	port_chan:  chan.Chan(int),
	srv_msgs:   int,
	last_text:  [64]u8,
	last_text_len: int,
	last_bin_len: int,
	last_bin_ok: bool,
	closed_code: u16,
	stop: bool,
	reason:     [64]u8,
	reason_len: int,
}

block_srv_msg :: proc(ud: rawptr, c: ^Conn, kind: Message_Kind, data: []u8) {
	st := cast(^Block_State)ud
	st.srv_msgs += 1
	if kind == .Text {
		st.last_text_len = record_text(st.last_text[:], data)
		_, _ = send_text(c, transmute(string)data)
	} else {
		st.last_bin_len = len(data)
		st.last_bin_ok = len(data) == 4 && data[0] == 0xde && data[1] == 0xad
		_, _ = send_binary(c, data)
	}
}

block_srv_close :: proc(ud: rawptr, c: ^Conn, code: u16, reason: []u8) {
	st := cast(^Block_State)ud
	st.closed_code = code
	st.reason_len = record_text(st.reason[:], reason)
	loop.close(st.l, server_socket(st.srv))
	_ = c
}

block_thread :: proc(t: ^thread.Thread) {
	st := cast(^Block_State)t.data
	l, _ := new(loop.Loop, st.allocator)
	st.l = l
	_ = loop.loop_init(l, 64, size_of(rawptr), st.allocator)
	srv_opts := Server_Options{
		permessage_deflate = true,
		shared_compressor = true,
		handlers = Handlers{on_message = block_srv_msg, on_close = block_srv_close, user_data = st},
	}
	srv, serr := listen(l, net.Endpoint{address = net.IP4_Loopback}, srv_opts, st.allocator)
	if serr != .None {
		_ = chan.send(st.port_chan, -1)
		loop.loop_destroy(l)
		free(l, st.allocator)
		return
	}
	st.srv = srv
	port, _ := server_local_port(srv)
	_ = chan.send(st.port_chan, port)
	for !st.stop {
		if loop.loop_run_once(l, 20) != .None {
			break
		}
	}
	server_destroy(srv)
	loop.loop_destroy(l)
	free(l, st.allocator)
}

@(test)
test_blocking_client_against_server :: proc(t: ^testing.T) {
	st := new(Block_State, context.allocator)
	testing.expect(t, st != nil, "state alloc")
	defer free(st, context.allocator)
	st.allocator = context.allocator
	st_port_err: runtime.Allocator_Error
	st.port_chan, st_port_err = chan.create(chan.Chan(int), 1, context.allocator)
	testing.expect(t, st_port_err == nil, "chan create")
	defer chan.destroy(st.port_chan)
	th := thread.create(block_thread)
	testing.expect(t, th != nil, "thread create")
	th.data = st
	thread.start(th)
	port_chan_v, _ := chan.recv(st.port_chan)
	port := port_chan_v
	testing.expect(t, port > 0, "server listening")
	url := fmt.aprintf("ws://127.0.0.1:%d/chat", port, allocator = context.allocator)
	defer delete(url, context.allocator)
	conn, cerr := bws.connect(url, bws.Connect_Options{permessage_deflate = true}, context.allocator)
	testing.expect_value(t, cerr, bws.Error.None)
	if cerr == .None {
		testing.expect_value(t, bws.send_text(&conn, "hello-block"), bws.Error.None)
		msg, rerr := bws.recv(&conn, context.allocator)
		testing.expect_value(t, rerr, bws.Error.None)
		testing.expect_value(t, string(msg.data), "hello-block")
		if len(msg.data) > 0 {
			delete(msg.data, context.allocator)
		}
		payload := []u8{0xde, 0xad, 0xbe, 0xef}
		testing.expect_value(t, bws.send_binary(&conn, payload), bws.Error.None)
		msg2, rerr2 := bws.recv(&conn, context.allocator)
		testing.expect_value(t, rerr2, bws.Error.None)
		testing.expect(t, len(msg2.data) == 4 && msg2.data[0] == 0xde, "binary echo")
		if len(msg2.data) > 0 {
			delete(msg2.data, context.allocator)
		}
		testing.expect_value(t, bws.close(&conn, 1000, "bye"), bws.Error.None)
	}
	bws.conn_destroy(&conn)
	st.stop = true
	if st.l != nil {
		_ = loop.loop_wakeup(st.l)
	}
	thread.join(th)
	testing.expect_value(t, st.srv_msgs, 2)
	testing.expect_value(t, string(st.last_text[:st.last_text_len]), "hello-block")
	testing.expect(t, st.last_bin_ok, "binary ok")
	testing.expect_value(t, st.closed_code, u16(1000))
	testing.expect_value(t, string(st.reason[:st.reason_len]), "bye")
	thread.destroy(th)
}