// Loopback keep-alive tests for the anthropic client pool and stream cancellation.
package anthropic
import "base:runtime"
import "core:fmt"
import "core:mem"
import "core:net"
import "core:strings"
import "core:sync"
import "core:testing"
import "core:thread"
import "core:time"
@(private) k1_sse_prefix :: `event: message_start
data: {"type":"message_start","message":{"id":"msg_s","type":"message","role":"assistant","content":[],"model":"claude-test","usage":{"input_tokens":1,"output_tokens":1}}}

`
@(private) k1_sync_body :: `{"id":"msg_1","type":"message","role":"assistant","model":"claude-test","content":[{"type":"text","text":"Hello world"}],"stop_reason":"end_turn","stop_sequence":null,"usage":{"input_tokens":1,"output_tokens":2}}`
@(private) k1_sse_body :: `event: message_start
data: {"type":"message_start","message":{"id":"msg_s","type":"message","role":"assistant","content":[],"model":"claude-test","usage":{"input_tokens":1,"output_tokens":1}}}

event: content_block_start
data: {"type":"content_block_start","index":0,"content_block":{"type":"text","text":""}}

event: content_block_delta
data: {"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"Hello"}}

event: message_stop
data: {"type":"message_stop"}

`
@(private) k1_request_data: Message_Request = Message_Request{
	model      = "claude-test",
	max_tokens = 16,
	messages   = []Message{{role = "user", content = "hi"}},
}
@(private) k1_make_request :: proc() -> Message_Request {
	return k1_request_data
}
@(private) Reuse_Server :: struct {
	listen:             net.TCP_Socket,
	bound:              net.Endpoint,
	allocator:          runtime.Allocator,
	mu:                 sync.Mutex,
	stop:               bool,
	failed:             bool,
	close_after_reply:  bool,
	accepts:            int,
	served:             int,
}
@(private) k1_send_all :: proc(sock: net.TCP_Socket, data: []u8) -> bool {
	sent := 0
	for sent < len(data) {
		n, err := net.send_tcp(sock, data[sent:])
		if err != nil || n <= 0 { return false }
		sent += n
	}
	return true
}
@(private) k1_header_value :: proc(head: string, name: string) -> (value: string, ok: bool) {
	start := 0
	for start < len(head) {
		line_end := len(head)
		if rel := strings.index(head[start:], "\r\n"); rel >= 0 { line_end = start + rel }
		line := head[start:line_end]
		if colon := strings.index_byte(line, ':'); colon > 0 {
			if strings.equal_fold(strings.trim_space(line[:colon]), name) {
				return strings.trim_space(line[colon + 1:]), true
			}
		}
		if line_end == len(head) { break }
		start = line_end + 2
	}
	return "", false
}
@(private) k1_parse_body_len :: proc(head: string) -> int {
	value, ok := k1_header_value(head, "Content-Length")
	if !ok { return 0 }
	length := 0
	for c in transmute([]u8)value {
		if c < '0' || c > '9' { return 0 }
		length = length * 10 + int(c - '0')
	}
	return length
}
@(private) k1_reply_for :: proc(method, path, body: string) -> (status: int, reason, content_type, payload: string) {
	if method == "POST" && path == "/v1/messages" {
		if strings.contains(body, `"stream":true`) {
			return 200, "OK", "text/event-stream", k1_sse_body
		}
		return 200, "OK", "application/json", k1_sync_body
	}
	if method == "GET" && path == "/raw" {
		return 200, "OK", "text/plain", "raw-ok"
	}
	return 404, "Not Found", "text/plain", "missing"
}
@(private) k1_serve_conn :: proc(server: ^Reuse_Server, sock: net.TCP_Socket) -> bool {
	defer net.close(sock)
	buf: [16384]u8
	have := 0
	for {
		head_end := -1
		body_len := 0
		for {
			if head_end < 0 {
				if idx := strings.index(string(buf[:have]), "\r\n\r\n"); idx >= 0 {
					head_end = idx
					body_len = k1_parse_body_len(string(buf[:idx]))
				}
			}
			if head_end >= 0 && have >= head_end + 4 + body_len { break }
			if have >= len(buf) { return false }
			n, rerr := net.recv_tcp(sock, buf[have:])
			if rerr != nil || n <= 0 { return true }
			have += n
		}
		head := string(buf[:head_end])
		body := string(buf[head_end + 4:head_end + 4 + body_len])
		line_end := strings.index(head, "\r\n")
		if line_end < 0 { return false }
		line := head[:line_end]
		space1 := strings.index_byte(line, ' ')
		if space1 < 0 { return false }
		method := line[:space1]
		rest := line[space1 + 1:]
		space2 := strings.index_byte(rest, ' ')
		if space2 < 0 { return false }
		path := rest[:space2]
		status, reason, content_type, payload := k1_reply_for(method, path, body)
		send_payload := payload
		content_length := len(payload)
		if content_type == "text/event-stream" {
			send_payload = k1_sse_prefix
		}
		head_buf: [512]u8
		resp_head := fmt.bprintf(
			head_buf[:],
			"HTTP/1.1 %d %s\r\nContent-Type: %s\r\nContent-Length: %d\r\n\r\n",
			status, reason, content_type, content_length,
		)
		// Counted before the reply, so a client that has its reply sees the count.
		sync.mutex_lock(&server.mu)
		server.served += 1
		close_after := server.close_after_reply
		sync.mutex_unlock(&server.mu)
		ok := k1_send_all(sock, transmute([]u8)resp_head)
		if ok && len(send_payload) > 0 { ok = k1_send_all(sock, transmute([]u8)send_payload) }
		if !ok { return false }
		if close_after { return true }
		consumed := head_end + 4 + body_len
		remain := have - consumed
		if remain > 0 { copy(buf[:], buf[consumed:have]) }
		have = remain
	}
}
@(private) k1_server_thread :: proc(data: rawptr) {
	server := cast(^Reuse_Server)data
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
		if !stopped { server.accepts += 1 }
		sync.mutex_unlock(&server.mu)
		if stopped {
			net.close(client)
			return
		}
		if !k1_serve_conn(server, client) {
			sync.mutex_lock(&server.mu)
			server.failed = true
			sync.mutex_unlock(&server.mu)
			net.close(server.listen)
			return
		}
	}
}
@(private) k1_start_server :: proc(t: ^testing.T, allocator: runtime.Allocator, close_after_reply: bool) -> (server: ^Reuse_Server, port: int, th: ^thread.Thread, ok: bool) {
	server = new(Reuse_Server, allocator)
	server.allocator = allocator
	server.close_after_reply = close_after_reply
	listen, lerr := net.listen_tcp(net.Endpoint{address = net.IP4_Loopback, port = 0})
	if !testing.expect(t, lerr == nil, "reuse test listen failed") {
		free(server, allocator)
		return
	}
	server.listen = listen
	bound, berr := net.bound_endpoint(listen)
	if !testing.expect(t, berr == nil, "reuse test bound failed") {
		net.close(listen)
		free(server, allocator)
		return
	}
	server.bound = bound
	th = thread.create_and_start_with_data(cast(rawptr)server, k1_server_thread)
	if !testing.expect(t, th != nil, "reuse test thread failed") {
		net.close(listen)
		free(server, allocator)
		return
	}
	return server, int(bound.port), th, true
}
@(private) k1_stop_server :: proc(t: ^testing.T, server: ^Reuse_Server, th: ^thread.Thread) {
	sync.mutex_lock(&server.mu)
	server.stop = true
	sync.mutex_unlock(&server.mu)
	dummy, derr := net.dial_tcp(server.bound)
	if derr == nil { net.close(dummy) }
	thread.join(th)
	thread.destroy(th)
	net.close(server.listen)
	testing.expect(t, !server.failed, "reuse test server failed")
	free(server, server.allocator)
}
@(private) k1_counts :: proc(server: ^Reuse_Server) -> (accepts, served: int) {
	sync.mutex_lock(&server.mu)
	defer sync.mutex_unlock(&server.mu)
	return server.accepts, server.served
}
@(private) k1_destroy_tracking :: proc(t: ^testing.T, track: ^mem.Tracking_Allocator, client: ^Client) {
	client_destroy(client)
	testing.expect_value(t, track.current_memory_allocated, i64(0))
	testing.expect_value(t, len(track.bad_free_array), 0)
}
@(private) k1_two_requests :: proc(t: ^testing.T, client: ^Client, alloc: runtime.Allocator) {
	req := k1_make_request()
	for _ in 0 ..< 2 {
		resp, err := messages_create(client, &req, nil, alloc)
		testing.expect_value(t, err, Error.None)
		testing.expect_value(t, resp.id, "msg_1")
		message_response_destroy(&resp)
	}
}
@(test) test_reuse_default_one_connection_and_destroy_zero :: proc(t: ^testing.T) {
	base_alloc := context.allocator
	server, port, th, ok := k1_start_server(t, base_alloc, false)
	if !ok { return }
	defer k1_stop_server(t, server, th)
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, base_alloc)
	defer mem.tracking_allocator_destroy(&track)
	alloc := mem.tracking_allocator(&track)
	endpoint_buf: [128]u8
	endpoint := fmt.bprintf(endpoint_buf[:], "http://127.0.0.1:%d", port)
	client: Client
	testing.expect_value(t, client_init(&client, Config{api_key = "secret-key", base_url = endpoint}, alloc), Error.None)
	k1_two_requests(t, &client, alloc)
	accepts, served := k1_counts(server)
	testing.expect_value(t, accepts, 1)
	testing.expect_value(t, served, 2)
	k1_destroy_tracking(t, &track, &client)
}
@(test) test_reuse_off_opens_two_connections :: proc(t: ^testing.T) {
	base_alloc := context.allocator
	server, port, th, ok := k1_start_server(t, base_alloc, false)
	if !ok { return }
	defer k1_stop_server(t, server, th)
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, base_alloc)
	defer mem.tracking_allocator_destroy(&track)
	alloc := mem.tracking_allocator(&track)
	endpoint_buf: [128]u8
	endpoint := fmt.bprintf(endpoint_buf[:], "http://127.0.0.1:%d", port)
	client: Client
	cfg := Config{api_key = "secret-key", base_url = endpoint, no_connection_reuse = true}
	testing.expect_value(t, client_init(&client, cfg, alloc), Error.None)
	k1_two_requests(t, &client, alloc)
	accepts, served := k1_counts(server)
	testing.expect_value(t, accepts, 2)
	testing.expect_value(t, served, 2)
	k1_destroy_tracking(t, &track, &client)
}
@(test) test_server_closes_idle_connection_then_request_works :: proc(t: ^testing.T) {
	base_alloc := context.allocator
	server, port, th, ok := k1_start_server(t, base_alloc, true)
	if !ok { return }
	defer k1_stop_server(t, server, th)
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, base_alloc)
	defer mem.tracking_allocator_destroy(&track)
	alloc := mem.tracking_allocator(&track)
	endpoint_buf: [128]u8
	endpoint := fmt.bprintf(endpoint_buf[:], "http://127.0.0.1:%d", port)
	client: Client
	testing.expect_value(t, client_init(&client, Config{api_key = "secret-key", base_url = endpoint}, alloc), Error.None)
	req := k1_make_request()
	resp, err := messages_create(&client, &req, nil, alloc)
	testing.expect_value(t, err, Error.None)
	message_response_destroy(&resp)
	time.sleep(30 * time.Millisecond)
	resp2, err2 := messages_create(&client, &req, nil, alloc)
	testing.expect_value(t, err2, Error.None)
	testing.expect_value(t, resp2.id, "msg_1")
	message_response_destroy(&resp2)
	accepts, served := k1_counts(server)
	testing.expect_value(t, accepts, 2)
	testing.expect_value(t, served, 2)
	k1_destroy_tracking(t, &track, &client)
}
@(test) test_cancelled_stream_does_not_poison_next_request :: proc(t: ^testing.T) {
	base_alloc := context.allocator
	server, port, th, ok := k1_start_server(t, base_alloc, false)
	if !ok { return }
	defer k1_stop_server(t, server, th)
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, base_alloc)
	defer mem.tracking_allocator_destroy(&track)
	alloc := mem.tracking_allocator(&track)
	endpoint_buf: [128]u8
	endpoint := fmt.bprintf(endpoint_buf[:], "http://127.0.0.1:%d", port)
	client: Client
	testing.expect_value(t, client_init(&client, Config{api_key = "secret-key", base_url = endpoint}, alloc), Error.None)
	req := k1_make_request()
	req.stream = true
	stream, serr := messages_stream(&client, &req, nil, alloc)
	testing.expect_value(t, serr, Error.None)
	ev: Stream_Event
	got, nerr := stream_next(&stream, &ev)
	testing.expect(t, got)
	testing.expect_value(t, nerr, Error.None)
	testing.expect_value(t, ev.kind, Stream_Event_Kind.Message_Start)
	stream_event_destroy(&ev)
	stream_close(&stream)
	req.stream = false
	resp, cerr := messages_create(&client, &req, nil, alloc)
	testing.expect_value(t, cerr, Error.None)
	testing.expect_value(t, resp.id, "msg_1")
	message_response_destroy(&resp)
	accepts, served := k1_counts(server)
	testing.expect_value(t, accepts, 2)
	testing.expect_value(t, served, 2)
	k1_destroy_tracking(t, &track, &client)
}
@(test) test_client_close_idle :: proc(t: ^testing.T) {
	base_alloc := context.allocator
	server, port, th, ok := k1_start_server(t, base_alloc, false)
	if !ok { return }
	defer k1_stop_server(t, server, th)
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, base_alloc)
	defer mem.tracking_allocator_destroy(&track)
	alloc := mem.tracking_allocator(&track)
	endpoint_buf: [128]u8
	endpoint := fmt.bprintf(endpoint_buf[:], "http://127.0.0.1:%d", port)
	client: Client
	testing.expect_value(t, client_init(&client, Config{api_key = "secret-key", base_url = endpoint}, alloc), Error.None)
	req := k1_make_request()
	resp, err := messages_create(&client, &req, nil, alloc)
	testing.expect_value(t, err, Error.None)
	message_response_destroy(&resp)
	testing.expect_value(t, client_close_idle(&client), 1)
	testing.expect_value(t, client_close_idle(&client), 0)
	resp2, err2 := messages_create(&client, &req, nil, alloc)
	testing.expect_value(t, err2, Error.None)
	testing.expect_value(t, resp2.id, "msg_1")
	message_response_destroy(&resp2)
	accepts, served := k1_counts(server)
	testing.expect_value(t, accepts, 2)
	testing.expect_value(t, served, 2)
	testing.expect_value(t, client_close_idle(nil), 0)
	off: Client
	off_cfg := Config{api_key = "secret-key", base_url = endpoint, no_connection_reuse = true}
	testing.expect_value(t, client_init(&off, off_cfg, alloc), Error.None)
	testing.expect_value(t, client_close_idle(&off), 0)
	client_destroy(&off)
	k1_destroy_tracking(t, &track, &client)
}
