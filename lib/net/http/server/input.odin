package server

import "onaz:net/http/parse"
import "onaz:net/loop"

@(private)
Head_Step :: enum {
	Ready,
	Need_More,
	Stop,
}

@(private)
Step_Status :: enum {
	Continue,
	Need_More,
	Stop,
}

@(private)
fail_head :: proc (c: ^Conn_State, status: parse.Status) -> (int, Head_Step) {
	switch status {
	case .Too_Large:
		send_error_close(c, 431)
	case .Invalid, .Too_Many_Headers:
		send_error_close(c, 400)
	case .Complete, .Incomplete:
	}
	return 0, .Stop
}

@(private)
parse_head_step :: proc (
	c: ^Conn_State,
	buf: []u8,
	line: ^parse.Request_Line,
) -> (consumed: int, step: Head_Step, hdrs: []parse.Header) {
	x := c.extra
	if x == nil {
		loop.close(&c.server.lp, c.sock)
		return len(buf), .Stop, nil
	}
	storage := c.server.headers_scratch[:]
	max_head := c.server.options.max_head_bytes
	if len(x.head_buf) == 0 {
		n, status := parse.parse_request(buf, line, storage, 0, max_head)
		switch status {
		case .Complete:
			return n, .Ready, storage[:line.header_count]
		case .Incomplete:
			if !dyn_append_bytes(&x.head_buf, buf, c.server.allocator) {
				loop.close(&c.server.lp, c.sock)
				return len(buf), .Stop, nil
			}
			arm_header_timer(c)
			return len(buf), .Need_More, nil
		case .Too_Large, .Invalid, .Too_Many_Headers:
			fconsumed, fstep := fail_head(c, status)
			return fconsumed, fstep, nil
		}
	}
	old_len := len(x.head_buf)
	remain := max_head - old_len
	if remain <= 0 {
		send_error_close(c, 431)
		return 0, .Stop, nil
	}
	add := len(buf)
	if add > remain {
		add = remain
	}
	if add > 0 {
		if !dyn_append_bytes(&x.head_buf, buf[:add], c.server.allocator) {
			loop.close(&c.server.lp, c.sock)
			return 0, .Stop, nil
		}
	}
	n, status := parse.parse_request(x.head_buf[:], line, storage, old_len, max_head)
	switch status {
	case .Complete:
		new_used := n - old_len
		if new_used < 0 {
			new_used = 0
		}
		if new_used > add {
			new_used = add
		}
		return new_used, .Ready, storage[:line.header_count]
	case .Incomplete:
		if len(x.head_buf) >= max_head {
			send_error_close(c, 431)
			return add, .Stop, nil
		}
		arm_header_timer(c)
		return add, .Need_More, nil
	case .Too_Large, .Invalid, .Too_Many_Headers:
		fconsumed, fstep := fail_head(c, status)
		return fconsumed, fstep, nil
	}
	return 0, .Stop, nil
}

@(private)
reset_for_next :: proc (c: ^Conn_State) {
	if c.closed {
		return
	}
	x := c.extra
	if x == nil {
		return
	}
	resp_reset_state(&x.resp)
	x.handler = {}
	x.input_state = .Head
	clear(&x.head_buf)
}

@(private)
finish_body_state :: proc (c: ^Conn_State) {
	x := c.extra
	if x == nil {
		return
	}
	x.body_complete = true
	if x.resp.ended {
		if len(x.resp.pending) > 0 {
			x.input_state = .Wait_Response
			return
		}
		if x.resp.close_after || c.peer_ended {
			x.input_state = .Wait_Response
			begin_shutdown(c)
			return
		}
		reset_for_next(c)
		return
	}
	x.input_state = .Wait_Response
}

@(private)
deliver_body :: proc (c: ^Conn_State, data: []u8, last: bool) {
	x := c.extra
	if x == nil {
		return
	}
	if last {
		// Cancelled before the callback: from here on the server is not waiting for the client.
		x.body_last_sent = true
		if c.timer_kind == .Body {
			cancel_timer(c)
		}
	}
	if x.handler.on_body != nil {
		x.handler.on_body(c.server, &x.req, data, last)
	}
}

