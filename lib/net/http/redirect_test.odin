package http

import "base:runtime"
import "core:strings"
import "core:testing"

captured_requests :: proc(t: ^testing.T, server: ^Test_Server, allocator: runtime.Allocator) -> string {
	captured, cap_err := strings.clone(string(server.requests[:]), allocator)
	testing.expect(t, cap_err == nil, "capture clone failed")
	return captured
}

@(test)
test_redirect_method_body_rules :: proc(t: ^testing.T) {
	next, drop := redirect_method_body(301, .POST)
	testing.expect_value(t, next, Method.GET)
	testing.expect(t, drop, "301 POST must drop body")
	next, drop = redirect_method_body(302, .PUT)
	testing.expect_value(t, next, Method.GET)
	testing.expect(t, drop, "302 PUT must drop body")
	next, drop = redirect_method_body(303, .POST)
	testing.expect_value(t, next, Method.GET)
	testing.expect(t, drop, "303 POST must drop body")
	next, drop = redirect_method_body(303, .HEAD)
	testing.expect_value(t, next, Method.HEAD)
	testing.expect(t, drop, "303 HEAD must drop body")
	next, drop = redirect_method_body(307, .POST)
	testing.expect_value(t, next, Method.POST)
	testing.expect(t, !drop, "307 must keep body")
	next, drop = redirect_method_body(308, .DELETE)
	testing.expect_value(t, next, Method.DELETE)
	testing.expect(t, !drop, "308 must keep body")
	next, drop = redirect_method_body(301, .QUERY)
	testing.expect_value(t, next, Method.QUERY)
	testing.expect(t, !drop, "301 QUERY must keep body")
	next, drop = redirect_method_body(302, .QUERY)
	testing.expect_value(t, next, Method.QUERY)
	testing.expect(t, !drop, "302 QUERY must keep body")
	next, drop = redirect_method_body(303, .QUERY)
	testing.expect_value(t, next, Method.GET)
	testing.expect(t, drop, "303 QUERY must drop body")
	next, drop = redirect_method_body(307, .QUERY)
	testing.expect_value(t, next, Method.QUERY)
	testing.expect(t, !drop, "307 QUERY must keep body")
	next, drop = redirect_method_body(308, .QUERY)
	testing.expect_value(t, next, Method.QUERY)
	testing.expect(t, !drop, "308 QUERY must keep body")
}

@(test)
test_redirect_downgrade_rules :: proc(t: ^testing.T) {
	testing.expect(t, redirect_downgrade_refused("https://a.example/x", "http://a.example/y", false), "https to http must be refused")
	testing.expect(t, !redirect_downgrade_refused("https://a.example/x", "http://a.example/y", true), "allowed downgrade must pass")
	testing.expect(t, !redirect_downgrade_refused("http://a.example/x", "https://a.example/y", false), "upgrade must pass")
	testing.expect(t, !redirect_downgrade_refused("https://a.example/x", "https://b.example/y", false), "https to https must pass")
}

@(test)
test_redirect_headers_filtering :: proc(t: ^testing.T) {
	allocator := context.allocator
	headers := []Header{
		{name = "Authorization", value = "Bearer x"},
		{name = "Content-Type", value = "text/plain"},
		{name = "Content-Length", value = "7"},
		{name = "X-Keep", value = "yes"},
	}
	out, err := redirect_headers(headers, true, true, allocator)
	testing.expect(t, err == nil, "redirect_headers failed")
	defer runtime.delete(out, allocator)
	testing.expect_value(t, len(out), 1)
	if len(out) == 1 {
		testing.expect_value(t, out[0].name, "X-Keep")
	}
	kept, kerr := redirect_headers(headers, false, false, allocator)
	testing.expect(t, kerr == nil, "redirect_headers keep failed")
	defer runtime.delete(kept, allocator)
	testing.expect_value(t, len(kept), 4)
}

@(test)
test_redirect_301_post_becomes_get :: proc(t: ^testing.T) {
	allocator := context.allocator
	responses := []string{
		"HTTP/1.1 301 Moved\r\nLocation: /final\r\nContent-Length: 4\r\n\r\ngone",
		"HTTP/1.1 200 OK\r\nContent-Length: 4\r\n\r\ndone",
	}
	server, base_url, th := start_test_server(t, responses)
	defer runtime.delete(base_url, allocator)
	url_start := make_url(t, base_url, "/start")
	defer runtime.delete(url_start, allocator)
	headers := []Header{{name = "Content-Type", value = "text/plain"}}
	res, ferr := request(.POST, url_start, transmute([]u8)string("payload"), Options{headers = headers}, allocator)
	testing.expect(t, ferr == nil, "request failed")
	defer result_destroy(&res)
	testing.expect_value(t, int(res.status), 200)
	expect_result_text(t, &res, "done", allocator)
	captured := captured_requests(t, server, allocator)
	defer runtime.delete(captured, allocator)
	stop_test_server(t, server, th)
	testing.expect(t, strings.contains(captured, "POST /start HTTP/1.1\r\n"), "first request not captured")
	testing.expect(t, strings.contains(captured, "GET /final HTTP/1.1\r\n"), "301 did not become GET")
	testing.expect_value(t, count_substring(captured, "payload"), 1)
	testing.expect_value(t, count_substring(captured, "Content-Type:"), 1)
}

