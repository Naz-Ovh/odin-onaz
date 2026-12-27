package ws_server

// Test harness for adopt: one thread runs an HTTP server and a WebSocket server on one loop,
// the tests talk to it over real sockets.

import "base:runtime"
import "core:fmt"
import "core:net"
import "core:strings"
import "core:sync"
import "core:testing"
import "core:thread"
import "core:time"
import hs "onaz:net/http/server"
import loop "onaz:net/loop"
import wc "onaz:net/ws/codec"

KEY :: "dGhlIHNhbXBsZSBub25jZQ=="
ACCEPT :: "s3pPLMBiTxaQ9kYGzzhZRbK+xOo="
SERVER_PROTOCOLS := [?]string{"v1", "v2"}

// Mix is the server side of a test: both servers, counters and the adopt verdicts.
Mix :: struct {
	http:        hs.Server,
	ws:          ^Server,
	port:        int,
	ready:       int,
	err:         loop.Error,
	thread:      ^thread.Thread,
	done:        sync.Sema,
	opens:       int,
	closes:      int,
	last_code:   int,
	bad_user:    int, // on_open saw a Conn.user_data that was not the route's.
	adopt_err:   int, // The Error of the last adopt, as an int.
	shared_released: int, // Shared publish frames released by the server.
	capacity:    int,
	idle_secs:   int,
	deflate:     bool,
	ws_allocator: runtime.Allocator, // The WebSocket server's allocator; zero means the default.
}

ROUTE_TAG: u8

echo_handlers :: proc(m: ^Mix) -> Handlers {
	return Handlers{on_open = mix_open, on_message = mix_message, on_close = mix_close, user_data = m}
}

// Shared_Pub_Bufs holds frames of one shared publish until the server releases them.
Shared_Pub_Bufs :: struct {
	mix:        ^Mix,
	allocator:  runtime.Allocator,
	plain:      []u8,
	compressed: []u8,
}

// shared_pub_release frees the frames and counts the release.
shared_pub_release :: proc(data: rawptr) {
	b := cast(^Shared_Pub_Bufs)data
	if b == nil {
		return
	}
	if b.mix != nil {
		sync.atomic_add(&b.mix.shared_released, 1)
	}
	allocator := b.allocator
	if len(b.plain) > 0 {
		delete(b.plain, allocator)
	}
	if len(b.compressed) > 0 {
		delete(b.compressed, allocator)
	}
	free(b, allocator)
}

// encode_shared_frame encodes one server frame (compressed when payload is given compressed bytes).
encode_shared_frame :: proc(kind: Message_Kind, payload: []u8, compressed: bool, allocator: runtime.Allocator) -> []u8 {
	opcode := wc.Opcode.Text if kind == .Text else wc.Opcode.Binary
	hlen := wc.header_len_of(len(payload), false)
	frame, _ := make([]u8, hlen + len(payload), allocator)
	_, _ = wc.encode_message_header(frame, opcode, len(payload), true, compressed, {}, false)
	copy(frame[hlen:], payload)
	return frame
}

// publish_shared_text publishes msg with server_publish_shared, building both forms once.
publish_shared_text :: proc(m: ^Mix, topic: string, msg: string) -> int {
	allocator := context.allocator
	b, berr := new(Shared_Pub_Bufs, allocator)
	if berr != nil || b == nil {
		return 0
	}
	b.mix = m
	b.allocator = allocator
	b.plain = encode_shared_frame(.Text, transmute([]u8)msg, false, allocator)
	if m.deflate {
		if comp, cerr := wc.compress_permessage(transmute([]u8)msg); cerr == .None {
			b.compressed = encode_shared_frame(.Text, comp, true, allocator)
			delete(comp)
		}
	}
	queued, taken := server_publish_shared(m.ws, topic, .Text, b.plain, b.compressed, nil, shared_pub_release, rawptr(b))
	if !taken {
		shared_pub_release(rawptr(b))
		return 0
	}
	return queued
}

mix_open :: proc(ud: rawptr, c: ^Conn) {
	m := cast(^Mix)ud
	if c.user_data != rawptr(&ROUTE_TAG) {
		sync.atomic_add(&m.bad_user, 1)
	}
	sync.atomic_add(&m.opens, 1)
}

mix_message :: proc(ud: rawptr, c: ^Conn, kind: Message_Kind, data: []u8) {
	if len(data) >= 4 && string(data[:4]) == "say:" {
		_ = publish(c, "room", string(data[4:]))
		return
	}
	_, _ = send_text(c, string(data))
}

mix_close :: proc(ud: rawptr, c: ^Conn, code: u16, reason: []u8) {
	m := cast(^Mix)ud
	sync.atomic_store(&m.last_code, int(code))
	sync.atomic_add(&m.closes, 1)
}

