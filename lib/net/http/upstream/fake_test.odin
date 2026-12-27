package upstream

import "core:fmt"
import "core:net"
import "core:strconv"
import "core:time"
import "onaz:net/http/parse"
import "onaz:net/loop"

// A small target server for the tests. It runs on the same loop as the client and does what
// the test tells it: answer, dribble, close at a place, stay silent, answer early.

Fake_Req :: struct {
	method, path: string,
	head:         string,
	body:         [dynamic]u8,
}

Fake :: struct {
	l:           ^loop.Loop,
	ctx:         loop.Context,
	listener:    loop.Socket,
	port:        int,
	accepted:    int,
	conns:       [dynamic]^Fake_Conn,
	requests:    [dynamic]Fake_Req,
	// What it does.
	reply:       string, // Fixed answer bytes. Empty: echo the body, or `/size/N` makes N bytes.
	extra:       string, // Added after the answer.
	dribble:     bool, // One byte for each loop turn.
	close_at:    int, // From 1: send this many bytes of the answer, then close. 0: close, no answer.
	cutting:     bool, // Use close_at.
	close_after: bool, // Close after each answer.
	silent:      bool, // Never answer.
	early:       bool, // Answer as soon as the head is complete.
	drop:        int, // Close without an answer for this many requests.
	delay_ms:    int, // Wait before the answer.
	big:         int, // From 1: the answer has a body of this many made-up bytes.
}

Fake_Conn :: struct {
	f:        ^Fake,
	sock:     loop.Socket,
	buf:      [dynamic]u8,
	out:      []u8,
	pos:      int,
	timer:    loop.Timer,
	big_left: int,
	big_pos:  int,
	dead:     bool,
	fin:      bool, // The sending side was shut.
	answered: bool, // The answer to the request in progress is sent already (early mode).
}

// pattern is the byte at an offset of a made-up body.
pattern :: proc(i: int) -> u8 {
	return u8(i * 7 + i >> 8)
}

fake_start :: proc(f: ^Fake, l: ^loop.Loop, unix_path := "") -> bool {
	f.l = l
	l.user_data = f
	f.ctx = loop.Context {
		ext_size         = size_of(rawptr),
		max_backpressure = 1 << 20,
		on_open          = fake_open,
		on_data          = fake_data,
		on_close         = fake_close,
		on_writable      = fake_writable,
	}
	err: loop.Error
	if unix_path != "" {
		f.listener, err = loop.listen_unix(l, &f.ctx, unix_path)
		return err == .None
	}
	f.listener, err = loop.listen(l, &f.ctx, net.Endpoint{address = net.IP4_Loopback})
	if err != .None {
		return false
	}
	f.port, err = loop.local_port(l, f.listener)
	return err == .None
}

fake_stop :: proc(f: ^Fake) {
	for fc in f.conns {
		loop.timer_stop(f.l, &fc.timer)
		delete(fc.buf)
		delete(fc.out)
		free(fc)
	}
	for &r in f.requests {
		delete(r.head)
		delete(r.method)
		delete(r.path)
		delete(r.body)
	}
	delete(f.conns)
	delete(f.requests)
}

// fake_target writes the target text of the fake into buf.
fake_target :: proc(f: ^Fake, buf: []u8) -> string {
	n := copy(buf, "http://127.0.0.1:")
	digits, _ := strconv.write_int(buf[n:], i64(f.port), 10)
	n += len(digits)
	return string(buf[:n])
}

// answer_head starts an answer with a Content-Length.
answer_head :: proc(out: ^[dynamic]u8, length: int) {
	tmp: [24]u8
	append(out, "HTTP/1.1 200 OK\r\nContent-Length: ")
	digits, _ := strconv.write_int(tmp[:], i64(length), 10)
	append(out, digits)
	append(out, "\r\n\r\n")
}

fake_conn :: proc(l: ^loop.Loop, s: loop.Socket) -> ^Fake_Conn {
	return (cast(^^Fake_Conn)loop.socket_ext(l, s))^
}

fake_open :: proc(l: ^loop.Loop, s: loop.Socket) {
	// Every accepted socket gets a record. The loop of the test carries the Fake.
	f := cast(^Fake)l.user_data
	fc := new(Fake_Conn)
	fc.f, fc.sock = f, s
	fc.timer.run, fc.timer.data = fake_tick, fc
	(cast(^^Fake_Conn)loop.socket_ext(l, s))^ = fc
	append(&f.conns, fc)
	f.accepted += 1
}

fake_close :: proc(l: ^loop.Loop, s: loop.Socket) {
	if ptr := loop.socket_ext(l, s); ptr != nil {
		if fc := (cast(^^Fake_Conn)ptr)^; fc != nil {
			fc.dead = true
			loop.timer_stop(l, &fc.timer)
		}
	}
}

fake_data :: proc(l: ^loop.Loop, s: loop.Socket, data: []u8) {
	fc := fake_conn(l, s)
	append(&fc.buf, ..data)
	for fake_step(fc) {}
}

