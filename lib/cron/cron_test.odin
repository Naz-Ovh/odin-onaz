#+build !freestanding
#+build !js
package cron

import "core:mem"
import "core:testing"

@(private)
t_unix :: proc(year: i32, month, day, hour, minute, second: u8) -> i64 {
	return utc_to_unix(Date_Time{
		year = year,
		month = month,
		day = day,
		hour = hour,
		minute = minute,
		second = second,
	})
}

@(private)
expect_parse_error :: proc(t: ^testing.T, expr: string, want: Error) {
	_, err := parse(expr)
	testing.expect_value(t, err, want)
}

@(private)
expect_matches :: proc(t: ^testing.T, expr: string, unix_sec: i64, want: bool) {
	s, err := parse(expr)
	testing.expect_value(t, err, Error.None)
	got := matches(s, unix_sec)
	if got != want {
		testing.expectf(t, false, "%q at %v: got %v, want %v", expr, unix_sec, got, want)
	}
}

@(test)
test_calendar_and_conversion :: proc(t: ^testing.T) {
	epoch := unix_to_utc(0)
	testing.expect_value(t, epoch.year, i32(1970))
	testing.expect_value(t, epoch.month, u8(1))
	testing.expect_value(t, epoch.day, u8(1))
	testing.expect_value(t, epoch.dow, u8(4))

	neg := unix_to_utc(-1)
	testing.expect_value(t, neg.year, i32(1969))
	testing.expect_value(t, neg.month, u8(12))
	testing.expect_value(t, neg.day, u8(31))
	testing.expect_value(t, neg.hour, u8(23))
	testing.expect_value(t, neg.minute, u8(59))
	testing.expect_value(t, neg.second, u8(59))

	leap := unix_to_utc(t_unix(2024, 2, 29, 12, 34, 56))
	testing.expect_value(t, leap.year, i32(2024))
	testing.expect_value(t, leap.month, u8(2))
	testing.expect_value(t, leap.day, u8(29))
	testing.expect_value(t, leap.hour, u8(12))
	testing.expect_value(t, leap.minute, u8(34))
	testing.expect_value(t, leap.second, u8(56))
	testing.expect_value(t, leap.dow, u8(4))
	testing.expect_value(t, utc_to_unix(leap), t_unix(2024, 2, 29, 12, 34, 56))

	testing.expect(t, is_leap_year(2024))
	testing.expect(t, is_leap_year(2000))
	testing.expect(t, is_leap_year(2028))
	testing.expect(t, !is_leap_year(2100))
	testing.expect(t, !is_leap_year(1900))
	testing.expect_value(t, days_in_month(2100, 2), u8(28))
	testing.expect_value(t, days_in_month(2000, 2), u8(29))
	testing.expect_value(t, days_in_month(2024, 4), u8(30))
	testing.expect_value(t, days_in_month(2024, 12), u8(31))

	before_mar := t_unix(2100, 2, 28, 23, 59, 59)
	after := unix_to_utc(before_mar + 1)
	testing.expect_value(t, after.month, u8(3))
	testing.expect_value(t, after.day, u8(1))
	testing.expect_value(t, after.year, i32(2100))

	for y := 1970; y <= 2050; y += 1 {
		j := t_unix(i32(y), 1, 1, 0, 0, 0)
		dt := unix_to_utc(j)
		testing.expect_value(t, dt.year, i32(y))
		testing.expect_value(t, dt.month, u8(1))
		testing.expect_value(t, dt.day, u8(1))
		testing.expect_value(t, utc_to_unix(dt), j)
	}
}

@(test)
test_parse_errors :: proc(t: ^testing.T) {
	expect_parse_error(t, "", .Empty)
	expect_parse_error(t, "   \t ", .Empty)
	expect_parse_error(t, "* * * *", .Invalid_Field_Count)
	expect_parse_error(t, "* * * * * *", .Invalid_Field_Count)
	expect_parse_error(t, "abc * * * *", .Invalid_Number)
	expect_parse_error(t, "1,,2 * * * *", .Invalid_Number)
	expect_parse_error(t, "1, * * * *", .Invalid_Number)
	expect_parse_error(t, "60 * * * *", .Out_Of_Range)
	expect_parse_error(t, "* 24 * * *", .Out_Of_Range)
	expect_parse_error(t, "* * 0 * *", .Out_Of_Range)
	expect_parse_error(t, "* * 32 * *", .Out_Of_Range)
	expect_parse_error(t, "* * * 0 *", .Out_Of_Range)
	expect_parse_error(t, "* * * 13 *", .Out_Of_Range)
	expect_parse_error(t, "* * * * 8", .Out_Of_Range)
	expect_parse_error(t, "5-1 * * * *", .Invalid_Range)
	expect_parse_error(t, "1-2-3 * * * *", .Invalid_Range)
	expect_parse_error(t, "*/0 * * * *", .Invalid_Step)
	expect_parse_error(t, "*/x * * * *", .Invalid_Step)
	expect_parse_error(t, "1-5/ * * * *", .Invalid_Step)
	expect_parse_error(t, "@nope", .Invalid_Macro)
	expect_parse_error(t, "@hourly extra", .Invalid_Macro)
	_, e1 := parse_with_seconds("* * * * *")
	testing.expect_value(t, e1, Error.Invalid_Field_Count)
	_, e2 := parse_with_seconds("* * * * * * *")
	testing.expect_value(t, e2, Error.Invalid_Field_Count)
	_, e3 := parse_with_seconds("60 * * * * *")
	testing.expect_value(t, e3, Error.Out_Of_Range)
}

