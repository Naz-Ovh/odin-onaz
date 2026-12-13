package http

import "core:strings"
import "core:testing"

@(test)
test_basic_auth_header_value :: proc(t: ^testing.T) {
	allocator := context.allocator
	value, err := basic_auth_header_value(Basic_Credentials{username = "user", password = "pass", set = true}, allocator)
	testing.expect(t, err == nil, "basic_auth_header_value failed")
	defer delete(value, allocator)
	testing.expect_value(t, value, "Basic dXNlcjpwYXNz")
	empty, err2 := basic_auth_header_value(Basic_Credentials{username = "user", set = true}, allocator)
	testing.expect(t, err2 == nil, "empty-password header failed")
	defer delete(empty, allocator)
	testing.expect_value(t, empty, "Basic dXNlcjo=")
}

@(test)
test_basic_credentials_from_url :: proc(t: ^testing.T) {
	allocator := context.allocator
	creds, err := basic_credentials_from_url("http://user:pass@127.0.0.1:8080/x", allocator)
	testing.expect(t, err == nil && creds.set, "userinfo not extracted")
	testing.expect_value(t, creds.username, "user")
	testing.expect_value(t, creds.password, "pass")
	free_basic_credentials(creds, allocator)
	encoded, err2 := basic_credentials_from_url("http://us%65r:p%40ss@example.com/", allocator)
	testing.expect(t, err2 == nil && encoded.set, "percent userinfo not extracted")
	testing.expect_value(t, encoded.username, "user")
	testing.expect_value(t, encoded.password, "p@ss")
	free_basic_credentials(encoded, allocator)
	none, err3 := basic_credentials_from_url("http://example.com/", allocator)
	testing.expect(t, err3 == nil && !none.set, "phantom credentials created")
}

@(test)
test_basic_auth_from_url_userinfo :: proc(t: ^testing.T) {
	allocator := context.allocator
	server, base_url, th := start_pool_server(t, []string{OK_RESPONSE}, 1, false)
	defer delete(base_url, allocator)
	parsed, perr := parse_url(base_url)
	testing.expect(t, perr == nil, "base url parse failed")
	url_b := strings.builder_make(allocator)
	strings.write_string(&url_b, "http://user:pass@")
	strings.write_string(&url_b, parsed.host_header)
	if parsed.explicit_port {
		strings.write_byte(&url_b, ':')
		write_u64_to_builder(&url_b, parsed.port)
	}
	strings.write_string(&url_b, "/a")
	url := strings.to_string(url_b)
	defer delete(url, allocator)
	resp, body, ferr := fetch_with_redirects(Request{method = .GET, url = url}, {}, allocator)
	testing.expect(t, ferr == nil, "fetch failed")
	testing.expect_value(t, string(body), "ok")
	free_response(resp, allocator)
	delete(body, allocator)
	captured := pool_captured(server, allocator)
	defer delete(captured, allocator)
	testing.expect(t, strings.contains(captured, "Authorization: Basic dXNlcjpwYXNz"), "userinfo auth not sent")
	testing.expect(t, !strings.contains(captured, "user:pass@"), "raw userinfo leaked into request")
	stop_pool_server(t, server, th)
}

@(test)
test_basic_auth_same_origin_redirect_keeps :: proc(t: ^testing.T) {
	allocator := context.allocator
	responses := []string{
		"HTTP/1.1 302 Found\r\nLocation: /final\r\nContent-Length: 0\r\n\r\n",
		OK_RESPONSE,
	}
	server, base_url, th := start_pool_server(t, responses, 2, false)
	defer delete(base_url, allocator)
	opts := Redirect_Options{basic_auth = Basic_Credentials{username = "user", password = "pass", set = true}}
	url := make_url(t, base_url, "/start")
	defer delete(url, allocator)
	resp, body, ferr := fetch_with_redirects(Request{method = .GET, url = url}, opts, allocator)
	testing.expect(t, ferr == nil, "fetch failed")
	free_response(resp, allocator)
	delete(body, allocator)
	captured := pool_captured(server, allocator)
	defer delete(captured, allocator)
	testing.expect_value(t, count_substring(captured, "Authorization: Basic dXNlcjpwYXNz"), 2)
	stop_pool_server(t, server, th)
}

@(test)
test_basic_auth_cross_origin_redirect_strips :: proc(t: ^testing.T) {
	allocator := context.allocator
	server_b, base_b, th_b := start_pool_server(t, []string{OK_RESPONSE}, 1, false)
	defer delete(base_b, allocator)
	location := make_url(t, base_b, "/final")
	defer delete(location, allocator)
	resp_bld := strings.builder_make(allocator)
	strings.write_string(&resp_bld, "HTTP/1.1 302 Found\r\nLocation: ")
	strings.write_string(&resp_bld, location)
	strings.write_string(&resp_bld, "\r\nContent-Length: 0\r\n\r\n")
	resp_a := strings.to_string(resp_bld)
	defer delete(resp_a, allocator)
	server_a, base_a, th_a := start_pool_server(t, []string{resp_a}, 1, false)
	defer delete(base_a, allocator)
	url := make_url(t, base_a, "/start")
	defer delete(url, allocator)
	opts := Redirect_Options{basic_auth = Basic_Credentials{username = "user", password = "pass", set = true}}
	resp, body, ferr := fetch_with_redirects(Request{method = .GET, url = url}, opts, allocator)
	testing.expect(t, ferr == nil, "fetch failed")
	testing.expect_value(t, string(body), "ok")
	free_response(resp, allocator)
	delete(body, allocator)
	captured_a := pool_captured(server_a, allocator)
	defer delete(captured_a, allocator)
	captured_b := pool_captured(server_b, allocator)
	defer delete(captured_b, allocator)
	testing.expect_value(t, count_substring(captured_a, "Authorization: Basic dXNlcjpwYXNz"), 1)
	testing.expect_value(t, count_substring(captured_b, "Authorization:"), 0)
	stop_pool_server(t, server_a, th_a)
	stop_pool_server(t, server_b, th_b)
}

@(test)
test_redirect_with_pool_and_cookies :: proc(t: ^testing.T) {
	allocator := context.allocator
	responses := []string{
		"HTTP/1.1 302 Found\r\nLocation: /final\r\nSet-Cookie: hop=1; Path=/\r\nContent-Length: 0\r\n\r\n",
		OK_RESPONSE,
	}
	server, base_url, th := start_pool_server(t, responses, 2, false)
	defer delete(base_url, allocator)
	pool: Pool
	init_pool(&pool, {}, allocator)
	defer pool_close(&pool)
	jar: Cookie_Jar
	init_cookie_jar(&jar, {}, allocator)
	defer free_cookie_jar(&jar)
	url := make_url(t, base_url, "/start")
	defer delete(url, allocator)
	opts := Redirect_Options{pool = &pool, cookies = &jar, now_unix = 1000}
	resp, body, ferr := fetch_with_redirects(Request{method = .GET, url = url}, opts, allocator)
	testing.expect(t, ferr == nil, "fetch failed")
	testing.expect_value(t, string(body), "ok")
	free_response(resp, allocator)
	delete(body, allocator)
	captured := pool_captured(server, allocator)
	defer delete(captured, allocator)
	testing.expect_value(t, count_substring(captured, "Cookie: hop=1"), 1)
	accepts, served := pool_server_counts(server)
	testing.expect_value(t, accepts, 1)
	testing.expect_value(t, served, 2)
	testing.expect_value(t, pool_idle_count(&pool), 1)
	pool_close(&pool)
	stop_pool_server(t, server, th)
}
