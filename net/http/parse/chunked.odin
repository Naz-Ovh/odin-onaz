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

@(private)
hex_value :: proc "contextless" (c: byte) -> (v: int, ok: bool) {
	switch {
	case c >= '0' && c <= '9':
		return int(c - '0'), true
	case c >= 'A' && c <= 'F':
		return int(c - 'A' + 10), true
	case c >= 'a' && c <= 'f':
		return int(c - 'a' + 10), true
	case:
		return 0, false
	}
}

@(private)
chunk_framing_step :: proc "contextless" (dec: ^Chunked_Decoder, buf: []byte, src: ^int) -> Chunk_Step {
	n := len(buf)
	switch dec.state {
	case .Size:
		for src^ < n {
			c := buf[src^]
			if v, ok := hex_value(c); ok {
				if dec.hex_count >= 16 {
					return .Invalid
				}
				dec.bytes_left_in_chunk = dec.bytes_left_in_chunk * 16 + u64(v)
				dec.hex_count += 1
				src^ += 1
				continue
			}
			if dec.hex_count == 0 {
				return .Invalid
			}
			if c == ' ' || c == '\t' || c == ';' || c == '\n' || c == '\r' {
				dec.hex_count = 0
				dec.state = .Ext
				return .Continue
			}
			return .Invalid
		}
		return .Need_More
	case .Ext:
		for src^ < n {
			c := buf[src^]
			if c == '\r' {
				src^ += 1
				dec.state = .Header_Lf
				return .Continue
			}
			if c == '\n' {
				return .Invalid
			}
			src^ += 1
		}
		return .Need_More
	case .Header_Lf:
		if src^ >= n {
			return .Need_More
		}
		if buf[src^] != '\n' {
			return .Invalid
		}
		src^ += 1
		if dec.bytes_left_in_chunk == 0 {
			if dec.consume_trailer {
				dec.state = .Trailers_Head
				return .Continue
			}
			dec.state = .Done
			return .Complete
		}
		dec.state = .Data
		return .Continue
	case .Data, .Data_Cr, .Data_Lf, .Trailers_Head, .Trailers_Mid, .Done:
		return .Continue
	}
	return .Continue
}

@(private)
chunk_data_step :: proc "contextless" (dec: ^Chunked_Decoder, buf: []byte, src, dst: ^int) -> Chunk_Step {
	n := len(buf)
	switch dec.state {
	case .Data:
		avail := u64(n - src^)
		if avail < dec.bytes_left_in_chunk {
			if dst^ != src^ {
				copy(buf[dst^:dst^ + int(avail)], buf[src^:n])
			}
			src^ = n
			dst^ += int(avail)
			dec.bytes_left_in_chunk -= avail
			return .Need_More
		}
		take := int(dec.bytes_left_in_chunk)
		if dst^ != src^ {
			copy(buf[dst^:dst^ + take], buf[src^:src^ + take])
		}
		src^ += take
		dst^ += take
		dec.bytes_left_in_chunk = 0
		dec.state = .Data_Cr
		return .Continue
	case .Data_Cr:
		if src^ >= n {
			return .Need_More
		}
		if buf[src^] != '\r' {
			return .Invalid
		}
		src^ += 1
		dec.state = .Data_Lf
		return .Continue
	case .Data_Lf:
		if src^ >= n {
			return .Need_More
		}
		if buf[src^] != '\n' {
			return .Invalid
		}
		src^ += 1
		dec.state = .Size
		return .Continue
	case .Size, .Ext, .Header_Lf, .Trailers_Head, .Trailers_Mid, .Done:
		return .Continue
	}
	return .Continue
}

@(private)
chunk_trailer_step :: proc "contextless" (dec: ^Chunked_Decoder, buf: []byte, src: ^int) -> Chunk_Step {
	n := len(buf)
	switch dec.state {
	case .Trailers_Head:
		for src^ < n && buf[src^] == '\r' {
			src^ += 1
		}
		if src^ >= n {
			return .Need_More
		}
		if buf[src^] == '\n' {
			src^ += 1
			dec.state = .Done
			return .Complete
		}
		src^ += 1
		dec.state = .Trailers_Mid
		return .Continue
	case .Trailers_Mid:
		for src^ < n {
			c := buf[src^]
			src^ += 1
			if c == '\n' {
				dec.state = .Trailers_Head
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

// decode_chunked decodes chunked framing in place: decoded data ends at
// buf[:decoded], and on Complete the bytes after it (buf[decoded:decoded+leftover])
// start immediately after the end of the chunked body (or after the
// trailers when dec.consume_trailer is true). On Incomplete every byte
// of buf was consumed and any decoded bytes remain at buf[:decoded].
// Status is Complete, Incomplete or Invalid.
decode_chunked :: proc "contextless" (dec: ^Chunked_Decoder, buf: []byte) -> (decoded: int, leftover: int, status: Status) {
	if dec == nil {
		return 0, 0, .Invalid
	}
	n := len(buf)
	dec.total_read += u64(n)
	src := 0
	dst := 0
	complete := false
	invalid := false
	outer: for {
		step: Chunk_Step
		switch dec.state {
		case .Size, .Ext, .Header_Lf:
			step = chunk_framing_step(dec, buf, &src)
		case .Data, .Data_Cr, .Data_Lf:
			step = chunk_data_step(dec, buf, &src, &dst)
		case .Trailers_Head, .Trailers_Mid, .Done:
			step = chunk_trailer_step(dec, buf, &src)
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
	if complete {
		dec.state = .Done
		leftover = n - src
		if dst > 0 && dst != src {
			copy(buf[dst:dst + leftover], buf[src:n])
		}
		return dst, leftover, .Complete
	}
	if invalid {
		return dst, 0, .Invalid
	}
	if dst != src {
		copy(buf[dst:n], buf[src:n])
	}
	overhead := n - dst
	dec.total_overhead += u64(overhead)
	if dec.total_overhead >= 102400 && dec.total_read - dec.total_overhead < dec.total_read / 4 {
		return dst, 0, .Invalid
	}
	return dst, 0, .Incomplete
}

// chunked_in_data reports whether dec is in the middle of chunk data.
chunked_in_data :: proc "contextless" (dec: ^Chunked_Decoder) -> bool {
	return dec != nil && dec.state == .Data
}