room_open :: proc(ud: rawptr, c: ^Conn) {
	mix_open(ud, c)
	_ = subscribe(c, "room")
}

close_in_open :: proc(ud: rawptr, c: ^Conn) {
	terminate(c)
}

// upgrade_with decides, takes the connection over and adopts it. It answers by itself when it cannot.
upgrade_with :: proc(m: ^Mix, req: ^hs.Request, opts: Adopt_Options) {
	switch request_check(req.headers, req.method, req.minor_version) {
	case .Ok:
	case .Not_Upgrade:
		_ = hs.response_send(req.resp, 200, transmute([]u8)string("plain"))
		return
	case .Bad:
		_ = hs.response_send(req.resp, 400, nil)
		return
	case .Wrong_Version:
		_ = hs.response_send(req.resp, 426, nil)
		return
	}
	sock, rest, ok := hs.response_take_over(req.resp, upgrade_context(m.ws))
	if !ok {
		_ = hs.response_send(req.resp, 500, nil)
		return
	}
	_, err := adopt(m.ws, sock, req.headers, rest, opts)
	sync.atomic_store(&m.adopt_err, int(err))
}

mix_request :: proc(srv: ^hs.Server, req: ^hs.Request) {
	m := cast(^Mix)req.user_data
	tag := rawptr(&ROUTE_TAG)
	switch req.path {
	case "/ws/echo":
		upgrade_with(m, req, Adopt_Options{handlers = echo_handlers(m), user_data = tag})
	case "/ws/default":
		upgrade_with(m, req, Adopt_Options{user_data = tag})
	case "/ws/room":
		h := echo_handlers(m)
		h.on_open = room_open
		upgrade_with(m, req, Adopt_Options{handlers = h, user_data = tag})
	case "/ws/proto":
		extra := [?]Header{{"X-Route", "proto"}}
		upgrade_with(m, req, Adopt_Options{
			handlers = echo_handlers(m), user_data = tag, protocol = "v2", extra_headers = extra[:], max_payload = 16,
		})
	case "/ws/closing":
		h := echo_handlers(m)
		h.on_open = close_in_open
		upgrade_with(m, req, Adopt_Options{handlers = h, user_data = tag})
	case "/ws/deflate":
		upgrade_with(m, req, Adopt_Options{handlers = echo_handlers(m), user_data = tag, permessage_deflate = true})
	case "/ws/nodeflate":
		upgrade_with(m, req, Adopt_Options{handlers = echo_handlers(m), user_data = tag, permessage_deflate = false})
	case "/ws/refuse":
		_ = hs.response_send(req.resp, 403, transmute([]u8)string("no"))
	case "/publish":
		n := publish_shared_text(m, "room", "from-http")
		_ = hs.response_send(req.resp, 200, transmute([]u8)fmt.tprintf("%d", n))
	case "/count":
		body := fmt.tprintf("http=%d ws=%d", hs.server_connection_count(srv), len(m.ws.clients))
		_ = hs.response_send(req.resp, 200, transmute([]u8)body)
	case "/slot":
		_, stride, total := loop.storage_bytes(&srv.lp)
		_ = hs.response_send(req.resp, 200, transmute([]u8)fmt.tprintf("%d %d", stride, total))
	case "/close-all":
		close_all(m.ws, 1001, "going away")
		_ = hs.response_send(req.resp, 200, transmute([]u8)string("closing"))
	case:
		_ = hs.response_send(req.resp, 200, transmute([]u8)string("hello"))
	}
}

mix_worker :: proc(data: rawptr) {
	m := cast(^Mix)data
	opts := hs.Server_Options{
		capacity = m.capacity if m.capacity > 0 else 1024,
		handler = hs.Handler{user_data = m, on_request = mix_request},
		idle_timeout_seconds = m.idle_secs,
	}
	m.err = hs.server_init(&m.http, opts)
	if m.err == .None {
		sopts := Server_Options{
			subprotocols = SERVER_PROTOCOLS[:],
			close_timeout_secs = 1,
			permessage_deflate = m.deflate,
			shared_compressor = m.deflate,
		}
		allocator := m.ws_allocator
		if allocator.procedure == nil {
			allocator = context.allocator
		}
		srv, serr := server_init(hs.server_loop(&m.http), sopts, allocator)
		if serr != .None {
			m.err = .System
		}
		m.ws = srv
	}
	if m.err == .None {
		m.err = hs.server_listen(&m.http, net.Endpoint{address = net.IP4_Loopback, port = 0})
	}
	if m.err == .None {
		port, perr := hs.server_local_port(&m.http)
		m.err = perr
		m.port = port
	}
	sync.atomic_store(&m.ready, 1)
	if m.err == .None {
		m.err = hs.server_run(&m.http)
	}
	server_destroy(m.ws)
	hs.server_destroy(&m.http)
	sync.sema_post(&m.done)
}

