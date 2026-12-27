package upstream

import "core:testing"

// With max_connections reached, exchanges wait in order.
@(test)
test_wait_in_order :: proc(t: ^testing.T) {
	r: Rig
	if !rig_start(t, &r, Options{max_connections = 2}) {
		return
	}
	defer rig_stop(&r)
	r.f.reply, r.f.delay_ms = OK_REPLY, 20
	done := 0
	paths := [5]string{"/0", "/1", "/2", "/3", "/4"}
	probes: [5]Probe
	for &p, i in probes {
		p.counter = &done
		probe_get(&p, "/")
		p.x.path = paths[i]
		testing.expect_value(t, start(&r.c, &p.x), Error.None)
	}
	s := client_stats(&r.c)
	testing.expect_value(t, s.connections, 2)
	testing.expect_value(t, s.waiting, 3)
	testing.expect(t, pump_until(&r.l, &done, 5), "not all ended")
	for &p in probes {
		testing.expect_value(t, p.err, Error.None)
		probe_free(&p)
	}
	testing.expect_value(t, r.f.accepted, 2)
	// The target saw the requests in the order of start.
	for i in 0 ..< 5 {
		testing.expect_value(t, r.f.requests[i].path, paths[i])
	}
}

@(test)
test_waiting_has_a_limit_and_counts_time :: proc(t: ^testing.T) {
	r: Rig
	if !rig_start(t, &r, Options{max_connections = 1, max_waiting = 2, connect_timeout_ms = 60}) {
		return
	}
	defer rig_stop(&r)
	r.f.reply, r.f.delay_ms = OK_REPLY, 200
	done := 0
	probes: [4]Probe
	for &p in probes {
		p.counter = &done
		probe_get(&p, "/")
	}
	testing.expect_value(t, start(&r.c, &probes[0].x), Error.None)
	testing.expect_value(t, start(&r.c, &probes[1].x), Error.None)
	testing.expect_value(t, start(&r.c, &probes[2].x), Error.None)
	testing.expect_value(t, start(&r.c, &probes[3].x), Error.Too_Many_Connections)
	testing.expect_value(t, probes[3].ends, 0)
	// The two that wait run out of time; the one that runs is answered after 200 ms.
	testing.expect(t, pump_until(&r.l, &done, 3), "no end")
	testing.expect_value(t, probes[1].err, Error.Connect_Timeout)
	testing.expect_value(t, probes[2].err, Error.Connect_Timeout)
	testing.expect_value(t, probes[0].err, Error.None)
	testing.expect_value(t, client_stats(&r.c).waiting, 0)
	for &p in probes {
		probe_free(&p)
	}
}

// An exchange moves to another target after a connect failure: the waiters of the first target
// follow it, and nobody waits for a time out while the other target is free.
@(test)
test_waiters_follow_a_failover :: proc(t: ^testing.T) {
	r: Rig
	if !rig_start(t, &r, Options{max_connections = 1, connect_timeout_ms = 1500}, {"http://127.0.0.1:1"}) {
		return
	}
	defer rig_stop(&r)
	r.f.reply = OK_REPLY
	done := 0
	probes: [6]Probe
	for &p in probes {
		p.counter = &done
		probe_get(&p, "/")
		testing.expect_value(t, start(&r.c, &p.x), Error.None)
	}
	testing.expect(t, pump_until(&r.l, &done, len(probes)), "not all ended")
	for &p, i in probes {
		testing.expectf(t, p.err == .None, "exchange %d: %v", i, p.err)
		probe_free(&p)
	}
}

