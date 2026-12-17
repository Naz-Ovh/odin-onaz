package cron

// Civil-calendar math from Howard Hinnant's algorithms: branchless
// O(1) day <-> civil conversion, exact Gregorian leap rules, and
// proleptic dates across years 1..9999. No OS or time calls.

@(require_results)
floor_div_i64 :: proc(a, b: i64) -> i64 {
	q := a / b
	r := a % b
	if r < 0 {
		q -= 1
	}
	return q
}

@(require_results)
is_leap_year :: proc(year: i32) -> bool {
	return year % 4 == 0 && (year % 100 != 0 || year % 400 == 0)
}

@(require_results)
days_in_month :: proc(year: i32, month: u8) -> u8 {
	@(static) TABLE := [12]u8{31, 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31}
	if month < 1 || month > 12 {
		return 0
	}
	if month == 2 && is_leap_year(year) {
		return 29
	}
	return TABLE[month - 1]
}

// days_from_civil returns days since 1970-01-01 for a proleptic
// Gregorian date.
@(require_results)
days_from_civil :: proc(year: i32, month, day: u8) -> i64 {
	y := i64(year)
	m := i64(month)
	d := i64(day)
	if m <= 2 {
		y -= 1
	}
	era := floor_div_i64(y, 400)
	yoe := y - era * 400
	mp := i64(0)
	if m > 2 {
		mp = m - 3
	} else {
		mp = m + 9
	}
	doy := (153 * mp + 2) / 5 + d - 1
	doe := yoe * 365 + yoe / 4 - yoe / 100 + doy
	return era * 146097 + doe - 719468
}

// civil_from_days is the inverse of days_from_civil.
@(require_results)
civil_from_days :: proc(days: i64) -> (year: i32, month, day: u8) {
	z := days + 719468
	era := floor_div_i64(z, 146097)
	doe := z - era * 146097
	yoe := (doe - doe / 1460 + doe / 36524 - doe / 146096) / 365
	y := yoe + era * 400
	doy := doe - (365 * yoe + yoe / 4 - yoe / 100)
	mp := (5 * doy + 2) / 153
	d := doy - (153 * mp + 2) / 5 + 1
	m := mp + 3
	if mp >= 10 {
		m = mp - 9
	}
	if m <= 2 {
		y += 1
	}
	return i32(y), u8(m), u8(d)
}

// dow_from_days maps days since 1970-01-01 to 0=Sunday..6=Saturday.
@(require_results)
dow_from_days :: proc(days: i64) -> u8 {
	r := (days + 4) % 7
	if r < 0 {
		r += 7
	}
	return u8(r)
}

@(require_results)
unix_to_utc :: proc(unix_sec: i64) -> Date_Time {
	days := floor_div_i64(unix_sec, 86400)
	rem := unix_sec - days * 86400
	y, m, d := civil_from_days(days)
	return Date_Time{
		year   = y,
		month  = m,
		day    = d,
		hour   = u8(rem / 3600),
		minute = u8((rem % 3600) / 60),
		second = u8(rem % 60),
		dow    = dow_from_days(days),
	}
}

@(require_results)
utc_to_unix :: proc(dt: Date_Time) -> i64 {
	days := days_from_civil(dt.year, dt.month, dt.day)
	secs := i64(dt.hour) * 3600 + i64(dt.minute) * 60 + i64(dt.second)
	return days * 86400 + secs
}
