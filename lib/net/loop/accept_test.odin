#+build linux, windows, darwin
package loop

import "core:log"
import "core:net"
import "core:testing"
import "core:time"

// Serve_Stats counts what the test server saw. Every connection gets one byte back and is closed.
@(private)
Serve_Stats :: struct {
	opened, answered: int,
}

@(private)
serve_open :: proc(l: ^Loop, s: Socket) {
	(cast(^Serve_Stats)l.user_data).opened += 1
}

@(private)
serve_data :: proc(l: ^Loop, s: Socket, data: []u8) {
	reply := [1]u8{'k'}
	(cast(^Serve_Stats)l.user_data).answered += 1
	if n, err := write(l, s, reply[:]); err != .None || n != len(reply) {
		log.error("the test server could not answer")
	}
	close(l, s)
}

// Clients holds the sockets a test dialed, so that only those are closed at the end.
@(private)
Clients :: struct {
	socks: [8]net.TCP_Socket,
	count: int,
}

// clients_dial opens a nonblocking client. The kernel queue takes it, whether or not the loop accepts.
@(private)
clients_dial :: proc(t: ^testing.T, c: ^Clients, ep: net.Endpoint, loc := #caller_location) -> bool {
	sock, derr := net.dial_tcp(ep)
	if !testing.expect(t, derr == nil, "dial failed", loc = loc) {
		return false
	}
	c.socks[c.count] = sock
	c.count += 1
	return testing.expect(t, net.set_blocking(sock, false) == nil, "set_blocking failed", loc = loc)
}

@(private)
clients_close :: proc(c: ^Clients) {
	for i in 0 ..< c.count {
		net.close(c.socks[i])
	}
}

@(private)
clients_ping :: proc(t: ^testing.T, c: ^Clients, index: int, loc := #caller_location) {
	ping := [1]u8{'x'}
	n, err := net.send_tcp(c.socks[index], ping[:])
	testing.expect(t, err == nil && n == 1, "send failed", loc = loc)
}

// clients_answered polls every client for the answer byte. The server wrote it before it closed.
@(private)
clients_answered :: proc(c: ^Clients) -> bool {
	start := time.tick_now()
	for i in 0 ..< c.count {
		buf: [4]u8
		got := false
		for !got && time.tick_since(start) < 5 * time.Second {
			n, err := net.recv_tcp(c.socks[i], buf[:])
			got = err == nil && n == 1 && buf[0] == 'k'
			if err == nil && n == 0 {
				return false
			}
			if !got {
				time.sleep(time.Millisecond)
			}
		}
		if !got {
			return false
		}
	}
	return true
}

// accept_wait runs the loop until the counter reaches want. Ten seconds is only the safety net.
@(private)
accept_wait :: proc(t: ^testing.T, l: ^Loop, counter: ^int, want: int, loc := #caller_location) -> bool {
	start := time.tick_now()
	for counter^ < want {
		if time.tick_since(start) > 10 * time.Second {
			testing.expectf(t, false, "waited for %d, got %d", want, counter^, loc = loc)
			return false
		}
		if !testing.expect_value(t, loop_run_once(l, 20), Error.None, loc = loc) {
			return false
		}
	}
	return true
}

// accept_settle runs a few short waits to show that nothing more happens.
@(private)
accept_settle :: proc(t: ^testing.T, l: ^Loop, loc := #caller_location) {
	for _ in 0 ..< 5 {
		testing.expect_value(t, loop_run_once(l, 10), Error.None, loc = loc)
	}
}

@(private)
is_paused :: proc(l: ^Loop, s: Socket) -> bool {
	p := lookup(l, s)
	return p != nil && p.kind == .Listener && p.ended
}

// accept_listener opens a loopback listener. It reports false when the test cannot go on.
@(private)
accept_listener :: proc(t: ^testing.T, l: ^Loop, ctx: ^Context, ep: ^net.Endpoint) -> (Socket, bool) {
	ep^ = net.Endpoint{address = net.IP4_Loopback}
	s, err := listen(l, ctx, ep^)
	if err == .Permission_Denied {
		log.warn("TCP socket creation denied. Skipping.")
		return 0, false
	}
	if !testing.expect_value(t, err, Error.None) {
		return 0, false
	}
	port, perr := local_port(l, s)
	ep.port = port
	return s, testing.expect_value(t, perr, Error.None)
}

