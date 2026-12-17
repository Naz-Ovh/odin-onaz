// Offline crypto/codec tests and loopback HTTP tests for onaz:sdk/discord.
package discord
import "base:runtime"
import "core:crypto/ed25519"
import "core:fmt"
import "core:mem"
import "core:net"
import "core:strings"
import "core:sync"
import "core:testing"
import "core:thread"
import "onaz:net/http"
@(private="file") hex_encode_buf :: proc(buf: []u8, data: []u8) -> string {
	digits := "0123456789abcdef"
	for b, i in data {
		buf[i * 2] = digits[b >> 4]
		buf[i * 2 + 1] = digits[b & 0xF]
	}
	return string(buf[:len(data) * 2])
}
@(private="file") sign_interaction :: proc(
	priv: ^ed25519.Private_Key, timestamp: string, body: []u8, msg_buf: []u8, sig: []u8,
) {
	copy(msg_buf[:len(timestamp)], timestamp)
	copy(msg_buf[len(timestamp):], body)
	ed25519.sign(priv, msg_buf[:len(timestamp) + len(body)], sig)
}
@(private="file") expect_zero_track :: proc(t: ^testing.T, track: ^mem.Tracking_Allocator) {
	testing.expect_value(t, track.current_memory_allocated, i64(0))
	testing.expect_value(t, len(track.allocation_map), 0)
	testing.expect_value(t, len(track.bad_free_array), 0)
}
@(test) test_verify_interaction_signature :: proc(t: ^testing.T) {
	seed: [ed25519.PRIVATE_KEY_SIZE]u8
	for i in 0 ..< len(seed) { seed[i] = u8(i + 1) }
	priv: ed25519.Private_Key
	testing.expect(t, ed25519.private_key_set_bytes(&priv, seed[:]))
	pub_bytes: [ed25519.PUBLIC_KEY_SIZE]u8
	ed25519.private_key_public_bytes(&priv, pub_bytes[:])
	pub_hex_buf: [64]u8
	sig_hex_buf: [128]u8
	pub_hex := hex_encode_buf(pub_hex_buf[:], pub_bytes[:])
	ts := "1700000000"
	body := transmute([]u8)string(`{"type":1,"data":{"name":"ping"}}`)
	msg_buf: [256]u8
	sig: [ed25519.SIGNATURE_SIZE]u8
	sign_interaction(&priv, ts, body, msg_buf[:], sig[:])
	sig_hex := hex_encode_buf(sig_hex_buf[:], sig[:])
	testing.expect(t, verify_interaction_signature(pub_hex, sig_hex, ts, body))
	testing.expect(t, verify_interaction_signature(pub_hex, sig_hex, ts, transmute([]u8)string(`{"type":1}`)) == false)
	tampered_sig := sig
	tampered_sig[0] ~= 0xFF
	sig_hex2_buf: [128]u8
	sig_hex2 := hex_encode_buf(sig_hex2_buf[:], tampered_sig[:])
	testing.expect(t, verify_interaction_signature(pub_hex, sig_hex2, ts, body) == false)
	testing.expect(t, verify_interaction_signature(pub_hex, sig_hex, "1700000001", body) == false)
	testing.expect(t, verify_interaction_signature(pub_hex, sig_hex, "", body) == false)
	bad_pub_buf: [64]u8
	copy(bad_pub_buf[:], pub_hex_buf[:])
	bad_pub_buf[0] = 'z'
	testing.expect(t, verify_interaction_signature(string(bad_pub_buf[:]), sig_hex, ts, body) == false)
	testing.expect(t, verify_interaction_signature(pub_hex[:63], sig_hex, ts, body) == false)
	testing.expect(t, verify_interaction_signature(pub_hex, sig_hex[:127], ts, body) == false)
	upper_buf: [64]u8
	for i in 0 ..< 64 {
		c := pub_hex[i]
		upper_buf[i] = c - 32 if c >= 'a' && c <= 'f' else c
	}
	testing.expect(t, verify_interaction_signature(string(upper_buf[:]), sig_hex, ts, body))
	base_alloc := context.allocator
	stack_track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&stack_track, base_alloc)
	context.allocator = mem.tracking_allocator(&stack_track)
	stack_ok := verify_interaction_signature(pub_hex, sig_hex, ts, body)
	context.allocator = base_alloc
	mem.tracking_allocator_destroy(&stack_track)
	testing.expect(t, stack_ok)
	expect_zero_track(t, &stack_track)
	testing.expect_value(t, stack_track.total_allocation_count, i64(0))
	big_body: [5000]u8
	for i in 0 ..< len(big_body) { big_body[i] = u8('a' + i % 26) }
	big_msg: [5200]u8
	big_sig: [ed25519.SIGNATURE_SIZE]u8
	sign_interaction(&priv, ts, big_body[:], big_msg[:], big_sig[:])
	big_sig_hex := hex_encode_buf(sig_hex_buf[:], big_sig[:])
	big_track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&big_track, base_alloc)
	context.allocator = mem.tracking_allocator(&big_track)
	big_ok := verify_interaction_signature(pub_hex, big_sig_hex, ts, big_body[:])
	context.allocator = base_alloc
	mem.tracking_allocator_destroy(&big_track)
	testing.expect(t, big_ok)
	testing.expect_value(t, big_track.total_allocation_count, i64(1))
	expect_zero_track(t, &big_track)
}
@(test) test_gateway_codec :: proc(t: ^testing.T) {
	base_alloc := context.allocator
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, base_alloc)
	defer mem.tracking_allocator_destroy(&track)
	context.allocator = mem.tracking_allocator(&track)
	defer context.allocator = base_alloc
	alloc := context.allocator
	hello, herr := gateway_parse_frame(transmute([]u8)string(`{"op":10,"d":{"heartbeat_interval":41250}}`), alloc)
	testing.expect_value(t, herr, Error.None)
	testing.expect_value(t, hello.opcode, Gateway_Opcode.Hello)
	testing.expect_value(t, hello.heartbeat_interval_ms, i64(41250))
	gateway_frame_destroy(&hello)
	ack, aerr := gateway_parse_frame(transmute([]u8)string(`{"op":11,"d":null}`), alloc)
	testing.expect_value(t, aerr, Error.None)
	testing.expect_value(t, ack.opcode, Gateway_Opcode.Heartbeat_Ack)
	testing.expect_value(t, len(ack.data), 0)
	gateway_frame_destroy(&ack)
	hb, hberr := gateway_parse_frame(transmute([]u8)string(`{"op":1,"d":null}`), alloc)
	testing.expect_value(t, hberr, Error.None)
	testing.expect_value(t, hb.opcode, Gateway_Opcode.Heartbeat)
	gateway_frame_destroy(&hb)
	dispatch, derr := gateway_parse_frame(transmute([]u8)string(`{"op":0,"s":42,"t":"READY","d":{"v":10}}`), alloc)
	testing.expect_value(t, derr, Error.None)
	testing.expect_value(t, dispatch.opcode, Gateway_Opcode.Dispatch)
	testing.expect_value(t, dispatch.sequence, i64(42))
	testing.expect(t, dispatch.has_sequence)
	testing.expect_value(t, dispatch.event, "READY")
	testing.expect_value(t, string(dispatch.data), `{"v":10}`)
	gateway_frame_destroy(&dispatch)
	reconnect, rerr := gateway_parse_frame(transmute([]u8)string(`{"op":7,"d":null}`), alloc)
	testing.expect_value(t, rerr, Error.None)
	testing.expect_value(t, reconnect.opcode, Gateway_Opcode.Reconnect)
	gateway_frame_destroy(&reconnect)
	invalid, ierr := gateway_parse_frame(transmute([]u8)string(`{"op":9,"d":true}`), alloc)
	testing.expect_value(t, ierr, Error.None)
	testing.expect_value(t, invalid.opcode, Gateway_Opcode.Invalid_Session)
	testing.expect(t, invalid.invalid_session_resumable)
	gateway_frame_destroy(&invalid)
	_, bad_err := gateway_parse_frame(transmute([]u8)string(`{"op":99}`), alloc)
	testing.expect_value(t, bad_err, Error.Invalid_Json)
	_, bad_json := gateway_parse_frame(transmute([]u8)string(`{"op":10,`), alloc)
	testing.expect_value(t, bad_json, Error.Invalid_Json)
	identify, id_err := gateway_encode_identify("tok", 513, alloc)
	testing.expect_value(t, id_err, Error.None)
	testing.expect_value(t, string(identify), `{"op":2,"d":{"token":"tok","intents":513,"properties":{"os":"linux","browser":"onaz","device":"onaz"}}}`)
	runtime.delete(identify, alloc)
	hb_null, hb_null_err := gateway_encode_heartbeat(nil, alloc)
	testing.expect_value(t, hb_null_err, Error.None)
	testing.expect_value(t, string(hb_null), `{"op":1,"d":null}`)
	runtime.delete(hb_null, alloc)
	hb_seq, hb_seq_err := gateway_encode_heartbeat(42, alloc)
	testing.expect_value(t, hb_seq_err, Error.None)
	testing.expect_value(t, string(hb_seq), `{"op":1,"d":42}`)
	runtime.delete(hb_seq, alloc)
	resume, res_err := gateway_encode_resume("tok", "sess", 7, alloc)
	testing.expect_value(t, res_err, Error.None)
	testing.expect_value(t, string(resume), `{"op":6,"d":{"token":"tok","session_id":"sess","seq":7}}`)
	runtime.delete(resume, alloc)
}
@(test) test_embed_and_rate_limit_codec :: proc(t: ^testing.T) {
	base_alloc := context.allocator
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, base_alloc)
	defer mem.tracking_allocator_destroy(&track)
	context.allocator = mem.tracking_allocator(&track)
	defer context.allocator = base_alloc
	alloc := context.allocator
	params := Message_Params{
		content = "hello",
		embeds = []Embed{{
			title = "Title", description = "Desc", url = "https://example.test", color = 0x00FF00,
			fields = []Embed_Field{{name = "name", value = "value", inline = true}},
			footer_text = "foot", footer_icon_url = "https://example.test/f.png",
			image_url = "https://example.test/i.png", thumbnail_url = "https://example.test/t.png",
			author_name = "author", author_url = "https://example.test/a",
			author_icon_url = "https://example.test/ai.png", timestamp = "2026-01-01T00:00:00Z",
		}},
		tts = true,
		flags = 8,
	}
	body, berr := encode_message_params(params, alloc)
	testing.expect_value(t, berr, Error.None)
	text := string(body)
	testing.expect(t, strings.contains(text, `"content":"hello"`))
	testing.expect(t, strings.contains(text, `"title":"Title"`))
	testing.expect(t, strings.contains(text, `"color":65280`))
	testing.expect(t, strings.contains(text, `"fields":[{"name":"name","value":"value","inline":true}]`))
	testing.expect(t, strings.contains(text, `"footer":{"text":"foot","icon_url":"https://example.test/f.png"}`))
	testing.expect(t, strings.contains(text, `"image":{"url":"https://example.test/i.png"}`))
	testing.expect(t, strings.contains(text, `"thumbnail":{"url":"https://example.test/t.png"}`))
	testing.expect(t, strings.contains(text, `"author":{"name":"author","url":"https://example.test/a","icon_url":"https://example.test/ai.png"}`))
	testing.expect(t, strings.contains(text, `"tts":true`))
	testing.expect(t, strings.contains(text, `"flags":8`))
	runtime.delete(body, alloc)
	headers := []http.Header{
		{name = "x-ratelimit-limit", value = "5"},
		{name = "X-RateLimit-Remaining", value = "0"},
		{name = "X-RateLimit-Reset-After", value = "1.5"},
		{name = "X-RateLimit-Bucket", value = "bucket-1"},
		{name = "X-RateLimit-Global", value = "true"},
		{name = "Retry-After", value = "2"},
	}
	rate, rerr := parse_rate_limit_headers(headers, alloc)
	testing.expect_value(t, rerr, Error.None)
	testing.expect_value(t, rate.limit, 5)
	testing.expect_value(t, rate.remaining, 0)
	testing.expect_value(t, rate.reset_after, f64(1.5))
	testing.expect_value(t, rate.bucket, "bucket-1")
	testing.expect(t, rate.global)
	testing.expect_value(t, rate.retry_after, f64(2))
	rate_limit_destroy(&rate)
	testing.expect_value(t, len(track.allocation_map), 0)
}
@(private="file") TEST_RATE_HEADERS :: "X-RateLimit-Limit: 5\r\nX-RateLimit-Remaining: 4\r\n" +
	"X-RateLimit-Reset-After: 0.25\r\nX-RateLimit-Bucket: b1\r\n"