@(test)
test_redirect_303_relative_location :: proc(t: ^testing.T) {
	allocator := context.allocator
	responses := []string{
		"HTTP/1.1 303 See Other\r\nLocation: next?x=1\r\nContent-Length: 0\r\n\r\n",
		"HTTP/1.1 200 OK\r\nContent-Length: 2\r\n\r\nok",
	}
	server, base_url, th := start_test_server(t, responses)
	defer runtime.delete(base_url, allocator)
	url_a := make_url(t, base_url, "/a/start")
	defer runtime.delete(url_a, allocator)
	res, ferr := request(.GET, url_a, nil, {}, allocator)
	testing.expect(t, ferr == nil, "request failed")
	defer result_destroy(&res)
	expect_result_text(t, &res, "ok", allocator)
	captured := captured_requests(t, server, allocator)
	defer runtime.delete(captured, allocator)
	stop_test_server(t, server, th)
	testing.expect(t, strings.contains(captured, "GET /a/next?x=1 HTTP/1.1\r\n"), "relative location not resolved")
}

@(test)
test_redirect_307_keeps_post_body :: proc(t: ^testing.T) {
	allocator := context.allocator
	responses := []string{
		"HTTP/1.1 307 Temporary Redirect\r\nLocation: /final\r\nContent-Length: 0\r\n\r\n",
		"HTTP/1.1 200 OK\r\nContent-Length: 4\r\n\r\ndone",
	}
	server, base_url, th := start_test_server(t, responses)
	defer runtime.delete(base_url, allocator)
	url_start := make_url(t, base_url, "/start")
	defer runtime.delete(url_start, allocator)
	res, ferr := request(.POST, url_start, transmute([]u8)string("payload"), {}, allocator)
	testing.expect(t, ferr == nil, "request failed")
	defer result_destroy(&res)
	expect_result_text(t, &res, "done", allocator)
	captured := captured_requests(t, server, allocator)
	defer runtime.delete(captured, allocator)
	stop_test_server(t, server, th)
	testing.expect(t, strings.contains(captured, "POST /final HTTP/1.1\r\n"), "307 did not keep POST")
	testing.expect_value(t, count_substring(captured, "payload"), 2)
}

@(test)
test_redirect_308_keeps_put_body :: proc(t: ^testing.T) {
	allocator := context.allocator
	responses := []string{
		"HTTP/1.1 308 Permanent Redirect\r\nLocation: /final\r\nContent-Length: 0\r\n\r\n",
		"HTTP/1.1 200 OK\r\nContent-Length: 2\r\n\r\nok",
	}
	server, base_url, th := start_test_server(t, responses)
	defer runtime.delete(base_url, allocator)
	url_start := make_url(t, base_url, "/start")
	defer runtime.delete(url_start, allocator)
	res, ferr := request(.PUT, url_start, transmute([]u8)string("data!"), {}, allocator)
	testing.expect(t, ferr == nil, "request failed")
	defer result_destroy(&res)
	expect_result_text(t, &res, "ok", allocator)
	captured := captured_requests(t, server, allocator)
	defer runtime.delete(captured, allocator)
	stop_test_server(t, server, th)
	testing.expect(t, strings.contains(captured, "PUT /final HTTP/1.1\r\n"), "308 did not keep PUT")
	testing.expect_value(t, count_substring(captured, "data!"), 2)
}

@(test)
test_redirect_hop_limit_errors :: proc(t: ^testing.T) {
	allocator := context.allocator
	responses := []string{
		"HTTP/1.1 302 Found\r\nLocation: /b\r\nContent-Length: 0\r\n\r\n",
		"HTTP/1.1 302 Found\r\nLocation: /c\r\nContent-Length: 0\r\n\r\n",
		"HTTP/1.1 200 OK\r\nContent-Length: 2\r\n\r\nok",
	}
	server, base_url, th := start_test_server(t, responses)
	defer runtime.delete(base_url, allocator)
	url_a := make_url(t, base_url, "/a")
	defer runtime.delete(url_a, allocator)
	res, ferr := request(.GET, url_a, nil, Options{max_redirects = 1}, allocator)
	testing.expect_value(t, ferr, Error(Http_Error.Too_Many_Redirects))
	testing.expect_value(t, int(res.status), 0)
	testing.expect(t, res.body.conn == nil && res.body.err == nil, "error must not return a body")
	stop_test_server(t, server, th, true)
}

