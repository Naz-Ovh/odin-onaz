package mcp

import "base:runtime"
import "core:mem"
import "core:net"
import "core:strconv"
import "core:strings"
import "core:testing"
import "core:thread"
import "onaz:net/http"

Echo_Tool_Data :: struct {
	label: string,
}

echo_tool_handler :: proc(user_data: rawptr, args_json: []u8, out: ^[dynamic]u8) -> Error {
	data := (^Echo_Tool_Data)(user_data)
	if strings.contains(string(args_json), `"fail":true`) {
		return write_tool_text_result(out, "tool failed", true)
	}
	return write_tool_text_result(out, data.label)
}

demo_resource_handler :: proc(user_data: rawptr, uri: string, out: ^[dynamic]u8) -> Error {
	_ = user_data
	return write_resource_text_result(out, uri, "text/plain", "resource body")
}

demo_prompt_handler :: proc(user_data: rawptr, args_json: []u8, out: ^[dynamic]u8) -> Error {
	_ = user_data
	_ = args_json
	return write_prompt_text_result(out, "demo prompt", "user", "hello prompt")
}

expect_server_reply :: proc(t: ^testing.T, srv: ^Server, req: string, want_err: Error, want_substr: string) {
	out: [dynamic]u8
	defer delete(out)
	has_reply, err := server_handle_line(srv, transmute([]u8)req, &out)
	testing.expect_value(t, has_reply, true)
	testing.expect_value(t, err, want_err)
	text := string(out[:])
	testing.expect(t, !strings.contains(text, "\n"), "reply must be one line")
	if len(want_substr) > 0 {
		testing.expect(t, strings.contains(text, want_substr), want_substr)
	}
}

expect_server_no_reply :: proc(t: ^testing.T, srv: ^Server, req: string) {
	out: [dynamic]u8
	defer delete(out)
	has_reply, err := server_handle_line(srv, transmute([]u8)req, &out)
	testing.expect_value(t, has_reply, false)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, len(out), 0)
}

