package ono

import "core:net"
import "core:strconv"
import "core:strings"
import "core:sync"
import "core:testing"
import "core:thread"
import "core:time"
import "onaz:net/http/parse"
import "onaz:net/loop"
import "onaz:ono/middleware"

// A scripted raw target for proxy tests. It lives on its own loop and thread and picks its
// behaviour from the request path.

FAKE_OK_REPLY :: "HTTP/1.1 200 OK\r\nContent-Length: 5\r\n\r\nhello"

@(private)
Proxy_Fake_Conn :: struct {
	actor:          ^Proxy_Fake,
	sock:           loop.Socket,
	in_buf:         [dynamic]u8,
	out:            [dynamic]u8,
	out_pos:        int,
	timer:          loop.Timer,
	dead:           bool,
	answered:       bool,
	shut:           bool,
	dribble:        bool,
	shutdown_after: bool,
	pause_at:       int, // Bytes that go out first; the rest follows later.
	pause_at2:      int, // A second stop, after pause_at.
	pause_ms:       int, // Pause length in milliseconds; 30 when zero.
}

@(private)
Proxy_Fake :: struct {
	l:        loop.Loop,
	ctx:      loop.Context,
	listener: loop.Socket,
	port:     int,
	err:      loop.Error,
	thread:   ^thread.Thread,
	ready:    sync.Sema,
	conns:    [dynamic]^Proxy_Fake_Conn,
	heads:    int,
	closed:   int,
	accepted: int,
}

@(private)
fake_conn :: proc(l: ^loop.Loop, s: loop.Socket) -> ^Proxy_Fake_Conn {
	ext := loop.socket_ext(l, s)
	if ext == nil {
		return nil
	}
	return (cast(^^Proxy_Fake_Conn)ext)^
}

@(private)
fake_on_open :: proc(l: ^loop.Loop, s: loop.Socket) {
	f := cast(^Proxy_Fake)l.user_data
	_ = sync.atomic_add(&f.accepted, 1)
	fc := new(Proxy_Fake_Conn)
	if fc == nil {
		loop.close(l, s)
		return
	}
	fc.actor = f
	fc.sock = s
	fc.timer.run = fake_on_timer
	fc.timer.data = fc
	(cast(^^Proxy_Fake_Conn)loop.socket_ext(l, s))^ = fc
	if _, aerr := append(&f.conns, fc); aerr != nil {
		loop.close(l, s)
	}
}

@(private)
fake_on_close :: proc(l: ^loop.Loop, s: loop.Socket) {
	fc := fake_conn(l, s)
	if fc == nil || fc.dead {
		return
	}
	fc.dead = true
	loop.timer_stop(l, &fc.timer)
	_ = sync.atomic_add(&fc.actor.closed, 1)
}

@(private)
fake_on_data :: proc(l: ^loop.Loop, s: loop.Socket, data: []u8) {
	fc := fake_conn(l, s)
	if fc == nil || fc.dead {
		return
	}
	if _, aerr := append(&fc.in_buf, ..data); aerr != nil {
		loop.close(l, s)
		return
	}
	if !fc.answered {
		fake_step(fc)
	}
}

@(private)
fake_on_writable :: proc(l: ^loop.Loop, s: loop.Socket) {
	fc := fake_conn(l, s)
	if fc != nil && !fc.dead {
		fake_send(fc)
	}
}

@(private)
fake_on_timer :: proc(l: ^loop.Loop, tm: ^loop.Timer) {
	_ = l
	fc := cast(^Proxy_Fake_Conn)tm.data
	if fc != nil && !fc.dead {
		fake_send(fc)
	}
}

@(private)
fake_set_reply :: proc(fc: ^Proxy_Fake_Conn, text: string) {
	clear(&fc.out)
	fc.out_pos = 0
	fc.shut = false
	_, _ = append(&fc.out, ..transmute([]u8)text)
}

@(private)
fake_set_big_close :: proc(fc: ^Proxy_Fake_Conn, size: int) {
	head := "HTTP/1.1 200 OK\r\n\r\n"
	clear(&fc.out)
	fc.out_pos = 0
	fc.shut = false
	_ = resize(&fc.out, len(head) + size)
	copy(fc.out[:], head)
	for i in 0 ..< size {
		fc.out[len(head) + i] = u8(i * 7 + (i >> 8))
	}
}

