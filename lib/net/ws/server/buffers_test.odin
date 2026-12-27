package ws_server

// The shared batch, the codec that exists only while a frame is not whole, and the shared
// compressor, over real sockets: the client writes raw bytes in chosen pieces.

import "core:math/rand"
import "core:net"
import "core:testing"
import loop "onaz:net/loop"
import wc "onaz:net/ws/codec"

@(private = "file")
Flow :: struct {
	l:        loop.Loop,
	srv:      ^Server,
	cli:      ^Conn,
	srv_conn: ^Conn,
	open:     bool,
	got:      [dynamic]u8, // payloads of the echoes, each after its length and kind
	count:    int,
	burst:    []u8, // sent BURST_SENDS times inside one on_message instead of the echo
	most:     int, // the largest buffered_amount seen after a send of the burst
	dropped:  int,
}

@(private = "file")
BURST_SENDS :: 200

@(private = "file")
record :: proc(out: ^[dynamic]u8, kind: Message_Kind, data: []u8) {
	n := len(data)
	append(out, u8(kind), u8(n >> 16), u8(n >> 8), u8(n))
	append(out, ..data)
}

@(private = "file")
flow_srv_open :: proc(ud: rawptr, c: ^Conn) {
	(cast(^Flow)ud).srv_conn = c
}

@(private = "file")
flow_srv_msg :: proc(ud: rawptr, c: ^Conn, kind: Message_Kind, data: []u8) {
	f := cast(^Flow)ud
	if f.burst != nil {
		for _ in 0 ..< BURST_SENDS {
			result, _ := send_binary(c, f.burst)
			f.dropped += int(result == .Dropped)
		}
		f.most = buffered_amount(c)
		return
	}
	switch kind {
	case .Text:
		_, _ = send_text(c, string(data))
	case .Binary:
		_, _ = send_binary(c, data)
	}
}

@(private = "file")
flow_cli_open :: proc(ud: rawptr, c: ^Conn) {
	(cast(^Flow)ud).open = true
}

@(private = "file")
flow_cli_msg :: proc(ud: rawptr, c: ^Conn, kind: Message_Kind, data: []u8) {
	f := cast(^Flow)ud
	record(&f.got, kind, data)
	f.count += 1
}

@(private = "file")
flow_start :: proc(t: ^testing.T, f: ^Flow, deflate, shared: bool) -> bool {
	testing.expect(t, loop.loop_init(&f.l, 64, size_of(rawptr)) == .None, "loop_init")
	srv, serr := listen(&f.l, net.Endpoint{address = net.IP4_Loopback}, Server_Options{
		max_backpressure = -1,
		permessage_deflate = deflate,
		shared_compressor = shared,
		handlers = {on_open = flow_srv_open, on_message = flow_srv_msg, user_data = f},
	})
	testing.expect_value(t, serr, Error.None)
	f.srv = srv
	port, _ := server_local_port(srv)
	cli, cerr := connect(&f.l, {address = net.IP4_Loopback, port = port}, "127.0.0.1", "/", Client_Options{
		max_backpressure = 8 * 1024 * 1024,
		permessage_deflate = deflate,
		handlers = {on_open = flow_cli_open, on_message = flow_cli_msg, user_data = f},
	})
	testing.expect_value(t, cerr, Error.None)
	f.cli = cli
	for _ in 0 ..< 400 {
		if f.open && f.srv_conn != nil {
			return true
		}
		_ = loop.loop_run_once(&f.l, 5)
	}
	return false
}

@(private = "file")
flow_wait :: proc(f: ^Flow, count: int) {
	for _ in 0 ..< 4000 {
		if f.count >= count {
			break
		}
		_ = loop.loop_run_once(&f.l, 1)
	}
}

@(private = "file")
flow_stop :: proc(f: ^Flow) {
	terminate(f.cli)
	server_destroy(f.srv)
	loop.loop_destroy(&f.l)
	delete(f.got)
}

@(private = "file")
add_frame :: proc(stream: ^[dynamic]u8, opcode: wc.Opcode, payload: []u8, fin: bool) {
	buf := make([]u8, len(payload) + 14)
	defer delete(buf)
	n, err := wc.encode_frame_ex(buf, opcode, payload, fin, false, {0x11, 0x22, 0x33, 0x44}, true)
	assert(err == .None)
	append(stream, ..buf[:n])
}