@(test)
test_syntax_forms_and_names :: proc(t: ^testing.T) {
	base := t_unix(2024, 1, 1, 0, 0, 0)
	expect_matches(t, "* * * * *", base, true)
	expect_matches(t, " 0  0  *  *  * ", base, true)
	expect_matches(t, "*/15 * * * *", t_unix(2024, 1, 1, 0, 45, 0), true)
	expect_matches(t, "*/15 * * * *", t_unix(2024, 1, 1, 0, 44, 0), false)
	expect_matches(t, "10-50/10 * * * *", t_unix(2024, 1, 1, 0, 40, 0), true)
	expect_matches(t, "10-50/10 * * * *", t_unix(2024, 1, 1, 0, 45, 0), false)
	expect_matches(t, "5/20 * * * *", t_unix(2024, 1, 1, 0, 5, 0), true)
	expect_matches(t, "5/20 * * * *", t_unix(2024, 1, 1, 0, 25, 0), true)
	expect_matches(t, "5/20 * * * *", t_unix(2024, 1, 1, 0, 30, 0), false)
	expect_matches(t, "1-5 * * * *", t_unix(2024, 1, 1, 0, 3, 0), true)
	expect_matches(t, "1-5 * * * *", t_unix(2024, 1, 1, 0, 6, 0), false)
	expect_matches(t, "1,3,5 * * * *", t_unix(2024, 1, 1, 0, 3, 0), true)
	expect_matches(t, "1,3,5 * * * *", t_unix(2024, 1, 1, 0, 4, 0), false)
	expect_matches(t, "0 0 1 jan mon", t_unix(2024, 1, 1, 0, 0, 0), true)
	expect_matches(t, "0 0 1 JAN-MAR *", t_unix(2024, 2, 1, 0, 0, 0), true)
	expect_matches(t, "0 0 1 JAN-MAR *", t_unix(2024, 4, 1, 0, 0, 0), false)
	expect_matches(t, "0 0 * * sun", t_unix(2024, 1, 7, 0, 0, 0), true)
	expect_matches(t, "0 0 * * 7", t_unix(2024, 1, 7, 0, 0, 0), true)
	expect_matches(t, "0 0 * * 0", t_unix(2024, 1, 7, 0, 0, 0), true)
	expect_matches(t, "0 0 * * 7", t_unix(2024, 1, 8, 0, 0, 0), false)
	expect_matches(t, "0 0 * jan,jul *", t_unix(2024, 7, 15, 0, 0, 0), true)
	expect_matches(t, "0 0 * jan,jul *", t_unix(2024, 8, 15, 0, 0, 0), false)
	expect_matches(t, "0 0 * * sun-sat", t_unix(2024, 1, 6, 0, 0, 0), true)
	expect_matches(t, "0 0 * * 0,6", t_unix(2024, 1, 6, 0, 0, 0), true)
	expect_matches(t, "0 0 * * 0,6", t_unix(2024, 1, 8, 0, 0, 0), false)
}

@(test)
test_macros :: proc(t: ^testing.T) {
	cases := []struct {
		expr: string,
		ts:   i64,
	}{
		{"@yearly", t_unix(2024, 1, 1, 0, 0, 0)},
		{"@annually", t_unix(2024, 1, 1, 0, 0, 0)},
		{"@monthly", t_unix(2024, 1, 1, 0, 0, 0)},
		{"@weekly", t_unix(2024, 1, 7, 0, 0, 0)},
		{"@daily", t_unix(2024, 1, 7, 0, 0, 0)},
		{"@midnight", t_unix(2024, 1, 7, 0, 0, 0)},
		{"@hourly", t_unix(2024, 1, 7, 5, 0, 0)},
	}
	for c in cases {
		s, err := parse(c.expr)
		testing.expect_value(t, err, Error.None)
		testing.expect(t, matches(s, c.ts))
	}
	s, err := parse_with_seconds("@hourly")
	testing.expect_value(t, err, Error.None)
	testing.expect(t, matches(s, t_unix(2024, 1, 7, 5, 0, 0)))
	testing.expect(t, !matches(s, t_unix(2024, 1, 7, 5, 0, 1)))
}