@(test)
test_server_full_lifecycle :: proc(t: ^testing.T) {
	srv: Server
	server_init(&srv)
	defer server_destroy(&srv)
	tool_data := Echo_Tool_Data{label = "echo:ok"}
	tool_def := Tool_Def{
		name              = "echo",
		description       = "echo tool",
		input_schema_json = `{"type":"object","properties":{"text":{"type":"string"}}}`,
		handler           = echo_tool_handler,
		user_data         = &tool_data,
	}
	testing.expect_value(t, server_add_tool(&srv, tool_def), Error.None)
	testing.expect_value(t, server_add_tool(&srv, tool_def), Error.Invalid_Argument)
	res_def := Resource_Def{
		uri         = "mem://demo",
		name        = "demo",
		description = "demo resource",
		mime_type   = "text/plain",
		handler     = demo_resource_handler,
	}
	testing.expect_value(t, server_add_resource(&srv, res_def), Error.None)
	prompt_def := Prompt_Def{
		name        = "demo",
		description = "demo prompt",
		arguments   = []Prompt_Arg{{name = "who", description = "who", required = true}},
		handler     = demo_prompt_handler,
	}
	testing.expect_value(t, server_add_prompt(&srv, prompt_def), Error.None)
	expect_server_reply(t, &srv,
		`{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-03-26","capabilities":{},"clientInfo":{"name":"test","version":"1"}}}`,
		Error.None, `"protocolVersion":"2025-03-26"`)
	expect_server_reply(t, &srv, `{"jsonrpc":"2.0","id":1,"method":"ping"}`, Error.None, "")
	expect_server_no_reply(t, &srv, `{"jsonrpc":"2.0","method":"notifications/initialized"}`)
	testing.expect_value(t, srv.initialized, true)
	expect_server_reply(t, &srv, `{"jsonrpc":"2.0","id":2,"method":"ping"}`, Error.None, `"id":2,"result":{}`)
	expect_server_reply(t, &srv, `{"jsonrpc":"2.0","id":3,"method":"tools/list"}`, Error.None, `"tools":[{"name":"echo"`)
	expect_server_reply(t, &srv,
		`{"jsonrpc":"2.0","id":4,"method":"tools/call","params":{"name":"echo","arguments":{"text":"hi"}}}`,
		Error.None, `"text":"echo:ok"`)
	expect_server_reply(t, &srv,
		`{"jsonrpc":"2.0","id":5,"method":"tools/call","params":{"name":"echo","arguments":{"fail":true}}}`,
		Error.None, `"isError":true`)
	expect_server_reply(t, &srv, `{"jsonrpc":"2.0","id":6,"method":"resources/list"}`, Error.None, `"uri":"mem://demo"`)
	expect_server_reply(t, &srv,
		`{"jsonrpc":"2.0","id":7,"method":"resources/read","params":{"uri":"mem://demo"}}`,
		Error.None, `"contents":[{"uri":"mem://demo","mimeType":"text/plain","text":"resource body"`)
	expect_server_reply(t, &srv, `{"jsonrpc":"2.0","id":8,"method":"prompts/list"}`, Error.None, `"prompts":[{"name":"demo"`)
	expect_server_reply(t, &srv,
		`{"jsonrpc":"2.0","id":9,"method":"prompts/get","params":{"name":"demo","arguments":{"who":"world"}}}`,
		Error.None, `"text":"hello prompt"`)
	expect_server_no_reply(t, &srv,
		`{"jsonrpc":"2.0","method":"notifications/progress","params":{"progressToken":1,"progress":1}}`)
	expect_server_reply(t, &srv, `{"jsonrpc":"2.0","id":10,"method":"unknown/method"}`,
		Error.Method_Not_Found, `"code":-32601`)
	expect_server_reply(t, &srv, `{"jsonrpc":"2.0","id":11,"method":"tools/call","params":{}}`,
		Error.Invalid_Params, `"code":-32602`)
	expect_server_reply(t, &srv,
		`{"jsonrpc":"2.0","id":12,"method":"tools/call","params":{"name":"echo","arguments":[]}}`,
		Error.Invalid_Params, `"code":-32602`)
	expect_server_reply(t, &srv, `{"jsonrpc":"2.0","id":13,"method":"tools/call","params":{"name":"missing"}}`,
		Error.Invalid_Params, `"code":-32602`)
	expect_server_reply(t, &srv, `{"jsonrpc":"2.0","id":14,"method":"resources/read","params":{}}`,
		Error.Invalid_Params, `"code":-32602`)
	expect_server_reply(t, &srv, `{"jsonrpc":"2.0","id":15,"method":"prompts/get","params":{"name":"demo"}}`,
		Error.Invalid_Params, `"code":-32602`)
	expect_server_reply(t, &srv, `{"jsonrpc":`, Error.Invalid_Json, `"code":-32700`)
	expect_server_reply(t, &srv, `{"jsonrpc":"2.0","id":16}`, Error.Protocol_Error, `"code":-32600`)
	expect_server_reply(t, &srv, `{"jsonrpc":"1.0","id":17,"method":"ping"}`,
		Error.Protocol_Error, `"code":-32600`)
}

@(test)
test_server_zero_init_and_destroy :: proc(t: ^testing.T) {
	srv: Server
	testing.expect_value(t, server_add_tool(&srv, Tool_Def{name = "t", handler = echo_tool_handler}), Error.None)
	out: [dynamic]u8
	defer delete(out)
	has, err := server_handle_line(&srv, transmute([]u8)string(`{"jsonrpc":"2.0","id":1,"method":"ping"}`), &out)
	testing.expect(t, has && err == .None, "zero-init server ping")
	server_destroy(&srv)
}