@(private)
fake_hex_text :: proc(buf: []u8, value: int) -> string {
	digits := "0123456789abcdef"
	if value == 0 {
		buf[0] = '0'
		return string(buf[:1])
	}
	temp: [16]u8
	n := 0
	v := value
	for v > 0 {
		temp[n] = digits[v % 16]
		n += 1
		v /= 16
	}
	for i in 0 ..< n {
		buf[i] = temp[n - 1 - i]
	}
	return string(buf[:n])
}

@(private)
fake_set_big_len :: proc(fc: ^Proxy_Fake_Conn, size: int) {
	head: [64]u8
	prefix := "HTTP/1.1 200 OK\r\nContent-Length: "
	off := copy(head[:], prefix)
	num, _ := strconv.write_int(head[off:], i64(size), 10)
	off += len(num)
	off += copy(head[off:], "\r\n\r\n")
	clear(&fc.out)
	fc.out_pos = 0
	fc.shut = false
	_ = resize(&fc.out, off + size)
	copy(fc.out[:], head[:off])
	for i in 0 ..< size {
		fc.out[off + i] = u8(i * 7 + (i >> 8))
	}
}

@(private)
fake_set_big_chunk :: proc(fc: ^Proxy_Fake_Conn, size: int) {
	head: [112]u8
	prefix := "HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n"
	off := copy(head[:], prefix)
	hex_buf: [16]u8
	hex := fake_hex_text(hex_buf[:], size)
	off += copy(head[off:], hex)
	off += copy(head[off:], "\r\n")
	tail := "\r\n0\r\n\r\n"
	clear(&fc.out)
	fc.out_pos = 0
	fc.shut = false
	_ = resize(&fc.out, off + size + len(tail))
	copy(fc.out[:], head[:off])
	for i in 0 ..< size {
		fc.out[off + i] = u8(i * 7 + (i >> 8))
	}
	copy(fc.out[off + size:], tail)
}

@(private)
fake_parse_path :: proc(target: string) -> string {
	for i in 0 ..< len(target) {
		if target[i] == '?' {
			return target[:i]
		}
	}
	return target
}

