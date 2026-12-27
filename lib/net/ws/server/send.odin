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

import "base:intrinsics"
import loop "onaz:net/loop"
import wc "onaz:net/ws/codec"

// SMALL_SEND_FRAME is the largest payload assembled with its header in
// one stack buffer; larger uncompressed server frames write the header
// separately so the loop can scatter to the payload without copying.
SMALL_SEND_FRAME :: 2048

// BATCH_FLUSH_LIMIT bounds the per-connection output batch buffer: a
// single received chunk that would accumulate more response bytes than
// this flushes mid-chunk (still preserving frame order) until the next
// loop write. Kept below 16 KiB (including the largest small-frame
// overshoot) so batched flushes take the loop's single-syscall send
// path rather than its >=16 KiB writev/SIGPIPE-guard path.
BATCH_FLUSH_LIMIT :: 12 * 1024

// buffered_amount returns the exact bytes accepted for sending but
// not yet reached the kernel: net/loop queued bytes (queue plus
// cork) plus this package's overflow buffer. If a receive-chunk batch
// is pending it is flushed to the loop first so the amount includes it
// and the loop view stays in sync.
buffered_amount :: proc(c: ^Conn) -> int {
	if c == nil {
		return 0
	}
	n := 0
	if e := c.ext; e != nil {
		if e.batch_active && e.send_batch_len > 0 {
			_ = flush_batch(c)
		}
		n = len(e.pending) - e.pending_start
		if n < 0 {
			n = 0
		}
	}
	return loop.queued_bytes(c.loop_ptr, c.sock) + n
}

// grow_send_batch ensures c.ext.send_batch holds at least need bytes.
@(require_results)
grow_send_batch_slow :: proc(c: ^Conn, need: int) -> bool {
	e := c.ext
	new_cap := max(4096, len(e.send_batch) * 2)
	for new_cap < need {
		if new_cap > max(int) / 2 {
			new_cap = need
			break
		}
		new_cap *= 2
	}
	grown, aerr := make([]u8, new_cap, conn_allocator(c))
	if aerr != nil {
		return false
	}
	if e.send_batch_len > 0 {
		copy(grown[:e.send_batch_len], e.send_batch[:e.send_batch_len])
	}
	delete(e.send_batch, conn_allocator(c))
	e.send_batch = grown
	return true
}

@(require_results)
grow_send_batch :: #force_inline proc(c: ^Conn, need: int) -> bool {
	if len(c.ext.send_batch) >= need {
		return true
	}
	return grow_send_batch_slow(c, need)
}

// flush_batch hands the bytes accumulated by the current receive-chunk
// batch to the loop. write_hint was already updated when they were
// appended, so it is not touched here.
@(require_results)
flush_batch :: proc(c: ^Conn) -> Error {
	if c.ext == nil {
		return .None
	}
	e := c.ext
	n := e.send_batch_len
	if n <= 0 {
		return .None
	}
	e.send_batch_len = 0
	if c.cleaned {
		return .Closed
	}
	data := e.send_batch[:n]
	if len(e.pending) - e.pending_start > 0 {
		if err := raw_write_append(c, data); err != .None {
			return err
		}
		return .None
	}
	e.pending_start = 0
	e.batch_wrote_loop = true
	written, lerr := loop.write(c.loop_ptr, c.sock, data)
	if lerr == .Backpressure {
		if written < n {
			if err := raw_write_append(c, data[written:]); err != .None {
				return err
			}
			e.pending_start = 0
		}
		return .None
	}
	if lerr != .None {
		return .Closed
	}
	return .None
}

// raw_write_batch appends data to the active receive-chunk batch.
@(require_results)
raw_write_batch :: #force_inline proc(c: ^Conn, data: []u8) -> Error {
	e := c.ext
	need := e.send_batch_len + len(data)
	if !grow_send_batch(c, need) {
		return .Out_Of_Memory
	}
	if len(data) > 0 {
		copy(e.send_batch[e.send_batch_len:need], data)
	}
	e.send_batch_len = need
	e.write_hint += len(data)
	if e.send_batch_len >= BATCH_FLUSH_LIMIT {
		return flush_batch(c)
	}
	return .None
}