@(test)
test_stdio_framer_split_chunks :: proc(t: ^testing.T) {
	f: Stdio_Framer
	framer_init(&f)
	defer framer_destroy(&f)
	line: []u8
	testing.expect_value(t, framer_feed(&f, transmute([]u8)string("alpha\nbe")), Error.None)
	ok, err := framer_next_line(&f, &line)
	testing.expect(t, ok && err == .None, "first line")
	testing.expect_value(t, string(line), "alpha")
	ok, err = framer_next_line(&f, &line)
	testing.expect(t, !ok && err == .None, "partial line waits")
	testing.expect_value(t, framer_feed(&f, transmute([]u8)string("ta\ngamma\r\ndelta")), Error.None)
	ok, err = framer_next_line(&f, &line)
	testing.expect(t, ok && err == .None, "split line")
	testing.expect_value(t, string(line), "beta")
	ok, err = framer_next_line(&f, &line)
	testing.expect(t, ok && err == .None, "cr data line")
	testing.expect_value(t, string(line), "gamma\r")
	ok, err = framer_next_line(&f, &line)
	testing.expect(t, !ok && err == .None, "delta partial")
	testing.expect_value(t, framer_feed(&f, transmute([]u8)string("\n")), Error.None)
	ok, err = framer_next_line(&f, &line)
	testing.expect(t, ok && err == .None, "final line")
	testing.expect_value(t, string(line), "delta")
	out: [dynamic]u8
	defer delete(out)
	testing.expect_value(t, write_framed_line(&out, transmute([]u8)string(`{"ok":true}`)), Error.None)
	testing.expect_value(t, string(out[:]), "{\"ok\":true}\n")
	before := len(out)
	testing.expect_value(t, write_framed_line(&out, transmute([]u8)string("bad\nline")), Error.Invalid_Argument)
	testing.expect_value(t, len(out), before)
	testing.expect_value(t, write_framed_line(&out, transmute([]u8)string("bad\rline")), Error.Invalid_Argument)
	testing.expect_value(t, len(out), before)
}

Test_Http_Server :: struct {
	listen:    net.TCP_Socket,
	responses: []string,
	requests:  [dynamic]u8,
	failed:    bool,
	allocator: runtime.Allocator,
}

http_test_write_all :: proc(sock: net.TCP_Socket, data: []u8) -> bool {
	sent := 0
	for sent < len(data) {
		n, err := net.send_tcp(sock, data[sent:])
		if err != nil || n <= 0 { return false }
		sent += n
	}
	return true
}

http_test_content_length :: proc(head: string) -> int {
	idx := strings.index(head, "Content-Length:")
	if idx < 0 { return 0 }
	i := idx + len("Content-Length:")
	value := 0
	for i < len(head) {
		c := head[i]
		if c == ' ' || c == '\t' {
			i += 1
			continue
		}
		if c < '0' || c > '9' { break }
		value = value * 10 + int(c - '0')
		if value > 65536 { return 0 }
		i += 1
	}
	return value
}

http_test_read_request :: proc(client: net.TCP_Socket, req: ^[dynamic]u8) -> bool {
	buf: [4096]u8
	start := len(req^)
	for {
		n, err := net.recv_tcp(client, buf[:])
		if err != nil || n <= 0 { return false }
		if _, aerr := append(req, ..buf[:n]); aerr != nil { return false }
		text := string(req^[start:])
		head_end := strings.index(text, "\r\n\r\n")
		if head_end < 0 {
			if len(req^) - start > 65536 { return false }
			continue
		}
		need := head_end + 4 + http_test_content_length(text[:head_end])
		if len(req^) - start >= need { return true }
		if len(req^) - start > 65536 { return false }
	}
}

http_test_thread :: proc(data: rawptr) {
	srv := (^Test_Http_Server)(data)
	for response in srv.responses {
		client, _, aerr := net.accept_tcp(srv.listen)
		if aerr != nil {
			srv.failed = true
			return
		}
		req: [dynamic]u8
		ok := http_test_read_request(client, &req)
		if ok {
			marker := transmute([]u8)string("\n===REQUEST===\n")
			if _, e1 := append(&srv.requests, ..marker); e1 != nil { ok = false }
		}
		if ok {
			if _, e2 := append(&srv.requests, ..req[:]); e2 != nil { ok = false }
		}
		if ok { ok = http_test_write_all(client, transmute([]u8)response) }
		net.close(client)
		delete(req)
		if !ok {
			srv.failed = true
			return
		}
	}
}

http_test_start :: proc(t: ^testing.T, responses: []string) -> (srv: ^Test_Http_Server, port: int, th: ^thread.Thread) {
	alloc := context.allocator
	srv = new(Test_Http_Server, alloc)
	srv.allocator = alloc
	srv.responses = responses
	listen, lerr := net.listen_tcp(net.Endpoint{address = net.IP4_Address{127, 0, 0, 1}, port = 0})
	if !testing.expect(t, lerr == nil, "listen failed") {
		testing.fail_now(t, "listen failed")
	}
	srv.listen = listen
	ep, eperr := net.bound_endpoint(listen)
	if !testing.expect(t, eperr == nil, "bound_endpoint failed") {
		testing.fail_now(t, "bound_endpoint failed")
	}
	th = thread.create_and_start_with_data(rawptr(srv), http_test_thread)
	return srv, ep.port, th
}

