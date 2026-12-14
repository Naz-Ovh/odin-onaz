// Locale-independent YAML 1.2 number scanners and checked parsers,
// ported from cyaml's cyaml_utf8.c.
package yaml

import "core:strconv"

@(private, rodata)
DIGIT_VAL := [256]u8{
	0 ..< 48   = 0xFF,
	48 ..= 57  = 0,
	58 ..< 65  = 0xFF,
	65 ..= 70  = 10,
	71 ..< 97  = 0xFF,
	97 ..= 102 = 10,
	103 ..= 255 = 0xFF,
}

@(private, require_results)
digit_lookup :: proc(c: u8) -> u8 {
	base := DIGIT_VAL[c]
	if base == 0xFF {
		return 0xFF
	}
	if c >= '0' && c <= '9' {
		return c - '0'
	}
	if c >= 'A' && c <= 'F' {
		return c - 'A' + 10
	}
	if c >= 'a' && c <= 'f' {
		return c - 'a' + 10
	}
	return 0xFF
}

@(private, require_results)
parse_u64_dec :: proc(s: string) -> (val: u64, consumed: int, overflow: bool) {
	acc: u64
	i := 0
	for i < len(s) {
		d := digit_lookup(s[i])
		if d >= 10 {
			break
		}
		if acc > (max(u64) - u64(d)) / 10 {
			overflow = true
		} else {
			acc = acc * 10 + u64(d)
		}
		i += 1
	}
	if overflow {
		return max(u64), i, true
	}
	return acc, i, false
}

@(private, require_results)
parse_u64_hex :: proc(s: string) -> (val: u64, consumed: int, overflow: bool) {
	acc: u64
	i := 0
	for i < len(s) {
		d := digit_lookup(s[i])
		if d >= 16 {
			break
		}
		if (acc >> 60) != 0 {
			overflow = true
		} else {
			acc = (acc << 4) | u64(d)
		}
		i += 1
	}
	if overflow {
		return max(u64), i, true
	}
	return acc, i, false
}

@(private, require_results)
parse_u64_oct :: proc(s: string) -> (val: u64, consumed: int, overflow: bool) {
	acc: u64
	i := 0
	for i < len(s) {
		d := digit_lookup(s[i])
		if d >= 8 {
			break
		}
		if (acc >> 61) != 0 {
			overflow = true
		} else {
			acc = (acc << 3) | u64(d)
		}
		i += 1
	}
	if overflow {
		return max(u64), i, true
	}
	return acc, i, false
}

// parse_u64_str parses an unsigned YAML 1.2 integer (decimal, 0x hex, 0o octal).
@(require_results)
parse_u64_str :: proc(s: string) -> (out: u64, ok: bool) {
	if len(s) == 0 {
		return 0, false
	}
	val: u64
	consumed: int
	overflow: bool

	if len(s) >= 2 && s[0] == '0' && (s[1] == 'x' || s[1] == 'X') {
		if len(s) < 3 || !is_hex(s[2]) {
			return 0, false
		}
		val, consumed, overflow = parse_u64_hex(s[2:])
		consumed += 2
	} else if len(s) >= 2 && s[0] == '0' && (s[1] == 'o' || s[1] == 'O') {
		if len(s) < 3 || s[2] < '0' || s[2] > '7' {
			return 0, false
		}
		val, consumed, overflow = parse_u64_oct(s[2:])
		consumed += 2
	} else {
		if !is_digit(s[0]) {
			return 0, false
		}
		val, consumed, overflow = parse_u64_dec(s)
	}
	if overflow || consumed != len(s) {
		return 0, false
	}
	return val, true
}

// parse_i64_str parses a signed YAML 1.2 integer (optional +/- sign, dec/hex/oct).
@(require_results)
parse_i64_str :: proc(s: string) -> (out: i64, ok: bool) {
	if len(s) == 0 {
		return 0, false
	}
	neg := false
	rest := s
	if rest[0] == '-' {
		neg = true
		rest = rest[1:]
	} else if rest[0] == '+' {
		rest = rest[1:]
	}
	uval, uok := parse_u64_str(rest)
	if !uok {
		return 0, false
	}
	if neg {
		limit := u64(max(i64)) + 1
		if uval > limit {
			return 0, false
		}
		if uval == limit {
			return min(i64), true
		}
		return -i64(uval), true
	}
	if uval > u64(max(i64)) {
		return 0, false
	}
	return i64(uval), true
}

// parse_f64_str parses a finite decimal/scientific float in C locale (always '.').
@(require_results)
parse_f64_str :: proc(s: string) -> (out: f64, ok: bool) {
	if !scan_float(s) && !scan_int_decimal(s) {
		return 0, false
	}
	return strconv.parse_f64(s)
}

@(private, require_results)
scan_int_decimal :: proc(s: string) -> bool {
	if len(s) == 0 {
		return false
	}
	i := 0
	if s[i] == '+' || s[i] == '-' {
		i += 1
		if i >= len(s) {
			return false
		}
	}
	if !is_digit(s[i]) {
		return false
	}
	for i < len(s) && is_digit(s[i]) {
		i += 1
	}
	return i == len(s)
}

// scan_int checks whether s matches YAML 1.2 Core Schema integer syntax.
@(require_results)
scan_int :: proc(s: string) -> bool {
	if len(s) == 0 {
		return false
	}
	i := 0
	if s[i] == '+' || s[i] == '-' {
		i += 1
		if i >= len(s) {
			return false
		}
	}
	if i + 1 < len(s) && s[i] == '0' {
		if s[i + 1] == 'x' || s[i + 1] == 'X' {
			i += 2
			if i >= len(s) || !is_hex(s[i]) {
				return false
			}
			for i < len(s) && is_hex(s[i]) {
				i += 1
			}
			return i == len(s)
		}
		if s[i + 1] == 'o' || s[i + 1] == 'O' {
			i += 2
			if i >= len(s) || s[i] < '0' || s[i] > '7' {
				return false
			}
			for i < len(s) && s[i] >= '0' && s[i] <= '7' {
				i += 1
			}
			return i == len(s)
		}
	}
	if !is_digit(s[i]) {
		return false
	}
	for i < len(s) && is_digit(s[i]) {
		i += 1
	}
	return i == len(s)
}

// scan_float checks whether s matches YAML 1.2 Core Schema finite float syntax.
@(require_results)
scan_float :: proc(s: string) -> bool {
	if len(s) == 0 {
		return false
	}
	i := 0
	if s[i] == '+' || s[i] == '-' {
		i += 1
		if i >= len(s) {
			return false
		}
	}
	has_digits := false
	has_dot := false
	has_exp := false

	for i < len(s) && is_digit(s[i]) {
		has_digits = true
		i += 1
	}
	if i < len(s) && s[i] == '.' {
		has_dot = true
		i += 1
		for i < len(s) && is_digit(s[i]) {
			has_digits = true
			i += 1
		}
	}
	if !has_digits {
		return false
	}
	if i < len(s) && (s[i] == 'e' || s[i] == 'E') {
		has_exp = true
		i += 1
		if i < len(s) && (s[i] == '+' || s[i] == '-') {
			i += 1
		}
		if i >= len(s) || !is_digit(s[i]) {
			return false
		}
		for i < len(s) && is_digit(s[i]) {
			i += 1
		}
	}
	return i == len(s) && (has_dot || has_exp)
}