@(private)
fake_step :: proc(fc: ^Proxy_Fake_Conn) {
	f := fc.actor
	if fc.dead || fc.answered || len(fc.in_buf) == 0 {
		return
	}
	headers: [parse.MAX_HEADERS]parse.Header
	line: parse.Request_Line
	n, status := parse.parse_request(fc.in_buf[:], &line, headers[:])
	if status != .Complete {
		if status != .Incomplete {
			loop.close(&f.l, fc.sock)
		}
		return
	}
	path := fake_parse_path(line.target)
	_ = sync.atomic_add(&f.heads, 1)
	fc.answered = true
	delay_ms := 0
	switch {
	case strings.has_prefix(path, "/cut/"):
		value, _ := strconv.parse_int(path[len("/cut/"):])
		fake_set_reply(fc, FAKE_OK_REPLY)
		if value < len(fc.out) {
			_ = resize(&fc.out, value)
		}
		fc.shutdown_after = true
	case path == "/headfirst":
		// The whole head goes out at once and the body follows in a later packet.
		fake_set_reply(fc, "HTTP/1.1 200 OK\r\nX-Mark: abcdefghijklmnopqrstuvwxyz\r\nContent-Length: 200\r\n\r\n")
		for _ in 0 ..< 200 {
			_, _ = append(&fc.out, 'z')
		}
		fc.pause_at = len(fc.out) - 200
	case path == "/headlen":
		head :: "HTTP/1.1 200 OK\r\nX-Mark: len-answer\r\nContent-Length: 5\r\n\r\n"
		fake_set_reply(fc, head + "hello")
		fc.pause_at = len(head)
	case path == "/headchunk":
		head :: "HTTP/1.1 200 OK\r\nX-Mark: chunk-answer\r\nTransfer-Encoding: chunked\r\n\r\n"
		fake_set_reply(fc, head + "5\r\nhello\r\n0\r\n\r\n")
		fc.pause_at = len(head)
		fc.pause_at2 = len(head) + 3
	case path == "/headclose":
		head :: "HTTP/1.1 200 OK\r\nX-Mark: close-answer\r\n\r\n"
		fake_set_reply(fc, head + "streamed")
		fc.pause_at = len(head)
		fc.shutdown_after = true
	case path == "/headdie":
		fake_set_reply(fc, "HTTP/1.1 200 OK\r\nX-Mark: die-answer\r\nContent-Length: 5\r\n\r\n")
		fc.shutdown_after = true
	case path == "/waithead":
		head :: "HTTP/1.1 200 OK\r\nX-Mark: slow-answer\r\nContent-Length: 5\r\n\r\n"
		fake_set_reply(fc, head + "hello")
		fc.pause_at = len(head)
		fc.pause_ms = 300
	case path == "/dribblex":
		fake_set_reply(fc, "HTTP/1.1 200 OK\r\nX-Mark: dribble-answer\r\nContent-Length: 5\r\n\r\nhello")
		fc.dribble = true
	case path == "/headonly":
		fake_set_reply(fc, "HTTP/1.1 200 OK\r\nX-Mark: head-answer\r\nContent-Length: 9\r\n\r\n")
		fc.dribble = true
	case path == "/nocontentx":
		fake_set_reply(fc, "HTTP/1.1 204 No Content\r\nX-Mark: nc-answer\r\nContent-Length: 9\r\n\r\n")
		fc.dribble = true
	case path == "/notmodifiedx":
		fake_set_reply(fc, "HTTP/1.1 304 Not Modified\r\nX-Mark: nm-answer\r\nETag: \"v1\"\r\nContent-Length: 9\r\n\r\n")
		fc.dribble = true
	case path == "/dribble":
		fake_set_reply(fc, FAKE_OK_REPLY)
		fc.dribble = true
	case strings.has_prefix(path, "/delay/"):
		delay_ms, _ = strconv.parse_int(path[len("/delay/"):])
		if delay_ms <= 0 {
			delay_ms = 50
		}
		fake_set_reply(fc, FAKE_OK_REPLY)
	case path == "/stallmid":
		// One chunk of a chunked answer, then silence: the stream has started and stalls.
		fake_set_reply(fc, "HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n3\r\nabc\r\n")
	case strings.has_prefix(path, "/bigclose/"):
		size, _ := strconv.parse_int(path[len("/bigclose/"):])
		if size < 0 || size > 8 * 1024 * 1024 {
			size = 0
		}
		fake_set_big_close(fc, size)
		fc.shutdown_after = true
	case strings.has_prefix(path, "/biglen/"):
		size, _ := strconv.parse_int(path[len("/biglen/"):])
		if size < 0 || size > 8 * 1024 * 1024 {
			size = 0
		}
		fake_set_big_len(fc, size)
		fc.shutdown_after = true
	case strings.has_prefix(path, "/bigchunk/"):
		size, _ := strconv.parse_int(path[len("/bigchunk/"):])
		if size < 0 || size > 8 * 1024 * 1024 {
			size = 0
		}
		fake_set_big_chunk(fc, size)
		fc.shutdown_after = true
	case path == "/silent":
		return
	case path == "/early":
		fake_set_reply(fc, "HTTP/1.1 200 OK\r\nContent-Length: 5\r\n\r\nearly")
		fc.shutdown_after = true
	case path == "/extra":
		fake_set_reply(fc, FAKE_OK_REPLY + "EXTRA")
	case path == "/bad":
		fake_set_reply(fc, "NOT HTTP AT ALL\r\n\r\n")
		fc.shutdown_after = true
	case path == "/badlength":
		fake_set_reply(fc, "HTTP/1.1 200 OK\r\nContent-Length: 5\r\nContent-Length: 6\r\n\r\nhello")
		fc.shutdown_after = true
	case path == "/badchunk":
		fake_set_reply(fc, "HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n2\r\nab\r\n")
		fc.shutdown_after = true
	case path == "/chunked":
		fake_set_reply(fc, "HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n2\r\nab\r\n3\r\ncde\r\n0\r\n\r\n")
	case path == "/hop":
		fake_set_reply(fc, "HTTP/1.1 200 OK\r\nConnection: X-Secret\r\nX-Secret: gone\r\nKeep-Alive: 5\r\nProxy-Authenticate: Basic\r\nContent-Length: 2\r\n\r\nok")
	case path == "/nocl":
		fake_set_reply(fc, "HTTP/1.1 200 OK\r\n\r\nstreamed")
		fc.shutdown_after = true
	case path == "/info":
		fake_set_reply(fc, "HTTP/1.1 100 Continue\r\n\r\nHTTP/1.1 103 Early Hints\r\nLink: x\r\n\r\nHTTP/1.1 200 OK\r\nContent-Length: 2\r\n\r\nok")
	case path == "/both":
		fake_set_reply(fc, "HTTP/1.1 200 OK\r\nContent-Length: 5\r\nTransfer-Encoding: chunked\r\n\r\n5\r\nhello\r\n0\r\n\r\n")
		fc.shutdown_after = true
	case:
		fake_set_reply(fc, FAKE_OK_REPLY)
	}
	if len(fc.in_buf) > n {
		remaining := len(fc.in_buf) - n
		copy(fc.in_buf[:remaining], fc.in_buf[n:])
		_ = resize(&fc.in_buf, remaining)
	} else {
		clear(&fc.in_buf)
	}
	if delay_ms > 0 {
		if loop.timer_start(&f.l, &fc.timer, i64(delay_ms)) != .None {
			loop.close(&f.l, fc.sock)
		}
		return
	}
	fake_send(fc)
}