http_test_stop :: proc(t: ^testing.T, srv: ^Test_Http_Server, th: ^thread.Thread) {
	thread.join(th)
	thread.destroy(th)
	net.close(srv.listen)
	testing.expect(t, !srv.failed, "http test server failed")
	delete(srv.requests)
	free(srv, srv.allocator)
	_ = t
}

http_test_make_url :: proc(port: int, path: string) -> string {
	buf: [20]u8
	port_text, _ := strconv.write_uint(buf[:], u64(port), 10)
	url, cerr := strings.concatenate([]string{"http://127.0.0.1:", port_text, path}, context.allocator)
	if cerr != nil { return "" }
	return url
}

http_test_client_work :: proc(t: ^testing.T, url: string, headers: []http.Header, alloc: runtime.Allocator) {
	c, cerr := http_client_init(url, Http_Client_Options{http_options = http.Options{headers = headers}}, alloc)
	if !testing.expect(t, cerr == .None, "http client init") { return }
	defer http_client_destroy(&c)
	init_res, ierr := http_initialize(&c, alloc)
	if testing.expect(t, ierr == .None, "http initialize") {
		defer delete(init_res, alloc)
		testing.expect(t, strings.contains(init_res, `"protocolVersion":"2025-03-26"`), "init result")
		testing.expect_value(t, c.session_id, "sess-42")
		testing.expect_value(t, c.initialized, true)
	}
	tools_res, terr := http_list_tools(&c, alloc)
	if testing.expect(t, terr == .None, "http list tools") {
		defer delete(tools_res, alloc)
		testing.expect(t, strings.contains(tools_res, `"name":"echo"`), "sse tools result")
	}
	resources_res, rerr := http_list_resources(&c, alloc)
	if testing.expect(t, rerr == .None, "http list resources") {
		defer delete(resources_res, alloc)
		testing.expect(t, strings.contains(resources_res, `"uri":"mem://demo"`), "resources result")
	}
	read_res, read_err := http_read_resource(&c, "mem://demo", alloc)
	if testing.expect(t, read_err == .None, "http read resource") {
		defer delete(read_res, alloc)
		testing.expect(t, strings.contains(read_res, `"text":"resource body"`), "read result")
	}
	prompts_res, perr := http_list_prompts(&c, alloc)
	if testing.expect(t, perr == .None, "http list prompts") {
		defer delete(prompts_res, alloc)
		testing.expect(t, strings.contains(prompts_res, `"name":"demo"`), "prompts result")
	}
	prompt_res, prompt_err := http_get_prompt(&c, "demo", `{"who":"world"}`, alloc)
	if testing.expect(t, prompt_err == .None, "http get prompt") {
		defer delete(prompt_res, alloc)
		testing.expect(t, strings.contains(prompt_res, `"text":"hello prompt"`), "prompt result")
	}
	call_res, call_err := http_call_tool(&c, "echo", `{"text":"hi"}`, alloc)
	if testing.expect(t, call_err == .None, "http call tool") {
		defer delete(call_res, alloc)
		testing.expect(t, strings.contains(call_res, `"text":"pong"`), "call tool result")
	}
	testing.expect_value(t, http_ping(&c, alloc), Error.None)
	_, rpc_err := http_call_raw(&c, "missing/method", "{}", alloc)
	testing.expect_value(t, rpc_err, Error.Rpc_Error)
	testing.expect_value(t, c.rpc_error_code, i64(-32601))
	testing.expect_value(t, c.rpc_error_message, "Method not found")
}

