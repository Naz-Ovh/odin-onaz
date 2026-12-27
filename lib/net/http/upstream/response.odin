package upstream

import "onaz:net/http/parse"
import "onaz:net/loop"

@(private)
Step :: enum u8 {
	Need_More, // All bytes are used; wait for more.
	Final, // The final head was delivered.
	Info, // A 1xx head was skipped.
	Done, // The answer is complete.
	Gone, // A callback ended the exchange or destroyed the client. Touch nothing.
	Bad, // The answer is broken.
	No_Memory,
}

// still_ours tells whether the exchange is still on the same connection after a callback.
@(private)
still_ours :: proc(c: ^Client, s: loop.Socket, x: ^Exchange, serial: u32) -> bool {
	conn := conn_of(c.lp, s)
	return conn != nil && conn.state == .Busy && conn.x == x && conn.serial == serial
}

// answer_data takes bytes that arrived on a busy connection. The bytes are in the buffer of the
// loop and are used in place: no copy and no allocation unless a head arrives in pieces.
@(private)
answer_data :: proc(c: ^Client, x: ^Exchange, s: loop.Socket, data: []u8) {
	serial := conn_of(c.lp, s).serial
	x.flags += {.Got_Bytes}
	data := data
	for {
		step := Step.Final
		head_now := false
		if .Answered not_in x.flags {
			step = head_step(c, x, s, serial, &data)
			if step == .Final {
				head_now = true
			}
		}
		if step == .Final {
			step = body_step(c, x, s, serial, &data)
		}
		switch step {
		case .Info:
			continue
		case .Final, .Need_More:
			if head_now {
				// The head strings die with this read: the caller sends or copies them now.
				if !emit_head_done(c, x) || !still_ours(c, s, x, serial) {
					return
				}
				clear_head(c, x)
			}
			retime(c, x)
		case .Done:
			// Bytes after a complete answer, or a request that is not complete, forbid reuse.
			reuse := .Keep_Alive in x.flags && len(data) == 0 && .Early not_in x.flags
			deferred := take_head_buf(x)
			alloc := c.allocator
			finish(c, x, .None, reuse)
			free_bytes(deferred, alloc)
		case .Gone:
		case .Bad:
			deferred := take_head_buf(x)
			alloc := c.allocator
			finish(c, x, .Bad_Answer, false)
			free_bytes(deferred, alloc)
		case .No_Memory:
			deferred := take_head_buf(x)
			alloc := c.allocator
			finish(c, x, .Out_Of_Memory, false)
			free_bytes(deferred, alloc)
		}
		return
	}
}

// head_append adds bytes of a partial head to the buffer of the exchange.
@(private, require_results)
head_append :: proc(c: ^Client, x: ^Exchange, data: []u8) -> bool {
	need := x.head_len + len(data)
	if need > len(x.head_buf) {
		buf := alloc_bytes(max(need, 2 * len(x.head_buf), 512), c.allocator) or_return
		copy(buf, x.head_buf[:x.head_len])
		free_bytes(x.head_buf, c.allocator)
		x.head_buf = buf
	}
	copy(x.head_buf[x.head_len:], data)
	x.head_len = need
	return true
}

// head_step reads the answer head. A head that comes whole is parsed in the loop buffer.
@(private)
head_step :: proc(c: ^Client, x: ^Exchange, s: loop.Socket, serial: u32, data: ^[]u8) -> Step {
	if len(data^) == 0 {
		return .Need_More
	}
	max_head := c.options.max_head_bytes
	storage: [parse.MAX_HEADERS]parse.Header = ---
	line: parse.Response_Line
	old := x.head_len
	buf := data^
	if old > 0 {
		if !head_append(c, x, data^[:min(len(data^), max(max_head - old, 0))]) {
			return .No_Memory
		}
		buf = x.head_buf[:x.head_len]
	}
	n, status := parse.parse_response(buf, &line, storage[:], old, max_head)
	switch status {
	case .Incomplete:
		if old == 0 && !head_append(c, x, data^) {
			return .No_Memory
		}
		data^ = nil
		return .Bad if x.head_len >= max_head else .Need_More
	case .Invalid, .Too_Many_Headers, .Too_Large:
		return .Bad
	case .Complete:
	}
	used := max(n - old, 0)
	if used > len(data^) {
		return .Bad
	}
	data^ = data^[used:]
	code := int(line.status)
	headers := storage[:line.header_count]
	if code < 200 {
		// 100 Continue and the like come before the real answer. 101 was never asked for.
		clear_head(c, x)
		return .Info if code != 101 else .Bad
	}
	if !frame_answer(x, &line, headers) {
		return .Bad
	}
	x.status = u16(code)
	x.flags += {.Answered}
	x.phase = .Answering
	if .Req_Done not_in x.flags {
		// The target answered before it got the whole request: stop sending, do not reuse.
		x.flags += {.Early}
		x.flags -= {.Keep_Alive}
		free_bytes(x.pending, c.allocator)
		x.pending = nil
	}
	if !emit_head(c, x, code, line.reason, headers) {
		return .Gone
	}
	if !still_ours(c, s, x, serial) {
		return .Gone
	}
	// The head buffer stays alive: body and end callbacks of this read may still read
	// the head strings. answer_data frees it when the read is handled.
	return .Final
}