// A connection that dies under an exchange frees its place: the next waiter gets it at once.
@(test)
test_waiter_gets_the_place_of_a_lost_connection :: proc(t: ^testing.T) {
	r: Rig
	if !rig_start(t, &r, Options{max_connections = 1, connect_timeout_ms = 1500}) {
		return
	}
	defer rig_stop(&r)
	r.f.reply, r.f.close_after = "HTTP/1.1 200 OK\r\nContent-Length: 9\r\n\r\nabc", true
	done := 0
	probes: [3]Probe
	for &p in probes {
		p.counter = &done
		probe_get(&p, "/")
		testing.expect_value(t, start(&r.c, &p.x), Error.None)
	}
	testing.expect(t, pump_until(&r.l, &done, len(probes)), "not all ended")
	for &p, i in probes {
		testing.expectf(t, p.err == .Closed, "exchange %d: %v", i, p.err)
		probe_free(&p)
	}
	testing.expect_value(t, client_stats(&r.c).waiting, 0)
}

@(test)
test_max_idle :: proc(t: ^testing.T) {
	r: Rig
	if !rig_start(t, &r, Options{max_idle = 2}) {
		return
	}
	defer rig_stop(&r)
	r.f.reply, r.f.delay_ms = OK_REPLY, 10
	done := 0
	probes: [5]Probe
	for &p in probes {
		p.counter = &done
		probe_get(&p, "/")
		testing.expect_value(t, start(&r.c, &p.x), Error.None)
	}
	testing.expect(t, pump_until(&r.l, &done, 5), "no end")
	pump_for(&r.l, 20)
	s := client_stats(&r.c)
	testing.expect_value(t, s.idle, 2)
	testing.expect_value(t, s.connections, 2)
	for &p in probes {
		probe_free(&p)
	}
}

@(test)
test_idle_connection_is_closed_after_the_time :: proc(t: ^testing.T) {
	r: Rig
	if !rig_start(t, &r, Options{idle_seconds = 1}) {
		return
	}
	defer rig_stop(&r)
	r.f.reply = OK_REPLY
	p := new(Probe)
	defer free(p)
	defer probe_free(p)
	if !run_one(t, &r, p, "/") {
		return
	}
	testing.expect_value(t, client_stats(&r.c).idle, 1)
	pump_for(&r.l, 500)
	testing.expect_value(t, client_stats(&r.c).idle, 1)
	// The loop counts idle time in 4 s ticks, so the close comes between 1 and 5 seconds.
	for _ in 0 ..< 180 {
		if client_stats(&r.c).connections == 0 {
			break
		}
		pump_for(&r.l, 50)
	}
	testing.expect_value(t, client_stats(&r.c).connections, 0)
}

@(test)
test_two_targets_take_turns :: proc(t: ^testing.T) {
	r: Rig
	if !rig_start(t, &r) {
		return
	}
	defer rig_stop(&r)
	r.f.reply = OK_REPLY
	// The same fake is named twice, which makes two targets that each get half of the work.
	buf: [64]u8
	name := fake_target(&r.f, buf[:])
	c2: Client
	testing.expect_value(t, client_init(&c2, &r.l, {name, name}), Error.None)
	defer client_destroy(&c2)
	done := 0
	probes: [6]Probe
	for &p in probes {
		p.counter = &done
		probe_get(&p, "/")
		testing.expect_value(t, start(&c2, &p.x), Error.None)
	}
	testing.expect_value(t, c2.targets[0].open, 3)
	testing.expect_value(t, c2.targets[1].open, 3)
	testing.expect(t, pump_until(&r.l, &done, 6), "no end")
	testing.expect_value(t, client_stats(&c2).connections, 6)
	for &p in probes {
		probe_free(&p)
	}
	// A wanted target is taken as it is, and a wrong index is refused.
	q: Probe
	defer probe_free(&q)
	probe_get(&q, "/")
	testing.expect_value(t, start(&c2, &q.x, 7), Error.Invalid)
	testing.expect_value(t, start(&c2, &q.x, 1), Error.None)
	testing.expect_value(t, c2.targets[1].open, 1)
	done = 0
	q.counter = &done
	testing.expect(t, pump_until(&r.l, &done, 1), "no end")
}

