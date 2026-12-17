package cron

import "base:intrinsics"

// Matching and search over Schedule bitmasks. Search steps months and
// hours with count_trailing_zeros/count_leading_zeros jumps and bounds
// the year horizon by one 400-year Gregorian cycle (capped at 9999).

@(require_results)
schedule_has_any :: proc(s: Schedule) -> bool {
	return s.seconds != 0 && s.minutes != 0 && s.hours != 0 && s.dom != 0 && s.months != 0 && s.dow != 0
}

@(require_results)
day_matches :: proc(s: Schedule, day, dow: u8) -> bool {
	dom_ok := (s.dom >> uint(day)) & 1 != 0
	dow_ok := (s.dow >> uint(dow)) & 1 != 0
	if s.dom_star && s.dow_star {
		return true
	}
	if !s.dom_star && !s.dow_star {
		return dom_ok || dow_ok
	}
	return dom_ok && dow_ok
}

@(require_results)
month_matches :: proc(s: Schedule, month: int) -> bool {
	return (s.months >> uint(month)) & 1 != 0
}

@(require_results)
first_month :: proc(mask: u16) -> int {
	if mask == 0 {
		return 0
	}
	return int(intrinsics.count_trailing_zeros(mask))
}

@(require_results)
last_month :: proc(mask: u16) -> int {
	if mask == 0 {
		return 0
	}
	return 15 - int(intrinsics.count_leading_zeros(mask))
}

@(require_results)
next_month :: proc(mask: u16, cur: int) -> (int, bool) {
	if cur >= 12 {
		return 0, false
	}
	bits := mask >> uint(cur + 1)
	if bits == 0 {
		return 0, false
	}
	return cur + 1 + int(intrinsics.count_trailing_zeros(bits)), true
}

@(require_results)
prev_month :: proc(mask: u16, cur: int) -> (int, bool) {
	if cur <= 1 {
		return 0, false
	}
	bits := mask & ((u16(1) << uint(cur)) - 1)
	if bits == 0 {
		return 0, false
	}
	return 15 - int(intrinsics.count_leading_zeros(bits)), true
}

@(require_results)
next_time_of_day :: proc(s: Schedule, h, m, sec: int) -> (int, bool) {
	h_cursor := h
	for {
		hbits := s.hours >> uint(h_cursor)
		if hbits == 0 {
			return 0, false
		}
		h2 := h_cursor + int(intrinsics.count_trailing_zeros(hbits))
		m_cursor := 0
		if h2 == h {
			m_cursor = m
		}
		for {
			mbits := s.minutes >> uint(m_cursor)
			if mbits == 0 {
				break
			}
			m2 := m_cursor + int(intrinsics.count_trailing_zeros(mbits))
			s_cursor := 0
			if h2 == h && m2 == m {
				s_cursor = sec
			}
			sbits := s.seconds >> uint(s_cursor)
			if sbits != 0 {
				sec2 := s_cursor + int(intrinsics.count_trailing_zeros(sbits))
				return h2 * 3600 + m2 * 60 + sec2, true
			}
			if m2 == 59 {
				break
			}
			m_cursor = m2 + 1
		}
		if h2 == 23 {
			return 0, false
		}
		h_cursor = h2 + 1
	}
}

@(require_results)
highest_bit_u64 :: proc(mask: u64, limit: int) -> (int, bool) {
	if limit < 0 {
		return 0, false
	}
	bits: u64
	if limit >= 63 {
		bits = mask
	} else {
		bits = mask & ((u64(1) << uint(limit + 1)) - 1)
	}
	if bits == 0 {
		return 0, false
	}
	return 63 - int(intrinsics.count_leading_zeros(bits)), true
}

@(require_results)
prev_time_of_day :: proc(s: Schedule, h, m, sec: int) -> (int, bool) {
	h_cursor := h
	for {
		hbits := s.hours & ((u32(1) << uint(h_cursor + 1)) - 1)
		if hbits == 0 {
			return 0, false
		}
		h2 := 31 - int(intrinsics.count_leading_zeros(hbits))
		m_cursor := 59
		if h2 == h {
			m_cursor = m
		}
		for {
			m2, mok := highest_bit_u64(s.minutes, m_cursor)
			if !mok {
				break
			}
			s_cursor := 59
			if h2 == h && m2 == m {
				s_cursor = sec
			}
			sec2, sok := highest_bit_u64(s.seconds, s_cursor)
			if sok {
				return h2 * 3600 + m2 * 60 + sec2, true
			}
			if m2 == 0 {
				break
			}
			m_cursor = m2 - 1
		}
		if h2 == 0 {
			return 0, false
		}
		h_cursor = h2 - 1
	}
}

