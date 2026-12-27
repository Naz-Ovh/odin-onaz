package upstream

import "core:mem"
import "core:testing"

OK_REPLY :: "HTTP/1.1 200 OK\r\nContent-Length: 5\r\n\r\nhello"

@(test)
test_get_and_keep_alive :: proc(t: ^testing.T) {
	r: Rig
	if !rig_start(t, &r) {
		return
	}
	defer rig_stop(&r)
	r.f.reply = OK_REPLY
	for i in 0 ..< 3 {
		p: Probe
		defer probe_free(&p)
		if !run_one(t, &r, &p, "/hi?a=1") {
			return
		}
		testing.expect_value(t, p.err, Error.None)
		testing.expect_value(t, p.status, 200)
		testing.expect_value(t, string(p.body[:]), "hello")
		testing.expect_value(t, p.heads, 1)
		testing.expect_value(t, p.ends, 1)
		testing.expect_value(t, r.f.accepted, 1)
		testing.expect_value(t, client_stats(&r.c).idle, 1)
		_ = i
	}
	testing.expect_value(t, len(r.f.requests), 3)
	testing.expect_value(t, r.f.requests[0].path, "/hi?a=1")
}

@(test)
test_answer_in_single_bytes :: proc(t: ^testing.T) {
	r: Rig
	if !rig_start(t, &r) {
		return
	}
	defer rig_stop(&r)
	r.f.reply = "HTTP/1.1 200 OK\r\nX-A: b\r\nTransfer-Encoding: chunked\r\n\r\n3\r\nabc\r\n2\r\nde\r\n0\r\n\r\n"
	r.f.dribble = true
	p: Probe
	defer probe_free(&p)
	if !run_one(t, &r, &p, "/") {
		return
	}
	testing.expect_value(t, p.err, Error.None)
	testing.expect_value(t, string(p.body[:]), "abcde")
	testing.expect_value(t, string(p.head_text[:]), "X-A: b\nTransfer-Encoding: chunked\n")
	// The connection can be used again.
	r.f.dribble = false
	r.f.reply = OK_REPLY
	probe_reset(&p)
	if !run_one(t, &r, &p, "/") {
		return
	}
	testing.expect_value(t, r.f.accepted, 1)
}

@(test)
test_close_at_every_position :: proc(t: ^testing.T) {
	reply := "HTTP/1.1 200 OK\r\nContent-Length: 5\r\n\r\nhello"
	for pos in 0 ..< len(reply) {
		r: Rig
		if !rig_start(t, &r) {
			return
		}
		r.f.reply, r.f.cutting, r.f.close_at = reply, true, pos
		p: Probe
		if run_one(t, &r, &p, "/") {
			if !testing.expect_value(t, p.err, Error.Closed) {
				testing.expectf(t, false, "at position %d", pos)
			}
			testing.expect_value(t, p.ends, 1)
			testing.expect_value(t, client_stats(&r.c).idle, 0)
		}
		probe_free(&p)
		rig_stop(&r)
	}
	// The whole answer, then close: success, and the connection is gone.
	r: Rig
	if !rig_start(t, &r) {
		return
	}
	defer rig_stop(&r)
	r.f.reply, r.f.close_after = reply, true
	p: Probe
	defer probe_free(&p)
	if run_one(t, &r, &p, "/") {
		testing.expect_value(t, p.err, Error.None)
		pump_for(&r.l, 50)
		testing.expect_value(t, client_stats(&r.c).connections, 0)
	}
}

@(test)
test_bytes_after_the_answer_stop_reuse :: proc(t: ^testing.T) {
	r: Rig
	if !rig_start(t, &r) {
		return
	}
	defer rig_stop(&r)
	r.f.reply, r.f.extra = OK_REPLY, "HTTP/1.1 200 OK\r\n"
	p: Probe
	defer probe_free(&p)
	if !run_one(t, &r, &p, "/") {
		return
	}
	testing.expect_value(t, p.err, Error.None)
	testing.expect_value(t, string(p.body[:]), "hello")
	pump_for(&r.l, 20)
	testing.expect_value(t, client_stats(&r.c).idle, 0)
	probe_reset(&p)
	if run_one(t, &r, &p, "/") {
		testing.expect_value(t, r.f.accepted, 2)
	}
}

@(test)
test_never_answers :: proc(t: ^testing.T) {
	r: Rig
	if !rig_start(t, &r, Options{answer_timeout_ms = 60}) {
		return
	}
	defer rig_stop(&r)
	r.f.silent = true
	p: Probe
	defer probe_free(&p)
	if run_one(t, &r, &p, "/") {
		testing.expect_value(t, p.err, Error.Answer_Timeout)
		testing.expect_value(t, p.ends, 1)
		testing.expect_value(t, client_stats(&r.c).active, 0)
	}
}

