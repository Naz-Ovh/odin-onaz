package upstream

import "core:time"
import "onaz:net/loop"

// conn_of borrows the record that lives in the extension of a loop socket. It is nil for a
// handle that is stale or from a loop that is gone.
@(private)
conn_of :: #force_inline proc(l: ^loop.Loop, s: loop.Socket) -> ^Conn {
	return cast(^Conn)loop.socket_ext(l, s)
}

// close_conn closes a connection that the client ends on its own account.
@(private)
close_conn :: proc(c: ^Client, conn: ^Conn, s: loop.Socket) {
	conn.state, conn.x = .Dead, nil
	loop.close(c.lp, s)
}

@(private)
pop_idle :: proc(t: ^Target) -> loop.Socket {
	return pop(&t.idle)
}

// remove_idle takes a closed idle connection out of its list in constant time.
@(private)
remove_idle :: proc(c: ^Client, t: ^Target, conn: ^Conn, s: loop.Socket) {
	pos := int(conn.idle_pos)
	last := len(t.idle) - 1
	if pos > last || t.idle[pos] != s {
		return
	}
	moved := pop(&t.idle)
	if pos < last {
		t.idle[pos] = moved
		if mc := conn_of(c.lp, moved); mc != nil {
			mc.idle_pos = u32(pos)
		}
	}
}

// release_conn keeps a clean connection for the next exchange, or closes it when the
// list is full.
@(private)
release_conn :: proc(c: ^Client, conn: ^Conn, s: loop.Socket) {
	t := &c.targets[conn.target]
	if c.closing || len(t.idle) >= c.options.max_idle {
		close_conn(c, conn, s)
		return
	}
	err := loop.Error.None
	if c.idle_ticks > 0 {
		err = loop.timeout(c.lp, s, c.idle_ticks)
	} else if c.idle_minutes > 0 {
		err = loop.long_timeout(c.lp, s, c.idle_minutes)
	}
	if err != .None {
		close_conn(c, conn, s)
		return
	}
	pos := len(t.idle)
	if _, aerr := append(&t.idle, s); aerr != nil {
		close_conn(c, conn, s)
		return
	}
	conn.x, conn.idle_pos, conn.state = nil, u32(pos), .Idle
}

// bind puts an exchange on a connection that is ready.
@(private)
bind :: proc(x: ^Exchange, conn: ^Conn, s: loop.Socket, reused: bool) {
	conn.state, conn.x = .Busy, x
	conn.serial += 1
	x.socket, x.phase = s, .Sending
	if reused {
		x.flags += {.Reused}
	} else {
		x.flags -= {.Reused}
	}
}

// map_connect_error turns the error of a failed loop.connect into ours.
@(private)
map_connect_error :: proc(err: loop.Error) -> Error {
	#partial switch err {
	case .Capacity:
		return .Too_Many_Connections
	case .Allocation:
		return .Out_Of_Memory
	}
	return .Connect_Failed
}

// open_conn starts a new connection for x. The result of the connect comes as an event.
@(private)
open_conn :: proc(c: ^Client, x: ^Exchange) -> Error {
	t := &c.targets[x.target]
	s: loop.Socket
	err: loop.Error
	if t.unix {
		s, err = loop.connect_unix(c.lp, &c.ctx, t.path)
	} else {
		s, err = loop.connect(c.lp, &c.ctx, t.endpoint)
	}
	if err != .None {
		if err != .Capacity && err != .Allocation {
			mark_down(c, t)
		}
		return map_connect_error(err)
	}
	conn := conn_of(c.lp, s)
	conn^ = Conn {
		client = c,
		x      = x,
		serial = 1,
		target = x.target,
		state  = .Connecting,
	}
	t.conns += 1
	x.socket, x.phase = s, .Connecting
	x.flags -= {.Reused}
	return .None
}

// failover moves an exchange to another target after the first one failed. Only a target
// that the client chose may change, and each target is tried once.
@(private)
failover :: proc(c: ^Client, x: ^Exchange) -> bool {
	if .Auto_Target not_in x.flags || int(x.attempts) + 1 >= len(c.targets) {
		return false
	}
	x.attempts += 1
	c.targets[x.target].open -= 1
	index, _ := choose_target(c, -1)
	x.target = u16(index)
	c.targets[index].open += 1
	return true
}

// enqueue makes x wait for a free connection of its target, in order.
@(private)
enqueue :: proc(c: ^Client, x: ^Exchange) -> Error {
	t := &c.targets[x.target]
	if t.waiting >= c.options.max_waiting {
		return .Too_Many_Connections
	}
	queue_push(&t.wait_head, &t.wait_tail, x)
	t.waiting += 1
	x.phase = .Waiting
	return .None
}

// acquire gives x a connection: a kept one, a new one, or a place in the queue.
// An error means x is not placed anywhere. A kept connection that turns out dead is
// handled by conn_lost, so a .None can also mean that x already failed for later.
@(private, require_results)
acquire :: proc(c: ^Client, x: ^Exchange) -> Error {
	for {
		if c.closing {
			return .Closed
		}
		t := &c.targets[x.target]
		if .Auto_Target in x.flags && c.down_count > 0 && target_is_down(c, t, time.tick_now()) && failover(c, x) {
			continue
		}
		if .Fresh not_in x.flags && len(t.idle) > 0 {
			s := pop_idle(t)
			conn := conn_of(c.lp, s)
			bind(x, conn, s, true)
			begin_request(c, x, s)
			return .None
		}
		if .Fresh in x.flags && t.conns >= c.options.max_connections && len(t.idle) > 0 {
			// A new connection must replace a kept one.
			s := pop_idle(t)
			if conn := conn_of(c.lp, s); conn != nil {
				close_conn(c, conn, s)
			}
		}
		if t.conns < c.options.max_connections {
			err := open_conn(c, x)
			if err == .None {
				return .None
			}
			if err == .Connect_Failed && failover(c, x) {
				continue
			}
			return err
		}
		return enqueue(c, x)
	}
}

// pump gives free connections to the exchanges that wait, oldest first.
@(private)
pump :: proc(c: ^Client, t: ^Target) {
	if c.pumping || c.closing {
		return
	}
	c.pumping = true
	defer c.pumping = false
	for t.wait_head != nil && (len(t.idle) > 0 || t.conns < c.options.max_connections) {
		x := t.wait_head
		queue_remove(&t.wait_head, &t.wait_tail, x)
		t.waiting -= 1
		x.phase = .Connecting
		if err := acquire(c, x); err != .None {
			fail_later(c, x, err)
		}
	}
}
