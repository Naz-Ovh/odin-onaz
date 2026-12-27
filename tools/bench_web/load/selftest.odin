package main

import "core:fmt"
import "core:net"
import "core:strings"
import "core:sync"
import "core:thread"
import "core:time"
import io "onaz:net/loop"

// The self-test server is a tiny HTTP and WebSocket echo server on its own
// loop thread of this process, so --self-test needs no other program.

SELF_RESPONSE :: "HTTP/1.1 200 OK\r\nContent-Type: text/plain; charset=utf-8\r\nContent-Length: 13\r\n\r\nHello, World!"
SELF_WS_HEAD :: "HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: s3pPLMBiTxaQ9kYGzzhZRbK+xOo=\r\n\r\n"

// Srv_Mode is what one self-test connection speaks.
Srv_Mode :: enum {
	Http,
	Ws,
}

// Srv_Conn is one self-test connection and its unconsumed bytes.
Srv_Conn :: struct {
	buf:   [dynamic]u8,
	start: int,
	mode:  Srv_Mode,
}

// Srv_Ext is the inline socket extension of the self-test server.
Srv_Ext :: struct {
	idx: int,
}

// Srv_State is the whole self-test server, owned by its thread after start.
Srv_State :: struct {
	loop:      io.Loop,
	ctx:       io.Context,
	post:      io.Post,
	listener:  io.Socket,
	conns:     [64]Srv_Conn,
	next_conn: int,
	port:      int,
	ready:     int,
	failed:    bool,
}

// srv_conn_of returns the connection behind a socket.
@(private)
srv_conn_of :: proc(l: ^io.Loop, s: io.Socket) -> ^Srv_Conn {
	st := cast(^Srv_State)l.user_data
	ext := cast(^Srv_Ext)io.socket_ext(l, s)
	return &st.conns[ext.idx]
}

// find_head_end returns the index of the blank line in buf, or -1.
@(require_results)
find_head_end :: proc(buf: []u8) -> int {
	needle := "\r\n\r\n"
	if len(buf) < len(needle) {
		return -1
	}
	for i in 0 ..= len(buf) - len(needle) {
		if string(buf[i:i + len(needle)]) == needle {
			return i
		}
	}
	return -1
}

// request_body_len reads Content-Length from a request head, or 0.
@(require_results)
request_body_len :: proc(head: string) -> int {
	key := "Content-Length:"
	at := strings.index(head, key)
	if at < 0 {
		return 0
	}
	rest := head[at + len(key):]
	length := 0
	seen := false
	for i in 0 ..< len(rest) {
		digit := int(rest[i]) - '0'
		if digit >= 0 && digit <= 9 {
			length = length * 10 + digit
			seen = true
		} else if seen {
			break
		}
	}
	return length
}

// srv_write writes all of data or closes the socket.
@(private)
srv_write :: proc(l: ^io.Loop, s: io.Socket, data: []u8) {
	n, err := io.write(l, s, data)
	if err != .None || n != len(data) {
		io.close(l, s)
	}
}

// srv_echo_frame parses masked client frames in one chunk and echoes them.
@(private)
srv_process_ws :: proc(l: ^io.Loop, s: io.Socket, c: ^Srv_Conn) {
	for {
		avail := len(c.buf) - c.start
		if avail < 2 {
			return
		}
		data := c.buf[c.start:]
		opcode := data[0] & 0x0f
		if data[1] & 0x80 == 0 {
			io.close(l, s)
			return
		}
		length := int(data[1] & 0x7f)
		header := 2
		if length == 126 {
			if avail < 4 {
				return
			}
			length = int(data[2]) << 8 | int(data[3])
			header = 4
		} else if length == 127 || length > 4096 {
			io.close(l, s)
			return
		}
		total := header + 4 + length
		if avail < total {
			return
		}
		payload: [4096]u8
		mask := data[header:header + 4]
		for i in 0 ..< length {
			payload[i] = data[header + 4 + i] ~ mask[i % 4]
		}
		c.start += total
		if opcode == 8 {
			io.close(l, s)
			return
		}
		if opcode != 1 && opcode != 2 && opcode != 9 {
			io.close(l, s)
			return
		}
		out_opcode: u8 = opcode
		if opcode == 9 {
			out_opcode = 10
		}
		frame: [4104]u8
		n := 0
		frame[n] = 0x80 | out_opcode
		n += 1
		if length < 126 {
			frame[n] = u8(length)
			n += 1
		} else {
			frame[n] = 126
			frame[n + 1] = u8(length >> 8)
			frame[n + 2] = u8(length & 0xff)
			n += 3
		}
		copy(frame[n:], payload[:length])
		n += length
		srv_write(l, s, frame[:n])
	}
}

