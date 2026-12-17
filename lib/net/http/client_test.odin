package http

import "base:runtime"
import "core:net"
import "core:strings"
import "core:testing"
import "core:thread"
import "core:time"

expect_result_text :: proc(t: ^testing.T, res: ^Result, want: string, allocator: runtime.Allocator) {
	body, err := body_read_all(res, allocator)
	if !testing.expect(t, err == nil, "body_read_all failed") {
		return
	}
	testing.expect_value(t, string(body), want)
	runtime.delete(body, allocator)
}

Echo_Server :: struct {
	listen:    net.TCP_Socket,
	allocator: runtime.Allocator,
	failed:    bool,
}

echo_server_thread :: proc(data: rawptr) {
	server := (^Echo_Server)(data)
	client, _, aerr := net.accept_tcp(server.listen)
	if aerr != nil {
		server.failed = true
		return
	}
	defer net.close(client)
	buf: [4096]byte
	have := 0
	head_end := -1
	body_len := 0
	for {
		if have >= len(buf) {
			server.failed = true
			return
		}
		n, rerr := net.recv_tcp(client, buf[have:])
		if rerr != nil || n <= 0 {
			server.failed = true
			return
		}
		have += n
		head := string(buf[:have])
		if idx := strings.index(head, "\r\n\r\n"); idx >= 0 {
			head_end = idx
			body_len = request_body_length(head[:idx])
			break
		}
	}
	need := head_end + 4 + body_len
	for have < need {
		if have >= len(buf) {
			server.failed = true
			return
		}
		n, rerr := net.recv_tcp(client, buf[have:need])
		if rerr != nil || n <= 0 {
			server.failed = true
			return
		}
		have += n
	}
	head := string(buf[:head_end])
	body := string(buf[head_end + 4:need])
	content_type := ""
	start := 0
	for start <= len(head) {
		rel := strings.index(head[start:], "\r\n")
		line_end := len(head)
		if rel >= 0 {
			line_end = start + rel
		}
		line := head[start:line_end]
		if len(line) > 14 && eq_ignore_case(line[:14], "Content-Type: ") {
			content_type = trim_ows(line[14:])
		}
		if rel < 0 {
			break
		}
		start = line_end + 2
	}
	allocator := server.allocator
	response := strings.builder_make(allocator)
	defer strings.builder_destroy(&response)
	strings.write_string(&response, "HTTP/1.1 200 OK\r\nContent-Length: ")
	payload := strings.builder_make(allocator)
	defer strings.builder_destroy(&payload)
	strings.write_string(&payload, content_type)
	strings.write_byte(&payload, '|')
	strings.write_string(&payload, body)
	payload_str := strings.to_string(payload)
	write_u64_to_builder(&response, u64(len(payload_str)))
	strings.write_string(&response, "\r\n\r\n")
	strings.write_string(&response, payload_str)
	if !write_server_response(client, strings.to_string(response)) {
		server.failed = true
	}
}

start_echo_server :: proc(t: ^testing.T) -> (server: ^Echo_Server, base_url: string, th: ^thread.Thread) {
	allocator := context.allocator
	server = new(Echo_Server, allocator)
	server.allocator = allocator
	listen, lerr := net.listen_tcp(net.Endpoint{address = net.IP4_Address{127, 0, 0, 1}, port = 0})
	if !testing.expect(t, lerr == nil, "echo listen failed") {
		testing.fail_now(t, "echo listen failed")
	}
	server.listen = listen
	ep, eperr := net.bound_endpoint(listen)
	if !testing.expect(t, eperr == nil, "echo bound_endpoint failed") {
		testing.fail_now(t, "echo bound_endpoint failed")
	}
	th = thread.create_and_start_with_data(rawptr(server), echo_server_thread)
	base_url = url_for_port(ep.port, allocator)
	return server, base_url, th
}

stop_echo_server :: proc(t: ^testing.T, server: ^Echo_Server, th: ^thread.Thread) {
	thread.join(th)
	thread.destroy(th)
	net.close(server.listen)
	testing.expect(t, !server.failed, "echo server failed")
	free(server, server.allocator)
}

@(test)
test_get_200_and_404 :: proc(t: ^testing.T) {
	allocator := context.allocator
	responses := []string{
		OK_RESPONSE,
		"HTTP/1.1 404 Not Found\r\nContent-Length: 9\r\n\r\nnot found",
	}
	server, base_url, th := start_pool_server(t, responses, 2, false)
	defer runtime.delete(base_url, allocator)
	url := make_url(t, base_url, "/thing")
	defer runtime.delete(url, allocator)
	body, gerr := get(url, {}, allocator)
	testing.expect(t, gerr == nil, "get 200 failed")
	testing.expect_value(t, string(body), "ok")
	runtime.delete(body, allocator)
	missing, gerr2 := get(url, {}, allocator)
	testing.expect_value(t, gerr2, Error(Http_Error.Bad_Status))
	testing.expect(t, missing == nil, "404 must not return a body")
	stop_pool_server(t, server, th)
}

