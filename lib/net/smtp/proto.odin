package smtp

import "base:intrinsics"
import "core:simd"

// Command_Status reports one incremental line parse outcome.
Command_Status :: enum u8 {
	Complete,
	Incomplete,
	Invalid,
}

// Raw_Line is one borrowed CRLF-terminated line without its terminator.
Raw_Line :: struct {
	line:     string,
	consumed: int,
}

// Command_Line is one borrowed SMTP command line: VERB [argument].
Command_Line :: struct {
	verb:     string,
	arg:      string,
	has_arg:  bool,
	consumed: int,
}

// Reply_Line is one borrowed SMTP reply line, e.g. "250-foo".
Reply_Line :: struct {
	code:      u16,
	text:      string,
	multiline: bool,
	consumed:  int,
}

// Reply is one complete single- or multi-line SMTP reply.
Reply :: struct {
	code:      u16,
	text:      string,
	lines:     int,
	consumed:  int,
	multiline: bool,
}

@(private)
scan_cr16_mask :: #force_inline proc "contextless" (v: simd.u8x16) -> simd.u8x16 {
	V :: simd.u8x16
	return simd.lanes_eq(v, V('\r'))
}

@(private)
scan_line16_mask :: #force_inline proc "contextless" (v: simd.u8x16) -> simd.u8x16 {
	V :: simd.u8x16
	return simd.lanes_eq(v, V('\r')) | simd.lanes_eq(v, V('\n'))
}

// scan_cr returns the index of the first '\r' at or after start, or len(buf).
// Bounds: vector loads only cover i+16 <= n or the overlapping n-16 tail;
// lanes before start are masked out. Input is immutable and unaligned loads
// are safe for byte lanes.
@(private)
scan_cr :: proc "contextless" (buf: []u8, start: int) -> int #no_bounds_check {
	n := len(buf)
	i := start
	when simd.HAS_HARDWARE_SIMD {
		base := uintptr(raw_data(buf))
		for i + 16 <= n {
			v := intrinsics.unaligned_load((^simd.u8x16)(base + uintptr(i)))
			bits := transmute(u16)intrinsics.simd_extract_msbs(scan_cr16_mask(v))
			if bits != 0 {
				return i + int(intrinsics.count_trailing_zeros(bits))
			}
			i += 16
		}
		if i < n && n >= 16 {
			base_i := n - 16
			v := intrinsics.unaligned_load((^simd.u8x16)(base + uintptr(base_i)))
			xbits := u32(transmute(u16)intrinsics.simd_extract_msbs(scan_cr16_mask(v)))
			xbits &= (u32(0xFFFF) << uint(i - base_i))
			bits := u16(xbits)
			if bits != 0 {
				return base_i + int(intrinsics.count_trailing_zeros(bits))
			}
			return n
		}
	}
	for i < n {
		if buf[i] == '\r' {
			return i
		}
		i += 1
	}
	return n
}

// scan_crlf_any returns the first CR or LF index at or after start, or len.
// Bounds follow scan_cr; overlapping tail lanes before start are masked.
@(private)
scan_crlf_any :: proc "contextless" (buf: []u8, start: int) -> int #no_bounds_check {
	n := len(buf)
	i := start
	when simd.HAS_HARDWARE_SIMD {
		base := uintptr(raw_data(buf))
		for i + 16 <= n {
			v := intrinsics.unaligned_load((^simd.u8x16)(base + uintptr(i)))
			bits := transmute(u16)intrinsics.simd_extract_msbs(scan_line16_mask(v))
			if bits != 0 {
				return i + int(intrinsics.count_trailing_zeros(bits))
			}
			i += 16
		}
		if i < n && n >= 16 {
			base_i := n - 16
			v := intrinsics.unaligned_load((^simd.u8x16)(base + uintptr(base_i)))
			xbits := u32(transmute(u16)intrinsics.simd_extract_msbs(scan_line16_mask(v)))
			xbits &= (u32(0xFFFF) << uint(i - base_i))
			bits := u16(xbits)
			if bits != 0 {
				return base_i + int(intrinsics.count_trailing_zeros(bits))
			}
			return n
		}
	}
	for i < n {
		if buf[i] == '\r' || buf[i] == '\n' {
			return i
		}
		i += 1
	}
	return n
}

