package ono_middleware_tests

import "core:strconv"

// RESP parsing and reply writing of the fake Redis server.

@(private)
Srs_Parsed :: struct {
	args: [8][]u8,
	argc: int,
}

// srs_fake_parse parses one RESP array from buf. Status 0 means a command is ready.
@(private)
srs_fake_parse :: proc(buf: []u8) -> (parsed: Srs_Parsed, consumed: int, status: int) {
	if len(buf) == 0 {
		return {}, 0, 1
	}
	if buf[0] != '*' {
		return {}, 0, 2
	}
	line, pos, st := srs_line(buf, 1)
	if st != .Ok {
		return {}, 0, 1
	}
	argc, ok := srs_int(line)
	if !ok || argc < 0 || argc > 8 {
		return {}, 0, 2
	}
	parsed.argc = argc
	for i in 0 ..< argc {
		if pos >= len(buf) {
			return {}, 0, 1
		}
		if buf[pos] != '$' {
			return {}, 0, 2
		}
		arg_line, data_pos, lst := srs_line(buf, pos + 1)
		if lst != .Ok {
			return {}, 0, 1
		}
		arg_len, aok := srs_int(arg_line)
		if !aok || arg_len < 0 || arg_len > 1_000_000 {
			return {}, 0, 2
		}
		end := data_pos + arg_len
		if end + 2 > len(buf) {
			return {}, 0, 1
		}
		parsed.args[i] = buf[data_pos:end]
		pos = end + 2
	}
	return parsed, pos, 0
}

@(private)
Srs_Line_Status :: enum u8 {
	Need_More,
	Ok,
	Bad,
}

// srs_line returns the bytes before the next CRLF and the position after it.
@(private)
srs_line :: proc(buf: []u8, pos: int) -> (line: []u8, next: int, status: Srs_Line_Status) {
	for i := pos; i + 1 < len(buf); i += 1 {
		if buf[i] == '\r' && buf[i + 1] == '\n' {
			return buf[pos:i], i + 2, .Ok
		}
	}
	return nil, pos, .Need_More
}

// srs_int parses a short decimal integer.
@(private)
srs_int :: proc(s: []u8) -> (int, bool) {
	if len(s) == 0 || len(s) > 9 {
		return 0, false
	}
	v := 0
	neg := false
	start := 0
	if s[0] == '-' {
		neg = true
		start = 1
	}
	if start >= len(s) {
		return 0, false
	}
	for i := start; i < len(s); i += 1 {
		d := int(s[i]) - int('0')
		if d < 0 || d > 9 {
			return 0, false
		}
		v = v * 10 + d
	}
	if neg {
		v = -v
	}
	return v, true
}

// srs_put copies a literal reply into out.
@(private)
srs_put :: proc(out: []u8, pos: int, s: string) -> int {
	return pos + copy(out[pos:], transmute([]u8)s)
}

// srs_bulk writes one bulk string reply into out.
@(private)
srs_bulk :: proc(out: []u8, data: []u8) -> int {
	pos := srs_put(out, 0, "$")
	tmp: [32]u8
	pos = srs_put(out, pos, strconv.write_int(tmp[:], i64(len(data)), 10))
	pos = srs_put(out, pos, "\r\n")
	pos += copy(out[pos:], data)
	pos = srs_put(out, pos, "\r\n")
	return pos
}

// srs_int_reply writes one integer reply into out.
@(private)
srs_int_reply :: proc(out: []u8, v: int) -> int {
	pos := srs_put(out, 0, ":")
	tmp: [32]u8
	pos = srs_put(out, pos, strconv.write_int(tmp[:], i64(v), 10))
	pos = srs_put(out, pos, "\r\n")
	return pos
}

// srs_bytes_eq compares two byte slices for equality.
@(private)
srs_bytes_eq :: proc(a, b: []u8) -> bool {
	if len(a) != len(b) {
		return false
	}
	for i in 0 ..< len(a) {
		if a[i] != b[i] {
			return false
		}
	}
	return true
}
