// Loopback keep-alive tests for the telegram client pool, long polling and uploads.
package telegram
import "base:runtime"
import "core:fmt"
import "core:mem"
import "core:net"
import "core:strings"
import "core:sync"
import "core:testing"
import "core:thread"
import "core:time"
import "onaz:net/http"
@(private) tg_pool_user :: `{"ok":true,"result":{"id":123,"is_bot":true,"first_name":"Test","username":"test_bot"}}`
@(private) tg_pool_updates :: `{"ok":true,"result":[]}`
@(private) tg_pool_doc :: `{"ok":true,"result":{"message_id":88,"date":1700000001,"caption":"cap","chat":{"id":4242,"type":"private"}}}`
@(private) Tg_Pool_Server :: struct {
	listen:            net.TCP_Socket,
	bound:             net.Endpoint,
	allocator:         runtime.Allocator,
	mu:                sync.Mutex,
	stop:              bool,
	failed:            bool,
	close_after_reply: bool,
	accepts:           int,
	served:            int,
}
@(private) tg_pool_send_all :: proc(sock: net.TCP_Socket, data: []u8) -> bool {
	sent := 0
	for sent < len(data) {
		n, err := net.send_tcp(sock, data[sent:])
		if err != nil || n <= 0 { return false }
		sent += n
	}
	return true
}
@(private) tg_pool_header :: proc(head: string, name: string) -> (value: string, ok: bool) {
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
@(private) tg_pool_body_len :: proc(head: string) -> int {
	value, ok := tg_pool_header(head, "Content-Length")
	if !ok { return 0 }
	length := 0
	for c in transmute([]u8)value {
		if c < '0' || c > '9' { return 0 }
		length = length * 10 + int(c - '0')
	}
	return length
}
@(private) tg_pool_reply :: proc(method, path: string) -> (status: int, reason, payload: string) {
	if method == "POST" && strings.has_suffix(path, "/getUpdates") {
		return 200, "OK", tg_pool_updates
	}
	if method == "POST" && strings.has_suffix(path, "/sendDocument") {
		return 200, "OK", tg_pool_doc
	}
	return 200, "OK", tg_pool_user
}
@(private) tg_pool_serve_conn :: proc(server: ^Tg_Pool_Server, sock: net.TCP_Socket) -> bool {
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
					body_len = tg_pool_body_len(string(buf[:idx]))
				}
			}
			if head_end >= 0 && have >= head_end + 4 + body_len { break }
			if have >= len(buf) { return false }
			n, rerr := net.recv_tcp(sock, buf[have:])
			if rerr != nil || n <= 0 { return true }
			have += n
		}
		head := string(buf[:head_end])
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
		status, reason, payload := tg_pool_reply(method, path)
		sync.mutex_lock(&server.mu)
		server.served += 1
		close_after := server.close_after_reply
		sync.mutex_unlock(&server.mu)
		head_buf: [512]u8
		resp_head := fmt.bprintf(
			head_buf[:],
			"HTTP/1.1 %d %s\r\nContent-Type: application/json\r\nContent-Length: %d\r\n\r\n",
			status, reason, len(payload),
		)
		if !tg_pool_send_all(sock, transmute([]u8)resp_head) { return false }
		if !tg_pool_send_all(sock, transmute([]u8)payload) { return false }
		if close_after { return true }
		consumed := head_end + 4 + body_len
		remain := have - consumed
		if remain > 0 { copy(buf[:], buf[consumed:have]) }
		have = remain
	}
}
@(private) tg_pool_thread :: proc(data: rawptr) {
	server := cast(^Tg_Pool_Server)data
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
		if !tg_pool_serve_conn(server, client) {
			sync.mutex_lock(&server.mu)
			server.failed = true
			sync.mutex_unlock(&server.mu)
			net.close(server.listen)
			return
		}
	}
}
@(private) tg_pool_start :: proc(t: ^testing.T, allocator: runtime.Allocator, close_after_reply: bool) -> (server: ^Tg_Pool_Server, port: int, th: ^thread.Thread, ok: bool) {
	server = new(Tg_Pool_Server, allocator)
	server.allocator = allocator
	server.close_after_reply = close_after_reply
	listen, lerr := net.listen_tcp(net.Endpoint{address = net.IP4_Loopback, port = 0})
	if !testing.expect(t, lerr == nil, "pool test listen failed") {
		free(server, allocator)
		return
	}
	server.listen = listen
	bound, berr := net.bound_endpoint(listen)
	if !testing.expect(t, berr == nil, "pool test bound failed") {
		net.close(listen)
		free(server, allocator)
		return
	}
	server.bound = bound
	th = thread.create_and_start_with_data(cast(rawptr)server, tg_pool_thread)
	if !testing.expect(t, th != nil, "pool test thread failed") {
		net.close(listen)
		free(server, allocator)
		return
	}
	return server, int(bound.port), th, true
}
@(private) tg_pool_stop :: proc(t: ^testing.T, server: ^Tg_Pool_Server, th: ^thread.Thread) {
	sync.mutex_lock(&server.mu)
	server.stop = true
	sync.mutex_unlock(&server.mu)
	dummy, derr := net.dial_tcp(server.bound)
	if derr == nil { net.close(dummy) }
	thread.join(th)
	thread.destroy(th)
	net.close(server.listen)
	testing.expect(t, !server.failed, "pool test server failed")
	free(server, server.allocator)
}
@(private) tg_pool_counts :: proc(server: ^Tg_Pool_Server) -> (accepts, served: int) {
	sync.mutex_lock(&server.mu)
	defer sync.mutex_unlock(&server.mu)
	return server.accepts, server.served
}
@(private) tg_pool_destroy_tracking :: proc(t: ^testing.T, track: ^mem.Tracking_Allocator, client: ^Client) {
	client_destroy(client)
	testing.expect_value(t, track.current_memory_allocated, i64(0))
	testing.expect_value(t, len(track.bad_free_array), 0)
}
@(private) tg_pool_call :: proc(t: ^testing.T, client: ^Client, alloc: runtime.Allocator) -> string {
	raw, api_err, err := call_method(client, "getMe", nil, alloc)
	testing.expect_value(t, err, Error.None)
	api_error_destroy(&api_err)
	text := string(raw)
	runtime.delete(raw, alloc)
	return text
}
@(private) tg_pool_two :: proc(t: ^testing.T, client: ^Client, alloc: runtime.Allocator) {
	testing.expect(t, strings.contains(tg_pool_call(t, client, alloc), `"id":123`))
	testing.expect(t, strings.contains(tg_pool_call(t, client, alloc), `"id":123`))
}
@(test) test_pool_reuse_default_one_connection_and_destroy_zero :: proc(t: ^testing.T) {
	base_alloc := context.allocator
	server, port, th, ok := tg_pool_start(t, base_alloc, false)
	if !ok { return }
	defer tg_pool_stop(t, server, th)
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, base_alloc)
	defer mem.tracking_allocator_destroy(&track)
	alloc := mem.tracking_allocator(&track)
	endpoint_buf: [128]u8
	endpoint := fmt.bprintf(endpoint_buf[:], "http://127.0.0.1:%d", port)
	client: Client
	testing.expect_value(t, client_init(&client, Config{token = "test-token", base_url = endpoint}, alloc), Error.None)
	tg_pool_two(t, &client, alloc)
	accepts, served := tg_pool_counts(server)
	testing.expect_value(t, accepts, 1)
	testing.expect_value(t, served, 2)
	tg_pool_destroy_tracking(t, &track, &client)
}
@(test) test_pool_reuse_off_opens_two_connections :: proc(t: ^testing.T) {
	base_alloc := context.allocator
	server, port, th, ok := tg_pool_start(t, base_alloc, false)
	if !ok { return }
	defer tg_pool_stop(t, server, th)
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, base_alloc)
	defer mem.tracking_allocator_destroy(&track)
	alloc := mem.tracking_allocator(&track)
	endpoint_buf: [128]u8
	endpoint := fmt.bprintf(endpoint_buf[:], "http://127.0.0.1:%d", port)
	client: Client
	cfg := Config{token = "test-token", base_url = endpoint, no_connection_reuse = true}
	testing.expect_value(t, client_init(&client, cfg, alloc), Error.None)
	tg_pool_two(t, &client, alloc)
	accepts, served := tg_pool_counts(server)
	testing.expect_value(t, accepts, 2)
	testing.expect_value(t, served, 2)
	tg_pool_destroy_tracking(t, &track, &client)
}
@(test) test_pool_server_closes_idle_then_request_works :: proc(t: ^testing.T) {
	base_alloc := context.allocator
	server, port, th, ok := tg_pool_start(t, base_alloc, true)
	if !ok { return }
	defer tg_pool_stop(t, server, th)
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, base_alloc)
	defer mem.tracking_allocator_destroy(&track)
	alloc := mem.tracking_allocator(&track)
	endpoint_buf: [128]u8
	endpoint := fmt.bprintf(endpoint_buf[:], "http://127.0.0.1:%d", port)
	client: Client
	testing.expect_value(t, client_init(&client, Config{token = "test-token", base_url = endpoint}, alloc), Error.None)
	_ = tg_pool_call(t, &client, alloc)
	time.sleep(30 * time.Millisecond)
	_ = tg_pool_call(t, &client, alloc)
	accepts, served := tg_pool_counts(server)
	testing.expect_value(t, accepts, 2)
	testing.expect_value(t, served, 2)
	tg_pool_destroy_tracking(t, &track, &client)
}
@(test) test_pool_long_poll_and_upload_leave_no_half_read :: proc(t: ^testing.T) {
	base_alloc := context.allocator
	server, port, th, ok := tg_pool_start(t, base_alloc, false)
	if !ok { return }
	defer tg_pool_stop(t, server, th)
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, base_alloc)
	defer mem.tracking_allocator_destroy(&track)
	alloc := mem.tracking_allocator(&track)
	endpoint_buf: [128]u8
	endpoint := fmt.bprintf(endpoint_buf[:], "http://127.0.0.1:%d", port)
	client: Client
	testing.expect_value(t, client_init(&client, Config{token = "test-token", base_url = endpoint}, alloc), Error.None)
	updates, uerr := get_updates(&client, 0, 1, 1, nil, alloc)
	testing.expect_value(t, uerr, Error.None)
	updates_destroy(updates)
	testing.expect_value(t, http.pool_idle_count(&client.pool), 1)
	doc, derr := send_document(&client, 4242, "note.txt", transmute([]u8)string("file-bytes"), "cap", {}, nil, alloc)
	testing.expect_value(t, derr, Error.None)
	testing.expect_value(t, doc.message_id, i64(88))
	message_destroy(&doc)
	testing.expect_value(t, http.pool_idle_count(&client.pool), 1)
	testing.expect(t, strings.contains(tg_pool_call(t, &client, alloc), `"id":123`))
	accepts, served := tg_pool_counts(server)
	testing.expect_value(t, accepts, 1)
	testing.expect_value(t, served, 3)
	testing.expect_value(t, http.pool_idle_count(&client.pool), 1)
	tg_pool_destroy_tracking(t, &track, &client)
}
@(test) test_client_close_idle :: proc(t: ^testing.T) {
	base_alloc := context.allocator
	server, port, th, ok := tg_pool_start(t, base_alloc, false)
	if !ok { return }
	defer tg_pool_stop(t, server, th)
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, base_alloc)
	defer mem.tracking_allocator_destroy(&track)
	alloc := mem.tracking_allocator(&track)
	endpoint_buf: [128]u8
	endpoint := fmt.bprintf(endpoint_buf[:], "http://127.0.0.1:%d", port)
	client: Client
	testing.expect_value(t, client_init(&client, Config{token = "test-token", base_url = endpoint}, alloc), Error.None)
	_ = tg_pool_call(t, &client, alloc)
	testing.expect_value(t, client_close_idle(&client), 1)
	testing.expect_value(t, client_close_idle(&client), 0)
	_ = tg_pool_call(t, &client, alloc)
	accepts, served := tg_pool_counts(server)
	testing.expect_value(t, accepts, 2)
	testing.expect_value(t, served, 2)
	testing.expect_value(t, client_close_idle(nil), 0)
	off: Client
	off_cfg := Config{token = "test-token", base_url = endpoint, no_connection_reuse = true}
	testing.expect_value(t, client_init(&off, off_cfg, alloc), Error.None)
	testing.expect_value(t, client_close_idle(&off), 0)
	client_destroy(&off)
	tg_pool_destroy_tracking(t, &track, &client)
}
