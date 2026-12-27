package ws_server

// Send path shared by both roles: frame encoding, loop writes, the batch of the chunk being
// read (see buffers.odin), overflow buffering past loop backpressure, and the send/end API.
//
// Backpressure model: buffered_amount is exact — net/loop's
// queued_bytes (bounded queue plus cork) plus this package's
// overflow pending bytes. A send that finds the amount already
// above the configured limit is dropped, or closes the connection
// with 1013 when close_on_backpressure_limit is set. Bytes the
// loop accepted are flushed by the loop; pending bytes are retried
// from the writable hook and on_drain fires when they empty.

import "base:intrinsics"
import loop "onaz:net/loop"
import wc "onaz:net/ws/codec"

pending_bytes :: #force_inline proc(c: ^Conn) -> int {
	if c.ext == nil {
		return 0
	}
	return len(c.ext.pending) - c.ext.pending_start
}

// buffered_amount returns the exact bytes accepted for sending but
// not yet reached the kernel: net/loop queued bytes (queue plus
// cork) plus this package's overflow buffer. A pending batch of the
// chunk being read is written first, so the amount includes it.
buffered_amount :: proc(c: ^Conn) -> int {
	if c == nil {
		return 0
	}
	_ = flush_batch(c)
	return loop.queued_bytes(c.loop_ptr, c.sock) + pending_bytes(c)
}

raw_write_append :: proc(c: ^Conn, data: []u8) -> Error {
	if !ensure_ext(c) {
		return .Out_Of_Memory
	}
	e := c.ext
	grown, ok := buf_append(e.pending, data, conn_allocator(c))
	e.pending = grown
	if !ok {
		return .Out_Of_Memory
	}
	return .None
}

// write_now hands data to the loop and keeps the suffix the loop could not take. It must not
// touch c after a loop call that closed the socket; error paths return at once.
@(require_results)
write_now :: #force_inline proc(c: ^Conn, data: []u8) -> Error {
	if pending_bytes(c) > 0 {
		return raw_write_append(c, data)
	}
	n, lerr := loop.write(c.loop_ptr, c.sock, data)
	if lerr == .Backpressure {
		if n < len(data) {
			if err := raw_write_append(c, data[n:]); err != .None {
				return err
			}
			c.ext.pending_start = 0
		}
		return .None
	}
	if lerr != .None {
		return .Closed
	}
	return .None
}

// raw_write sends encoded bytes: into the batch while the chunk of c is read, else at once.
@(require_results)
raw_write :: proc(c: ^Conn, data: []u8) -> Error {
	if c.cleaned {
		return .Closed
	}
	hub := conn_hub(c)
	if hub != nil && hub.buffers.batch_owner == c {
		if dst, ok := batch_space(c, &hub.buffers, len(data)); ok {
			copy(dst, data)
			return .None
		}
		if err := flush_batch(c); err != .None {
			return err
		}
		if c.cleaned {
			return .Closed
		}
		// This write passes the batch, so the limit must ask the loop again.
		hub.buffers.batch_queued = -1
	}
	return write_now(c, data)
}

// write_scattered writes a header and a large payload in one send, without copying the
// payload: the header goes into the cork of the loop and the payload follows it.
@(require_results)
write_scattered :: proc(c: ^Conn, head, data: []u8) -> Error {
	if err := flush_batch(c); err != .None {
		return err
	}
	if c.cleaned {
		return .Closed
	}
	l := c.loop_ptr
	s := c.sock
	if hub := conn_hub(c); hub != nil {
		hub.buffers.batch_queued = -1
	}
	corked := loop.cork(l, s) == .None
	err := write_now(c, head)
	if err == .None && !c.cleaned {
		err = write_now(c, data)
	}
	if corked && !c.cleaned {
		_ = loop.uncork(l, s)
	}
	return err
}

