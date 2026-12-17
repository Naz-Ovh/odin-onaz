// Offline codec tests and loopback HTTP/SSE tests for onaz:sdk/gemini.
package gemini

import "base:runtime"
import "core:fmt"
import "core:mem"
import "core:net"
import "core:strings"
import "core:sync"
import "core:testing"
import "core:thread"
import "onaz:encoding/njson"
import "onaz:net/http"

TEST_API_KEY :: "test-secret-key-123"

Test_Server :: struct {
	listen:    net.TCP_Socket,
	bound:     net.Endpoint,
	allocator: runtime.Allocator,
	response:  string,
	request:   [dynamic]u8,
	mu:        sync.Mutex,
	stop:      bool,
	failed:    bool,
}

test_content_length :: proc (head: string) -> int {
	value, ok := test_find_header(head, "Content-Length")
	if !ok { return 0 }
	total := 0
	for i in 0 ..< len(value) {
		b := value[i]
		if b < '0' || b > '9' { return 0 }
		total = total * 10 + int(b - '0')
		if total > 65536 { return 0 }
	}
	return total
}

test_eq_ci :: proc (a, b: string) -> bool {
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

test_find_header :: proc (head, name: string) -> (string, bool) {
	start := 0
	first := true
	for start < len(head) {
		if first {
			if nl := strings.index(head, "\r\n"); nl >= 0 {
				start = nl + 2
			} else {
				return "", false
			}
			first = false
			continue
		}
		line_end := len(head)
		if rel := strings.index(head[start:], "\r\n"); rel >= 0 { line_end = start + rel }
		line := head[start:line_end]
		if colon := strings.index_byte(line, ':'); colon > 0 {
			if test_eq_ci(strings.trim_space(line[:colon]), name) {
				return strings.trim_space(line[colon + 1:]), true
			}
		}
		if line_end == len(head) { break }
		start = line_end + 2
	}
	return "", false
}

test_request_head_end :: proc (req: string) -> int {
	return strings.index(req, "\r\n\r\n")
}

test_request_method_target :: proc (req: string) -> (method, target: string) {
	line_end := strings.index(req, "\r\n")
	if line_end < 0 { return "", "" }
	line := req[:line_end]
	sp1 := strings.index_byte(line, ' ')
	if sp1 < 0 { return "", "" }
	rest := line[sp1 + 1:]
	sp2 := strings.index_byte(rest, ' ')
	if sp2 < 0 { return line[:sp1], rest[:len(rest) - 8] }
	return line[:sp1], rest[:sp2]
}

test_request_body :: proc (req: string) -> string {
	head_end := test_request_head_end(req)
	if head_end < 0 { return "" }
	head := req[:head_end]
	n := test_content_length(head)
	start := head_end + 4
	if start + n > len(req) { return req[start:] }
	return req[start:start + n]
}

test_request_head :: proc (req: string) -> string {
	head_end := test_request_head_end(req)
	if head_end < 0 { return req }
	return req[:head_end]
}

test_send_all :: proc (sock: net.TCP_Socket, data: []u8) -> bool {
	sent := 0
	for sent < len(data) {
		n, err := net.send_tcp(sock, data[sent:])
		if err != nil || n <= 0 { return false }
		sent += n
	}
	return true
}

test_serve_request :: proc (server: ^Test_Server, client: net.TCP_Socket) -> bool {
	buf: [8192]u8
	have := 0
	head_end := -1
	body_len := 0
	for {
		if have >= len(buf) { return false }
		n, rerr := net.recv_tcp(client, buf[have:])
		if rerr != nil || n <= 0 { return false }
		have += n
		if head_end < 0 {
			if idx := strings.index(string(buf[:have]), "\r\n\r\n"); idx >= 0 {
				head_end = idx
				body_len = test_content_length(string(buf[:head_end]))
			}
		}
		if head_end >= 0 && have >= head_end + 4 + body_len { break }
	}
	sync.mutex_lock(&server.mu)
	clear(&server.request)
	if _, aerr := append(&server.request, ..buf[:have]); aerr != nil { server.failed = true }
	response := server.response
	sync.mutex_unlock(&server.mu)
	return test_send_all(client, transmute([]u8)response)
}

test_server_thread :: proc (data: rawptr) {
	server := cast(^Test_Server)data
	for {
		client, _, aerr := net.accept_tcp(server.listen)
		if aerr != nil {
			sync.mutex_lock(&server.mu)
			server.failed = true
			sync.mutex_unlock(&server.mu)
			return
		}
		sync.mutex_lock(&server.mu)
		stopped := server.stop
		sync.mutex_unlock(&server.mu)
		if stopped {
			net.close(client)
			return
		}
		if !test_serve_request(server, client) {
			sync.mutex_lock(&server.mu)
			server.failed = true
			sync.mutex_unlock(&server.mu)
		}
		net.close(client)
	}
}

start_test_server :: proc (t: ^testing.T, response: string) -> (server: ^Test_Server, port: int, th: ^thread.Thread) {
	allocator := context.allocator
	server = new(Test_Server, allocator)
	server.allocator = allocator
	server.response = response
	server.request.allocator = allocator
	listen, lerr := net.listen_tcp(net.Endpoint{address = net.IP4_Address{127, 0, 0, 1}, port = 0})
	if !testing.expect(t, lerr == nil, "listen failed") {
		free(server, allocator)
		return nil, 0, nil
	}
	server.listen = listen
	ep, eperr := net.bound_endpoint(listen)
	if !testing.expect(t, eperr == nil, "bound_endpoint failed") {
		net.close(listen)
		free(server, allocator)
		return nil, 0, nil
	}
	server.bound = ep
	th = thread.create_and_start_with_data(rawptr(server), test_server_thread)
	if !testing.expect(t, th != nil, "server thread failed") {
		net.close(listen)
		free(server, allocator)
		return nil, 0, nil
	}
	return server, int(ep.port), th
}

stop_test_server :: proc (t: ^testing.T, server: ^Test_Server, th: ^thread.Thread) {
	if server == nil || th == nil { return }
	sync.mutex_lock(&server.mu)
	server.stop = true
	sync.mutex_unlock(&server.mu)
	dummy, derr := net.dial_tcp(server.bound)
	if derr == nil { net.close(dummy) }
	thread.join(th)
	thread.destroy(th)
	net.close(server.listen)
	testing.expect(t, !server.failed, "gemini test server failed")
}

free_test_server :: proc (server: ^Test_Server) {
	if server == nil { return }
	allocator := server.allocator
	delete(server.request)
	free(server, allocator)
}

test_response_builder :: proc (status: int, reason, content_type, body: string) -> strings.Builder {
	b := strings.builder_make(context.allocator)
	fmt.sbprintf(&b, "HTTP/1.1 %d %s\r\nContent-Type: %s\r\nContent-Length: %d\r\nConnection: close\r\n\r\n%s",
		status, reason, content_type, len(body), body)
	return b
}

test_append_chunk :: proc (b: ^strings.Builder, chunk: string) {
	fmt.sbprintf(b, "%x\r\n%s\r\n", len(chunk), chunk)
}

make_client :: proc (t: ^testing.T, port: int, base_buf: []u8, client: ^Client) -> bool {
	base := fmt.bprintf(base_buf, "http://127.0.0.1:%d/v1beta", port)
	err := client_init(client, Config{api_key = TEST_API_KEY, base_url = base})
	if !testing.expect_value(t, err, Error.None) { return false }
	return true
}

@(test)
test_encode_generate_request :: proc (t: ^testing.T) {
	req := Generate_Request{
		contents = []Content{{
			role = "user",
			parts = []Part{
				{text = "Hello \"Gemini\"\n"},
				{inline_data = Inline_Data{mime_type = "image/png", data = "aGVsbG8="}},
				{function_call = Function_Call{name = "lookup", args = `{"city":"Oslo"}`}},
			},
		}},
		system_instruction = Content{parts = []Part{{text = "Be brief."}}},
		tools = []Tool{{
			function_declarations = []Function_Declaration{{
				name = "lookup",
				description = "Find weather",
				parameters = `{"type":"object","properties":{"city":{"type":"string"}}}`,
			}},
		}},
		generation_config = Generation_Config{
			temperature = 0.25,
			top_p = 0.9,
			top_k = 40,
			max_output_tokens = 128,
			stop_sequences = []string{"END"},
			response_mime_type = "application/json",
			response_schema = `{"type":"object","properties":{"ok":{"type":"boolean"}}}`,
		},
	}
	body, err := encode_generate_request(req)
	testing.expect_value(t, err, Error.None)
	defer delete(body)

	json_text := string(body)
	testing.expect(t, strings.contains(json_text, `"contents":[{"role":"user","parts":[`))
	testing.expect(t, strings.contains(json_text, `"inlineData":{"mimeType":"image/png","data":"aGVsbG8="}`))
	testing.expect(t, strings.contains(json_text, `"functionCall":{"name":"lookup","args":{"city":"Oslo"}}`))
	testing.expect(t, strings.contains(json_text, `"systemInstruction":{"parts":[{"text":"Be brief."}]}`))
	testing.expect(t, strings.contains(json_text, `"functionDeclarations":[{"name":"lookup","description":"Find weather","parameters":{"type":"object","properties":{"city":{"type":"string"}}}}]`))
	testing.expect(t, strings.contains(json_text, `"temperature":0.25`))
	testing.expect(t, strings.contains(json_text, `"topP":0.9`))
	testing.expect(t, strings.contains(json_text, `"topK":40`))
	testing.expect(t, strings.contains(json_text, `"maxOutputTokens":128`))
	testing.expect(t, strings.contains(json_text, `"stopSequences":["END"]`))
	testing.expect(t, strings.contains(json_text, `"responseMimeType":"application/json"`))
	testing.expect(t, strings.contains(json_text, `"responseSchema":{"type":"object","properties":{"ok":{"type":"boolean"}}}`))

	doc, perr := njson.parse(json_text)
	testing.expect_value(t, perr.code, njson.Error_Code.None)
	defer njson.document_destroy(&doc)
	contents_id, cok := njson.object_get(&doc, doc.root, "contents")
	testing.expect(t, cok)
	arr_id, aok := njson.array_at(&doc, contents_id, 0)
	testing.expect(t, aok)
	parts_id, pok := njson.object_get(&doc, arr_id, "parts")
	testing.expect(t, pok)
	first_part, fp_ok := njson.array_at(&doc, parts_id, 0)
	testing.expect(t, fp_ok)
	text_id, tok := njson.object_get(&doc, first_part, "text")
	testing.expect(t, tok)
	text, _ := njson.node_as_string(&doc, text_id)
	testing.expect_value(t, text, "Hello \"Gemini\"\n")

	bad := Generate_Request{
		contents = []Content{{role = "user", parts = []Part{{text = "x"}}}},
		generation_config = Generation_Config{response_schema = "{bad"},
	}
	bad_body, bad_err := encode_generate_request(bad)
	testing.expect_value(t, bad_err, Error.Invalid_Json)
	testing.expect(t, bad_body == nil)
}

@(test)
test_parse_generate_response :: proc (t: ^testing.T) {
	json_text := `{
		"candidates": [{
			"content": {"role": "model", "parts": [
				{"text": "Hello, world! \"quoted\"\n"},
				{"functionCall": {"name": "get_weather", "args": {"city": "Oslo", "days": 3}}},
				{"functionResponse": {"name": "lookup", "response": {"temp": 21}}}
			]},
			"finishReason": "STOP",
			"index": 0,
			"tokenCount": 12,
			"avgLogprobs": -0.5
		}],
		"usageMetadata": {
			"promptTokenCount": 10,
			"candidatesTokenCount": 7,
			"totalTokenCount": 17,
			"cachedContentTokenCount": 2
		},
		"modelVersion": "gemini-test-001",
		"responseId": "resp-123"
	}`
	resp, err := parse_generate_response(transmute([]u8)json_text)
	testing.expect_value(t, err, Error.None)
	defer generate_response_destroy(&resp)
	testing.expect_value(t, len(resp.candidates), 1)
	testing.expect_value(t, resp.model_version, "gemini-test-001")
	testing.expect_value(t, resp.response_id, "resp-123")
	if len(resp.candidates) == 1 {
		cand := &resp.candidates[0]
		testing.expect_value(t, cand.finish_reason, "STOP")
		idx, iok := cand.index.?
		testing.expect(t, iok && idx == 0)
		ntok, ntok_ok := cand.token_count.?
		testing.expect(t, ntok_ok && ntok == 12)
		lp, lp_ok := cand.avg_logprobs.?
		testing.expect(t, lp_ok && lp == -0.5)
		testing.expect_value(t, cand.content.role, "model")
		testing.expect_value(t, len(cand.content.parts), 3)
		if len(cand.content.parts) == 3 {
			testing.expect_value(t, cand.content.parts[0].text, "Hello, world! \"quoted\"\n")
			fc, fc_ok := cand.content.parts[1].function_call.?
			testing.expect(t, fc_ok)
			testing.expect_value(t, fc.name, "get_weather")
			testing.expect_value(t, fc.args, `{"city": "Oslo", "days": 3}`)
			fr, fr_ok := cand.content.parts[2].function_response.?
			testing.expect(t, fr_ok)
			testing.expect_value(t, fr.name, "lookup")
			testing.expect_value(t, fr.response, `{"temp": 21}`)
		}
	}
	usage, uok := resp.usage_metadata.?
	testing.expect(t, uok)
	if uok {
		testing.expect_value(t, usage.prompt_token_count, 10)
		testing.expect_value(t, usage.candidates_token_count, 7)
		testing.expect_value(t, usage.total_token_count, 17)
		testing.expect_value(t, usage.cached_content_token_count, 2)
	}

	truncated, terr := parse_generate_response(transmute([]u8)string(`{"candidates":[`))
	testing.expect_value(t, terr, Error.Invalid_Json)
	generate_response_destroy(&truncated)
	trailing, trail_err := parse_generate_response(transmute([]u8)string(`{"candidates":[]} junk`))
	testing.expect_value(t, trail_err, Error.Invalid_Json)
	generate_response_destroy(&trailing)
	empty, eerr := parse_generate_response(nil)
	testing.expect_value(t, eerr, Error.Invalid_Json)
	generate_response_destroy(&empty)
}

@(test)
test_codec_tracking_allocator :: proc (t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	old_allocator := context.allocator
	context.allocator = mem.tracking_allocator(&track)
	defer context.allocator = old_allocator

	req := Generate_Request{
		contents = []Content{{role = "user", parts = []Part{{text = "hello"}}}},
		generation_config = Generation_Config{temperature = 0.5, response_mime_type = "application/json"},
	}
	body, err := encode_generate_request(req)
	testing.expect_value(t, err, Error.None)
	parse_body := transmute([]u8)string(`{"candidates":[{"content":{"role":"model","parts":[{"text":"hi"}]},"finishReason":"STOP"}],"usageMetadata":{"totalTokenCount":2}}`)
	resp, perr := parse_generate_response(parse_body)
	testing.expect_value(t, perr, Error.None)
	generate_response_destroy(&resp)
	delete(body)
	testing.expect_value(t, track.current_memory_allocated, i64(0))
	testing.expect_value(t, len(track.allocation_map), 0)
	testing.expect_value(t, len(track.bad_free_array), 0)
}

@(test)
test_generate_content_text_and_auth :: proc (t: ^testing.T) {
	response := `{"candidates":[{"content":{"role":"model","parts":[{"text":"Hello from Gemini"}]},"finishReason":"STOP"}],"usageMetadata":{"promptTokenCount":5,"candidatesTokenCount":3,"totalTokenCount":8}}`
	b := test_response_builder(200, "OK", "application/json", response)
	defer strings.builder_destroy(&b)
	server, port, th := start_test_server(t, strings.to_string(b))
	if server == nil { return }
	defer free_test_server(server)

	client: Client
	base_buf: [160]u8
	if !make_client(t, port, base_buf[:], &client) { return }
	defer client_destroy(&client)
	req := Generate_Request{contents = []Content{{role = "user", parts = []Part{{text = "hi"}}}}}
	resp, err := generate_content(&client, "gemini-pro", req)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, len(resp.candidates), 1)
	if len(resp.candidates) == 1 {
		testing.expect_value(t, resp.candidates[0].content.parts[0].text, "Hello from Gemini")
		testing.expect_value(t, resp.candidates[0].finish_reason, "STOP")
	}
	usage, uok := resp.usage_metadata.?
	testing.expect(t, uok && usage.total_token_count == 8)
	generate_response_destroy(&resp)
	stop_test_server(t, server, th)

	raw_req := string(server.request[:])
	method, target := test_request_method_target(raw_req)
	testing.expect_value(t, method, "POST")
	testing.expect_value(t, target, "/v1beta/models/gemini-pro:generateContent")
	testing.expect(t, !strings.contains(target, TEST_API_KEY))
	testing.expect(t, !strings.contains(target, "key="))
	head := test_request_head(raw_req)
	key, key_ok := test_find_header(head, "x-goog-api-key")
	testing.expect(t, key_ok)
	testing.expect_value(t, key, TEST_API_KEY)
	ct, ct_ok := test_find_header(head, "Content-Type")
	testing.expect(t, ct_ok)
	testing.expect(t, test_eq_ci(ct, "application/json"))
	testing.expect(t, strings.contains(test_request_body(raw_req), `"text":"hi"`))
}

