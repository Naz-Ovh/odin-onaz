package parse

// In-place incremental chunked transfer decoder (picohttpparser state
// machine, including the overhead-abuse guard).

Chunked_Decoder :: struct {
	bytes_left_in_chunk: u64,
	consume_trailer:     bool,
	hex_count:           int,
	state:               Chunk_State,
	total_read:          u64,
	total_overhead:      u64,
}

Chunk_State :: enum u8 {
	Size,
	Ext,
	Header_Lf,
	Data,
	Data_Cr,
	Data_Lf,
	Trailers_Head,
	Trailers_Mid,
	Done,
}

@(private)
Chunk_Step :: enum {
	Continue,
	Need_More,
	Complete,
	Invalid,
}

@(private, rodata)
hex_table := [256]u8{
	0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF,
	0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF,
	0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF,
	0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF,
	0xFF, 10, 11, 12, 13, 14, 15, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF,
	0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF,
	0xFF, 10, 11, 12, 13, 14, 15, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF,
	0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF,
	0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF,
	0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF,
	0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF,
	0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF,
	0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF,
	0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF,
	0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF,
	0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF,
}

// chunk_copy moves count bytes inside buf from src to dst. Callers keep
// dst <= src and both ranges inside buf (checked by the decoder before each
// copy), so a forward copy never reads a byte already overwritten.
@(private)
chunk_copy :: #force_inline proc "contextless" (buf: []byte, dst, src, count: int) #no_bounds_check {
	if dst == src || count <= 0 {
		return
	}
	if dst < src {
		copy(buf[dst:dst + count], buf[src:src + count])
	} else {
		for i := count - 1; i >= 0; i -= 1 {
			buf[dst + i] = buf[src + i]
		}
	}
}

// chunked_finish commits the locals back to dec, compacts the unread tail
// when needed, and applies the overhead-abuse guard. Bounds: src and dst
// are in [0, n] with dst <= src; leftover = n - src and dst + leftover <= n.
@(private)
chunked_finish :: #force_inline proc "contextless" (dec: ^Chunked_Decoder, buf: []byte, n, src, dst: int, state: Chunk_State, bytes_left: u64, hex_count: int, complete, invalid: bool) -> (decoded: int, leftover: int, status: Status) #no_bounds_check {
	dec.bytes_left_in_chunk = bytes_left
	dec.hex_count = hex_count
	dec.state = state
	if complete {
		dec.state = .Done
		leftover = n - src
		if dst != src && leftover > 0 {
			chunk_copy(buf, dst, src, leftover)
		}
		return dst, leftover, .Complete
	}
	if invalid {
		return dst, 0, .Invalid
	}
	if dst != src {
		chunk_copy(buf, dst, src, n - src)
	}
	overhead := n - dst
	dec.total_overhead += u64(overhead)
	if dec.total_overhead >= 102400 && dec.total_read - dec.total_overhead < dec.total_read / 4 {
		return dst, 0, .Invalid
	}
	return dst, 0, .Incomplete
}

