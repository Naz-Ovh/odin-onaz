package ws_server

// Send path shared by both roles: codec encoding into a reusable
// scratch buffer, loop writes, overflow buffering past loop
// backpressure, and the public send/end API.
//
// Backpressure model: buffered_amount is exact — net/loop's
// queued_bytes (bounded queue plus cork) plus this package's
// overflow pending bytes. A send that finds the amount already
// above the configured limit is dropped, or closes the connection
// with 1013 when close_on_backpressure_limit is set. Bytes the
// loop accepted are flushed by the loop; pending bytes are retried
// from the writable hook and on_drain fires when they empty.

import loop "onaz:net/loop"
import wc "onaz:net/ws/codec"

// buffered_amount returns the exact bytes accepted for sending but
// not yet reached the kernel: net/loop queued bytes (queue plus
// cork) plus this package's overflow buffer.
buffered_amount :: proc(c: ^Conn) -> int {
	if c == nil {
		return 0
	}
	n := len(c.pending) - c.pending_start
	if n < 0 {
		n = 0
	}
	return loop.queued_bytes(c.loop_ptr, c.sock) + n
}

// raw_write hands data to the loop, buffering any suffix the loop
// could not take. It must not touch c after a loop call that closed
// the socket (cleanup frees c); error paths return immediately.
raw_write :: proc(c: ^Conn, data: []u8) -> Error {
	if c.cleaned {
		return .Closed
	}
	if len(c.pending) - c.pending_start > 0 {
		grown, ok := buf_append(c.pending, data, c.allocator)
		c.pending = grown
		if !ok {
			return .Out_Of_Memory
		}
		return .None
	}
	c.pending_start = 0
	n, lerr := loop.write(c.loop_ptr, c.sock, data)
	if lerr == .Backpressure {
		if n < len(data) {
			grown, ok := buf_append(c.pending, data[n:], c.allocator)
			c.pending = grown
			c.pending_start = 0
			if !ok {
				return .Out_Of_Memory
			}
		}
		return .None
	}
	if lerr != .None {
		return .Closed
	}
	return .None
}

// flush_pending retries overflow bytes after a drain. Called from
// the writable hook; fires on_drain when the overflow empties, or
// finishes write-side shutdown when a close is already pending.
flush_pending :: proc(c: ^Conn) {
	had := len(c.pending) - c.pending_start > 0
	for len(c.pending) - c.pending_start > 0 {
		chunk := c.pending[c.pending_start:]
		n, lerr := loop.write(c.loop_ptr, c.sock, chunk)
		if lerr != .None && lerr != .Backpressure {
			return
		}
		if c.cleaned {
			return
		}
		c.pending_start += n
		if n == 0 || lerr == .Backpressure {
			break
		}
	}
	if len(c.pending) - c.pending_start > 0 {
		return
	}
	c.pending = c.pending[:0]
	c.pending_start = 0
	if c.close_received || c.dead {
		_ = loop.shutdown(c.loop_ptr, c.sock)
		return
	}
	if had && !c.cleaned && c.handlers.on_drain != nil {
		c.handlers.on_drain(c.handlers.user_data, c)
	}
}

// grow_scratch ensures c.enc_scratch holds at least need bytes.
grow_scratch :: proc(c: ^Conn, need: int) -> bool {
	if len(c.enc_scratch) >= need {
		return true
	}
	grown, aerr := make([]u8, need, c.allocator)
	if aerr != nil {
		return false
	}
	delete(c.enc_scratch, c.allocator)
	c.enc_scratch = grown
	return true
}

mask_for :: proc(c: ^Conn) -> ([4]u8, bool) {
	if c.role == .Client {
		return wc.generate_mask_key(), true
	}
	return {}, false
}

// backpressure_check reports whether a data send must be refused
// before encoding. On the close path it initiates end(1013).
over_limit :: proc(c: ^Conn) -> bool {
	if c.bp_limit <= 0 {
		return false
	}
	if buffered_amount(c) <= c.bp_limit {
		return false
	}
	if c.close_on_bp {
		_ = end(c, 1013)
	}
	return true
}

send_message :: proc(c: ^Conn, kind: Message_Kind, data: []u8) -> (Send_Result, Error) {
	if c == nil || c.cleaned || c.dead || c.close_sent || c.state != .Open || !c.codec_ready {
		return .Closed, .Closed
	}
	if c.frag_send_active {
		return .Closed, .Protocol
	}
	if over_limit(c) {
		return .Dropped, .None
	}
	wkind := wc.Message_Kind.Text if kind == .Text else wc.Message_Kind.Binary
	compress := c.deflate_on && len(data) > 0
	need := len(data) + len(data) / 8 + 1024
	mask_key, _ := mask_for(c)
	for _ in 0 ..< 8 {
		if !grow_scratch(c, need) {
			return .Closed, .Out_Of_Memory
		}
		n, cerr := wc.encode_message(&c.codec, c.enc_scratch[:need], wkind, data, mask_key, compress)
		if cerr == .None {
			if werr := raw_write(c, c.enc_scratch[:n]); werr != .None {
				return .Closed, werr
			}
			return .Sent, .None
		}
		if cerr != .Buffer_Too_Small {
			return .Closed, map_codec_error(cerr)
		}
		need *= 2
	}
	return .Closed, .Buffer_Too_Small
}

