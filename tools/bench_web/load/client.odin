package main

import "core:bytes"
import "core:fmt"
import "core:net"
import "core:strings"
import "core:thread"
import "core:time"
import io "onaz:net/loop"

// Expect_Header is one header a response must carry; an empty value means any non-empty value.
Expect_Header :: struct {
	name:  string,
	value: string,
}

// Options is the whole load plan shared by every worker loop.
Options :: struct {
	host:                 string,
	port:                 int,
	connections:          int,
	depth:                int,
	loops:                int,
	seconds:              f64,
	warmup_seconds:       f64,
	grace_seconds:        f64,
	method:               string,
	path:                 string,
	headers:              []string,
	body:                 string,
	has_body:             bool,
	expect_status:        int,
	expect_len:           int,
	expect_body:          string,
	has_expect_body:      bool,
	expect_content_type:  string,
	expect_headers:       []Expect_Header,
	ws:                   bool,
	ws_payload_len:       int,
}

// Driver holds the immutable plan and the common schedule for all workers.
Driver :: struct {
	opts:          Options,
	endpoint:      net.Endpoint,
	request:       []u8,
	batch:         []u8,
	ws_handshake:  []u8,
	ws_batch:      []u8,
	ws_payload:    []u8,
	measure_tick:  time.Tick,
	stop_tick:     time.Tick,
	workers:       []Worker,
}

// Conn_State is the life of one client connection.
Conn_State :: enum {
	Connecting,
	Ws_Handshake,
	Running,
	Closed,
}

// Conn is one client connection; only its loop thread touches it.
Conn :: struct {
	worker:         ^Worker,
	sock:           io.Socket,
	rx:             []u8,
	start:          int,
	end:            int,
	state:          Conn_State,
	inflight:       int,
	write_off:      int,
	want_write:     bool,
	sent_at:        time.Tick,
	batch_measured: bool,
	counted_dead:   bool,
}

// Conn_Ext is the inline socket extension: the index into Worker.conns.
Conn_Ext :: struct {
	idx: int,
}

// Worker owns one loop thread and the connections assigned to it.
Worker :: struct {
	driver:      ^Driver,
	loop:        io.Loop,
	ctx:         io.Context,
	conns:       []Conn,
	stop_timer:  io.Timer,
	grace_timer: io.Timer,
	stopping:    bool,
	start_error: bool,
	answers:     u64,
	answered:    u64, // Every good answer, the warm-up included.
	wrong:       u64,
	missing:     u64,
	hist:        Histogram,
}

// conn_of returns the connection behind a socket of this loop.
@(require_results)
conn_of :: proc(l: ^io.Loop, s: io.Socket) -> ^Conn {
	w := cast(^Worker)l.user_data
	ext := cast(^Conn_Ext)io.socket_ext(l, s)
	return &w.conns[ext.idx]
}

// worker_of returns the worker that owns a loop.
@(private)
worker_of :: proc(l: ^io.Loop) -> ^Worker {
	return cast(^Worker)l.user_data
}

// ensure_rx makes room for need more bytes in the receive buffer.
@(require_results)
ensure_rx :: proc(c: ^Conn, need: int) -> bool {
	if c.end + need <= len(c.rx) {
		return true
	}
	if c.start > 0 {
		moved := copy(c.rx, c.rx[c.start:c.end])
		c.end = moved
		c.start = 0
		if c.end + need <= len(c.rx) {
			return true
		}
	}
	grown := max(2 * len(c.rx), c.end + need)
	if grown < 128 * 1024 {
		grown = 128 * 1024
	}
	next, err := make([]u8, grown)
	if err != nil {
		return false
	}
	copy(next, c.rx[c.start:c.end])
	if len(c.rx) > 0 {
		delete(c.rx)
	}
	c.rx = next
	c.end -= c.start
	c.start = 0
	return true
}

// rx_compact moves the unconsumed bytes to the front after a batch.
@(private)
rx_compact :: proc(c: ^Conn) {
	if c.start > 0 {
		c.end = copy(c.rx, c.rx[c.start:c.end])
		c.start = 0
	}
}

// maybe_finish stops the timers once every connection of the worker is closed.
@(private)
maybe_finish :: proc(w: ^Worker) {
	for c in w.conns {
		if c.state != .Closed {
			return
		}
	}
	io.timer_stop(&w.loop, &w.stop_timer)
	io.timer_stop(&w.loop, &w.grace_timer)
}