start_mix :: proc(t: ^testing.T, m: ^Mix) -> bool {
	m.thread = thread.create_and_start_with_data(rawptr(m), mix_worker)
	start := time.tick_now()
	for sync.atomic_load(&m.ready) == 0 {
		if time.tick_diff(start, time.tick_now()) > 5 * time.Second {
			testing.expect(t, false, "server did not become ready")
			return false
		}
		time.sleep(time.Millisecond)
	}
	if m.err != .None {
		testing.expectf(t, false, "server setup failed: %v", m.err)
		thread.join(m.thread)
		thread.destroy(m.thread)
		m.thread = nil
		return false
	}
	return true
}

// stop_mix ends the loop (a no-op when it ended already) and joins the thread.
stop_mix :: proc(m: ^Mix) {
	if m.thread == nil {
		return
	}
	_ = hs.server_stop(&m.http)
	thread.join(m.thread)
	thread.destroy(m.thread)
	m.thread = nil
}

// stop_mix_ended joins the thread of a loop that ended by itself.
stop_mix_ended :: proc(m: ^Mix) {
	thread.join(m.thread)
	thread.destroy(m.thread)
	m.thread = nil
}

close_all_job :: proc(l: ^loop.Loop, data: rawptr) {
	m := cast(^Mix)data
	close_all(m.ws, 1001, "bye")
}

// defer_close_all runs close_all on the loop thread, as an application stopping would.
defer_close_all :: proc(m: ^Mix) -> loop.Error {
	return loop.loop_defer(hs.server_loop(&m.http), close_all_job, m)
}

// wait_for polls an atomic counter until it reaches want (about two seconds).
wait_for :: proc(counter: ^int, want: int) -> bool {
	for _ in 0 ..< 400 {
		if sync.atomic_load(counter) >= want {
			return true
		}
		time.sleep(5 * time.Millisecond)
	}
	return false
}

// ---------------- raw client ----------------

Cli :: struct {
	sock: net.TCP_Socket,
	buf:  [4096]u8,
	pos:  int,
	end:  int,
}

dial :: proc(t: ^testing.T, port: int) -> (c: Cli, ok: bool) {
	sock, err := net.dial_tcp(net.Endpoint{address = net.IP4_Loopback, port = port})
	if err != nil {
		testing.expectf(t, false, "dial failed: %v", err)
		return {}, false
	}
	_ = net.set_option(sock, .Receive_Timeout, 3 * time.Second)
	_ = net.set_option(sock, .TCP_Nodelay, true)
	return Cli{sock = sock}, true
}

cli_close :: proc(c: ^Cli) {
	net.close(c.sock)
}

cli_send :: proc(c: ^Cli, data: []u8) -> bool {
	sent := 0
	for sent < len(data) {
		n, err := net.send_tcp(c.sock, data[sent:])
		if err != nil || n <= 0 {
			return false
		}
		sent += n
	}
	return true
}

cli_send_str :: proc(c: ^Cli, s: string) -> bool {
	return cli_send(c, transmute([]u8)s)
}

cli_byte :: proc(c: ^Cli) -> (u8, bool) {
	if c.pos >= c.end {
		c.pos = 0
		n, err := net.recv_tcp(c.sock, c.buf[:])
		if err != nil || n <= 0 {
			c.end = 0
			return 0, false
		}
		c.end = n
	}
	b := c.buf[c.pos]
	c.pos += 1
	return b, true
}

cli_read_exact :: proc(c: ^Cli, out: []u8) -> bool {
	for i in 0 ..< len(out) {
		b, ok := cli_byte(c)
		if !ok {
			return false
		}
		out[i] = b
	}
	return true
}

// cli_head reads up to and including the blank line.
cli_head :: proc(c: ^Cli, out: []u8) -> (head: string, ok: bool) {
	n := 0
	for n < len(out) {
		b, bok := cli_byte(c)
		if !bok {
			return string(out[:n]), false
		}
		out[n] = b
		n += 1
		if n >= 4 && string(out[n - 4:n]) == "\r\n\r\n" {
			return string(out[:n]), true
		}
	}
	return string(out[:n]), false
}

// upgrade_request builds the upgrade request for a route.
upgrade_request :: proc(path: string, protocol := "") -> string {
	b := strings.builder_make()
	strings.write_string(&b, "GET ")
	strings.write_string(&b, path)
	strings.write_string(&b, " HTTP/1.1\r\nHost: x\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Key: " + KEY + "\r\nSec-WebSocket-Version: 13\r\n")
	if len(protocol) > 0 {
		strings.write_string(&b, "Sec-WebSocket-Protocol: ")
		strings.write_string(&b, protocol)
		strings.write_string(&b, "\r\n")
	}
	strings.write_string(&b, "\r\n")
	return strings.to_string(b)
}

