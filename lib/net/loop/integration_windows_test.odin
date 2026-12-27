#+build windows
package loop

import "core:bytes"
import "core:log"
import "core:net"
import "core:sync"
import win "core:sys/windows"
import "core:testing"
import "core:thread"
import "core:time"

@(private)
Win_Fixture :: struct {
	t: ^testing.T,
	listener, client, peer: Socket,
	count, sent, got, drained, ends, timed, minutes: int,
	payload: []u8,
	owner_id: int,
}

@(private)
Win_Wake_Test :: struct {
	loop: ^Loop,
	err: Error,
}

@(private)
win_must :: proc(t: ^testing.T, err: Error, loc := #caller_location) {
	testing.expect_value(t, err, .None, loc)
}

@(private)
win_pump :: proc(l: ^Loop, t: ^testing.T) {
	start := time.tick_now()
	for l.active > 0 && time.tick_diff(start, time.tick_now()) < 15 * time.Second {
		win_must(t, loop_run_once(l, 1000))
	}
	testing.expect_value(t, l.active, 0)
}

@(private, require_results)
win_serve :: proc(l: ^Loop, f: ^Win_Fixture, ctx: ^Context) -> net.Endpoint {
	l.user_data = f
	ep := net.Endpoint{address = net.IP4_Loopback}
	s, err := listen(l, ctx, ep, true)
	win_must(f.t, err)
	f.listener = s
	port, pe := local_port(l, s)
	win_must(f.t, pe)
	ep.port = port
	return ep
}

@(private)
win_verified :: proc(l: ^Loop, s: Socket, err: Error) {
	f := cast(^Win_Fixture)l.user_data
	testing.expect_value(f.t, err, .None)
	f.count += 1
	if f.count == 1000 {
		close(l, f.listener)
	}
}

@(test)
echo_thousand_windows :: proc(t: ^testing.T) {
	l: Loop
	if !testing.expect_value(t, loop_init(&l, 2001), .None) {
		return
	}
	defer loop_destroy(&l)
	f := Win_Fixture{t = t}
	l.user_data = &f
	ep := net.Endpoint{address = net.IP4_Loopback}
	server, err := echo_server(&l, ep)
	win_must(t, err)
	f.listener = server
	port, pe := local_port(&l, server)
	win_must(t, pe)
	ep.port = port
	msg := [5]u8{0, 1, 2, 254, 255}
	for _ in 0 ..< 1000 {
		_, err = echo_client(&l, ep, msg[:], win_verified)
		if !testing.expect_value(t, err, .None) {
			return
		}
	}
	testing.expect_value(t, l.active, 1001)
	win_pump(&l, t)
	testing.expect_value(t, f.count, 1000)
}

@(private)
win_fill :: proc(l: ^Loop, s: Socket) {
	f := cast(^Win_Fixture)l.user_data
	if f.sent == 0 {
		limit: i32 = 4096
		p := lookup(l, s)
		// Cap the send buffer so the cork and queue paths are exercised.
		testing.expect_value(f.t, win.setsockopt(p.fd.sock, win.SOL_SOCKET, win.SO_SNDBUF, &limit, size_of(limit)), 0)
		win_must(f.t, cork(l, s))
		n, e := write(l, s, f.payload[:16])
		win_must(f.t, e)
		testing.expect_value(f.t, n, 16)
		f.sent = n
		// Force a nonfinal cork flush before a vectored body. Windows has
		// no MSG_MORE, so the flush is a single WSASend of the cork bytes.
		small, se := write(l, s, f.payload[f.sent:f.sent + 1024])
		if se == .Backpressure {
			f.count += 1
			f.sent += small
			win_must(f.t, uncork(l, s))
			return
		}
		win_must(f.t, se)
		f.sent += small
		// Queue a fresh prefix when the preceding write drained directly.
		if !lookup(l, s).waiting {
			head, he := write(l, s, f.payload[f.sent:f.sent + 8])
			win_must(f.t, he)
			f.sent += head
		}
	} else {
		f.drained += 1
	}
	n, err := write(l, s, f.payload[f.sent:])
	f.sent += n
	if l.corked == s {
		win_must(f.t, uncork(l, s))
	}
	if err == .Backpressure {
		p := lookup(l, s)
		testing.expect_value(f.t, p.end - p.start, 1024)
		testing.expect(f.t, f.sent < len(f.payload))
		f.count += 1
		return
	}
	win_must(f.t, err)
	win_must(f.t, shutdown(l, s))
}

