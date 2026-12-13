package http

// RFC 6265 cookie date parsing (section 5.1.1 shapes) and the
// days-from-civil conversion behind it.

// days_from_civil is Howard Hinnant's days-from-civil algorithm:
// days since 1970-01-01 for a proleptic Gregorian date.
days_from_civil :: proc "contextless" (y_in: i64, month: i64, day: i64) -> i64 {
	y := y_in
	if month <= 2 {
		y -= 1
	}
	era := y / 400
	if y < 0 && y % 400 != 0 {
		era -= 1
	}
	yoe := y - era * 400
	mp := month - 3
	if month <= 2 {
		mp = month + 9
	}
	doy := (153 * mp + 2) / 5 + day - 1
	doe := yoe * 365 + yoe / 4 - yoe / 100 + doy
	return era * 146097 + doe - 719468
}

month_from_name :: proc "contextless" (s: string, at: int) -> (month: int, ok: bool) {
	if at + 3 > len(s) {
		return 0, false
	}
	switch lower_byte(s[at]) {
	case 'j':
		if lower_byte(s[at + 1]) == 'a' && lower_byte(s[at + 2]) == 'n' {
			return 1, true
		}
		if lower_byte(s[at + 1]) == 'u' && lower_byte(s[at + 2]) == 'n' {
			return 6, true
		}
		if lower_byte(s[at + 1]) == 'u' && lower_byte(s[at + 2]) == 'l' {
			return 7, true
		}
	case 'f':
		if eq_ignore_case(s[at:at + 3], "feb") {
			return 2, true
		}
	case 'm':
		if lower_byte(s[at + 1]) == 'a' && lower_byte(s[at + 2]) == 'r' {
			return 3, true
		}
		if lower_byte(s[at + 1]) == 'a' && lower_byte(s[at + 2]) == 'y' {
			return 5, true
		}
	case 'a':
		if lower_byte(s[at + 1]) == 'p' {
			return 4, true
		}
		if lower_byte(s[at + 1]) == 'u' {
			return 8, true
		}
	case 's':
		if lower_byte(s[at + 1]) == 'e' {
			return 9, true
		}
	case 'o':
		if lower_byte(s[at + 1]) == 'c' {
			return 10, true
		}
	case 'n':
		if lower_byte(s[at + 1]) == 'o' {
			return 11, true
		}
	case 'd':
		if lower_byte(s[at + 1]) == 'e' {
			return 12, true
		}
	}
	return 0, false
}

// parse_cookie_date parses the three RFC 6265 date shapes (IMF-fixdate,
// RFC 850 two-digit year, asctime) into Unix seconds. It follows the
// RFC 6265 section 5.1.1 token scan loosely: find a month name, an
// hh:mm:ss time, a 1-2 digit day and a 2- or 4-digit year (two-digit
// years 70-99 map to 19xx, 00-69 to 20xx).
parse_cookie_date :: proc "contextless" (s: string) -> (unix: i64, ok: bool) {
	month := 0
	month_at := -1
	for i := 0; i + 3 <= len(s); i += 1 {
		c := lower_byte(s[i])
		if (c >= 'a' && c <= 'z') {
			if m, found := month_from_name(s, i); found {
				month = m
				month_at = i
				break
			}
		}
	}
	if month_at < 0 {
		return 0, false
	}
	hour, minute, second := 0, 0, 0
	time_at := -1
	time_len := 0
	for i := 0; i + 7 <= len(s); i += 1 {
		if is_digit(s[i]) && is_digit(s[i + 1]) && s[i + 2] == ':' {
			h1, ok1 := twodigit_at(s, i)
			m1, ok2 := twodigit_at(s, i + 3)
			s1, ok3 := twodigit_at(s, i + 6)
			if ok1 && ok2 && ok3 {
				hour, minute, second = h1, m1, s1
				time_at = i
				time_len = 8
				break
			}
		}
	}
	if time_at < 0 {
		return 0, false
	}
	day := 0
	year := 0
	i := 0
	for i < len(s) {
		if i >= time_at && i < time_at + time_len {
			i = time_at + time_len
			continue
		}
		if is_digit(s[i]) {
			start := i
			value := 0
			for i < len(s) && is_digit(s[i]) {
				value = value * 10 + int(s[i] - '0')
				i += 1
			}
			run_len := i - start
			if day == 0 && run_len <= 2 && value >= 1 && value <= 31 {
				day = value
			} else if year == 0 && run_len == 4 {
				year = value
			} else if year == 0 && run_len == 2 {
				if value >= 70 {
					year = 1900 + value
				} else {
					year = 2000 + value
				}
			}
			continue
		}
		i += 1
	}
	if day == 0 || year == 0 || hour > 23 || minute > 59 || second > 60 {
		return 0, false
	}
	days := days_from_civil(i64(year), i64(month), i64(day))
	return days * 86400 + i64(hour) * 3600 + i64(minute) * 60 + i64(second), true
}

is_digit :: proc "contextless" (c: byte) -> bool {
	return c >= '0' && c <= '9'
}

twodigit_at :: proc "contextless" (s: string, at: int) -> (value: int, ok: bool) {
	if at + 1 >= len(s) || !is_digit(s[at]) || !is_digit(s[at + 1]) {
		return 0, false
	}
	return int(s[at] - '0') * 10 + int(s[at + 1] - '0'), true
}