// fail_conn counts the awaited answers as missing and closes the connection.
@(private)
fail_conn :: proc(c: ^Conn, bad_frame: bool) {
	w := c.worker
	if c.state == .Closed {
		return
	}
	if bad_frame {
		w.wrong += 1
		if c.inflight > 1 {
			w.missing += u64(c.inflight - 1)
		}
	} else if c.inflight > 0 {
		w.missing += u64(c.inflight)
	}
	c.inflight = 0
	c.counted_dead = true
	c.state = .Closed
	io.close(&w.loop, c.sock)
	maybe_finish(w)
}

// response_ok checks one answer against the expectations of the plan.
@(private)
response_ok :: proc(d: ^Driver, r: ^Response) -> bool {
	o := d.opts
	if r.status != o.expect_status {
		return false
	}
	if o.expect_len >= 0 && r.content_length != o.expect_len {
		return false
	}
	if o.has_expect_body && r.body != o.expect_body {
		return false
	}
	if len(o.expect_content_type) > 0 && r.content_type != o.expect_content_type {
		return false
	}
	for want in o.expect_headers {
		got := header_value(r, want.name)
		if len(want.value) > 0 {
			if got != want.value {
				return false
			}
		} else if len(got) == 0 {
			return false
		}
	}
	return true
}

// batch_data returns the bytes of the next batch for this connection.
@(private)
batch_data :: proc(c: ^Conn) -> []u8 {
	if c.worker.driver.opts.ws {
		return c.worker.driver.ws_batch
	}
	return c.worker.driver.batch
}

// write_pending sends the unsent suffix of the current batch or handshake.
@(private)
write_pending :: proc(c: ^Conn) {
	w := c.worker
	data := batch_data(c)
	if c.state == .Ws_Handshake {
		data = w.driver.ws_handshake
	}
	c.want_write = false
	for c.write_off < len(data) {
		n, err := io.write(&w.loop, c.sock, data[c.write_off:])
		c.write_off += n
		if err == .Backpressure {
			c.want_write = true
			return
		}
		if err != .None {
			fail_conn(c, false)
			return
		}
		if n == 0 {
			c.want_write = true
			return
		}
	}
}

// start_batch sends the next batch unless the measured window is over.
@(private)
start_batch :: proc(c: ^Conn) {
	w := c.worker
	d := w.driver
	now := time.tick_now()
	c.inflight = 0
	c.write_off = 0
	if w.stopping || time.tick_diff(d.stop_tick, now) >= 0 {
		w.stopping = true
		if c.state == .Running || c.state == .Ws_Handshake {
			c.state = .Closed
			io.close(&w.loop, c.sock)
			maybe_finish(w)
		}
		return
	}
	c.batch_measured = time.tick_diff(d.measure_tick, now) >= 0
	c.sent_at = now
	c.inflight = d.opts.depth
	write_pending(c)
}

// finish_batch runs after the last awaited answer: no byte may be left over.
@(private)
finish_batch :: proc(c: ^Conn) -> bool {
	if c.end > c.start {
		c.worker.wrong += 1
		fail_conn(c, false)
		return false
	}
	rx_compact(c)
	start_batch(c)
	return c.state != .Closed
}

// process_http consumes every complete answer already buffered.
@(private)
process_http :: proc(c: ^Conn) {
	w := c.worker
	d := w.driver
	res: Response
	for c.state == .Running && c.inflight > 0 && c.end > c.start {
		used, status := parse_response(string(c.rx[c.start:c.end]), &res)
		if status == .Ok && used == 0 {
			return
		}
		if status != .Ok {
			fail_conn(c, true)
			return
		}
		c.start += used
		c.inflight -= 1
		if response_ok(d, &res) {
			w.answered += 1
			if c.batch_measured {
				w.answers += 1
				hist_record(&w.hist, u64(time.tick_diff(c.sent_at, time.tick_now())))
			}
		} else {
			w.wrong += 1
		}
		if c.inflight == 0 {
			if !finish_batch(c) {
				return
			}
			return
		}
	}
}

// process_ws consumes every complete echo frame already buffered.
@(private)
process_ws :: proc(c: ^Conn) {
	w := c.worker
	d := w.driver
	for c.state == .Running && c.inflight > 0 && c.end > c.start {
		used, opcode, payload, status := parse_ws_frame(c.rx[c.start:c.end])
		if status == .Ok && used == 0 {
			return
		}
		if status != .Ok {
			fail_conn(c, true)
			return
		}
		c.start += used
		c.inflight -= 1
		if opcode == 1 && bytes.equal(payload, d.ws_payload) {
			w.answered += 1
			if c.batch_measured {
				w.answers += 1
				hist_record(&w.hist, u64(time.tick_diff(c.sent_at, time.tick_now())))
			}
		} else {
			w.wrong += 1
		}
		if c.inflight == 0 {
			if !finish_batch(c) {
				return
			}
			return
		}
	}
}