// raw_write hands data to the loop, buffering any suffix the loop
// could not take. It must not touch c after a loop call that closed
// the socket (cleanup frees c); error paths return immediately.
@(require_results)
raw_write_append :: proc(c: ^Conn, data: []u8) -> Error {
	e := c.ext
	grown, ok := buf_append(e.pending, data, conn_allocator(c))
	e.pending = grown
	if !ok {
		return .Out_Of_Memory
	}
	return .None
}

@(require_results)
raw_write_direct :: #force_inline proc(c: ^Conn, data: []u8) -> Error {
	e := c.ext
	if len(e.pending) - e.pending_start > 0 {
		if err := raw_write_append(c, data); err != .None {
			return err
		}
		e.write_hint += len(data)
		return .None
	}
	e.pending_start = 0
	e.batch_wrote_loop = true
	n, lerr := loop.write(c.loop_ptr, c.sock, data)
	if lerr == .Backpressure {
		if n < len(data) {
			if err := raw_write_append(c, data[n:]); err != .None {
				return err
			}
			e.pending_start = 0
		}
		e.write_hint += len(data)
		return .None
	}
	if lerr != .None {
		return .Closed
	}
	e.write_hint += len(data)
	return .None
}

@(require_results)
raw_write :: #force_inline proc(c: ^Conn, data: []u8) -> Error {
	if c.cleaned {
		return .Closed
	}
	if c.ext == nil {
		if !ensure_ext(c) {
			return .Out_Of_Memory
		}
	}
	if c.ext.batch_active {
		return raw_write_batch(c, data)
	}
	return raw_write_direct(c, data)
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
	e.pending = e.pending[:0]
	e.pending_start = 0
	if c.close_received || c.dead {
		_ = loop.shutdown(c.loop_ptr, c.sock)
		return
	}
	h := conn_handlers(c)
	if had && !c.cleaned && h.on_drain != nil {
		h.on_drain(h.user_data, c)
	}
}

// grow_scratch_slow allocates c.ext.enc_scratch to at least need bytes.
@(require_results)
grow_scratch_slow :: proc(c: ^Conn, need: int) -> bool {
	e := c.ext
	grown, aerr := make([]u8, need, conn_allocator(c))
	if aerr != nil {
		return false
	}
	delete(e.enc_scratch, conn_allocator(c))
	e.enc_scratch = grown
	return true
}

// grow_scratch ensures c.ext.enc_scratch holds at least need bytes.
@(require_results)
grow_scratch :: #force_inline proc(c: ^Conn, need: int) -> bool {
	if len(c.ext.enc_scratch) >= need {
		return true
	}
	return grow_scratch_slow(c, need)
}

mask_for :: proc(c: ^Conn) -> ([4]u8, bool) {
	if c.role == .Client {
		return wc.generate_mask_key(), true
	}
	return {}, false
}