@(private = "file")
letters :: proc(n: int) -> []u8 {
	out := make([]u8, n)
	for i in 0 ..< n {
		out[i] = u8('a' + rand.int_max(26))
	}
	return out
}

@(test)
test_frames_cut_at_every_byte_echo_and_leave_no_extension :: proc(t: ^testing.T) {
	f: Flow
	if !flow_start(t, &f, false, false) {
		testing.fail_now(t, "no connection")
	}
	defer flow_stop(&f)
	stream, want: [dynamic]u8
	defer delete(stream)
	defer delete(want)
	text := "h\u00e9llo \u4e16\u754c \U0001F600"
	long := letters(300)
	defer delete(long)
	add_frame(&stream, .Text, transmute([]u8)text, true)
	record(&want, .Text, transmute([]u8)text)
	// A fragmented text cut inside a code point, with a ping between the parts.
	add_frame(&stream, .Text, transmute([]u8)text[:2], false)
	add_frame(&stream, .Ping, {'p'}, true)
	add_frame(&stream, .Continuation, transmute([]u8)text[2:], true)
	record(&want, .Text, transmute([]u8)text)
	add_frame(&stream, .Binary, long, true)
	record(&want, .Binary, long)
	add_frame(&stream, .Text, nil, true)
	record(&want, .Text, nil)
	for cut in 0 ..= len(stream) {
		clear(&f.got)
		f.count = 0
		testing.expect_value(t, raw_write(f.cli, stream[:cut]), Error.None)
		for _ in 0 ..< 3 {
			_ = loop.loop_run_once(&f.l, 1)
		}
		testing.expect_value(t, raw_write(f.cli, stream[cut:]), Error.None)
		flow_wait(&f, 4)
		if !testing.expect_value(t, f.count, 4) || !testing.expect(t, string(f.got[:]) == string(want[:]), "echoes differ") {
			testing.expectf(t, false, "cut at %d of %d", cut, len(stream))
			return
		}
		testing.expect(t, f.srv_conn.ext == nil, "a quiet connection keeps an extension")
	}
}

@(test)
test_batch_overflow_and_large_frames_keep_order :: proc(t: ^testing.T) {
	f: Flow
	if !flow_start(t, &f, false, false) {
		testing.fail_now(t, "no connection")
	}
	defer flow_stop(&f)
	stream, want: [dynamic]u8
	defer delete(stream)
	defer delete(want)
	sizes := [?]int{1, 125, 126, 2000, 16 * 1024 - 5, 16 * 1024 - 4, 16 * 1024, 70000, 7, 200000, 3}
	count := 0
	for _ in 0 ..< 3 {
		for size in sizes {
			data := letters(size)
			defer delete(data)
			add_frame(&stream, .Binary, data, true)
			record(&want, .Binary, data)
			count += 1
		}
		// Enough small ones to fill the batch more than once.
		for _ in 0 ..< 200 {
			data := letters(900)
			defer delete(data)
			add_frame(&stream, .Text, data, true)
			record(&want, .Text, data)
			count += 1
		}
	}
	testing.expect_value(t, raw_write(f.cli, stream[:]), Error.None)
	flow_wait(&f, count)
	testing.expect_value(t, f.count, count)
	testing.expect(t, string(f.got[:]) == string(want[:]), "echoes differ")
}

@(test)
test_compression_with_shared_and_dedicated_compressor :: proc(t: ^testing.T) {
	for shared in ([?]bool{false, true}) {
		f: Flow
		if !flow_start(t, &f, true, shared) {
			testing.fail_now(t, "no connection")
		}
		testing.expect(t, f.srv_conn.ext != nil && f.srv_conn.ext.codec == nil, "a codec before the first message")
		want: [dynamic]u8
		big := letters(100_000)
		for i in 0 ..< 6 {
			data := i % 3 == 2 ? big : big[:200 + i]
			result, err := send_binary(f.cli, data)
			testing.expect(t, result == .Sent && err == .None, "send")
			record(&want, .Binary, data)
			flow_wait(&f, i + 1)
		}
		testing.expect_value(t, f.count, 6)
		testing.expect(t, string(f.got[:]) == string(want[:]), "echoes differ")
		codec := f.srv_conn.ext.codec
		if testing.expect(t, codec != nil, "no codec") {
			testing.expect(t, codec.comp_ready == !shared, "which compressor")
			testing.expect(t, cap(codec.frag) <= DEFLATE_KEEP && cap(codec.inf_in) <= DEFLATE_KEEP, "large buffers stay")
		}
		delete(want)
		delete(big)
		flow_stop(&f)
	}
}

