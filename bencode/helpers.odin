package bencode

// Shared helpers for the whole package: dynamic-buffer appends that
// report allocator failures, and the hex/base32/percent text codecs
// used by the decoder, metainfo and magnets.

import "core:strings"

// ---- dynamic-array helpers (append failures reported, never dropped) ----

dyn_push_byte :: proc(d: ^[dynamic]u8, b: u8) -> bool {
	_, err := append(d, b)
	return err == nil
}

dyn_push_bytes :: proc(d: ^[dynamic]u8, bs: []u8) -> bool {
	for b in bs {
		if !dyn_push_byte(d, b) {
			return false
		}
	}
	return true
}

dyn_push_string :: proc(d: ^[dynamic]u8, s: string) -> bool {
	return dyn_push_bytes(d, transmute([]u8)s)
}

dyn_push_u64 :: proc(d: ^[dynamic]u8, n: u64) -> bool {
	digits: [20]u8
	at := len(digits)
	v := n
	for {
		at -= 1
		digits[at] = '0' + u8(v % 10)
		v /= 10
		if v == 0 {
			break
		}
	}
	return dyn_push_bytes(d, digits[at:])
}

// ---- shared text helpers (used by metainfo and magnet too) ----

lower_byte :: proc "contextless" (c: u8) -> u8 {
	if c >= 'A' && c <= 'Z' {
		return c + ('a' - 'A')
	}
	return c
}

eq_ignore_case :: proc "contextless" (a, b: string) -> bool {
	if len(a) != len(b) {
		return false
	}
	for i in 0 ..< len(a) {
		if lower_byte(a[i]) != lower_byte(b[i]) {
			return false
		}
	}
	return true
}

has_prefix_ignore_case :: proc "contextless" (s, prefix: string) -> bool {
	if len(s) < len(prefix) {
		return false
	}
	return eq_ignore_case(s[:len(prefix)], prefix)
}

trimmed :: proc(s: string) -> string {
	return strings.trim_space(s)
}

hex_digit_value :: proc "contextless" (c: u8) -> (u8, bool) {
	switch {
	case c >= '0' && c <= '9':
		return c - '0', true
	case c >= 'a' && c <= 'f':
		return c - 'a' + 10, true
	case c >= 'A' && c <= 'F':
		return c - 'A' + 10, true
	}
	return 0, false
}

base32_digit_value :: proc "contextless" (c: u8) -> (u8, bool) {
	switch {
	case c >= 'A' && c <= 'Z':
		return c - 'A', true
	case c >= 'a' && c <= 'z':
		return c - 'a', true
	case c >= '2' && c <= '7':
		return c - '2' + 26, true
	}
	return 0, false
}

// decode_hex_exact reads len(dst)*2 hex digits into dst.
decode_hex_exact :: proc(dst: []u8, s: string) -> bool {
	if len(s) != len(dst) * 2 {
		return false
	}
	for i in 0 ..< len(dst) {
		hi, ok1 := hex_digit_value(s[i * 2])
		lo, ok2 := hex_digit_value(s[i * 2 + 1])
		if !ok1 || !ok2 {
			return false
		}
		dst[i] = (hi << 4) | lo
	}
	return true
}

// hex_encode writes data as lowercase hex into an owned string.
hex_encode :: proc(data: []u8, allocator := context.allocator) -> (string, bool) {
	digits := "0123456789abcdef"
	if len(data) == 0 {
		return "", true
	}
	out := make([]u8, len(data) * 2, allocator)
	for b, i in data {
		out[i * 2] = digits[b >> 4]
		out[i * 2 + 1] = digits[b & 15]
	}
	return transmute(string)out, true
}

// decode_base32_20 reads 32 RFC 4648 base32 chars into 20 bytes.
decode_base32_20 :: proc(s: string) -> ([20]u8, bool) {
	out: [20]u8
	if len(s) != 32 {
		return out, false
	}
	written := 0
	acc: u32 = 0
	bits: u32 = 0
	for i in 0 ..< len(s) {
		digit, ok := base32_digit_value(s[i])
		if !ok {
			return out, false
		}
		acc = (acc << 5) | u32(digit)
		bits += 5
		if bits >= 8 {
			bits -= 8
			if written >= len(out) {
				return out, false
			}
			out[written] = u8((acc >> bits) & 0xff)
			written += 1
		}
	}
	if written != len(out) {
		return out, false
	}
	return out, true
}

// bytes_to_lossy_string converts bytes to an owned valid UTF-8 string,
// replacing invalid sequences with U+FFFD (Rust from_utf8_lossy).
bytes_to_lossy_string :: proc(data: []u8, allocator := context.allocator) -> (string, bool) {
	if len(data) == 0 {
		return "", true
	}
	res, err := strings.to_valid_utf8(transmute(string)data, "\ufffd", allocator)
	if err != nil {
		return "", false
	}
	return res, true
}

// percent_decode decodes %XX escapes; a '%' not followed by two hex
// digits stays literal. With plus_as_space, '+' becomes ' ' first
// (query form values, BEP 9 dn). The result is valid UTF-8 (lossy).
percent_decode :: proc(s: string, plus_as_space: bool, allocator := context.allocator) -> (string, bool) {
	if len(s) == 0 {
		return "", true
	}
	buf := make([]u8, len(s), allocator)
	n := 0
	i := 0
	for i < len(s) {
		c := s[i]
		if c == '%' && i + 2 < len(s) {
			hi, ok1 := hex_digit_value(s[i + 1])
			lo, ok2 := hex_digit_value(s[i + 2])
			if ok1 && ok2 {
				buf[n] = (hi << 4) | lo
				n += 1
				i += 3
				continue
			}
		}
		if c == '+' && plus_as_space {
			buf[n] = ' '
		} else {
			buf[n] = c
		}
		n += 1
		i += 1
	}
	decoded := buf[:n]
	res, ok := bytes_to_lossy_string(decoded, allocator)
	delete(buf, allocator)
	return res, ok
}

// parse_u64_decimal parses an unsigned decimal with overflow checking.
parse_u64_decimal :: proc(s: string) -> (u64, bool) {
	if len(s) == 0 {
		return 0, false
	}
	result: u64 = 0
	for i in 0 ..< len(s) {
		c := s[i]
		if c < '0' || c > '9' {
			return 0, false
		}
		digit := u64(c - '0')
		if result > (max(u64) - digit) / 10 {
			return 0, false
		}
		result = result * 10 + digit
	}
	return result, true
}

// parse_u32_decimal parses a u32 decimal with overflow checking.
parse_u32_decimal :: proc(s: string) -> (u32, bool) {
	v, ok := parse_u64_decimal(s)
	if !ok || v > u64(max(u32)) {
		return 0, false
	}
	return u32(v), true
}