// masked_frame encodes one client frame into buf.
masked_frame :: proc(buf: []u8, opcode: wc.Opcode, payload: []u8) -> []u8 {
	n, _ := wc.encode_frame_ex(buf, opcode, payload, true, false, [4]u8{0x11, 0x22, 0x33, 0x44}, true)
	return buf[:n]
}

masked_text :: proc(buf: []u8, text: string) -> []u8 {
	return masked_frame(buf, .Text, transmute([]u8)text)
}

// read_frame reads one server frame (never masked, payload below 65536 bytes).
read_frame :: proc(c: ^Cli, payload: []u8) -> (opcode: u8, n: int, ok: bool) {
	opcode, n, _, ok = read_frame_ex(c, payload)
	return opcode, n, ok
}

// read_frame_ex reads one server frame and also reports its RSV1 bit.
read_frame_ex :: proc(c: ^Cli, payload: []u8) -> (opcode: u8, n: int, rsv1: bool, ok: bool) {
	b0, ok0 := cli_byte(c)
	b1, ok1 := cli_byte(c)
	if !ok0 || !ok1 {
		return 0, 0, false, false
	}
	length := int(b1 & 0x7f)
	if length == 126 {
		hi, _ := cli_byte(c)
		lo, lok := cli_byte(c)
		if !lok {
			return 0, 0, false, false
		}
		length = int(hi) << 8 | int(lo)
	}
	if length > len(payload) || !cli_read_exact(c, payload[:length]) {
		return 0, 0, false, false
	}
	return b0 & 0x0f, length, b0 & 0x40 != 0, true
}

// expect_text_frame requires the next frame to be a text frame with this payload.
expect_text_frame :: proc(t: ^testing.T, c: ^Cli, want: string, loc := #caller_location) {
	payload: [256]u8
	opcode, n, ok := read_frame(c, payload[:])
	testing.expect(t, ok, "a frame arrives", loc = loc)
	testing.expect_value(t, opcode, u8(1), loc = loc)
	testing.expect_value(t, string(payload[:n]), want, loc = loc)
}

// expect_close_frame requires the next frame to be a close frame and returns its code.
expect_close_frame :: proc(t: ^testing.T, c: ^Cli, loc := #caller_location) -> int {
	payload: [256]u8
	opcode, n, ok := read_frame(c, payload[:])
	testing.expect(t, ok, "a frame arrives", loc = loc)
	testing.expect_value(t, opcode, u8(8), loc = loc)
	if n < 2 {
		return 1005
	}
	return int(payload[0]) << 8 | int(payload[1])
}

// ws_open upgrades a connection on a route and checks the 101 line. first is sent behind the head.
ws_open :: proc(t: ^testing.T, port: int, path: string, first: []u8 = nil, protocol := "") -> (c: Cli, head: string, ok: bool) {
	c, ok = dial(t, port)
	if !ok {
		return
	}
	req := upgrade_request(path, protocol)
	defer delete(req)
	whole := make([]u8, len(req) + len(first))
	defer delete(whole)
	copy(whole, transmute([]u8)req)
	copy(whole[len(req):], first)
	testing.expect(t, cli_send(&c, whole))
	buf := make([]u8, 1024)
	text, hok := cli_head(&c, buf)
	head = strings.clone(text)
	delete(buf)
	testing.expect(t, hok && strings.has_prefix(head, "HTTP/1.1 101 "), "101 answer")
	testing.expect(t, strings.contains(head, "Sec-WebSocket-Accept: " + ACCEPT), "accept key")
	return c, head, hok
}

// http_get makes one request on a fresh connection and returns the status and the body.
http_get :: proc(t: ^testing.T, port: int, path: string) -> (status: int, body: string) {
	c, ok := dial(t, port)
	if !ok {
		return 0, ""
	}
	defer cli_close(&c)
	req := fmt.tprintf("GET %s HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n", path)
	testing.expect(t, cli_send_str(&c, req))
	head_buf: [1024]u8
	head, hok := cli_head(&c, head_buf[:])
	testing.expect(t, hok, "answer head")
	if len(head) >= 12 {
		for ch in head[9:12] {
			status = status * 10 + int(ch - '0')
		}
	}
	idx := strings.index(head, "Content-Length: ")
	length := 0
	if idx >= 0 {
		for ch in head[idx + 16:] {
			if ch < '0' || ch > '9' {
				break
			}
			length = length * 10 + int(ch - '0')
		}
	}
	data := make([]u8, length)
	defer delete(data)
	testing.expect(t, cli_read_exact(&c, data))
	return status, strings.clone(string(data))
}
