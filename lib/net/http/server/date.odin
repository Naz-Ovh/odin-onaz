package server

import "core:time"

// wall_now_seconds returns the current Unix second, with a portable fallback.
@(private)
wall_now_seconds :: proc "contextless" () -> i64 {
	sec := wall_unix_seconds()
	if sec < 0 {
		sec = time.time_to_unix(time.now())
	}
	return sec
}

// format_http_date returns the cached IMF-fixdate for srv, reformatting only
// when the wall-clock second changes. Callers use the view immediately. While
// srv.date_fresh is set (one receive batch), the cached string is returned
// without reading the clock; see date_refresh.
@(private)
format_http_date :: proc "contextless" (srv: ^Server) -> string {
	if srv.date_fresh && srv.date_len > 0 {
		return string(srv.date_buf[:srv.date_len])
	}
	sec := wall_now_seconds()
	if sec == srv.date_sec && srv.date_len > 0 {
		return string(srv.date_buf[:srv.date_len])
	}
	return format_http_date_at(srv, sec)
}

// date_refresh reads the wall clock once and marks the cached date fresh for
// the receive batch that follows, so pipelined answers share one clock read.
@(private)
date_refresh :: proc "contextless" (srv: ^Server) {
	if srv == nil {
		return
	}
	sec := wall_now_seconds()
	if sec != srv.date_sec || srv.date_len == 0 {
		_ = format_http_date_at(srv, sec)
	}
	srv.date_fresh = true
}

@(private)
format_http_date_at :: proc "contextless" (srv: ^Server, sec: i64) -> string {
	now := time.unix(sec, 0)
	year, month, day := time.date(now)
	hour, min, second := time.clock(now)
	wd := time.weekday(now)
	weekdays := [7]string{"Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"}
	months := [13]string{"", "Jan", "Feb", "Mar", "Apr", "May", "Jun",
		"Jul", "Aug", "Sep", "Oct", "Nov", "Dec"}
	out := srv.date_buf[:]
	pos := 0
	ok := put_bytes(out, &pos, weekdays[int(wd)]) &&
		put_bytes(out, &pos, ", ") &&
		put_two(out, &pos, day) &&
		put_bytes(out, &pos, " ") &&
		put_bytes(out, &pos, months[int(month)]) &&
		put_bytes(out, &pos, " ") &&
		put_uint(out, &pos, u64(max(year, 0)), 4) &&
		put_bytes(out, &pos, " ") &&
		put_two(out, &pos, hour) &&
		put_bytes(out, &pos, ":") &&
		put_two(out, &pos, min) &&
		put_bytes(out, &pos, ":") &&
		put_two(out, &pos, second) &&
		put_bytes(out, &pos, " GMT")
	if !ok {
		srv.date_len = 0
		return ""
	}
	srv.date_sec = sec
	srv.date_len = pos
	return string(out[:pos])
}
