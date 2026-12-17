// Zero-allocation Layer 0 primitives: ASCII classes, format validators,
// string transforms and checked numeric narrowing. Pure and contextless.
package valo

// ASCII_CLASS bitmask flags.
@(private) C_HEX :: u8(1 << 0)
@(private) C_DIGIT :: u8(1 << 1)
@(private) C_ALPHA :: u8(1 << 2)
@(private) C_ALNUM :: u8(1 << 3)
@(private) C_SLUG :: u8(1 << 4)
@(private) C_EMAIL :: u8(1 << 5)
@(private) C_URL :: u8(1 << 6)

@(private) M_DIGIT :: u8(C_HEX | C_DIGIT | C_ALNUM | C_SLUG | C_EMAIL | C_URL)
@(private) M_LOWER_HEX :: u8(C_HEX | C_ALPHA | C_ALNUM | C_SLUG | C_EMAIL | C_URL)
@(private) M_LOWER :: u8(C_ALPHA | C_ALNUM | C_SLUG | C_EMAIL | C_URL)
@(private) M_UPPER_HEX :: u8(C_HEX | C_ALPHA | C_ALNUM | C_EMAIL | C_URL)
@(private) M_UPPER :: u8(C_ALPHA | C_ALNUM | C_EMAIL | C_URL)

// ASCII_CLASS maps ASCII bytes to character-class bitmasks; others are zero.
@(private, rodata)
ASCII_CLASS := [256]u8{
	'0' = M_DIGIT, '1' = M_DIGIT, '2' = M_DIGIT, '3' = M_DIGIT,
	'4' = M_DIGIT, '5' = M_DIGIT, '6' = M_DIGIT, '7' = M_DIGIT,
	'8' = M_DIGIT, '9' = M_DIGIT,
	'a' = M_LOWER_HEX, 'b' = M_LOWER_HEX, 'c' = M_LOWER_HEX,
	'd' = M_LOWER_HEX, 'e' = M_LOWER_HEX, 'f' = M_LOWER_HEX,
	'g' = M_LOWER, 'h' = M_LOWER, 'i' = M_LOWER, 'j' = M_LOWER,
	'k' = M_LOWER, 'l' = M_LOWER, 'm' = M_LOWER, 'n' = M_LOWER,
	'o' = M_LOWER, 'p' = M_LOWER, 'q' = M_LOWER, 'r' = M_LOWER,
	's' = M_LOWER, 't' = M_LOWER, 'u' = M_LOWER, 'v' = M_LOWER,
	'w' = M_LOWER, 'x' = M_LOWER, 'y' = M_LOWER, 'z' = M_LOWER,
	'A' = M_UPPER_HEX, 'B' = M_UPPER_HEX, 'C' = M_UPPER_HEX,
	'D' = M_UPPER_HEX, 'E' = M_UPPER_HEX, 'F' = M_UPPER_HEX,
	'G' = M_UPPER, 'H' = M_UPPER, 'I' = M_UPPER, 'J' = M_UPPER,
	'K' = M_UPPER, 'L' = M_UPPER, 'M' = M_UPPER, 'N' = M_UPPER,
	'O' = M_UPPER, 'P' = M_UPPER, 'Q' = M_UPPER, 'R' = M_UPPER,
	'S' = M_UPPER, 'T' = M_UPPER, 'U' = M_UPPER, 'V' = M_UPPER,
	'W' = M_UPPER, 'X' = M_UPPER, 'Y' = M_UPPER, 'Z' = M_UPPER,
	'!' = C_EMAIL | C_URL,
	'#' = C_EMAIL,
	'$' = C_EMAIL | C_URL,
	'%' = C_EMAIL | C_URL,
	'&' = C_EMAIL | C_URL,
	'\'' = C_EMAIL | C_URL,
	'(' = C_URL,
	')' = C_URL,
	'*' = C_EMAIL | C_URL,
	'+' = C_EMAIL | C_URL,
	',' = C_URL,
	'-' = C_EMAIL | C_URL,
	'.' = C_URL,
	'/' = C_EMAIL | C_URL,
	':' = C_URL,
	';' = C_URL,
	'=' = C_EMAIL | C_URL,
	'?' = C_EMAIL,
	'@' = C_URL,
	'^' = C_EMAIL,
	'_' = C_EMAIL | C_URL,
	'`' = C_EMAIL,
	'{' = C_EMAIL,
	'|' = C_EMAIL,
	'}' = C_EMAIL,
	'~' = C_EMAIL | C_URL,
}