@(test)
test_connect_refused_and_failover :: proc(t: ^testing.T) {
	r: Rig
	if !rig_start(t, &r, Options{}, {"http://127.0.0.1:1"}) {
		return
	}
	defer rig_stop(&r)
	r.f.reply = OK_REPLY
	// Several exchanges: every one ends well, because the dead target is left out.
	done := 0
	probes: [6]Probe
	for &p in probes {
		p.counter = &done
		probe_get(&p, "/")
		testing.expect_value(t, start(&r.c, &p.x), Error.None)
	}
	testing.expect(t, pump_until(&r.l, &done, len(probes)), "not all ended")
	for &p in probes {
		testing.expect_value(t, p.err, Error.None)
		probe_free(&p)
	}
	// A single dead target fails.
	c2: Client
	testing.expect_value(t, client_init(&c2, &r.l, {"http://127.0.0.1:1"}), Error.None)
	defer client_destroy(&c2)
	p: Probe
	defer probe_free(&p)
	done = 0
	p.counter = &done
	probe_get(&p, "/")
	testing.expect_value(t, start(&c2, &p.x), Error.None)
	testing.expect(t, pump_until(&r.l, &done, 1), "no end")
	testing.expect_value(t, p.err, Error.Connect_Failed)
}

@(test)
test_targets_are_checked :: proc(t: ^testing.T) {
	r: Rig
	if !rig_start(t, &r) {
		return
	}
	defer rig_stop(&r)
	c: Client
	testing.expect_value(t, client_init(&c, &r.l, {"https://example.com"}), Error.Unsupported_Scheme)
	testing.expect_value(t, client_init(&c, &r.l, {"example.com"}), Error.Bad_Target)
	testing.expect_value(t, client_init(&c, &r.l, {"http://a b"}), Error.Bad_Target)
	testing.expect_value(t, client_init(&c, &r.l, {"http://[::1"}), Error.Bad_Target)
	testing.expect_value(t, client_init(&c, &r.l, {"http://host:99999"}), Error.Bad_Target)
	testing.expect_value(t, client_init(&c, &r.l, {"unix:"}), Error.Bad_Target)
	testing.expect_value(t, client_init(&c, &r.l, {}), Error.Invalid)
	testing.expect_value(t, client_init(&c, &r.l, {"http://127.0.0.1:1", "https://x"}), Error.Unsupported_Scheme)
	testing.expect_value(t, client_init(&c, &r.l, {"http://[::1]:80", "unix:/run/app.sock", "http://127.0.0.1"}), Error.None)
	testing.expect_value(t, c.targets[0].host, "[::1]")
	testing.expect_value(t, c.targets[2].host, "127.0.0.1")
	testing.expect_value(t, c.targets[2].endpoint.port, 80)
	client_destroy(&c)
	testing.expect_value(t, client_init(&c, &r.l, {"http://localhost:8080"}), Error.None)
	testing.expect_value(t, c.targets[0].host, "localhost:8080")
	client_destroy(&c)
}

// A request on a kept connection allocates nothing.
@(test)
test_no_allocation_on_a_kept_connection :: proc(t: ^testing.T) {
	r: Rig
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	// Only the client uses the tracked allocator.
	if !rig_start(t, &r, Options{}, nil, mem.tracking_allocator(&track)) {
		return
	}
	defer rig_stop(&r)
	r.f.reply = OK_REPLY
	p: Probe
	defer probe_free(&p)
	if !run_one(t, &r, &p, "/warm") {
		return
	}
	before := track.total_allocation_count
	for _ in 0 ..< 50 {
		probe_reset(&p)
		if !run_one(t, &r, &p, "/x") {
			return
		}
		testing.expect_value(t, p.err, Error.None)
	}
	testing.expect_value(t, track.total_allocation_count - before, 0)
	testing.expect_value(t, client_stats(&r.c).connections, 1)
}

@(test)
test_reuse_after_close_in_callbacks :: proc(t: ^testing.T) {
	r: Rig
	if !rig_start(t, &r) {
		return
	}
	defer rig_stop(&r)
	r.f.reply = OK_REPLY
	// start from on_end: a chain of exchanges on the same exchange struct.
	p: Probe
	defer probe_free(&p)
	done := 0
	p.counter = &done
	p.user = &r
	p.on_end_hook = proc(p: ^Probe) {
		rig := cast(^Rig)p.user
		if p.counter^ < 5 {
			err := start(&rig.c, &p.x)
			assert(err == .None)
		}
	}
	probe_get(&p, "/")
	testing.expect_value(t, start(&r.c, &p.x), Error.None)
	testing.expect(t, pump_until(&r.l, &done, 5), "chain broken")
	testing.expect_value(t, r.f.accepted, 1)
}