@(test)
test_generate_function_call_and_structured_json :: proc (t: ^testing.T) {
	response := `{"candidates":[{"content":{"role":"model","parts":[{"functionCall":{"name":"lookup","args":{"city":"Oslo"}}}]},"finishReason":"STOP"}],"usageMetadata":{"promptTokenCount":21,"candidatesTokenCount":9,"totalTokenCount":30}}`
	b := test_response_builder(200, "OK", "application/json", response)
	defer strings.builder_destroy(&b)
	server, port, th := start_test_server(t, strings.to_string(b))
	if server == nil { return }
	defer free_test_server(server)

	client: Client
	base_buf: [160]u8
	if !make_client(t, port, base_buf[:], &client) { return }
	defer client_destroy(&client)
	req := Generate_Request{
		contents = []Content{{role = "user", parts = []Part{{text = "weather in Oslo?"}}}},
		tools = []Tool{{
			function_declarations = []Function_Declaration{{
				name = "lookup",
				parameters = `{"type":"object","properties":{"city":{"type":"string"}}}`,
			}},
		}},
		generation_config = Generation_Config{
			response_mime_type = "application/json",
			response_schema = `{"type":"object","properties":{"city":{"type":"string"}}}`,
		},
	}
	resp, err := generate_content(&client, "models/gemini-pro", req)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, len(resp.candidates), 1)
	if len(resp.candidates) == 1 {
		part := resp.candidates[0].content.parts[0]
		fc, ok := part.function_call.?
		testing.expect(t, ok)
		testing.expect_value(t, fc.name, "lookup")
		testing.expect_value(t, fc.args, `{"city":"Oslo"}`)
	}
	usage, uok := resp.usage_metadata.?
	testing.expect(t, uok)
	if uok {
		testing.expect_value(t, usage.prompt_token_count, 21)
		testing.expect_value(t, usage.candidates_token_count, 9)
		testing.expect_value(t, usage.total_token_count, 30)
	}
	generate_response_destroy(&resp)
	stop_test_server(t, server, th)

	raw_req := string(server.request[:])
	_, target := test_request_method_target(raw_req)
	testing.expect_value(t, target, "/v1beta/models/gemini-pro:generateContent")
	body := test_request_body(raw_req)
	testing.expect(t, strings.contains(body, `"functionDeclarations"`))
	testing.expect(t, strings.contains(body, `"parameters":{"type":"object","properties":{"city":{"type":"string"}}}`))
	testing.expect(t, strings.contains(body, `"responseMimeType":"application/json"`))
	testing.expect(t, strings.contains(body, `"responseSchema":{"type":"object","properties":{"city":{"type":"string"}}}`))
}