// abort leaves no callback and frees the place.
@(test)
test_abort :: proc(t: ^testing.T) {
	r: Rig
	if !rig_start(t, &r, Options{max_connections = 1}) {
		return
	}
	defer rig_stop(&r)
	r.f.reply, r.f.delay_ms = OK_REPLY, 30
	a, b, c: Probe
	defer probe_free(&a)
	defer probe_free(&b)
	defer probe_free(&c)
	done := 0
	for p in ([]^Probe{&a, &b, &c}) {
		p.counter = &done
		probe_get(p, "/")
		testing.expect_value(t, start(&r.c, &p.x), Error.None)
	}
	abort(&b.x) // Waiting.
	testing.expect_value(t, client_stats(&r.c).waiting, 1)
	abort(&b.x) // Twice is fine.
	abort(&a.x) // Running: its connection is closed, c takes its turn.
	testing.expect(t, pump_until(&r.l, &done, 1), "c did not end")
	pump_for(&r.l, 50)
	testing.expect_value(t, a.ends, 0)
	testing.expect_value(t, b.ends, 0)
	testing.expect_value(t, c.ends, 1)
	testing.expect_value(t, c.err, Error.None)
	testing.expect_value(t, client_stats(&r.c).active, 0)
}

@(private = "file")
abort_probe :: proc(p: ^Probe) {
	abort(&p.x)
}

@(private = "file")
destroy_rig :: proc(p: ^Probe) {
	client_destroy(&(cast(^Rig)p.user).c)
}

@(test)
test_abort_and_destroy_inside_callbacks :: proc(t: ^testing.T) {
	// abort in on_head and in on_body.
	for mode in 0 ..< 2 {
		r: Rig
		if !rig_start(t, &r) {
			return
		}
		r.f.reply = OK_REPLY
		p := new(Probe)
		if mode == 0 {
			p.on_head_hook = abort_probe
		} else {
			p.on_body_hook = abort_probe
		}
		probe_get(p, "/")
		done := 0
		p.counter = &done
		testing.expect_value(t, start(&r.c, &p.x), Error.None)
		pump_for(&r.l, 100)
		testing.expect_value(t, p.ends, 0)
		testing.expect_value(t, p.heads, 1)
		testing.expect_value(t, client_stats(&r.c).active, 0)
		testing.expect_value(t, client_stats(&r.c).connections, 0)
		probe_free(p)
		free(p)
		rig_stop(&r)
	}
	// client_destroy in on_body: every exchange ends with .Closed, then nothing runs.
	r: Rig
	if !rig_start(t, &r) {
		return
	}
	defer rig_stop(&r)
	r.f.reply, r.f.delay_ms = OK_REPLY, 10
	a, b: Probe
	defer probe_free(&a)
	defer probe_free(&b)
	a.user = &r
	a.on_body_hook = destroy_rig
	probe_get(&a, "/")
	probe_get(&b, "/")
	testing.expect_value(t, start(&r.c, &a.x), Error.None)
	testing.expect_value(t, start(&r.c, &b.x), Error.None)
	pump_for(&r.l, 100)
	testing.expect_value(t, a.ends, 1)
	testing.expect_value(t, b.ends, 1)
	testing.expect_value(t, a.err, Error.Closed)
	// b may have been answered a moment before a, in the same batch of events.
	testing.expect(t, b.err == .Closed || b.err == .None, "b ended with an unexpected error")
	testing.expect_value(t, r.c.lp == nil, true)
	// A destroyed client refuses work.
	c: Probe
	defer probe_free(&c)
	probe_get(&c, "/")
	testing.expect_value(t, start(&r.c, &c.x), Error.Invalid)
}

// client_destroy with exchanges in every state ends all of them once.
@(test)
test_destroy_ends_everything :: proc(t: ^testing.T) {
	r: Rig
	if !rig_start(t, &r, Options{max_connections = 1}) {
		return
	}
	defer rig_stop(&r)
	r.f.silent = true
	probes: [3]Probe
	for &p in probes {
		probe_get(&p, "/")
		testing.expect_value(t, start(&r.c, &p.x), Error.None)
	}
	pump_for(&r.l, 20)
	client_destroy(&r.c)
	for &p in probes {
		testing.expect_value(t, p.ends, 1)
		testing.expect_value(t, p.err, Error.Closed)
		probe_free(&p)
	}
}
