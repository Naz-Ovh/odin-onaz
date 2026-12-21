package webauthn

import "core:unicode/utf8"

// Strict, duplicate-safe clientDataJSON parsing for WebAuthn assertions.

@(private)
ASSERTION_CLIENT_DATA_MAX_BYTES :: 8192

@(private)
ASSERTION_FIELD_MAX_BYTES :: 2048

@(private)
ASSERTION_KEY_MAX_BYTES :: 256

@(private)
ASSERTION_JSON_MAX_DEPTH :: 32

@(private)
ASSERTION_SEEN_TYPE :: u8(1)

@(private)
ASSERTION_SEEN_CHALLENGE :: u8(2)

@(private)
ASSERTION_SEEN_ORIGIN :: u8(4)

@(private)
ASSERTION_SEEN_CROSS_ORIGIN :: u8(8)

@(private, require_results)
assertion_json_skip_ws :: proc(src: []u8, start: int) -> int {
	pos := start
	for pos < len(src) {
		switch src[pos] {
		case ' ', '\t', '\n', '\r':
			pos += 1
		case:
			return pos
		}
	}
	return pos
}

@(private, require_results)
assertion_json_hex4 :: proc(src: []u8, start: int) -> (u32, bool) {
	if start < 0 || start > len(src) || len(src) - start < 4 {
		return 0, false
	}
	value: u32
	for i in 0 ..< 4 {
		c := src[start + i]
		nibble: u8
		switch c {
		case '0' ..= '9':
			nibble = c - '0'
		case 'a' ..= 'f':
			nibble = c - 'a' + 10
		case 'A' ..= 'F':
			nibble = c - 'A' + 10
		case:
			return 0, false
		}
		value = (value << 4) | u32(nibble)
	}
	return value, true
}

@(private, require_results)
assertion_json_append_rune :: proc(out: []u8, count: ^int, rune: u32) -> bool {
	need: int
	if rune <= 0x7f {
		need = 1
	} else if rune <= 0x7ff {
		need = 2
	} else if rune <= 0xffff {
		need = 3
	} else if rune <= 0x10ffff {
		need = 4
	} else {
		return false
	}
	n := count^
	if n < 0 || n > len(out) || need > len(out) - n {
		return false
	}
	switch need {
	case 1:
		out[n] = u8(rune)
	case 2:
		out[n] = u8(0xc0 | (rune >> 6))
		out[n + 1] = u8(0x80 | (rune & 0x3f))
	case 3:
		out[n] = u8(0xe0 | (rune >> 12))
		out[n + 1] = u8(0x80 | ((rune >> 6) & 0x3f))
		out[n + 2] = u8(0x80 | (rune & 0x3f))
	case 4:
		out[n] = u8(0xf0 | (rune >> 18))
		out[n + 1] = u8(0x80 | ((rune >> 12) & 0x3f))
		out[n + 2] = u8(0x80 | ((rune >> 6) & 0x3f))
		out[n + 3] = u8(0x80 | (rune & 0x3f))
	}
	count^ = n + need
	return true
}