@(test)
test_http_client_json_sse_and_session :: proc(t: ^testing.T) {
	responses := []string{
		"HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nMcp-Session-Id: sess-42\r\nConnection: close\r\n\r\n{\"jsonrpc\":\"2.0\",\"id\":1,\"result\":{\"protocolVersion\":\"2025-03-26\",\"capabilities\":{},\"serverInfo\":{\"name\":\"loop\",\"version\":\"1\"}}}",
		"HTTP/1.1 202 Accepted\r\nContent-Length: 0\r\nConnection: close\r\n\r\n",
		"HTTP/1.1 200 OK\r\nContent-Type: text/event-stream; charset=utf-8\r\nConnection: close\r\n\r\ndata: {\"jsonrpc\":\"2.0\",\"method\":\"notifications/progress\",\"params\":{\"progressToken\":1,\"progress\":1}}\n\ndata: {\"jsonrpc\":\"2.0\",\"id\":2,\"result\":{\"tools\":[{\"name\":\"echo\"}]}}\n\n",
		"HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nConnection: close\r\n\r\n{\"jsonrpc\":\"2.0\",\"id\":3,\"result\":{\"resources\":[{\"uri\":\"mem://demo\",\"name\":\"demo\"}]}}",
		"HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nConnection: close\r\n\r\n{\"jsonrpc\":\"2.0\",\"id\":4,\"result\":{\"contents\":[{\"uri\":\"mem://demo\",\"text\":\"resource body\"}]}}",
		"HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nConnection: close\r\n\r\n{\"jsonrpc\":\"2.0\",\"id\":5,\"result\":{\"prompts\":[{\"name\":\"demo\"}]}}",
		"HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nConnection: close\r\n\r\n{\"jsonrpc\":\"2.0\",\"id\":6,\"result\":{\"messages\":[{\"role\":\"user\",\"content\":{\"type\":\"text\",\"text\":\"hello prompt\"}}]}}",
		"HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nConnection: close\r\n\r\n{\"jsonrpc\":\"2.0\",\"id\":7,\"result\":{\"content\":[{\"type\":\"text\",\"text\":\"pong\"}]}}",
		"HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nConnection: close\r\n\r\n{\"jsonrpc\":\"2.0\",\"id\":8,\"result\":{}}",
		"HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nConnection: close\r\n\r\n{\"jsonrpc\":\"2.0\",\"id\":9,\"error\":{\"code\":-32601,\"message\":\"Method not found\"}}",
	}
	srv, port, th := http_test_start(t, responses)
	url := http_test_make_url(port, "/mcp")
	if !testing.expect(t, len(url) > 0, "url build failed") {
		testing.fail_now(t, "url build failed")
	}
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	alloc := mem.tracking_allocator(&track)
	headers := []http.Header{{name = "X-Test", value = "yes"}}
	http_test_client_work(t, url, headers, alloc)
	testing.expect_value(t, len(track.allocation_map), 0)
	testing.expect_value(t, len(track.bad_free_array), 0)
	runtime.delete(url, context.allocator)
	captured, cap_err := strings.clone(string(srv.requests[:]), context.allocator)
	if testing.expect(t, cap_err == nil, "capture requests") {
		testing.expect_value(t, strings.count(captured, "Accept: application/json, text/event-stream"), 10)
		testing.expect_value(t, strings.count(captured, "Mcp-Session-Id: sess-42"), 9)
		testing.expect_value(t, strings.count(captured, "Content-Type: application/json"), 10)
		testing.expect_value(t, strings.count(captured, "X-Test: yes"), 10)
		testing.expect(t, strings.contains(captured, "\"method\":\"notifications/initialized\""), "initialized notification sent")
		testing.expect(t, strings.contains(captured, "\"method\":\"tools/list\""), "tools/list sent")
		runtime.delete(captured, context.allocator)
	}
	http_test_stop(t, srv, th)
}

@(test)
test_http_client_status_and_bad_json_errors :: proc(t: ^testing.T) {
	responses := []string{
		"HTTP/1.1 500 Internal Server Error\r\nContent-Type: application/json\r\nConnection: close\r\n\r\n",
		"HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nConnection: close\r\n\r\nnot-json",
	}
	srv, port, th := http_test_start(t, responses)
	url := http_test_make_url(port, "/mcp")
	defer runtime.delete(url, context.allocator)
	c, cerr := http_client_init(url)
	testing.expect_value(t, cerr, Error.None)
	if cerr == .None {
		_, err1 := http_call_raw(&c, "ping", "")
		testing.expect_value(t, err1, Error.Http_Error)
		_, err2 := http_call_raw(&c, "ping", "")
		testing.expect_value(t, err2, Error.Invalid_Json)
		http_client_destroy(&c)
	}
	http_test_stop(t, srv, th)
}