@(private)
step_body_length :: proc (c: ^Conn_State, buf: []u8, pos: int) -> (int, Step_Status) {
	x := c.extra
	if x == nil {
		return pos, .Stop
	}
	if x.body_remaining == 0 {
		if !x.body_last_sent {
			if x.handler.on_body != nil {
				x.body_last_sent = true
				x.handler.on_body(c.server, &x.req, nil, true)
			} else {
				x.body_last_sent = true
			}
			if c.closed || c.shutdown_started || c.extra == nil {
				return pos, .Stop
			}
		}
		if x.input_state == .Paused_Length {
			return pos, .Need_More
		}
		finish_body_state(c)
		if c.closed || c.shutdown_started || c.extra == nil {
			return pos, .Stop
		}
		return pos, .Continue
	}
	avail := len(buf) - pos
	if avail <= 0 {
		return pos, .Need_More
	}
	p := pos
	take_u64 := min(x.body_remaining, u64(avail))
	take := int(take_u64)
	last := take_u64 == x.body_remaining
	data := buf[p:p + take]
	p += take
	x.body_remaining -= take_u64
	x.body_bytes += take_u64
	deliver_body(c, data, last)
	if c.closed || c.shutdown_started || c.extra == nil {
		return p, .Stop
	}
	if last {
		if x.input_state == .Paused_Length {
			return p, .Need_More
		}
		finish_body_state(c)
		if c.closed || c.shutdown_started || c.extra == nil {
			return p, .Stop
		}
	}
	return p, .Continue
}

@(private)
step_body_chunked :: proc (c: ^Conn_State, buf: []u8, pos: int) -> (int, Step_Status) {
	x := c.extra
	if x == nil {
		return pos, .Stop
	}
	if pos >= len(buf) {
		return pos, .Need_More
	}
	p := pos
	slice := buf[p:]
	decoded, leftover, status := parse.decode_chunked(&x.chunk_dec, slice)
	switch status {
	case .Invalid:
		reject_request(c, 400)
		return p + len(slice), .Stop
	case .Complete, .Incomplete:
	case .Too_Many_Headers, .Too_Large:
		reject_request(c, 400)
		return p + len(slice), .Stop
	}
	if u64(decoded) > c.server.options.max_body_bytes - x.body_bytes {
		reject_request(c, 413)
		return p + len(slice), .Stop
	}
	complete := status == .Complete
	if decoded > 0 || complete {
		x.body_bytes += u64(decoded)
		deliver_body(c, slice[:decoded], complete)
		if c.closed || c.shutdown_started || c.extra == nil {
			return p + decoded, .Stop
		}
		if c.extra != x {
			return p + decoded, .Stop
		}
	}
	if complete {
		consumed_input := len(slice) - leftover
		if leftover > 0 {
			if !move_overlap_right(slice, consumed_input, decoded, leftover) {
				loop.close(&c.server.lp, c.sock)
				return p + consumed_input, .Stop
			}
		}
		p += consumed_input
		x.body_remaining = 0
		if x.input_state == .Paused_Chunked {
			return p, .Need_More
		}
		finish_body_state(c)
		if c.closed || c.shutdown_started || c.extra == nil {
			return p, .Stop
		}
		return p, .Continue
	}
	return p + len(slice), .Need_More
}

@(private)
send_auto_route_response :: proc (c: ^Conn_State, result: Route_Result, allow: string) -> bool {
	x := c.extra
	if x == nil {
		return false
	}
	h := x.req.resp
	switch result {
	case .Found:
		return true
	case .Method_Not_Allowed:
		if !response_status(h, 405) {
			return false
		}
		if len(allow) > 0 && !response_header(h, "Allow", allow) {
			return false
		}
		body := transmute([]u8)string("Method Not Allowed\n")
		return response_end_with_body(h, body)
	case .Not_Found:
		body := transmute([]u8)string("Not Found\n")
		return response_send(h, 404, body)
	}
	return false
}