MSG_456_HELLO :: `{"id":"456","channel_id":"123","content":"hello","author":{"id":"9","username":"bot"},` +
	`"timestamp":"2026-01-01T00:00:00Z","type":0,"flags":0}`
MSG_789_FILES :: `{"id":"789","channel_id":"222","content":"files","author":{"id":"9","username":"bot"},` +
	`"timestamp":"2026-01-01T00:00:00Z","type":0,"flags":0}`
MSG_456_EDITED :: `{"id":"456","channel_id":"123","content":"edited","author":{"id":"9","username":"bot"},` +
	`"timestamp":"2026-01-01T00:00:00Z","type":0,"flags":0}`
MSG_W1_WEBHOOK :: `{"id":"w1","channel_id":"123","content":"webhook","author":{"id":"9","username":"bot"},` +
	`"timestamp":"2026-01-01T00:00:00Z","type":0,"flags":0}`
@(private="file") Test_Server :: struct {
	listen:        net.TCP_Socket,
	bound:         net.Endpoint,
	allocator:     runtime.Allocator,
	mu:            sync.Mutex,
	stop:          bool,
	failed:        bool,
	requests:      [32]Captured_Request,
	request_count: int,
}
@(private="file") Captured_Request :: struct {
	method_buf: [16]u8,
	method_len: int,
	target_buf: [256]u8,
	target_len: int,
	auth_buf:   [128]u8,
	auth_len:   int,
	ctype_buf:  [128]u8,
	ctype_len:  int,
	ua_buf:     [128]u8,
	ua_len:     int,
	body_buf:   [4096]u8,
	body_len:   int,
}
@(private="file") http_bytes :: proc(s: string) -> []u8 { return transmute([]u8)s }
@(private="file") copy_capture :: proc(dst: []u8, len_dst: ^int, src: string) {
	n := min(len(src), len(dst))
	copy(dst[:n], src)
	len_dst^ = n
}
@(private="file") capture_header :: proc(head, name: string) -> string {
	start := 0
	for start < len(head) {
		line_end := len(head)
		rel := strings.index(head[start:], "\r\n")
		if rel >= 0 { line_end = start + rel }
		line := head[start:line_end]
		if colon := strings.index_byte(line, ':'); colon > 0 {
			if http.eq_ignore_case(strings.trim_space(line[:colon]), name) {
				return strings.trim_space(line[colon + 1:])
			}
		}
		if line_end == len(head) { break }
		start = line_end + 2
	}
	return ""
}
@(private="file") content_length_of :: proc(head: string) -> int {
	value := capture_header(head, "Content-Length")
	total := 0
	for i in 0 ..< len(value) {
		c := value[i]
		if c < '0' || c > '9' { return 0 }
		total = total * 10 + int(c - '0')
	}
	return total
}
@(private="file") send_all_tcp :: proc(sock: net.TCP_Socket, data: []u8) -> bool {
	sent := 0
	for sent < len(data) {
		n, err := net.send_tcp(sock, data[sent:])
		if err != nil || n <= 0 { return false }
		sent += n
	}
	return true
}
@(private="file") send_test_response :: proc(
	sock: net.TCP_Socket, status: int, reason, headers, body: string,
) {
	head_buf: [512]u8
	head := fmt.bprintf(head_buf[:], "HTTP/1.1 %d %s\r\nContent-Length: %d\r\nConnection: close\r\n%s\r\n",
		status, reason, len(body), headers)
	if !send_all_tcp(sock, http_bytes(head)) { return }
	if len(body) > 0 { _ = send_all_tcp(sock, http_bytes(body)) }
}
@(private="file") dispatch_test_request :: proc(method, target: string) -> (int, string, string, string) {
	switch target {
	case "/api/v10/channels/123/messages":
		if method == "POST" { return 200, "OK", TEST_RATE_HEADERS, MSG_456_HELLO }
	case "/api/v10/channels/222/messages":
		return 200, "OK", TEST_RATE_HEADERS, MSG_789_FILES
	case "/api/v10/channels/123/messages/456":
		if method == "PATCH" { return 200, "OK", TEST_RATE_HEADERS, MSG_456_EDITED }
		if method == "DELETE" { return 204, "No Content", TEST_RATE_HEADERS, "" }
	case "/api/v10/channels/333":
		return 200, "OK", TEST_RATE_HEADERS,
			`{"id":"333","name":"general","type":0,"guild_id":"7","topic":"chat","position":2,"nsfw":false}`
	case "/api/v10/applications/999/commands":
		return 200, "OK", TEST_RATE_HEADERS,
			`{"id":"cmd1","application_id":"999","version":"1","name":"ping","description":"Pong","type":1}`
	case "/api/webhooks/111/whtok?wait=true":
		return 200, "OK", TEST_RATE_HEADERS, MSG_W1_WEBHOOK
	case "/api/v10/channels/429/messages":
		h := "X-RateLimit-Limit: 5\r\nX-RateLimit-Remaining: 0\r\nX-RateLimit-Reset-After: 1.5\r\n" +
			"X-RateLimit-Bucket: limited\r\nX-RateLimit-Global: true\r\nRetry-After: 2\r\n"
		return 429, "Too Many Requests", h, `{"message":"You are being rate limited.","code":0}`
	case "/api/v10/missing":
		return 404, "Not Found", TEST_RATE_HEADERS, `{"message":"Missing","code":10003}`
	case "/api/v10/raw":
		return 200, "OK", TEST_RATE_HEADERS, `{"ok":true}`
	}
	return 404, "Not Found", TEST_RATE_HEADERS, `{"message":"Unknown","code":0}`
}
@(private="file") serve_test_client :: proc(server: ^Test_Server, client_sock: net.TCP_Socket) {
	defer net.close(client_sock)
	buf: [8192]u8
	have := 0
	head_end := -1
	body_len := 0
	for {
		if have >= len(buf) { return }
		n, rerr := net.recv_tcp(client_sock, buf[have:])
		if rerr != nil || n <= 0 { return }
		have += n
		if head_end < 0 {
			if idx := strings.index(string(buf[:have]), "\r\n\r\n"); idx >= 0 {
				head_end = idx
				body_len = content_length_of(string(buf[:head_end]))
			}
		}
		if head_end >= 0 && have >= head_end + 4 + body_len { break }
	}
	head := string(buf[:head_end])
	line_end := strings.index(head, "\r\n")
	if line_end < 0 { return }
	line := head[:line_end]
	sp1 := strings.index_byte(line, ' ')
	sp2 := sp1 >= 0 ? strings.index_byte(line[sp1 + 1:], ' ') : -1
	if sp1 < 0 || sp2 < 0 { return }
	method := line[:sp1]
	target := line[sp1 + 1:sp1 + 1 + sp2]
	body := buf[head_end + 4:head_end + 4 + body_len]
	sync.mutex_lock(&server.mu)
	if server.request_count < len(server.requests) {
		slot := &server.requests[server.request_count]
		server.request_count += 1
		slot^ = {}
		copy_capture(slot.method_buf[:], &slot.method_len, method)
		copy_capture(slot.target_buf[:], &slot.target_len, target)
		copy_capture(slot.auth_buf[:], &slot.auth_len, capture_header(head, "Authorization"))
		copy_capture(slot.ctype_buf[:], &slot.ctype_len, capture_header(head, "Content-Type"))
		copy_capture(slot.ua_buf[:], &slot.ua_len, capture_header(head, "User-Agent"))
		copy_capture(slot.body_buf[:], &slot.body_len, string(body))
	}
	sync.mutex_unlock(&server.mu)
	status, reason, headers, resp_body := dispatch_test_request(method, target)
	send_test_response(client_sock, status, reason, headers, resp_body)
}
@(private="file") test_server_thread :: proc(data: rawptr) {
	server := cast(^Test_Server)data
	for {
		client_sock, _, aerr := net.accept_tcp(server.listen)
		if aerr != nil {
			sync.mutex_lock(&server.mu)
			server.failed = true
			sync.mutex_unlock(&server.mu)
			return
		}
		sync.mutex_lock(&server.mu)
		stopped := server.stop
		sync.mutex_unlock(&server.mu)
		if stopped { net.close(client_sock); return }
		serve_test_client(server, client_sock)
	}
}
@(private="file") start_test_server :: proc(
	t: ^testing.T, allocator: runtime.Allocator,
) -> (^Test_Server, int, ^thread.Thread, bool) {
	server := new(Test_Server, allocator)
	server.allocator = allocator
	listen, lerr := net.listen_tcp(net.Endpoint{address = net.IP4_Loopback, port = 0})
	if !testing.expect(t, lerr == nil, "discord test listen failed") {
		free(server, allocator)
		return nil, 0, nil, false
	}
	server.listen = listen
	bound, berr := net.bound_endpoint(listen)
	if !testing.expect(t, berr == nil, "discord test bound_endpoint failed") {
		net.close(listen)
		free(server, allocator)
		return nil, 0, nil, false
	}
	server.bound = bound
	th := thread.create_and_start_with_data(cast(rawptr)server, test_server_thread)
	if !testing.expect(t, th != nil, "discord test server thread failed") {
		net.close(listen)
		free(server, allocator)
		return nil, 0, nil, false
	}
	return server, int(bound.port), th, true
}
@(private="file") stop_test_server :: proc(t: ^testing.T, server: ^Test_Server, th: ^thread.Thread) {
	sync.mutex_lock(&server.mu)
	server.stop = true
	sync.mutex_unlock(&server.mu)
	dummy, derr := net.dial_tcp(server.bound)
	if derr == nil { net.close(dummy) }
	thread.join(th)
	thread.destroy(th)
	net.close(server.listen)
	testing.expect(t, !server.failed, "discord test server failed")
	free(server, server.allocator)
}
@(private="file") find_request :: proc(server: ^Test_Server, method, target: string) -> ^Captured_Request {
	sync.mutex_lock(&server.mu)
	defer sync.mutex_unlock(&server.mu)
	for i in 0 ..< server.request_count {
		req := &server.requests[i]
		if string(req.method_buf[:req.method_len]) == method &&
		   string(req.target_buf[:req.target_len]) == target {
			return req
		}
	}
	return nil
}
@(private="file") run_http_session :: proc(t: ^testing.T, endpoint: string, port: int, alloc: runtime.Allocator) {
	client: Client
	cerr := client_init(&client, Config{bot_token = "super-secret-bot-token", base_url = endpoint}, alloc)
	testing.expect_value(t, cerr, Error.None)
	defer client_destroy(&client)
	msg, merr := send_message(&client, "123", Message_Params{content = "hello"})
	testing.expect_value(t, merr, Error.None)
	testing.expect_value(t, msg.id, "456")
	testing.expect_value(t, msg.content, "hello")
	message_destroy(&msg)
	msg_files, ferr := send_message_with_files(&client, "222", Message_Params{content = "hello files"},
		[]File_Attachment{{filename = "a.txt", content_type = "text/plain", data = http_bytes("file-body")}})
	testing.expect_value(t, ferr, Error.None)
	testing.expect_value(t, msg_files.id, "789")
	testing.expect_value(t, msg_files.content, "files")
	message_destroy(&msg_files)
	edited, eerr := edit_message(&client, "123", "456", Message_Params{content = "edited"})
	testing.expect_value(t, eerr, Error.None)
	testing.expect_value(t, edited.content, "edited")
	message_destroy(&edited)
	testing.expect_value(t, delete_message(&client, "123", "456"), Error.None)
	channel, ch_err := get_channel(&client, "333")
	testing.expect_value(t, ch_err, Error.None)
	testing.expect_value(t, channel.name, "general")
	testing.expect_value(t, channel.topic, "chat")
	testing.expect_value(t, channel.position, 2)
	channel_destroy(&channel)
	cmd, cmd_err := register_global_command(&client, "999", Slash_Command{
		name = "ping", description = "Pong",
		options_json = `[{"name":"target","description":"who","type":3}]`,
	})
	testing.expect_value(t, cmd_err, Error.None)
	testing.expect_value(t, cmd.id, "cmd1")
	testing.expect_value(t, cmd.name, "ping")
	slash_command_destroy(&cmd)
	limited: Api_Error_Info
	_, lim_err := send_message(&client, "429", Message_Params{content = "slow"}, &limited)
	testing.expect_value(t, lim_err, Error.Rate_Limited)
	testing.expect_value(t, limited.status, u16(429))
	testing.expect_value(t, limited.message, "You are being rate limited.")
	testing.expect_value(t, limited.rate_limit.bucket, "limited")
	testing.expect(t, limited.rate_limit.global)
	testing.expect_value(t, limited.rate_limit.retry_after, f64(2))
	testing.expect_value(t, client.last_rate_limit.reset_after, f64(1.5))
	testing.expect_value(t, client.last_rate_limit.bucket, "limited")
	api_error_destroy(&limited)
	raw_body, raw_status, raw_rate, raw_err, rerr := request_raw(&client, .GET, "/raw", nil, "application/json", alloc)
	testing.expect_value(t, rerr, Error.None)
	testing.expect_value(t, raw_status, u16(200))
	testing.expect_value(t, string(raw_body), `{"ok":true}`)
	testing.expect_value(t, raw_rate.bucket, "b1")
	if len(raw_body) > 0 { runtime.delete(raw_body, alloc) }
	rate_limit_destroy(&raw_rate)
	api_error_destroy(&raw_err)
	missing_body, missing_status, missing_rate, api_err, m_err := request_raw(&client, .GET, "/missing", nil, "", alloc)
	testing.expect_value(t, m_err, Error.Api_Error)
	testing.expect_value(t, missing_status, u16(404))
	testing.expect_value(t, string(missing_body), "")
	testing.expect_value(t, api_err.message, "Missing")
	testing.expect_value(t, missing_rate.bucket, "b1")
	rate_limit_destroy(&missing_rate)
	api_error_destroy(&api_err)
	hook_client: Client
	hook_err := client_init(&hook_client, Config{base_url = endpoint}, alloc)
	testing.expect_value(t, hook_err, Error.None)
	defer client_destroy(&hook_client)
	hook_url_buf: [160]u8
	hook_url := fmt.bprintf(hook_url_buf[:], "http://127.0.0.1:%d/api/webhooks/111/whtok", port)
	hook_msg, wh_err := execute_webhook(&hook_client, hook_url, Message_Params{content = "webhook"}, true)
	testing.expect_value(t, wh_err, Error.None)
	testing.expect_value(t, hook_msg.id, "w1")
	message_destroy(&hook_msg)
}
@(test) test_loopback_http :: proc(t: ^testing.T) {
	base_alloc := context.allocator
	server, port, th, ok := start_test_server(t, base_alloc)
	if !ok { return }
	defer stop_test_server(t, server, th)
	endpoint_buf: [128]u8
	endpoint := fmt.bprintf(endpoint_buf[:], "http://127.0.0.1:%d/api/v10", port)
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, base_alloc)
	old := context.allocator
	context.allocator = mem.tracking_allocator(&track)
	run_http_session(t, endpoint, port, context.allocator)
	context.allocator = old
	mem.tracking_allocator_destroy(&track)
	expect_zero_track(t, &track)
	send_req := find_request(server, "POST", "/api/v10/channels/123/messages")
	if testing.expect(t, send_req != nil) {
		testing.expect_value(t, string(send_req.auth_buf[:send_req.auth_len]), "Bot super-secret-bot-token")
		testing.expect_value(t, string(send_req.ctype_buf[:send_req.ctype_len]), "application/json")
		testing.expect_value(t, string(send_req.ua_buf[:send_req.ua_len]), DEFAULT_USER_AGENT)
		testing.expect(t, strings.contains(string(send_req.body_buf[:send_req.body_len]), `"content":"hello"`))
	}
	files_req := find_request(server, "POST", "/api/v10/channels/222/messages")
	if testing.expect(t, files_req != nil) {
		ctype := string(files_req.ctype_buf[:files_req.ctype_len])
		testing.expect(t, strings.has_prefix(ctype, "multipart/form-data; boundary="))
		body := string(files_req.body_buf[:files_req.body_len])
		testing.expect(t, strings.contains(body, `name="payload_json"`))
		testing.expect(t, strings.contains(body, `"content":"hello files"`))
		testing.expect(t, strings.contains(body, `name="files[0]"; filename="a.txt"`))
		testing.expect(t, strings.contains(body, "Content-Type: text/plain"))
		testing.expect(t, strings.contains(body, "file-body"))
	}
	hook_req := find_request(server, "POST", "/api/webhooks/111/whtok?wait=true")
	if testing.expect(t, hook_req != nil) { testing.expect_value(t, hook_req.auth_len, 0) }
}