@(private)
clear_head :: proc(c: ^Client, x: ^Exchange) {
	free_bytes(x.head_buf, c.allocator)
	x.head_buf, x.head_len = nil, 0
}

// take_head_buf detaches the partial-head buffer of x, so the caller can free it after
// the callbacks of this read have read the head strings.
@(private)
take_head_buf :: proc(x: ^Exchange) -> []u8 {
	buf := x.head_buf
	x.head_buf, x.head_len = nil, 0
	return buf
}

// frame_answer decides how the body ends and whether the connection can be used again.
// It refuses an answer with two lengths, or with a length and chunks. One walk over the
// headers folds the length, the transfer coding and the Connection tokens together.
@(private)
frame_answer :: proc(x: ^Exchange, line: ^parse.Response_Line, headers: []parse.Header) -> bool {
	seen_length := false
	length_value: u64
	// The client never sends TE, so the only coding that may come is exactly one `chunked`,
	// counted over all Transfer-Encoding lines. Any other coding cannot be undone here.
	te_present, te_items := false, 0
	closing, keep := false, false
	for h in headers {
		switch len(h.name) {
		case 10:
			if fold_equal(h.name, "connection") {
				rest := h.value
				for len(rest) > 0 {
					token := next_token(&rest)
					closing ||= fold_equal(token, "close")
					keep ||= fold_equal(token, "keep-alive")
				}
			}
		case 14:
			if fold_equal(h.name, "content-length") {
				value, parsed := parse.parse_u64_decimal(h.value)
				if !parsed || (seen_length && value != length_value) {
					return false
				}
				seen_length, length_value = true, value
			}
		case 17:
			if fold_equal(h.name, "transfer-encoding") {
				te_present = true
				rest := h.value
				for len(rest) > 0 {
					if !fold_equal(next_token(&rest), "chunked") {
						return false
					}
					te_items += 1
				}
				if len(h.value) == 0 {
					return false
				}
			}
		}
	}
	if te_present && (seen_length || te_items != 1) {
		return false
	}
	code := line.status
	switch {
	case .Head_Method in x.flags || code == 204 || code == 304:
		x.framing = .None
	case te_present:
		x.framing = .Chunked
	case seen_length:
		x.framing = .Length
		x.left = length_value
	case:
		x.framing = .Until_Close
	}
	if x.framing == .Chunked {
		x.dec = {
			consume_trailer = true,
		}
	}
	if !closing && (line.minor_version >= 1 || keep) && x.framing != .Until_Close {
		x.flags += {.Keep_Alive}
	}
	return true
}

// body_step hands the body bytes to the caller as they come.
@(private)
body_step :: proc(c: ^Client, x: ^Exchange, s: loop.Socket, serial: u32, data: ^[]u8) -> Step {
	piece: []u8
	step := Step.Need_More
	switch x.framing {
	case .None:
		return .Done
	case .Length:
		take := min(x.left, u64(len(data^)))
		piece, data^ = data^[:take], data^[take:]
		x.left -= take
		if x.left == 0 {
			step = .Done
		}
	case .Chunked:
		if len(data^) == 0 {
			return .Need_More
		}
		decoded, leftover, status := parse.decode_chunked(&x.dec, data^)
		switch status {
		case .Invalid, .Too_Many_Headers, .Too_Large:
			return .Bad
		case .Incomplete:
			piece, data^ = data^[:decoded], nil
		case .Complete:
			piece, data^ = data^[:decoded], data^[decoded:decoded + leftover]
			step = .Done
		}
	case .Until_Close:
		piece, data^ = data^, nil
	}
	if len(piece) > 0 {
		x.body_finished = step == .Done
		if !emit_body(c, x, piece) || !still_ours(c, s, x, serial) {
			return .Gone
		}
	}
	return step
}