@(private, require_results)
has_class :: #force_inline proc "contextless" (c: u8, bit: u8) -> bool {
	return (ASCII_CLASS[c] & bit) != 0
}

@(private, require_results)
all_class :: proc "contextless" (s: string, bit: u8) -> bool {
	if len(s) == 0 {
		return false
	}
	for i in 0 ..< len(s) {
		if !has_class(s[i], bit) {
			return false
		}
	}
	return true
}

// is_hex reports whether s is non-empty ASCII hexadecimal.
@(require_results)
is_hex :: proc "contextless" (s: string) -> bool {
	return all_class(s, C_HEX)
}

// is_digits reports whether s is non-empty ASCII decimal digits.
@(require_results)
is_digits :: proc "contextless" (s: string) -> bool {
	return all_class(s, C_DIGIT)
}

// is_alpha reports whether s is non-empty ASCII letters.
@(require_results)
is_alpha :: proc "contextless" (s: string) -> bool {
	return all_class(s, C_ALPHA)
}

// is_alnum reports whether s is non-empty ASCII letters or digits.
@(require_results)
is_alnum :: proc "contextless" (s: string) -> bool {
	return all_class(s, C_ALNUM)
}

// is_uuid reports whether s is a canonical 36-char UUID string.
@(require_results)
is_uuid :: proc "contextless" (s: string) -> bool {
	if len(s) != 36 {
		return false
	}
	if s[8] != '-' || s[13] != '-' || s[18] != '-' || s[23] != '-' {
		return false
	}
	for i in 0 ..< 36 {
		if i == 8 || i == 13 || i == 18 || i == 23 {
			continue
		}
		if !has_class(s[i], C_HEX) {
			return false
		}
	}
	return true
}

@(private, require_results)
is_leap_year :: proc "contextless" (year: int) -> bool {
	return year % 4 == 0 && (year % 100 != 0 || year % 400 == 0)
}

@(private, require_results)
days_in_month :: proc "contextless" (year, month: int) -> int {
	switch month {
	case 1, 3, 5, 7, 8, 10, 12:
		return 31
	case 4, 6, 9, 11:
		return 30
	case 2:
		return is_leap_year(year) ? 29 : 28
	case:
		return 0
	}
}

@(private, require_results)
parse_2_digits :: #force_inline proc "contextless" (a, b: u8) -> (int, bool) {
	if !has_class(a, C_DIGIT) || !has_class(b, C_DIGIT) {
		return 0, false
	}
	return int(a - '0') * 10 + int(b - '0'), true
}

// is_date_iso reports whether s is a real YYYY-MM-DD calendar date.
@(require_results)
is_date_iso :: proc "contextless" (s: string) -> bool {
	if len(s) != 10 || s[4] != '-' || s[7] != '-' {
		return false
	}
	for i in 0 ..< 10 {
		if i == 4 || i == 7 {
			continue
		}
		if !has_class(s[i], C_DIGIT) {
			return false
		}
	}
	month, month_ok := parse_2_digits(s[5], s[6])
	day, day_ok := parse_2_digits(s[8], s[9])
	if !month_ok || !day_ok || month < 1 || month > 12 || day < 1 {
		return false
	}
	year := 0
	for i in 0 ..< 4 {
		year = year * 10 + int(s[i] - '0')
	}
	return day <= days_in_month(year, month)
}