// flush_pending retries overflow bytes after a drain. Called from
// the writable hook; fires on_drain when the overflow empties, or
// finishes write-side shutdown when a close is already pending.
flush_pending :: proc(c: ^Conn) {
	if c.ext == nil {
		return
	}
	e := c.ext
	had := len(e.pending) - e.pending_start > 0
	for len(e.pending) - e.pending_start > 0 {
		chunk := e.pending[e.pending_start:]
		n, lerr := loop.write(c.loop_ptr, c.sock, chunk)
		if lerr != .None && lerr != .Backpressure {
			return
		}
		if c.cleaned {
			return
		}
		e.pending_start += n
		if n == 0 || lerr == .Backpressure {
			break
		}
	}
	if len(e.pending) - e.pending_start > 0 {
		return
	}
	delete(e.pending, conn_allocator(c))
	e.pending = nil
	e.pending_start = 0
	if c.close_received || c.dead {
		_ = loop.shutdown(c.loop_ptr, c.sock)
		return
	}
	h := conn_handlers(c)
	if had && !c.cleaned && h.on_drain != nil {
		h.on_drain(h.user_data, c)
	}
	maybe_release_idle_ext(c)
}

mask_for :: proc(c: ^Conn) -> ([4]u8, bool) {
	if c.role == .Client {
		return wc.generate_mask_key(), true
	}
	return {}, false
}

// over_limit reports whether a data send must be refused before
// encoding. On the close path it initiates end(1013).
over_limit :: #force_inline proc(c: ^Conn) -> bool {
	if c.bp_limit <= 0 {
		return false
	}
	queued: int
	if hub := conn_hub(c); hub != nil && hub.buffers.batch_owner == c {
		if hub.buffers.batch_queued < 0 {
			hub.buffers.batch_queued = loop.queued_bytes(c.loop_ptr, c.sock) + pending_bytes(c)
		}
		queued = hub.buffers.batch_queued + hub.buffers.batch_len
	} else {
		queued = loop.queued_bytes(c.loop_ptr, c.sock) + pending_bytes(c)
	}
	if queued <= c.bp_limit {
		return false
	}
	// The batch is not yet with the kernel, which may take all of it.
	if buffered_amount(c) <= c.bp_limit {
		return false
	}
	if c.close_on_bp {
		_ = end(c, 1013)
	}
	return true
}

// send_pub_frame writes one shared, already framed server delivery to
// c. Uncompressed deliveries hand the shared frame straight to the loop;
// deflate connections still encode per connection through send_message
// (the frame header is parsed back off to recover the raw payload).
send_pub_frame :: proc(c: ^Conn, job: Pending_Publish) {
	frame := job.data
	if c == nil || len(frame) < 2 || c.cleaned || c.dead || c.close_sent || c.state != .Open || !c.codec_ready {
		return
	}
	if c.ext != nil && c.ext.frag_send_active {
		return
	}
	hlen := 2
	switch frame[1] & 0x7f {
	case 126:
		hlen = 4
	case 127:
		hlen = 10
	case:
	}
	if len(frame) < hlen {
		return
	}
	if c.deflate_on && len(frame) > hlen {
		if frame[0] & 0x40 != 0 {
			if over_limit(c) {
				return
			}
			_ = raw_write(c, frame)
			return
		}
		_, _ = send_message(c, job.kind, frame[hlen:])
		return
	}
	if over_limit(c) {
		return
	}
	_ = raw_write(c, frame)
}

// copy_small_bytes copies a short slice inline without the runtime
// copy call. Bounds: callers pass len(dst) >= len(src); each unaligned
// 8/4-byte load and store stays inside both slices for any alignment.
copy_small_bytes :: #force_inline proc(dst, src: []u8) {
	n := len(src)
	i := 0
	for i + 8 <= n {
		v := intrinsics.unaligned_load((^u64)(&src[i]))
		intrinsics.unaligned_store((^u64)(&dst[i]), v)
		i += 8
	}
	if i + 4 <= n {
		v := intrinsics.unaligned_load((^u32)(&src[i]))
		intrinsics.unaligned_store((^u32)(&dst[i]), v)
		i += 4
	}
	for i < n {
		dst[i] = src[i]
		i += 1
	}
}

