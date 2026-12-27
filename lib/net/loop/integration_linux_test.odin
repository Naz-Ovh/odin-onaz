#+build linux
package loop

import "core:bytes"
import "core:log"
import "core:net"
import "core:sync"
import "core:sys/linux"
import "core:testing"
import "core:thread"
import "core:time"

@(private)
Fixture :: struct {
	t: ^testing.T,
	listener, client, peer: Socket,
	count, sent, got, drained, ends, timed, minutes: int,
	payload: []u8,
	owner_id: int,
	local: bool,
}

@(private)
must :: proc(t: ^testing.T, err: Error, loc := #caller_location) {
	testing.expect_value(t, err, .None, loc)
}

// Only a denied socket creation selects IPC. Bind, connect and protocol
// failures on a TCP-capable host remain failures.
@(private)
local_only :: proc(t: ^testing.T, err: Error) -> bool {
	if err != .Permission_Denied {
		return false
	}
	log.warn("TCP socket creation denied. Exercising local streams only.")
	testing.expect(t, !#config(LOOP_REQUIRE_TCP, false), "TCP required by configuration")
	return true
}

@(private, require_results)
serve :: proc(l: ^Loop, f: ^Fixture, ctx: ^Context) -> net.Endpoint {
	l.user_data = f
	ep := net.Endpoint{address = net.IP4_Loopback}
	s, err := listen(l, ctx, ep, true)
	if local_only(f.t, err) {
		f.local = true
		return ep
	}
	must(f.t, err)
	f.listener = s
	port, pe := local_port(l, s)
	must(f.t, pe)
	ep.port = port
	return ep
}

@(private, require_results)
dial :: proc(l: ^Loop, f: ^Fixture, client, server: ^Context, ep: net.Endpoint) -> (Socket, Error) {
	if f.local {
		s, _, err := socket_pair(l, client, server)
		return s, err
	}
	return connect(l, client, ep)
}

@(private)
pump :: proc(l: ^Loop, t: ^testing.T) {
	start := time.tick_now()
	for l.active > 0 && time.tick_diff(start, time.tick_now()) < 15 * time.Second {
		must(t, loop_run_once(l, 1000))
	}
	testing.expect_value(t, l.active, 0)
}

@(private)
verified :: proc(l: ^Loop, s: Socket, err: Error) {
	f := cast(^Fixture)l.user_data
	testing.expect_value(f.t, err, .None)
	f.count += 1
	if f.count == 1000 {
		close(l, f.listener)
	}
}

@(test)
echo_thousand :: proc(t: ^testing.T) {
	l: Loop
	must(t, loop_init(&l, 2001))
	defer loop_destroy(&l)
	f := Fixture{t = t}
	l.user_data = &f
	ep := net.Endpoint{address = net.IP4_Loopback}
	server, err := echo_server(&l, ep)
	f.local = local_only(t, err)
	if !f.local {
		must(t, err)
		f.listener = server
		port, pe := local_port(&l, server)
		must(t, pe)
		ep.port = port
	}
	msg := [5]u8{0, 1, 2, 254, 255}
	for _ in 0 ..< 1000 {
		if f.local {
			_, err = echo_pair(&l, msg[:], verified)
		} else {
			_, err = echo_client(&l, ep, msg[:], verified)
		}
		if !testing.expect_value(t, err, .None) {
			return
		}
	}
	if f.local {
		testing.expect_value(t, l.active, 2000)
	} else {
		testing.expect_value(t, l.active, 1001)
	}
	pump(&l, t)
	testing.expect_value(t, f.count, 1000)
}

@(private)
fill :: proc(l: ^Loop, s: Socket) {
	f := cast(^Fixture)l.user_data
	if f.sent == 0 {
		limit: i32 = 4096
		p := lookup(l, s)
		if !f.local {
			testing.expect_value(f.t, linux.setsockopt(p.fd, linux.SOL_SOCKET, .SNDBUF, &limit), .NONE)
		}
		must(f.t, cork(l, s))
		n, e := write(l, s, f.payload[:16])
		must(f.t, e)
		testing.expect_value(f.t, n, 16)
		f.sent = n
		// Force a nonfinal MSG_MORE flush before a vectored body.
		small, se := write(l, s, f.payload[f.sent:f.sent + 1024])
		if se == .Backpressure {
			f.count += 1
			f.sent += small
			must(f.t, uncork(l, s))
			return
		}
		must(f.t, se)
		f.sent += small
		// Queue a fresh prefix when the preceding write drained directly.
		if !lookup(l, s).waiting {
			head, he := write(l, s, f.payload[f.sent:f.sent + 8])
			must(f.t, he)
			f.sent += head
		}
	} else {
		f.drained += 1
	}
	n, err := write(l, s, f.payload[f.sent:])
	f.sent += n
	if l.corked == s {
		must(f.t, uncork(l, s))
	}
	if err == .Backpressure {
		p := lookup(l, s)
		testing.expect_value(f.t, p.end - p.start, 1024)
		testing.expect(f.t, f.sent < len(f.payload))
		f.count += 1
		return
	}
	must(f.t, err)
	if !f.local {
		must(f.t, shutdown(l, s))
	}
}

@(private)
consume :: proc(l: ^Loop, s: Socket, data: []u8) {
	f := cast(^Fixture)l.user_data
	if s == f.client {
		f.timed += len(data)
		testing.expect_value(f.t, string(data), "!")
		if f.local {
			close(l, s)
		}
		return
	}
	testing.expect(f.t, len(data) <= len(f.payload) - f.got &&
		bytes.equal(data, f.payload[f.got:f.got + len(data)]))
	f.got += len(data)
	if f.local && f.got == len(f.payload) {
		// Sandboxes that deny shutdown cannot produce a TCP FIN. Verify
		// the entire stream and response before the client closes instead.
		ack := [1]u8{'!'}
		n, e := write(l, s, ack[:])
		must(f.t, e)
		testing.expect_value(f.t, n, 1)
	}
}

@(private)
eof :: proc(l: ^Loop, s: Socket) {
	f := cast(^Fixture)l.user_data
	f.ends += 1
	if f.local {
		testing.expect(f.t, s != f.client)
		close(l, s)
		return
	}
	if s != f.client {
		testing.expect_value(f.t, f.got, len(f.payload))
		ack := [1]u8{'!'}
		n, e := write(l, s, ack[:])
		must(f.t, e)
		testing.expect_value(f.t, n, 1)
		must(f.t, shutdown(l, s))
		close(l, f.listener)
	}
}

@(test)
slow_reader_and_half_close :: proc(t: ^testing.T) {
	l: Loop
	must(t, loop_init(&l, 3))
	defer loop_destroy(&l)
	// No peer read can run until on_open returns. Exceed the capped send
	// buffer and check every retry, including the final bytes before FIN.
	payload := make([]u8, 2 * 1024 * 1024)
	defer delete(payload)
	for &v, i in payload {
		v = u8(i % 251)
	}
	f := Fixture{t = t, payload = payload}
	server := Context{max_backpressure = 1024, on_data = consume, on_end = eof}
	client := Context{max_backpressure = 1024, on_open = fill, on_writable = fill, on_data = consume, on_end = eof}
	ep := serve(&l, &f, &server)
	s, e := dial(&l, &f, &client, &server, ep)
	must(t, e)
	f.client = s
	pump(&l, t)
	testing.expect(t, f.count > 0 && f.drained > 0)
	testing.expect_value(t, f.got, len(payload))
	testing.expect_value(t, f.timed, 1)
	if f.local {
		testing.expect_value(t, f.ends, 1)
	} else {
		testing.expect_value(t, f.ends, 2)
	}
}

@(private)
say :: proc(l: ^Loop, s: Socket) {
	f := cast(^Fixture)l.user_data
	msg := [1]u8{42}
	n, e := write(l, s, msg[:])
	must(f.t, e)
	testing.expect_value(f.t, n, 1)
}

@(private)
close_both :: proc(l: ^Loop, s: Socket, data: []u8) {
	f := cast(^Fixture)l.user_data
	testing.expect_value(f.t, data[0], u8(42))
	data[0] = 99
	testing.expect_value(f.t, l.buffers.receive[32], u8(99))
	ext := cast(^u64)socket_ext(l, s)
	testing.expect_value(f.t, ext^, u64(0))
	ext^ = 77
	f.peer = s
	close(l, f.client)
	close(l, s)
	testing.expect_value(f.t, ext^, u64(77))
	testing.expect(f.t, lookup(l, s) == nil && lookup(l, f.client) == nil)
	_, err := write(l, f.client, data)
	testing.expect_value(f.t, err, .Closed)
	f.count += 1
}

@(private)
close_post :: proc(l: ^Loop, data: rawptr) {
	f := cast(^Fixture)data
	if f.peer != 0 {
		testing.expect(f.t, socket_ext(l, f.peer) != nil)
		f.ends += 1
	}
}

@(test)
close_in_callback_and_reuse :: proc(t: ^testing.T) {
	l: Loop
	must(t, loop_init(&l, 3))
	defer loop_destroy(&l)
	f := Fixture{t = t}
	server := Context{ext_size = 8, on_data = close_both}
	client := Context{on_open = say, max_backpressure = 16}
	ep := serve(&l, &f, &server)
	l.post = close_post
	s, err := dial(&l, &f, &client, &server, ep)
	must(t, err)
	f.client = s
	for _ in 0 ..< 12 {
		must(t, loop_run_once(&l, 500))
		if f.count != 0 {
			break
		}
	}
	testing.expect_value(t, f.count, 1)
	testing.expect_value(t, f.ends, 1)
	testing.expect(t, socket_ext(&l, f.peer) == nil)
	next, e := dial(&l, &f, &client, &server, ep)
	must(t, e)
	testing.expect(t, next != f.client && (next & 0xffff_ffff) == (f.client & 0xffff_ffff))
	must(t, dispatch(&l, f.client, true, true, true))
	testing.expect(t, lookup(&l, next) != nil)
}

@(private)
on_tick :: proc(l: ^Loop, s: Socket) {
	f := cast(^Fixture)l.user_data
	f.timed += 1
}

@(private)
on_minute :: proc(l: ^Loop, s: Socket) {
	f := cast(^Fixture)l.user_data
	f.minutes += 1
	close(l, s)
}

// Hold the peer open so the owner can block until the timerfd fires.
@(private, require_results)
single_endpoint :: proc(l: ^Loop, f: ^Fixture, ctx: ^Context) -> FD {
	_ = serve(l, f, ctx)
	if !f.local {
		return -1
	}
	pair, err := backend_pair()
	if !testing.expect_value(f.t, err, .None) {
		return -1
	}
	f.listener, err = adopt(l, ctx, pair[0], .Open)
	must(f.t, err)
	return pair[1]
}

@(test)
timer_and_coalesced_minutes :: proc(t: ^testing.T) {
	l: Loop
	must(t, loop_init(&l, 1))
	defer loop_destroy(&l)
	f := Fixture{t = t}
	ctx := Context{on_timeout = on_tick, on_long_timeout = on_minute}
	peer := single_endpoint(&l, &f, &ctx)
	defer if peer >= 0 {
		backend_close(peer)
	}
	must(t, timeout(&l, f.listener, 4))
	must(t, long_timeout(&l, f.listener, 1))
	start := time.tick_now()
	for f.timed == 0 && time.tick_diff(start, time.tick_now()) < 6 * time.Second {
		must(t, loop_run_once(&l, 6500))
	}
	testing.expect(t, time.tick_diff(start, time.tick_now()) >= 3 * time.Second)
	testing.expect_value(t, f.timed, 1)
	testing.expect_value(t, f.minutes, 0)
	testing.expect_value(t, sweep(&l, 13), Error.None)
	testing.expect_value(t, f.minutes, 0)
	testing.expect_value(t, sweep(&l, 1), Error.None)
	testing.expect_value(t, f.minutes, 1)
	testing.expect_value(t, f.timed, 1)
}

@(private)
job :: proc(l: ^Loop, data: rawptr) {
	f := cast(^Fixture)data
	testing.expect_value(f.t, sync.current_thread_id(), f.owner_id)
	f.count += 1
	loop_stop(l)
}

@(private)
enqueue :: proc(data: rawptr) {
	state := cast(^Wake_Test)data
	state.err = loop_defer(state.loop, job, state.loop.user_data)
}

@(test)
defer_on_owner :: proc(t: ^testing.T) {
	l: Loop
	must(t, loop_init(&l, 1))
	defer loop_destroy(&l)
	f := Fixture{t = t, owner_id = sync.current_thread_id()}
	l.user_data = &f
	state := Wake_Test{loop = &l}
	worker := thread.create_and_start_with_data(&state, enqueue)
	thread.join(worker)
	thread.destroy(worker)
	must(t, state.err)
	must(t, loop_run(&l))
	testing.expect_value(t, f.count, 1)
}

@(private)
refused :: proc(l: ^Loop, s: Socket) {
	f := cast(^Fixture)l.user_data
	f.count += 1
}

@(test)
connect_error :: proc(t: ^testing.T) {
	l: Loop
	must(t, loop_init(&l, 2))
	defer loop_destroy(&l)
	f := Fixture{t = t}
	server := Context{}
	ep := serve(&l, &f, &server)
	close(&l, f.listener)
	client := Context{on_connect_error = refused}
	if f.local {
		ep.port = 1
		_, denied := connect(&l, &client, ep)
		testing.expect_value(t, denied, .Permission_Denied)
		testing.expect_value(t, l.active, 0)
		testing.expect_value(t, f.count, 0)
		return
	}
	_, err := connect(&l, &client, ep)
	must(t, err)
	pump(&l, t)
	testing.expect_value(t, f.count, 1)
}

@(test)
capacity_and_validation :: proc(t: ^testing.T) {
	l: Loop
	testing.expect_value(t, loop_init(&l, 1, max(int)), .Invalid)
	must(t, loop_init(&l, 1, 0))
	defer loop_destroy(&l)
	f := Fixture{t = t}
	ctx := Context{}
	peer := single_endpoint(&l, &f, &ctx)
	defer if peer >= 0 {
		backend_close(peer)
	}
	ep := net.Endpoint{address = net.IP4_Loopback, port = 1}
	big := Context{ext_size = 1}
	_, invalid := connect(&l, &big, ep)
	testing.expect_value(t, invalid, .Invalid)
	full: Error
	if f.local {
		_, _, full = socket_pair(&l, &ctx, &ctx)
	} else {
		_, full = listen(&l, &ctx, net.Endpoint{address = net.IP4_Loopback})
	}
	testing.expect_value(t, full, .Capacity)
	testing.expect_value(t, timeout(&l, f.listener, 1021), .Invalid)
	testing.expect_value(t, long_timeout(&l, f.listener, 256), .Invalid)
	close(&l, f.listener)
	must(t, loop_run(&l))
}

@(private)
pair_ready :: proc(l: ^Loop, s: Socket) {
	f := cast(^Fixture)l.user_data
	f.count += 1
}

@(test)
local_shutdown_and_stale_writes :: proc(t: ^testing.T) {
	l: Loop
	must(t, loop_init(&l, 2))
	defer loop_destroy(&l)
	f := Fixture{t = t}
	l.user_data = &f
	ctx := Context{on_open = pair_ready}
	a, b, err := socket_pair(&l, &ctx, &ctx)
	must(t, err)
	for _ in 0 ..< 4 {
		if f.count == 2 {
			break
		}
		must(t, loop_run_once(&l, 500))
	}
	testing.expect_value(t, f.count, 2)
	data := [1]u8{'!'}
	result := shutdown(&l, a)
	if result == .Permission_Denied {
		log.warn("shutdown denied. Checking descriptor cleanup after the failed syscall.")
		testing.expect(t, lookup(&l, a) == nil)
	} else {
		must(t, result)
		// The peer can still write back after a successful SHUT_WR.
		testing.expect(t, lookup(&l, a) != nil)
		n, e := write(&l, b, data[:])
		must(t, e)
		testing.expect_value(t, n, 1)
	}
	n, e := write(&l, a, data[:])
	testing.expect_value(t, n, 0)
	testing.expect_value(t, e, .Closed)
	pump(&l, t)
}

@(test)
broken_pipe_does_not_signal_caller :: proc(t: ^testing.T) {
	l: Loop
	must(t, loop_init(&l, 2))
	defer loop_destroy(&l)
	ctx := Context{}
	a, b, err := socket_pair(&l, &ctx, &ctx)
	must(t, err)
	must(t, loop_run_once(&l, 500))
	close(&l, b)
	data: [16384]u8
	n, e := write(&l, a, data[:])
	testing.expect_value(t, n, 0)
	testing.expect_value(t, e, .System)
	testing.expect_value(t, l.active, 0)
}