// backpressure_check reports whether a data send must be refused
// before encoding. On the close path it initiates end(1013).
over_limit :: #force_inline proc(c: ^Conn) -> bool {
	if c.bp_limit <= 0 {
		return false
	}
	// write_hint is an upper bound of buffered_amount (loop queued
	// bytes plus pending), so a hint at or below the limit needs no
	// socket lookup. Only when the bound crosses the limit do we ask
	// the loop for the exact amount and resync the bound.
	e := c.ext
	if e.write_hint <= c.bp_limit {
		return false
	}
	actual := buffered_amount(c)
	e.write_hint = actual
	if actual <= c.bp_limit {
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
	if !ensure_ext(c) {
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

// send_server_plain encodes and writes an uncompressed server data
// frame. While a receive-chunk batch is active the header and payload
// are appended straight to the batch buffer (one copy); otherwise
// small payloads are framed into the reusable encode scratch in one
// loop write, and payloads over SMALL_SEND_FRAME write a stack header
// then the payload slice so the loop scatters without copying it.
@(require_results)
send_server_plain :: #force_inline proc(c: ^Conn, kind: Message_Kind, data: []u8) -> (Send_Result, Error) {
	if kind == .Text && !wc.utf8_validate(data) {
		return .Closed, .UTF8
	}
	n := len(data)
	is_text := kind == .Text
	hn := header_len_for(n)
	e := c.ext
	if e.batch_active {
		if n <= SMALL_SEND_FRAME {
			need := e.send_batch_len + hn + n
			if !grow_send_batch(c, need) {
				return .Closed, .Out_Of_Memory
			}
			dst := e.send_batch[e.send_batch_len:need]
			_ = write_data_header(dst, n, is_text)
			if n > 0 {
				if n <= 32 {
					copy_small_bytes(dst[hn:hn + n], data)
				} else {
					copy(dst[hn:hn + n], data)
				}
			}
			e.send_batch_len = need
			e.write_hint += hn + n
			if e.send_batch_len >= BATCH_FLUSH_LIMIT {
				if ferr := flush_batch(c); ferr != .None {
					return .Closed, ferr
				}
			}
			return .Sent, .None
		}
		// Large frames bypass the batch buffer: flush earlier frames,
		// then write the stack header and the payload slice so the
		// loop's cork scatter sends both without copying the payload.
		// Consume the loop's auto-cork first-write direct-send slot with
		// an empty write, so even the first header goes into the cork
		// buffer and the payload scatters behind it in one send.
		if ferr := flush_batch(c); ferr != .None {
			return .Closed, ferr
		}
		if !e.batch_wrote_loop {
			if _, lerr := loop.write(c.loop_ptr, c.sock, nil); lerr != .None {
				return .Closed, .Closed
			}
			e.batch_wrote_loop = true
		}
		large_hdr: [10]u8
		_ = write_data_header(large_hdr[:], n, is_text)
		if werr := raw_write_direct(c, large_hdr[:hn]); werr != .None {
			return .Closed, werr
		}
		if werr := raw_write_direct(c, data); werr != .None {
			return .Closed, werr
		}
		return .Sent, .None
	}
	if n <= SMALL_SEND_FRAME {
		need := hn + n
		if !grow_scratch(c, need) {
			return .Closed, .Out_Of_Memory
		}
		dst := e.enc_scratch[:need]
		_ = write_data_header(dst, n, is_text)
		if n > 0 {
			if n <= 32 {
				copy_small_bytes(dst[hn:need], data)
			} else {
				copy(dst[hn:need], data)
			}
		}
		if werr := raw_write(c, dst); werr != .None {
			return .Closed, werr
		}
		return .Sent, .None
	}
	hdr: [10]u8
	_ = write_data_header(hdr[:], n, is_text)
	if werr := raw_write(c, hdr[:hn]); werr != .None {
		return .Closed, werr
	}
	if werr := raw_write(c, data); werr != .None {
		return .Closed, werr
	}
	return .Sent, .None
}

// send_message_encoded is the compressed/client send path: codec
// encoding into the reusable scratch, growing it if needed.
@(require_results)
send_message_encoded :: proc(c: ^Conn, kind: Message_Kind, data: []u8) -> (Send_Result, Error) {
	if !ensure_codec(c) {
		return .Closed, .Out_Of_Memory
	}
	e := c.ext
	wkind := wc.Message_Kind.Text if kind == .Text else wc.Message_Kind.Binary
	compress := c.deflate_on && len(data) > 0
	need := len(data) + len(data) / 8 + 1024
	mask_key, _ := mask_for(c)
	for _ in 0 ..< 8 {
		if !grow_scratch(c, need) {
			return .Closed, .Out_Of_Memory
		}
		n, cerr := wc.encode_message(&e.codec, e.enc_scratch[:need], wkind, data, mask_key, compress)
		if cerr == .None {
			if werr := raw_write(c, e.enc_scratch[:n]); werr != .None {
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
	if !ensure_ext(c) {
		return .Closed, .Out_Of_Memory
	}
	if c.ext.frag_send_active {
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
	if !grow_scratch(c, len(data) + 14) {
		return .Closed, .Out_Of_Memory
	}
	mask_key, masked := mask_for(c)
	enc := e.enc_scratch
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