// send_text sends s as one complete Text frame (compressed when
// permessage-deflate was negotiated). Invalid UTF-8 is Error.UTF8
// and nothing is written.
@(require_results)
send_text :: proc(c: ^Conn, s: string) -> (Send_Result, Error) {
	return send_message(c, .Text, transmute([]u8)s)
}

// send_binary sends b as one complete Binary frame.
@(require_results)
send_binary :: proc(c: ^Conn, b: []u8) -> (Send_Result, Error) {
	return send_message(c, .Binary, b)
}

// send_fragment sends one fragment of a data message [low level].
// The first call for a message passes kind and fin=false; following
// calls continue it (kind is ignored while a fragmented send is in
// progress) and the call with fin=true completes it. Fragments are
// never compressed. Text fragments are UTF-8 validated across
// fragment boundaries. A fragmented send interleaved with
// send_text/send_binary is an error.
@(require_results)
send_fragment :: proc(c: ^Conn, kind: Message_Kind, data: []u8, fin: bool) -> (Send_Result, Error) {
	if c == nil || c.cleaned || c.dead || c.close_sent || c.state != .Open || !c.codec_ready {
		return .Closed, .Closed
	}
	if over_limit(c) {
		return .Dropped, .None
	}
	first := !c.frag_send_active
	opcode: wc.Opcode
	if first {
		opcode = .Text if kind == .Text else .Binary
		c.send_utf8 = {}
	} else {
		opcode = .Continuation
	}
	if first {
		c.frag_text = kind == .Text
	}
	if c.frag_text {
		if !wc.utf8_validate_stream(&c.send_utf8, data) || (fin && !wc.utf8_validate_finish(&c.send_utf8)) {
			c.frag_send_active = false
			c.frag_text = false
			return .Closed, .UTF8
		}
	}
	if !grow_scratch(c, len(data) + 14) {
		return .Closed, .Out_Of_Memory
	}
	mask_key, masked := mask_for(c)
	n, cerr := wc.encode_frame_ex(c.enc_scratch, opcode, data, fin, false, mask_key, masked)
	if cerr != .None {
		return .Closed, map_codec_error(cerr)
	}
	c.frag_send_active = !fin
	if fin {
		c.frag_text = false
	}
	if werr := raw_write(c, c.enc_scratch[:n]); werr != .None {
		return .Closed, werr
	}
	return .Sent, .None
}

// write_control writes one Ping/Pong frame (payload <= 125 bytes).
write_control :: proc(c: ^Conn, opcode: wc.Opcode, payload: []u8) -> Error {
	if c.cleaned || c.dead && opcode != .Pong {
		return .Closed
	}
	buf: [256]u8
	mask_key, masked := mask_for(c)
	n, cerr := wc.encode_frame_ex(buf[:], opcode, payload, true, false, mask_key, masked)
	if cerr != .None {
		return map_codec_error(cerr)
	}
	return raw_write(c, buf[:n])
}

// send_ping sends a Ping control frame (payload at most 125 bytes).
@(require_results)
send_ping :: proc(c: ^Conn, payload: []u8 = nil) -> (Send_Result, Error) {
	if c == nil || c.cleaned || c.dead || c.close_sent || c.state != .Open {
		return .Closed, .Closed
	}
	if len(payload) > wc.MAX_CONTROL_PAYLOAD {
		return .Closed, .Protocol
	}
	if werr := write_control(c, .Ping, payload); werr != .None {
		return .Closed, werr
	}
	return .Sent, .None
}

// send_close_frame writes a Close frame without touching state
// beyond close_sent. code 0 (or 1005 with no reason) is the empty
// Close payload. Internal: callers manage timers and shutdown.
send_close_frame :: proc(c: ^Conn, code: u16, reason: []u8) {
	payload: [wc.MAX_CONTROL_PAYLOAD]u8
	plen := 0
	eff := code
	if eff == 1005 {
		eff = 0
	}
	nw, cerr := wc.encode_close_payload(payload[:], eff, reason)
	if cerr == .None {
		plen = nw
	}
	buf: [256]u8
	mask_key, masked := mask_for(c)
	n, ferr := wc.encode_frame_ex(buf[:], .Close, payload[:plen], true, false, mask_key, masked)
	if ferr != .None {
		return
	}
	c.close_sent = true
	_ = raw_write(c, buf[:n])
}

// end starts the close handshake: it sends a Close frame with code
// and reason (defaults 1000 and empty), arms the close timeout, and
// waits for the peer's Close reply (which completes shutdown). It
// is idempotent. The underlying socket is closed when the peer
// replies or the close timeout fires, whichever is first; the
// on_close handler is notified then (or at the peer's reply).
@(require_results)
end :: proc(c: ^Conn, code: u16 = 1000, reason: string = "") -> Error {
	if c == nil || c.cleaned {
		return .Closed
	}
	if c.close_sent {
		return .None
	}
	if code == 1005 && len(reason) > 0 {
		return .Protocol
	}
	send_close_frame(c, code, transmute([]u8)reason)
	if c.cleaned {
		return .Closed
	}
	c.state = .Closing
	arm_timer(c, .Close, c.close_timeout_secs)
	return .None
}

// terminate closes the underlying socket immediately, discarding
// unsent data. on_close fires with 1006 unless already notified.
terminate :: proc(c: ^Conn) {
	if c == nil || c.cleaned {
		return
	}
	loop.close(c.loop_ptr, c.sock)
}