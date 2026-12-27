package upstream

import "core:testing"

// on_head_done runs once when the read that brought the head ends before the answer is
// finished, and never when the whole answer came in that read.

abort_in_head_done :: proc(p: ^Probe) {
	abort(&p.x)
}

@(test)
test_head_done_not_called_when_answer_completes_in_one_read :: proc(t: ^testing.T) {
	r: Rig
	if !rig_start(t, &r) {
		return
	}
	defer rig_stop(&r)
	r.f.reply = OK_REPLY
	p: Probe
	defer probe_free(&p)
	if !run_one(t, &r, &p, "/x") {
		return
	}
	testing.expect_value(t, p.err, Error.None)
	testing.expect_value(t, p.heads, 1)
	testing.expect_value(t, p.head_dones, 0)
	testing.expect_value(t, string(p.body[:]), "hello")
}

@(test)
test_head_done_called_when_head_is_dribbled :: proc(t: ^testing.T) {
	r: Rig
	if !rig_start(t, &r) {
		return
	}
	defer rig_stop(&r)
	r.f.reply = OK_REPLY
	r.f.dribble = true
	p: Probe
	defer probe_free(&p)
	if !run_one(t, &r, &p, "/x") {
		return
	}
	testing.expect_value(t, p.err, Error.None)
	testing.expect_value(t, p.heads, 1)
	testing.expect_value(t, p.head_dones, 1)
	testing.expect_value(t, p.body_at_head_done, 0)
	testing.expect_value(t, string(p.body[:]), "hello")
}

@(test)
test_head_done_called_before_chunked_body :: proc(t: ^testing.T) {
	r: Rig
	if !rig_start(t, &r) {
		return
	}
	defer rig_stop(&r)
	r.f.reply = "HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n5\r\nhello\r\n0\r\n\r\n"
	r.f.dribble = true
	p: Probe
	defer probe_free(&p)
	if !run_one(t, &r, &p, "/x") {
		return
	}
	testing.expect_value(t, p.err, Error.None)
	testing.expect_value(t, p.heads, 1)
	testing.expect_value(t, p.head_dones, 1)
	testing.expect_value(t, p.body_at_head_done, 0)
	testing.expect_value(t, string(p.body[:]), "hello")
}

@(test)
test_head_done_may_abort :: proc(t: ^testing.T) {
	r: Rig
	if !rig_start(t, &r) {
		return
	}
	defer rig_stop(&r)
	r.f.reply = OK_REPLY
	r.f.dribble = true
	p: Probe
	defer probe_free(&p)
	p.on_head_done_hook = abort_in_head_done
	probe_get(&p, "/x")
	testing.expect_value(t, start(&r.c, &p.x), Error.None)
	pump_for(&r.l, 200)
	testing.expect_value(t, p.heads, 1)
	testing.expect_value(t, p.head_dones, 1)
	testing.expect_value(t, p.ends, 0)
	testing.expect_value(t, client_stats(&r.c).active, 0)
}