@(private, require_results)
assertion_json_string :: proc(
	src: []u8,
	start: int,
	out: []u8,
) -> (count: int, next: int, err: Assertion_Error) {
	if start < 0 || start >= len(src) || src[start] != '"' {
		return 0, start, .Invalid_Client_Data
	}
	pos := start + 1
	n := 0
	for pos < len(src) {
		c := src[pos]
		if c == '"' {
			return n, pos + 1, .None
		}
		if c < 0x20 {
			return 0, pos, .Invalid_Client_Data
		}
		if c != '\\' {
			if n >= len(out) {
				return 0, pos, .Field_Too_Long
			}
			out[n] = c
			n += 1
			pos += 1
			continue
		}
		pos += 1
		if pos >= len(src) {
			return 0, pos, .Invalid_Client_Data
		}
		esc := src[pos]
		pos += 1
		switch esc {
		case '"', '\\', '/':
			if n >= len(out) {
				return 0, pos, .Field_Too_Long
			}
			out[n] = esc
			n += 1
		case 'b':
			if n >= len(out) {
				return 0, pos, .Field_Too_Long
			}
			out[n] = 0x08
			n += 1
		case 'f':
			if n >= len(out) {
				return 0, pos, .Field_Too_Long
			}
			out[n] = 0x0c
			n += 1
		case 'n':
			if n >= len(out) {
				return 0, pos, .Field_Too_Long
			}
			out[n] = 0x0a
			n += 1
		case 'r':
			if n >= len(out) {
				return 0, pos, .Field_Too_Long
			}
			out[n] = 0x0d
			n += 1
		case 't':
			if n >= len(out) {
				return 0, pos, .Field_Too_Long
			}
			out[n] = 0x09
			n += 1
		case 'u':
			unit, ok := assertion_json_hex4(src, pos)
			if !ok {
				return 0, pos, .Invalid_Client_Data
			}
			pos += 4
			rune := unit
			if unit >= 0xd800 && unit <= 0xdbff {
				if pos > len(src) || len(src) - pos < 6 || src[pos] != '\\' || src[pos + 1] != 'u' {
					return 0, pos, .Invalid_Client_Data
				}
				low, low_ok := assertion_json_hex4(src, pos + 2)
				if !low_ok || low < 0xdc00 || low > 0xdfff {
					return 0, pos, .Invalid_Client_Data
				}
				pos += 6
				rune = 0x10000 + ((unit - 0xd800) << 10) + (low - 0xdc00)
			} else if unit >= 0xdc00 && unit <= 0xdfff {
				return 0, pos, .Invalid_Client_Data
			}
			if !assertion_json_append_rune(out, &n, rune) {
				return 0, pos, .Field_Too_Long
			}
		case:
			return 0, pos, .Invalid_Client_Data
		}
	}
	return 0, len(src), .Invalid_Client_Data
}

@(private, require_results)
assertion_b64url_value :: proc(c: u8) -> (u8, bool) {
	switch c {
	case 'A' ..= 'Z':
		return c - 'A', true
	case 'a' ..= 'z':
		return c - 'a' + 26, true
	case '0' ..= '9':
		return c - '0' + 52, true
	case '-':
		return 62, true
	case '_':
		return 63, true
	}
	return 0, false
}

@(private, require_results)
assertion_b64url_matches :: proc(encoded: string, expected: []u8) -> bool {
	n := len(encoded)
	if n < 0 || n % 4 == 1 {
		return false
	}
	need := (n / 4) * 3
	if n % 4 == 2 {
		need += 1
	} else if n % 4 == 3 {
		need += 2
	}
	if need != len(expected) {
		return false
	}
	i := 0
	j := 0
	for ; i + 4 <= n; i += 4 {
		a, aok := assertion_b64url_value(encoded[i])
		b, bok := assertion_b64url_value(encoded[i + 1])
		c, cok := assertion_b64url_value(encoded[i + 2])
		d, dok := assertion_b64url_value(encoded[i + 3])
		if !aok || !bok || !cok || !dok {
			return false
		}
		if expected[j] != (a << 2) | (b >> 4) {
			return false
		}
		if expected[j + 1] != (b << 4) | (c >> 2) {
			return false
		}
		if expected[j + 2] != (c << 6) | d {
			return false
		}
		j += 3
	}
	rem := n - i
	if rem == 2 {
		a, aok := assertion_b64url_value(encoded[i])
		b, bok := assertion_b64url_value(encoded[i + 1])
		if !aok || !bok || b & 0x0f != 0 {
			return false
		}
		if expected[j] != (a << 2) | (b >> 4) {
			return false
		}
	} else if rem == 3 {
		a, aok := assertion_b64url_value(encoded[i])
		b, bok := assertion_b64url_value(encoded[i + 1])
		c, cok := assertion_b64url_value(encoded[i + 2])
		if !aok || !bok || !cok || c & 0x03 != 0 {
			return false
		}
		if expected[j] != (a << 2) | (b >> 4) {
			return false
		}
		if expected[j + 1] != (b << 4) | (c >> 2) {
			return false
		}
	}
	return true
}

@(private, require_results)
assertion_json_literal :: proc(src: []u8, pos: int, literal: string) -> bool {
	if pos < 0 || pos > len(src) || len(src) - pos < len(literal) {
		return false
	}
	for i in 0 ..< len(literal) {
		if src[pos + i] != literal[i] {
			return false
		}
	}
	return true
}