@(test)
test_stream_generate_content :: proc (t: ^testing.T) {
	ev1 := `data: {"candidates":[{"content":{"role":"model","parts":[{"text":"Hel"}]}}]}` + "\r\n\r\n"
	ev2 := `data: {"candidates":[{"content":{"role":"model","parts":[{"text":"lo"}]}}],"usageMetadata":{"totalTokenCount":4}}` + "\r\n\r\n"
	b := strings.builder_make(context.allocator)
	defer strings.builder_destroy(&b)
	strings.write_string(&b, "HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nTransfer-Encoding: chunked\r\nConnection: close\r\n\r\n")
	test_append_chunk(&b, ev1)
	split := 24
	test_append_chunk(&b, ev2[:split])
	test_append_chunk(&b, ev2[split:])
	strings.write_string(&b, "0\r\n\r\n")
	server, port, th := start_test_server(t, strings.to_string(b))
	if server == nil { return }
	defer free_test_server(server)

	client: Client
	base_buf: [160]u8
	if !make_client(t, port, base_buf[:], &client) { return }
	defer client_destroy(&client)
	req := Generate_Request{contents = []Content{{role = "user", parts = []Part{{text = "stream"}}}}}
	stream, serr := stream_generate_content(&client, "gemini-stream", req)
	testing.expect_value(t, serr, Error.None)
	testing.expect_value(t, stream.status, u16(200))
	text_buf: [64]u8
	text_len := 0
	total_tokens := 0
	stream_count := 0
	for {
		resp, err := stream_next(&stream)
		if err == Error.Eof { break }
		testing.expect_value(t, err, Error.None)
		stream_count += 1
		if len(resp.candidates) > 0 {
			for part in resp.candidates[0].content.parts {
				n := min(len(part.text), len(text_buf) - text_len)
				copy(text_buf[text_len:text_len + n], part.text[:n])
				text_len += n
			}
		}
		if usage, ok := resp.usage_metadata.?; ok { total_tokens = usage.total_token_count }
		generate_response_destroy(&resp)
	}
	testing.expect_value(t, stream_count, 2)
	testing.expect_value(t, string(text_buf[:text_len]), "Hello")
	testing.expect_value(t, total_tokens, 4)
	stream_close(&stream)
	stream_close(&stream)
	_, closed_err := stream_next(&stream)
	testing.expect_value(t, closed_err, Error.Closed)
	stop_test_server(t, server, th)

	raw_req := string(server.request[:])
	method, target := test_request_method_target(raw_req)
	testing.expect_value(t, method, "POST")
	testing.expect_value(t, target, "/v1beta/models/gemini-stream:streamGenerateContent?alt=sse")
	testing.expect(t, !strings.contains(target, TEST_API_KEY))
	testing.expect(t, !strings.contains(target, "key="))
	head := test_request_head(raw_req)
	key, key_ok := test_find_header(head, "x-goog-api-key")
	testing.expect(t, key_ok && key == TEST_API_KEY)
}

