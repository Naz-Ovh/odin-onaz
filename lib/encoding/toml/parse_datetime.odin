// TOML 1.1 date, local time, local datetime, and offset datetime parser
// (including optional seconds and proleptic Gregorian calendar validation).
package toml

@(private, require_results)
datetime_lookahead :: proc(src: string, pos: int) -> bool {
	rem := len(src) - pos
	if rem >= 5 && is_dec(src[pos]) && is_dec(src[pos + 1]) && is_dec(src[pos + 2]) && is_dec(src[pos + 3]) && src[pos + 4] == '-' {
		return true
	}
	if rem >= 3 && is_dec(src[pos]) && is_dec(src[pos + 1]) && src[pos + 2] == ':' {
		return true
	}
	return false
}

@(private, require_results)
days_in_month :: proc(year: i32, month: u8) -> u8 {
	switch month {
	case 1, 3, 5, 7, 8, 10, 12:
		return 31
	case 4, 6, 9, 11:
		return 30
	case 2:
		leap := (year % 4 == 0 && year % 100 != 0) || (year % 400 == 0)
		return 29 if leap else 28
	}
	return 0
}

@(private, require_results)
scan_digits :: proc(src: string, pos, count: int) -> (val: u32, ok: bool) {
	if pos + count > len(src) {
		return 0, false
	}
	v := u32(0)
	for i in 0 ..< count {
		c := src[pos + i]
		if !is_dec(c) {
			return 0, false
		}
		v = v * 10 + u32(c - '0')
	}
	return v, true
}

@(private, require_results)
scan_time_part :: proc(src: string, pos: int, dt: ^Datetime) -> (next_pos: int, ok: bool) {
	hh, okh := scan_digits(src, pos, 2)
	if !okh || hh > 23 || pos + 2 >= len(src) || src[pos + 2] != ':' {
		return pos, false
	}
	mm, okm := scan_digits(src, pos + 3, 2)
	if !okm || mm > 59 {
		return pos + 3, false
	}
	dt.hour = u8(hh)
	dt.minute = u8(mm)
	p := pos + 5

	if p >= len(src) || src[p] != ':' {
		dt.second = 0
		dt.nanosecond = 0
		return p, true
	}
	ss, oks := scan_digits(src, p + 1, 2)
	if !oks || ss > 60 {
		return p + 1, false
	}
	dt.second = u8(ss)
	p += 3

	if p < len(src) && src[p] == '.' {
		p += 1
		if p >= len(src) || !is_dec(src[p]) {
			return p, false
		}
		scale := u32(100_000_000)
		ns := u32(0)
		for p < len(src) && is_dec(src[p]) {
			if scale > 0 {
				ns += u32(src[p] - '0') * scale
				scale /= 10
			}
			p += 1
		}
		dt.nanosecond = ns
	}
	return p, true
}

@(private, require_results)
parse_datetime_at :: proc(ps: ^Parser_State) -> (dt: Datetime, kind: Kind, st: Status) {
	src := ps.src
	p := ps.pos
	if p + 3 <= len(src) && is_dec(src[p]) && is_dec(src[p + 1]) && src[p + 2] == ':' {
		np, ok := scan_time_part(src, p, &dt)
		if !ok {
			return {}, .Time_Local, ps_fail(ps, .Err_Syntax, np, "invalid local time")
		}
		ps.pos = np
		return dt, .Time_Local, .Ok
	}

	yr, oky := scan_digits(src, p, 4)
	if !oky || p + 4 >= len(src) || src[p + 4] != '-' {
		return {}, .Date_Local, ps_fail(ps, .Err_Syntax, p, "invalid date year")
	}
	mo, okm := scan_digits(src, p + 5, 2)
	if !okm || mo < 1 || mo > 12 || p + 7 >= len(src) || src[p + 7] != '-' {
		return {}, .Date_Local, ps_fail(ps, .Err_Syntax, p + 5, "invalid date month")
	}
	dy, okd := scan_digits(src, p + 8, 2)
	if !okd || dy < 1 || dy > u32(days_in_month(i32(yr), u8(mo))) {
		return {}, .Date_Local, ps_fail(ps, .Err_Syntax, p + 8, "invalid date day")
	}
	dt.year = i32(yr)
	dt.month = u8(mo)
	dt.day = u8(dy)
	p += 10

	has_time := false
	if p < len(src) {
		sep := src[p]
		if sep == 'T' || sep == 't' {
			p += 1
			has_time = true
		} else if sep == ' ' && p + 1 < len(src) && is_dec(src[p + 1]) {
			p += 1
			has_time = true
		}
	}
	if !has_time {
		ps.pos = p
		return dt, .Date_Local, .Ok
	}

	tp, okt := scan_time_part(src, p, &dt)
	if !okt {
		return {}, .Datetime_Local, ps_fail(ps, .Err_Syntax, tp, "invalid time in datetime")
	}
	p = tp
	if p < len(src) && (src[p] == 'Z' || src[p] == 'z') {
		dt.offset_seconds = 0
		ps.pos = p + 1
		return dt, .Datetime_Offset, .Ok
	}
	if p < len(src) && (src[p] == '+' || src[p] == '-') {
		sign := i32(-1) if src[p] == '-' else i32(1)
		oh, okoh := scan_digits(src, p + 1, 2)
		if !okoh || oh > 23 || p + 3 >= len(src) || src[p + 3] != ':' {
			return {}, .Datetime_Offset, ps_fail(ps, .Err_Syntax, p, "invalid timezone offset")
		}
		om, okom := scan_digits(src, p + 4, 2)
		if !okom || om > 59 {
			return {}, .Datetime_Offset, ps_fail(ps, .Err_Syntax, p + 4, "invalid timezone offset minutes")
		}
		dt.offset_seconds = sign * (i32(oh) * 3600 + i32(om) * 60)
		ps.pos = p + 6
		return dt, .Datetime_Offset, .Ok
	}
	ps.pos = p
	return dt, .Datetime_Local, .Ok
}

// datetime_from_str parses a standalone RFC 3339 / TOML 1.1 datetime string.
@(require_results)
datetime_from_str :: proc(s: string) -> (dt: Datetime, kind: Kind, st: Status) {
	ps := Parser_State{src = s}
	parsed, k, pst := parse_datetime_at(&ps)
	if pst != .Ok {
		return {}, .Date_Local, pst
	}
	if ps.pos != len(s) {
		return {}, .Date_Local, .Err_Syntax
	}
	return parsed, k, .Ok
}