@(test)
test_post_json_echo :: proc(t: ^testing.T) {
	allocator := context.allocator
	server, base_url, th := start_echo_server(t)
	defer runtime.delete(base_url, allocator)
	url := make_url(t, base_url, "/echo")
	defer runtime.delete(url, allocator)
	json := "{\"a\":1}"
	body, perr := post_json(url, json, {}, allocator)
	testing.expect(t, perr == nil, "post_json failed")
	defer runtime.delete(body, allocator)
	testing.expect_value(t, string(body), "application/json|{\"a\":1}")
	stop_echo_server(t, server, th)
}

@(test)
test_request_returns_any_status_headers_body :: proc(t: ^testing.T) {
	allocator := context.allocator
	response := "HTTP/1.1 418 I'm a Teapot\r\nX-Test: yes\r\nContent-Length: 3\r\n\r\ntea"
	server, base_url, th := start_pool_server(t, []string{response}, 1, false)
	defer runtime.delete(base_url, allocator)
	url := make_url(t, base_url, "/tea")
	defer runtime.delete(url, allocator)
	res, rerr := request(.GET, url, nil, {}, allocator)
	testing.expect(t, rerr == nil, "request failed")
	testing.expect_value(t, int(res.status), 418)
	expect_result_text(t, &res, "tea", allocator)
	testing.expect_value(t, res.final_url, url)
	found_header := false
	for header in res.headers {
		if eq_ignore_case(header.name, "X-Test") && header.value == "yes" {
			found_header = true
		}
	}
	testing.expect(t, found_header, "response header missing")
	result_destroy(&res)
	stop_pool_server(t, server, th)
}

@(test)
test_default_user_agent_sent :: proc(t: ^testing.T) {
	allocator := context.allocator
	server, base_url, th := start_pool_server(t, []string{OK_RESPONSE}, 1, false)
	defer runtime.delete(base_url, allocator)
	url := make_url(t, base_url, "/ua")
	defer runtime.delete(url, allocator)
	body, gerr := get(url, {}, allocator)
	testing.expect(t, gerr == nil, "get failed")
	runtime.delete(body, allocator)
	captured := pool_captured(server, allocator)
	defer runtime.delete(captured, allocator)
	stop_pool_server(t, server, th)
	testing.expect(t, strings.contains(captured, "User-Agent: onaz-http/1\r\n"), "default User-Agent missing")
}

@(test)
test_redirects_followed_and_disabled :: proc(t: ^testing.T) {
	allocator := context.allocator
	follow_responses := []string{
		"HTTP/1.1 302 Found\r\nLocation: /final\r\nContent-Length: 0\r\n\r\n",
		OK_RESPONSE,
	}
	server, base_url, th := start_pool_server(t, follow_responses, 2, false)
	defer runtime.delete(base_url, allocator)
	url := make_url(t, base_url, "/start")
	defer runtime.delete(url, allocator)
	body, gerr := get(url, {}, allocator)
	testing.expect(t, gerr == nil, "redirected get failed")
	testing.expect_value(t, string(body), "ok")
	runtime.delete(body, allocator)
	captured := pool_captured(server, allocator)
	defer runtime.delete(captured, allocator)
	stop_pool_server(t, server, th)
	testing.expect(t, strings.contains(captured, "GET /final HTTP/1.1\r\n"), "redirect target not requested")

	no_follow := []string{"HTTP/1.1 301 Moved\r\nLocation: /elsewhere\r\nContent-Length: 4\r\n\r\nstay"}
	server2, base_url2, th2 := start_pool_server(t, no_follow, 1, false)
	defer runtime.delete(base_url2, allocator)
	url2 := make_url(t, base_url2, "/start")
	defer runtime.delete(url2, allocator)
	opts: Options
	opts.max_redirects = -1
	res, rerr := request(.GET, url2, nil, opts, allocator)
	testing.expect(t, rerr == nil, "non-following request failed")
	testing.expect_value(t, int(res.status), 301)
	expect_result_text(t, &res, "stay", allocator)
	result_destroy(&res)
	stop_pool_server(t, server2, th2)
}

