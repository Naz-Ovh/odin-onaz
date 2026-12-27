package server

import "onaz:net/loop"

// A client that connected but sent nothing yet may have a request in its socket buffer.
// It gets one timer tick (up to 4 s) to show it, then it is closed.
@(private)
DRAIN_FRESH_SECONDS :: 1

// server_drain is thread-safe: it queues the drain on the owner thread. From then on the loop
// takes no new client, a connection without a request in progress is closed, and every running
// request ends its connection after the answer. server_run returns .None when the last
// connection is gone. server_stop is still the hard stop and ends a drain at once.
@(require_results)
server_drain :: proc (s: ^Server) -> loop.Error {
	if s == nil || !s.initialized {
		return .Invalid
	}
	return loop.loop_defer(&s.lp, drain_job, nil)
}

// conn_busy tells if a request of this connection is in progress, from a partly read head
// to the last byte of the answer.
@(private)
conn_busy :: proc (c: ^Conn_State) -> bool {
	x := c.extra
	if x == nil {
		return false
	}
	r := &x.resp
	return r.active || r.ended || len(r.pending) > 0 || r.send_file.file != nil ||
	       x.input_state != .Head || len(x.head_buf) > 0 || len(x.carry) > 0
}

// drain_conn applies the drain to one connection. It may close it, which changes Server.conns.
@(private)
drain_conn :: proc (s: ^Server, c: ^Conn_State) {
	c.draining = true
	if c.closed || c.upgraded || c.shutdown_started || c.shutdown_pending {
		return
	}
	if conn_busy(c) {
		// Before the head is sent this adds Connection: close; afterwards only the close counts.
		c.extra.resp.close_after = true
		return
	}
	if loop.queued_bytes(&s.lp, c.sock) > 0 {
		// The last answer is still on its way. A close now would cut it, so only a FIN follows it.
		cancel_timer(c)
		begin_shutdown(c)
		return
	}
	if c.seq == 0 {
		cancel_timer(c)
		arm_timer(c, .Idle, DRAIN_FRESH_SECONDS)
		return
	}
	loop.close(&s.lp, c.sock)
}

// drain_job runs on the loop thread. The queued clients of the listener are taken first, because
// closing the listener would reset them; their requests are answered like any other.
@(private)
drain_job :: proc (l: ^loop.Loop, data: rawptr) {
	_ = data
	s := cast(^Server)l.user_data
	if s == nil || s.draining {
		return
	}
	s.draining = true
	if s.listening && s.listener != 0 {
		if err := loop.drain_listener(l, s.listener); err != .None && s.drain_error == .None {
			s.drain_error = err
		}
		s.listener = 0
	}
	// Backwards: closing a connection moves the last entry into its place, which was visited.
	for i := len(s.conns) - 1; i >= 0; i -= 1 {
		if i < len(s.conns) {
			drain_conn(s, s.conns[i])
		}
	}
}

// close_all_conns closes every connection, so each unfinished request hears on_aborted once.
@(private)
close_all_conns :: proc (s: ^Server) {
	for i := len(s.conns) - 1; i >= 0; i -= 1 {
		if i < len(s.conns) {
			loop.close(&s.lp, s.conns[i].sock)
		}
	}
}