// srv_process answers every complete request already buffered.
@(private)
srv_process :: proc(l: ^io.Loop, s: io.Socket, c: ^Srv_Conn) {
	for {
		if c.mode == .Ws {
			srv_process_ws(l, s, c)
			return
		}
		end := find_head_end(c.buf[c.start:])
		if end < 0 {
			return
		}
		head := string(c.buf[c.start:c.start + end])
		if strings.contains(head, "Upgrade: websocket") {
			srv_write(l, s, transmute([]u8)string(SELF_WS_HEAD))
			c.start += end + 4
			c.mode = .Ws
			srv_process_ws(l, s, c)
			return
		}
		total := end + 4 + request_body_len(head)
		if len(c.buf) - c.start < total {
			return
		}
		c.start += total
		srv_write(l, s, transmute([]u8)string(SELF_RESPONSE))
		if c.start == len(c.buf) {
			clear(&c.buf)
			c.start = 0
		}
	}
}

// srv_open assigns the next connection slot.
@(private)
srv_open :: proc(l: ^io.Loop, s: io.Socket) {
	st := cast(^Srv_State)l.user_data
	if st.next_conn >= len(st.conns) {
		io.close(l, s)
		return
	}
	ext := cast(^Srv_Ext)io.socket_ext(l, s)
	ext.idx = st.next_conn
	st.next_conn += 1
}

// srv_data buffers bytes and answers complete requests.
@(private)
srv_data :: proc(l: ^io.Loop, s: io.Socket, data: []u8) {
	c := srv_conn_of(l, s)
	if _, err := append(&c.buf, ..data); err != nil {
		io.close(l, s)
		return
	}
	srv_process(l, s, c)
}

// srv_stop_post ends the server loop from any thread.
srv_stop_post :: proc(l: ^io.Loop, p: ^io.Post) {
	_ = p
	io.loop_stop(l)
}

// srv_run is the self-test server thread: listen, serve, then destroy.
srv_run :: proc(data: rawptr) {
	st := cast(^Srv_State)data
	if err := io.loop_init(&st.loop, 128, size_of(Srv_Ext)); err != .None {
		st.failed = true
		sync.atomic_store(&st.ready, 1)
		return
	}
	defer io.loop_destroy(&st.loop)
	st.loop.user_data = st
	st.ctx = io.Context{
		ext_size = size_of(Srv_Ext),
		max_backpressure = 1 << 20,
		on_open = srv_open,
		on_data = srv_data,
	}
	ep := net.Endpoint{address = net.IP4_Loopback, port = 0}
	listener, err := io.listen(&st.loop, &st.ctx, ep)
	if err != .None {
		st.failed = true
		sync.atomic_store(&st.ready, 1)
		return
	}
	st.listener = listener
	port, perr := io.local_port(&st.loop, listener)
	if perr != .None || port == 0 {
		st.failed = true
		sync.atomic_store(&st.ready, 1)
		return
	}
	st.port = port
	sync.atomic_store(&st.ready, 1)
	_ = io.loop_run(&st.loop)
}

// self_case runs one short driver run against the self-test server.
@(require_results)
self_case :: proc(port: int, ws: bool, depth, loops: int) -> bool {
	o := Options{
		host = "127.0.0.1",
		port = port,
		connections = 2,
		depth = depth,
		loops = loops,
		seconds = 0.25,
		warmup_seconds = 0.1,
		grace_seconds = 1,
		method = "GET",
		path = ws ? "/ws" : "/",
		expect_status = 200,
		expect_len = ws ? 125 : 13,
		expect_body = "Hello, World!",
		has_expect_body = !ws,
		expect_content_type = ws ? "" : "text/plain; charset=utf-8",
		ws = ws,
		ws_payload_len = 125,
	}
	d: Driver
	if !setup_driver(&d, o) {
		return false
	}
	defer free_driver(&d)
	requests, wrong, missing, started := run_driver(&d)
	return started && requests > 0 && wrong == 0 && missing == 0
}

// run_self_test starts the tiny server in a thread and loads it three ways.
run_self_test :: proc() -> bool {
	st := new(Srv_State)
	if st == nil {
		fmt.eprintln("self-test: out of memory")
		return false
	}
	defer {
		for i in 0 ..< st.next_conn {
			if len(st.conns[i].buf) > 0 {
				delete(st.conns[i].buf)
			}
		}
		free(st)
	}
	st.post = io.Post{run = srv_stop_post, data = st}
	worker := thread.create_and_start_with_data(st, srv_run)
	if worker == nil {
		fmt.eprintln("self-test: cannot start the server thread")
		return false
	}
	started_at := time.tick_now()
	for sync.atomic_load(&st.ready) == 0 {
		if time.tick_diff(started_at, time.tick_now()) > 5 * time.Second {
			fmt.eprintln("self-test: server did not start")
			thread.join(worker)
			thread.destroy(worker)
			return false
		}
		time.sleep(time.Millisecond)
	}
	ok := !st.failed && st.port > 0
	if ok {
		ok = self_case(st.port, false, 1, 1)
	}
	if ok {
		ok = self_case(st.port, false, 16, 2)
	}
	if ok {
		ok = self_case(st.port, true, 4, 1)
	}
	_ = io.loop_post(&st.loop, &st.post)
	thread.join(worker)
	thread.destroy(worker)
	if !ok {
		fmt.eprintln("self-test: FAILED")
		return false
	}
	fmt.println("self-test ok")
	return true
}