@(test)
test_redirect_without_location_is_final :: proc(t: ^testing.T) {
	allocator := context.allocator
	responses := []string{
		"HTTP/1.1 302 Found\r\nContent-Length: 4\r\n\r\nstay",
	}
	server, base_url, th := start_test_server(t, responses)
	defer runtime.delete(base_url, allocator)
	url_a := make_url(t, base_url, "/a")
	defer runtime.delete(url_a, allocator)
	res, ferr := request(.GET, url_a, nil, {}, allocator)
	testing.expect(t, ferr == nil, "request failed")
	defer result_destroy(&res)
	testing.expect_value(t, int(res.status), 302)
	expect_result_text(t, &res, "stay", allocator)
	stop_test_server(t, server, th)
}

@(test)
test_redirect_follow_none_returns_redirect :: proc(t: ^testing.T) {
	allocator := context.allocator
	responses := []string{
		"HTTP/1.1 301 Moved\r\nLocation: /elsewhere\r\nContent-Length: 4\r\n\r\nstay",
	}
	server, base_url, th := start_test_server(t, responses)
	defer runtime.delete(base_url, allocator)
	url_a := make_url(t, base_url, "/a")
	defer runtime.delete(url_a, allocator)
	res, ferr := request(.GET, url_a, nil, Options{max_redirects = -1}, allocator)
	testing.expect(t, ferr == nil, "request failed")
	defer result_destroy(&res)
	testing.expect_value(t, int(res.status), 301)
	expect_result_text(t, &res, "stay", allocator)
	stop_test_server(t, server, th)
}

@(test)
test_redirect_body_cap_errors :: proc(t: ^testing.T) {
	allocator := context.allocator
	responses := []string{
		"HTTP/1.1 200 OK\r\nContent-Length: 10\r\n\r\n0123456789",
	}
	server, base_url, th := start_test_server(t, responses)
	defer runtime.delete(base_url, allocator)
	url_a := make_url(t, base_url, "/a")
	defer runtime.delete(url_a, allocator)
	res, ferr := request(.GET, url_a, nil, Options{max_body_bytes = 4}, allocator)
	testing.expect(t, ferr == nil, "streaming request ignores max_body_bytes")
	testing.expect_value(t, int(res.status), 200)
	body, berr := body_read_all(&res, allocator)
	testing.expect_value(t, berr, Error(Http_Error.Body_Too_Large))
	testing.expect(t, body == nil, "oversized body must not be returned")
	testing.expect_value(t, res.body.err, Error(Http_Error.Body_Too_Large))
	result_destroy(&res)
	// The client abandons the body at the cap, so the server's
	// remaining writes can fail with a closed socket.
	stop_test_server(t, server, th, true)
}

@(test)
test_redirect_cross_origin_strips_authorization :: proc(t: ^testing.T) {
	allocator := context.allocator
	server2, base2, th2 := start_test_server(t, []string{"HTTP/1.1 200 OK\r\nContent-Length: 4\r\n\r\ndone"})
	defer runtime.delete(base2, allocator)
	location, lerr := strings.concatenate([]string{base2, "/final"}, allocator)
	testing.expect(t, lerr == nil, "location concat failed")
	defer runtime.delete(location, allocator)
	first, ferr2 := strings.concatenate([]string{"HTTP/1.1 302 Found\r\nLocation: ", location, "\r\nContent-Length: 0\r\n\r\n"}, allocator)
	testing.expect(t, ferr2 == nil, "redirect head concat failed")
	defer runtime.delete(first, allocator)
	server1, base1, th1 := start_test_server(t, []string{first})
	defer runtime.delete(base1, allocator)
	auth := []Header{{name = "Authorization", value = "Bearer secret"}}
	url_start := make_url(t, base1, "/start")
	defer runtime.delete(url_start, allocator)
	res, ferr := request(.GET, url_start, nil, Options{headers = auth}, allocator)
	testing.expect(t, ferr == nil, "request failed")
	defer result_destroy(&res)
	expect_result_text(t, &res, "done", allocator)
	captured1 := captured_requests(t, server1, allocator)
	defer runtime.delete(captured1, allocator)
	captured2 := captured_requests(t, server2, allocator)
	defer runtime.delete(captured2, allocator)
	stop_test_server(t, server1, th1)
	stop_test_server(t, server2, th2)
	testing.expect(t, strings.contains(captured1, "Authorization: Bearer secret"), "first origin missing Authorization")
	testing.expect(t, strings.contains(captured2, "GET /final HTTP/1.1\r\n"), "second origin request missing")
	testing.expect(t, !strings.contains(captured2, "Authorization"), "Authorization leaked cross-origin")
}