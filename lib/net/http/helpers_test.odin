package http

import "base:runtime"
import "core:net"
import "core:strings"
import "core:testing"
import "core:thread"

Verb_Echo_Server :: struct {
	listen:    net.TCP_Socket,
	allocator: runtime.Allocator,
	status:    string,
	captured:  string,
	failed:    bool,
}

verb_echo_server_thread :: proc(data: rawptr) {
	server := (^Verb_Echo_Server)(data)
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
	captured, cap_err := strings.clone(string(buf[:need]), server.allocator)
	if cap_err != nil {
		server.failed = true
		return
	}
	server.captured = captured
	head := string(buf[:head_end])
	method := ""
	if sp := strings.index_byte(head, ' '); sp > 0 {
		method = head[:sp]
	}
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
	body := string(buf[head_end + 4:need])
	allocator := server.allocator
	response := strings.builder_make(allocator)
	defer strings.builder_destroy(&response)
	strings.write_string(&response, "HTTP/1.1 ")
	strings.write_string(&response, server.status)
	strings.write_string(&response, "\r\nContent-Length: ")
	payload := strings.builder_make(allocator)
	defer strings.builder_destroy(&payload)
	strings.write_string(&payload, method)
	strings.write_byte(&payload, '|')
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

start_verb_echo_server :: proc(t: ^testing.T, status: string) -> (server: ^Verb_Echo_Server, base_url: string, th: ^thread.Thread) {
	allocator := context.allocator
	server = new(Verb_Echo_Server, allocator)
	server.allocator = allocator
	server.status = status
	listen, lerr := net.listen_tcp(net.Endpoint{address = net.IP4_Address{127, 0, 0, 1}, port = 0})
	if !testing.expect(t, lerr == nil, "verb echo listen failed") {
		testing.fail_now(t, "verb echo listen failed")
	}
	server.listen = listen
	ep, eperr := net.bound_endpoint(listen)
	if !testing.expect(t, eperr == nil, "verb echo bound_endpoint failed") {
		testing.fail_now(t, "verb echo bound_endpoint failed")
	}
	th = thread.create_and_start_with_data(rawptr(server), verb_echo_server_thread)
	base_url = url_for_port(ep.port, allocator)
	return server, base_url, th
}

stop_verb_echo_server :: proc(t: ^testing.T, server: ^Verb_Echo_Server, th: ^thread.Thread) -> string {
	thread.join(th)
	thread.destroy(th)
	net.close(server.listen)
	testing.expect(t, !server.failed, "verb echo server failed")
	captured := server.captured
	server.captured = ""
	free(server, server.allocator)
	return captured
}

@(test)
test_put_helper :: proc(t: ^testing.T) {
	allocator := context.allocator
	server, base_url, th := start_verb_echo_server(t, "200 OK")
	url := make_url(t, base_url, "/put")
	body, err := put(url, "text/plain", transmute([]u8)string("payload"), {}, allocator)
	testing.expect(t, err == nil, "put failed")
	if err == nil {
		testing.expect_value(t, string(body), "PUT|text/plain|payload")
		runtime.delete(body, allocator)
	}
	captured := stop_verb_echo_server(t, server, th)
	testing.expect(t, strings.contains(captured, "PUT /put HTTP/1.1\r\n"), "put method missing on wire")
	testing.expect(t, strings.contains(captured, "Content-Type: text/plain\r\n"), "put content-type missing on wire")
	runtime.delete(captured, allocator)
	runtime.delete(url, allocator)
	runtime.delete(base_url, allocator)

	server_bad, base_bad, th_bad := start_verb_echo_server(t, "404 Not Found")
	url_bad := make_url(t, base_bad, "/missing")
	bad_body, bad_err := put(url_bad, "text/plain", transmute([]u8)string("x"), {}, allocator)
	testing.expect_value(t, bad_err, Error(Http_Error.Bad_Status))
	testing.expect(t, bad_body == nil, "put 404 must not return a body")
	bad_captured := stop_verb_echo_server(t, server_bad, th_bad)
	runtime.delete(bad_captured, allocator)
	runtime.delete(url_bad, allocator)
	runtime.delete(base_bad, allocator)
}

@(test)
test_put_json_helper :: proc(t: ^testing.T) {
	allocator := context.allocator
	server, base_url, th := start_verb_echo_server(t, "200 OK")
	url := make_url(t, base_url, "/put-json")
	body, err := put_json(url, "{\"k\":1}", {}, allocator)
	testing.expect(t, err == nil, "put_json failed")
	if err == nil {
		testing.expect_value(t, string(body), "PUT|application/json|{\"k\":1}")
		runtime.delete(body, allocator)
	}
	captured := stop_verb_echo_server(t, server, th)
	testing.expect(t, strings.contains(captured, "PUT /put-json HTTP/1.1\r\n"), "put_json method missing on wire")
	testing.expect(t, strings.contains(captured, "Content-Type: application/json\r\n"), "put_json content-type missing on wire")
	runtime.delete(captured, allocator)
	runtime.delete(url, allocator)
	runtime.delete(base_url, allocator)

	server_bad, base_bad, th_bad := start_verb_echo_server(t, "404 Not Found")
	url_bad := make_url(t, base_bad, "/missing")
	bad_body, bad_err := put_json(url_bad, "{\"k\":1}", {}, allocator)
	testing.expect_value(t, bad_err, Error(Http_Error.Bad_Status))
	testing.expect(t, bad_body == nil, "put_json 404 must not return a body")
	bad_captured := stop_verb_echo_server(t, server_bad, th_bad)
	runtime.delete(bad_captured, allocator)
	runtime.delete(url_bad, allocator)
	runtime.delete(base_bad, allocator)
}

@(test)
test_patch_helper :: proc(t: ^testing.T) {
	allocator := context.allocator
	server, base_url, th := start_verb_echo_server(t, "200 OK")
	url := make_url(t, base_url, "/patch")
	body, err := patch(url, "application/merge-patch+json", transmute([]u8)string("patch-data"), {}, allocator)
	testing.expect(t, err == nil, "patch failed")
	if err == nil {
		testing.expect_value(t, string(body), "PATCH|application/merge-patch+json|patch-data")
		runtime.delete(body, allocator)
	}
	captured := stop_verb_echo_server(t, server, th)
	testing.expect(t, strings.contains(captured, "PATCH /patch HTTP/1.1\r\n"), "patch method missing on wire")
	testing.expect(t, strings.contains(captured, "Content-Type: application/merge-patch+json\r\n"), "patch content-type missing on wire")
	runtime.delete(captured, allocator)
	runtime.delete(url, allocator)
	runtime.delete(base_url, allocator)

	server_bad, base_bad, th_bad := start_verb_echo_server(t, "404 Not Found")
	url_bad := make_url(t, base_bad, "/missing")
	bad_body, bad_err := patch(url_bad, "text/plain", transmute([]u8)string("x"), {}, allocator)
	testing.expect_value(t, bad_err, Error(Http_Error.Bad_Status))
	testing.expect(t, bad_body == nil, "patch 404 must not return a body")
	bad_captured := stop_verb_echo_server(t, server_bad, th_bad)
	runtime.delete(bad_captured, allocator)
	runtime.delete(url_bad, allocator)
	runtime.delete(base_bad, allocator)
}

@(test)
test_patch_json_helper :: proc(t: ^testing.T) {
	allocator := context.allocator
	server, base_url, th := start_verb_echo_server(t, "200 OK")
	url := make_url(t, base_url, "/patch-json")
	body, err := patch_json(url, "{\"p\":2}", {}, allocator)
	testing.expect(t, err == nil, "patch_json failed")
	if err == nil {
		testing.expect_value(t, string(body), "PATCH|application/json|{\"p\":2}")
		runtime.delete(body, allocator)
	}
	captured := stop_verb_echo_server(t, server, th)
	testing.expect(t, strings.contains(captured, "PATCH /patch-json HTTP/1.1\r\n"), "patch_json method missing on wire")
	testing.expect(t, strings.contains(captured, "Content-Type: application/json\r\n"), "patch_json content-type missing on wire")
	runtime.delete(captured, allocator)
	runtime.delete(url, allocator)
	runtime.delete(base_url, allocator)

	server_bad, base_bad, th_bad := start_verb_echo_server(t, "404 Not Found")
	url_bad := make_url(t, base_bad, "/missing")
	bad_body, bad_err := patch_json(url_bad, "{\"p\":2}", {}, allocator)
	testing.expect_value(t, bad_err, Error(Http_Error.Bad_Status))
	testing.expect(t, bad_body == nil, "patch_json 404 must not return a body")
	bad_captured := stop_verb_echo_server(t, server_bad, th_bad)
	runtime.delete(bad_captured, allocator)
	runtime.delete(url_bad, allocator)
	runtime.delete(base_bad, allocator)
}

@(test)
test_delete_helper :: proc(t: ^testing.T) {
	allocator := context.allocator
	server, base_url, th := start_verb_echo_server(t, "200 OK")
	url := make_url(t, base_url, "/delete")
	body, err := delete(url, {}, allocator)
	testing.expect(t, err == nil, "delete failed")
	if err == nil {
		testing.expect_value(t, string(body), "DELETE||")
		runtime.delete(body, allocator)
	}
	captured := stop_verb_echo_server(t, server, th)
	testing.expect(t, strings.contains(captured, "DELETE /delete HTTP/1.1\r\n"), "delete method missing on wire")
	testing.expect(t, !strings.contains(captured, "Content-Type:"), "delete must not send Content-Type")
	runtime.delete(captured, allocator)
	runtime.delete(url, allocator)
	runtime.delete(base_url, allocator)

	server_bad, base_bad, th_bad := start_verb_echo_server(t, "404 Not Found")
	url_bad := make_url(t, base_bad, "/missing")
	bad_body, bad_err := delete(url_bad, {}, allocator)
	testing.expect_value(t, bad_err, Error(Http_Error.Bad_Status))
	testing.expect(t, bad_body == nil, "delete 404 must not return a body")
	bad_captured := stop_verb_echo_server(t, server_bad, th_bad)
	runtime.delete(bad_captured, allocator)
	runtime.delete(url_bad, allocator)
	runtime.delete(base_bad, allocator)
}

@(test)
test_delete_json_helper :: proc(t: ^testing.T) {
	allocator := context.allocator
	server, base_url, th := start_verb_echo_server(t, "200 OK")
	url := make_url(t, base_url, "/delete-json")
	body, err := delete_json(url, "{\"id\":7}", {}, allocator)
	testing.expect(t, err == nil, "delete_json failed")
	if err == nil {
		testing.expect_value(t, string(body), "DELETE|application/json|{\"id\":7}")
		runtime.delete(body, allocator)
	}
	captured := stop_verb_echo_server(t, server, th)
	testing.expect(t, strings.contains(captured, "DELETE /delete-json HTTP/1.1\r\n"), "delete_json method missing on wire")
	testing.expect(t, strings.contains(captured, "Content-Type: application/json\r\n"), "delete_json content-type missing on wire")
	runtime.delete(captured, allocator)
	runtime.delete(url, allocator)
	runtime.delete(base_url, allocator)

	server_bad, base_bad, th_bad := start_verb_echo_server(t, "404 Not Found")
	url_bad := make_url(t, base_bad, "/missing")
	bad_body, bad_err := delete_json(url_bad, "{\"id\":7}", {}, allocator)
	testing.expect_value(t, bad_err, Error(Http_Error.Bad_Status))
	testing.expect(t, bad_body == nil, "delete_json 404 must not return a body")
	bad_captured := stop_verb_echo_server(t, server_bad, th_bad)
	runtime.delete(bad_captured, allocator)
	runtime.delete(url_bad, allocator)
	runtime.delete(base_bad, allocator)
}

@(test)
test_query_helper :: proc(t: ^testing.T) {
	allocator := context.allocator
	server, base_url, th := start_verb_echo_server(t, "200 OK")
	url := make_url(t, base_url, "/query")
	body, err := query(url, "application/json", transmute([]u8)string("{\"q\":1}"), {}, allocator)
	testing.expect(t, err == nil, "query failed")
	if err == nil {
		testing.expect_value(t, string(body), "QUERY|application/json|{\"q\":1}")
		runtime.delete(body, allocator)
	}
	captured := stop_verb_echo_server(t, server, th)
	testing.expect(t, strings.contains(captured, "QUERY /query HTTP/1.1\r\n"), "query method missing on wire")
	testing.expect(t, strings.contains(captured, "Content-Type: application/json\r\n"), "query content-type missing on wire")
	runtime.delete(captured, allocator)
	runtime.delete(url, allocator)
	runtime.delete(base_url, allocator)

	server_bad, base_bad, th_bad := start_verb_echo_server(t, "404 Not Found")
	url_bad := make_url(t, base_bad, "/missing")
	bad_body, bad_err := query(url_bad, "text/plain", transmute([]u8)string("q"), {}, allocator)
	testing.expect_value(t, bad_err, Error(Http_Error.Bad_Status))
	testing.expect(t, bad_body == nil, "query 404 must not return a body")
	bad_captured := stop_verb_echo_server(t, server_bad, th_bad)
	runtime.delete(bad_captured, allocator)
	runtime.delete(url_bad, allocator)
	runtime.delete(base_bad, allocator)
}

@(test)
test_query_json_helper :: proc(t: ^testing.T) {
	allocator := context.allocator
	server, base_url, th := start_verb_echo_server(t, "200 OK")
	url := make_url(t, base_url, "/query-json")
	body, err := query_json(url, "{\"q\":2}", {}, allocator)
	testing.expect(t, err == nil, "query_json failed")
	if err == nil {
		testing.expect_value(t, string(body), "QUERY|application/json|{\"q\":2}")
		runtime.delete(body, allocator)
	}
	captured := stop_verb_echo_server(t, server, th)
	testing.expect(t, strings.contains(captured, "QUERY /query-json HTTP/1.1\r\n"), "query_json method missing on wire")
	testing.expect(t, strings.contains(captured, "Content-Type: application/json\r\n"), "query_json content-type missing on wire")
	runtime.delete(captured, allocator)
	runtime.delete(url, allocator)
	runtime.delete(base_url, allocator)

	server_bad, base_bad, th_bad := start_verb_echo_server(t, "404 Not Found")
	url_bad := make_url(t, base_bad, "/missing")
	bad_body, bad_err := query_json(url_bad, "{\"q\":2}", {}, allocator)
	testing.expect_value(t, bad_err, Error(Http_Error.Bad_Status))
	testing.expect(t, bad_body == nil, "query_json 404 must not return a body")
	bad_captured := stop_verb_echo_server(t, server_bad, th_bad)
	runtime.delete(bad_captured, allocator)
	runtime.delete(url_bad, allocator)
	runtime.delete(base_bad, allocator)
}

@(test)
test_post_form_helper :: proc(t: ^testing.T) {
	allocator := context.allocator
	server, base_url, th := start_verb_echo_server(t, "200 OK")
	url := make_url(t, base_url, "/form")
	fields := []Form_Field{
		{name = "name", value = "a b"},
		{name = "msg", value = "x&y=z"},
	}
	body, err := post_form(url, fields, {}, allocator)
	testing.expect(t, err == nil, "post_form failed")
	if err == nil {
		testing.expect_value(t, string(body), "POST|application/x-www-form-urlencoded|name=a+b&msg=x%26y%3Dz")
		runtime.delete(body, allocator)
	}
	captured := stop_verb_echo_server(t, server, th)
	testing.expect(t, strings.contains(captured, "POST /form HTTP/1.1\r\n"), "post_form method missing on wire")
	testing.expect(t, strings.contains(captured, "Content-Type: application/x-www-form-urlencoded\r\n"), "post_form content-type missing on wire")
	runtime.delete(captured, allocator)
	runtime.delete(url, allocator)
	runtime.delete(base_url, allocator)

	server_bad, base_bad, th_bad := start_verb_echo_server(t, "404 Not Found")
	url_bad := make_url(t, base_bad, "/missing")
	bad_body, bad_err := post_form(url_bad, fields, {}, allocator)
	testing.expect_value(t, bad_err, Error(Http_Error.Bad_Status))
	testing.expect(t, bad_body == nil, "post_form 404 must not return a body")
	bad_captured := stop_verb_echo_server(t, server_bad, th_bad)
	runtime.delete(bad_captured, allocator)
	runtime.delete(url_bad, allocator)
	runtime.delete(base_bad, allocator)
}

@(test)
test_head_helper :: proc(t: ^testing.T) {
	allocator := context.allocator
	response := "HTTP/1.1 200 OK\r\nX-Test: yes\r\nContent-Length: 5\r\n\r\n"
	server, base_url, th := start_test_server(t, []string{response})
	url := make_url(t, base_url, "/head")
	res, err := head(url, {}, allocator)
	testing.expect(t, err == nil, "head failed")
	body_len := -1
	if err == nil {
		testing.expect_value(t, int(res.status), 200)
		found_header := false
		for header in res.headers {
			if eq_ignore_case(header.name, "X-Test") && header.value == "yes" {
				found_header = true
			}
		}
		testing.expect(t, found_header, "head header missing")
		body, berr := body_read_all(&res, allocator)
		testing.expect(t, berr == nil, "head body_read_all failed")
		body_len = len(body)
		runtime.delete(body, allocator)
		result_destroy(&res)
	}
	captured := captured_requests(t, server, allocator)
	stop_test_server(t, server, th)
	testing.expect_value(t, body_len, 0)
	testing.expect(t, strings.contains(captured, "HEAD /head HTTP/1.1\r\n"), "HEAD method missing on wire")
	runtime.delete(captured, allocator)
	runtime.delete(url, allocator)
	runtime.delete(base_url, allocator)

	response_bad := "HTTP/1.1 404 Not Found\r\nX-Status: missing\r\nContent-Length: 0\r\n\r\n"
	server2, base2, th2 := start_test_server(t, []string{response_bad})
	url2 := make_url(t, base2, "/head404")
	res2, err2 := head(url2, {}, allocator)
	testing.expect(t, err2 == nil, "head 404 must still return a Result")
	if err2 == nil {
		testing.expect_value(t, int(res2.status), 404)
		body2, berr2 := body_read_all(&res2, allocator)
		testing.expect(t, berr2 == nil, "head 404 body_read_all failed")
		testing.expect_value(t, len(body2), 0)
		runtime.delete(body2, allocator)
		result_destroy(&res2)
	}
	stop_test_server(t, server2, th2)
	runtime.delete(url2, allocator)
	runtime.delete(base2, allocator)
}

@(test)
test_json_helpers_empty_default :: proc(t: ^testing.T) {
	allocator := context.allocator
	methods := []Method{.POST, .PUT, .PATCH, .DELETE, .QUERY}
	for method in methods {
		server, base_url, th := start_verb_echo_server(t, "200 OK")
		url := make_url(t, base_url, "/empty")
		body: []u8
		err: Error
		switch method {
		case .POST:
			body, err = post_json(url)
		case .PUT:
			body, err = put_json(url)
		case .PATCH:
			body, err = patch_json(url)
		case .DELETE:
			body, err = delete_json(url)
		case .QUERY:
			body, err = query_json(url)
		case .GET, .HEAD, .OPTIONS, .TRACE, .CONNECT:
			testing.fail_now(t, "unexpected method in json helper table")
		}
		testing.expect(t, err == nil, "empty json helper failed")
		if err == nil {
			want := strings.concatenate([]string{method_string(method), "||"}, context.temp_allocator)
			testing.expect_value(t, string(body), want)
			runtime.delete(body, allocator)
		}
		captured := stop_verb_echo_server(t, server, th)
		testing.expect(t, !strings.contains(captured, "Content-Type:"), "empty json must not send Content-Type")
		if method == .DELETE {
			testing.expect(t, !strings.contains(captured, "Content-Length:"), "empty DELETE must not send Content-Length")
		} else {
			testing.expect(t, strings.contains(captured, "Content-Length: 0\r\n"), "empty json must send Content-Length: 0")
		}
		runtime.delete(captured, allocator)
		runtime.delete(url, allocator)
		runtime.delete(base_url, allocator)
	}
}

@(test)
test_query_redirect_307_and_303 :: proc(t: ^testing.T) {
	allocator := context.allocator
	responses_307 := []string{
		"HTTP/1.1 307 Temporary Redirect\r\nLocation: /final\r\nContent-Length: 0\r\n\r\n",
		"HTTP/1.1 200 OK\r\nContent-Length: 2\r\n\r\nok",
	}
	server, base_url, th := start_test_server(t, responses_307)
	url_start := make_url(t, base_url, "/query")
	body, err := query(url_start, "text/plain", transmute([]u8)string("payload"), {}, allocator)
	testing.expect(t, err == nil, "query 307 failed")
	if err == nil {
		testing.expect_value(t, string(body), "ok")
		runtime.delete(body, allocator)
	}
	captured := captured_requests(t, server, allocator)
	stop_test_server(t, server, th)
	testing.expect(t, strings.contains(captured, "QUERY /final HTTP/1.1\r\n"), "307 must keep QUERY method")
	testing.expect_value(t, count_substring(captured, "payload"), 2)
	testing.expect_value(t, count_substring(captured, "Content-Type:"), 2)
	runtime.delete(captured, allocator)
	runtime.delete(url_start, allocator)
	runtime.delete(base_url, allocator)

	responses_303 := []string{
		"HTTP/1.1 303 See Other\r\nLocation: /final\r\nContent-Length: 0\r\n\r\n",
		"HTTP/1.1 200 OK\r\nContent-Length: 2\r\n\r\nok",
	}
	server2, base2, th2 := start_test_server(t, responses_303)
	url_start2 := make_url(t, base2, "/query")
	body2, err2 := query(url_start2, "text/plain", transmute([]u8)string("payload"), {}, allocator)
	testing.expect(t, err2 == nil, "query 303 failed")
	if err2 == nil {
		testing.expect_value(t, string(body2), "ok")
		runtime.delete(body2, allocator)
	}
	captured2 := captured_requests(t, server2, allocator)
	stop_test_server(t, server2, th2)
	testing.expect(t, strings.contains(captured2, "GET /final HTTP/1.1\r\n"), "303 must become GET")
	testing.expect(t, !strings.contains(captured2, "QUERY /final"), "303 must not keep QUERY")
	testing.expect_value(t, count_substring(captured2, "payload"), 1)
	testing.expect_value(t, count_substring(captured2, "Content-Type:"), 1)
	runtime.delete(captured2, allocator)
	runtime.delete(url_start2, allocator)
	runtime.delete(base2, allocator)
}

@(test)
test_query_is_retryable :: proc(t: ^testing.T) {
	testing.expect(t, request_can_retry(.QUERY, nil), "QUERY must be retryable")
	testing.expect_value(t, method_string(.QUERY), "QUERY")
}
