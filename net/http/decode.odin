package http

// Streaming Content-Encoding decoding (gzip and deflate) over
// core:compress/deflate. Decoding is opt-in per request
// (Request.decode_content_encoding); read_body then transparently
// serves decoded bytes while the compressed body streams through a
// core:compress Reader over an io.Stream adapter on this Conn, so
// neither side is ever buffered whole. Working memory is bounded
// (input window plus decoder window); decoded output is additionally
// capped by Request.max_decoded_bytes (DEFAULT_MAX_DECODED_BYTES
// when zero).

import "base:runtime"
import compress "core:compress"
import deflate "core:compress/deflate"
import "core:io"

DEFAULT_MAX_DECODED_BYTES :: 64 * 1024 * 1024
DECODE_INPUT_BUFFER_SIZE :: 8192
DECODE_CHUNK_SIZE :: 32 * 1024
DECODE_MEMORY_MAX :: 1024 * 1024

Decode_Source :: struct {
	conn:   ^Conn,
	buf:    [DECODE_INPUT_BUFFER_SIZE]byte,
	pos:    int,
	len:    int,
	eof:    bool,
	failed: bool,
	err:    Error,
}

Decode_State :: struct {
	reader:    deflate.Reader,
	ctx:       compress.Context,
	source:    Decode_Source,
	allocator: runtime.Allocator,
	cap_bytes: u64,
	total_out: u64,
	active:    bool,
}

is_zlib_bytes :: proc "contextless" (cmf: byte, flg: byte) -> bool {
	return (u32(cmf) << 8 | u32(flg)) % 31 == 0 && cmf & 0x0f == 8
}

destroy_decoder :: proc(state: ^Decode_State) {
	if state == nil {
		return
	}
	deflate.reader_destroy(&state.reader)
	compress.destroy_context(&state.ctx)
	free(state, state.allocator)
}

// destroy_decode_state releases conn's decoder, if any. Called by
// close before the socket union is touched.
destroy_decode_state :: proc(conn: ^Conn) {
	if conn == nil || conn.decoder == nil {
		return
	}
	destroy_decoder(conn.decoder)
	conn.decoder = nil
}

decoded_cap :: proc(conn: ^Conn) -> u64 {
	cap_bytes := conn.max_decoded
	if cap_bytes == 0 {
		cap_bytes = DEFAULT_MAX_DECODED_BYTES
	}
	return cap_bytes
}

decode_source_fill :: proc(source: ^Decode_Source) -> io.Error {
	if source.pos < source.len {
		return nil
	}
	if source.eof {
		return io.Error.EOF
	}
	if source.failed {
		return io.Error.Unexpected_EOF
	}
	count, done, rerr := read_body_raw(source.conn, source.buf[:])
	if rerr != nil {
		source.failed = true
		source.err = rerr
		return io.Error.Unexpected_EOF
	}
	if count == 0 {
		if done {
			source.eof = true
			return io.Error.EOF
		}
		source.failed = true
		return io.Error.Unexpected_EOF
	}
	source.pos = 0
	source.len = count
	return nil
}

// decode_source_ensure_two peeks the first two compressed bytes so a
// deflate body can be told zlib-wrapped from raw (the two forms HTTP
// servers send under Content-Encoding: deflate in the wild).
decode_source_ensure_two :: proc(source: ^Decode_Source) {
	for source.len - source.pos < 2 && !source.eof && !source.failed {
		remaining := source.len - source.pos
		if remaining > 0 && source.pos > 0 {
			copy(source.buf[0:], source.buf[source.pos:source.pos + remaining])
			source.pos = 0
			source.len = remaining
		}
		count, done, rerr := read_body_raw(source.conn, source.buf[remaining:])
		if rerr != nil {
			source.failed = true
			source.err = rerr
			source.pos = 0
			source.len = remaining
			break
		}
		if count == 0 {
			if done {
				source.eof = true
			} else {
				source.failed = true
			}
			source.pos = 0
			source.len = remaining
			break
		}
		source.pos = 0
		source.len = remaining + count
	}
}

decode_source_stream_proc :: proc(stream_data: rawptr, mode: io.Stream_Mode, p: []byte, offset: i64, whence: io.Seek_From) -> (n: i64, err: io.Error) {
	_ = offset
	_ = whence
	if mode != .Read {
		return 0, io.Error.Unsupported
	}
	source := cast(^Decode_Source)stream_data
	copied := 0
	for copied < len(p) {
		if source.pos >= source.len {
			ferr := decode_source_fill(source)
			if ferr == io.Error.EOF {
				break
			}
			if ferr != nil {
				if copied > 0 {
					break
				}
				return 0, ferr
			}
		}
		take := min(len(p) - copied, source.len - source.pos)
		copy(p[copied:], source.buf[source.pos:source.pos + take])
		source.pos += take
		copied += take
	}
	if copied == 0 {
		if source.eof && !source.failed {
			return 0, io.Error.EOF
		}
		return 0, io.Error.Unexpected_EOF
	}
	return i64(copied), nil
}