@(test)
test_embed_content :: proc (t: ^testing.T) {
	response := `{"embedding":{"values":[0.1,-0.2,0.3]}}`
	b := test_response_builder(200, "OK", "application/json", response)
	defer strings.builder_destroy(&b)
	server, port, th := start_test_server(t, strings.to_string(b))
	if server == nil { return }
	defer free_test_server(server)

	client: Client
	base_buf: [160]u8
	if !make_client(t, port, base_buf[:], &client) { return }
	defer client_destroy(&client)
	req := Embed_Request{
		content = Content{parts = []Part{{text = "embed me"}}},
		task_type = "RETRIEVAL_DOCUMENT",
		output_dimensionality = 3,
	}
	resp, err := embed_content(&client, "text-embedding-004", req)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, len(resp.values), 3)
	if len(resp.values) == 3 {
		testing.expect(t, abs(resp.values[0] - 0.1) < 1e-9)
		testing.expect(t, abs(resp.values[1] + 0.2) < 1e-9)
		testing.expect(t, abs(resp.values[2] - 0.3) < 1e-9)
	}
	embed_response_destroy(&resp)
	stop_test_server(t, server, th)

	raw_req := string(server.request[:])
	method, target := test_request_method_target(raw_req)
	testing.expect_value(t, method, "POST")
	testing.expect_value(t, target, "/v1beta/models/text-embedding-004:embedContent")
	body := test_request_body(raw_req)
	testing.expect(t, strings.contains(body, `"model":"models/text-embedding-004"`))
	testing.expect(t, strings.contains(body, `"text":"embed me"`))
	testing.expect(t, strings.contains(body, `"taskType":"RETRIEVAL_DOCUMENT"`))
	testing.expect(t, strings.contains(body, `"outputDimensionality":3`))
}