@(test)
test_next_prev_basic_and_leap :: proc(t: ^testing.T) {
	s, err := parse("0 0 * * *")
	testing.expect_value(t, err, Error.None)
	base := t_unix(2024, 1, 1, 0, 0, 0)
	testing.expect(t, matches(s, base))
	nxt, ne := next_after(s, base)
	testing.expect_value(t, ne, Error.None)
	testing.expect_value(t, nxt, t_unix(2024, 1, 2, 0, 0, 0))
	prv, pe := prev_before(s, base)
	testing.expect_value(t, pe, Error.None)
	testing.expect_value(t, prv, t_unix(2023, 12, 31, 0, 0, 0))

	leap_s, le := parse("0 0 29 2 *")
	testing.expect_value(t, le, Error.None)
	from := t_unix(2024, 2, 29, 12, 0, 0)
	ln, lne := next_after(leap_s, from)
	testing.expect_value(t, lne, Error.None)
	testing.expect_value(t, ln, t_unix(2028, 2, 29, 0, 0, 0))
	lp, lpe := prev_before(leap_s, from)
	testing.expect_value(t, lpe, Error.None)
	testing.expect_value(t, lp, t_unix(2024, 2, 29, 0, 0, 0))

	// 2100 is not a leap year: 2096-02-29 -> 2104-02-29.
	y2096 := t_unix(2096, 3, 1, 0, 0, 0)
	n2104, e2104 := next_after(leap_s, y2096)
	testing.expect_value(t, e2104, Error.None)
	testing.expect_value(t, n2104, t_unix(2104, 2, 29, 0, 0, 0))
	p2096, pe2096 := prev_before(leap_s, n2104)
	testing.expect_value(t, pe2096, Error.None)
	testing.expect_value(t, p2096, t_unix(2096, 2, 29, 0, 0, 0))
	expect_matches(t, "0 0 29 2 *", t_unix(2000, 2, 29, 0, 0, 0), true)
	expect_matches(t, "0 0 29 2 *", t_unix(2100, 2, 28, 0, 0, 0), false)

	jan_s, _ := parse("30 14 * * *")
	t0 := t_unix(2024, 1, 1, 14, 30, 0)
	t1, _ := next_after(jan_s, t0)
	testing.expect_value(t, t1, t_unix(2024, 1, 2, 14, 30, 0))
	t_back, _ := prev_before(jan_s, t1)
	testing.expect_value(t, t_back, t0)
}

@(test)
test_impossible_and_zero_schedule :: proc(t: ^testing.T) {
	s, err := parse("0 0 31 2 *")
	testing.expect_value(t, err, Error.None)
	_, nerr := next_after(s, t_unix(2024, 1, 1, 0, 0, 0))
	testing.expect_value(t, nerr, Error.No_Match)
	_, perr := prev_before(s, t_unix(2024, 1, 1, 0, 0, 0))
	testing.expect_value(t, perr, Error.No_Match)

	s30, err30 := parse("0 0 30 2 *")
	testing.expect_value(t, err30, Error.None)
	_, n30 := next_after(s30, t_unix(2024, 1, 1, 0, 0, 0))
	testing.expect_value(t, n30, Error.No_Match)

	zero: Schedule
	testing.expect(t, !matches(zero, 0))
	_, zerr := next_after(zero, 0)
	testing.expect_value(t, zerr, Error.No_Match)
	_, zperr := prev_before(zero, 0)
	testing.expect_value(t, zperr, Error.No_Match)

	one: [1]i64
	oc, oerr := next_n(s, 0, one[:])
	testing.expect_value(t, oerr, Error.No_Match)
	testing.expect_value(t, oc, 0)
	zc, zerr2 := next_n(zero, 0, one[:])
	testing.expect_value(t, zerr2, Error.No_Match)
	testing.expect_value(t, zc, 0)
	nc, nerr3 := next_n(zero, 0, nil)
	testing.expect_value(t, nerr3, Error.None)
	testing.expect_value(t, nc, 0)
}

@(test)
test_vixie_dom_dow_semantics :: proc(t: ^testing.T) {
	// Both restricted: OR. Jan 1 2024 is Monday; Feb 1 is Thursday.
	monday := t_unix(2024, 1, 8, 0, 0, 0)
	first := t_unix(2024, 2, 1, 0, 0, 0)
	neither := t_unix(2024, 1, 2, 0, 0, 0)
	expect_matches(t, "0 0 1 * 1", monday, true)
	expect_matches(t, "0 0 1 * 1", first, true)
	expect_matches(t, "0 0 1 * 1", neither, false)
	// DOM star: only DOW restricts (AND).
	expect_matches(t, "0 0 * * 1", monday, true)
	expect_matches(t, "0 0 * * 1", first, false)
	// DOW star: only DOM restricts (AND).
	expect_matches(t, "0 0 1 * *", monday, false)
	expect_matches(t, "0 0 1 * *", first, true)

	s, _ := parse("0 0 1 * 1")
	from := t_unix(2024, 1, 2, 0, 0, 0)
	nxt, nerr := next_after(s, from)
	testing.expect_value(t, nerr, Error.None)
	testing.expect_value(t, nxt, monday)
}

