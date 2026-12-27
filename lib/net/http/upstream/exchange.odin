package upstream

import "onaz:net/loop"

// start sends the request. `target` is an index into the targets, or -1 for the least busy one.
// An error means the exchange did not start and no callback follows. After .None every
// result, also a failure, comes through on_end, and on_end is the last callback.
@(require_results)
start :: proc(c: ^Client, x: ^Exchange, target := -1) -> Error {
	if c == nil || x == nil || c.lp == nil {
		return .Invalid
	}
	if c.closing {
		return .Closed
	}
	if x.phase != .Idle {
		return .Invalid
	}
	size, flags := check_request(x) or_return
	index := choose_target(c, target) or_return
	mode := Req_Mode.None
	left: u64
	if x.has_body {
		if n, sized := x.body_bytes.(u64); !sized {
			mode = .Chunked
		} else if n > 0 {
			mode, left = .Length, n
		}
	}
	x.client, x.socket = c, 0
	x.timer.run, x.timer.data = timer_run, x
	x.pending, x.head_buf, x.head_len = nil, nil, 0
	x.dec, x.left, x.req_left = {}, 0, left
	x.head_size, x.status, x.target, x.attempts = u32(size), 0, u16(index), 0
	x.err, x.req_mode, x.framing, x.flags = .None, mode, .None, flags
	x.body_finished = false
	if target < 0 {
		x.flags += {.Auto_Target}
	}
	if x.method == "HEAD" {
		x.flags += {.Head_Method}
	}
	if mode == .None {
		x.flags += {.Req_Done}
	}
	x.phase = .Connecting
	active_link(c, x)
	c.targets[index].open += 1
	arm_connect(c, x)
	if err := acquire(c, x); err != .None {
		loop.timer_stop(c.lp, &x.timer)
		clear_buffers(c, x)
		active_unlink(c, x)
		c.targets[x.target].open -= 1
		x.phase = .Idle
		return err
	}
	return .None
}

// abort drops an exchange for a receiver that is gone. No callback follows.
// The caller may free the exchange when abort returns. Data that a callback was given is
// not valid after abort.
abort :: proc(x: ^Exchange) {
	if x == nil || x.client == nil || x.phase == .Idle {
		return
	}
	c := x.client
	t := &c.targets[x.target]
	drop_exchange(c, x)
	pump(c, t)
}

// pause stops reading the answer from the target. The target then slows down by itself.
// The part of the answer that a callback is handling now is still delivered.
pause :: proc(x: ^Exchange) {
	if x == nil || x.client == nil || .Paused in x.flags {
		return
	}
	c := x.client
	switch x.phase {
	case .Idle, .Failed:
		return
	case .Waiting, .Connecting:
		// The pause is applied when the request is on a connection.
		x.flags += {.Paused}
	case .Sending, .Answering:
		x.flags += {.Paused}
		if err := loop.pause_read(c.lp, x.socket); err != .None {
			fail_later(c, x, .Closed)
			return
		}
		retime(c, x)
	}
}

// resume reads the answer again after pause.
resume :: proc(x: ^Exchange) {
	if x == nil || x.client == nil || .Paused not_in x.flags {
		return
	}
	c := x.client
	x.flags -= {.Paused}
	switch x.phase {
	case .Idle, .Failed, .Waiting, .Connecting:
	case .Sending, .Answering:
		if err := loop.resume_read(c.lp, x.socket); err != .None {
			fail_later(c, x, .Closed)
			return
		}
		retime(c, x)
	}
}

// drop_exchange takes an exchange away without a callback. Its connection is closed.
@(private)
drop_exchange :: proc(c: ^Client, x: ^Exchange) {
	detach(c, x, false)
	active_unlink(c, x)
	c.targets[x.target].open -= 1
	x.phase = .Idle
}

// finish ends an exchange from an event of the loop. A connection that is clean goes back
// to the idle list when `reuse` is set. on_end is the last thing that happens. It returns
// false when on_end destroyed the client.
@(private)
finish :: proc(c: ^Client, x: ^Exchange, err: Error, reuse: bool) -> bool {
	t := &c.targets[x.target]
	detach(c, x, reuse)
	active_unlink(c, x)
	t.open -= 1
	x.phase = .Idle
	pump(c, t)
	return emit_end(c, x, err)
}

