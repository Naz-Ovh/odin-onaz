package http

// Streaming response body reader for the high-level Result.
//
// request returns as soon as the response head is parsed. The Body owns the
// connection (and its pool) until the body reaches EOF or result_destroy is
// called. Callers choose how to consume it:
//   - body_next: iterator yielding borrowed chunks (valid until the next call)
//   - body_read: io-style read into caller memory; clean end returns Http_Error.Eof
//   - body_copy: io.Writer fast path using body/connection buffers directly
//   - body_read_all: bounded whole-body read with one allocation for known lengths
//   - body_reader: io.Reader/io.Stream adapter for core:io consumers
//
// body_next and body_copy lazily allocate one BODY_BUFFER_SIZE read buffer owned
// by Body and free it when the body is released (on EOF, error or destroy).
// body_read and body_read_all never allocate that buffer.
//
// On a clean end of body the connection returns to the pool immediately (or is
// closed when no pool is set). result_destroy on an unfinished body drains a
// small leftover of at most BODY_DRAIN_MAX bytes so the connection can be
// reused, otherwise it closes the connection.

import "base:runtime"
import "core:io"

// BODY_DRAIN_MAX bounds how many unread body bytes result_destroy will drain
// from an unfinished response so a pooled keep-alive connection can be reused.
// Larger leftovers close the connection instead.
BODY_DRAIN_MAX :: 64 * 1024

// BODY_BUFFER_SIZE is the streaming body read buffer allocated lazily on the
// first body_next/body_copy call and freed when the body is released.
BODY_BUFFER_SIZE :: 64 * 1024

// Body is the streaming response body held by Result. err is nil at clean EOF
// and carries the error that stopped body_next, body_read, body_copy or
// body_read_all otherwise.
Body :: struct {
	err:             Error,
	conn:            ^Conn,
	pool:            ^Pool,
	allocator:       runtime.Allocator,
	max_body_bytes:  int,
	eof:             bool,
	failed:          bool,
	pending_release: bool,
	// chunk is the lazy BODY_BUFFER_SIZE streaming read/decode buffer used by
	// body_next and body_copy only; body_read and body_read_all never touch it.
	chunk: []u8,
}

body_allocator :: proc(r: ^Result, override := runtime.Allocator{}) -> runtime.Allocator {
	alloc := override
	if alloc.procedure == nil && r != nil {
		alloc = r.body.allocator
	}
	if alloc.procedure == nil && r != nil {
		alloc = r.allocator
	}
	if alloc.procedure == nil {
		alloc = context.allocator
	}
	return alloc
}

// body_release consumes the connection (checkin when pooled, close+free when
// not) and releases the streaming body buffer, if allocated.
body_release :: proc(b: ^Body) {
	if b == nil {
		return
	}
	if b.conn != nil {
		conn := b.conn
		b.conn = nil
		if b.pool != nil {
			pool_checkin(b.pool, conn)
		} else {
			close(conn)
			free(conn, b.allocator)
		}
	}
	if b.chunk != nil {
		runtime.delete(b.chunk, b.allocator)
		b.chunk = nil
	}
}

body_fail :: proc(b: ^Body, err: Error) {
	if b == nil || b.failed {
		return
	}
	b.failed = true
	b.err = err
	b.pending_release = false
	body_release(b)
}

error_is_eof :: proc(err: Error) -> bool {
	#partial switch e in err {
	case Http_Error:
		return e == .Eof
	}
	return false
}

error_to_io :: proc(err: Error) -> io.Error {
	if err == nil {
		return .None
	}
	#partial switch e in err {
	case Http_Error:
		if e == .Eof {
			return .EOF
		}
		if e == .Closed {
			return .Closed
		}
	}
	return .Unknown
}

// body_writer_error maps a failing io.Writer to Http_Error.Write_Failed: the
// body was fine, the destination refused the bytes.
body_writer_error :: proc(err: io.Error) -> Error {
	_ = err
	return Http_Error.Write_Failed
}