@(private)
fake_send :: proc(fc: ^Proxy_Fake_Conn) {
	f := fc.actor
	if fc.dead || fc.shut {
		return
	}
	if fc.out_pos >= len(fc.out) {
		fake_finish(fc)
		return
	}
	if fc.dribble {
		n, err := loop.write(&f.l, fc.sock, fc.out[fc.out_pos:fc.out_pos + 1])
		if err != .None || n != 1 {
			return
		}
		fc.out_pos += 1
		if fc.out_pos < len(fc.out) {
			_ = loop.timer_start(&f.l, &fc.timer, 0)
			return
		}
		fake_finish(fc)
		return
	}
	if fc.pause_at > 0 || fc.pause_at2 > 0 {
		stop := fc.pause_at
		if stop > 0 {
			fc.pause_at = 0
		} else {
			stop = fc.pause_at2
			fc.pause_at2 = 0
		}
		n, err := loop.write(&f.l, fc.sock, fc.out[fc.out_pos:stop])
		if err == .None && n == stop - fc.out_pos {
			fc.out_pos = stop
			delay := i64(30)
			if fc.pause_ms > 0 {
				delay = i64(fc.pause_ms)
			}
			_ = loop.timer_start(&f.l, &fc.timer, delay)
		}
		return
	}
	n, err := loop.write(&f.l, fc.sock, fc.out[fc.out_pos:])
	if n < 0 {
		n = 0
	}
	if n > len(fc.out) - fc.out_pos {
		n = len(fc.out) - fc.out_pos
	}
	fc.out_pos += n
	if err == .Backpressure {
		return
	}
	if err != .None {
		return
	}
	if fc.out_pos >= len(fc.out) {
		fake_finish(fc)
	}
}

@(private)
fake_finish :: proc(fc: ^Proxy_Fake_Conn) {
	f := fc.actor
	if fc.dead || fc.shut {
		return
	}
	if fc.shutdown_after {
		fc.shut = true
		if loop.shutdown(&f.l, fc.sock) != .None {
			loop.close(&f.l, fc.sock)
		}
		return
	}
	fc.answered = false
	fc.dribble = false
	fc.pause_ms = 0
	fake_step(fc)
}

@(private)
fake_thread :: proc(data: rawptr) {
	f := cast(^Proxy_Fake)data
	f.conns = make([dynamic]^Proxy_Fake_Conn, 0, 16)
	err := loop.loop_init(&f.l, 4096, 64)
	if err == .None {
		f.ctx = loop.Context{
			ext_size = size_of(rawptr),
			max_backpressure = 1 << 20,
			on_open = fake_on_open,
			on_data = fake_on_data,
			on_writable = fake_on_writable,
			on_close = fake_on_close,
		}
		f.l.user_data = f
		f.listener, err = loop.listen(&f.l, &f.ctx, net.Endpoint{address = net.IP4_Loopback})
		if err == .None {
			f.port, err = loop.local_port(&f.l, f.listener)
		}
	}
	f.err = err
	sync.sema_post(&f.ready)
	if err == .None {
		_ = loop.loop_run(&f.l)
	}
	for fc in f.conns {
		loop.timer_stop(&f.l, &fc.timer)
		delete(fc.in_buf)
		delete(fc.out)
		free(fc)
	}
	delete(f.conns)
	f.conns = nil
	loop.loop_destroy(&f.l)
}

