// Offline codec tests and loopback HTTP/SSE tests for onaz:sdk/openai.
package openai
import "base:runtime"
import "core:fmt"
import "core:net"
import "core:strings"
import "core:testing"
import "core:thread"
import "onaz:net/http"
OA_Test_Server :: struct {
	listen:    net.TCP_Socket,
	response:  string,
	requests:  [dynamic]u8,
	failed:    bool,
	allocator: runtime.Allocator,
}
oa_eq_ci :: proc (a, b: string) -> bool {
	if len(a) != len(b) { return false }
	for i in 0 ..< len(a) {
		ca := a[i]
		cb := b[i]
		if ca >= 'A' && ca <= 'Z' { ca += 'a' - 'A' }
		if cb >= 'A' && cb <= 'Z' { cb += 'a' - 'A' }
		if ca != cb { return false }
	}
	return true
}
oa_content_length :: proc (head: string) -> int {
	start := 0
	for start <= len(head) {
		rel := strings.index(head[start:], "\r\n")
		line_end := len(head)
		if rel >= 0 { line_end = start + rel }
		line := head[start:line_end]
		if len(line) >= 15 && oa_eq_ci(line[:15], "Content-Length:") {
			value := 0
			seen := false
			for i in 15 ..< len(line) {
				c := line[i]
				if c == ' ' || c == '\t' {
					if seen { break }
					continue
				}
				if c < '0' || c > '9' { return 0 }
				seen = true
				value = value * 10 + int(c - '0')
				if value > 1048576 { return 0 }
			}
			return value
		}
		if rel < 0 { break }
		start = line_end + 2
	}
	return 0
}
oa_write_all :: proc (sock: net.TCP_Socket, data: []u8) -> bool {
	sent := 0
	for sent < len(data) {
		n, err := net.send_tcp(sock, data[sent:])
		if err != nil || n <= 0 { return false }
		sent += n
	}
	return true
}
oa_read_request :: proc (server: ^OA_Test_Server, client: net.TCP_Socket) -> bool {
	buf: [4096]u8
	start := len(server.requests)
	for {
		n, err := net.recv_tcp(client, buf[:])
		if err != nil || n <= 0 { return false }
		if _, aerr := append(&server.requests, ..buf[:n]); aerr != nil { return false }
		text := string(server.requests[start:])
		head_end := strings.index(text, "\r\n\r\n")
		if head_end < 0 {
			if len(server.requests) - start > 65536 { return false }
			continue
		}
		need := head_end + 4 + oa_content_length(text[:head_end])
		if len(server.requests) - start >= need { return true }
		if len(server.requests) - start > 1048576 { return false }
	}
}
oa_server_thread :: proc (data: rawptr) {
	server := (^OA_Test_Server)(data)
	client, _, aerr := net.accept_tcp(server.listen)
	if aerr != nil { server.failed = true; return }
	defer net.close(client)
	if !oa_read_request(server, client) { server.failed = true; return }
	if !oa_write_all(client, transmute([]u8)server.response) { server.failed = true }
}
oa_start_server :: proc (t: ^testing.T, response: string) -> (server: ^OA_Test_Server, base_url: string, th: ^thread.Thread) {
	allocator := context.allocator
	server = new(OA_Test_Server, allocator)
	server.allocator = allocator
	server.response = response
	server.requests = make([dynamic]u8, 0, allocator)
	listen, lerr := net.listen_tcp(net.Endpoint{address = net.IP4_Address{127, 0, 0, 1}, port = 0})
	if !testing.expect(t, lerr == nil, "listen failed") { testing.fail_now(t, "listen failed") }
	server.listen = listen
	ep, eperr := net.bound_endpoint(listen)
	if !testing.expect(t, eperr == nil, "bound_endpoint failed") { testing.fail_now(t, "bound_endpoint failed") }
	th = thread.create_and_start_with_data(rawptr(server), oa_server_thread)
	base_url = fmt.aprintf("http://127.0.0.1:%d", ep.port)
	return server, base_url, th
}
oa_stop_server :: proc (t: ^testing.T, server: ^OA_Test_Server, th: ^thread.Thread) {
	thread.join(th)
	thread.destroy(th)
	net.close(server.listen)
	testing.expect(t, !server.failed, "test server failed")
	delete(server.requests)
	free(server, server.allocator)
}
oa_join :: proc (t: ^testing.T, base_url, suffix: string) -> string {
	url, cerr := strings.concatenate([]string{base_url, suffix}, context.allocator)
	if !testing.expect(t, cerr == nil, "url concat failed") { testing.fail_now(t, "url concat failed") }
	return url
}
oa_init_client :: proc (t: ^testing.T, base_url, suffix, api_key: string, cfg: Config = {}) -> Client {
	full := oa_join(t, base_url, suffix)
	defer delete(full, context.allocator)
	config := cfg
	config.api_key = api_key
	config.base_url = full
	client: Client
	ierr := client_init(&client, config, context.allocator)
	if !testing.expect(t, ierr == .None, "client init") { testing.fail_now(t, "client init") }
	return client
}
oa_chunked_sse :: proc (b: ^strings.Builder, chunks: []string) {
	strings.write_string(b, "HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nTransfer-Encoding: chunked\r\nConnection: close\r\n\r\n")
	for chunk in chunks { fmt.sbprintf(b, "%x\r\n%s\r\n", len(chunk), chunk) }
	strings.write_string(b, "0\r\n\r\n")
}
oa_http_json :: proc (b: ^strings.Builder, body: string) {
	fmt.sbprintf(b, "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nConnection: close\r\n\r\n%s", body)
}
@(test) test_chat_codec_offline :: proc (t: ^testing.T) {
	req := Chat_Request{
		model = "gpt-test",
		messages = []Message{
			{role = "system", content = "be brief"},
			{role = "user", content = "hi \"there\"\nline"},
			{role = "assistant", content = "", tool_calls = []Tool_Call{{id = "call_1", type = "function", name = "get_weather", arguments = "{}"}}},
			{role = "tool", content = "sunny", tool_call_id = "call_1"},
		},
		tools = []Tool_Def{{name = "get_weather", description = "weather", parameters = `{"type":"object","properties":{"city":{"type":"string"}}}`, strict = true}},
		response_format = Response_Format{type = "json_schema", name = "answer", schema = `{"type":"object","properties":{"ok":{"type":"boolean"}}}`, strict = true},
		temperature = 0.2,
		max_tokens = i64(64),
		stop = []string{"END"},
		stream = true,
		include_usage = true,
	}
	body, err := encode_chat_request(&req)
	testing.expect_value(t, err, Error.None)
	if err == .None {
		text := string(body)
		testing.expect(t, strings.contains(text, `"model":"gpt-test"`), "model")
		testing.expect(t, strings.contains(text, `"content":null`), "assistant tool null content")
		testing.expect(t, strings.contains(text, `"tool_call_id":"call_1"`), "tool message id")
		testing.expect(t, strings.contains(text, `"parameters":{"type":"object"`), "raw schema")
		testing.expect(t, strings.contains(text, `"json_schema":{"name":"answer"`), "json schema")
		testing.expect(t, strings.contains(text, `"strict":true`), "strict")
		testing.expect(t, strings.contains(text, `"stream":true`), "stream")
		testing.expect(t, strings.contains(text, `"stream_options":{"include_usage":true}`), "usage option")
		testing.expect(t, strings.contains(text, `hi \"there\"\nline`), "escaped string")
		delete(body, context.allocator)
	}
	bad := Chat_Request{model = "", messages = []Message{{role = "user", content = "x"}}}
	_, berr := encode_chat_request(&bad)
	testing.expect_value(t, berr, Error.Invalid_Argument)
	_, merr := encode_chat_request(nil)
	testing.expect_value(t, merr, Error.Invalid_Argument)
}
@(test) test_parse_chat_response_and_chunks :: proc (t: ^testing.T) {
	resp_json := `{"id":"chatcmpl-1","object":"chat.completion","created":1700000000,"model":"m","choices":[{"index":0,"message":{"role":"assistant","content":"Hello","reasoning_content":"why","tool_calls":[{"id":"call_1","type":"function","function":{"name":"get_weather","arguments":"{\"city\":\"Paris\"}"}}]},"finish_reason":"tool_calls"}],"usage":{"prompt_tokens":10,"completion_tokens":20,"total_tokens":30}}`
	resp, err := parse_chat_response(transmute([]u8)resp_json)
	testing.expect_value(t, err, Error.None)
	if err == .None {
		testing.expect_value(t, resp.id, "chatcmpl-1")
		testing.expect_value(t, resp.content, "Hello")
		testing.expect_value(t, resp.reasoning_content, "why")
		testing.expect_value(t, resp.finish_reason, "tool_calls")
		testing.expect_value(t, len(resp.tool_calls), 1)
		if len(resp.tool_calls) == 1 {
			testing.expect_value(t, resp.tool_calls[0].name, "get_weather")
			testing.expect_value(t, resp.tool_calls[0].arguments, `{"city":"Paris"}`)
		}
		testing.expect_value(t, resp.has_usage, true)
		testing.expect_value(t, resp.usage.total_tokens, i64(30))
		chat_response_destroy(&resp)
	}
	chunk_json := `{"id":"c1","choices":[{"index":0,"delta":{"content":"A\"B","reasoning_content":"think","tool_calls":[{"index":1,"id":"call_2","type":"function","function":{"name":"f","arguments":"{}"}}]},"finish_reason":"stop"}],"usage":{"prompt_tokens":1,"completion_tokens":2,"total_tokens":3}}`
	chunk, cerr := parse_chat_chunk(transmute([]u8)chunk_json)
	testing.expect_value(t, cerr, Error.None)
	if cerr == .None {
		testing.expect_value(t, chunk.content, `A"B`)
		testing.expect_value(t, chunk.reasoning_content, "think")
		testing.expect_value(t, chunk.has_finish_reason, true)
		testing.expect_value(t, chunk.finish_reason, "stop")
		testing.expect_value(t, len(chunk.tool_calls), 1)
		if len(chunk.tool_calls) == 1 {
			testing.expect_value(t, chunk.tool_calls[0].index, 1)
			testing.expect_value(t, chunk.tool_calls[0].id, "call_2")
		}
		testing.expect_value(t, chunk.has_usage, true)
		testing.expect_value(t, chunk.usage.total_tokens, i64(3))
		chat_chunk_destroy(&chunk)
	}
	usage_json := `{"id":"c2","choices":[],"usage":{"prompt_tokens":5,"completion_tokens":6,"total_tokens":11}}`
	usage_chunk, uerr := parse_chat_chunk(transmute([]u8)usage_json)
	testing.expect_value(t, uerr, Error.None)
	if uerr == .None {
		testing.expect_value(t, len(usage_chunk.tool_calls), 0)
		testing.expect_value(t, usage_chunk.has_usage, true)
		testing.expect_value(t, usage_chunk.usage.total_tokens, i64(11))
		chat_chunk_destroy(&usage_chunk)
	}
	bad_json := `{"choices":[}`
	_, bad_err := parse_chat_chunk(transmute([]u8)bad_json)
	testing.expect_value(t, bad_err, Error.Invalid_Json)
	_, empty_err := parse_chat_response(nil)
	testing.expect_value(t, empty_err, Error.Invalid_Json)
}
@(test) test_chat_sync_loopback :: proc (t: ^testing.T) {
	resp_body := `{"id":"chatcmpl-1","object":"chat.completion","created":1,"model":"m","choices":[{"index":0,"message":{"role":"assistant","content":"OK"},"finish_reason":"stop"}],"usage":{"prompt_tokens":2,"completion_tokens":3,"total_tokens":5}}`
	response := oa_join(t, "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nConnection: close\r\n\r\n", resp_body)
	defer delete(response, context.allocator)
	server, base_url, th := oa_start_server(t, response)
	defer oa_stop_server(t, server, th)
	defer delete(base_url, context.allocator)
	extra := []http.Header{{name = "X-Test", value = "yes"}}
	client := oa_init_client(t, base_url, "/v1", "sk-test", Config{organization = "org-1", project = "proj-1", extra_headers = extra})
	defer client_destroy(&client)
	req := Chat_Request{
		model = "m",
		messages = []Message{{role = "user", content = "hi"}},
		tools = []Tool_Def{{name = "f", parameters = `{"type":"object"}`}},
		response_format = Response_Format{type = "json_schema", name = "x", schema = `{"type":"object"}`},
	}
	resp, err := chat_completions(&client, &req)
	testing.expect_value(t, err, Error.None)
	if err == .None {
		testing.expect_value(t, resp.content, "OK")
		testing.expect_value(t, resp.usage.total_tokens, i64(5))
		chat_response_destroy(&resp)
	}
	request := string(server.requests[:])
	testing.expect(t, strings.contains(request, "POST /v1/chat/completions HTTP/1.1"), "path")
	testing.expect(t, strings.contains(request, "Authorization: Bearer sk-test"), "auth")
	testing.expect(t, strings.contains(request, "OpenAI-Organization: org-1"), "org")
	testing.expect(t, strings.contains(request, "OpenAI-Project: proj-1"), "project")
	testing.expect(t, strings.contains(request, "X-Test: yes"), "extra header")
	testing.expect(t, strings.contains(request, `"json_schema"`), "json schema body")
}
Stream_Expect :: struct {
	content:    string,
	reasoning:  string,
	has_call:   bool,
	call_id:    string,
	call_name:  string,
	call_args:  string,
	finish:     string,
	has_finish: bool,
	total:      i64,
	has_usage:  bool,
}
@(test) test_chat_stream_loopback :: proc (t: ^testing.T) {
	b: strings.Builder
	strings.builder_init(&b, context.allocator)
	defer strings.builder_destroy(&b)
	chunks := []string{
		"data: {\"id\":\"c1\",\"choices\":[{\"index\":0,\"delta\":{\"role\":\"assistant\",\"reasoning_content\":\"think\"},\"finish_reason\":null}]}\n\n",
		"data: {\"id\":\"c1\",\"choices\":[{\"index\":0,\"delta\":{\"content\":\"Hel\"}}]}\n\n",
		"data: {\"id\":\"c1\",\"choices\":[{\"index\":0,\"delta\":{\"tool_calls\":[{\"index\":0,\"id\":\"call_1\",\"type\":\"function\",\"function\":{\"name\":\"get_weather\",\"arguments\":\"\"}}]}}]}\n\n",
		"data: {\"id\":\"c1\",\"choices\":[{\"index\":0,\"delta\":{\"tool_calls\":[{\"index\":0,\"function\":{\"arguments\":\"{\\\"city\\\":\\\"Paris\\\"}\"}}]}}]}\n\n",
		"data: {\"id\":\"c1\",\"choices\":[{\"index\":0,\"delta\":{\"content\":\"lo\"},\"finish_reason\":\"stop\"}]}\n\n",
		"data: {\"id\":\"c1\",\"choices\":[],\"usage\":{\"prompt_tokens\":5,\"completion_tokens\":7,\"total_tokens\":12}}\n\n",
		"data: [DONE]\n\n",
	}
	oa_chunked_sse(&b, chunks)
	response := strings.to_string(b)
	server, base_url, th := oa_start_server(t, response)
	defer oa_stop_server(t, server, th)
	defer delete(base_url, context.allocator)
	client := oa_init_client(t, base_url, "", "sk-stream")
	defer client_destroy(&client)
	req := Chat_Request{model = "m", messages = []Message{{role = "user", content = "hi"}}, include_usage = true}
	stream, serr := chat_completions_stream(&client, &req)
	testing.expect_value(t, serr, Error.None)
	if serr == .None {
		testing.expect_value(t, stream.status, u16(200))
		expects := []Stream_Expect{
			{reasoning = "think"},
			{content = "Hel"},
			{has_call = true, call_id = "call_1", call_name = "get_weather"},
			{has_call = true, call_args = `{"city":"Paris"}`},
			{content = "lo", finish = "stop", has_finish = true},
			{total = 12, has_usage = true},
		}
		for want in expects {
			chunk, cerr := chat_stream_next(&stream)
			testing.expect_value(t, cerr, Error.None)
			if cerr == .None {
				testing.expect_value(t, chunk.content, want.content)
				testing.expect_value(t, chunk.reasoning_content, want.reasoning)
				testing.expect_value(t, chunk.finish_reason, want.finish)
				testing.expect_value(t, chunk.has_finish_reason, want.has_finish)
				testing.expect_value(t, chunk.has_usage, want.has_usage)
				testing.expect_value(t, chunk.usage.total_tokens, want.total)
				if want.has_call {
					testing.expect_value(t, len(chunk.tool_calls), 1)
					if len(chunk.tool_calls) == 1 {
						testing.expect_value(t, chunk.tool_calls[0].index, 0)
						testing.expect_value(t, chunk.tool_calls[0].id, want.call_id)
						testing.expect_value(t, chunk.tool_calls[0].name, want.call_name)
						testing.expect_value(t, chunk.tool_calls[0].arguments, want.call_args)
					}
				}
				chat_chunk_destroy(&chunk)
			}
		}
		done_chunk, done_err := chat_stream_next(&stream)
		testing.expect_value(t, done_err, Error.Eof)
		testing.expect_value(t, len(done_chunk.tool_calls), 0)
		chat_stream_close(&stream)
		chat_stream_close(&stream)
		_, closed_err := chat_stream_next(&stream)
		testing.expect_value(t, closed_err, Error.Closed)
	}
	request := string(server.requests[:])
	testing.expect(t, strings.contains(request, "POST /chat/completions HTTP/1.1"), "stream path")
	testing.expect(t, strings.contains(request, `"stream":true`), "stream flag")
	testing.expect(t, strings.contains(request, `"include_usage":true`), "usage flag")
	testing.expect(t, strings.contains(request, "Accept: text/event-stream"), "sse accept")
}
@(test) test_embeddings_and_models_loopback :: proc (t: ^testing.T) {
	embed_body := `{"object":"list","model":"embed-1","data":[{"object":"embedding","embedding":[0.5,-1.25],"index":0},{"object":"embedding","embedding":[2.0],"index":1}],"usage":{"prompt_tokens":4,"total_tokens":4}}`
	embed_resp := oa_join(t, "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nConnection: close\r\n\r\n", embed_body)
	defer delete(embed_resp, context.allocator)
	eserver, ebase, eth := oa_start_server(t, embed_resp)
	defer oa_stop_server(t, eserver, eth)
	defer delete(ebase, context.allocator)
	eclient := oa_init_client(t, ebase, "/v1/", "", Config{})
	defer client_destroy(&eclient)
	ereq := Embedding_Request{model = "embed-1", inputs = []string{"a", "b"}, encoding_format = "float"}
	eresp, eerr := embeddings_create(&eclient, &ereq)
	testing.expect_value(t, eerr, Error.None)
	if eerr == .None {
		testing.expect_value(t, len(eresp.data), 2)
		if len(eresp.data) == 2 {
			testing.expect_value(t, len(eresp.data[0].embedding), 2)
			testing.expect_value(t, eresp.data[0].embedding[0], f32(0.5))
			testing.expect_value(t, eresp.data[1].index, 1)
		}
		testing.expect_value(t, eresp.usage.total_tokens, i64(4))
		embedding_response_destroy(&eresp)
	}
	erequest := string(eserver.requests[:])
	testing.expect(t, strings.contains(erequest, "POST /v1/embeddings HTTP/1.1"), "embedding path")
	testing.expect(t, !strings.contains(erequest, "Authorization:"), "empty api key omits auth")
	testing.expect(t, strings.contains(erequest, `"input":["a","b"]`), "embedding inputs")
	models_body := `{"object":"list","data":[{"id":"gpt-a","object":"model","created":123,"owned_by":"acme"}]}`
	models_resp := oa_join(t, "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nConnection: close\r\n\r\n", models_body)
	defer delete(models_resp, context.allocator)
	mserver, mbase, mth := oa_start_server(t, models_resp)
	defer oa_stop_server(t, mserver, mth)
	defer delete(mbase, context.allocator)
	mclient := oa_init_client(t, mbase, "/v1", "sk-m", Config{})
	defer client_destroy(&mclient)
	mresp, merr := models_list(&mclient)
	testing.expect_value(t, merr, Error.None)
	if merr == .None {
		testing.expect_value(t, len(mresp.data), 1)
		if len(mresp.data) == 1 {
			testing.expect_value(t, mresp.data[0].id, "gpt-a")
			testing.expect_value(t, mresp.data[0].owned_by, "acme")
			testing.expect_value(t, mresp.data[0].created, i64(123))
		}
		models_response_destroy(&mresp)
	}
	mrequest := string(mserver.requests[:])
	testing.expect(t, strings.contains(mrequest, "GET /v1/models HTTP/1.1"), "models path")
	testing.expect(t, !strings.contains(mrequest, "Content-Type:"), "GET has no content type")
}
@(test) test_files_upload_loopback :: proc (t: ^testing.T) {
	file_body := `{"id":"file-1","object":"file","bytes":7,"created_at":99,"filename":"train.jsonl","purpose":"fine-tune","status":"processed"}`
	response := oa_join(t, "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nConnection: close\r\n\r\n", file_body)
	defer delete(response, context.allocator)
	server, base_url, th := oa_start_server(t, response)
	defer oa_stop_server(t, server, th)
	defer delete(base_url, context.allocator)
	client := oa_init_client(t, base_url, "", "sk-f", Config{})
	defer client_destroy(&client)
	data := transmute([]u8)string("{\"a\":1}")
	file, err := files_upload(&client, "train.jsonl", "fine-tune", data, "application/jsonl")
	testing.expect_value(t, err, Error.None)
	if err == .None {
		testing.expect_value(t, file.id, "file-1")
		testing.expect_value(t, file.filename, "train.jsonl")
		testing.expect_value(t, file.bytes, i64(7))
		file_object_destroy(&file)
	}
	request := string(server.requests[:])
	testing.expect(t, strings.contains(request, "POST /files HTTP/1.1"), "files path")
	testing.expect(t, strings.contains(request, "Content-Type: multipart/form-data; boundary="), "multipart type")
	testing.expect(t, strings.contains(request, "name=\"purpose\""), "purpose part")
	testing.expect(t, strings.contains(request, "fine-tune"), "purpose value")
	testing.expect(t, strings.contains(request, "filename=\"train.jsonl\""), "filename")
	testing.expect(t, strings.contains(request, "{\"a\":1}"), "file payload")
}
@(test) test_api_error_retry_after_and_do_request :: proc (t: ^testing.T) {
	err_json := `{"error":{"message":"rate limited","type":"rate_limit_error","param":"model","code":"rate_limit_exceeded"}}`
	err_resp := oa_join(t, "HTTP/1.1 429 Too Many Requests\r\nContent-Type: application/json\r\nRetry-After: 7\r\nConnection: close\r\n\r\n", err_json)
	defer delete(err_resp, context.allocator)
	server, base_url, th := oa_start_server(t, err_resp)
	defer oa_stop_server(t, server, th)
	defer delete(base_url, context.allocator)
	client := oa_init_client(t, base_url, "/v1", "sk-e", Config{})
	defer client_destroy(&client)
	api_info: Api_Error_Info
	_, err := models_list(&client, &api_info)
	testing.expect_value(t, err, Error.Api_Error)
	testing.expect_value(t, api_info.status, u16(429))
	testing.expect_value(t, api_info.message, "rate limited")
	testing.expect_value(t, api_info.type, "rate_limit_error")
	testing.expect_value(t, api_info.param, "model")
	testing.expect_value(t, api_info.code, "rate_limit_exceeded")
	testing.expect_value(t, api_info.retry_after_sec, i64(7))
	api_error_destroy(&api_info)
	api_error_destroy(&api_info)
	raw_resp := "HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nConnection: close\r\n\r\npong"
	server2, base2, th2 := oa_start_server(t, raw_resp)
	defer oa_stop_server(t, server2, th2)
	defer delete(base2, context.allocator)
	client2 := oa_init_client(t, base2, "/v1", "sk-r", Config{})
	defer client_destroy(&client2)
	body, status, _, derr := do_request(&client2, .POST, "/custom/echo", transmute([]u8)string("ping"), "text/plain")
	testing.expect_value(t, derr, Error.None)
	testing.expect_value(t, status, u16(200))
	testing.expect_value(t, string(body), "pong")
	delete(body, context.allocator)
	raw_req := string(server2.requests[:])
	testing.expect(t, strings.contains(raw_req, "POST /v1/custom/echo HTTP/1.1"), "raw path")
	testing.expect(t, strings.contains(raw_req, "Content-Type: text/plain"), "raw content type")
	testing.expect(t, strings.contains(raw_req, "ping"), "raw body")
	_, _, _, nil_err := do_request(nil, .GET, "/x", nil)
	testing.expect_value(t, nil_err, Error.Invalid_Argument)
}
@(test) test_responses_sync_and_stream_loopback :: proc (t: ^testing.T) {
	resp_body := `{"id":"resp_1","object":"response","status":"completed","model":"gpt-test","created_at":123,"output":[{"type":"message","content":[{"type":"output_text","text":"Hello "},{"type":"output_text","text":"world"}]}],"usage":{"input_tokens":3,"output_tokens":4,"total_tokens":7}}`
	response := oa_join(t, "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nConnection: close\r\n\r\n", resp_body)
	defer delete(response, context.allocator)
	server, base_url, th := oa_start_server(t, response)
	defer oa_stop_server(t, server, th)
	defer delete(base_url, context.allocator)
	client := oa_init_client(t, base_url, "/v1", "sk-rs", Config{})
	defer client_destroy(&client)
	req := Responses_Request{model = "gpt-test", input = "hi"}
	resp, err := responses_create(&client, &req)
	testing.expect_value(t, err, Error.None)
	if err == .None {
		testing.expect_value(t, resp.id, "resp_1")
		testing.expect_value(t, resp.output_text, "Hello world")
		testing.expect_value(t, resp.usage.total_tokens, i64(7))
		responses_response_destroy(&resp)
	}
	request := string(server.requests[:])
	testing.expect(t, strings.contains(request, "POST /v1/responses HTTP/1.1"), "responses path")
	testing.expect(t, strings.contains(request, `"input":"hi"`), "responses input")
	b: strings.Builder
	strings.builder_init(&b, context.allocator)
	defer strings.builder_destroy(&b)
	chunks := []string{
		"data: {\"type\":\"response.output_text.delta\",\"delta\":\"Hi\"}\n\n",
		"data: {\"type\":\"response.completed\",\"response\":{\"id\":\"resp_2\",\"status\":\"completed\",\"output\":[{\"type\":\"message\",\"content\":[{\"type\":\"output_text\",\"text\":\"Hi\"}]}],\"usage\":{\"input_tokens\":1,\"output_tokens\":1,\"total_tokens\":2}}}\n\n",
	}
	oa_chunked_sse(&b, chunks)
	response2 := strings.to_string(b)
	server2, base2, th2 := oa_start_server(t, response2)
	defer oa_stop_server(t, server2, th2)
	defer delete(base2, context.allocator)
	client2 := oa_init_client(t, base2, "/v1", "sk-r2", Config{})
	defer client_destroy(&client2)
	stream, serr := responses_stream(&client2, &req)
	testing.expect_value(t, serr, Error.None)
	if serr == .None {
		delta, derr := responses_stream_next(&stream)
		testing.expect_value(t, derr, Error.None)
		if derr == .None {
			testing.expect_value(t, delta.type, "response.output_text.delta")
			testing.expect_value(t, delta.delta, "Hi")
			responses_chunk_destroy(&delta)
		}
		done, done_err := responses_stream_next(&stream)
		testing.expect_value(t, done_err, Error.None)
		if done_err == .None {
			testing.expect_value(t, done.type, "response.completed")
			testing.expect_value(t, done.has_response, true)
			testing.expect_value(t, done.response.output_text, "Hi")
			testing.expect_value(t, done.response.usage.total_tokens, i64(2))
			responses_chunk_destroy(&done)
		}
		_, eof_err := responses_stream_next(&stream)
		testing.expect_value(t, eof_err, Error.Eof)
		responses_stream_close(&stream)
		responses_stream_close(&stream)
	}
	request2 := string(server2.requests[:])
	testing.expect(t, strings.contains(request2, `"stream":true`), "responses stream flag")
}