body_stream_length :: proc(conn: ^Conn, buf: []u8) -> (chunk: []u8, done: bool, err: Error) {
	if conn.remaining == 0 {
		conn.body_done = true
		return nil, true, nil
	}
	if conn.rpos < conn.rend {
		take := u64(conn.rend - conn.rpos)
		if take > conn.remaining {
			take = conn.remaining
		}
		// take <= rend-rpos fits int and is the exact readable slice length.
		count := int(take)
		chunk = conn.rbuf[conn.rpos:conn.rpos + count]
		conn.rpos += count
		conn.remaining -= take
		if conn.remaining == 0 {
			conn.body_done = true
			return chunk, true, nil
		}
		return chunk, false, nil
	}
	conn.rpos = 0
	conn.rend = 0
	want := min(u64(len(buf)), conn.remaining)
	count, eof, rerr := recv_into(conn, buf[:int(want)])
	if rerr != nil {
		return nil, false, rerr
	}
	if eof || count == 0 {
		return nil, false, Http_Error.Unexpected_Eof
	}
	conn.remaining -= u64(count)
	if conn.remaining == 0 {
		conn.body_done = true
		return buf[:count], true, nil
	}
	return buf[:count], false, nil
}

body_stream_until_close :: proc(conn: ^Conn, buf: []u8) -> (chunk: []u8, done: bool, err: Error) {
	if conn.rpos < conn.rend {
		chunk = conn.rbuf[conn.rpos:conn.rend]
		conn.rpos = conn.rend
		return chunk, false, nil
	}
	conn.rpos = 0
	conn.rend = 0
	count, eof, rerr := recv_into(conn, buf)
	if rerr != nil {
		return nil, false, rerr
	}
	if eof || count == 0 {
		conn.body_done = true
		return nil, true, nil
	}
	return buf[:count], false, nil
}

body_stream_chunked :: proc(conn: ^Conn, buf: []u8) -> (chunk: []u8, done: bool, err: Error) {
	for {
		switch conn.chunk_state {
		case .Size:
			size, serr := read_chunk_size(conn)
			if serr != nil {
				return nil, false, serr
			}
			if size == 0 {
				conn.chunk_state = .Trailers
				continue
			}
			conn.chunk_left = size
			conn.chunk_state = .Data
			continue
		case .Data:
			if conn.chunk_left == 0 {
				conn.chunk_state = .After_Data
				continue
			}
			if conn.rpos < conn.rend {
				take := u64(conn.rend - conn.rpos)
				if take > conn.chunk_left {
					take = conn.chunk_left
				}
				count := int(take)
				chunk = conn.rbuf[conn.rpos:conn.rpos + count]
				conn.rpos += count
				conn.chunk_left -= take
				if conn.chunk_left == 0 {
					conn.chunk_state = .After_Data
				}
				return chunk, false, nil
			}
			conn.rpos = 0
			conn.rend = 0
			want := min(u64(len(buf)), conn.chunk_left)
			count, eof, rerr := recv_into(conn, buf[:int(want)])
			if rerr != nil {
				return nil, false, rerr
			}
			if eof || count == 0 {
				return nil, false, Http_Error.Unexpected_Eof
			}
			conn.chunk_left -= u64(count)
			if conn.chunk_left == 0 {
				conn.chunk_state = .After_Data
			}
			return buf[:count], false, nil
		case .After_Data:
			cerr := consume_chunk_crlf(conn)
			if cerr != nil {
				return nil, false, cerr
			}
			conn.chunk_state = .Size
			continue
		case .Trailers:
			terr := consume_trailers(conn)
			if terr != nil {
				return nil, false, terr
			}
			conn.chunk_state = .Done
			conn.body_done = true
			return nil, true, nil
		case .Done:
			conn.body_done = true
			return nil, true, nil
		}
	}
}

// body_stream_raw returns the next raw body slice: buffered conn.rbuf bytes
// are yielded first (borrowed); once empty, reads go straight into buf.
body_stream_raw :: proc(conn: ^Conn, buf: []u8) -> (chunk: []u8, done: bool, err: Error) {
	if conn == nil || !conn.open || conn.broken {
		return nil, false, Http_Error.Closed
	}
	defer if err != nil {
		conn.reusable = false
		conn.broken = true
	}
	if conn.framing == .None {
		return nil, false, Http_Error.Bad_State
	}
	if conn.body_done {
		return nil, true, nil
	}
	switch conn.framing {
	case .None:
		return nil, false, Http_Error.Bad_State
	case .Length:
		return body_stream_length(conn, buf)
	case .Until_Close:
		return body_stream_until_close(conn, buf)
	case .Chunked:
		return body_stream_chunked(conn, buf)
	}
	return nil, false, Http_Error.Bad_State
}