// matches reports whether unix_sec falls on a scheduled instant.
@(require_results)
matches :: proc(s: Schedule, unix_sec: i64) -> bool {
	if !schedule_has_any(s) {
		return false
	}
	dt := unix_to_utc(unix_sec)
	if (s.seconds >> uint(dt.second)) & 1 == 0 {
		return false
	}
	if (s.minutes >> uint(dt.minute)) & 1 == 0 {
		return false
	}
	if (s.hours >> uint(dt.hour)) & 1 == 0 {
		return false
	}
	if !month_matches(s, int(dt.month)) {
		return false
	}
	return day_matches(s, dt.day, dt.dow)
}

// next_after returns the first scheduled instant strictly after unix_sec.
@(require_results)
next_after :: proc(s: Schedule, unix_sec: i64) -> (i64, Error) {
	if !schedule_has_any(s) || unix_sec == I64_MAX {
		return 0, .No_Match
	}
	start := unix_sec + 1
	days := floor_div_i64(start, 86400)
	tod := int(start - days * 86400)
	y, mo, da := civil_from_days(days)
	year := int(y)
	month := int(mo)
	day := int(da)
	tod_h := tod / 3600
	tod_m := (tod % 3600) / 60
	tod_s := tod % 60
	limit_year := year + 400
	if limit_year > 9999 {
		limit_year = 9999
	}
	for {
		if year > limit_year || year > 9999 {
			return 0, .No_Match
		}
		if !month_matches(s, month) {
			nm, ok := next_month(s.months, month)
			if ok {
				month = nm
			} else {
				year += 1
				month = first_month(s.months)
			}
			day = 1
			days = days_from_civil(i32(year), u8(month), 1)
			tod_h, tod_m, tod_s = 0, 0, 0
			continue
		}
		if day_matches(s, u8(day), dow_from_days(days)) {
			t, ok := next_time_of_day(s, tod_h, tod_m, tod_s)
			if ok {
				return days * 86400 + i64(t), .None
			}
		}
		day += 1
		if day > int(days_in_month(i32(year), u8(month))) {
			day = 1
			month += 1
			if month > 12 {
				month = 1
				year += 1
			}
			days = days_from_civil(i32(year), u8(month), 1)
		} else {
			days += 1
		}
		tod_h, tod_m, tod_s = 0, 0, 0
	}
}

// prev_before returns the last scheduled instant strictly before unix_sec.
@(require_results)
prev_before :: proc(s: Schedule, unix_sec: i64) -> (i64, Error) {
	if !schedule_has_any(s) || unix_sec == I64_MIN {
		return 0, .No_Match
	}
	start := unix_sec - 1
	days := floor_div_i64(start, 86400)
	tod := int(start - days * 86400)
	y, mo, da := civil_from_days(days)
	year := int(y)
	month := int(mo)
	day := int(da)
	tod_h := tod / 3600
	tod_m := (tod % 3600) / 60
	tod_s := tod % 60
	limit_year := year - 400
	if limit_year < 1 {
		limit_year = 1
	}
	for {
		if year < limit_year || year < 1 {
			return 0, .No_Match
		}
		if !month_matches(s, month) {
			pm, ok := prev_month(s.months, month)
			if ok {
				month = pm
			} else {
				year -= 1
				month = last_month(s.months)
			}
			day = int(days_in_month(i32(year), u8(month)))
			days = days_from_civil(i32(year), u8(month), u8(day))
			tod_h, tod_m, tod_s = 23, 59, 59
			continue
		}
		if day_matches(s, u8(day), dow_from_days(days)) {
			t, ok := prev_time_of_day(s, tod_h, tod_m, tod_s)
			if ok {
				return days * 86400 + i64(t), .None
			}
		}
		day -= 1
		if day < 1 {
			month -= 1
			if month < 1 {
				month = 12
				year -= 1
			}
			day = int(days_in_month(i32(year), u8(month)))
			days = days_from_civil(i32(year), u8(month), u8(day))
		} else {
			days -= 1
		}
		tod_h, tod_m, tod_s = 23, 59, 59
	}
}

// next_n writes up to len(out) consecutive runs strictly after unix_sec.
@(require_results)
next_n :: proc(s: Schedule, unix_sec: i64, out: []i64) -> (count: int, err: Error) {
	cur := unix_sec
	for count < len(out) {
		nxt, e := next_after(s, cur)
		if e != .None {
			return count, e
		}
		out[count] = nxt
		count += 1
		cur = nxt
	}
	return count, .None
}