// is_rfc3339 reports whether s is an RFC 3339 timestamp with offset.
@(require_results)
is_rfc3339 :: proc "contextless" (s: string) -> bool {
	n := len(s)
	if n < 20 {
		return false
	}
	sep := s[10]
	if sep != 'T' && sep != 't' && sep != ' ' {
		return false
	}
	if !is_date_iso(s[:10]) {
		return false
	}
	if s[13] != ':' || s[16] != ':' {
		return false
	}
	hour, hour_ok := parse_2_digits(s[11], s[12])
	minute, minute_ok := parse_2_digits(s[14], s[15])
	second, second_ok := parse_2_digits(s[17], s[18])
	if !hour_ok || !minute_ok || !second_ok {
		return false
	}
	if hour > 23 || minute > 59 || second > 60 {
		return false
	}
	pos := 19
	if pos < n && s[pos] == '.' {
		pos += 1
		frac_start := pos
		for pos < n && has_class(s[pos], C_DIGIT) {
			pos += 1
		}
		if pos == frac_start {
			return false
		}
	}
	if pos >= n {
		return false
	}
	switch s[pos] {
	case 'Z', 'z':
		return pos + 1 == n
	case '+', '-':
		if pos + 6 != n || s[pos + 3] != ':' {
			return false
		}
		oh, oh_ok := parse_2_digits(s[pos + 1], s[pos + 2])
		om, om_ok := parse_2_digits(s[pos + 4], s[pos + 5])
		if !oh_ok || !om_ok || oh > 23 || om > 59 {
			return false
		}
		return true
	case:
		return false
	}
}

// is_slug reports whether s is a non-empty lowercase hyphen-separated slug.
@(require_results)
is_slug :: proc "contextless" (s: string) -> bool {
	n := len(s)
	if n == 0 {
		return false
	}
	prev_hyphen := false
	for i in 0 ..< n {
		c := s[i]
		if c == '-' {
			if i == 0 || i == n - 1 || prev_hyphen {
				return false
			}
			prev_hyphen = true
			continue
		}
		if !has_class(c, C_SLUG) {
			return false
		}
		prev_hyphen = false
	}
	return true
}

@(private, require_results)
parse_semver_number :: proc "contextless" (s: string, pos: int) -> (int, bool) {
	start := pos
	i := pos
	for i < len(s) && has_class(s[i], C_DIGIT) {
		i += 1
	}
	if i == start {
		return start, false
	}
	if i - start > 1 && s[start] == '0' {
		return start, false
	}
	return i, true
}

@(private, require_results)
parse_semver_identifiers :: proc "contextless" (s: string, pos: int, is_build: bool) -> (int, bool) {
	i := pos
	for {
		start := i
		all_digits := true
		for i < len(s) && s[i] != '.' && s[i] != '+' {
			c := s[i]
			if !has_class(c, C_ALNUM) && c != '-' {
				return pos, false
			}
			if !has_class(c, C_DIGIT) {
				all_digits = false
			}
			i += 1
		}
		if i == start {
			return pos, false
		}
		if !is_build && all_digits && i - start > 1 && s[start] == '0' {
			return pos, false
		}
		if i < len(s) && s[i] == '.' {
			i += 1
			continue
		}
		break
	}
	return i, true
}

// is_semver reports whether s matches SemVer 2.0.0 syntax.
@(require_results)
is_semver :: proc "contextless" (s: string) -> bool {
	pos := 0
	for part in 0 ..< 3 {
		next, ok := parse_semver_number(s, pos)
		if !ok {
			return false
		}
		pos = next
		if part < 2 {
			if pos >= len(s) || s[pos] != '.' {
				return false
			}
			pos += 1
		}
	}
	if pos < len(s) && s[pos] == '-' {
		next, ok := parse_semver_identifiers(s, pos + 1, false)
		if !ok {
			return false
		}
		pos = next
	}
	if pos < len(s) && s[pos] == '+' {
		next, ok := parse_semver_identifiers(s, pos + 1, true)
		if !ok {
			return false
		}
		pos = next
	}
	return pos == len(s)
}

// rune_len returns the UTF-8 codepoint count with an ASCII prefix fast path.
@(require_results)
rune_len :: proc "contextless" (s: string) -> int {
	n := len(s)
	i := 0
	for i < n && s[i] < 0x80 {
		i += 1
	}
	if i == n {
		return n
	}
	count := i
	for i < n {
		if (s[i] & 0xC0) != 0x80 {
			count += 1
		}
		i += 1
	}
	return count
}

// trim slices s after removing leading and trailing ASCII whitespace.
@(require_results)
trim :: proc "contextless" (s: string) -> string {
	start := 0
	end := len(s)
	for start < end && is_ascii_space(s[start]) {
		start += 1
	}
	for end > start && is_ascii_space(s[end - 1]) {
		end -= 1
	}
	return s[start:end]
}