// header_len_for returns the RFC 6455 server (unmasked) header size.
header_len_for :: #force_inline proc(n: int) -> int {
	if n <= 125 {
		return 2
	}
	if n <= 0xffff {
		return 4
	}
	return 10
}

// write_data_header writes an unfragmented, uncompressed, unmasked
// server data frame header (fin=1, rsv1=0) into dst and returns its
// length. dst must hold at least header_len_for(n) bytes.
write_data_header :: #force_inline proc(dst: []u8, n: int, is_text: bool) -> int {
	dst[0] = 0x80 | u8(wc.Opcode.Text if is_text else wc.Opcode.Binary)
	if n <= 125 {
		dst[1] = u8(n)
		return 2
	}
	if n <= 0xffff {
		dst[1] = 126
		dst[2] = u8(n >> 8)
		dst[3] = u8(n)
		return 4
	}
	dst[1] = 127
	v := u64(n)
	for i in 0 ..< 8 {
		dst[2 + i] = u8(v >> uint(56 - 8 * i))
	}
	return 10
}

// send_server_plain writes an uncompressed server data frame. While the chunk of c is read,
// the frame is built in the batch (one copy). Outside that it is built in the loop's scratch
// for one write. A payload from LARGE_SEND on is written without being copied.
@(require_results)
send_server_plain :: #force_inline proc(c: ^Conn, kind: Message_Kind, data: []u8) -> (Send_Result, Error) {
	if kind == .Text && !wc.utf8_validate(data) {
		return .Closed, .UTF8
	}
	n := len(data)
	is_text := kind == .Text
	hn := header_len_for(n)
	total := hn + n
	if total >= LARGE_SEND {
		hdr: [10]u8
		_ = write_data_header(hdr[:], n, is_text)
		if werr := write_scattered(c, hdr[:hn], data); werr != .None {
			return .Closed, werr
		}
		return .Sent, .None
	}
	if c.cleaned {
		return .Closed, .Closed
	}
	if hub := conn_hub(c); hub != nil && hub.buffers.batch_owner == c {
		if dst, ok := batch_space(c, &hub.buffers, total); ok {
			write_frame(dst, data, hn, is_text)
			return .Sent, .None
		}
		return .Closed, c.cleaned ? .Closed : .Out_Of_Memory
	}
	dst, own, ok := scratch_take(c, total)
	if !ok {
		return .Closed, .Out_Of_Memory
	}
	write_frame(dst, data, hn, is_text)
	allocator := conn_allocator(c)
	werr := raw_write(c, dst)
	if own {
		delete(dst, allocator)
	}
	if werr != .None {
		return .Closed, werr
	}
	return .Sent, .None
}

// write_frame writes header and payload into dst, which has hn + len(data) bytes.
write_frame :: #force_inline proc(dst, data: []u8, hn: int, is_text: bool) {
	n := len(data)
	_ = write_data_header(dst, n, is_text)
	if n > 32 {
		copy(dst[hn:], data)
	} else if n > 0 {
		copy_small_bytes(dst[hn:], data)
	}
}

