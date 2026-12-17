// Offline codec tests and loopback HTTP server tests for onaz:sdk/telegram.
package telegram
import "base:runtime"
import "core:fmt"
import "core:mem"
import "core:net"
import "core:strings"
import "core:sync"
import "core:testing"
import "core:thread"
import "onaz:net/http/multipart"
TEST_TOKEN :: "test-token"
Test_Route :: struct {
	method: string,
	status: int,
	body:   string,
}
Test_Request :: struct {
	data: []u8,
}
Test_Server :: struct {
	listen:    net.TCP_Socket,
	bound:     net.Endpoint,
	allocator: runtime.Allocator,
	routes:    []Test_Route,
	requests:  [dynamic]Test_Request,
	mu:        sync.Mutex,
	stop:      bool,
	failed:    bool,
}
as_u8 :: proc(s: string) -> []u8 {
	return transmute([]u8)s
}
eq_ci :: proc(a, b: string) -> bool {
	if len(a) != len(b) { return false }
	for i in 0 ..< len(a) {
		ca, cb := a[i], b[i]
		if ca >= 'A' && ca <= 'Z' { ca += 'a' - 'A' }
		if cb >= 'A' && cb <= 'Z' { cb += 'a' - 'A' }
		if ca != cb { return false }
	}
	return true
}
find_header :: proc(head, name: string) -> (string, bool) {
	start := strings.index(head, "\r\n")
	if start < 0 { return "", false }
	start += 2
	for start < len(head) {
		end := len(head)
		if rel := strings.index(head[start:], "\r\n"); rel >= 0 { end = start + rel }
		line := head[start:end]
		if colon := strings.index_byte(line, ':'); colon > 0 {
			if eq_ci(strings.trim_space(line[:colon]), name) {
				return strings.trim_space(line[colon + 1:]), true
			}
		}
		if end >= len(head) { break }
		start = end + 2
	}
	return "", false
}
parse_head_line :: proc(head: string) -> (method, target: string) {
	line_end := strings.index(head, "\r\n")
	if line_end < 0 { line_end = len(head) }
	line := head[:line_end]
	sp1 := strings.index_byte(line, ' ')
	if sp1 < 0 { return "", "" }
	rest := line[sp1 + 1:]
	sp2 := strings.index_byte(rest, ' ')
	if sp2 < 0 { return line[:sp1], rest }
	return line[:sp1], rest[:sp2]
}
method_from_target :: proc(target: string) -> string {
	for i := len(target) - 1; i >= 0; i -= 1 {
		if target[i] == '/' { return target[i + 1:] }
	}
	return target
}
content_length_of :: proc(head: string) -> int {
	value, ok := find_header(head, "Content-Length")
	if !ok { return 0 }
	total := 0
	for i in 0 ..< len(value) {
		c := value[i]
		if c < '0' || c > '9' { return 0 }
		total = total * 10 + int(c - '0')
		if total > 1 << 20 { return 0 }
	}
	return total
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
server_mark_failed :: proc(server: ^Test_Server) {
	sync.mutex_lock(&server.mu)
	server.failed = true
	sync.mutex_unlock(&server.mu)
}
route_for :: proc(server: ^Test_Server, method_name: string) -> (Test_Route, bool) {
	for route in server.routes {
		if route.method == method_name { return route, true }
	}
	return {}, false
}
server_handle_client :: proc(server: ^Test_Server, client: net.TCP_Socket) -> bool {
	alloc := server.allocator
	buf: [dynamic]u8
	buf.allocator = alloc
	defer delete(buf)
	tmp: [4096]u8
	head_end := -1
	body_len := 0
	for {
		n, rerr := net.recv_tcp(client, tmp[:])
		if rerr != nil || n <= 0 { return false }
		if _, aerr := append(&buf, ..tmp[:n]); aerr != nil { return false }
		if head_end < 0 {
			if idx := strings.index(string(buf[:]), "\r\n\r\n"); idx >= 0 {
				head_end = idx
				body_len = content_length_of(string(buf[:head_end]))
			}
		}
		if head_end >= 0 && len(buf) >= head_end + 4 + body_len { break }
		if len(buf) > 1 << 20 { return false }
	}
	req_text := string(buf[:])
	head := req_text[:head_end]
	_, target := parse_head_line(head)
	route, found := route_for(server, method_from_target(target))
	status := 200
	body := `{"ok":false,"error_code":404,"description":"Not Found"}`
	if found {
		status = route.status
		body = route.body
	}
	owned, aerr := make([]u8, len(buf), alloc)
	if aerr != nil { return false }
	copy(owned, buf[:])
	sync.mutex_lock(&server.mu)
	if _, perr := append(&server.requests, Test_Request{data = owned}); perr != nil {
		server.failed = true
		sync.mutex_unlock(&server.mu)
		delete(owned, alloc)
		return false
	}
	sync.mutex_unlock(&server.mu)
	rb := strings.builder_make(alloc)
	defer strings.builder_destroy(&rb)
	fmt.sbprintf(
		&rb,
		"HTTP/1.1 %d %s\r\nContent-Type: application/json\r\nContent-Length: %d\r\nConnection: close\r\n\r\n%s",
		status, "OK" if status < 400 else "Error", len(body), body,
	)
	return test_send_all(client, transmute([]u8)strings.to_string(rb))
}
server_thread :: proc(data: rawptr) {
	server := cast(^Test_Server)data
	for {
		client, _, aerr := net.accept_tcp(server.listen)
		if aerr != nil {
			sync.mutex_lock(&server.mu)
			stopped := server.stop
			sync.mutex_unlock(&server.mu)
			if !stopped { server_mark_failed(server) }
			return
		}
		sync.mutex_lock(&server.mu)
		stopped := server.stop
		sync.mutex_unlock(&server.mu)
		if stopped {
			net.close(client)
			return
		}
		if !server_handle_client(server, client) { server_mark_failed(server) }
		net.close(client)
	}
}
start_server :: proc(
	t: ^testing.T,
	routes: []Test_Route,
) -> (
	server: ^Test_Server,
	port: int,
	th: ^thread.Thread,
) {
	alloc := context.allocator
	server = new(Test_Server, alloc)
	server.allocator = alloc
	server.routes = routes
	server.requests.allocator = alloc
	listen, lerr := net.listen_tcp(net.Endpoint{address = net.IP4_Address{127, 0, 0, 1}, port = 0})
	if !testing.expect(t, lerr == nil, "listen failed") {
		free(server, alloc)
		return nil, 0, nil
	}
	server.listen = listen
	ep, eperr := net.bound_endpoint(listen)
	if !testing.expect(t, eperr == nil, "bound_endpoint failed") {
		net.close(listen)
		free(server, alloc)
		return nil, 0, nil
	}
	server.bound = ep
	th = thread.create_and_start_with_data(rawptr(server), server_thread)
	if !testing.expect(t, th != nil, "server thread failed") {
		net.close(listen)
		free(server, alloc)
		return nil, 0, nil
	}
	return server, int(ep.port), th
}
stop_server :: proc(t: ^testing.T, server: ^Test_Server, th: ^thread.Thread) {
	if server == nil || th == nil { return }
	sync.mutex_lock(&server.mu)
	server.stop = true
	sync.mutex_unlock(&server.mu)
	dummy, derr := net.dial_tcp(server.bound)
	if derr == nil { net.close(dummy) }
	thread.join(th)
	thread.destroy(th)
	net.close(server.listen)
	testing.expect(t, !server.failed, "telegram test server failed")
	alloc := server.allocator
	for request in server.requests { delete(request.data, alloc) }
	delete(server.requests)
	free(server, alloc)
}
find_request :: proc(server: ^Test_Server, method_name: string) -> (Test_Request, bool) {
	for request in server.requests {
		text := string(request.data)
		idx := strings.index(text, "\r\n\r\n")
		if idx < 0 { continue }
		_, target := parse_head_line(text[:idx])
		if method_from_target(target) == method_name { return request, true }
	}
	return {}, false
}
request_parts :: proc(request: Test_Request) -> (head, body: string) {
	text := string(request.data)
	idx := strings.index(text, "\r\n\r\n")
	if idx < 0 { return text, "" }
	return text[:idx], text[idx + 4:]
}
@(test)
test_webhook_secret_constant_time :: proc(t: ^testing.T) {
	testing.expect(t, verify_webhook_secret("secret-token", "secret-token"))
	testing.expect(t, !verify_webhook_secret("secret-token", "secret-tokeN"))
	testing.expect(t, !verify_webhook_secret("secret-token", "secret-token "))
	testing.expect(t, !verify_webhook_secret("", ""))
	testing.expect(t, !verify_webhook_secret("secret", ""))
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	old := context.allocator
	context.allocator = mem.tracking_allocator(&track)
	defer context.allocator = old
	for _ in 0 ..< 1000 {
		if !verify_webhook_secret("secret-token", "secret-token") { testing.fail(t) }
	}
	testing.expect_value(t, track.total_allocation_count, i64(0))
}
@(test)
test_inline_keyboard_encoding :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	old := context.allocator
	context.allocator = mem.tracking_allocator(&track)
	defer context.allocator = old
	markup := Inline_Keyboard_Markup{
		rows = [][]Inline_Keyboard_Button{
			{
				{text = "Approve", callback_data = "ok"},
				{text = "Docs", url = "https://example.com"},
			},
			{
				{text = "Switch", switch_inline_query = "query"},
			},
		},
	}
	raw, err := encode_inline_keyboard(markup)
	testing.expect_value(t, err, Error.None)
	expected := `{"inline_keyboard":[[{"text":"Approve","callback_data":"ok"},{"text":"Docs","url":"https://example.com"}],[{"text":"Switch","switch_inline_query":"query"}]]}`
	testing.expect_value(t, string(raw), expected)
	free_bytes(raw, context.allocator)
	quoted, qerr := encode_inline_keyboard(Inline_Keyboard_Markup{
		rows = [][]Inline_Keyboard_Button{{{text = `say "hi"`, callback_data = "a\nb"}}},
	})
	testing.expect_value(t, qerr, Error.None)
	testing.expect_value(t, string(quoted), `{"inline_keyboard":[[{"text":"say \"hi\"","callback_data":"a\nb"}]]}`)
	free_bytes(quoted, context.allocator)
	testing.expect_value(t, track.current_memory_allocated, i64(0))
	testing.expect_value(t, len(track.allocation_map), 0)
}
@(test)
test_parse_update_and_envelope :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	old := context.allocator
	context.allocator = mem.tracking_allocator(&track)
	defer context.allocator = old
	update_json := `{"update_id":42,"unknown_field":{"x":[1,2,3]},"message":{` +
		`"message_id":10,"date":1700000000,"text":"hello \"odin\"\n","from":{` +
		`"id":7,"is_bot":false,"first_name":"Alice","last_name":null,"username":"alice","language_code":"en"},` +
		`"chat":{"id":-100123,"type":"supergroup","title":"Ops","username":"ops"}}}`
	update, perr := parse_update(as_u8(update_json))
	testing.expect_value(t, perr, Error.None)
	testing.expect_value(t, update.update_id, i64(42))
	testing.expect(t, update.has_message)
	testing.expect_value(t, update.message.message_id, i64(10))
	testing.expect_value(t, update.message.date, i64(1700000000))
	testing.expect_value(t, update.message.text, "hello \"odin\"\n")
	testing.expect_value(t, update.message.from.id, i64(7))
	testing.expect_value(t, update.message.from.first_name, "Alice")
	testing.expect_value(t, update.message.from.last_name, "")
	testing.expect_value(t, update.message.chat.id, i64(-100123))
	testing.expect_value(t, update.message.chat.type, "supergroup")
	testing.expect_value(t, update.message.chat.title, "Ops")
	update_destroy(&update)
	cb_json := `{"update_id":43,"callback_query":{"id":"cb-9","from":{"id":8,"first_name":"Bob"},` +
		`"message":{"message_id":11,"chat":{"id":99,"type":"private"}},"chat_instance":"ci","data":"yes"}}`
	cb, cerr := parse_update(as_u8(cb_json))
	testing.expect_value(t, cerr, Error.None)
	testing.expect(t, cb.has_callback_query)
	testing.expect_value(t, cb.callback_query.id, "cb-9")
	testing.expect_value(t, cb.callback_query.data, "yes")
	testing.expect_value(t, cb.callback_query.from.first_name, "Bob")
	testing.expect(t, cb.callback_query.has_message)
	testing.expect_value(t, cb.callback_query.message.message_id, i64(11))
	testing.expect_value(t, cb.callback_query.message.chat.id, i64(99))
	update_destroy(&cb)
	bad, berr := parse_update(as_u8(`{"update_id":}`))
	testing.expect_value(t, berr, Error.Invalid_Json)
	update_destroy(&bad)
	bad2, berr2 := parse_update(as_u8(`{"update_id":1,"message":{"chat":5}}`))
	testing.expect_value(t, berr2, Error.Invalid_Json)
	update_destroy(&bad2)
	trailing, terr := parse_update(as_u8(`{"update_id":1} junk`))
	testing.expect_value(t, terr, Error.Invalid_Json)
	update_destroy(&trailing)
	ok_envelope := `{"ok":true,"result":[{"update_id":100,"message":{"message_id":1,"chat":{"id":5,"type":"private"}}}]}`
	list, list_api_err, list_err := parse_updates_response(as_u8(ok_envelope))
	testing.expect_value(t, list_err, Error.None)
	testing.expect_value(t, len(list), 1)
	if len(list) == 1 { testing.expect_value(t, list[0].update_id, i64(100)) }
	updates_destroy(list)
	api_error_destroy(&list_api_err)
	err_envelope := `{"ok":false,"error_code":429,"description":"Too Many Requests: retry after 17","parameters":{"retry_after":17}}`
	_, api_err, err_resp := parse_updates_response(as_u8(err_envelope))
	testing.expect_value(t, err_resp, Error.Api_Error)
	testing.expect_value(t, api_err.error_code, 429)
	testing.expect_value(t, api_err.description, "Too Many Requests: retry after 17")
	testing.expect_value(t, api_err.retry_after, 17)
	testing.expect_value(t, api_err.http_status, u16(429))
	api_error_destroy(&api_err)
	_, bad_err, bad_resp := parse_updates_response(as_u8(`{}`))
	testing.expect_value(t, bad_resp, Error.Invalid_Json)
	api_error_destroy(&bad_err)
	testing.expect_value(t, track.current_memory_allocated, i64(0))
	testing.expect_value(t, len(track.allocation_map), 0)
}
@(test)
test_client_validation :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	old := context.allocator
	context.allocator = mem.tracking_allocator(&track)
	defer context.allocator = old
	client: Client
	testing.expect_value(t, client_init(&client, Config{}), Error.Invalid_Argument)
	testing.expect_value(t, client_init(&client, Config{token = "bad/token"}), Error.Invalid_Argument)
	testing.expect_value(t, client_init(&client, Config{token = TEST_TOKEN}), Error.None)
	testing.expect_value(t, client.config.base_url, DEFAULT_BASE_URL)
	_, _, call_err := call_method(&client, "bad/method", nil)
	testing.expect_value(t, call_err, Error.Invalid_Argument)
	_, send_err := send_message(&client, 0, "hi")
	testing.expect_value(t, send_err, Error.Invalid_Argument)
	client_destroy(&client)
	testing.expect_value(t, track.current_memory_allocated, i64(0))
	testing.expect_value(t, len(track.allocation_map), 0)
}
run_client_session :: proc(t: ^testing.T, endpoint: string, alloc: runtime.Allocator) {
	client: Client
	cerr := client_init(&client, Config{token = TEST_TOKEN, base_url = endpoint}, alloc)
	testing.expect_value(t, cerr, Error.None)
	defer client_destroy(&client)
	me, merr := get_me(&client)
	testing.expect_value(t, merr, Error.None)
	testing.expect_value(t, me.id, i64(123))
	testing.expect(t, me.is_bot)
	testing.expect_value(t, me.username, "test_bot")
	testing.expect_value(t, me.first_name, "Test")
	user_destroy(&me)
	markup := Inline_Keyboard_Markup{
		rows = [][]Inline_Keyboard_Button{{{text = "Approve", callback_data = "ok"}}},
	}
	msg, serr := send_message(&client, 4242, "Hello from Odin", markup)
	testing.expect_value(t, serr, Error.None)
	testing.expect_value(t, msg.message_id, i64(77))
	testing.expect_value(t, msg.text, "Hello from Odin")
	testing.expect_value(t, msg.chat.id, i64(4242))
	testing.expect_value(t, msg.from.is_bot, true)
	message_destroy(&msg)
	doc_markup := Inline_Keyboard_Markup{
		rows = [][]Inline_Keyboard_Button{{{text = "Open", url = "https://example.com"}}},
	}
	doc, derr := send_document(&client, 4242, "note.txt", as_u8("file-bytes"), "file caption", doc_markup)
	testing.expect_value(t, derr, Error.None)
	testing.expect_value(t, doc.message_id, i64(88))
	testing.expect_value(t, doc.caption, "file caption")
	message_destroy(&doc)
	updates, uerr := get_updates(&client, 100, 1, 2)
	testing.expect_value(t, uerr, Error.None)
	testing.expect_value(t, len(updates), 2)
	if len(updates) == 2 {
		testing.expect_value(t, updates[0].update_id, i64(100))
		testing.expect(t, updates[0].has_message)
		testing.expect_value(t, updates[0].message.text, "hello\nworld")
		testing.expect_value(t, updates[1].update_id, i64(101))
		testing.expect(t, updates[1].has_callback_query)
		testing.expect_value(t, updates[1].callback_query.id, "cb-1")
		testing.expect_value(t, updates[1].callback_query.data, "btn")
		testing.expect_value(t, updates[1].callback_query.message.chat.id, i64(4242))
	}
	updates_destroy(updates)
	ok, aerr := answer_callback_query(&client, "cb-1", "Done", true)
	testing.expect_value(t, aerr, Error.None)
	testing.expect(t, ok)
	raw, api_err, cerr2 := call_method(&client, "getChat", as_u8(`{"chat_id":777}`), alloc)
	testing.expect_value(t, cerr2, Error.None)
	testing.expect_value(t, string(raw), `{"id":777,"type":"channel","title":"Ops"}`)
	runtime.delete(raw, alloc)
	api_error_destroy(&api_err)
	none_raw, err_info, cerr3 := call_method(&client, "restrictChatMember", as_u8(`{"chat_id":1}`), alloc)
	testing.expect_value(t, cerr3, Error.Api_Error)
	testing.expect(t, none_raw == nil)
	testing.expect_value(t, err_info.error_code, 429)
	testing.expect_value(t, err_info.description, "Too Many Requests: retry after 5")
	testing.expect_value(t, err_info.retry_after, 5)
	testing.expect_value(t, err_info.http_status, u16(429))
	api_error_destroy(&err_info)
}
@(test)
test_loopback_client :: proc(t: ^testing.T) {
	routes := []Test_Route{
		{method = "getMe", status = 200, body = `{"ok":true,"result":{"id":123,"is_bot":true,"first_name":"Test","username":"test_bot","language_code":"en"}}`},
		{method = "sendMessage", status = 200, body = `{"ok":true,"result":{"message_id":77,"date":1700000000,"text":"Hello from Odin",` + `"chat":{"id":4242,"type":"private","username":"alice"},"from":{"id":123,"is_bot":true,"first_name":"Test"}}}`},
		{method = "sendDocument", status = 200, body = `{"ok":true,"result":{"message_id":88,"date":1700000001,"caption":"file caption",` + `"chat":{"id":4242,"type":"private"}}}`},
		{method = "getUpdates", status = 200, body = `{"ok":true,"result":[` + `{"update_id":100,"message":{"message_id":5,"date":1700000000,"text":"hello\nworld",` + `"chat":{"id":99,"type":"private"},"from":{"id":7,"first_name":"Alice"}}},` + `{"update_id":101,"callback_query":{"id":"cb-1","from":{"id":8,"first_name":"Bob"},` + `"message":{"message_id":9,"chat":{"id":4242,"type":"private"}},"chat_instance":"ci","data":"btn"}}]}`},
		{method = "answerCallbackQuery", status = 200, body = `{"ok":true,"result":true}`},
		{method = "getChat", status = 200, body = `{"ok":true,"result":{"id":777,"type":"channel","title":"Ops"}}`},
		{method = "restrictChatMember", status = 429, body = `{"ok":false,"error_code":429,"description":"Too Many Requests: retry after 5","parameters":{"retry_after":5}}`},
	}
	base_alloc := context.allocator
	server, port, th := start_server(t, routes)
	if server == nil { return }
	defer stop_server(t, server, th)
	endpoint_buf: [128]u8
	endpoint := fmt.bprintf(endpoint_buf[:], "http://127.0.0.1:%d", port)
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, base_alloc)
	defer mem.tracking_allocator_destroy(&track)
	old := context.allocator
	context.allocator = mem.tracking_allocator(&track)
	run_client_session(t, endpoint, context.allocator)
	context.allocator = old
	testing.expect_value(t, track.current_memory_allocated, i64(0))
	testing.expect_value(t, len(track.allocation_map), 0)
	testing.expect_value(t, len(track.bad_free_array), 0)
	get_me_req, have_me := find_request(server, "getMe")
	testing.expect(t, have_me)
	if have_me {
		head, _ := request_parts(get_me_req)
		method, target := parse_head_line(head)
		testing.expect_value(t, method, "POST")
		testing.expect_value(t, target, "/bottest-token/getMe")
	}
	send_req, have_send := find_request(server, "sendMessage")
	testing.expect(t, have_send)
	if have_send {
		head, body := request_parts(send_req)
		ct, ct_ok := find_header(head, "Content-Type")
		testing.expect(t, ct_ok && eq_ci(ct, "application/json"))
		testing.expect_value(t, body, `{"chat_id":4242,"text":"Hello from Odin","reply_markup":{"inline_keyboard":[[{"text":"Approve","callback_data":"ok"}]]}}`)
	}
	doc_req, have_doc := find_request(server, "sendDocument")
	testing.expect(t, have_doc)
	if have_doc {
		head, body := request_parts(doc_req)
		ct, ct_ok := find_header(head, "Content-Type")
		testing.expect(t, ct_ok)
		boundary, bok := multipart.parse_content_type_boundary(ct)
		testing.expect(t, bok)
		form, ferr := multipart.parse_all(as_u8(body), boundary)
		testing.expect_value(t, ferr, multipart.Error.None)
		chat_value, chat_ok := multipart.form_value(&form, "chat_id")
		testing.expect(t, chat_ok)
		testing.expect_value(t, chat_value, "4242")
		caption_value, cap_ok := multipart.form_value(&form, "caption")
		testing.expect(t, cap_ok)
		testing.expect_value(t, caption_value, "file caption")
		markup_value, markup_ok := multipart.form_value(&form, "reply_markup")
		testing.expect(t, markup_ok)
		testing.expect_value(t, markup_value, `{"inline_keyboard":[[{"text":"Open","url":"https://example.com"}]]}`)
		file_part, file_ok := multipart.form_file(&form, "document")
		testing.expect(t, file_ok)
		testing.expect_value(t, file_part.filename, "note.txt")
		testing.expect_value(t, string(file_part.body), "file-bytes")
		multipart.form_destroy(&form)
	}
	updates_req, have_updates := find_request(server, "getUpdates")
	testing.expect(t, have_updates)
	if have_updates {
		_, body := request_parts(updates_req)
		testing.expect_value(t, body, `{"offset":100,"timeout":1,"limit":2}`)
	}
	answer_req, have_answer := find_request(server, "answerCallbackQuery")
	testing.expect(t, have_answer)
	if have_answer {
		_, body := request_parts(answer_req)
		testing.expect_value(t, body, `{"callback_query_id":"cb-1","text":"Done","show_alert":true}`)
	}
	chat_req, have_chat := find_request(server, "getChat")
	testing.expect(t, have_chat)
	if have_chat {
		_, body := request_parts(chat_req)
		testing.expect_value(t, body, `{"chat_id":777}`)
	}
	_, _ = send_req, doc_req
}