@(private)
win_consume :: proc(l: ^Loop, s: Socket, data: []u8) {
	f := cast(^Win_Fixture)l.user_data
	if s == f.client {
		f.timed += len(data)
		testing.expect_value(f.t, string(data), "!")
		return
	}
	testing.expect(f.t, len(data) <= len(f.payload) - f.got &&
		bytes.equal(data, f.payload[f.got:f.got + len(data)]))
	f.got += len(data)
}

@(private)
win_eof :: proc(l: ^Loop, s: Socket) {
	f := cast(^Win_Fixture)l.user_data
	f.ends += 1
	if s != f.client {
		testing.expect_value(f.t, f.got, len(f.payload))
		ack := [1]u8{'!'}
		n, e := write(l, s, ack[:])
		win_must(f.t, e)
		testing.expect_value(f.t, n, 1)
		win_must(f.t, shutdown(l, s))
		close(l, f.listener)
	}
}

@(test)
slow_reader_and_half_close_windows :: proc(t: ^testing.T) {
	l: Loop
	if !testing.expect_value(t, loop_init(&l, 3), .None) {
		return
	}
	defer loop_destroy(&l)
	// No peer read can run until on_open returns. Exceed the capped send
	// buffer and check every retry, including the final bytes before FIN.
	payload := make([]u8, 2 * 1024 * 1024)
	defer delete(payload)
	for &v, i in payload {
		v = u8(i % 251)
	}
	f := Win_Fixture{t = t, payload = payload}
	server := Context{max_backpressure = 1024, on_data = win_consume, on_end = win_eof}
	client := Context{max_backpressure = 1024, on_open = win_fill, on_writable = win_fill, on_data = win_consume, on_end = win_eof}
	ep := win_serve(&l, &f, &server)
	s, e := connect(&l, &client, ep)
	win_must(t, e)
	f.client = s
	win_pump(&l, t)
	testing.expect(t, f.count > 0 && f.drained > 0)
	testing.expect_value(t, f.got, len(payload))
	testing.expect_value(t, f.timed, 1)
	testing.expect_value(t, f.ends, 2)
}

@(private)
win_say :: proc(l: ^Loop, s: Socket) {
	f := cast(^Win_Fixture)l.user_data
	msg := [1]u8{42}
	n, e := write(l, s, msg[:])
	win_must(f.t, e)
	testing.expect_value(f.t, n, 1)
}