// chunked_fast_size decodes a fresh or Size-state stream in one tight loop.
// Every index is checked against n before a load, and chunk_copy receives
// ranges proven inside buf; the general state machine is only entered for
// extension lines, trailers, or partial data/CRLF boundaries.
@(private)
chunked_fast_size :: proc "contextless" (dec: ^Chunked_Decoder, buf: []byte, n: int) -> (decoded: int, leftover: int, status: Status) #no_bounds_check {
	src := 0
	dst := 0
	state := Chunk_State.Size
	bytes_left := dec.bytes_left_in_chunk
	hex_count := dec.hex_count
	consume_trailer := dec.consume_trailer
	complete := false
	invalid := false
	outer: for {
		for src < n {
			c := buf[src]
			v := hex_table[c]
			if v == 0xFF {
				break
			}
			if hex_count >= 16 {
				invalid = true
				break outer
			}
			bytes_left = bytes_left * 16 + u64(v)
			hex_count += 1
			src += 1
		}
		if src >= n {
			break outer
		}
		c := buf[src]
		if hex_count == 0 {
			invalid = true
			break outer
		}
		if c != '\r' {
			if c == ' ' || c == '\t' || c == ';' {
				return chunked_resume_at(dec, buf, n, src, dst, .Ext, bytes_left, 0)
			}
			if c == '\n' {
				hex_count = 0
				state = .Ext
			}
			invalid = true
			break outer
		}
		hex_count = 0
		src += 1
		state = .Header_Lf
		if src >= n {
			break outer
		}
		if buf[src] != '\n' {
			invalid = true
			break outer
		}
		src += 1
		if bytes_left == 0 {
			if consume_trailer {
				return chunked_resume_at(dec, buf, n, src, dst, .Trailers_Head, 0, 0)
			}
			state = .Done
			complete = true
			break outer
		}
		state = .Data
		avail := n - src
		if u64(avail) < bytes_left {
			chunk_copy(buf, dst, src, avail)
			src = n
			dst += avail
			bytes_left -= u64(avail)
			break outer
		}
		take := int(bytes_left)
		chunk_copy(buf, dst, src, take)
		src += take
		dst += take
		bytes_left = 0
		if src + 2 <= n && buf[src] == '\r' && buf[src + 1] == '\n' {
			src += 2
			state = .Size
			continue
		}
		return chunked_resume_at(dec, buf, n, src, dst, .Data_Cr, 0, 0)
	}
	return chunked_finish(dec, buf, n, src, dst, state, bytes_left, hex_count, complete, invalid)
}

@(private)
Resume_Ctx :: struct {
	dec:             ^Chunked_Decoder,
	buf:             []byte,
	n:               int,
	src:             int,
	dst:             int,
	state:           Chunk_State,
	bytes_left:      u64,
	hex_count:       int,
	consume_trailer: bool,
}

@(private)
resume_framing :: proc "contextless" (ctx: ^Resume_Ctx) -> Chunk_Step #no_bounds_check {
	switch ctx.state {
	case .Size:
		for ctx.src < ctx.n {
			c := ctx.buf[ctx.src]
			v := hex_table[c]
			if v != 0xFF {
				if ctx.hex_count >= 16 {
					return .Invalid
				}
				ctx.bytes_left = ctx.bytes_left * 16 + u64(v)
				ctx.hex_count += 1
				ctx.src += 1
				continue
			}
			if ctx.hex_count == 0 || (c != ' ' && c != '\t' && c != ';' && c != '\n' && c != '\r') {
				return .Invalid
			}
			ctx.hex_count = 0
			ctx.state = .Ext
			return .Continue
		}
		return .Need_More
	case .Ext:
		for ctx.src < ctx.n {
			c := ctx.buf[ctx.src]
			if c == '\r' {
				ctx.src += 1
				ctx.state = .Header_Lf
				return .Continue
			}
			if c == '\n' {
				return .Invalid
			}
			ctx.src += 1
		}
		return .Need_More
	case .Header_Lf:
		if ctx.src >= ctx.n {
			return .Need_More
		}
		if ctx.buf[ctx.src] != '\n' {
			return .Invalid
		}
		ctx.src += 1
		if ctx.bytes_left == 0 {
			if ctx.consume_trailer {
				ctx.state = .Trailers_Head
				return .Continue
			}
			ctx.state = .Done
			return .Complete
		}
		ctx.state = .Data
		return .Continue
	case .Data, .Data_Cr, .Data_Lf, .Trailers_Head, .Trailers_Mid, .Done:
		return .Continue
	}
	return .Continue
}

@(private)
resume_data :: proc "contextless" (ctx: ^Resume_Ctx) -> Chunk_Step #no_bounds_check {
	switch ctx.state {
	case .Data:
		avail := ctx.n - ctx.src
		if u64(avail) < ctx.bytes_left {
			chunk_copy(ctx.buf, ctx.dst, ctx.src, avail)
			ctx.src = ctx.n
			ctx.dst += avail
			ctx.bytes_left -= u64(avail)
			return .Need_More
		}
		take := int(ctx.bytes_left)
		chunk_copy(ctx.buf, ctx.dst, ctx.src, take)
		ctx.src += take
		ctx.dst += take
		ctx.bytes_left = 0
		ctx.state = .Data_Cr
		return .Continue
	case .Data_Cr:
		if ctx.src >= ctx.n {
			return .Need_More
		}
		if ctx.buf[ctx.src] != '\r' {
			return .Invalid
		}
		ctx.src += 1
		ctx.state = .Data_Lf
		return .Continue
	case .Data_Lf:
		if ctx.src >= ctx.n {
			return .Need_More
		}
		if ctx.buf[ctx.src] != '\n' {
			return .Invalid
		}
		ctx.src += 1
		ctx.state = .Size
		return .Continue
	case .Size, .Ext, .Header_Lf, .Trailers_Head, .Trailers_Mid, .Done:
		return .Continue
	}
	return .Continue
}