@(private, require_results)
assertion_client_data_read_string :: proc(
	raw: []u8,
	pos: int,
	out: []u8,
) -> (text: string, next: int, err: Assertion_Error) {
	if pos < 0 || pos >= len(raw) || raw[pos] != '"' {
		return "", pos, .Invalid_Client_Data
	}
	n, next_pos, serr := assertion_json_string(raw, pos, out)
	if serr != .None {
		return "", next_pos, serr
	}
	return string(out[:n]), next_pos, .None
}

@(private, require_results)
assertion_verify_client_data :: proc(raw: []u8, options: Assertion_Options) -> Assertion_Error {
	if len(raw) == 0 || len(raw) > ASSERTION_CLIENT_DATA_MAX_BYTES {
		return .Invalid_Client_Data
	}
	if !utf8.valid_string(string(raw)) {
		return .Invalid_Client_Data
	}
	key_buf: [ASSERTION_KEY_MAX_BYTES]u8
	value_buf: [ASSERTION_FIELD_MAX_BYTES]u8
	pos := assertion_json_skip_ws(raw, 0)
	if pos >= len(raw) || raw[pos] != '{' {
		return .Invalid_Client_Data
	}
	pos = assertion_json_skip_ws(raw, pos + 1)
	if pos < len(raw) && raw[pos] == '}' {
		return .Invalid_Client_Data
	}
	seen: u8 = 0
	for {
		pos = assertion_json_skip_ws(raw, pos)
		if pos >= len(raw) || raw[pos] != '"' {
			return .Invalid_Client_Data
		}
		key_n, key_next, kerr := assertion_json_string(raw, pos, key_buf[:])
		if kerr != .None {
			return kerr
		}
		key := string(key_buf[:key_n])
		pos = assertion_json_skip_ws(raw, key_next)
		if pos >= len(raw) || raw[pos] != ':' {
			return .Invalid_Client_Data
		}
		pos = assertion_json_skip_ws(raw, pos + 1)
		switch key {
		case "type":
			if seen & ASSERTION_SEEN_TYPE != 0 { return .Duplicate_Field }
			seen |= ASSERTION_SEEN_TYPE
			text, next, verr := assertion_client_data_read_string(raw, pos, value_buf[:])
			if verr != .None { return verr }
			pos = next
			if text != "webauthn.get" { return .Client_Type_Mismatch }
		case "challenge":
			if seen & ASSERTION_SEEN_CHALLENGE != 0 { return .Duplicate_Field }
			seen |= ASSERTION_SEEN_CHALLENGE
			text, next, verr := assertion_client_data_read_string(raw, pos, value_buf[:])
			if verr != .None { return verr }
			pos = next
			if !assertion_b64url_matches(text, options.challenge) { return .Challenge_Mismatch }
		case "origin":
			if seen & ASSERTION_SEEN_ORIGIN != 0 { return .Duplicate_Field }
			seen |= ASSERTION_SEEN_ORIGIN
			text, next, verr := assertion_client_data_read_string(raw, pos, value_buf[:])
			if verr != .None { return verr }
			pos = next
			if text != options.origin { return .Origin_Mismatch }
		case "crossOrigin":
			if seen & ASSERTION_SEEN_CROSS_ORIGIN != 0 { return .Duplicate_Field }
			seen |= ASSERTION_SEEN_CROSS_ORIGIN
			if assertion_json_literal(raw, pos, "true") { return .Cross_Origin }
			if !assertion_json_literal(raw, pos, "false") { return .Invalid_Client_Data }
			pos += 5
		case "topOrigin":
			return .Cross_Origin
		case:
			next, value_err := assertion_json_skip_value(raw, pos, 0)
			if value_err != .None { return value_err }
			pos = next
		}
		pos = assertion_json_skip_ws(raw, pos)
		if pos >= len(raw) { return .Invalid_Client_Data }
		switch raw[pos] {
		case ',':
			pos = assertion_json_skip_ws(raw, pos + 1)
			if pos < len(raw) && raw[pos] == '}' { return .Invalid_Client_Data }
		case '}':
			pos += 1
			if assertion_json_skip_ws(raw, pos) != len(raw) { return .Invalid_Client_Data }
			required := ASSERTION_SEEN_TYPE | ASSERTION_SEEN_CHALLENGE | ASSERTION_SEEN_ORIGIN
			if seen & required != required { return .Invalid_Client_Data }
			return .None
		case:
			return .Invalid_Client_Data
		}
	}
}