@(private)
fill_request :: proc (
	c: ^Conn_State,
	x: ^Conn_Extra,
	line: ^parse.Request_Line,
	headers: []parse.Header,
	cl_value: Maybe(u64),
	has_cl: bool,
	chunked: bool,
	keep_alive: bool,
	expect_continue: bool,
	upgrade: bool,
) {
	path, query := split_target(line.target)
	// Field by field: only what this request changes is written. The chunk
	// decoder and its byte count are reset only for a chunked body, the one
	// place that reads them.
	req := &x.req
	req.server = c.server
	req.sock = c.sock
	req.method = line.method
	req.target = line.target
	req.path = path
	req.query = query
	req.minor_version = line.minor_version
	req.headers = headers
	req.content_length = cl_value
	req.chunked = chunked
	req.keep_alive = keep_alive
	req.expect_continue = expect_continue
	req.upgrade = upgrade
	req.is_head = line.method == "HEAD"
	req.user_data = nil
	req.resp.server = c.server
	req.resp.sock = c.sock
	req.resp.seq = c.seq
	x.resp.active = true
	x.resp.is_head = req.is_head
	// c.draining is the one extra check of a drain: it sits beside c.seq, already loaded here.
	x.resp.close_after = !keep_alive || c.draining
	if chunked {
		x.chunk_dec = {}
		x.body_bytes = 0
		x.body_remaining = 0
		x.body_complete = false
		x.body_last_sent = false
		x.input_state = .Body_Chunked
	} else if has_cl {
		length, _ := cl_value.(u64)
		x.body_remaining = length
		x.body_complete = false
		x.body_last_sent = false
		x.input_state = .Body_Length
	} else {
		x.body_remaining = 0
		x.body_complete = true
		x.body_last_sent = true
		x.input_state = .Wait_Response
	}
}

@(private)
start_100_continue :: proc (c: ^Conn_State) -> bool {
	x := c.extra
	if x == nil {
		return false
	}
	if !x.req.expect_continue || x.resp.started || x.resp.ended || x.resp.head_sent {
		return true
	}
	if x.input_state != .Body_Length && x.input_state != .Body_Chunked &&
	   x.input_state != .Paused_Length && x.input_state != .Paused_Chunked {
		return true
	}
	if !out_emit_str(c, "HTTP/1.1 100 Continue\r\n\r\n") {
		if !c.closed {
			loop.close(&c.server.lp, c.sock)
		}
		return false
	}
	return true
}

