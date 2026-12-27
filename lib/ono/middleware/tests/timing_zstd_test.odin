package ono_middleware_tests

import "onaz:ono"
import "onaz:ono/middleware"
import "core:strconv"
import "core:strings"
import "core:testing"
import zstdpkg "onaz:compress/zstd"

// Tests of the timing and zstd middleware with their configs.

@(private)
tz_big :: proc(c: ^ono.Ctx(Test_State)) -> ono.Res {
	data := make([]u8, 600, c.arena)
	for i in 0 ..< len(data) {
		data[i] = 'a'
	}
	return ono.bytes(200, "text/plain", data)
}

@(private)
tz_fail :: proc(c: ^ono.Ctx(Test_State)) -> ono.Res {
	return ono.Http_Error{status = 500, message = "x"}
}

@(private)
tz_error_handler :: proc(c: ^ono.Ctx(Test_State), e: ono.Http_Error) -> ono.Res {
	data := make([]u8, 600, c.arena)
	for i in 0 ..< len(data) {
		data[i] = 'e'
	}
	return ono.bytes(e.status, "text/plain", data)
}

@(private)
tz_skip_plain :: proc(r: ^ono.Request) -> bool {
	return strings.has_suffix(r.path, "/plain")
}

// tz_dur_ok tells if a Server-Timing value looks like `<name>;dur=<digits>.<3 digits>`.
@(private)
tz_dur_ok :: proc(value, name: string) -> bool {
	head := len(name) + len(";dur=")
	if len(value) < head + 5 || value[:len(name)] != name || value[len(name):head] != ";dur=" {
		return false
	}
	number := value[head:]
	dot := len(number) - 4
	if number[dot] != '.' {
		return false
	}
	_, whole_ok := strconv.parse_int(number[:dot], 10)
	_, frac_ok := strconv.parse_int(number[dot + 1:], 10)
	return whole_ok && frac_ok
}

@(test)
test_timing_sends_both_headers :: proc(t: ^testing.T) {
	app := ono.app_init(Test_State, Test_State{})
	defer ono.app_destroy(&app)
	ono.use(&app, middleware.Timing{})
	ono.get(&app, "/x", core_ok)
	rs, ok := core_start(t, &app)
	if !ok {
		return
	}
	defer ono.stop(&rs)
	for path in ([?]string{"/x", "/missing"}) {
		res := core_get(rs.port, path)
		us, has_us := resp_header(&res, "X-Response-Time-Us")
		value, has_server := resp_header(&res, "Server-Timing")
		micros, pok := strconv.parse_i64_of_base(us, 10)
		testing.expectf(t, has_us && pok && micros >= 0, "%s: X-Response-Time-Us %q", path, us)
		testing.expectf(t, has_server && tz_dur_ok(value, "total"), "%s: Server-Timing %q", path, value)
	}
}

@(test)
test_timing_options :: proc(t: ^testing.T) {
	app := ono.app_init(Test_State, Test_State{})
	defer ono.app_destroy(&app)
	a := ono.group(&app, "/a", middleware.Timing{no_response_time = true})
	b := ono.group(&app, "/b", middleware.Timing{no_server_timing = true})
	c := ono.group(&app, "/c", middleware.Timing{metric = "app"})
	d := ono.group(&app, "/d", middleware.Timing{no_response_time = true, no_server_timing = true})
	e := ono.group(&app, "/e", middleware.Timing{skip = tz_skip_plain})
	for g in ([?]^ono.App(Test_State){&a, &b, &c, &d, &e}) {
		ono.get(g, "/x", core_ok)
	}
	ono.get(&e, "/plain", core_ok)
	rs, ok := core_start(t, &app)
	if !ok {
		return
	}
	defer ono.stop(&rs)
	res := core_get(rs.port, "/a/x")
	_, has_us := resp_header(&res, "X-Response-Time-Us")
	value, has_server := resp_header(&res, "Server-Timing")
	testing.expect(t, !has_us && has_server && tz_dur_ok(value, "total"), "response time off")
	res = core_get(rs.port, "/b/x")
	_, has_us = resp_header(&res, "X-Response-Time-Us")
	_, has_server = resp_header(&res, "Server-Timing")
	testing.expect(t, has_us && !has_server, "server timing off")
	res = core_get(rs.port, "/c/x")
	value, _ = resp_header(&res, "Server-Timing")
	testing.expectf(t, tz_dur_ok(value, "app"), "metric name: %q", value)
	res = core_get(rs.port, "/d/x")
	expect_ok(t, &res, 200, "ok")
	_, has_us = resp_header(&res, "X-Response-Time-Us")
	_, has_server = resp_header(&res, "Server-Timing")
	testing.expect(t, !has_us && !has_server, "both off")
	res = core_get(rs.port, "/e/plain")
	_, has_us = resp_header(&res, "X-Response-Time-Us")
	testing.expect(t, !has_us, "skip")
}

