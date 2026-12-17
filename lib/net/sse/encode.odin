package sse

// Sans-I/O SSE encoder helpers. Every proc appends complete field lines to a
// caller-owned [dynamic]u8 buffer using that buffer's allocator.

@(private)
encode_append :: proc(buf: ^[dynamic]u8, data: []u8) -> Error {
	if len(data) == 0 {
		return .None
	}
	if _, aerr := append(buf, ..data); aerr != nil {
		return .Out_Of_Memory
	}
	return .None
}

@(private)
encode_append_string :: proc(buf: ^[dynamic]u8, text: string) -> Error {
	return encode_append(buf, transmute([]u8)text)
}

@(private)
encode_append_byte :: proc(buf: ^[dynamic]u8, b: u8) -> Error {
	if _, aerr := append(buf, b); aerr != nil {
		return .Out_Of_Memory
	}
	return .None
}

@(private)
encode_append_i64 :: proc(buf: ^[dynamic]u8, value: i64) -> Error {
	if value == 0 {
		return encode_append_byte(buf, '0')
	}
	digits: [20]u8
	n := 0
	v := value
	for v > 0 {
		digits[n] = u8('0' + v % 10)
		n += 1
		v /= 10
	}
	for i := n - 1; i >= 0; i -= 1 {
		if err := encode_append_byte(buf, digits[i]); err != .None {
			return err
		}
	}
	return .None
}

@(private)
has_byte :: proc(s: string, needle: u8) -> bool {
	for i in 0 ..< len(s) {
		if s[i] == needle {
			return true
		}
	}
	return false
}

@(private)
has_cr_or_lf :: proc(s: string) -> bool {
	return has_byte(s, '\r') || has_byte(s, '\n')
}

// write_event appends one complete SSE event (including the trailing blank
// line). Multi-line data emits one "data: " line per line. CR/LF are rejected
// in event and id, NUL is rejected in id, and CR is rejected in data.
@(require_results)
write_event :: proc(buf: ^[dynamic]u8, ev: Event) -> Error {
	if buf == nil {
		return .Invalid_Argument
	}
	if has_cr_or_lf(ev.event) {
		return .Invalid_Argument
	}
	if ev.has_retry && ev.retry_ms < 0 {
		return .Invalid_Argument
	}
	if ev.has_id {
		if has_cr_or_lf(ev.id) || has_byte(ev.id, 0) {
			return .Invalid_Argument
		}
	}
	if has_byte(ev.data, '\r') {
		return .Invalid_Argument
	}
	if len(ev.event) > 0 {
		if err := encode_append_string(buf, "event: "); err != .None {
			return err
		}
		if err := encode_append_string(buf, ev.event); err != .None {
			return err
		}
		if err := encode_append_byte(buf, '\n'); err != .None {
			return err
		}
	}
	if ev.has_id {
		if err := encode_append_string(buf, "id: "); err != .None {
			return err
		}
		if err := encode_append_string(buf, ev.id); err != .None {
			return err
		}
		if err := encode_append_byte(buf, '\n'); err != .None {
			return err
		}
	}
	if ev.has_retry {
		if err := encode_append_string(buf, "retry: "); err != .None {
			return err
		}
		if err := encode_append_i64(buf, ev.retry_ms); err != .None {
			return err
		}
		if err := encode_append_byte(buf, '\n'); err != .None {
			return err
		}
	}
	start := 0
	for {
		end := start
		for end < len(ev.data) && ev.data[end] != '\n' {
			end += 1
		}
		if err := encode_append_string(buf, "data: "); err != .None {
			return err
		}
		if end > start {
			if err := encode_append_string(buf, ev.data[start:end]); err != .None {
				return err
			}
		}
		if err := encode_append_byte(buf, '\n'); err != .None {
			return err
		}
		if end >= len(ev.data) {
			break
		}
		start = end + 1
	}
	return encode_append_byte(buf, '\n')
}

// write_comment appends a single comment line (": text\n" or ":\n" for empty
// text). CR/LF in text are rejected.
@(require_results)
write_comment :: proc(buf: ^[dynamic]u8, text: string) -> Error {
	if buf == nil {
		return .Invalid_Argument
	}
	if has_cr_or_lf(text) {
		return .Invalid_Argument
	}
	if len(text) == 0 {
		return encode_append_string(buf, ":\n")
	}
	if err := encode_append_string(buf, ": "); err != .None {
		return err
	}
	if err := encode_append_string(buf, text); err != .None {
		return err
	}
	return encode_append_byte(buf, '\n')
}

// write_retry appends one "retry: <milliseconds>\n" field line. A negative
// value is rejected.
@(require_results)
write_retry :: proc(buf: ^[dynamic]u8, retry_ms: i64) -> Error {
	if buf == nil || retry_ms < 0 {
		return .Invalid_Argument
	}
	if err := encode_append_string(buf, "retry: "); err != .None {
		return err
	}
	if err := encode_append_i64(buf, retry_ms); err != .None {
		return err
	}
	return encode_append_byte(buf, '\n')
}