// send_message_encoded is the compressed/client send path: codec
// encoding into the loop's scratch, growing it if needed.
@(require_results)
send_message_encoded :: proc(c: ^Conn, kind: Message_Kind, data: []u8) -> (Send_Result, Error) {
	wkind := wc.Message_Kind.Text if kind == .Text else wc.Message_Kind.Binary
	compress := c.deflate_on && len(data) > 0
	codec, made := encoder_for(c, compress)
	if !made {
		return .Closed, .Out_Of_Memory
	}
	need := len(data) + len(data) / 8 + 1024
	mask_key, _ := mask_for(c)
	allocator := conn_allocator(c)
	for _ in 0 ..< 8 {
		dst, own, ok := scratch_take(c, need)
		if !ok {
			return .Closed, .Out_Of_Memory
		}
		n, cerr := wc.encode_message(codec, dst, wkind, data, mask_key, compress)
		werr := Error.None
		if cerr == .None {
			trim_compressor(c, codec)
			werr = raw_write(c, dst[:n])
		}
		if own {
			delete(dst, allocator)
		}
		if cerr == .None {
			if werr != .None {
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

@(require_results)
send_message :: #force_inline proc(c: ^Conn, kind: Message_Kind, data: []u8) -> (Send_Result, Error) {
	if c == nil || c.cleaned || c.dead || c.close_sent || c.state != .Open || !c.codec_ready {
		return .Closed, .Closed
	}
	if c.ext != nil && c.ext.frag_send_active {
		return .Closed, .Protocol
	}
	if over_limit(c) {
		return .Dropped, .None
	}
	if c.role == .Server && (!c.deflate_on || len(data) == 0) {
		return send_server_plain(c, kind, data)
	}
	return send_message_encoded(c, kind, data)
}

// send_frame writes an already encoded frame (header and payload, unmasked
// server form) to c. It applies the same open and backpressure checks as
// send_text/send_binary, so an encoded frame can be sent many times.
@(require_results)
send_frame :: proc(c: ^Conn, frame: []u8) -> (Send_Result, Error) {
	if c == nil || c.cleaned || c.dead || c.close_sent || c.state != .Open || !c.codec_ready {
		return .Closed, .Closed
	}
	if len(frame) < 2 {
		return .Closed, .Protocol
	}
	if !ensure_ext(c) {
		return .Closed, .Out_Of_Memory
	}
	if c.ext.frag_send_active {
		return .Closed, .Protocol
	}
	if over_limit(c) {
		return .Dropped, .None
	}
	if werr := raw_write(c, frame); werr != .None {
		return .Closed, werr
	}
	return .Sent, .None
}

// send_text sends s as one complete Text frame (compressed when
// permessage-deflate was negotiated). Invalid UTF-8 is Error.UTF8
// and nothing is written.
@(require_results)
send_text :: #force_inline proc(c: ^Conn, s: string) -> (Send_Result, Error) {
	return send_message(c, .Text, transmute([]u8)s)
}

// send_binary sends b as one complete Binary frame.
@(require_results)
send_binary :: #force_inline proc(c: ^Conn, b: []u8) -> (Send_Result, Error) {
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
	if !ensure_ext(c) {
		return .Closed, .Out_Of_Memory
	}
	if over_limit(c) {
		return .Dropped, .None
	}
	e := c.ext
	first := !e.frag_send_active
	opcode: wc.Opcode
	if first {
		opcode = .Text if kind == .Text else .Binary
		e.send_utf8 = {}
	} else {
		opcode = .Continuation
	}
	if first {
		e.frag_text = kind == .Text
	}
	if e.frag_text {
		if !wc.utf8_validate_stream(&e.send_utf8, data) || (fin && !wc.utf8_validate_finish(&e.send_utf8)) {
			e.frag_send_active = false
			e.frag_text = false
			return .Closed, .UTF8
		}
	}
	enc, own, ok := scratch_take(c, len(data) + 14)
	if !ok {
		return .Closed, .Out_Of_Memory
	}
	allocator := conn_allocator(c)
	defer if own {
		delete(enc, allocator)
	}
	mask_key, masked := mask_for(c)
	n, cerr := wc.encode_frame_ex(enc, opcode, data, fin, false, mask_key, masked)
	if cerr != .None {
		return .Closed, map_codec_error(cerr)
	}
	e.frag_send_active = !fin
	if fin {
		e.frag_text = false
	}
	if werr := raw_write(c, enc[:n]); werr != .None {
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
	arm_timer(c, .Close, conn_close_timeout(c))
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