@(test)
test_list_models :: proc (t: ^testing.T) {
	response := `{"models":[{"name":"models/gemini-2.0-flash","displayName":"Gemini 2.0 Flash","description":"Fast","version":"001","inputTokenLimit":1048576,"outputTokenLimit":8192,"supportedGenerationMethods":["generateContent","streamGenerateContent"]},{"name":"models/text-embedding-004","displayName":"Embedding"}],"nextPageToken":"next-tok"}`
	b := test_response_builder(200, "OK", "application/json", response)
	defer strings.builder_destroy(&b)
	server, port, th := start_test_server(t, strings.to_string(b))
	if server == nil { return }
	defer free_test_server(server)

	client: Client
	base_buf: [160]u8
	if !make_client(t, port, base_buf[:], &client) { return }
	defer client_destroy(&client)
	resp, err := list_models(&client, 2, "tok en&x")
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, len(resp.models), 2)
	testing.expect_value(t, resp.next_page_token, "next-tok")
	if len(resp.models) == 2 {
		m := &resp.models[0]
		testing.expect_value(t, m.name, "models/gemini-2.0-flash")
		testing.expect_value(t, m.display_name, "Gemini 2.0 Flash")
		testing.expect_value(t, m.description, "Fast")
		testing.expect_value(t, m.version, "001")
		testing.expect_value(t, m.input_token_limit, 1048576)
		testing.expect_value(t, m.output_token_limit, 8192)
		testing.expect_value(t, len(m.supported_generation_methods), 2)
		if len(m.supported_generation_methods) == 2 {
			testing.expect_value(t, m.supported_generation_methods[0], "generateContent")
			testing.expect_value(t, m.supported_generation_methods[1], "streamGenerateContent")
		}
		testing.expect_value(t, resp.models[1].name, "models/text-embedding-004")
	}
	list_models_response_destroy(&resp)
	stop_test_server(t, server, th)

	raw_req := string(server.request[:])
	method, target := test_request_method_target(raw_req)
	testing.expect_value(t, method, "GET")
	testing.expect_value(t, target, "/v1beta/models?pageSize=2&pageToken=tok%20en%26x")
	head := test_request_head(raw_req)
	key, key_ok := test_find_header(head, "x-goog-api-key")
	testing.expect(t, key_ok && key == TEST_API_KEY)
}

