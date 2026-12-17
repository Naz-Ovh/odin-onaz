// Offline codec, leak and loopback HTTP/SSE tests for onaz:sdk/anthropic.
package anthropic
import "base:runtime"
import "core:fmt"
import "core:mem"
import "core:net"
import "core:strings"
import "core:sync"
import "core:testing"
import "core:thread"
SYNC_RESPONSE :: `{"id":"msg_1","type":"message","role":"assistant","model":"claude-test","content":[{"type":"text","text":"Hello world"},{"type":"tool_use","id":"toolu_1","name":"get_weather","input":{"city":"Oslo"}}],"stop_reason":"tool_use","stop_sequence":null,"usage":{"input_tokens":25,"output_tokens":15,"cache_creation_input_tokens":3,"cache_read_input_tokens":5}}`
MODELS_RESPONSE :: `{"data":[{"type":"model","id":"claude-test-model","display_name":"Claude Test","created_at":"2026-01-01T00:00:00Z"}],"has_more":false,"first_id":"claude-test-model","last_id":"claude-test-model"}`
SSE_RESPONSE :: `event: message_start
data: {"type":"message_start","message":{"id":"msg_s","type":"message","role":"assistant","content":[],"model":"claude-test","stop_reason":null,"stop_sequence":null,"usage":{"input_tokens":10,"output_tokens":1}}}

event: content_block_start
data: {"type":"content_block_start","index":0,"content_block":{"type":"text","text":""}}

event: ping
data: {"type":"ping"}

event: content_block_delta
data: {"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"Hello"}}

event: content_block_stop
data: {"type":"content_block_stop","index":0}

event: content_block_start
data: {"type":"content_block_start","index":1,"content_block":{"type":"tool_use","id":"toolu_1","name":"get_weather","input":{}}}

event: content_block_delta
data: {"type":"content_block_delta","index":1,"delta":{"type":"input_json_delta","partial_json":"{\"city\":\"Oslo\"}"}}

event: content_block_stop
data: {"type":"content_block_stop","index":1}

event: content_block_start
data: {"type":"content_block_start","index":2,"content_block":{"type":"thinking","thinking":""}}

event: content_block_delta
data: {"type":"content_block_delta","index":2,"delta":{"type":"thinking_delta","thinking":"Plan"}}

event: content_block_stop
data: {"type":"content_block_stop","index":2}

event: message_delta
data: {"type":"message_delta","delta":{"stop_reason":"tool_use","stop_sequence":null},"usage":{"output_tokens":15}}

event: message_stop
data: {"type":"message_stop"}

`
Captured_Request :: struct {
	method_buf:  [16]u8,
	method_len:  int,
	path_buf:    [256]u8,
	path_len:    int,
	headers_buf: [4096]u8,
	headers_len: int,
	body_buf:    [4096]u8,
	body_len:    int,
}
Test_Response :: struct {
	status:  int,
	reason:  string,
	headers: string,
	body:    string,
}
Test_Server :: struct {
	listen:        net.TCP_Socket,
	bound:         net.Endpoint,
	allocator:     runtime.Allocator,
	mu:            sync.Mutex,
	stop:          bool,
	failed:        bool,
	requests:      [16]Captured_Request,
	request_count: int,
}
copy_field :: proc(dst: []u8, dst_len: ^int, src: string) {
	n := min(len(src), len(dst))
	copy(dst[:n], transmute([]u8)src[:n])
	dst_len^ = n
}
field_text :: proc(buf: []u8, length: int) -> string {
	return string(buf[:length])
}
test_send_all :: proc(sock: net.TCP_Socket, data: []u8) -> bool {
	sent := 0
	for sent < len(data) {
		n, err := net.send_tcp(sock, data[sent:])
		if err != nil || n <= 0 { return false }
		sent += n
	}
	return true
}
test_header_value :: proc(head: string, name: string) -> (value: string, ok: bool) {
	start := 0
	for start < len(head) {
		line_end := len(head)
		if rel := strings.index(head[start:], "\r\n"); rel >= 0 { line_end = start + rel }
		line := head[start:line_end]
		if colon := strings.index_byte(line, ':'); colon > 0 {
			if strings.equal_fold(strings.trim_space(line[:colon]), name) { return strings.trim_space(line[colon + 1:]), true }
		}
		if line_end == len(head) { break }
		start = line_end + 2
	}
	return "", false
}
test_send_response :: proc(sock: net.TCP_Socket, resp: Test_Response) {
	head_buf: [1024]u8
	head := fmt.bprintf(head_buf[:], "HTTP/1.1 %d %s\r\nContent-Length: %d\r\nConnection: close\r\n%s\r\n",
		resp.status, resp.reason, len(resp.body), resp.headers)
	if !test_send_all(sock, transmute([]u8)head) { return }
	if len(resp.body) > 0 { _ = test_send_all(sock, transmute([]u8)resp.body) }
}
test_dispatch :: proc(method, path, body: string) -> Test_Response {
	if method == "GET" && strings.has_prefix(path, "/v1/models") {
		return Test_Response{200, "OK", "Content-Type: application/json\r\n", MODELS_RESPONSE}
	}
	if method == "POST" && path == "/v1/messages/count_tokens" {
		return Test_Response{200, "OK", "Content-Type: application/json\r\n", `{"input_tokens":42}`}
	}
	if method == "POST" && path == "/v1/messages" {
		if strings.contains(body, `"model":"bad-model"`) {
			return Test_Response{400, "Bad Request", "Content-Type: application/json\r\nrequest-id: req_err_1\r\nretry-after: 7\r\n", `{"type":"error","error":{"type":"rate_limit_error","message":"Rate limited slow down"}}`}
		}
		if strings.contains(body, `"stream":true`) {
			return Test_Response{200, "OK", "Content-Type: text/event-stream\r\n", SSE_RESPONSE}
		}
		return Test_Response{200, "OK", "Content-Type: application/json\r\n", SYNC_RESPONSE}
	}
	if method == "GET" && path == "/raw" {
		return Test_Response{200, "OK", "Content-Type: text/plain\r\nX-Raw: yes\r\n", "raw-ok"}
	}
	return Test_Response{404, "Not Found", "Content-Type: text/plain\r\n", "missing"}
}
test_serve_client :: proc(server: ^Test_Server, sock: net.TCP_Socket) {
	defer net.close(sock)
	buf: [16384]u8
	have := 0
	head_end := -1
	body_len := 0
	for {
		if have >= len(buf) { return }
		n, rerr := net.recv_tcp(sock, buf[have:])
		if rerr != nil || n <= 0 { return }
		have += n
		if head_end < 0 {
			if idx := strings.index(string(buf[:have]), "\r\n\r\n"); idx >= 0 {
				head_end = idx
				if cl, ok := test_header_value(string(buf[:head_end]), "Content-Length"); ok {
					for c in transmute([]u8)cl { if c >= '0' && c <= '9' { body_len = body_len * 10 + int(c - '0') } }
				}
			}
		}
		if head_end >= 0 && have >= head_end + 4 + body_len { break }
	}
	head := string(buf[:head_end])
	line_end := strings.index(head, "\r\n")
	if line_end < 0 { return }
	req_line := head[:line_end]
	space1 := strings.index_byte(req_line, ' ')
	if space1 < 0 { return }
	method := req_line[:space1]
	rest := req_line[space1 + 1:]
	space2 := strings.index_byte(rest, ' ')
	if space2 < 0 { return }
	path := rest[:space2]
	body := string(buf[head_end + 4:head_end + 4 + body_len])
	sync.mutex_lock(&server.mu)
	resp := test_dispatch(method, path, body)
	if server.request_count < len(server.requests) {
		slot := &server.requests[server.request_count]
		server.request_count += 1
		copy_field(slot.method_buf[:], &slot.method_len, method)
		copy_field(slot.path_buf[:], &slot.path_len, path)
		copy_field(slot.headers_buf[:], &slot.headers_len, head)
		copy_field(slot.body_buf[:], &slot.body_len, body)
	}
	sync.mutex_unlock(&server.mu)
	test_send_response(sock, resp)
}
test_server_thread :: proc(data: rawptr) {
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
		test_serve_client(server, client)
	}
}
start_test_server :: proc(t: ^testing.T, allocator: runtime.Allocator) -> (server: ^Test_Server, port: int, th: ^thread.Thread, ok: bool) {
	server = new(Test_Server, allocator)
	server.allocator = allocator
	listen, lerr := net.listen_tcp(net.Endpoint{address = net.IP4_Loopback, port = 0})
	if !testing.expect(t, lerr == nil, "anthropic test listen failed") {
		free(server, allocator)
		return
	}
	server.listen = listen
	bound, berr := net.bound_endpoint(listen)
	if !testing.expect(t, berr == nil, "anthropic test bound failed") {
		net.close(listen)
		free(server, allocator)
		return
	}
	server.bound = bound
	th = thread.create_and_start_with_data(cast(rawptr)server, test_server_thread)
	if !testing.expect(t, th != nil, "anthropic test thread failed") {
		net.close(listen)
		free(server, allocator)
		return
	}
	return server, int(bound.port), th, true
}
stop_test_server :: proc(t: ^testing.T, server: ^Test_Server, th: ^thread.Thread) {
	sync.mutex_lock(&server.mu)
	server.stop = true
	sync.mutex_unlock(&server.mu)
	dummy, derr := net.dial_tcp(server.bound)
	if derr == nil { net.close(dummy) }
	thread.join(th)
	thread.destroy(th)
	net.close(server.listen)
	testing.expect(t, !server.failed, "anthropic test server failed")
	free(server, server.allocator)
}
@(private)
test_request_data: Message_Request = Message_Request{
	model = "claude-test", max_tokens = 256, system = "Be brief",
	messages = []Message{
		{role = "user", content = "Hi \"there\""},
		{role = "assistant", blocks = []Content_Block{{type = "tool_use", id = "toolu_1", name = "get_weather", input_json = `{"city":"Oslo"}`}}},
		{role = "user", blocks = []Content_Block{
			{type = "tool_result", tool_use_id = "toolu_1", content = "sunny", is_error = true},
			{type = "text", text = "Thanks", cache_control = CACHE_EPHEMERAL},
		}},
	},
	tools = []Tool_Def{{name = "get_weather", description = "weather", input_schema = `{"type":"object","properties":{"city":{"type":"string"}}}`, cache_control = CACHE_EPHEMERAL}},
	tool_choice = Tool_Choice{type = "auto"}, temperature = 0.5, top_p = 0.9, top_k = 5,
	stop_sequences = []string{"STOP"},
}
@(test) test_offline_codec_and_leaks :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	alloc := mem.tracking_allocator(&track)
	check_offline_encode(t, alloc)
	check_offline_response(t, alloc)
	check_offline_events(t, alloc)
	testing.expect_value(t, track.current_memory_allocated, i64(0))
	testing.expect_value(t, len(track.bad_free_array), 0)
}
@(private)
check_offline_encode :: proc(t: ^testing.T, alloc: runtime.Allocator) {
	req := test_request_data
	body, err := encode_message_request(&req, alloc)
	testing.expect_value(t, err, Error.None)
	encoded := string(body)
	for needle in ([]string{`"model":"claude-test"`, `"max_tokens":256`, `"system":"Be brief"`, `Hi \"there\"`, `"type":"tool_use"`, `"input":{"city":"Oslo"}`, `"type":"tool_result"`, `"is_error":true`, `"cache_control":{"type":"ephemeral"}`, `"input_schema":{"type":"object","properties":{"city":{"type":"string"}}}`, `"tool_choice":{"type":"auto"}`, `"temperature":0.5`, `"stop_sequences":["STOP"]`}) {
		testing.expect(t, strings.contains(encoded, needle), needle)
	}
	testing.expect(t, !strings.contains(encoded, `"stream":true`))
	runtime.delete(body, alloc)
	stream_body, serr := encode_stream_request(&req, alloc)
	testing.expect_value(t, serr, Error.None)
	testing.expect(t, strings.contains(string(stream_body), `"stream":true`))
	runtime.delete(stream_body, alloc)
	ct_body, cerr := encode_count_tokens_request(&req, alloc)
	testing.expect_value(t, cerr, Error.None)
	testing.expect(t, !strings.contains(string(ct_body), `"max_tokens"`))
	runtime.delete(ct_body, alloc)
	bad := req
	bad.max_tokens = 0
	_, e1 := encode_message_request(&bad, alloc)
	testing.expect_value(t, e1, Error.Invalid_Argument)
	bad = req
	bad.model = ""
	_, e2 := encode_message_request(&bad, alloc)
	testing.expect_value(t, e2, Error.Invalid_Argument)
	bad = req
	bad.messages = nil
	_, e3 := encode_message_request(&bad, alloc)
	testing.expect_value(t, e3, Error.Invalid_Argument)
	_, e4 := encode_message_request(nil, alloc)
	testing.expect_value(t, e4, Error.Invalid_Argument)
}
@(private)
check_offline_response :: proc(t: ^testing.T, alloc: runtime.Allocator) {
	resp, perr := parse_message_response(transmute([]u8)string(SYNC_RESPONSE), alloc)
	testing.expect_value(t, perr, Error.None)
	testing.expect_value(t, resp.id, "msg_1")
	testing.expect_value(t, resp.model, "claude-test")
	testing.expect_value(t, resp.stop_reason, "tool_use")
	testing.expect_value(t, len(resp.content), 2)
	if len(resp.content) == 2 {
		testing.expect_value(t, resp.content[0].type, "text")
		testing.expect_value(t, resp.content[0].text, "Hello world")
		testing.expect_value(t, resp.content[1].type, "tool_use")
		testing.expect_value(t, resp.content[1].id, "toolu_1")
		testing.expect_value(t, resp.content[1].name, "get_weather")
		testing.expect_value(t, resp.content[1].input_json, `{"city":"Oslo"}`)
	}
	testing.expect_value(t, resp.usage.input_tokens, i64(25))
	testing.expect_value(t, resp.usage.output_tokens, i64(15))
	testing.expect_value(t, resp.usage.cache_creation_input_tokens, i64(3))
	testing.expect_value(t, resp.usage.cache_read_input_tokens, i64(5))
	testing.expect(t, resp.has_usage)
	message_response_destroy(&resp)
	testing.expect_value(t, resp.id, "")
	_, jerr := parse_message_response(transmute([]u8)string(`{"id":`), alloc)
	testing.expect_value(t, jerr, Error.Invalid_Json)
}
@(private)
check_offline_events :: proc(t: ^testing.T, alloc: runtime.Allocator) {
	event_cases := []struct {
		data: string,
		kind: Stream_Event_Kind,
	}{
		{`{"type":"message_start","message":{"id":"msg_s","type":"message","role":"assistant","content":[],"model":"claude-test","usage":{"input_tokens":10,"output_tokens":1}}}`, .Message_Start},
		{`{"type":"content_block_start","index":1,"content_block":{"type":"tool_use","id":"toolu_1","name":"get_weather","input":{}}}`, .Content_Block_Start},
		{`{"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"Hel\nlo"}}`, .Content_Block_Delta},
		{`{"type":"content_block_delta","index":1,"delta":{"type":"input_json_delta","partial_json":"{\"city\":\"Oslo\"}"}}`, .Content_Block_Delta},
		{`{"type":"content_block_delta","index":2,"delta":{"type":"thinking_delta","thinking":"Plan"}}`, .Content_Block_Delta},
		{`{"type":"content_block_stop","index":0}`, .Content_Block_Stop},
		{`{"type":"message_delta","delta":{"stop_reason":"tool_use","stop_sequence":null},"usage":{"output_tokens":15}}`, .Message_Delta},
		{`{"type":"message_stop"}`, .Message_Stop},
		{`{"type":"ping"}`, .Ping},
		{`{"type":"error","error":{"type":"overloaded_error","message":"Overloaded"}}`, .Error},
		{`{"type":"mystery","x":1}`, .Unknown},
	}
	seen := 0
	for c in event_cases {
		ev, everr := parse_stream_event(transmute([]u8)c.data, alloc)
		testing.expect_value(t, everr, Error.None)
		testing.expect_value(t, ev.kind, c.kind)
		switch ev.kind {
		case .Message_Start:
			testing.expect_value(t, ev.message.id, "msg_s")
			testing.expect_value(t, ev.message.usage.input_tokens, i64(10))
		case .Content_Block_Start:
			testing.expect_value(t, ev.index, 1)
			testing.expect_value(t, ev.content_block.type, "tool_use")
			testing.expect_value(t, ev.content_block.input_json, "{}")
		case .Content_Block_Delta:
			switch ev.delta_type {
			case "text_delta":
				testing.expect_value(t, ev.text, "Hel\nlo")
				seen |= 1
			case "input_json_delta":
				testing.expect_value(t, ev.partial_json, `{"city":"Oslo"}`)
				seen |= 2
			case "thinking_delta":
				testing.expect_value(t, ev.thinking, "Plan")
				seen |= 4
			}
		case .Content_Block_Stop:
			testing.expect_value(t, ev.index, 0)
		case .Message_Delta:
			testing.expect_value(t, ev.stop_reason, "tool_use")
			testing.expect_value(t, ev.usage.output_tokens, i64(15))
			testing.expect(t, ev.has_usage)
		case .Error:
			testing.expect(t, ev.has_api_error)
			testing.expect_value(t, ev.api_error.type, "overloaded_error")
			testing.expect_value(t, ev.api_error.message, "Overloaded")
		case .Message_Stop, .Ping, .Unknown:
		}
		stream_event_destroy(&ev)
	}
	testing.expect_value(t, seen, 7)
	_, everr := parse_stream_event(transmute([]u8)string(`{"type":"ping"`), alloc)
	testing.expect_value(t, everr, Error.Invalid_Json)
}
@(private)
check_loopback_sync :: proc(t: ^testing.T, client: ^Client, server: ^Test_Server, alloc: runtime.Allocator) {
	req := test_request_data
	resp, cerr := messages_create(client, &req, nil, alloc)
	testing.expect_value(t, cerr, Error.None)
	testing.expect_value(t, resp.id, "msg_1")
	testing.expect_value(t, len(resp.content), 2)
	if len(resp.content) == 2 {
		testing.expect_value(t, resp.content[0].text, "Hello world")
		testing.expect_value(t, resp.content[1].input_json, `{"city":"Oslo"}`)
	}
	testing.expect_value(t, resp.usage.input_tokens, i64(25))
	message_response_destroy(&resp)
	testing.expect(t, server.request_count >= 1)
	req0 := &server.requests[0]
	testing.expect_value(t, field_text(req0.method_buf[:], req0.method_len), "POST")
	testing.expect_value(t, field_text(req0.path_buf[:], req0.path_len), "/v1/messages")
	head0 := field_text(req0.headers_buf[:], req0.headers_len)
	for needle in ([]string{"x-api-key: secret-key", "anthropic-version: 2023-06-01", "anthropic-beta: prompt-caching-2024-07-31", "Content-Type: application/json"}) {
		testing.expect(t, strings.contains(head0, needle), needle)
	}
	body0 := field_text(req0.body_buf[:], req0.body_len)
	for needle in ([]string{`"cache_control"`, `"tool_result"`, `"tool_use"`, `"max_tokens":256`}) { testing.expect(t, strings.contains(body0, needle), needle) }
	testing.expect(t, !strings.contains(body0, `"stream":true`))
	bad_req := req
	bad_req.model = "bad-model"
	err_info: Api_Error_Info
	_, aerr := messages_create(client, &bad_req, &err_info, alloc)
	testing.expect_value(t, aerr, Error.Api_Error)
	testing.expect_value(t, err_info.status, u16(400))
	testing.expect_value(t, err_info.type, "rate_limit_error")
	testing.expect_value(t, err_info.message, "Rate limited slow down")
	testing.expect_value(t, err_info.request_id, "req_err_1")
	testing.expect_value(t, err_info.retry_after_sec, i64(7))
	testing.expect(t, !strings.contains(err_info.message, "secret-key"))
	api_error_destroy(&err_info)
}
@(private)
check_loopback_endpoints :: proc(t: ^testing.T, client: ^Client, server: ^Test_Server, alloc: runtime.Allocator) {
	req := test_request_data
	tokens, terr := messages_count_tokens(client, &req, nil, alloc)
	testing.expect_value(t, terr, Error.None)
	testing.expect_value(t, tokens, i64(42))
	ct_req := &server.requests[server.request_count - 1]
	ct_body := field_text(ct_req.body_buf[:], ct_req.body_len)
	testing.expect(t, strings.contains(ct_body, `"model":"claude-test"`))
	testing.expect(t, !strings.contains(ct_body, `"max_tokens"`))
	models, merr := list_models(client, List_Models_Params{limit = 5, after_id = "m1"}, nil, alloc)
	testing.expect_value(t, merr, Error.None)
	testing.expect_value(t, len(models.data), 1)
	if len(models.data) == 1 {
		testing.expect_value(t, models.data[0].id, "claude-test-model")
		testing.expect_value(t, models.data[0].display_name, "Claude Test")
	}
	testing.expect_value(t, models.first_id, "claude-test-model")
	models_response_destroy(&models)
	ml_req := &server.requests[server.request_count - 1]
	testing.expect_value(t, field_text(ml_req.path_buf[:], ml_req.path_len), "/v1/models?limit=5&after_id=m1")
	raw, rerr := do_request(client, .GET, "/raw", nil, nil, nil, alloc)
	testing.expect_value(t, rerr, Error.None)
	testing.expect_value(t, raw.status, u16(200))
	testing.expect_value(t, string(raw.body), "raw-ok")
	raw_headers, _ := find_header_value(raw.headers, "X-Raw")
	testing.expect_value(t, raw_headers, "yes")
	raw_response_destroy(&raw)
}
@(private)
check_loopback_stream :: proc(t: ^testing.T, client: ^Client, server: ^Test_Server, alloc: runtime.Allocator) {
	req := test_request_data
	stream, serr := messages_stream(client, &req, nil, alloc)
	testing.expect_value(t, serr, Error.None)
	want_kinds := []Stream_Event_Kind{
		.Message_Start, .Content_Block_Start, .Ping, .Content_Block_Delta, .Content_Block_Stop,
		.Content_Block_Start, .Content_Block_Delta, .Content_Block_Stop,
		.Content_Block_Start, .Content_Block_Delta, .Content_Block_Stop,
		.Message_Delta, .Message_Stop,
	}
	got_deltas, seen := 0, 0
	for want in want_kinds {
		ev: Stream_Event
		got, nerr := stream_next(&stream, &ev)
		testing.expect_value(t, nerr, Error.None)
		testing.expect(t, got)
		testing.expect_value(t, ev.kind, want)
		switch ev.kind {
		case .Message_Start:
			testing.expect_value(t, ev.message.id, "msg_s")
			testing.expect_value(t, ev.message.usage.input_tokens, i64(10))
		case .Content_Block_Start:
			testing.expect(t, len(ev.content_block.type) > 0)
		case .Content_Block_Delta:
			got_deltas += 1
			switch ev.delta_type {
			case "text_delta":
				testing.expect_value(t, ev.text, "Hello")
				seen |= 1
			case "input_json_delta":
				testing.expect_value(t, ev.partial_json, `{"city":"Oslo"}`)
				seen |= 2
			case "thinking_delta":
				testing.expect_value(t, ev.thinking, "Plan")
				seen |= 4
			}
		case .Message_Delta:
			testing.expect_value(t, ev.stop_reason, "tool_use")
			testing.expect_value(t, ev.usage.output_tokens, i64(15))
		case .Content_Block_Stop, .Message_Stop, .Ping, .Error, .Unknown:
		}
		stream_event_destroy(&ev)
	}
	testing.expect_value(t, got_deltas, 3)
	testing.expect_value(t, seen, 7)
	ev_end: Stream_Event
	got_end, end_err := stream_next(&stream, &ev_end)
	testing.expect(t, !got_end)
	testing.expect_value(t, end_err, Error.Eof)
	stream_close(&stream)
	got_closed, closed_err := stream_next(&stream, &ev_end)
	testing.expect(t, !got_closed)
	testing.expect_value(t, closed_err, Error.Closed)
	testing.expect_value(t, stream.status, u16(0))
	stream_close(&stream)
	stream_req := &server.requests[server.request_count - 1]
	stream_head := field_text(stream_req.headers_buf[:], stream_req.headers_len)
	testing.expect(t, strings.contains(stream_head, "Accept: text/event-stream"))
	testing.expect(t, strings.contains(field_text(stream_req.body_buf[:], stream_req.body_len), `"stream":true`))
	bad_req := req
	bad_req.model = "bad-model"
	stream_err_info: Api_Error_Info
	bad_stream, bserr := messages_stream(client, &bad_req, &stream_err_info, alloc)
	testing.expect_value(t, bserr, Error.Api_Error)
	testing.expect_value(t, stream_err_info.type, "rate_limit_error")
	testing.expect_value(t, stream_err_info.request_id, "req_err_1")
	api_error_destroy(&stream_err_info)
	stream_close(&bad_stream)
}
@(test) test_loopback_messages_stream_and_errors :: proc(t: ^testing.T) {
	base_alloc := context.allocator
	server, port, th, ok := start_test_server(t, base_alloc)
	if !ok { return }
	defer stop_test_server(t, server, th)
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, base_alloc)
	defer mem.tracking_allocator_destroy(&track)
	alloc := mem.tracking_allocator(&track)
	endpoint_buf: [128]u8
	endpoint := fmt.bprintf(endpoint_buf[:], "http://127.0.0.1:%d", port)
	client: Client
	init_err := client_init(&client, Config{
		api_key = "secret-key",
		base_url = endpoint,
		beta = "prompt-caching-2024-07-31",
	}, alloc)
	testing.expect_value(t, init_err, Error.None)
	defer client_destroy(&client)
	var_bad: Client
	testing.expect_value(t, client_init(&var_bad, Config{base_url = endpoint}, alloc), Error.Invalid_Argument)
	check_loopback_sync(t, &client, server, alloc)
	check_loopback_endpoints(t, &client, server, alloc)
	check_loopback_stream(t, &client, server, alloc)
	client_destroy(&client)
	testing.expect_value(t, track.current_memory_allocated, i64(0))
	testing.expect_value(t, len(track.bad_free_array), 0)
}
