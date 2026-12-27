package upstream

import "onaz:net/loop"

// The loop calls these for every socket of the client. The record in the extension tells
// what the socket is doing. None of them runs a callback of the caller from a place that
// is inside a call of the caller; see fail_later.

// on_open: the connection is made. Send the request.
@(private)
on_open :: proc(l: ^loop.Loop, s: loop.Socket) {
	conn := conn_of(l, s)
	if conn == nil || conn.state != .Connecting {
		return
	}
	conn.state = .Busy
	conn.serial += 1
	x := conn.x
	x.phase = .Sending
	begin_request(conn.client, x, s)
}

// on_close runs for every socket that ends, also when we closed it ourselves.
@(private)
on_close :: proc(l: ^loop.Loop, s: loop.Socket) {
	conn := conn_of(l, s)
	if conn == nil {
		return
	}
	c := conn.client
	t := &c.targets[conn.target]
	t.conns -= 1
	x := conn.x
	state := conn.state
	conn.state, conn.x = .Dead, nil
	switch state {
	case .Dead:
	case .Idle:
		remove_idle(c, t, conn, s)
	case .Connecting:
		if x != nil {
			connect_failed(c, x)
		}
	case .Busy:
		// During our own write the caller of write looks at the result itself.
		if x != nil && c.writing == 0 {
			conn_lost(c, x, .Closed)
		}
	}
	// A place is free now, whatever the reason: an exchange that waits may take it.
	if t.wait_head != nil {
		pump(c, t)
	}
}

// on_end: the target closed its side. That ends an answer without a length, and nothing else.
@(private)
on_end :: proc(l: ^loop.Loop, s: loop.Socket) {
	conn := conn_of(l, s)
	if conn == nil {
		return
	}
	if conn.state == .Busy && conn.x != nil {
		x := conn.x
		if .Answered in x.flags && x.framing == .Until_Close {
			finish(conn.client, x, .None, false)
			return
		}
	}
	loop.close(l, s)
}

// on_writable: the queue of a slow target is empty. The caller may send more body.
@(private)
on_writable :: proc(l: ^loop.Loop, s: loop.Socket) {
	conn := conn_of(l, s)
	if conn == nil || conn.state != .Busy || conn.x == nil {
		return
	}
	c, x := conn.client, conn.x
	if .Blocked in x.flags {
		x.flags -= {.Blocked}
		retime(c, x)
		_ = emit_writable(c, x)
	}
}

// on_timeout: a kept connection was idle for too long. A busy one is left alone.
@(private)
on_timeout :: proc(l: ^loop.Loop, s: loop.Socket) {
	conn := conn_of(l, s)
	if conn != nil && conn.state == .Idle {
		loop.close(l, s)
	}
}

@(private)
on_data :: proc(l: ^loop.Loop, s: loop.Socket, data: []u8) {
	conn := conn_of(l, s)
	if conn == nil {
		return
	}
	switch conn.state {
	case .Busy:
		answer_data(conn.client, conn.x, s, data)
	case .Idle, .Connecting, .Dead:
		// The target spoke without being asked. The connection cannot be trusted.
		loop.close(l, s)
	}
}