@(private)
fake_stop_job :: proc(l: ^loop.Loop, data: rawptr) {
	_ = data
	loop.loop_stop(l)
}

@(private)
proxy_fake_start :: proc(t: ^testing.T, f: ^Proxy_Fake) -> bool {
	f^ = {}
	f.thread = thread.create_and_start_with_data(f, fake_thread)
	if !testing.expect(t, f.thread != nil, "fake target thread") {
		return false
	}
	if !testing.expect(t, sync.sema_wait_with_timeout(&f.ready, 3 * time.Second), "fake target ready") {
		return false
	}
	if !testing.expectf(t, f.err == .None && f.port > 0, "fake target setup: %v", f.err) {
		return false
	}
	return true
}

@(private)
proxy_fake_stop :: proc(f: ^Proxy_Fake) {
	if f.thread == nil {
		return
	}
	if loop.loop_defer(&f.l, fake_stop_job, nil) != .None {
		// The loop already ended by itself.
	}
	thread.join(f.thread)
	thread.destroy(f.thread)
	f.thread = nil
}

@(private)
proxy_fake_url :: proc(f: ^Proxy_Fake, buf: []u8) -> string {
	n := copy(buf, "http://127.0.0.1:")
	digits, _ := strconv.write_int(buf[n:], i64(f.port), 10)
	n += len(digits)
	return string(buf[:n])
}

@(test)
test_proxy_fake_target_dribbles_bytes :: proc(t: ^testing.T) {
	f: Proxy_Fake
	if !proxy_fake_start(t, &f) {
		return
	}
	defer proxy_fake_stop(&f)
	buf: [64]u8
	cfg := middleware.Proxy{targets = []string{proxy_fake_url(&f, buf[:])}, strip_prefix = "/api"}
	rig, rok := proxy_rig_start(t, cfg)
	if !rok {
		return
	}
	defer proxy_rig_end(&rig)
	for _ in 0 ..< 3 {
		a := test_send(rig.client, "GET", "/api/dribble")
		testing.expect_value(t, a.error, Test_Error.None)
		testing.expect_value(t, a.status, 200)
		testing.expect_value(t, string(a.body), "hello")
	}
}

@(test)
test_proxy_fake_target_closes_at_every_position :: proc(t: ^testing.T) {
	f: Proxy_Fake
	if !proxy_fake_start(t, &f) {
		return
	}
	defer proxy_fake_stop(&f)
	buf: [64]u8
	cfg := middleware.Proxy{targets = []string{proxy_fake_url(&f, buf[:])}, strip_prefix = "/api"}
	rig, rok := proxy_rig_start(t, cfg)
	if !rok {
		return
	}
	defer proxy_rig_end(&rig)
	reply := FAKE_OK_REPLY
	head_len := len(reply) - 5
	for pos in 0 ..= len(reply) {
		path_buf: [64]u8
		n := copy(path_buf[:], "/api/cut/")
		digits, _ := strconv.write_int(path_buf[n:], i64(pos), 10)
		n += len(digits)
		a := test_send(rig.client, "GET", string(path_buf[:n]))
		if pos < head_len {
			testing.expectf(t, a.error == Test_Error.None && a.status == 502, "pos %d: status %d error %v", pos, a.status, a.error)
		} else if pos == head_len {
			// The head reaches the client at once; the missing body cuts the stream.
			testing.expectf(t, a.status == 200 && a.error == Test_Error.Closed && len(a.body) == 0,
				"head only pos %d: status %d error %v body %q", pos, a.status, a.error, string(a.body))
			length, has_len := test_header(&a, "Content-Length")
			testing.expect(t, has_len && length == "5", "head only: the head headers reach the client")
		} else if pos < len(reply) {
			want := reply[head_len:pos]
			if a.error == Test_Error.None && a.status == 200 && string(a.body) == want {
				// A client that reads the completed short body still sees a length mismatch only at EOF.
			} else {
				testing.expectf(t, a.status == 200 && a.error == Test_Error.Closed && string(a.body) == want,
					"pos %d: status %d error %v body %q want %q", pos, a.status, a.error, string(a.body), want)
			}
		} else {
			testing.expectf(t, a.error == Test_Error.None && a.status == 200 && string(a.body) == "hello",
				"pos %d: status %d error %v body %q", pos, a.status, a.error, string(a.body))
		}
	}
}