@(private)
resume_trailers :: proc "contextless" (ctx: ^Resume_Ctx) -> Chunk_Step #no_bounds_check {
	switch ctx.state {
	case .Trailers_Head:
		for ctx.src < ctx.n && ctx.buf[ctx.src] == '\r' {
			ctx.src += 1
		}
		if ctx.src >= ctx.n {
			return .Need_More
		}
		if ctx.buf[ctx.src] == '\n' {
			ctx.src += 1
			ctx.state = .Done
			return .Complete
		}
		ctx.src += 1
		ctx.state = .Trailers_Mid
		return .Continue
	case .Trailers_Mid:
		for ctx.src < ctx.n {
			c := ctx.buf[ctx.src]
			ctx.src += 1
			if c == '\n' {
				ctx.state = .Trailers_Head
				return .Continue
			}
		}
		return .Need_More
	case .Done:
		return .Complete
	case .Size, .Ext, .Header_Lf, .Data, .Data_Cr, .Data_Lf:
		return .Continue
	}
	return .Continue
}

// chunked_resume_at continues an already-started decode from an arbitrary
// state and offset. It is the cold path used for split/extension/trailer
// inputs; chunked_fast_size handles complete ordinary chunks.
@(private)
chunked_resume_at :: #force_no_inline proc "contextless" (dec: ^Chunked_Decoder, buf: []byte, n, start_src, start_dst: int, start_state: Chunk_State, start_bytes_left: u64, start_hex_count: int) -> (decoded: int, leftover: int, status: Status) #no_bounds_check {
	ctx := Resume_Ctx{
		dec = dec,
		buf = buf,
		n = n,
		src = start_src,
		dst = start_dst,
		state = start_state,
		bytes_left = start_bytes_left,
		hex_count = start_hex_count,
		consume_trailer = dec.consume_trailer,
	}
	complete := false
	invalid := false
	outer: for {
		step: Chunk_Step
		switch ctx.state {
		case .Size, .Ext, .Header_Lf:
			step = resume_framing(&ctx)
		case .Data, .Data_Cr, .Data_Lf:
			step = resume_data(&ctx)
		case .Trailers_Head, .Trailers_Mid, .Done:
			step = resume_trailers(&ctx)
		}
		switch step {
		case .Continue:
			continue
		case .Need_More:
			break outer
		case .Complete:
			complete = true
			break outer
		case .Invalid:
			invalid = true
			break outer
		}
	}
	return chunked_finish(dec, buf, n, ctx.src, ctx.dst, ctx.state, ctx.bytes_left, ctx.hex_count, complete, invalid)
}

// decode_chunked decodes chunked framing in place: decoded data ends at
// buf[:decoded], and on Complete the bytes after it (buf[decoded:decoded+leftover])
// start immediately after the end of the chunked body (or after the
// trailers when dec.consume_trailer is true). On Incomplete every byte
// of buf was consumed and any decoded bytes remain at buf[:decoded].
// Status is Complete, Incomplete or Invalid.
decode_chunked :: proc "contextless" (dec: ^Chunked_Decoder, buf: []byte) -> (decoded: int, leftover: int, status: Status) #no_bounds_check {
	if dec == nil {
		return 0, 0, .Invalid
	}
	n := len(buf)
	dec.total_read += u64(n)
	if dec.state == .Size {
		return chunked_fast_size(dec, buf, n)
	}
	return chunked_resume_at(dec, buf, n, 0, 0, dec.state, dec.bytes_left_in_chunk, dec.hex_count)
}

// chunked_in_data reports whether dec is in the middle of chunk data.
chunked_in_data :: proc "contextless" (dec: ^Chunked_Decoder) -> bool {
	return dec != nil && dec.state == .Data
}
