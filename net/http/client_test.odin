package http

import "base:runtime"
import "core:net"
import "core:strings"
import "core:testing"
import "core:thread"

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
	defer delete(base_url, allocator)
	url := make_url(t, base_url, "/thing")
	defer delete(url, allocator)
	body, gerr := get(url, {}, allocator)
	testing.expect(t, gerr == nil, "get 200 failed")
	testing.expect_value(t, string(body), "ok")
	delete(body, allocator)
	missing, gerr2 := get(url, {}, allocator)
	testing.expect_value(t, gerr2, Error(Http_Error.Bad_Status))
	testing.expect(t, missing == nil, "404 must not return a body")
	stop_pool_server(t, server, th)
}

@(test)
test_post_json_echo :: proc(t: ^testing.T) {
	allocator := context.allocator
	server, base_url, th := start_echo_server(t)
	defer delete(base_url, allocator)
	url := make_url(t, base_url, "/echo")
	defer delete(url, allocator)
	json := "{\"a\":1}"
	body, perr := post_json(url, json, {}, allocator)
	testing.expect(t, perr == nil, "post_json failed")
	defer delete(body, allocator)
	testing.expect_value(t, string(body), "application/json|{\"a\":1}")
	stop_echo_server(t, server, th)
}

@(test)
test_request_returns_any_status_headers_body :: proc(t: ^testing.T) {
	allocator := context.allocator
	response := "HTTP/1.1 418 I'm a Teapot\r\nX-Test: yes\r\nContent-Length: 3\r\n\r\ntea"
	server, base_url, th := start_pool_server(t, []string{response}, 1, false)
	defer delete(base_url, allocator)
	url := make_url(t, base_url, "/tea")
	defer delete(url, allocator)
	res, rerr := request(.GET, url, nil, {}, allocator)
	testing.expect(t, rerr == nil, "request failed")
	testing.expect_value(t, int(res.status), 418)
	testing.expect_value(t, string(res.body), "tea")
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
	defer delete(base_url, allocator)
	url := make_url(t, base_url, "/ua")
	defer delete(url, allocator)
	body, gerr := get(url, {}, allocator)
	testing.expect(t, gerr == nil, "get failed")
	delete(body, allocator)
	captured := pool_captured(server, allocator)
	defer delete(captured, allocator)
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
	defer delete(base_url, allocator)
	url := make_url(t, base_url, "/start")
	defer delete(url, allocator)
	body, gerr := get(url, {}, allocator)
	testing.expect(t, gerr == nil, "redirected get failed")
	testing.expect_value(t, string(body), "ok")
	delete(body, allocator)
	captured := pool_captured(server, allocator)
	defer delete(captured, allocator)
	stop_pool_server(t, server, th)
	testing.expect(t, strings.contains(captured, "GET /final HTTP/1.1\r\n"), "redirect target not requested")

	no_follow := []string{"HTTP/1.1 301 Moved\r\nLocation: /elsewhere\r\nContent-Length: 4\r\n\r\nstay"}
	server2, base_url2, th2 := start_pool_server(t, no_follow, 1, false)
	defer delete(base_url2, allocator)
	url2 := make_url(t, base_url2, "/start")
	defer delete(url2, allocator)
	opts: Options
	opts.max_redirects = -1
	res, rerr := request(.GET, url2, nil, opts, allocator)
	testing.expect(t, rerr == nil, "non-following request failed")
	testing.expect_value(t, int(res.status), 301)
	testing.expect_value(t, string(res.body), "stay")
	result_destroy(&res)
	stop_pool_server(t, server2, th2)
}

@(test)
test_max_body_bytes_enforced :: proc(t: ^testing.T) {
	allocator := context.allocator
	response := "HTTP/1.1 200 OK\r\nContent-Length: 10\r\n\r\n0123456789"
	server, base_url, th := start_pool_server(t, []string{response}, 1, false)
	defer delete(base_url, allocator)
	url := make_url(t, base_url, "/big")
	defer delete(url, allocator)
	opts: Options
	opts.max_body_bytes = 4
	body, gerr := get(url, opts, allocator)
	testing.expect_value(t, gerr, Error(Http_Error.Body_Too_Large))
	testing.expect(t, body == nil, "oversized body must not be returned")
	stop_pool_server(t, server, th)
}

@(test)
test_pool_reuse_across_calls :: proc(t: ^testing.T) {
	allocator := context.allocator
	server, base_url, th := start_pool_server(t, []string{OK_RESPONSE}, 2, false)
	defer delete(base_url, allocator)
	pool: Pool
	init_pool(&pool, {}, allocator)
	defer pool_close(&pool)
	url := make_url(t, base_url, "/pool")
	defer delete(url, allocator)
	opts: Options
	opts.pool = &pool
	for _ in 0 ..< 2 {
		body, gerr := get(url, opts, allocator)
		testing.expect(t, gerr == nil, "pooled get failed")
		testing.expect_value(t, string(body), "ok")
		delete(body, allocator)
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
	defer delete(base_url, allocator)
	url := make_url(t, base_url, "/result")
	defer delete(url, allocator)
	res, rerr := request(.GET, url, nil, {}, allocator)
	testing.expect(t, rerr == nil, "request failed")
	testing.expect_value(t, int(res.status), 201)
	testing.expect_value(t, string(res.body), "body")
	result_destroy(&res)
	testing.expect_value(t, int(res.status), 0)
	testing.expect(t, res.headers == nil, "headers not cleared")
	testing.expect(t, res.body == nil, "body not cleared")
	testing.expect_value(t, res.final_url, "")
	result_destroy(&res)
	stop_pool_server(t, server, th)
}