map_decode_error :: proc(state: ^Decode_State, err: deflate.Error) -> Error {
	if state.source.err != nil {
		return state.source.err
	}
	#partial switch e in err {
	case compress.General_Error:
		if e == .Output_Too_Short {
			return Http_Error.Decoded_Body_Too_Large
		}
	case io.Error:
		if e == .EOF {
			return Http_Error.Bad_Content_Encoding
		}
	}
	return Http_Error.Bad_Content_Encoding
}

init_decode_state :: proc(conn: ^Conn) -> Error {
	state_ptr, merr := new(Decode_State, conn.allocator)
	if merr != nil {
		return merr
	}
	state := state_ptr
	state.allocator = conn.allocator
	state.source.conn = conn
	state.cap_bytes = decoded_cap(conn)
	format: deflate.Format
	switch conn.decode_kind {
	case .Gzip:
		format = .Gzip
	case .Deflate:
		decode_source_ensure_two(&state.source)
		if state.source.len - state.source.pos >= 2 && is_zlib_bytes(state.source.buf[state.source.pos], state.source.buf[state.source.pos + 1]) {
			format = .Zlib
		} else {
			format = .Raw
		}
	case .Identity, .Unsupported:
		format = .Raw
	}
	stream := io.Stream{procedure = decode_source_stream_proc, data = &state.source}
	ctx, cerr := compress.init_context_from_stream(stream, nil, nil, conn.allocator)
	if cerr != nil {
		destroy_decoder(state)
		return cerr
	}
	state.ctx = ctx
	cap_int := max(int)
	if state.cap_bytes < u64(max(int)) {
		cap_int = int(state.cap_bytes)
	}
	options := compress.Options{
		max_output_size = cap_int,
		max_memory = DECODE_MEMORY_MAX,
		chunk_size = DECODE_CHUNK_SIZE,
	}
	rerr := deflate.reader_init(&state.reader, &state.ctx, format, -1, options, conn.allocator)
	if rerr != nil {
		mapped := map_decode_error(state, rerr)
		destroy_decoder(state)
		return mapped
	}
	state.active = true
	conn.decoder = state
	return nil
}

drain_raw_body :: proc(conn: ^Conn) -> Error {
	scratch, aerr := make([]u8, 1024, conn.allocator)
	if aerr != nil {
		return aerr
	}
	defer runtime.delete(scratch, conn.allocator)
	for {
		count, done, rerr := read_body_raw(conn, scratch)
		if rerr != nil {
			return rerr
		}
		if done {
			return nil
		}
		if count == 0 {
			return Http_Error.Unexpected_Eof
		}
	}
}

// finish_decode drains any framed bytes the decoder did not consume
// (so a keep-alive connection stays reusable), releases the decoder
// and marks the decoded body complete.
finish_decode :: proc(conn: ^Conn) -> Error {
	if derr := drain_raw_body(conn); derr != nil {
		conn.broken = true
		conn.reusable = false
		destroy_decode_state(conn)
		return derr
	}
	destroy_decode_state(conn)
	conn.decode_done = true
	conn.body_done = true
	return nil
}

read_body_decoded :: proc(conn: ^Conn, buf: []u8) -> (n: int, done: bool, err: Error) {
	if conn.decode_done {
		return 0, true, nil
	}
	if conn.decode_kind == .Unsupported {
		conn.broken = true
		conn.reusable = false
		return 0, false, Http_Error.Unsupported_Content_Encoding
	}
	if len(buf) == 0 {
		return 0, false, nil
	}
	if conn.decoder == nil {
		if ierr := init_decode_state(conn); ierr != nil {
			conn.broken = true
			conn.reusable = false
			return 0, false, ierr
		}
	}
	state := conn.decoder
	count, rerr := deflate.reader_read(&state.reader, buf)
	// Reader.done means decoding is finished, but decoded bytes may
	// still sit in its window (written past flushed) when the
	// caller's buffer filled first; the body is complete only once
	// that window is drained too.
	pending := state.reader.written - state.reader.flushed
	stream_done := state.reader.done && pending == 0
	if count > 0 {
		state.total_out += u64(count)
		if state.total_out > state.cap_bytes {
			conn.broken = true
			conn.reusable = false
			destroy_decode_state(conn)
			return 0, false, Http_Error.Decoded_Body_Too_Large
		}
		if stream_done {
			if ferr := finish_decode(conn); ferr != nil {
				return 0, false, ferr
			}
			return count, true, nil
		}
		return count, false, nil
	}
	if rerr == nil {
		if stream_done {
			if ferr := finish_decode(conn); ferr != nil {
				return 0, false, ferr
			}
			return 0, true, nil
		}
		return 0, false, nil
	}
	is_eof := false
	#partial switch e in rerr {
	case io.Error:
		if e == .EOF {
			is_eof = true
		}
	}
	if is_eof && stream_done {
		if ferr := finish_decode(conn); ferr != nil {
			return 0, false, ferr
		}
		return 0, true, nil
	}
	mapped := map_decode_error(state, rerr)
	conn.broken = true
	conn.reusable = false
	destroy_decode_state(conn)
	return 0, false, mapped
}