// detach stops the timer, frees the buffers, leaves every queue and lets go of the connection.
@(private)
detach :: proc(c: ^Client, x: ^Exchange, reuse: bool) {
	loop.timer_stop(c.lp, &x.timer)
	clear_buffers(c, x)
	t := &c.targets[x.target]
	if x.phase == .Failed || .Writable_Due in x.flags {
		queue_remove(&c.deferred_head, &c.deferred_tail, x)
		x.flags -= {.Writable_Due}
	} else if x.phase == .Waiting {
		queue_remove(&t.wait_head, &t.wait_tail, x)
		t.waiting -= 1
	}
	s := x.socket
	x.socket = 0
	if s == 0 {
		return
	}
	conn := conn_of(c.lp, s)
	if conn == nil || conn.x != x || (conn.state != .Busy && conn.state != .Connecting) {
		return
	}
	if reuse && conn.state == .Busy {
		// A paused socket must read again before it waits for the next exchange.
		if .Paused not_in x.flags || loop.resume_read(c.lp, s) == .None {
			release_conn(c, conn, s)
			return
		}
	}
	close_conn(c, conn, s)
}

// fail_later ends an exchange with an error, but tells the caller from the next loop turn.
// It is used where a callback would run inside a call of the caller.
@(private)
fail_later :: proc(c: ^Client, x: ^Exchange, err: Error) {
	if x.phase == .Failed || x.phase == .Idle {
		return
	}
	detach(c, x, false)
	x.err, x.phase = err, .Failed
	queue_push(&c.deferred_head, &c.deferred_tail, x)
	arm_flush(c)
}

// notify_writable_later wakes the caller from the next loop turn: more body may be sent.
@(private)
notify_writable_later :: proc(c: ^Client, x: ^Exchange) {
	if .Writable_Due in x.flags {
		return
	}
	x.flags += {.Writable_Due}
	queue_push(&c.deferred_head, &c.deferred_tail, x)
	arm_flush(c)
}

// arm_connect starts the time for a connection, which also covers a wait for a free one.
@(private)
arm_connect :: proc(c: ^Client, x: ^Exchange) {
	if ms := c.options.connect_timeout_ms; ms > 0 {
		err := loop.timer_start(c.lp, &x.timer, i64(ms))
		assert(err == .None, "upstream: a client is used on the thread of its loop only")
	}
}

// retime sets the answer timer: it runs while the target owes us something and not while we
// wait for the caller or for the receiver. Every sign of life moves it.
@(private)
retime :: proc(c: ^Client, x: ^Exchange) {
	switch x.phase {
	case .Idle, .Failed, .Waiting, .Connecting:
		return
	case .Sending, .Answering:
	}
	owed := x.phase == .Answering || .Blocked in x.flags || .Got_Bytes in x.flags
	if c.options.answer_timeout_ms > 0 && owed && .Paused not_in x.flags {
		err := loop.timer_start(c.lp, &x.timer, i64(c.options.answer_timeout_ms))
		assert(err == .None, "upstream: a client is used on the thread of its loop only")
	} else {
		loop.timer_stop(c.lp, &x.timer)
	}
}

@(private)
timer_run :: proc(l: ^loop.Loop, tm: ^loop.Timer) {
	x := cast(^Exchange)tm.data
	c := x.client
	switch x.phase {
	case .Waiting:
		finish(c, x, .Connect_Timeout, false)
	case .Connecting:
		mark_down(c, &c.targets[x.target])
		finish(c, x, .Connect_Timeout, false)
	case .Sending, .Answering:
		finish(c, x, .Answer_Timeout, false)
	case .Idle, .Failed:
	}
}

// retryable: a kept connection that the target closed meanwhile may be replaced once, when
// no byte of an answer came and a second send cannot do harm.
@(private)
retryable :: proc(x: ^Exchange) -> bool {
	if .Reused not_in x.flags || .Retried in x.flags || .Got_Bytes in x.flags {
		return false
	}
	return .Sent_Any not_in x.flags || (is_safe_method(x.method) && .Body_Started not_in x.flags)
}

// conn_lost handles a connection that ended under a running exchange.
@(private)
conn_lost :: proc(c: ^Client, x: ^Exchange, err: Error) {
	x.socket = 0
	if c.closing {
		return
	}
	if !retryable(x) {
		fail_later(c, x, err)
		return
	}
	x.flags += {.Retried, .Fresh}
	x.flags -= {.Reused, .Sent_Any}
	arm_connect(c, x)
	if aerr := acquire(c, x); aerr != .None {
		fail_later(c, x, aerr)
	}
}

// connect_failed handles a connection that could not be made. Another target may take over.
@(private)
connect_failed :: proc(c: ^Client, x: ^Exchange) {
	x.socket = 0
	if c.closing {
		return
	}
	mark_down(c, &c.targets[x.target])
	if failover(c, x) {
		arm_connect(c, x)
		if err := acquire(c, x); err != .None {
			fail_later(c, x, err)
		}
		return
	}
	fail_later(c, x, .Connect_Failed)
}