@(test)
test_backpressure_limit_holds_for_large_compressed_burst :: proc(t: ^testing.T) {
	f: Flow
	if !flow_start(t, &f, true, true) {
		testing.fail_now(t, "no connection")
	}
	defer flow_stop(&f)
	// Compressed it is still larger than the batch, so it never goes through the batch.
	f.burst = letters(100_000)
	defer delete(f.burst)
	f.srv_conn.bp_limit = 64 * 1024
	result, err := send_binary(f.cli, {1})
	testing.expect(t, result == .Sent && err == .None, "send")
	for _ in 0 ..< 400 {
		if f.dropped > 0 {
			break
		}
		_ = loop.loop_run_once(&f.l, 1)
	}
	testing.expect(t, f.dropped > 0, "the limit was not noticed inside one chunk")
	testing.expect(t, f.most <= f.srv_conn.bp_limit + len(f.burst) + 1024, "more waits than the limit allows")
}

@(private = "file")
Batch_Client :: struct {
	f:      ^Batch_Flow,
	second: bool,
	open:   bool,
}

@(private = "file")
Batch_Flow :: struct {
	l:             loop.Loop,
	srv:           ^Server,
	cli_a:         ^Conn,
	cli_b:         ^Conn,
	srv_a:         ^Conn,
	srv_b:         ^Conn,
	log_a:         Batch_Client,
	log_b:         Batch_Client,
	got_a:         [dynamic]u8,
	got_b:         [dynamic]u8,
	count_a:       int,
	count_b:       int,
	mode:          int,
	nested_ok:     bool,
	second_ok:     bool,
	close_self_ok: bool,
	close_outer_ok: bool,
}

// batch_cli_open marks one test client as open.
@(private = "file")
batch_cli_open :: proc(ud: rawptr, c: ^Conn) {
	_ = c
	(cast(^Batch_Client)ud).open = true
}

// batch_cli_msg records the payloads of one test client.
@(private = "file")
batch_cli_msg :: proc(ud: rawptr, c: ^Conn, kind: Message_Kind, data: []u8) {
	_ = c
	log := cast(^Batch_Client)ud
	if log.second {
		record(&log.f.got_b, kind, data)
		log.f.count_b += 1
	} else {
		record(&log.f.got_a, kind, data)
		log.f.count_a += 1
	}
}

// batch_srv_open assigns the first two server connections in connect order.
@(private = "file")
batch_srv_open :: proc(ud: rawptr, c: ^Conn) {
	f := cast(^Batch_Flow)ud
	if f.srv_a == nil {
		f.srv_a = c
	} else if f.srv_b == nil {
		f.srv_b = c
	}
}