// More clients than slots: the listener pauses, the open connections go on, and the waiting
// clients are accepted once others close. Nobody is dropped.
@(test)
accept_pauses_at_capacity :: proc(t: ^testing.T) {
	l: Loop
	if !testing.expect_value(t, loop_init(&l, 4, 0), Error.None) {
		return
	}
	defer loop_destroy(&l)
	st: Serve_Stats
	l.user_data = &st
	ctx := Context{on_open = serve_open, on_data = serve_data}
	ep: net.Endpoint
	listener, ok := accept_listener(t, &l, &ctx, &ep)
	if !ok {
		return
	}
	c: Clients
	defer clients_close(&c)
	for _ in 0 ..< len(c.socks) {
		if !clients_dial(t, &c, ep) {
			return
		}
	}
	// Clients 3 to 7 speak at once. Clients 0 to 2 are silent and hold the three free slots.
	for i in 3 ..< c.count {
		clients_ping(t, &c, i)
	}
	if !accept_wait(t, &l, &st.opened, 3) {
		return
	}
	accept_settle(t, &l)
	testing.expect_value(t, st.opened, 3)
	testing.expect_value(t, st.answered, 0)
	testing.expect(t, is_paused(&l, listener), "the listener is paused at capacity")
	// Open connections still work while the listener waits.
	for i in 0 ..< 3 {
		clients_ping(t, &c, i)
	}
	if !accept_wait(t, &l, &st.answered, c.count) {
		return
	}
	testing.expect_value(t, st.opened, c.count)
	testing.expect(t, clients_answered(&c), "every client is answered")
}

// Two listeners on one loop pause together and resume together.
@(test)
accept_two_listeners_pause_together :: proc(t: ^testing.T) {
	l: Loop
	if !testing.expect_value(t, loop_init(&l, 4, 0), Error.None) {
		return
	}
	defer loop_destroy(&l)
	st: Serve_Stats
	l.user_data = &st
	ctx := Context{on_open = serve_open, on_data = serve_data}
	first_ep, second_ep: net.Endpoint
	first, ok := accept_listener(t, &l, &ctx, &first_ep)
	if !ok {
		return
	}
	second: Socket
	second, ok = accept_listener(t, &l, &ctx, &second_ep)
	if !ok {
		return
	}
	// Four silent clients, two free slots. Whichever two get in, both listeners pause.
	c: Clients
	defer clients_close(&c)
	if !clients_dial(t, &c, first_ep) || !clients_dial(t, &c, second_ep) ||
	   !clients_dial(t, &c, first_ep) || !clients_dial(t, &c, second_ep) {
		return
	}
	if !accept_wait(t, &l, &st.opened, 2) {
		return
	}
	accept_settle(t, &l)
	testing.expect_value(t, st.opened, 2)
	testing.expect(t, is_paused(&l, first), "the first listener is paused")
	testing.expect(t, is_paused(&l, second), "the second listener is paused")
	for i in 0 ..< c.count {
		clients_ping(t, &c, i)
	}
	if !accept_wait(t, &l, &st.answered, c.count) {
		return
	}
	testing.expect_value(t, st.opened, c.count)
	testing.expect(t, clients_answered(&c), "every client is answered")
}

// A listener closed while it is paused is left alone by the resume that follows.
@(test)
accept_closed_while_paused :: proc(t: ^testing.T) {
	l: Loop
	if !testing.expect_value(t, loop_init(&l, 2, 0), Error.None) {
		return
	}
	defer loop_destroy(&l)
	st: Serve_Stats
	l.user_data = &st
	ctx := Context{on_open = serve_open, on_data = serve_data}
	ep: net.Endpoint
	listener, ok := accept_listener(t, &l, &ctx, &ep)
	if !ok {
		return
	}
	c: Clients
	defer clients_close(&c)
	if !clients_dial(t, &c, ep) || !clients_dial(t, &c, ep) {
		return
	}
	if !accept_wait(t, &l, &st.opened, 1) {
		return
	}
	accept_settle(t, &l)
	testing.expect(t, is_paused(&l, listener), "the listener is paused")
	close(&l, listener)
	clients_ping(t, &c, 0)
	if !accept_wait(t, &l, &st.answered, 1) {
		return
	}
	accept_settle(t, &l)
	testing.expect_value(t, l.paused_top, u32(0))
	testing.expect_value(t, l.active, 0)
	testing.expect_value(t, st.opened, 1)
}