@(test)
test_max_body_bytes_enforced :: proc(t: ^testing.T) {
	allocator := context.allocator
	// The body exceeds the 4096-byte helper threshold so the test
	// server writes the whole response in one send; the client then
	// rejects it from Content-Length and closes cleanly.
	big_body := make([]u8, 5000, allocator)
	for i in 0 ..< len(big_body) {
		big_body[i] = '0'
	}
	resp_b := strings.builder_make(allocator)
	strings.write_string(&resp_b, "HTTP/1.1 200 OK\r\nContent-Length: 5000\r\n\r\n")
	strings.write_bytes(&resp_b, big_body)
	server, base_url, th := start_pool_server(t, []string{strings.to_string(resp_b)}, 1, false)
	defer runtime.delete(base_url, allocator)
	url := make_url(t, base_url, "/big")
	defer runtime.delete(url, allocator)
	opts: Options
	opts.max_body_bytes = 4
	body, gerr := get(url, opts, allocator)
	testing.expect_value(t, gerr, Error(Http_Error.Body_Too_Large))
	testing.expect(t, body == nil, "oversized body must not be returned")
	stop_pool_server(t, server, th)
	runtime.delete(big_body, allocator)
	strings.builder_destroy(&resp_b)
}

@(test)
test_pool_reuse_across_calls :: proc(t: ^testing.T) {
	allocator := context.allocator
	server, base_url, th := start_pool_server(t, []string{OK_RESPONSE}, 2, false)
	defer runtime.delete(base_url, allocator)
	pool: Pool
	init_pool(&pool, {}, allocator)
	defer pool_close(&pool)
	url := make_url(t, base_url, "/pool")
	defer runtime.delete(url, allocator)
	opts: Options
	opts.pool = &pool
	for _ in 0 ..< 2 {
		body, gerr := get(url, opts, allocator)
		testing.expect(t, gerr == nil, "pooled get failed")
		testing.expect_value(t, string(body), "ok")
		runtime.delete(body, allocator)
	}
	accepts, served := pool_server_counts(server)
	testing.expect_value(t, accepts, 1)
	testing.expect_value(t, served, 2)
	testing.expect_value(t, pool_idle_count(&pool), 1)
	pool_close(&pool)
	stop_pool_server(t, server, th)
}

@(test)
test_result_destroy_frees_all :: proc(t: ^testing.T) {
	allocator := context.allocator
	response := "HTTP/1.1 201 Created\r\nX-One: 1\r\nContent-Length: 4\r\n\r\nbody"
	server, base_url, th := start_pool_server(t, []string{response}, 1, false)
	defer runtime.delete(base_url, allocator)
	url := make_url(t, base_url, "/result")
	defer runtime.delete(url, allocator)
	res, rerr := request(.GET, url, nil, {}, allocator)
	testing.expect(t, rerr == nil, "request failed")
	testing.expect_value(t, int(res.status), 201)
	expect_result_text(t, &res, "body", allocator)
	result_destroy(&res)
	testing.expect_value(t, int(res.status), 0)
	testing.expect(t, res.headers == nil, "headers not cleared")
	testing.expect(t, res.body.conn == nil && res.body.err == nil && res.body.chunk == nil, "body not cleared")
	testing.expect_value(t, res.final_url, "")
	result_destroy(&res)
	stop_pool_server(t, server, th)
}

@(test)
test_pool_get_10k_no_wait_reuses_one_conn :: proc(t: ^testing.T) {
	allocator := context.allocator
	server, base_url, th := start_pool_server(t, []string{OK_RESPONSE}, 10_000, false)
	defer runtime.delete(base_url, allocator)
	url := make_url(t, base_url, "/fast")
	defer runtime.delete(url, allocator)
	pool: Pool
	init_pool(&pool, {}, allocator)
	defer pool_close(&pool)
	opts := Options{pool = &pool}
	start := time.now()
	for _ in 0 ..< 10_000 {
		body, gerr := get(url, opts, allocator)
		if !testing.expect(t, gerr == nil, "pooled get failed") {
			break
		}
		if !testing.expect_value(t, string(body), "ok") {
			runtime.delete(body, allocator)
			break
		}
		runtime.delete(body, allocator)
	}
	elapsed := time.since(start)
	// The old 5 ms probe timeout path waits ~50 s for 10k checkouts;
	// keep generous headroom for the parallel test runner while still
	// catching any per-checkout wait.
	testing.expect(t, elapsed < 5 * time.Second, "10k pooled gets waited too long")
	accepts, served := pool_server_counts(server)
	testing.expect_value(t, accepts, 1)
	testing.expect_value(t, served, 10_000)
	testing.expect_value(t, pool_idle_count(&pool), 1)
	pool_close(&pool)
	stop_pool_server(t, server, th)
}

