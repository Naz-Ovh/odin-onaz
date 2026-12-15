package http

import "base:runtime"
import deflate "core:compress/deflate"
import "core:mem"
import "core:strings"
import "core:testing"

TEMP_OK_RESPONSE :: "HTTP/1.1 200 OK\r\nContent-Length: 2\r\n\r\nok"

Temp_Track :: struct {
	old:    runtime.Allocator,
	track:  mem.Tracking_Allocator,
	active: bool,
}

temp_track_begin :: proc(tt: ^Temp_Track) {
	tt.old = context.temp_allocator
	mem.tracking_allocator_init(&tt.track, context.allocator)
	context.temp_allocator = mem.tracking_allocator(&tt.track)
	tt.active = true
}

temp_track_end :: proc(t: ^testing.T, tt: ^Temp_Track) {
	if !tt.active {
		return
	}
	context.temp_allocator = tt.old
	testing.expect_value(t, tt.track.total_allocation_count, i64(0))
	testing.expect_value(t, tt.track.total_memory_allocated, i64(0))
	mem.tracking_allocator_destroy(&tt.track)
	tt.active = false
}

temp_read_body_equals :: proc(conn: ^Conn, allocator: runtime.Allocator, expected: string) -> bool {
	resp, rerr := read_head(conn, allocator)
	if rerr != nil {
		return false
	}
	status_ok := resp.status == 200
	free_response(resp, allocator)
	if !status_ok {
		return false
	}
	buf, aerr := make([]u8, 256, allocator)
	if aerr != nil {
		return false
	}
	defer runtime.delete(buf, allocator)
	total := 0
	for {
		n, done, berr := read_body(conn, buf[total:])
		if berr != nil {
			return false
		}
		total += n
		if done {
			break
		}
		if total >= len(buf) {
			return false
		}
	}
	return total == len(expected) && string(buf[:total]) == expected
}

@(test)
test_temp_allocator_zero_hot_paths :: proc(t: ^testing.T) {
	allocator := context.allocator
	server, base_url, th := start_pool_server(t, []string{TEMP_OK_RESPONSE}, 0, false)
	defer stop_pool_server(t, server, th)
	defer runtime.delete(base_url, allocator)
	url := make_url(t, base_url, "/hot")
	defer runtime.delete(url, allocator)

	pool: Pool
	init_pool(&pool, {}, allocator)
	defer pool_close(&pool)

	tt: Temp_Track
	temp_track_begin(&tt)
	defer temp_track_end(t, &tt)

	high_ok := true
	for _ in 0 ..< 1000 {
		body, gerr := get(url, Options{pool = &pool}, allocator)
		if gerr != nil {
			high_ok = false
			break
		}
		if len(body) != 2 || string(body) != "ok" {
			high_ok = false
			runtime.delete(body, allocator)
			break
		}
		runtime.delete(body, allocator)
	}

	low_ok := true
	conn: Conn
	if derr := dial(&conn, base_url, allocator); derr != nil {
		low_ok = false
	} else {
		for _ in 0 ..< 1000 {
			if serr := send(&conn, Request{method = .GET, url = url}); serr != nil {
				low_ok = false
				break
			}
			if !temp_read_body_equals(&conn, allocator, "ok") {
				low_ok = false
				break
			}
		}
		close(&conn)
	}
	temp_track_end(t, &tt)
	testing.expect(t, high_ok, "pooled get hot loop failed")
	testing.expect(t, low_ok, "low-level conn hot loop failed")
}

@(test)
test_temp_allocator_zero_redirect :: proc(t: ^testing.T) {
	allocator := context.allocator
	responses := []string{
		"HTTP/1.1 302 Found\r\nLocation: /final\r\nContent-Length: 5\r\n\r\nhello",
		TEMP_OK_RESPONSE,
	}
	server, base_url, th := start_pool_server(t, responses, 2, false)
	defer stop_pool_server(t, server, th)
	defer runtime.delete(base_url, allocator)
	url := make_url(t, base_url, "/start")
	defer runtime.delete(url, allocator)

	tt: Temp_Track
	temp_track_begin(&tt)
	defer temp_track_end(t, &tt)
	body, gerr := get(url, {}, allocator)
	ok := gerr == nil && len(body) == 2 && string(body) == "ok"
	if gerr == nil {
		runtime.delete(body, allocator)
	}
	temp_track_end(t, &tt)
	testing.expect(t, ok, "redirect fetch failed")
}

@(test)
test_temp_allocator_zero_cookie_jar :: proc(t: ^testing.T) {
	allocator := context.allocator
	jar: Cookie_Jar
	init_cookie_jar(&jar, {}, allocator)
	defer free_cookie_jar(&jar)
	response := "HTTP/1.1 200 OK\r\nSet-Cookie: sid=2; Path=/\r\nContent-Length: 2\r\n\r\nok"
	server, base_url, th := start_pool_server(t, []string{response}, 1, false)
	defer stop_pool_server(t, server, th)
	defer runtime.delete(base_url, allocator)
	accepted, serr := cookie_jar_store(&jar, "sid=1; Path=/", base_url, 1000)
	testing.expect(t, serr == nil && accepted, "cookie seed failed")
	url := make_url(t, base_url, "/cookie")
	defer runtime.delete(url, allocator)

	tt: Temp_Track
	temp_track_begin(&tt)
	defer temp_track_end(t, &tt)
	body, gerr := get(url, Options{cookies = &jar, now_unix = 1000}, allocator)
	ok := gerr == nil && len(body) == 2 && string(body) == "ok"
	if gerr == nil {
		runtime.delete(body, allocator)
	}
	temp_track_end(t, &tt)
	testing.expect(t, ok, "cookie jar fetch failed")
}

