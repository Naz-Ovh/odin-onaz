#+build linux, windows, darwin
package loop

import "core:net"
import "core:testing"

// Clients that wait in the kernel queue are taken by drain_listener, with no loop run in between.
// The listener is gone afterwards, and the clients still get their answers.
@(test)
drain_takes_the_queue :: proc(t: ^testing.T) {
	l: Loop
	if !testing.expect_value(t, loop_init(&l, 8, 0), Error.None) {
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
	for _ in 0 ..< 3 {
		if !clients_dial(t, &c, ep) {
			return
		}
	}
	for i in 0 ..< c.count {
		clients_ping(t, &c, i)
	}
	testing.expect_value(t, drain_listener(&l, listener), Error.None)
	testing.expect_value(t, st.opened, 3)
	testing.expect(t, lookup(&l, listener) == nil, "the listener is closed")
	testing.expect_value(t, l.active, 3)
	if !accept_wait(t, &l, &st.answered, 3) {
		return
	}
	testing.expect(t, clients_answered(&c), "every client is answered")
	// Nobody queues on a closed listener.
	late, derr := net.dial_tcp(ep)
	if derr == nil {
		net.close(late)
	}
	testing.expect(t, derr != nil, "a late client is refused")
}

// A listener that is paused has no room to take clients, so drain_listener only closes it.
@(test)
drain_closes_a_paused_listener :: proc(t: ^testing.T) {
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
	testing.expect_value(t, drain_listener(&l, listener), Error.None)
	testing.expect(t, lookup(&l, listener) == nil, "the listener is closed")
	accept_settle(t, &l)
	testing.expect_value(t, st.opened, 1)
	testing.expect_value(t, l.paused_top, u32(0)) // No resume tries a closed listener.
}

// Only a listener can be drained, and only once.
@(test)
drain_rejects_other_sockets :: proc(t: ^testing.T) {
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
	if !clients_dial(t, &c, ep) {
		return
	}
	if !accept_wait(t, &l, &st.opened, 1) {
		return
	}
	testing.expect_value(t, drain_listener(&l, 0), Error.Invalid)
	testing.expect_value(t, drain_listener(&l, listener), Error.None)
	testing.expect_value(t, drain_listener(&l, listener), Error.Invalid)
}