// conn_open starts the handshake or the first batch on a fresh connection.
@(private)
conn_open :: proc(l: ^io.Loop, s: io.Socket) {
	c := conn_of(l, s)
	if c.worker.driver.opts.ws {
		c.state = .Ws_Handshake
		write_pending(c)
	} else {
		c.state = .Running
		start_batch(c)
	}
}

// conn_writable resumes a partly written batch or handshake.
@(private)
conn_writable :: proc(l: ^io.Loop, s: io.Socket) {
	c := conn_of(l, s)
	if c.want_write {
		write_pending(c)
	}
}

// conn_data buffers new bytes and consumes every complete answer.
@(private)
conn_data :: proc(l: ^io.Loop, s: io.Socket, data: []u8) {
	c := conn_of(l, s)
	if c.state == .Closed || c.state == .Connecting {
		return
	}
	if !ensure_rx(c, len(data)) {
		fail_conn(c, true)
		return
	}
	copy(c.rx[c.end:], data)
	c.end += len(data)
	if c.state == .Ws_Handshake {
		res: Response
		used, status := parse_head(string(c.rx[c.start:c.end]), &res)
		if status == .Ok && used == 0 {
			return
		}
		if status != .Ok || res.status != 101 {
			c.worker.wrong += 1
			c.inflight = 0
			fail_conn(c, false)
			return
		}
		c.start += used
		c.state = .Running
		c.inflight = 0
		start_batch(c)
		if c.state == .Closed {
			return
		}
		process_ws(c)
		return
	}
	if c.worker.driver.opts.ws {
		process_ws(c)
	} else {
		process_http(c)
	}
}

// conn_connect_error counts one failed connection as missing.
@(private)
conn_connect_error :: proc(l: ^io.Loop, s: io.Socket) {
	c := conn_of(l, s)
	if !c.counted_dead {
		c.counted_dead = true
		c.worker.missing += 1
	}
	c.state = .Closed
	maybe_finish(c.worker)
}

// conn_close counts answers that never arrived when the peer went away.
@(private)
conn_close :: proc(l: ^io.Loop, s: io.Socket) {
	c := conn_of(l, s)
	if c.inflight > 0 && !c.counted_dead {
		c.counted_dead = true
		c.worker.missing += u64(c.inflight)
		c.inflight = 0
	}
	c.state = .Closed
	maybe_finish(c.worker)
}

// stop_hook ends the sending window; batches in flight may still finish.
stop_hook :: proc(l: ^io.Loop, t: ^io.Timer) {
	w := cast(^Worker)t.data
	w.stopping = true
	any_open := false
	for &c in w.conns {
		if c.state == .Closed {
			continue
		}
		if c.inflight == 0 {
			c.state = .Closed
			io.close(l, c.sock)
		} else {
			any_open = true
		}
	}
	if any_open {
		grace_ms := i64(w.driver.opts.grace_seconds * 1000)
		if grace_ms < 0 {
			grace_ms = 0
		}
		_ = io.timer_start(l, &w.grace_timer, grace_ms)
	}
}

// grace_hook closes connections whose answers never came.
grace_hook :: proc(l: ^io.Loop, t: ^io.Timer) {
	w := cast(^Worker)t.data
	for &c in w.conns {
		if c.state != .Closed && c.inflight > 0 && !c.counted_dead {
			c.counted_dead = true
			w.missing += u64(c.inflight)
			c.inflight = 0
		}
		if c.state != .Closed {
			c.state = .Closed
			io.close(l, c.sock)
		}
	}
}

// worker_run drives the connections of one worker on its own loop thread.
worker_run :: proc(data: rawptr) {
	w := cast(^Worker)data
	d := w.driver
	if len(w.conns) == 0 {
		return
	}
	backpressure := max(64 * 1024, len(d.batch) + 64 * 1024)
	if len(d.ws_batch) + 64 * 1024 > backpressure {
		backpressure = len(d.ws_batch) + 64 * 1024
	}
	capacity := max(len(w.conns) + 16, 64)
	if err := io.loop_init(&w.loop, capacity, size_of(Conn_Ext)); err != .None {
		w.start_error = true
		return
	}
	defer io.loop_destroy(&w.loop)
	w.loop.user_data = w
	w.ctx = io.Context{
		ext_size = size_of(Conn_Ext),
		max_backpressure = backpressure,
		on_open = conn_open,
		on_writable = conn_writable,
		on_close = conn_close,
		on_connect_error = conn_connect_error,
		on_data = conn_data,
	}
	w.stop_timer = io.Timer{run = stop_hook, data = w}
	w.grace_timer = io.Timer{run = grace_hook, data = w}
	now := time.tick_now()
	stop_ms := i64(time.duration_seconds(time.tick_diff(now, d.stop_tick)) * 1000)
	if stop_ms < 0 {
		stop_ms = 0
	}
	_ = io.timer_start(&w.loop, &w.stop_timer, stop_ms)
	for i in 0 ..< len(w.conns) {
		c := &w.conns[i]
		c.worker = w
		c.state = .Connecting
		c.rx, _ = make([]u8, 128 * 1024)
		sock, err := io.connect(&w.loop, &w.ctx, d.endpoint)
		if err != .None || sock == 0 {
			c.state = .Closed
			c.counted_dead = true
			w.missing += 1
			continue
		}
		c.sock = sock
		ext := cast(^Conn_Ext)io.socket_ext(&w.loop, sock)
		ext.idx = i
	}
	_ = io.loop_run(&w.loop)
}