// parse_line_raw parses a strict CRLF-terminated line without allocating.
// A bare LF or lone CR not followed by LF is Invalid.
@(private)
parse_line_raw :: proc(buf: []u8, out: ^Raw_Line) -> Command_Status {
	if out == nil {
		return .Invalid
	}
	out^ = {}
	if len(buf) == 0 {
		return .Incomplete
	}
	idx := scan_crlf_any(buf, 0)
	if idx >= len(buf) {
		return .Incomplete
	}
	if buf[idx] == '\n' {
		return .Invalid
	}
	if idx + 1 >= len(buf) {
		return .Incomplete
	}
	if buf[idx + 1] != '\n' {
		return .Invalid
	}
	out^ = Raw_Line{line = transmute(string)buf[:idx], consumed = idx + 2}
	return .Complete
}

// parse_command parses one borrowed SMTP command line "VERB [arg]\r\n".
@(private)
parse_command_impl :: proc(buf: []u8, out: ^Command_Line) -> Command_Status {
	if out == nil {
		return .Invalid
	}
	out^ = {}
	rl: Raw_Line
	st := parse_line_raw(buf, &rl)
	if st != .Complete {
		return st
	}
	line := rl.line
	v_end := 0
	for v_end < len(line) {
		c := line[v_end]
		if (c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z') {
			v_end += 1
			continue
		}
		break
	}
	if v_end == 0 {
		return .Invalid
	}
	if v_end < len(line) && line[v_end] != ' ' && line[v_end] != '\t' {
		return .Invalid
	}
	// Reject control bytes that cannot appear in a valid SMTP command.
	for i in v_end ..< len(line) {
		c := line[i]
		if c == 0 || c == 0x7F || (c < 0x20 && c != '\t') {
			return .Invalid
		}
	}
	arg_start := v_end
	for arg_start < len(line) && (line[arg_start] == ' ' || line[arg_start] == '\t') {
		arg_start += 1
	}
	arg_end := len(line)
	for arg_end > arg_start && (line[arg_end - 1] == ' ' || line[arg_end - 1] == '\t') {
		arg_end -= 1
	}
	has_arg := arg_start < arg_end
	out.verb = line[:v_end]
	if has_arg {
		out.arg = line[arg_start:arg_end]
	}
	out.has_arg = has_arg
	out.consumed = rl.consumed
	return .Complete
}

// parse_command is the public zero-copy SMTP command line parser.
@(require_results)
parse_command :: proc(buf: []u8, out: ^Command_Line) -> Command_Status {
	return parse_command_impl(buf, out)
}

// parse_reply_line parses one borrowed "NNN-text" or "NNN text" line.
@(require_results)
parse_reply_line :: proc(buf: []u8, out: ^Reply_Line) -> Command_Status {
	if out == nil {
		return .Invalid
	}
	out^ = {}
	rl: Raw_Line
	st := parse_line_raw(buf, &rl)
	if st != .Complete {
		return st
	}
	line := rl.line
	if len(line) < 3 {
		return .Invalid
	}
	d0, d1, d2 := line[0], line[1], line[2]
	if d0 < '0' || d0 > '9' || d1 < '0' || d1 > '9' || d2 < '0' || d2 > '9' {
		return .Invalid
	}
	code := u16(d0 - '0') * 100 + u16(d1 - '0') * 10 + u16(d2 - '0')
	if code < 100 || code > 599 {
		return .Invalid
	}
	multiline := false
	text: string
	if len(line) > 3 {
		sep := line[3]
		if sep == '-' {
			multiline = true
		} else if sep != ' ' {
			return .Invalid
		}
		text = line[4:]
	}
	out^ = Reply_Line{
		code = code,
		text = text,
		multiline = multiline,
		consumed = rl.consumed,
	}
	return .Complete
}

// parse_reply parses a complete single- or multi-line SMTP reply.
@(require_results)
parse_reply :: proc(buf: []u8, out: ^Reply) -> Command_Status {
	if out == nil {
		return .Invalid
	}
	out^ = {}
	pos := 0
	code: u16
	count := 0
	last_text := ""
	for {
		if pos >= len(buf) {
			return .Incomplete
		}
		line: Reply_Line
		st := parse_reply_line(buf[pos:], &line)
		if st != .Complete {
			return st
		}
		if count == 0 {
			code = line.code
		} else if line.code != code {
			return .Invalid
		}
		pos += line.consumed
		count += 1
		last_text = line.text
		if !line.multiline {
			out^ = Reply{
				code = code,
				text = last_text,
				lines = count,
				consumed = pos,
				multiline = count > 1,
			}
			return .Complete
		}
	}
}