@(test)
test_pool_get_reconnects_after_server_close :: proc(t: ^testing.T) {
	allocator := context.allocator
	server, base_url, th := start_pool_server(t, []string{OK_RESPONSE}, 2, true)
	defer runtime.delete(base_url, allocator)
	url := make_url(t, base_url, "/closed")
	defer runtime.delete(url, allocator)
	pool: Pool
	init_pool(&pool, {}, allocator)
	defer pool_close(&pool)
	opts := Options{pool = &pool}
	body, gerr := get(url, opts, allocator)
	if !testing.expect(t, gerr == nil, "first pooled get failed") {
		pool_close(&pool)
		stop_pool_server(t, server, th)
		return
	}
	testing.expect_value(t, string(body), "ok")
	runtime.delete(body, allocator)
	// Let the server's close (FIN) land before the next checkout probes it.
	time.sleep(30 * time.Millisecond)
	body2, gerr2 := get(url, opts, allocator)
	if !testing.expect(t, gerr2 == nil, "second pooled get failed") {
		pool_close(&pool)
		stop_pool_server(t, server, th)
		return
	}
	testing.expect_value(t, string(body2), "ok")
	runtime.delete(body2, allocator)
	accepts, served := pool_server_counts(server)
	testing.expect_value(t, accepts, 2)
	testing.expect_value(t, served, 2)
	pool_close(&pool)
	stop_pool_server(t, server, th)
}

@(test)
test_get_range_passes_through_and_accepts_206 :: proc(t: ^testing.T) {
	allocator := context.allocator
	response := "HTTP/1.1 206 Partial Content\r\nContent-Range: bytes 5-9/20\r\nContent-Length: 5\r\n\r\n56789"
	server, base_url, th := start_pool_server(t, []string{response}, 1, false)
	defer runtime.delete(base_url, allocator)
	url := make_url(t, base_url, "/range")
	defer runtime.delete(url, allocator)
	opts := Options{range = Byte_Range{start = 5, end = 9}}
	body, gerr := get(url, opts, allocator)
	if !testing.expect(t, gerr == nil, "ranged get failed") {
		stop_pool_server(t, server, th)
		return
	}
	testing.expect_value(t, string(body), "56789")
	runtime.delete(body, allocator)
	captured := pool_captured(server, allocator)
	defer runtime.delete(captured, allocator)
	stop_pool_server(t, server, th)
	testing.expect(t, strings.contains(captured, "Range: bytes=5-9\r\n"), "Range header missing")
}

@(test)
test_get_chunked_and_known_length_bodies :: proc(t: ^testing.T) {
	allocator := context.allocator
	chunked := "HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n4\r\nabcd\r\n3\r\nefg\r\n0\r\n\r\n"
	server, base_url, th := start_pool_server(t, []string{chunked}, 1, false)
	url := make_url(t, base_url, "/chunked")
	body, gerr := get(url, {}, allocator)
	testing.expect(t, gerr == nil, "chunked get failed")
	testing.expect_value(t, string(body), "abcdefg")
	runtime.delete(body, allocator)
	runtime.delete(url, allocator)
	runtime.delete(base_url, allocator)
	stop_pool_server(t, server, th)

	big_len := 20_000
	big := make([]u8, big_len, allocator)
	for i in 0 ..< big_len {
		big[i] = byte('a' + (i % 26))
	}
	resp_b := strings.builder_make(allocator)
	strings.write_string(&resp_b, "HTTP/1.1 200 OK\r\nContent-Length: ")
	write_u64_to_builder(&resp_b, u64(big_len))
	strings.write_string(&resp_b, "\r\n\r\n")
	strings.write_bytes(&resp_b, big)
	big_resp := strings.to_string(resp_b)
	server2, base_url2, th2 := start_pool_server(t, []string{big_resp}, 1, false)
	url2 := make_url(t, base_url2, "/big")
	body2, gerr2 := get(url2, {}, allocator)
	testing.expect(t, gerr2 == nil, "known-length get failed")
	testing.expect_value(t, len(body2), big_len)
	if len(body2) == big_len {
		testing.expect(t, string(body2) == string(big), "known-length body mismatch")
	}
	runtime.delete(body2, allocator)
	runtime.delete(url2, allocator)
	runtime.delete(base_url2, allocator)
	stop_pool_server(t, server2, th2)
	runtime.delete(big, allocator)
	strings.builder_destroy(&resp_b)
}