body_ensure_chunk :: proc(b: ^Body) -> Error {
	if b.chunk != nil {
		return nil
	}
	buf, aerr := make([]u8, BODY_BUFFER_SIZE, b.allocator)
	if aerr != nil {
		return aerr
	}
	b.chunk = buf
	return nil
}

// body_step advances the body once for body_next/body_copy. Raw bodies yield
// buffered conn.rbuf bytes first and then recv straight into the lazy body
// buffer; decoded bodies decode into that same body buffer.
body_step :: proc(b: ^Body) -> (chunk: []u8, done: bool, err: Error) {
	if b.pending_release {
		b.pending_release = false
		body_release(b)
	}
	if b.failed {
		return nil, false, b.err
	}
	if b.eof {
		return nil, true, nil
	}
	if b.conn == nil {
		b.eof = true
		return nil, true, nil
	}
	conn := b.conn
	if cerr := body_ensure_chunk(b); cerr != nil {
		body_fail(b, cerr)
		return nil, false, b.err
	}
	if conn.want_decode && conn.decode_kind != .Identity {
		for {
			count, finished, rerr := read_body(conn, b.chunk)
			if rerr != nil {
				body_fail(b, rerr)
				return nil, false, b.err
			}
			if count > 0 || finished {
				return b.chunk[:count], finished, nil
			}
		}
	}
	raw_chunk, finished, rerr := body_stream_raw(conn, b.chunk)
	if rerr != nil {
		body_fail(b, rerr)
		return nil, false, b.err
	}
	return raw_chunk, finished, nil
}

// body_next is the Odin iterator over a streaming body:
//
//	for chunk in body_next(&res) { ... }
//
// Each chunk borrows the connection's receive buffer or the body read buffer
// and is valid only until the next call (or until result_destroy). It yields
// no chunk at clean EOF or on error; inspect res.body.err after the loop to
// tell the two apart.
body_next :: proc(r: ^Result) -> (chunk: []u8, ok: bool) {
	if r == nil {
		return nil, false
	}
	b := &r.body
	next_chunk, done, err := body_step(b)
	if err != nil {
		return nil, false
	}
	if len(next_chunk) > 0 {
		if done {
			// Keep the connection alive until the next call so this final
			// borrowed chunk stays valid for the loop body; the next call
			// releases it before returning ok=false.
			b.eof = true
			b.pending_release = true
		}
		return next_chunk, true
	}
	if done {
		b.eof = true
		b.pending_release = false
		body_release(b)
	}
	return nil, false
}

// body_read reads up to len(buf) body bytes into caller memory without
// allocating the streaming body buffer. A clean end of body is signalled with
// err == Http_Error.Eof (r.body.err stays nil); any other error is returned
// and recorded in r.body.err. When the final bytes are returned with n > 0 the
// error is nil and the next call reports Http_Error.Eof.
body_read :: proc(r: ^Result, buf: []u8) -> (n: int, err: Error) {
	if r == nil {
		return 0, Http_Error.Eof
	}
	b := &r.body
	if b.pending_release {
		b.pending_release = false
		body_release(b)
	}
	if b.failed {
		return 0, b.err
	}
	if b.eof {
		return 0, Http_Error.Eof
	}
	if b.conn == nil {
		b.eof = true
		return 0, Http_Error.Eof
	}
	if len(buf) == 0 {
		return 0, nil
	}
	conn := b.conn
	for {
		count, done, berr := read_body(conn, buf)
		if berr != nil {
			body_fail(b, berr)
			return count, berr
		}
		if done {
			b.eof = true
			b.pending_release = false
			body_release(b)
		}
		if count > 0 {
			return count, nil
		}
		if done {
			return 0, Http_Error.Eof
		}
	}
}

// body_copy writes the remaining body to w. It reads through the connection
// and body buffers and writes each chunk once through io.write_full, avoiding
// io.copy's 4 KiB bounce buffer. Clean EOF returns nil; read errors are
// returned as body errors, and a failing writer returns Http_Error.Write_Failed
// after the bytes copied so far.
body_copy :: proc(r: ^Result, w: io.Writer) -> (written: i64, err: Error) {
	if r == nil {
		return 0, nil
	}
	if w.procedure == nil {
		return 0, Http_Error.Bad_State
	}
	b := &r.body
	for {
		chunk, done, serr := body_step(b)
		if serr != nil {
			return written, serr
		}
		if len(chunk) > 0 {
			n, werr := io.write_full(w, chunk)
			written += i64(n)
			if werr != nil {
				return written, body_writer_error(werr)
			}
		}
		if done {
			b.eof = true
			b.pending_release = false
			body_release(b)
			return written, nil
		}
	}
}

