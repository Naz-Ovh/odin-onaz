#+build darwin
package loop

import "core:bytes"
import "core:log"
import "core:net"
import "core:sync"
import "core:sys/posix"
import "core:testing"
import "core:thread"
import "core:time"

@(private)
Darwin_Fixture :: struct {
	t: ^testing.T,
	listener, client, peer: Socket,
	count, sent, got, drained, ends, timed, minutes: int,
	payload: []u8,
	owner_id: int,
	local: bool,
}

@(private)
Darwin_Wake_Test :: struct {
	loop: ^Loop,
	err: Error,
}

@(private)
darwin_must :: proc(t: ^testing.T, err: Error, loc := #caller_location) {
	testing.expect_value(t, err, .None, loc)
}

// Only a denied socket creation selects IPC. Bind, connect and protocol
// failures on a TCP-capable host remain failures.
@(private)
darwin_local_only :: proc(t: ^testing.T, err: Error) -> bool {
	if err != .Permission_Denied {
		return false
	}
	log.warn("TCP socket creation denied. Exercising local streams only.")
	testing.expect(t, !#config(LOOP_REQUIRE_TCP, false), "TCP required by configuration")
	return true
}

@(private, require_results)
darwin_serve :: proc(l: ^Loop, f: ^Darwin_Fixture, ctx: ^Context) -> net.Endpoint {
	l.user_data = f
	ep := net.Endpoint{address = net.IP4_Loopback}
	s, err := listen(l, ctx, ep, true)
	if darwin_local_only(f.t, err) {
		f.local = true
		return ep
	}
	darwin_must(f.t, err)
	f.listener = s
	port, pe := local_port(l, s)
	darwin_must(f.t, pe)
	ep.port = port
	return ep
}

@(private, require_results)
darwin_dial :: proc(l: ^Loop, f: ^Darwin_Fixture, client, server: ^Context, ep: net.Endpoint) -> (Socket, Error) {
	if f.local {
		s, _, err := socket_pair(l, client, server)
		return s, err
	}
	return connect(l, client, ep)
}

@(private)
darwin_pump :: proc(l: ^Loop, t: ^testing.T) {
	start := time.tick_now()
	for l.active > 0 && time.tick_diff(start, time.tick_now()) < 15 * time.Second {
		darwin_must(t, loop_run_once(l, 1000))
	}
	testing.expect_value(t, l.active, 0)
}

@(private)
darwin_verified :: proc(l: ^Loop, s: Socket, err: Error) {
	f := cast(^Darwin_Fixture)l.user_data
	testing.expect_value(f.t, err, .None)
	f.count += 1
	if f.count == 1000 {
		close(l, f.listener)
	}
}

@(test)
echo_thousand_darwin :: proc(t: ^testing.T) {
	l: Loop
	darwin_must(t, loop_init(&l, 2001))
	defer loop_destroy(&l)
	f := Darwin_Fixture{t = t}
	l.user_data = &f
	ep := net.Endpoint{address = net.IP4_Loopback}
	server, err := echo_server(&l, ep)
	f.local = darwin_local_only(t, err)
	if !f.local {
		darwin_must(t, err)
		f.listener = server
		port, pe := local_port(&l, server)
		darwin_must(t, pe)
		ep.port = port
	}
	msg := [5]u8{0, 1, 2, 254, 255}
	for _ in 0 ..< 1000 {
		if f.local {
			_, err = echo_pair(&l, msg[:], darwin_verified)
		} else {
			_, err = echo_client(&l, ep, msg[:], darwin_verified)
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
	darwin_pump(&l, t)
	testing.expect_value(t, f.count, 1000)
}

@(private)
darwin_fill :: proc(l: ^Loop, s: Socket) {
	f := cast(^Darwin_Fixture)l.user_data
	if f.sent == 0 {
		limit: i32 = 4096
		p := lookup(l, s)
		if !f.local {
			testing.expect_value(f.t, posix.setsockopt(p.fd.fd, posix.SOL_SOCKET,
				.SNDBUF, &limit, posix.socklen_t(size_of(limit))), .OK)
		}
		darwin_must(f.t, cork(l, s))
		n, e := write(l, s, f.payload[:16])
		darwin_must(f.t, e)
		testing.expect_value(f.t, n, 16)
		f.sent = n
		// Force a nonfinal TCP_NOPUSH flush before a vectored body.
		small, se := write(l, s, f.payload[f.sent:f.sent + 1024])
		if se == .Backpressure {
			f.count += 1
			f.sent += small
			darwin_must(f.t, uncork(l, s))
			return
		}
		darwin_must(f.t, se)
		f.sent += small
		// Queue a fresh prefix when the preceding write drained directly.
		if !lookup(l, s).waiting {
			head, he := write(l, s, f.payload[f.sent:f.sent + 8])
			darwin_must(f.t, he)
			f.sent += head
		}
	} else {
		f.drained += 1
	}
	n, err := write(l, s, f.payload[f.sent:])
	f.sent += n
	if l.corked == s {
		darwin_must(f.t, uncork(l, s))
	}
	if err == .Backpressure {
		p := lookup(l, s)
		testing.expect_value(f.t, p.end - p.start, 1024)
		testing.expect(f.t, f.sent < len(f.payload))
		f.count += 1
		return
	}
	darwin_must(f.t, err)
	if !f.local {
		darwin_must(f.t, shutdown(l, s))
	}
}

@(private)
darwin_consume :: proc(l: ^Loop, s: Socket, data: []u8) {
	f := cast(^Darwin_Fixture)l.user_data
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
		darwin_must(f.t, e)
		testing.expect_value(f.t, n, 1)
	}
}

@(private)
darwin_eof :: proc(l: ^Loop, s: Socket) {
	f := cast(^Darwin_Fixture)l.user_data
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
		darwin_must(f.t, e)
		testing.expect_value(f.t, n, 1)
		darwin_must(f.t, shutdown(l, s))
		close(l, f.listener)
	}
}

@(test)
slow_reader_and_half_close_darwin :: proc(t: ^testing.T) {
	l: Loop
	darwin_must(t, loop_init(&l, 3))
	defer loop_destroy(&l)
	// No peer read can run until on_open returns. Exceed the capped send
	// buffer and check every retry, including the final bytes before FIN.
	payload := make([]u8, 2 * 1024 * 1024)
	defer delete(payload)
	for &v, i in payload {
		v = u8(i % 251)
	}
	f := Darwin_Fixture{t = t, payload = payload}
	server := Context{max_backpressure = 1024, on_data = darwin_consume, on_end = darwin_eof}
	client := Context{max_backpressure = 1024, on_open = darwin_fill, on_writable = darwin_fill, on_data = darwin_consume, on_end = darwin_eof}
	ep := darwin_serve(&l, &f, &server)
	s, e := darwin_dial(&l, &f, &client, &server, ep)
	darwin_must(t, e)
	f.client = s
	darwin_pump(&l, t)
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
darwin_say :: proc(l: ^Loop, s: Socket) {
	f := cast(^Darwin_Fixture)l.user_data
	msg := [1]u8{42}
	n, e := write(l, s, msg[:])
	darwin_must(f.t, e)
	testing.expect_value(f.t, n, 1)
}

@(private)
darwin_close_both :: proc(l: ^Loop, s: Socket, data: []u8) {
	f := cast(^Darwin_Fixture)l.user_data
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
darwin_close_post :: proc(l: ^Loop, data: rawptr) {
	f := cast(^Darwin_Fixture)data
	if f.peer != 0 {
		testing.expect(f.t, socket_ext(l, f.peer) != nil)
		f.ends += 1
	}
}

@(test)
close_in_callback_and_reuse_darwin :: proc(t: ^testing.T) {
	l: Loop
	darwin_must(t, loop_init(&l, 3))
	defer loop_destroy(&l)
	f := Darwin_Fixture{t = t}
	server := Context{ext_size = 8, on_data = darwin_close_both}
	client := Context{on_open = darwin_say, max_backpressure = 16}
	ep := darwin_serve(&l, &f, &server)
	l.post = darwin_close_post
	s, err := darwin_dial(&l, &f, &client, &server, ep)
	darwin_must(t, err)
	f.client = s
	for _ in 0 ..< 12 {
		darwin_must(t, loop_run_once(&l, 500))
		if f.count != 0 {
			break
		}
	}
	testing.expect_value(t, f.count, 1)
	testing.expect_value(t, f.ends, 1)
	testing.expect(t, socket_ext(&l, f.peer) == nil)
	next, e := darwin_dial(&l, &f, &client, &server, ep)
	darwin_must(t, e)
	testing.expect(t, next != f.client && (next & 0xffff_ffff) == (f.client & 0xffff_ffff))
	darwin_must(t, dispatch(&l, f.client, true, true, true))
	testing.expect(t, lookup(&l, next) != nil)
}

@(private)
darwin_on_tick :: proc(l: ^Loop, s: Socket) {
	f := cast(^Darwin_Fixture)l.user_data
	f.timed += 1
}

@(private)
darwin_on_minute :: proc(l: ^Loop, s: Socket) {
	f := cast(^Darwin_Fixture)l.user_data
	f.minutes += 1
	close(l, s)
}

// Hold the peer open so the owner can block until the kqueue timer fires.
@(private, require_results)
darwin_single_endpoint :: proc(l: ^Loop, f: ^Darwin_Fixture, ctx: ^Context) -> (peer: FD, held: bool) {
	_ = darwin_serve(l, f, ctx)
	if !f.local {
		return {}, false
	}
	pair, err := backend_pair()
	if !testing.expect_value(f.t, err, .None) {
		return {}, false
	}
	s, e := adopt(l, ctx, pair[0], .Open)
	if !testing.expect_value(f.t, e, .None) {
		backend_close(pair[1])
		return {}, false
	}
	f.listener = s
	return pair[1], true
}

@(test)
timer_and_coalesced_minutes_darwin :: proc(t: ^testing.T) {
	l: Loop
	darwin_must(t, loop_init(&l, 1))
	defer loop_destroy(&l)
	f := Darwin_Fixture{t = t}
	ctx := Context{on_timeout = darwin_on_tick, on_long_timeout = darwin_on_minute}
	peer, held := darwin_single_endpoint(&l, &f, &ctx)
	defer if held {
		backend_close(peer)
	}
	darwin_must(t, timeout(&l, f.listener, 4))
	darwin_must(t, long_timeout(&l, f.listener, 1))
	start := time.tick_now()
	for f.timed == 0 && time.tick_diff(start, time.tick_now()) < 6 * time.Second {
		darwin_must(t, loop_run_once(&l, 6500))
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
darwin_job :: proc(l: ^Loop, data: rawptr) {
	f := cast(^Darwin_Fixture)data
	testing.expect_value(f.t, sync.current_thread_id(), f.owner_id)
	f.count += 1
	loop_stop(l)
}

@(private)
darwin_enqueue :: proc(data: rawptr) {
	state := cast(^Darwin_Wake_Test)data
	state.err = loop_defer(state.loop, darwin_job, state.loop.user_data)
}

@(test)
defer_on_owner_darwin :: proc(t: ^testing.T) {
	l: Loop
	darwin_must(t, loop_init(&l, 1))
	defer loop_destroy(&l)
	f := Darwin_Fixture{t = t, owner_id = sync.current_thread_id()}
	l.user_data = &f
	state := Darwin_Wake_Test{loop = &l}
	worker := thread.create_and_start_with_data(&state, darwin_enqueue)
	thread.join(worker)
	thread.destroy(worker)
	darwin_must(t, state.err)
	darwin_must(t, loop_run(&l))
	testing.expect_value(t, f.count, 1)
}

@(private)
darwin_wake_thread :: proc(data: rawptr) {
	state := cast(^Darwin_Wake_Test)data
	state.err = loop_wakeup(state.loop)
}

@(test)
wakeup_from_thread_darwin :: proc(t: ^testing.T) {
	l: Loop
	darwin_must(t, loop_init(&l))
	defer loop_destroy(&l)
	state := Darwin_Wake_Test{loop = &l}
	worker := thread.create_and_start_with_data(&state, darwin_wake_thread)
	start := time.tick_now()
	testing.expect_value(t, loop_run_once(&l, 5000), .None)
	elapsed := time.tick_diff(start, time.tick_now())
	testing.expect(t, elapsed < 4 * time.Second, "wakeup did not interrupt the wait")
	thread.join(worker)
	thread.destroy(worker)
	testing.expect_value(t, state.err, .None)
}

@(private)
darwin_refused :: proc(l: ^Loop, s: Socket) {
	f := cast(^Darwin_Fixture)l.user_data
	f.count += 1
}

@(test)
connect_error_darwin :: proc(t: ^testing.T) {
	l: Loop
	darwin_must(t, loop_init(&l, 2))
	defer loop_destroy(&l)
	f := Darwin_Fixture{t = t}
	server := Context{}
	ep := darwin_serve(&l, &f, &server)
	close(&l, f.listener)
	client := Context{on_connect_error = darwin_refused}
	if f.local {
		ep.port = 1
		_, denied := connect(&l, &client, ep)
		testing.expect_value(t, denied, .Permission_Denied)
		testing.expect_value(t, l.active, 0)
		testing.expect_value(t, f.count, 0)
		return
	}
	_, err := connect(&l, &client, ep)
	if err == .System {
		// A loopback refusal may be reported synchronously on Darwin.
		log.warn("connect refusal reported synchronously")
		testing.expect_value(t, l.active, 0)
		testing.expect_value(t, f.count, 0)
		return
	}
	darwin_must(t, err)
	darwin_pump(&l, t)
	testing.expect_value(t, f.count, 1)
}

@(test)
capacity_and_validation_darwin :: proc(t: ^testing.T) {
	l: Loop
	testing.expect_value(t, loop_init(&l, 1, max(int)), .Invalid)
	darwin_must(t, loop_init(&l, 1, 0))
	defer loop_destroy(&l)
	f := Darwin_Fixture{t = t}
	ctx := Context{}
	peer, held := darwin_single_endpoint(&l, &f, &ctx)
	defer if held {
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
	darwin_must(t, loop_run(&l))
}

@(private)
darwin_pair_ready :: proc(l: ^Loop, s: Socket) {
	f := cast(^Darwin_Fixture)l.user_data
	f.count += 1
}

@(test)
local_shutdown_and_stale_writes_darwin :: proc(t: ^testing.T) {
	l: Loop
	darwin_must(t, loop_init(&l, 2))
	defer loop_destroy(&l)
	f := Darwin_Fixture{t = t}
	l.user_data = &f
	ctx := Context{on_open = darwin_pair_ready}
	a, b, err := socket_pair(&l, &ctx, &ctx)
	darwin_must(t, err)
	for _ in 0 ..< 4 {
		if f.count == 2 {
			break
		}
		darwin_must(t, loop_run_once(&l, 500))
	}
	testing.expect_value(t, f.count, 2)
	data := [1]u8{'!'}
	result := shutdown(&l, a)
	if result == .Permission_Denied {
		log.warn("shutdown denied. Checking descriptor cleanup after the failed syscall.")
		testing.expect(t, lookup(&l, a) == nil)
	} else {
		darwin_must(t, result)
		// The peer can still write back after a successful SHUT_WR.
		testing.expect(t, lookup(&l, a) != nil)
		n, e := write(&l, b, data[:])
		darwin_must(t, e)
		testing.expect_value(t, n, 1)
	}
	n, e := write(&l, a, data[:])
	testing.expect_value(t, n, 0)
	testing.expect_value(t, e, .Closed)
	darwin_pump(&l, t)
}

@(test)
broken_pipe_does_not_signal_caller_darwin :: proc(t: ^testing.T) {
	l: Loop
	darwin_must(t, loop_init(&l, 2))
	defer loop_destroy(&l)
	ctx := Context{}
	a, b, err := socket_pair(&l, &ctx, &ctx)
	darwin_must(t, err)
	darwin_must(t, loop_run_once(&l, 500))
	close(&l, b)
	data: [16384]u8
	n, e := write(&l, a, data[:])
	testing.expect_value(t, n, 0)
	testing.expect_value(t, e, .System)
	testing.expect_value(t, l.active, 0)
}

@(private)
darwin_echo_once :: proc(l: ^Loop, s: Socket, err: Error) {
	f := cast(^Darwin_Fixture)l.user_data
	testing.expect_value(f.t, err, .None)
	f.count += 1
	close(l, f.listener)
}

@(test)
ipv6_loopback_echo_darwin :: proc(t: ^testing.T) {
	l: Loop
	darwin_must(t, loop_init(&l, 3))
	defer loop_destroy(&l)
	f := Darwin_Fixture{t = t}
	l.user_data = &f
	ep := net.Endpoint{address = net.IP6_Loopback}
	server, err := echo_server(&l, ep)
	if err != .None {
		log.warn("IPv6 loopback unavailable on this host", err)
		return
	}
	f.listener = server
	port, pe := local_port(&l, server)
	darwin_must(t, pe)
	ep.port = port
	msg := [2]u8{6, 6}
	_, err = echo_client(&l, ep, msg[:], darwin_echo_once)
	darwin_must(t, err)
	darwin_pump(&l, t)
	testing.expect_value(t, f.count, 1)
}

@(test)
darwin_reinit_darwin :: proc(t: ^testing.T) {
	l: Loop
	for _ in 0 ..< 3 {
		darwin_must(t, loop_init(&l, 4))
		testing.expect_value(t, loop_wakeup(&l), .None)
		testing.expect_value(t, loop_run_once(&l, 1000), .None)
		loop_destroy(&l)
	}
}