@(test)
test_proxy_fake_target_too_much_and_broken_answers :: proc(t: ^testing.T) {
	f: Proxy_Fake
	if !proxy_fake_start(t, &f) {
		return
	}
	defer proxy_fake_stop(&f)
	buf: [64]u8
	cfg := middleware.Proxy{targets = []string{proxy_fake_url(&f, buf[:])}, strip_prefix = "/api"}
	rig, rok := proxy_rig_start(t, cfg)
	if !rok {
		return
	}
	defer proxy_rig_end(&rig)
	for _ in 0 ..< 2 {
		a := test_send(rig.client, "GET", "/api/extra")
		testing.expect_value(t, a.error, Test_Error.None)
		testing.expect_value(t, a.status, 200)
		testing.expect_value(t, string(a.body), "hello")
	}
	for path in ([]string{"/api/bad", "/api/badlength", "/api/both"}) {
		a := test_send(rig.client, "GET", path)
		testing.expect_value(t, a.error, Test_Error.None)
		testing.expect_value(t, a.status, 502)
		testing.expect_value(t, string(a.body), "Bad Gateway")
	}
	a := test_send(rig.client, "GET", "/api/chunked")
	testing.expect_value(t, a.error, Test_Error.None)
	testing.expect_value(t, a.status, 200)
	testing.expect_value(t, string(a.body), "abcde")
	length, has_len := test_header(&a, "Content-Length")
	testing.expect(t, has_len && length == "5", "small complete answer is a Body with Content-Length")
	_, has_te := test_header(&a, "Transfer-Encoding")
	testing.expect(t, !has_te, "small complete body must not stream chunks")
	i := test_send(rig.client, "GET", "/api/info")
	testing.expect_value(t, i.error, Test_Error.None)
	testing.expect_value(t, i.status, 200)
	testing.expect_value(t, string(i.body), "ok")
	b := test_send(rig.client, "GET", "/api/badchunk")
	testing.expect_value(t, b.status, 200)
	testing.expect_value(t, b.error, Test_Error.Closed)
	testing.expect_value(t, string(b.body), "ab")
	c := test_send(rig.client, "GET", "/api/nocl")
	testing.expect_value(t, c.error, Test_Error.None)
	testing.expect_value(t, c.status, 200)
	testing.expect_value(t, string(c.body), "streamed")
}

@(test)
test_proxy_fake_target_never_answers_is_504 :: proc(t: ^testing.T) {
	f: Proxy_Fake
	if !proxy_fake_start(t, &f) {
		return
	}
	defer proxy_fake_stop(&f)
	buf: [64]u8
	cfg := middleware.Proxy{
		targets = []string{proxy_fake_url(&f, buf[:])},
		strip_prefix = "/api",
		answer_timeout_seconds = 1,
	}
	rig, rok := proxy_rig_start(t, cfg, Test_Options{timeout_ms = 3000})
	if !rok {
		return
	}
	defer proxy_rig_end(&rig)
	a := test_send(rig.client, "GET", "/api/silent")
	testing.expect_value(t, a.error, Test_Error.None)
	testing.expect_value(t, a.status, 504)
	testing.expect_value(t, string(a.body), "Gateway Timeout")
}

@(test)
test_proxy_fake_target_answers_before_request_is_complete :: proc(t: ^testing.T) {
	f: Proxy_Fake
	if !proxy_fake_start(t, &f) {
		return
	}
	defer proxy_fake_stop(&f)
	buf: [64]u8
	cfg := middleware.Proxy{targets = []string{proxy_fake_url(&f, buf[:])}, strip_prefix = "/api"}
	rig, rok := proxy_rig_start(t, cfg)
	if !rok {
		return
	}
	defer proxy_rig_end(&rig)
	body := make([]u8, 200_000)
	defer delete(body)
	for i in 0 ..< len(body) {
		body[i] = 'x'
	}
	a := test_send(rig.client, "POST", "/api/early", body)
	testing.expect_value(t, a.error, Test_Error.None)
	testing.expect_value(t, a.status, 200)
	testing.expect_value(t, string(a.body), "early")
	testing.expect(t, sync.atomic_load(&f.heads) >= 1, "target saw the request head")
}