@(test)
test_api_error_and_do_request :: proc (t: ^testing.T) {
	err_body := `{"error":{"code":400,"message":"API key not valid. Please pass a valid API key.","status":"INVALID_ARGUMENT"}}`
	eb := test_response_builder(400, "Bad Request", "application/json", err_body)
	defer strings.builder_destroy(&eb)
	server, port, th := start_test_server(t, strings.to_string(eb))
	if server == nil { return }
	defer free_test_server(server)

	client: Client
	base_buf: [160]u8
	if !make_client(t, port, base_buf[:], &client) { return }
	defer client_destroy(&client)
	req := Generate_Request{contents = []Content{{role = "user", parts = []Part{{text = "bad"}}}}}
	info: Api_Error_Info
	resp, err := generate_content(&client, "gemini-pro", req, &info)
	testing.expect_value(t, err, Error.Api_Error)
	testing.expect_value(t, len(resp.candidates), 0)
	testing.expect_value(t, info.code, 400)
	testing.expect_value(t, info.message, "API key not valid. Please pass a valid API key.")
	testing.expect_value(t, info.status, "INVALID_ARGUMENT")
	testing.expect_value(t, info.http_status, u16(400))
	api_error_destroy(&info)
	generate_response_destroy(&resp)
	stop_test_server(t, server, th)
	raw_req := string(server.request[:])
	_, target := test_request_method_target(raw_req)
	testing.expect(t, !strings.contains(target, TEST_API_KEY))
	testing.expect(t, !strings.contains(target, "key="))

	rb := test_response_builder(200, "OK", "application/json", `{"raw":true}`)
	defer strings.builder_destroy(&rb)
	server2, port2, th2 := start_test_server(t, strings.to_string(rb))
	if server2 == nil { return }
	defer free_test_server(server2)
	client2: Client
	base_buf2: [160]u8
	if !make_client(t, port2, base_buf2[:], &client2) { return }
	defer client_destroy(&client2)
	raw, rerr := do_request(&client2, .GET, "/models/custom", "alpha=1&beta=2", nil,
		[]http.Header{{name = "X-Client", value = "w"}})
	testing.expect_value(t, rerr, Error.None)
	testing.expect_value(t, raw.status, u16(200))
	testing.expect_value(t, string(raw.body), `{"raw":true}`)
	found_ct := false
	for h in raw.headers {
		if http.eq_ignore_case(h.name, "Content-Type") && h.value == "application/json" { found_ct = true }
	}
	testing.expect(t, found_ct)
	raw_response_destroy(&raw)
	stop_test_server(t, server2, th2)
	raw_req2 := string(server2.request[:])
	_, target2 := test_request_method_target(raw_req2)
	testing.expect_value(t, target2, "/v1beta/models/custom?alpha=1&beta=2")
	head2 := test_request_head(raw_req2)
	key2, key2_ok := test_find_header(head2, "x-goog-api-key")
	testing.expect(t, key2_ok && key2 == TEST_API_KEY)
	client_h, client_h_ok := test_find_header(head2, "X-Client")
	testing.expect(t, client_h_ok && client_h == "w")
}
