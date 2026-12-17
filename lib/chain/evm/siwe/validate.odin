package siwe

// ABNF and RFC 3986 / RFC 3339 validators used by parse and format.

@(private)
is_alpha_ascii :: proc(c: u8) -> bool {
	return (c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z')
}

@(private)
is_digit_ascii :: proc(c: u8) -> bool {
	return c >= '0' && c <= '9'
}

@(private)
is_alnum_ascii :: proc(c: u8) -> bool {
	return is_alpha_ascii(c) || is_digit_ascii(c)
}

@(private)
is_hex_ascii :: proc(c: u8) -> bool {
	return is_digit_ascii(c) || (c >= 'a' && c <= 'f') || (c >= 'A' && c <= 'F')
}

@(private)
is_unreserved :: proc(c: u8) -> bool {
	if is_alnum_ascii(c) {
		return true
	}
	switch c {
	case '-', '.', '_', '~':
		return true
	}
	return false
}

@(private)
is_sub_delim :: proc(c: u8) -> bool {
	switch c {
	case '!', '$', '&', '\'', '(', ')', '*', '+', ',', ';', '=':
		return true
	}
	return false
}

@(private)
is_gen_delim :: proc(c: u8) -> bool {
	switch c {
	case ':', '/', '?', '#', '[', ']', '@':
		return true
	}
	return false
}

@(private)
is_pchar_char :: proc(c: u8) -> bool {
	return is_unreserved(c) || is_sub_delim(c) || c == ':' || c == '@'
}

@(private)
percent_valid :: proc(s: string, i: int) -> bool {
	return i + 2 < len(s) && is_hex_ascii(s[i + 1]) && is_hex_ascii(s[i + 2])
}

@(private, require_results)
valid_scheme :: proc(s: string) -> bool {
	if len(s) == 0 || !is_alpha_ascii(s[0]) {
		return false
	}
	for i in 1 ..< len(s) {
		c := s[i]
		if is_alnum_ascii(c) || c == '+' || c == '-' || c == '.' {
			continue
		}
		return false
	}
	return true
}

@(private, require_results)
valid_userinfo :: proc(s: string) -> bool {
	for i := 0; i < len(s); {
		c := s[i]
		if c == '%' {
			if !percent_valid(s, i) {
				return false
			}
			i += 3
			continue
		}
		if is_unreserved(c) || is_sub_delim(c) || c == ':' {
			i += 1
			continue
		}
		return false
	}
	return true
}

@(private, require_results)
valid_reg_name :: proc(s: string) -> bool {
	if len(s) == 0 {
		return false
	}
	for i := 0; i < len(s); {
		c := s[i]
		if c == '%' {
			if !percent_valid(s, i) {
				return false
			}
			i += 3
			continue
		}
		if is_unreserved(c) || is_sub_delim(c) {
			i += 1
			continue
		}
		return false
	}
	return true
}

@(private, require_results)
valid_port :: proc(s: string) -> bool {
	for i in 0 ..< len(s) {
		if !is_digit_ascii(s[i]) {
			return false
		}
	}
	return true
}

@(private, require_results)
valid_ip_literal :: proc(s: string) -> bool {
	if len(s) == 0 {
		return false
	}
	if s[0] == 'v' || s[0] == 'V' {
		i := 1
		start := i
		for i < len(s) && is_hex_ascii(s[i]) {
			i += 1
		}
		if i == start || i >= len(s) || s[i] != '.' {
			return false
		}
		i += 1
		if i >= len(s) {
			return false
		}
		for ; i < len(s); i += 1 {
			c := s[i]
			if is_unreserved(c) || is_sub_delim(c) || c == ':' {
				continue
			}
			return false
		}
		return true
	}
	for i in 0 ..< len(s) {
		c := s[i]
		if is_hex_ascii(c) || c == ':' || c == '.' {
			continue
		}
		return false
	}
	return true
}

@(private, require_results)
valid_host_port :: proc(s: string) -> bool {
	if len(s) == 0 {
		return false
	}
	if s[0] == '[' {
		close := -1
		for i := 1; i < len(s); i += 1 {
			if s[i] == ']' {
				close = i
				break
			}
		}
		if close <= 1 {
			return false
		}
		if !valid_ip_literal(s[1:close]) {
			return false
		}
		rest := s[close + 1:]
		if len(rest) == 0 {
			return true
		}
		if rest[0] != ':' {
			return false
		}
		return valid_port(rest[1:])
	}
	host := s
	port := ""
	has_port := false
	for i := 0; i < len(s); i += 1 {
		if s[i] == ':' {
			host = s[:i]
			port = s[i + 1:]
			has_port = true
			break
		}
	}
	if has_port && !valid_port(port) {
		return false
	}
	return valid_reg_name(host)
}

@(private, require_results)
valid_authority :: proc(s: string) -> bool {
	if len(s) == 0 {
		return false
	}
	host_start := 0
	at := -1
	for i := 0; i < len(s); i += 1 {
		if s[i] == '@' {
			at = i
			break
		}
	}
	if at >= 0 {
		if !valid_userinfo(s[:at]) {
			return false
		}
		host_start = at + 1
	}
	if host_start >= len(s) {
		return false
	}
	return valid_host_port(s[host_start:])
}

@(private, require_results)
valid_uri_tail :: proc(s: string, start: int, allow_question: bool) -> bool {
	for i := start; i < len(s); {
		c := s[i]
		if c == '%' {
			if !percent_valid(s, i) {
				return false
			}
			i += 3
			continue
		}
		if is_pchar_char(c) || c == '/' || (allow_question && c == '?') {
			i += 1
			continue
		}
		return false
	}
	return true
}

@(private, require_results)
valid_uri :: proc(s: string) -> bool {
	if len(s) == 0 {
		return false
	}
	colon := -1
	for i := 0; i < len(s); i += 1 {
		if s[i] == ':' {
			colon = i
			break
		}
	}
	if colon <= 0 {
		return false
	}
	if !valid_scheme(s[:colon]) {
		return false
	}
	pos := colon + 1
	if pos + 1 < len(s) && s[pos] == '/' && s[pos + 1] == '/' {
		pos += 2
		auth_start := pos
		for pos < len(s) && s[pos] != '/' && s[pos] != '?' && s[pos] != '#' {
			pos += 1
		}
		if pos == auth_start || !valid_authority(s[auth_start:pos]) {
			return false
		}
		path_start := pos
		for pos < len(s) && s[pos] != '?' && s[pos] != '#' {
			pos += 1
		}
		if !valid_uri_tail(s[path_start:pos], 0, false) {
			return false
		}
	} else {
		path_start := pos
		for pos < len(s) && s[pos] != '?' && s[pos] != '#' {
			pos += 1
		}
		if !valid_uri_tail(s[path_start:pos], 0, false) {
			return false
		}
	}
	if pos < len(s) && s[pos] == '?' {
		pos += 1
		q_start := pos
		for pos < len(s) && s[pos] != '#' {
			pos += 1
		}
		if !valid_uri_tail(s[q_start:pos], 0, true) {
			return false
		}
	}
	if pos < len(s) && s[pos] == '#' {
		pos += 1
		if !valid_uri_tail(s[pos:], 0, true) {
			return false
		}
		pos = len(s)
	}
	return pos == len(s)
}

@(private, require_results)
valid_statement :: proc(s: string) -> bool {
	for i in 0 ..< len(s) {
		c := s[i]
		if c == ' ' || is_unreserved(c) || is_sub_delim(c) || is_gen_delim(c) {
			continue
		}
		return false
	}
	return true
}

@(private, require_results)
valid_request_id :: proc(s: string) -> bool {
	for i := 0; i < len(s); {
		c := s[i]
		if c == '%' {
			if !percent_valid(s, i) {
				return false
			}
			i += 3
			continue
		}
		if is_pchar_char(c) {
			i += 1
			continue
		}
		return false
	}
	return true
}

@(private, require_results)
valid_nonce :: proc(s: string) -> bool {
	if len(s) < 8 {
		return false
	}
	for i in 0 ..< len(s) {
		if !is_alnum_ascii(s[i]) {
			return false
		}
	}
	return true
}

@(private, require_results)
parse_digits :: proc(s: string, start, count: int) -> (int, bool) {
	if start < 0 || count <= 0 || start + count > len(s) {
		return 0, false
	}
	v := 0
	for i in start ..< start + count {
		c := s[i]
		if !is_digit_ascii(c) {
			return 0, false
		}
		v = v * 10 + int(c - '0')
	}
	return v, true
}

@(private, require_results)
is_leap_year :: proc(year: int) -> bool {
	return year % 4 == 0 && (year % 100 != 0 || year % 400 == 0)
}

@(private, require_results)
days_in_month :: proc(year, month: int) -> int {
	switch month {
	case 1, 3, 5, 7, 8, 10, 12:
		return 31
	case 4, 6, 9, 11:
		return 30
	case 2:
		return 29 if is_leap_year(year) else 28
	}
	return 0
}

// days_from_civil converts a proleptic Gregorian date to days since
// 1970-01-01 (Howard Hinnant's algorithm, floor division safe).
@(private, require_results)
days_from_civil :: proc(year, month, day: int) -> i64 {
	y := i64(year)
	m := i64(month)
	d := i64(day)
	if m <= 2 {
		y -= 1
	}
	era := y / 400
	if y < 0 && y % 400 != 0 {
		era -= 1
	}
	yoe := y - era * 400
	mp := m + (m > 2 ? -3 : 9)
	doy := (153 * mp + 2) / 5 + d - 1
	doe := yoe * 365 + yoe / 4 - yoe / 100 + doy
	return era * 146097 + doe - 719468
}

// parse_date_time strictly validates an RFC 3339 date-time and returns
// the instant as Unix seconds (fractional seconds are validated but
// truncated for comparisons).
@(private, require_results)
parse_date_time :: proc(s: string) -> (i64, bool) {
	if len(s) < 20 {
		return 0, false
	}
	year, ok_y := parse_digits(s, 0, 4)
	if !ok_y || s[4] != '-' {
		return 0, false
	}
	month, ok_mo := parse_digits(s, 5, 2)
	if !ok_mo || s[7] != '-' {
		return 0, false
	}
	day, ok_d := parse_digits(s, 8, 2)
	if !ok_d || (s[10] != 'T' && s[10] != 't') {
		return 0, false
	}
	hour, ok_h := parse_digits(s, 11, 2)
	if !ok_h || s[13] != ':' {
		return 0, false
	}
	minute, ok_mi := parse_digits(s, 14, 2)
	if !ok_mi || s[16] != ':' {
		return 0, false
	}
	second, ok_s := parse_digits(s, 17, 2)
	if !ok_s {
		return 0, false
	}
	if month < 1 || month > 12 || day < 1 || day > days_in_month(year, month) {
		return 0, false
	}
	if hour > 23 || minute > 59 || second > 60 {
		return 0, false
	}
	if second == 60 {
		if hour != 23 || minute != 59 {
			return 0, false
		}
		second = 59
	}
	pos := 19
	if pos < len(s) && s[pos] == '.' {
		pos += 1
		frac_start := pos
		for pos < len(s) && is_digit_ascii(s[pos]) {
			pos += 1
		}
		if pos == frac_start {
			return 0, false
		}
	}
	if pos >= len(s) {
		return 0, false
	}
	offset_minutes := 0
	if s[pos] == 'Z' || s[pos] == 'z' {
		pos += 1
	} else if s[pos] == '+' || s[pos] == '-' {
		sign := 1
		if s[pos] == '-' {
			sign = -1
		}
		pos += 1
		if pos + 5 > len(s) || s[pos + 2] != ':' {
			return 0, false
		}
		oh, ok_oh := parse_digits(s, pos, 2)
		om, ok_om := parse_digits(s, pos + 3, 2)
		if !ok_oh || !ok_om || oh > 23 || om > 59 {
			return 0, false
		}
		offset_minutes = sign * (oh * 60 + om)
		pos += 5
	} else {
		return 0, false
	}
	if pos != len(s) {
		return 0, false
	}
	days := days_from_civil(year, month, day)
	return days * 86400 + i64(hour) * 3600 + i64(minute) * 60 + i64(second) - i64(offset_minutes) * 60, true
}