@(test)
test_proxy_timeout_before_answer_started_gives_its_status :: proc(t: ^testing.T) {
	f: Proxy_Fake
	if !proxy_fake_start(t, &f) {
		return
	}
	defer proxy_fake_stop(&f)
	buf: [64]u8
	app := app_init(Proxy_Test_State, Proxy_Test_State{})
	defer app_destroy(&app)
	use(&app, middleware.Timeout{seconds = 1, status = 503, message = "proxy slow"})
	all(&app, "/api/*", middleware.Proxy{targets = []string{proxy_fake_url(&f, buf[:])}, strip_prefix = "/api"})
	client, cerr := test_client(&app, Test_Options{timeout_ms = 3000})
	if !testing.expect_value(t, cerr, loop.Error.None) {
		return
	}
	defer test_end(client)
	a := test_send(client, "GET", "/api/silent")
	testing.expect_value(t, a.error, Test_Error.None)
	testing.expect_value(t, a.status, 503)
	testing.expect_value(t, string(a.body), "proxy slow")
}

@(test)
test_proxy_timeout_after_stream_started_cuts_without_second_head :: proc(t: ^testing.T) {
	f: Proxy_Fake
	if !proxy_fake_start(t, &f) {
		return
	}
	defer proxy_fake_stop(&f)
	buf: [64]u8
	app := app_init(Proxy_Test_State, Proxy_Test_State{})
	defer app_destroy(&app)
	use(&app, middleware.Timeout{seconds = 1, status = 503, message = "proxy slow"})
	all(&app, "/api/*", middleware.Proxy{targets = []string{proxy_fake_url(&f, buf[:])}, strip_prefix = "/api"})
	rs, serr := start(&app, "127.0.0.1", 0, 1)
	if !testing.expect_value(t, serr, loop.Error.None) {
		return
	}
	defer stop(&rs)
	c, ok := client_dial(rs.port)
	if !testing.expect(t, ok) {
		return
	}
	defer client_close(&c)
	if !testing.expect(t, client_send_str(&c, "GET /api/stallmid HTTP/1.1\r\nHost: x\r\n\r\n")) {
		return
	}
	started := time.tick_now()
	raw: [4096]u8
	used := 0
	for used < len(raw) {
		b, rok := client_read_byte(&c)
		if !rok {
			break
		}
		raw[used] = b
		used += 1
	}
	elapsed := time.tick_since(started)
	text := string(raw[:used])
	testing.expect(t, strings.has_prefix(text, "HTTP/1.1 200"), text)
	testing.expect(t, strings.contains(text, "abc"), text)
	testing.expect_value(t, strings.count(text, "HTTP/1.1"), 1)
	testing.expect(t, !strings.contains(text, "proxy slow"), text)
	testing.expect(t, !strings.contains(text, "503"), text)
	testing.expect(t, !strings.contains(text, "\r\n0\r\n\r\n"), text)
	testing.expect(t, elapsed < 2500 * time.Millisecond, "the stream must be cut at the time limit")
}

@(test)
test_proxy_head_and_body_in_different_packets_keep_the_headers :: proc(t: ^testing.T) {
	f: Proxy_Fake
	if !proxy_fake_start(t, &f) {
		return
	}
	defer proxy_fake_stop(&f)
	buf: [64]u8
	cfg := middleware.Proxy{targets = []string{proxy_fake_url(&f, buf[:])}, strip_prefix = "/api"}
	rig, rok := proxy_rig_start(t, cfg)
	if !rok {
		return
	}
	defer proxy_rig_end(&rig)
	for _ in 0 ..< 3 {
		a := test_send(rig.client, "GET", "/api/headfirst")
		testing.expect_value(t, a.error, Test_Error.None)
		testing.expect_value(t, a.status, 200)
		testing.expect_value(t, len(a.body), 200)
		mark, _ := test_header(&a, "X-Mark")
		testing.expect_value(t, mark, "abcdefghijklmnopqrstuvwxyz")
	}
}