// fake_step handles one more request in the buffer. It returns true if it made progress.
fake_step :: proc(fc: ^Fake_Conn) -> bool {
	f := fc.f
	headers: [64]parse.Header
	line: parse.Request_Line
	n, status := parse.parse_request(fc.buf[:], &line, headers[:])
	if status != .Complete {
		return false
	}
	if f.early && !fc.answered {
		fc.answered = true
		fake_respond(fc, line.method, line.target, nil)
		if fc.dead {
			return false
		}
	}
	chunked := false
	for h in headers[:line.header_count] {
		if fold_equal(h.name, "transfer-encoding") {
			chunked = true
		}
	}
	length, _ := parse.parse_content_length(headers[:line.header_count])
	body: [dynamic]u8
	defer delete(body)
	consumed := n
	if chunked {
		tmp := make([]u8, len(fc.buf) - n)
		defer delete(tmp)
		copy(tmp, fc.buf[n:])
		dec := parse.Chunked_Decoder{consume_trailer = true}
		decoded, leftover, st := parse.decode_chunked(&dec, tmp)
		if st != .Complete {
			return false
		}
		append(&body, ..tmp[:decoded])
		consumed += len(tmp) - leftover
	} else if want, ok := length.(u64); ok {
		if len(fc.buf) - n < int(want) {
			return false
		}
		append(&body, ..fc.buf[n:n + int(want)])
		consumed += int(want)
	}
	head_text := string(fc.buf[:n])
	req := Fake_Req {
		method = fmt.aprint(line.method),
		path   = fmt.aprint(line.target),
		head   = fmt.aprint(head_text),
	}
	append(&req.body, ..body[:])
	append(&f.requests, req)
	copy(fc.buf[:], fc.buf[consumed:])
	resize(&fc.buf, len(fc.buf) - consumed)
	if !fc.answered {
		fake_respond(fc, line.method, req.path, body[:])
	}
	fc.answered = false
	return !fc.dead
}

// fake_respond starts the answer to a request, or does what the test asked instead.
fake_respond :: proc(fc: ^Fake_Conn, method, path: string, body: []u8) {
	f := fc.f
	if f.drop > 0 {
		f.drop -= 1
		fc.dead = true
		loop.close(f.l, fc.sock)
		return
	}
	if f.silent {
		return
	}
	reply: [dynamic]u8
	defer delete(reply)
	switch {
	case f.reply != "":
		append(&reply, f.reply)
	case f.big > 0:
		answer_head(&reply, f.big)
		fc.big_left, fc.big_pos = f.big, 0
	case len(path) > 6 && path[:6] == "/size/":
		size, _ := strconv.parse_int(path[6:])
		answer_head(&reply, size)
		for i in 0 ..< size {
			append(&reply, pattern(i))
		}
	case:
		answer_head(&reply, len(body))
		append(&reply, ..body)
	}
	append(&reply, f.extra)
	if f.cutting {
		resize(&reply, min(f.close_at, len(reply)))
	}
	delete(fc.out)
	fc.out = make([]u8, len(reply))
	copy(fc.out, reply[:])
	fc.pos = 0
	if f.delay_ms > 0 {
		err := loop.timer_start(f.l, &fc.timer, i64(f.delay_ms))
		assert(err == .None)
		return
	}
	fake_send(fc)
}

fake_tick :: proc(l: ^loop.Loop, tm: ^loop.Timer) {
	fc := cast(^Fake_Conn)tm.data
	if !fc.dead {
		fake_send(fc)
	}
}

// fake_send gives the answer to the loop: all at once, or one byte for each turn.
fake_send :: proc(fc: ^Fake_Conn) {
	f := fc.f
	if f.dribble && fc.pos < len(fc.out) {
		n, err := loop.write(f.l, fc.sock, fc.out[fc.pos:fc.pos + 1])
		assert(err == .None && n == 1)
		fc.pos += 1
		if fc.pos < len(fc.out) {
			// One millisecond per byte, so the client reads a byte at a time.
			terr := loop.timer_start(f.l, &fc.timer, 1)
			assert(terr == .None)
			return
		}
	} else if fc.pos < len(fc.out) {
		n, err := loop.write(f.l, fc.sock, fc.out[fc.pos:])
		assert(err == .None || err == .Backpressure)
		fc.pos += n
		if fc.pos < len(fc.out) {
			return // The rest goes out when the queue is empty: see fake_writable.
		}
	}
	fake_more_big(fc)
	fake_finish(fc)
}

// fake_finish closes the sending side after the last byte, if the test asked for it.
fake_finish :: proc(fc: ^Fake_Conn) {
	f := fc.f
	if fc.pos == len(fc.out) && fc.big_left == 0 && (f.close_after || f.cutting) && !fc.dead && !fc.fin {
		fc.fin = true
		_ = loop.shutdown(f.l, fc.sock)
	}
}

// fake_more_big writes the made-up body in pieces while the queue is empty.
fake_more_big :: proc(fc: ^Fake_Conn) {
	f := fc.f
	piece: [65536]u8
	for fc.big_left > 0 && !fc.dead {
		n := min(fc.big_left, len(piece))
		for i in 0 ..< n {
			piece[i] = pattern(fc.big_pos + i)
		}
		w, err := loop.write(f.l, fc.sock, piece[:n])
		// The bytes that were accepted are sent; the rest is made again after on_writable.
		fc.big_left -= w
		fc.big_pos += w
		if err != .None || w != n {
			return
		}
	}
}

fake_writable :: proc(l: ^loop.Loop, s: loop.Socket) {
	if fc := fake_conn(l, s); fc != nil && !fc.dead {
		if fc.pos < len(fc.out) && !fc.f.dribble {
			fake_send(fc)
			return
		}
		fake_more_big(fc)
		fake_finish(fc)
	}
}

// pump_until runs the loop until `value^ >= want`. It gives up after five seconds.
pump_until :: proc(l: ^loop.Loop, value: ^int, want: int, ms := 5000) -> bool {
	start := time.tick_now()
	for value^ < want {
		if loop.loop_run_once(l, 5) != .None || time.tick_diff(start, time.tick_now()) > time.Duration(ms) * time.Millisecond {
			return false
		}
	}
	return true
}

// pump_for runs the loop for some milliseconds.
pump_for :: proc(l: ^loop.Loop, ms: int) {
	start := time.tick_now()
	for time.tick_diff(start, time.tick_now()) < time.Duration(ms) * time.Millisecond {
		if loop.loop_run_once(l, 2) != .None {
			return
		}
	}
}