// dot_stuff doubles a leading '.' on every line of src into dst.
@(require_results)
dot_stuff :: proc(src: []u8, dst: ^[dynamic]u8) -> Error {
	if dst == nil {
		return .Invalid_Argument
	}
	i := 0
	for i < len(src) {
		if src[i] == '.' {
			if e := append_raw_byte(dst, '.'); e != .None {
				return e
			}
		}
		j := i
		for j < len(src) && src[j] != '\n' {
			j += 1
		}
		if j < len(src) {
			j += 1
		}
		if e := append_raw_bytes(dst, src[i:j]); e != .None {
			return e
		}
		i = j
	}
	return .None
}

// Dot_State is the incremental dot-unstuffing line state.
@(private)
Dot_State :: enum u8 {
	Line_Start,
	Normal,
	Dot_Seen,
	Dot_CR,
	After_CR,
	Done,
}

// Dot_Unstuffer streams unstuffed bytes across TCP chunk boundaries.
Dot_Unstuffer :: struct {
	state: Dot_State,
}

@(private)
dot_emit_byte :: proc(dst: ^[dynamic]u8, b: u8, max_bytes: int) -> Error {
	if dst == nil { return .None }
	if max_bytes > 0 && len(dst) + 1 > max_bytes { return .Message_Too_Large }
	return append_raw_byte(dst, b)
}

@(private)
dot_emit_bytes :: proc(dst: ^[dynamic]u8, data: []u8, max_bytes: int) -> Error {
	if dst == nil || len(data) == 0 { return .None }
	if max_bytes > 0 && len(dst) + len(data) > max_bytes { return .Message_Too_Large }
	return append_raw_bytes(dst, data)
}

// dot_unstuff_feed consumes src and appends unstuffed content to dst until
// "\r\n.\r\n" (or a leading ".\r\n" terminator). A nil dst discards output.
// max_bytes > 0 caps output; crossing it returns Message_Too_Large with
// consumed pointing at the first unprocessed byte. Zero state starts a line.
@(require_results)
dot_unstuff_feed :: proc(u: ^Dot_Unstuffer, src: []u8, dst: ^[dynamic]u8, max_bytes := 0) -> (consumed: int, done: bool, err: Error) {
	if u == nil { return 0, false, .Invalid_Argument }
	n := len(src)
	i := 0
	state := u.state
	for i < n {
		switch state {
		case .Done:
			u.state = .Done
			return i, true, .None
		case .Line_Start:
			if src[i] == '.' {
				i += 1
				state = .Dot_Seen
			} else {
				state = .Normal
			}
		case .Dot_Seen:
			b := src[i]
			if b == '\r' {
				i += 1
				state = .Dot_CR
			} else if b == '\n' {
				i += 1
				u.state = .Done
				return i, true, .None
			} else {
				state = .Normal
			}
		case .Dot_CR:
			if src[i] == '\n' {
				i += 1
				u.state = .Done
				return i, true, .None
			}
			if e := dot_emit_byte(dst, '\r', max_bytes); e != .None { u.state = state; return i, false, e }
			state = .Normal
		case .After_CR:
			if src[i] == '\n' {
				if e := dot_emit_byte(dst, '\n', max_bytes); e != .None { u.state = state; return i, false, e }
				i += 1
				state = .Line_Start
			} else {
				state = .Normal
			}
		case .Normal:
			j := scan_cr(src, i)
			if j < n {
				if j > i {
					if e := dot_emit_bytes(dst, src[i:j], max_bytes); e != .None { u.state = state; return i, false, e }
					i = j
				}
				if e := dot_emit_byte(dst, '\r', max_bytes); e != .None { u.state = state; return i, false, e }
				i += 1
				state = .After_CR
			} else {
				if n > i {
					if e := dot_emit_bytes(dst, src[i:n], max_bytes); e != .None { u.state = state; return i, false, e }
					i = n
				}
			}
		}
	}
	u.state = state
	return i, false, .None
}

// dot_unstuff removes leading dots and stops at a DATA terminator.
@(require_results)
dot_unstuff :: proc(src: []u8, dst: ^[dynamic]u8) -> Error {
	if dst == nil {
		return .Invalid_Argument
	}
	u: Dot_Unstuffer
	_, _, err := dot_unstuff_feed(&u, src, dst)
	return err
}