@(test)
test_temp_allocator_zero_proxy_connect :: proc(t: ^testing.T) {
	allocator := context.allocator
	server, port, th := start_proxy_server(t, .Connect_Ok)
	defer stop_proxy_server(t, server, th)
	server.expected_auth = "Proxy-Authorization: Basic dTpw"
	target := "http://example.test:8080/hello"

	tt: Temp_Track
	temp_track_begin(&tt)
	defer temp_track_end(t, &tt)
	ok := false
	conn: Conn
	if derr := dial_with_options(&conn, target, proxy_test_options(port, .Http, "u", "p"), allocator); derr == nil {
		if serr := send(&conn, Request{method = .GET, url = target}); serr == nil {
			ok = temp_read_body_equals(&conn, allocator, "hello")
		}
		close(&conn)
	}
	temp_track_end(t, &tt)
	testing.expect(t, ok, "proxy CONNECT path failed")
	testing.expect(t, server.auth_ok, "proxy auth header missing")
}

@(test)
test_temp_allocator_zero_proxy_connect_long_head :: proc(t: ^testing.T) {
	allocator := context.allocator
	server, port, th := start_proxy_server(t, .Connect_Ok)
	defer stop_proxy_server(t, server, th)

	long_host: [1200]u8
	for i in 0 ..< len(long_host) {
		long_host[i] = 'a'
	}
	url_b := strings.builder_make(allocator)
	strings.write_string(&url_b, "http://")
	strings.write_string(&url_b, string(long_host[:]))
	strings.write_string(&url_b, ":8080/hello")
	target := strings.to_string(url_b)
	defer runtime.delete(target, allocator)

	username: [600]u8
	password: [600]u8
	for i in 0 ..< len(username) {
		username[i] = 'u'
		password[i] = 'p'
	}
	options := proxy_test_options(port, .Http, string(username[:]), string(password[:]))

	tt: Temp_Track
	temp_track_begin(&tt)
	defer temp_track_end(t, &tt)
	ok := false
	conn: Conn
	if derr := dial_with_options(&conn, target, options, allocator); derr == nil {
		if serr := send(&conn, Request{method = .GET, url = target}); serr == nil {
			ok = temp_read_body_equals(&conn, allocator, "hello")
		}
		close(&conn)
	}
	temp_track_end(t, &tt)
	testing.expect(t, ok, "long proxy CONNECT path failed")
}

@(test)
test_temp_allocator_zero_gzip :: proc(t: ^testing.T) {
	allocator := context.allocator
	plain := plain_fixture(5000, allocator)
	defer runtime.delete(plain, allocator)
	compressed := make([dynamic]u8, 0, allocator)
	defer runtime.delete(compressed)
	testing.expect(t, deflate.compress_gzip(&compressed, plain) == nil, "gzip fixture compress failed")
	response := encoded_response(t, "gzip", compressed[:], allocator)
	defer runtime.delete(response, allocator)
	server, base_url, th := start_test_server(t, []string{response})
	defer stop_test_server(t, server, th)
	defer runtime.delete(base_url, allocator)
	url := make_url(t, base_url, "/data")
	defer runtime.delete(url, allocator)
	out := make([]u8, 8192, allocator)
	defer runtime.delete(out, allocator)

	tt: Temp_Track
	temp_track_begin(&tt)
	defer temp_track_end(t, &tt)
	ok := true
	conn: Conn
	if derr := dial(&conn, base_url, allocator); derr != nil {
		ok = false
	} else {
		if serr := send(&conn, Request{method = .GET, url = url, decode_content_encoding = true}); serr != nil {
			ok = false
		} else {
			resp, rerr := read_head(&conn, allocator)
			if rerr != nil {
				ok = false
			} else {
				status_ok := resp.status == 200
				free_response(resp, allocator)
				if !status_ok {
					ok = false
				} else {
					total := 0
					for {
						n, done, berr := read_body(&conn, out[total:])
						if berr != nil {
							ok = false
							break
						}
						total += n
						if done {
							break
						}
						if total >= len(out) {
							ok = false
							break
						}
					}
					if total != len(plain) || string(out[:total]) != string(plain) {
						ok = false
					}
				}
			}
		}
		close(&conn)
	}
	temp_track_end(t, &tt)
	testing.expect(t, ok, "gzip path failed")
}

@(test)
test_temp_allocator_zero_long_request_head :: proc(t: ^testing.T) {
	allocator := context.allocator
	server, base_url, th := start_test_server(t, []string{TEMP_OK_RESPONSE})
	defer stop_test_server(t, server, th)
	defer runtime.delete(base_url, allocator)
	url := make_url(t, base_url, "/long")
	defer runtime.delete(url, allocator)

	long_value: [4096]u8
	for i in 0 ..< len(long_value) {
		long_value[i] = 'a'
	}
	headers := []Header{
		{name = "X-Long", value = string(long_value[:])},
	}

	tt: Temp_Track
	temp_track_begin(&tt)
	defer temp_track_end(t, &tt)
	ok := true
	conn: Conn
	if derr := dial(&conn, base_url, allocator); derr != nil {
		ok = false
	} else {
		if serr := send(&conn, Request{method = .GET, url = url, headers = headers}); serr != nil {
			ok = false
		} else if !temp_read_body_equals(&conn, allocator, "ok") {
			ok = false
		}
		close(&conn)
	}
	temp_track_end(t, &tt)
	testing.expect(t, ok, "long request head failed")
}
