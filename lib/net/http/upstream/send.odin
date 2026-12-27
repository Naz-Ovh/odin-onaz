package upstream

import "onaz:net/loop"

// write_raw gives bytes to the loop and takes them all, or reports why not. It counts the
// call, so on_close knows that the caller of write looks at the result itself.
@(private, require_results)
write_raw :: proc(c: ^Client, s: loop.Socket, data: []u8) -> loop.Error {
	if len(data) == 0 {
		return .None
	}
	c.writing += 1
	n, err := loop.write(c.lp, s, data)
	c.writing -= 1
	if err == .None && n != len(data) {
		return .Backpressure
	}
	return err
}

@(private)
map_write_error :: proc(err: loop.Error) -> Error {
	#partial switch err {
	case .Allocation:
		return .Out_Of_Memory
	case .Backpressure:
		return .Too_Large
	}
	return .Closed
}

// begin_request writes the head on a connection that is ready, then the body that waits.
@(private)
begin_request :: proc(c: ^Client, x: ^Exchange, s: loop.Socket) {
	t := &c.targets[x.target]
	need := int(x.head_size) + len(t.host) + 16
	stack: [STACK_HEAD]u8 = ---
	buf := stack[:]
	if need > len(stack) {
		ok: bool
		if buf, ok = scratch_for(c, need); !ok {
			fail_later(c, x, .Out_Of_Memory)
			return
		}
	}
	n := build_head(x, t.host, buf)
	if err := write_raw(c, s, buf[:n]); err != .None {
		head_failed(c, x, s)
		return
	}
	x.flags += {.Sent_Any}
	if .Paused in x.flags {
		if loop.pause_read(c.lp, s) != .None {
			fail_later(c, x, .Closed)
			return
		}
	}
	if .Req_Done in x.flags {
		x.phase = .Answering
		retime(c, x)
		return
	}
	if len(x.pending) > 0 {
		flush_pending(c, x, s)
		return
	}
	retime(c, x)
	if .Blocked in x.flags {
		notify_writable_later(c, x)
	}
}

// head_failed: the head could not be written, so the connection is closed and nothing was sent.
@(private)
head_failed :: proc(c: ^Client, x: ^Exchange, s: loop.Socket) {
	conn := conn_of(c.lp, s)
	if conn != nil && conn.state == .Busy && conn.x == x {
		close_conn(c, conn, s)
	}
	conn_lost(c, x, .Closed)
}

// flush_pending writes the body that was taken before the connection was ready.
@(private)
flush_pending :: proc(c: ^Client, x: ^Exchange, s: loop.Socket) {
	data := x.pending
	last := .Pending_Last in x.flags
	x.pending = nil
	x.flags -= {.Pending_Last}
	sent_all, err := write_piece(c, x, s, data, last)
	free_bytes(data, c.allocator)
	if err != .None {
		fail_later(c, x, err)
		return
	}
	if sent_all && .Blocked in x.flags {
		notify_writable_later(c, x)
	}
	retime(c, x)
}

// write_piece frames and writes one piece of the request body. Every failure is fatal.
@(private, require_results)
write_piece :: proc(c: ^Client, x: ^Exchange, s: loop.Socket, data: []u8, last: bool) -> (sent_all: bool, err: Error) {
	werr := loop.Error.None
	switch x.req_mode {
	case .Length:
		werr = write_raw(c, s, data)
	case .Chunked:
		werr = write_chunk(c, s, data, last)
	case .None:
		return false, .Invalid
	}
	if werr != .None {
		return false, map_write_error(werr)
	}
	if last {
		x.flags += {.Req_Done}
		x.phase = .Answering
	}
	return loop.queued_bytes(c.lp, s) == 0, .None
}

// write_chunk writes `size CRLF data CRLF` and, for the last piece, the closing `0 CRLF CRLF`.
// A piece that fits goes out in one write.
@(private, require_results)
write_chunk :: proc(c: ^Client, s: loop.Socket, data: []u8, last: bool) -> loop.Error {
	stack: [STACK_HEAD]u8 = ---
	h := Head_Out{buf = stack[:]}
	small := len(data) + 40 <= len(stack)
	if len(data) > 0 {
		put_number(&h, u64(len(data)), 16)
		put(&h, "\r\n")
		if small {
			h.n += copy(h.buf[h.n:], data)
		} else {
			if err := write_raw(c, s, h.buf[:h.n]); err != .None {
				return err
			}
			if err := write_raw(c, s, data); err != .None {
				return err
			}
			h.n = 0
		}
		put(&h, "\r\n")
	}
	if last {
		put(&h, "0\r\n\r\n")
	}
	return write_raw(c, s, h.buf[:h.n])
}

// pending_append keeps a piece of body until the connection is ready.
@(private, require_results)
pending_append :: proc(c: ^Client, x: ^Exchange, data: []u8) -> Error {
	need := len(x.pending) + len(data)
	if need > 2 * MAX_PIECE {
		return .Too_Large
	}
	buf, ok := alloc_bytes(need, c.allocator)
	if !ok {
		return .Out_Of_Memory
	}
	copy(buf, x.pending)
	copy(buf[len(x.pending):], data)
	free_bytes(x.pending, c.allocator)
	x.pending = buf
	return .None
}

// send_body sends a piece of the request body. The client takes all of `data`: bytes that
// the target cannot take yet wait in a queue. `sent_all == false` means: send no more until
// on_writable. After the last piece it is always true. An error other than .Too_Large ends
// the exchange; on_end then follows with the same error. `.Too_Large` refuses the piece
// and keeps the exchange: wait for on_writable and send it again.
@(require_results)
send_body :: proc(x: ^Exchange, data: []u8, last: bool) -> (sent_all: bool, err: Error) {
	if x == nil || x.client == nil {
		return false, .Aborted
	}
	c := x.client
	switch x.phase {
	case .Idle, .Failed:
		return false, .Aborted
	case .Waiting, .Connecting, .Sending, .Answering:
	}
	if x.req_mode == .None {
		return false, .Invalid
	}
	if .Req_Done in x.flags || .Early in x.flags {
		return false, .Aborted
	}
	if len(data) > MAX_PIECE {
		return false, .Too_Large
	}
	ready := x.phase == .Sending
	if ready && loop.queued_bytes(c.lp, x.socket) + len(data) + 64 > QUEUE_CAP {
		x.flags += {.Blocked}
		return false, .Too_Large
	}
	last := last
	switch x.req_mode {
	case .Length:
		if u64(len(data)) > x.req_left || (last && u64(len(data)) != x.req_left) {
			fail_later(c, x, .Invalid)
			return false, .Invalid
		}
		x.req_left -= u64(len(data))
		last = x.req_left == 0
	case .Chunked:
		if len(data) == 0 && !last {
			return .Blocked not_in x.flags, .None
		}
	case .None:
	}
	x.flags += {.Body_Started}
	if !ready {
		if err = pending_append(c, x, data); err != .None {
			fail_later(c, x, err)
			return false, err
		}
		if last {
			x.flags += {.Pending_Last}
			return true, .None
		}
		x.flags += {.Blocked}
		return false, .None
	}
	sent_all, err = write_piece(c, x, x.socket, data, last)
	if err != .None {
		fail_later(c, x, err)
		return false, err
	}
	if !sent_all {
		x.flags += {.Blocked}
	}
	retime(c, x)
	return sent_all || last, .None
}