@(private)
tz_decompressed :: proc(t: ^testing.T, res: ^Test_Response, length: int, letter: u8) {
	plain, zerr := zstdpkg.decompress(res.body[:res.body_len], context.allocator)
	testing.expect_value(t, zerr, zstdpkg.Error.None)
	if zerr != .None {
		return
	}
	defer delete(plain)
	testing.expect_value(t, len(plain), length)
	same := true
	for b in plain {
		same = same && b == letter
	}
	testing.expect(t, same, "the unpacked body must match")
}

@(test)
test_zstd_config_and_accept_encoding :: proc(t: ^testing.T) {
	app := ono.app_init(Test_State, Test_State{})
	defer ono.app_destroy(&app)
	ono.use(&app, middleware.Zstd{min_bytes = 100, level = 1})
	ono.get(&app, "/big", tz_big)
	ono.get(&app, "/small", core_ok)
	rs, ok := core_start(t, &app)
	if !ok {
		return
	}
	defer ono.stop(&rs)
	res := core_get(rs.port, "/big", "Accept-Encoding: gzip, zstd\r\n")
	encoding, _ := resp_header(&res, "Content-Encoding")
	vary, _ := resp_header(&res, "Vary")
	testing.expect_value(t, encoding, "zstd")
	testing.expect_value(t, vary, "Accept-Encoding")
	tz_decompressed(t, &res, 600, 'a')
	for accept in ([?]string{"", "Accept-Encoding: gzip\r\n", "Accept-Encoding: zstd;q=0\r\n", "Accept-Encoding: zstdx\r\n"}) {
		res = core_get(rs.port, "/big", accept)
		_, has_encoding := resp_header(&res, "Content-Encoding")
		testing.expectf(t, !has_encoding && res.body_len == 600, "accept %q must not compress", accept)
	}
	res = core_get(rs.port, "/big", "Accept-Encoding: zstd;q=0.5\r\n")
	encoding, _ = resp_header(&res, "Content-Encoding")
	testing.expect_value(t, encoding, "zstd")
	res = core_get(rs.port, "/small", "Accept-Encoding: zstd\r\n")
	_, has_encoding := resp_header(&res, "Content-Encoding")
	testing.expect(t, !has_encoding, "a small body stays as it is")
}

@(test)
test_zstd_compresses_the_answer_of_the_error_handler :: proc(t: ^testing.T) {
	app := ono.app_init(Test_State, Test_State{})
	defer ono.app_destroy(&app)
	ono.use(&app, middleware.Zstd{}, middleware.Cors{allow_origins = []string{"https://a.example"}})
	ono.on_error(&app, tz_error_handler)
	ono.get(&app, "/fail", tz_fail)
	rs, ok := core_start(t, &app)
	if !ok {
		return
	}
	defer ono.stop(&rs)
	res := core_get(rs.port, "/fail", "Accept-Encoding: zstd\r\nOrigin: https://a.example\r\n")
	testing.expect_value(t, res.status, 500)
	encoding, _ := resp_header(&res, "Content-Encoding")
	testing.expect_value(t, encoding, "zstd")
	tz_decompressed(t, &res, 600, 'e')
	vary, _ := resp_header(&res, "Vary")
	testing.expect(t, contains_sub(vary, "Origin") && contains_sub(vary, "Accept-Encoding"), "Vary keeps both")
	testing.expect_value(t, cors_allow_of(&res), "https://a.example")
}

@(test)
test_zstd_skip_and_app_options :: proc(t: ^testing.T) {
	app := ono.app_init(Test_State, Test_State{}, ono.App_Options{zstd = middleware.Zstd{min_bytes = 50}})
	defer ono.app_destroy(&app)
	ono.use(&app, middleware.zstd)
	skipping := ono.group(&app, "/s", middleware.Zstd{skip = tz_skip_plain})
	ono.get(&skipping, "/plain", tz_big)
	ono.get(&app, "/big", tz_big)
	rs, ok := core_start(t, &app)
	if !ok {
		return
	}
	defer ono.stop(&rs)
	res := core_get(rs.port, "/big", "Accept-Encoding: zstd\r\n")
	encoding, _ := resp_header(&res, "Content-Encoding")
	testing.expect_value(t, encoding, "zstd")
	// The group has its own zstd that skips: the global one (from App_Options) still compresses.
	res = core_get(rs.port, "/s/plain", "Accept-Encoding: zstd\r\n")
	encoding, _ = resp_header(&res, "Content-Encoding")
	testing.expect_value(t, encoding, "zstd")
}