// batch_srv_msg runs the batch scenario of f.mode for a message on the first connection.
@(private = "file")
batch_srv_msg :: proc(ud: rawptr, c: ^Conn, kind: Message_Kind, data: []u8) {
	_ = kind
	f := cast(^Batch_Flow)ud
	if c != f.srv_a {
		_, _ = send_text(c, string(data))
		return
	}
	hub := conn_hub(c)
	switch f.mode {
	case 1:
		outer1, ok1 := batch_begin(c)
		_, _ = send_text(c, "one")
		outer2, ok2 := batch_begin(c)
		_, _ = send_text(c, "two")
		batch_end(c, outer2)
		owner_inner := hub != nil && hub.buffers.batch_owner == c
		_, _ = send_text(c, "three")
		batch_end(c, outer1)
		owner_outer := hub != nil && hub.buffers.batch_owner == c
		f.nested_ok = ok1 && ok2 && outer1 == c && outer2 == c && owner_inner && owner_outer
	case 2:
		_, _ = send_text(c, "a-before")
		outer_b, ok := batch_begin(f.srv_b)
		owner_b := hub != nil && hub.buffers.batch_owner == f.srv_b
		_, _ = send_text(f.srv_b, "b-one")
		_, _ = send_text(f.srv_b, "b-two")
		batch_end(f.srv_b, outer_b)
		owner_a := hub != nil && hub.buffers.batch_owner == c
		_, _ = send_text(c, "a-after")
		f.second_ok = ok && outer_b == c && owner_b && owner_a
	case 3:
		outer, ok := batch_begin(c)
		_, _ = send_text(c, "discard")
		terminate(c)
		cleared := hub != nil && hub.buffers.batch_owner == nil && hub.buffers.batch_len == 0
		batch_end(c, outer)
		after := hub != nil && hub.buffers.batch_owner == nil
		f.close_self_ok = ok && outer == c && cleared && after
	case 4:
		_, _ = send_text(c, "a-before")
		outer_b, ok := batch_begin(f.srv_b)
		_, _ = send_text(f.srv_b, "b-keep")
		terminate(c)
		still_b := hub != nil && hub.buffers.batch_owner == f.srv_b
		batch_end(f.srv_b, outer_b)
		after := hub != nil && hub.buffers.batch_owner == nil
		f.close_outer_ok = ok && outer_b == c && still_b && after
	case:
	}
}

// batch_start connects the two test clients to one server in scenario mode.
@(private = "file")
batch_start :: proc(t: ^testing.T, f: ^Batch_Flow, mode: int) -> bool {
	f.mode = mode
	f.log_a = Batch_Client{f = f}
	f.log_b = Batch_Client{f = f, second = true}
	testing.expect(t, loop.loop_init(&f.l, 64, size_of(rawptr)) == .None, "loop_init")
	srv, serr := listen(&f.l, net.Endpoint{address = net.IP4_Loopback}, Server_Options{
		max_backpressure = -1,
		handlers = {on_open = batch_srv_open, on_message = batch_srv_msg, user_data = f},
	})
	testing.expect_value(t, serr, Error.None)
	f.srv = srv
	port, _ := server_local_port(srv)
	cli_a, cerr_a := connect(&f.l, {address = net.IP4_Loopback, port = port}, "127.0.0.1", "/", Client_Options{
		max_backpressure = 8 * 1024 * 1024,
		handlers = {on_open = batch_cli_open, on_message = batch_cli_msg, user_data = &f.log_a},
	})
	testing.expect_value(t, cerr_a, Error.None)
	f.cli_a = cli_a
	for _ in 0 ..< 400 {
		if f.log_a.open && f.srv_a != nil {
			break
		}
		_ = loop.loop_run_once(&f.l, 5)
	}
	if !f.log_a.open || f.srv_a == nil {
		return false
	}
	cli_b, cerr_b := connect(&f.l, {address = net.IP4_Loopback, port = port}, "127.0.0.1", "/", Client_Options{
		max_backpressure = 8 * 1024 * 1024,
		handlers = {on_open = batch_cli_open, on_message = batch_cli_msg, user_data = &f.log_b},
	})
	testing.expect_value(t, cerr_b, Error.None)
	f.cli_b = cli_b
	for _ in 0 ..< 400 {
		if f.log_b.open && f.srv_b != nil {
			break
		}
		_ = loop.loop_run_once(&f.l, 5)
	}
	return f.log_b.open && f.srv_b != nil
}

// batch_wait_counts runs the loop until both clients got their counts, or the bound runs out.
@(private = "file")
batch_wait_counts :: proc(f: ^Batch_Flow, want_a, want_b: int) {
	for _ in 0 ..< 4000 {
		if f.count_a >= want_a && f.count_b >= want_b {
			break
		}
		_ = loop.loop_run_once(&f.l, 1)
	}
}

// batch_stop ends both clients and destroys the server and the loop.
@(private = "file")
batch_stop :: proc(f: ^Batch_Flow) {
	terminate(f.cli_a)
	terminate(f.cli_b)
	server_destroy(f.srv)
	loop.loop_destroy(&f.l)
	delete(f.got_a)
	delete(f.got_b)
}