// run_driver executes the whole plan and returns the totals.
run_driver :: proc(d: ^Driver) -> (requests, wrong, missing: u64, started: bool) {
	started = true
	threads := make([]^thread.Thread, len(d.workers))
	defer delete(threads)
	for i in 0 ..< len(d.workers) {
		threads[i] = thread.create_and_start_with_data(&d.workers[i], worker_run)
		if threads[i] == nil {
			started = false
			d.workers[i].start_error = true
		}
	}
	for t in threads {
		if t != nil {
			thread.join(t)
			thread.destroy(t)
		}
	}
	for w in d.workers {
		requests += w.answers
		wrong += w.wrong
		missing += w.missing
		if w.start_error {
			missing += u64(len(w.conns))
		}
		for &c in w.conns {
			if len(c.rx) > 0 {
				delete(c.rx)
			}
		}
	}
	return
}

// merge_histograms folds every worker histogram into dst.
merge_histograms :: proc(d: ^Driver, dst: ^Histogram) {
	for &w in d.workers {
		hist_merge(dst, &w.hist)
	}
}

// fmt_duration_ms formats a duration as whole milliseconds.
fmt_duration_ms :: proc(seconds: f64) -> i64 {
	if seconds < 0 {
		return 0
	}
	return i64(seconds * 1000)
}

// build_plan_bytes builds the request, batch, handshake and frame bytes of the plan.
build_plan_bytes :: proc(d: ^Driver) -> bool {
	o := d.opts
	req := strings.builder_make()
	fmt.sbprintf(&req, "%s %s HTTP/1.1\r\nHost: %s:%d\r\n", o.method, o.path, o.host, o.port)
	for h in o.headers {
		strings.write_string(&req, h)
		strings.write_string(&req, "\r\n")
	}
	if o.has_body {
		fmt.sbprintf(&req, "Content-Length: %d\r\n", len(o.body))
	}
	strings.write_string(&req, "\r\n")
	if o.has_body {
		strings.write_string(&req, o.body)
	}
	d.request = make([]u8, len(strings.to_string(req)))
	copy(d.request, strings.to_string(req))
	strings.builder_destroy(&req)
	d.batch = make([]u8, len(d.request) * o.depth)
	for i in 0 ..< o.depth {
		copy(d.batch[i * len(d.request):], d.request)
	}
	hs := strings.builder_make()
	fmt.sbprintf(&hs, "GET %s HTTP/1.1\r\nHost: %s:%d\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\nSec-WebSocket-Version: 13\r\n\r\n", o.path, o.host, o.port)
	d.ws_handshake = make([]u8, len(strings.to_string(hs)))
	copy(d.ws_handshake, strings.to_string(hs))
	strings.builder_destroy(&hs)
	d.ws_payload = make([]u8, o.ws_payload_len)
	for i in 0 ..< len(d.ws_payload) {
		d.ws_payload[i] = u8('a' + i % 26)
	}
	frame_cap := len(d.ws_payload) + 16
	frame := make([]u8, frame_cap)
	mask := [4]u8{0x11, 0x22, 0x33, 0x44}
	frame_len := build_ws_frame(frame, d.ws_payload, mask)
	d.ws_batch = make([]u8, frame_len * o.depth)
	for i in 0 ..< o.depth {
		copy(d.ws_batch[i * frame_len:], frame[:frame_len])
	}
	delete(frame)
	return true
}

// free_plan_bytes releases the plan buffers built by build_plan_bytes.
free_plan_bytes :: proc(d: ^Driver) {
	if len(d.request) > 0 {
		delete(d.request)
	}
	if len(d.batch) > 0 {
		delete(d.batch)
	}
	if len(d.ws_handshake) > 0 {
		delete(d.ws_handshake)
	}
	if len(d.ws_batch) > 0 {
		delete(d.ws_batch)
	}
	if len(d.ws_payload) > 0 {
		delete(d.ws_payload)
	}
}