body_reader_stream_proc :: proc(stream_data: rawptr, mode: io.Stream_Mode, p: []byte, offset: i64, whence: io.Seek_From) -> (n: i64, err: io.Error) {
	_ = offset
	_ = whence
	if mode != .Read {
		return 0, io.Error.Unsupported
	}
	r := (^Result)(stream_data)
	count, rerr := body_read(r, p)
	if rerr == nil {
		return i64(count), nil
	}
	return i64(count), error_to_io(rerr)
}

// body_reader returns an io.Reader (io.Stream) over the remaining body so
// core:io consumers (io.copy, bufio, parsers) can read it. Http_Error.Eof maps
// to io.Error.EOF.
body_reader :: proc(r: ^Result) -> io.Reader {
	return io.Reader{procedure = body_reader_stream_proc, data = r}
}

body_cap_error :: proc(conn: ^Conn) -> Error {
	if conn != nil && conn.want_decode && conn.decode_kind != .Identity {
		return Http_Error.Decoded_Body_Too_Large
	}
	return Http_Error.Body_Too_Large
}

body_read_all_exact :: proc(b: ^Body, alloc: runtime.Allocator, total: int) -> ([]u8, Error) {
	data, aerr := make([]u8, total, alloc)
	if aerr != nil {
		return nil, aerr
	}
	if total == 0 {
		b.eof = true
		b.pending_release = false
		body_release(b)
		return data, nil
	}
	conn := b.conn
	filled := 0
	for filled < total {
		count, done, rerr := read_body(conn, data[filled:])
		if rerr != nil {
			runtime.delete(data, alloc)
			body_fail(b, rerr)
			return nil, b.err
		}
		filled += count
		if done && filled < total {
			runtime.delete(data, alloc)
			uerr := Error(Http_Error.Unexpected_Eof)
			body_fail(b, uerr)
			return nil, b.err
		}
		if count == 0 {
			runtime.delete(data, alloc)
			uerr := Error(Http_Error.Unexpected_Eof)
			body_fail(b, uerr)
			return nil, b.err
		}
	}
	b.eof = true
	b.pending_release = false
	body_release(b)
	return data, nil
}

body_read_all_finish :: proc(buf: []u8, filled: int, alloc: runtime.Allocator) -> ([]u8, Error) {
	if filled == 0 {
		if buf != nil {
			runtime.delete(buf, alloc)
		}
		out, oerr := make([]u8, 0, alloc)
		if oerr != nil {
			return nil, oerr
		}
		return out, nil
	}
	out, oerr := make([]u8, filled, alloc)
	if oerr != nil {
		if buf != nil {
			runtime.delete(buf, alloc)
		}
		return nil, oerr
	}
	copy(out, buf[:filled])
	runtime.delete(buf, alloc)
	return out, nil
}

body_read_all_growing :: proc(b: ^Body, conn: ^Conn, alloc: runtime.Allocator, max_bytes: int) -> ([]u8, Error) {
	buf: []u8
	filled := 0
	for {
		if filled == len(buf) {
			if len(buf) >= max_bytes {
				// The buffer is full at the cap. Probe one byte by reusing
				// the last buffer byte to distinguish a body of exactly
				// max_bytes (clean EOF) from one that exceeds it, without
				// allocating a probe or touching the streaming body buffer.
				last_index := filled - 1
				last_byte := buf[last_index]
				for {
					probe_count, probe_done, probe_err := read_body(conn, buf[last_index:last_index + 1])
					if probe_err != nil {
						runtime.delete(buf, alloc)
						body_fail(b, probe_err)
						return nil, b.err
					}
					if probe_count == 0 {
						if probe_done {
							buf[last_index] = last_byte
							b.eof = true
							b.pending_release = false
							body_release(b)
							return body_read_all_finish(buf, filled, alloc)
						}
						continue
					}
					runtime.delete(buf, alloc)
					cerr := body_cap_error(conn)
					body_fail(b, cerr)
					return nil, b.err
				}
			}
			next, gerr := grow_body_buffer(buf, filled, max_bytes, alloc)
			if gerr != nil {
				if buf != nil {
					runtime.delete(buf, alloc)
				}
				body_fail(b, gerr)
				return nil, b.err
			}
			buf = next
		}
		count, done, rerr := read_body(conn, buf[filled:])
		if rerr != nil {
			if buf != nil {
				runtime.delete(buf, alloc)
			}
			body_fail(b, rerr)
			return nil, b.err
		}
		filled += count
		if done {
			b.eof = true
			b.pending_release = false
			body_release(b)
			break
		}
		if count == 0 {
			continue
		}
	}
	return body_read_all_finish(buf, filled, alloc)
}