@(test)
test_batch_nested_for_same_connection :: proc(t: ^testing.T) {
	f: Batch_Flow
	if !batch_start(t, &f, 1) {
		testing.fail_now(t, "no connection")
	}
	defer batch_stop(&f)
	result, err := send_text(f.cli_a, "go")
	testing.expect(t, result == .Sent && err == .None, "send")
	batch_wait_counts(&f, 3, 0)
	testing.expect_value(t, f.count_a, 3)
	testing.expect(t, f.nested_ok, "nested batch_begin/batch_end for one connection")
	want: [dynamic]u8
	defer delete(want)
	record(&want, .Text, transmute([]u8)string("one"))
	record(&want, .Text, transmute([]u8)string("two"))
	record(&want, .Text, transmute([]u8)string("three"))
	testing.expect(t, string(f.got_a[:]) == string(want[:]), "echoes differ")
}

@(test)
test_batch_second_connection_inside_first_handler :: proc(t: ^testing.T) {
	f: Batch_Flow
	if !batch_start(t, &f, 2) {
		testing.fail_now(t, "no connection")
	}
	defer batch_stop(&f)
	result, err := send_text(f.cli_a, "go")
	testing.expect(t, result == .Sent && err == .None, "send")
	batch_wait_counts(&f, 2, 2)
	testing.expect_value(t, f.count_a, 2)
	testing.expect_value(t, f.count_b, 2)
	testing.expect(t, f.second_ok, "second connection batched inside the first handler")
	want_a, want_b: [dynamic]u8
	defer delete(want_a)
	defer delete(want_b)
	record(&want_a, .Text, transmute([]u8)string("a-before"))
	record(&want_a, .Text, transmute([]u8)string("a-after"))
	record(&want_b, .Text, transmute([]u8)string("b-one"))
	record(&want_b, .Text, transmute([]u8)string("b-two"))
	testing.expect(t, string(f.got_a[:]) == string(want_a[:]), "first client differs")
	testing.expect(t, string(f.got_b[:]) == string(want_b[:]), "second client differs")
}

@(test)
test_batch_connection_closes_between_begin_and_end :: proc(t: ^testing.T) {
	f: Batch_Flow
	if !batch_start(t, &f, 3) {
		testing.fail_now(t, "no connection")
	}
	defer batch_stop(&f)
	result, err := send_text(f.cli_a, "go")
	testing.expect(t, result == .Sent && err == .None, "send")
	for _ in 0 ..< 4000 {
		if f.close_self_ok {
			break
		}
		_ = loop.loop_run_once(&f.l, 1)
	}
	testing.expect(t, f.close_self_ok, "closed connection stayed owner or kept its batch")
	testing.expect_value(t, f.count_a, 0)
	result_b, err_b := send_text(f.cli_b, "alive")
	testing.expect(t, result_b == .Sent && err_b == .None, "send on the other connection")
	batch_wait_counts(&f, 0, 1)
	testing.expect_value(t, f.count_b, 1)
	want: [dynamic]u8
	defer delete(want)
	record(&want, .Text, transmute([]u8)string("alive"))
	testing.expect(t, string(f.got_b[:]) == string(want[:]), "other client differs")
}

@(test)
test_batch_outer_closes_meanwhile_is_not_restored :: proc(t: ^testing.T) {
	f: Batch_Flow
	if !batch_start(t, &f, 4) {
		testing.fail_now(t, "no connection")
	}
	defer batch_stop(&f)
	result, err := send_text(f.cli_a, "go")
	testing.expect(t, result == .Sent && err == .None, "send")
	batch_wait_counts(&f, 0, 1)
	for _ in 0 ..< 400 {
		if f.close_outer_ok {
			break
		}
		_ = loop.loop_run_once(&f.l, 1)
	}
	testing.expect(t, f.close_outer_ok, "closed outer was restored as batch owner")
	testing.expect_value(t, f.count_b, 1)
	want: [dynamic]u8
	defer delete(want)
	record(&want, .Text, transmute([]u8)string("b-keep"))
	testing.expect(t, string(f.got_b[:]) == string(want[:]), "second client differs")
}