@(private, require_results)
is_ascii_space :: #force_inline proc "contextless" (c: u8) -> bool {
	return c == ' ' || c == '\t' || c == '\n' || c == '\r'
}

// to_lower_into lowercases ASCII letters, borrowing s when already lowercase.
@(require_results)
to_lower_into :: proc "contextless" (s: string, buf: []u8) -> (out: string, ok: bool) {
	needs_change := false
	for i in 0 ..< len(s) {
		if s[i] >= 'A' && s[i] <= 'Z' {
			needs_change = true
			break
		}
	}
	if !needs_change {
		return s, true
	}
	if len(buf) < len(s) {
		return "", false
	}
	for i in 0 ..< len(s) {
		c := s[i]
		if c >= 'A' && c <= 'Z' {
			c += 'a' - 'A'
		}
		buf[i] = c
	}
	return string(buf[:len(s)]), true
}

// to_upper_into uppercases ASCII letters, borrowing s when already uppercase.
@(require_results)
to_upper_into :: proc "contextless" (s: string, buf: []u8) -> (out: string, ok: bool) {
	needs_change := false
	for i in 0 ..< len(s) {
		if s[i] >= 'a' && s[i] <= 'z' {
			needs_change = true
			break
		}
	}
	if !needs_change {
		return s, true
	}
	if len(buf) < len(s) {
		return "", false
	}
	for i in 0 ..< len(s) {
		c := s[i]
		if c >= 'a' && c <= 'z' {
			c -= 'a' - 'A'
		}
		buf[i] = c
	}
	return string(buf[:len(s)]), true
}

// narrow_i8 checks and narrows i64 to i8.
@(require_results)
narrow_i8 :: proc "contextless" (v: i64) -> (i8, bool) {
	if v < i64(min(i8)) || v > i64(max(i8)) {
		return 0, false
	}
	return i8(v), true
}

// narrow_i16 checks and narrows i64 to i16.
@(require_results)
narrow_i16 :: proc "contextless" (v: i64) -> (i16, bool) {
	if v < i64(min(i16)) || v > i64(max(i16)) {
		return 0, false
	}
	return i16(v), true
}

// narrow_i32 checks and narrows i64 to i32.
@(require_results)
narrow_i32 :: proc "contextless" (v: i64) -> (i32, bool) {
	if v < i64(min(i32)) || v > i64(max(i32)) {
		return 0, false
	}
	return i32(v), true
}

// narrow_int checks and narrows i64 to int.
@(require_results)
narrow_int :: proc "contextless" (v: i64) -> (int, bool) {
	if v < i64(min(int)) || v > i64(max(int)) {
		return 0, false
	}
	return int(v), true
}

// narrow_u8 checks and narrows u64 to u8.
@(require_results)
narrow_u8 :: proc "contextless" (v: u64) -> (u8, bool) {
	if v > u64(max(u8)) {
		return 0, false
	}
	return u8(v), true
}

// narrow_u16 checks and narrows u64 to u16.
@(require_results)
narrow_u16 :: proc "contextless" (v: u64) -> (u16, bool) {
	if v > u64(max(u16)) {
		return 0, false
	}
	return u16(v), true
}

// narrow_u32 checks and narrows u64 to u32.
@(require_results)
narrow_u32 :: proc "contextless" (v: u64) -> (u32, bool) {
	if v > u64(max(u32)) {
		return 0, false
	}
	return u32(v), true
}

// narrow_uint checks and narrows u64 to uint.
@(require_results)
narrow_uint :: proc "contextless" (v: u64) -> (uint, bool) {
	if v > u64(max(uint)) {
		return 0, false
	}
	return uint(v), true
}

// narrow_f32 checks and narrows finite f64 to f32 without overflow.
@(require_results)
narrow_f32 :: proc "contextless" (v: f64) -> (f32, bool) {
	// Value-only IEEE-754 bit inspection (8-byte f64 -> u64, 4-byte f32 -> u32).
	in_bits := transmute(u64)v
	if (in_bits & 0x7FF0_0000_0000_0000) == 0x7FF0_0000_0000_0000 {
		return 0, false
	}
	out := f32(v)
	out_bits := transmute(u32)out
	if (out_bits & 0x7F80_0000) == 0x7F80_0000 {
		return 0, false
	}
	return out, true
}