@(test)
test_seconds_schedules :: proc(t: ^testing.T) {
	s, err := parse_with_seconds("30 15 10 5 6 *")
	testing.expect_value(t, err, Error.None)
	ts := t_unix(2024, 6, 5, 10, 15, 30)
	testing.expect(t, matches(s, ts))
	testing.expect(t, !matches(s, t_unix(2024, 6, 5, 10, 15, 0)))
	nxt, ne := next_after(s, ts - 1)
	testing.expect_value(t, ne, Error.None)
	testing.expect_value(t, nxt, ts)
	prv, pe := prev_before(s, ts + 1)
	testing.expect_value(t, pe, Error.None)
	testing.expect_value(t, prv, ts)

	every20, e2 := parse_with_seconds("*/20 * * * * *")
	testing.expect_value(t, e2, Error.None)
	n2, ne2 := next_after(every20, t_unix(2024, 1, 1, 12, 0, 0))
	testing.expect_value(t, ne2, Error.None)
	testing.expect_value(t, n2, t_unix(2024, 1, 1, 12, 0, 20))
	p2, pe2 := prev_before(every20, t_unix(2024, 1, 1, 12, 0, 0))
	testing.expect_value(t, pe2, Error.None)
	testing.expect_value(t, p2, t_unix(2024, 1, 1, 11, 59, 40))
	// 5-field schedules only match second 0.
	five, _ := parse("* * * * *")
	testing.expect(t, matches(five, t_unix(2024, 1, 1, 12, 0, 0)))
	testing.expect(t, !matches(five, t_unix(2024, 1, 1, 12, 0, 1)))
}

@(test)
test_next_n_and_symmetry :: proc(t: ^testing.T) {
	s, err := parse("15,45 9-17 * * MON-FRI")
	testing.expect_value(t, err, Error.None)
	start := t_unix(2024, 3, 4, 8, 0, 0)
	buf: [32]i64
	n, ne := next_n(s, start, buf[:])
	testing.expect_value(t, ne, Error.None)
	testing.expect_value(t, n, 32)
	for i in 0 ..< n {
		testing.expect(t, matches(s, buf[i]))
		if i > 0 {
			testing.expect(t, buf[i] > buf[i - 1])
			p, pe := prev_before(s, buf[i])
			testing.expect_value(t, pe, Error.None)
			testing.expect_value(t, p, buf[i - 1])
			r, re := next_after(s, buf[i - 1])
			testing.expect_value(t, re, Error.None)
			testing.expect_value(t, r, buf[i])
		}
	}
	p0, pe0 := prev_before(s, buf[0])
	testing.expect_value(t, pe0, Error.None)
	r0, re0 := next_after(s, p0)
	testing.expect_value(t, re0, Error.None)
	testing.expect_value(t, r0, buf[0])

	small: [4]i64
	cnt, se := next_n(s, start, small[:])
	testing.expect_value(t, se, Error.None)
	testing.expect_value(t, cnt, 4)
	testing.expect_value(t, small[0], buf[0])

	empty: [0]i64
	ec, ee := next_n(s, start, empty[:])
	testing.expect_value(t, ee, Error.None)
	testing.expect_value(t, ec, 0)
}

@(test)
test_zero_alloc :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	old := context.allocator
	context.allocator = mem.tracking_allocator(&track)

	s, err := parse("*/7 3-20/2 1,15 JAN-JUN MON-FRI")
	s6, err6 := parse_with_seconds("*/5 * * * * *")
	base := t_unix(2024, 1, 1, 0, 0, 0)
	_ = matches(s, base)
	n1, _ := next_after(s, base)
	p1, _ := prev_before(s, base)
	n2, _ := next_after(s6, base)
	p2, _ := prev_before(s6, base)
	buf: [8]i64
	cnt, _ := next_n(s, base, buf[:])
	dt := unix_to_utc(n1 + p1 + n2 + p2)
	u := utc_to_unix(dt)

	context.allocator = old
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, err6, Error.None)
	testing.expect_value(t, cnt, 8)
	testing.expect(t, u != 0)
	testing.expect_value(t, len(track.allocation_map), 0)
	testing.expect_value(t, len(track.bad_free_array), 0)
	testing.expect_value(t, track.total_allocation_count, i64(0))
}