// body_read_all reads the whole remaining body into one owned slice under
// r.body's max_body_bytes cap (DEFAULT_MAX_BODY_BYTES when unset), returning
// Body_Too_Large (or Decoded_Body_Too_Large while decoding) over the cap.
// It never allocates the streaming body buffer. A plain body with a known
// Content-Length allocates its exact final size once and reads straight into
// it; chunked/unknown/decoded bodies grow and shrink. The slice is owned by
// allocator, defaulting to the Result's allocator.
@(require_results)
body_read_all :: proc(r: ^Result, allocator := runtime.Allocator{}) -> ([]u8, Error) {
	if r == nil {
		out, aerr := make([]u8, 0, context.allocator)
		if aerr != nil {
			return nil, aerr
		}
		return out, nil
	}
	b := &r.body
	if b.pending_release {
		b.pending_release = false
		body_release(b)
	}
	if b.failed {
		return nil, b.err
	}
	alloc := body_allocator(r, allocator)
	if b.eof {
		out, aerr := make([]u8, 0, alloc)
		if aerr != nil {
			return nil, aerr
		}
		return out, nil
	}
	conn := b.conn
	if conn == nil {
		b.eof = true
		out, aerr := make([]u8, 0, alloc)
		if aerr != nil {
			return nil, aerr
		}
		return out, nil
	}
	max_bytes := b.max_body_bytes
	if max_bytes <= 0 {
		max_bytes = DEFAULT_MAX_BODY_BYTES
	}
	decoded := conn.want_decode && conn.decode_kind != .Identity
	if !decoded && conn.framing == .Length {
		total := conn.remaining
		if total > u64(max_bytes) {
			cerr := body_cap_error(conn)
			body_fail(b, cerr)
			return nil, b.err
		}
		return body_read_all_exact(b, alloc, int(total))
	}
	return body_read_all_growing(b, conn, alloc, max_bytes)
}

// body_drain_small tries to finish conn's body within BODY_DRAIN_MAX bytes so
// result_destroy can return a reusable keep-alive connection to the pool. It
// uses a small stack scratch and never allocates the streaming body buffer.
body_drain_small :: proc(b: ^Body) -> bool {
	conn := b.conn
	if conn == nil {
		return true
	}
	if !conn.open || conn.broken {
		return false
	}
	if conn.body_done {
		return true
	}
	if !(conn.want_decode && conn.decode_kind != .Identity) &&
	   conn.framing == .Length && conn.remaining > u64(BODY_DRAIN_MAX) {
		return false
	}
	scratch: [4096]u8
	scratch_buf := ([^]u8)(rawptr(&scratch[0]))[:len(scratch)]
	total := 0
	for {
		if conn.body_done {
			return true
		}
		count, done, derr := read_body(conn, scratch_buf)
		if derr != nil {
			return false
		}
		total += count
		if done {
			return true
		}
		if count == 0 {
			return false
		}
		if total > BODY_DRAIN_MAX {
			return false
		}
	}
}

// body_destroy is result_destroy's body cleanup: drain a small leftover and
// check in/close the connection, or close it when the leftover is too large.
body_destroy :: proc(b: ^Body, fallback_allocator: runtime.Allocator) {
	if b == nil {
		return
	}
	if b.allocator.procedure == nil {
		b.allocator = fallback_allocator
	}
	if b.conn != nil {
		was_pending := b.pending_release
		b.pending_release = false
		if b.failed {
			b.conn.broken = true
			b.conn.reusable = false
		} else if !b.eof && !was_pending {
			if !body_drain_small(b) {
				if b.conn != nil {
					b.conn.broken = true
					b.conn.reusable = false
				}
			}
		}
		body_release(b)
	} else if b.chunk != nil {
		runtime.delete(b.chunk, b.allocator)
		b.chunk = nil
	}
	b.pending_release = false
}