@(private)
handle_request_head :: proc (c: ^Conn_State, line: ^parse.Request_Line, headers: []parse.Header, rest: []u8) -> bool {
	x := c.extra
	if x == nil {
		return false
	}
	if c.seq == max(u64) {
		loop.close(&c.server.lp, c.sock)
		return false
	}
	c.seq += 1
	if c.timer_kind == .Header {
		cancel_timer(c)
	}
	hinfo: Request_Header_Info = ---
	scan_request_headers_into(headers, line.minor_version, &hinfo)
	if !hinfo.content_ok {
		send_error_close(c, 400)
		return false
	}
	cl_value := hinfo.content_length
	has_cl := false
	if v, ok := cl_value.(u64); ok {
		has_cl = true
		if v > c.server.options.max_body_bytes {
			fill_request(c, x, line, headers, cl_value, true, false, true, false, false)
			reject_request(c, 413)
			return false
		}
	}
	te_present := hinfo.transfer_present
	te_chunked := hinfo.transfer_chunked
	if te_present && (has_cl || !hinfo.transfer_ok) {
		send_error_close(c, 400)
		return false
	}
	upgrade := hinfo.upgrade_present
	keep_alive := line.minor_version >= 1
	if hinfo.connection_close {
		keep_alive = false
	} else if line.minor_version == 0 && hinfo.connection_keep_alive {
		keep_alive = true
	}
	expect_continue := (te_present || has_cl) && line.minor_version >= 1 && hinfo.expect_continue
	fill_request(c, x, line, headers, cl_value, has_cl, te_present && te_chunked, keep_alive, expect_continue, upgrade)
	if upgrade {
		x.tail = rest
	}
	if upgrade && c.server.upgrade.on_upgrade != nil {
		took := c.server.upgrade.on_upgrade(c.server, c.sock, &x.req, c.server.upgrade.user_data)
		if c.closed || took {
			if took && !c.closed {
				c.upgraded = true
				c.upgrade_user_data = c.server.upgrade.user_data
				cancel_timer(c)
				release_extra(c)
			}
			return false
		}
		if c.extra != x {
			return false
		}
	}
	if c.server.router != nil {
		allow_buf: [64]u8 = ---
		h, result, allow := route_match(c.server.router, x.req.method, x.req.path, allow_buf[:])
		if result == .Found {
			x.handler = h
			x.req.user_data = h.user_data
		} else {
			x.handler = {}
			x.req.user_data = nil
			ok := send_auto_route_response(c, result, allow)
			if !ok && !c.closed {
				loop.close(&c.server.lp, c.sock)
			}
			if c.closed || c.extra != x {
				return false
			}
			x.req.headers = nil
			return true
		}
	} else {
		x.handler = c.server.handler
		x.req.user_data = x.handler.user_data
	}
	if x.handler.on_request == nil {
		if !send_auto_route_response(c, .Not_Found, "") && !c.closed {
			loop.close(&c.server.lp, c.sock)
		}
		if c.closed || c.extra != x {
			return false
		}
		x.req.headers = nil
		return true
	}
	x.handler.on_request(c.server, &x.req)
	if c.closed || c.upgraded || c.extra != x {
		return false
	}
	x.req.headers = nil
	if !start_100_continue(c) {
		return false
	}
	return !c.closed && !c.shutdown_started
}

@(private)
process_buffer :: proc (c: ^Conn_State, buf: []u8) -> int {
	x := c.extra
	if x == nil {
		return 0
	}
	pos := 0
	for {
		if c.closed || c.upgraded || c.shutdown_started || c.extra != x {
			return pos
		}
		switch x.input_state {
		case .Head:
			if pos >= len(buf) {
				return pos
			}
			line: parse.Request_Line
			consumed, step, hdrs := #force_inline parse_head_step(c, buf[pos:], &line)
			pos += consumed
			switch step {
			case .Need_More:
				return pos
			case .Stop:
				return pos
			case .Ready:
			}
			cont := #force_inline handle_request_head(c, &line, hdrs, buf[pos:])
			if c.extra == x {
				clear(&x.head_buf)
			}
			if !cont || c.closed || c.upgraded || c.shutdown_started || c.extra != x {
				return pos
			}
		case .Body_Length:
			new_pos, status := #force_inline step_body_length(c, buf, pos)
			pos = new_pos
			switch status {
			case .Need_More:
				return pos
			case .Stop:
				return pos
			case .Continue:
			}
			if c.extra != x {
				return pos
			}
		case .Body_Chunked:
			new_pos, status := #force_inline step_body_chunked(c, buf, pos)
			pos = new_pos
			switch status {
			case .Need_More:
				return pos
			case .Stop:
				return pos
			case .Continue:
			}
			if c.extra != x {
				return pos
			}
		case .Paused_Length, .Paused_Chunked, .Held_Length, .Held_Chunked:
			return pos
		case .Discard:
			remaining := len(buf) - pos
			if u64(remaining) >= x.body_remaining {
				pos += int(x.body_remaining)
				x.body_remaining = 0
				if loop.pause_read(&c.server.lp, c.sock) != .None {
					loop.close(&c.server.lp, c.sock)
				}
				return pos
			}
			x.body_remaining -= u64(remaining)
			return len(buf)
		case .Wait_Response:
			if x.resp.ended && len(x.resp.pending) == 0 {
				if x.resp.close_after || c.peer_ended {
					begin_shutdown(c)
					return pos
				}
				reset_for_next(c)
				continue
			}
			return pos
		}
	}
}