@(private)
win_close_both :: proc(l: ^Loop, s: Socket, data: []u8) {
	f := cast(^Win_Fixture)l.user_data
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
win_close_post :: proc(l: ^Loop, data: rawptr) {
	f := cast(^Win_Fixture)data
	if f.peer != 0 {
		testing.expect(f.t, socket_ext(l, f.peer) != nil)
		f.ends += 1
	}
}

@(test)
close_in_callback_and_reuse_windows :: proc(t: ^testing.T) {
	l: Loop
	if !testing.expect_value(t, loop_init(&l, 3), .None) {
		return
	}
	defer loop_destroy(&l)
	f := Win_Fixture{t = t}
	server := Context{ext_size = 8, on_data = win_close_both}
	client := Context{on_open = win_say, max_backpressure = 16}
	ep := win_serve(&l, &f, &server)
	l.post = win_close_post
	s, err := connect(&l, &client, ep)
	win_must(t, err)
	f.client = s
	for _ in 0 ..< 12 {
		win_must(t, loop_run_once(&l, 500))
		if f.count != 0 {
			break
		}
	}
	testing.expect_value(t, f.count, 1)
	testing.expect_value(t, f.ends, 1)
	testing.expect(t, socket_ext(&l, f.peer) == nil)
	next, e := connect(&l, &client, ep)
	win_must(t, e)
	testing.expect(t, next != f.client && (next & 0xffff_ffff) == (f.client & 0xffff_ffff))
	win_must(t, dispatch(&l, f.client, true, true, true))
	testing.expect(t, lookup(&l, next) != nil)
}

@(private)
win_on_tick :: proc(l: ^Loop, s: Socket) {
	f := cast(^Win_Fixture)l.user_data
	f.timed += 1
}

@(private)
win_on_minute :: proc(l: ^Loop, s: Socket) {
	f := cast(^Win_Fixture)l.user_data
	f.minutes += 1
	close(l, s)
}

// Hold the peer open outside the loop so the owner can block on the sweep.
@(private)
win_single_endpoint :: proc(l: ^Loop, f: ^Win_Fixture, ctx: ^Context) -> (FD, bool) {
	pair, err := backend_pair()
	if !testing.expect_value(f.t, err, .None) {
		return {}, false
	}
	s, e := adopt(l, ctx, pair[0], .Open)
	if s == 0 {
		testing.expect_value(f.t, e, .None)
		backend_close(pair[1])
		return {}, false
	}
	win_must(f.t, e)
	f.listener = s
	return pair[1], true
}

@(test)
timer_and_coalesced_minutes_windows :: proc(t: ^testing.T) {
	l: Loop
	if !testing.expect_value(t, loop_init(&l, 1), .None) {
		return
	}
	defer loop_destroy(&l)
	f := Win_Fixture{t = t}
	ctx := Context{on_timeout = win_on_tick, on_long_timeout = win_on_minute}
	peer, held := win_single_endpoint(&l, &f, &ctx)
	defer if held {
		backend_close(peer)
	}
	win_must(t, timeout(&l, f.listener, 4))
	win_must(t, long_timeout(&l, f.listener, 1))
	start := time.tick_now()
	for f.timed == 0 && time.tick_diff(start, time.tick_now()) < 6 * time.Second {
		win_must(t, loop_run_once(&l, 6500))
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
win_job :: proc(l: ^Loop, data: rawptr) {
	f := cast(^Win_Fixture)data
	testing.expect_value(f.t, sync.current_thread_id(), f.owner_id)
	f.count += 1
	loop_stop(l)
}

@(private)
win_enqueue :: proc(data: rawptr) {
	state := cast(^Win_Wake_Test)data
	state.err = loop_defer(state.loop, win_job, state.loop.user_data)
}

@(test)
defer_on_owner_windows :: proc(t: ^testing.T) {
	l: Loop
	if !testing.expect_value(t, loop_init(&l, 1), .None) {
		return
	}
	defer loop_destroy(&l)
	f := Win_Fixture{t = t, owner_id = sync.current_thread_id()}
	l.user_data = &f
	state := Win_Wake_Test{loop = &l}
	worker := thread.create_and_start_with_data(&state, win_enqueue)
	thread.join(worker)
	thread.destroy(worker)
	win_must(t, state.err)
	win_must(t, loop_run(&l))
	testing.expect_value(t, f.count, 1)
}

@(private)
win_wake_thread :: proc(data: rawptr) {
	state := cast(^Win_Wake_Test)data
	state.err = loop_wakeup(state.loop)
}

@(test)
wakeup_from_thread_windows :: proc(t: ^testing.T) {
	l: Loop
	if !testing.expect_value(t, loop_init(&l), .None) {
		return
	}
	defer loop_destroy(&l)
	state := Win_Wake_Test{loop = &l}
	worker := thread.create_and_start_with_data(&state, win_wake_thread)
	start := time.tick_now()
	testing.expect_value(t, loop_run_once(&l, 5000), .None)
	elapsed := time.tick_diff(start, time.tick_now())
	testing.expect(t, elapsed < 4 * time.Second, "wakeup did not interrupt the wait")
	thread.join(worker)
	thread.destroy(worker)
	testing.expect_value(t, state.err, .None)
}

@(private)
win_refused :: proc(l: ^Loop, s: Socket) {
	f := cast(^Win_Fixture)l.user_data
	f.count += 1
}

@(test)
connect_error_windows :: proc(t: ^testing.T) {
	l: Loop
	if !testing.expect_value(t, loop_init(&l, 2), .None) {
		return
	}
	defer loop_destroy(&l)
	f := Win_Fixture{t = t}
	server := Context{}
	ep := win_serve(&l, &f, &server)
	close(&l, f.listener)
	client := Context{on_connect_error = win_refused}
	_, err := connect(&l, &client, ep)
	if err == .System {
		// Windows may report an instantly refused loopback connect
		// synchronously instead of through SO_ERROR on the poll.
		log.warn("connect refusal reported synchronously")
		testing.expect_value(t, l.active, 0)
		testing.expect_value(t, f.count, 0)
		return
	}
	win_must(t, err)
	win_pump(&l, t)
	testing.expect_value(t, f.count, 1)
}

@(test)
capacity_and_validation_windows :: proc(t: ^testing.T) {
	l: Loop
	testing.expect_value(t, loop_init(&l, 1, max(int)), .Invalid)
	if !testing.expect_value(t, loop_init(&l, 1, 0), .None) {
		return
	}
	defer loop_destroy(&l)
	f := Win_Fixture{t = t}
	ctx := Context{}
	peer, held := win_single_endpoint(&l, &f, &ctx)
	defer if held {
		backend_close(peer)
	}
	ep := net.Endpoint{address = net.IP4_Loopback, port = 1}
	big := Context{ext_size = 1}
	_, invalid := connect(&l, &big, ep)
	testing.expect_value(t, invalid, .Invalid)
	_, full := listen(&l, &ctx, net.Endpoint{address = net.IP4_Loopback})
	testing.expect_value(t, full, .Capacity)
	testing.expect_value(t, timeout(&l, f.listener, 1021), .Invalid)
	testing.expect_value(t, long_timeout(&l, f.listener, 256), .Invalid)
	close(&l, f.listener)
	win_must(t, loop_run(&l))
}

@(private)
win_pair_ready :: proc(l: ^Loop, s: Socket) {
	f := cast(^Win_Fixture)l.user_data
	f.count += 1
}

@(test)
local_shutdown_and_stale_writes_windows :: proc(t: ^testing.T) {
	l: Loop
	if !testing.expect_value(t, loop_init(&l, 2), .None) {
		return
	}
	defer loop_destroy(&l)
	f := Win_Fixture{t = t}
	l.user_data = &f
	ctx := Context{on_open = win_pair_ready}
	a, b, err := socket_pair(&l, &ctx, &ctx)
	win_must(t, err)
	for _ in 0 ..< 4 {
		if f.count == 2 {
			break
		}
		win_must(t, loop_run_once(&l, 500))
	}
	testing.expect_value(t, f.count, 2)
	win_must(t, shutdown(&l, a))
	// The peer can still write back after a successful SD_SEND.
	testing.expect(t, lookup(&l, a) != nil)
	data := [1]u8{'!'}
	n, e := write(&l, b, data[:])
	win_must(t, e)
	testing.expect_value(t, n, 1)
	n, e = write(&l, a, data[:])
	testing.expect_value(t, n, 0)
	testing.expect_value(t, e, .Closed)
	win_pump(&l, t)
}

@(test)
broken_pipe_windows :: proc(t: ^testing.T) {
	l: Loop
	if !testing.expect_value(t, loop_init(&l, 2), .None) {
		return
	}
	defer loop_destroy(&l)
	ctx := Context{}
	a, b, err := socket_pair(&l, &ctx, &ctx)
	win_must(t, err)
	win_must(t, loop_run_once(&l, 500))
	close(&l, b)
	// A TCP peer closed with closesocket may accept the first send locally
	// before the RST arrives, unlike an AF_UNIX pair. Keep sending and
	// pumping until the write is refused or the poll closes the socket.
	data: [16384]u8
	rejected := false
	for _ in 0 ..< 8 {
		n, e := write(&l, a, data[:])
		if e == .System {
			testing.expect_value(t, n, 0)
			rejected = true
			break
		}
		if e == .Closed {
			rejected = true
			break
		}
		win_must(t, e)
		win_must(t, loop_run_once(&l, 500))
		if lookup(&l, a) == nil {
			rejected = true
			break
		}
	}
	testing.expect(t, rejected, "write to a closed peer never failed")
	win_pump(&l, t)
	testing.expect_value(t, l.active, 0)
}

@(private)
win_echo_once :: proc(l: ^Loop, s: Socket, err: Error) {
	f := cast(^Win_Fixture)l.user_data
	testing.expect_value(f.t, err, .None)
	f.count += 1
	close(l, f.listener)
}

@(test)
ipv6_loopback_echo_windows :: proc(t: ^testing.T) {
	l: Loop
	if !testing.expect_value(t, loop_init(&l, 3), .None) {
		return
	}
	defer loop_destroy(&l)
	f := Win_Fixture{t = t}
	l.user_data = &f
	ep := net.Endpoint{address = net.IP6_Loopback}
	server, err := echo_server(&l, ep)
	if err != .None {
		log.warn("IPv6 loopback unavailable on this host", err)
		return
	}
	f.listener = server
	port, pe := local_port(&l, server)
	win_must(t, pe)
	ep.port = port
	msg := [2]u8{6, 6}
	_, err = echo_client(&l, ep, msg[:], win_echo_once)
	win_must(t, err)
	win_pump(&l, t)
	testing.expect_value(t, f.count, 1)
}

@(test)
windows_reinit_windows :: proc(t: ^testing.T) {
	l: Loop
	for _ in 0 ..< 3 {
		if !testing.expect_value(t, loop_init(&l, 4), .None) {
			return
		}
		testing.expect_value(t, loop_wakeup(&l), .None)
		testing.expect_value(t, loop_run_once(&l, 1000), .None)
		loop_destroy(&l)
	}
}

@(test)
windows_afd_layout_windows :: proc(t: ^testing.T) {
	testing.expect_value(t, size_of(Afd_Info), 32)
	testing.expect_value(t, offset_of(Afd_Info, base), 16)
	testing.expect_value(t, IOCTL_AFD_POLL, 0x0001_2024)
	testing.expect_value(t, SIO_BASE_HANDLE, 0x4800_0022)
	testing.expect_value(t, AFD_ACCEPT, 0x80)
	testing.expect_value(t, AFD_CONNECT_FAIL, 0x100)
}