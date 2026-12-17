// Loopback HTTP test server and canned GitHub responses.
package github

import "base:runtime"
import "core:net"
import "core:strings"
import "core:sync"
import "core:testing"
import "core:thread"

GITHUB_TEST_MAX_REQUESTS :: 32

Captured_Request :: struct {
	method_buf:       [16]u8,
	method_len:       int,
	target_buf:       [256]u8,
	target_len:       int,
	auth_buf:         [512]u8,
	auth_len:         int,
	accept_buf:       [128]u8,
	accept_len:       int,
	version_buf:      [64]u8,
	version_len:      int,
	ua_buf:           [128]u8,
	ua_len:           int,
	content_type_buf: [128]u8,
	content_type_len: int,
	body_buf:         [2048]u8,
	body_len:         int,
}

Test_Server :: struct {
	listen:        net.TCP_Socket,
	bound:         net.Endpoint,
	allocator:     runtime.Allocator,
	mu:            sync.Mutex,
	stop:          bool,
	failed:        bool,
	requests:      [GITHUB_TEST_MAX_REQUESTS]Captured_Request,
	request_count: int,
}

Test_Response :: struct {
	status:          int,
	reason:          string,
	headers:         string,
	body:            []u8,
	declared_length: int,
}

RATE_HEADERS :: "X-RateLimit-Limit: 5000\r\nX-RateLimit-Remaining: 4998\r\n" +
	"X-RateLimit-Reset: 1700000123\r\nX-RateLimit-Used: 2\r\n"

LINK_HEADER :: "Link: <https://api.github.com/repos/octo/demo/issues?page=2>; rel=\"next\", " +
	"<https://api.github.com/repos/octo/demo/issues?page=1>; rel=\"prev\", " +
	"<https://api.github.com/repos/octo/demo/issues?page=1>; rel=\"first\", " +
	"<https://api.github.com/repos/octo/demo/issues?page=5>; rel=\"last\"\r\n"

ERROR_RATE_HEADERS :: "X-RateLimit-Limit: 60\r\nX-RateLimit-Remaining: 0\r\n" +
	"X-RateLimit-Reset: 1700000999\r\nX-RateLimit-Used: 60\r\nRetry-After: 30\r\n"

USER_JSON :: `{"id":1,"node_id":"U_1","login":"octocat","avatar_url":"https://avatars.example/u",` +
	`"html_url":"https://github.com/octocat","url":"https://api.github.com/users/octocat",` +
	`"type":"User","site_admin":false,"created_at":"2011-01-25T18:44:36Z"}`

ISSUES_JSON :: "[" + ISSUE_JSON + "]"
PRS_JSON :: "[" + PR_JSON + "]"
RELEASES_JSON :: "[" + RELEASE_JSON + "]"

RELEASE_ASSET_JSON :: `{"id":31,"node_id":"RA_31","name":"app.zip","label":null,` +
	`"content_type":"application/zip","state":"uploaded","browser_download_url":"https://x/b",` +
	`"url":"https://x/asset","created_at":"2020-01-01T00:00:00Z","updated_at":"2020-01-02T00:00:00Z",` +
	`"size":123,"download_count":4,"uploader":{"id":1,"login":"octo"}}`

GRAPHQL_JSON :: `{"data":{"viewer":{"login":"octocat"}},"errors":[]}`
INSTALLATION_TOKEN_JSON :: `{"token":"ghs_install_123","expires_at":"2026-12-18T00:00:00Z"}`
API_ERROR_JSON :: `{"message":"Not Found","documentation_url":"https://docs.github.com/rest"}`

@(private="file")
copy_field :: proc(dst: []u8, dst_len: ^int, src: string) {
	n := min(len(src), len(dst))
	copy(dst[:n], src)
	dst_len^ = n
}

field_text :: proc(buf: []u8, length: int) -> string {
	return string(buf[:length])
}

@(private="file")
ascii_lower_test :: #force_inline proc "contextless" (b: u8) -> u8 {
	if b >= 'A' && b <= 'Z' {
		return b + ('a' - 'A')
	}
	return b
}

@(private="file")
test_eq_ci :: proc(a, b: string) -> bool {
	if len(a) != len(b) {
		return false
	}
	for i in 0 ..< len(a) {
		if ascii_lower_test(a[i]) != ascii_lower_test(b[i]) {
			return false
		}
	}
	return true
}

@(private="file")
test_header_value :: proc(head: string, name: string) -> (value: string, ok: bool) {
	start := 0
	for start < len(head) {
		line_end := len(head)
		rel := strings.index(head[start:], "\r\n")
		if rel >= 0 {
			line_end = start + rel
		}
		line := head[start:line_end]
		if colon := strings.index_byte(line, ':'); colon > 0 {
			if test_eq_ci(strings.trim_space(line[:colon]), name) {
				return strings.trim_space(line[colon + 1:]), true
			}
		}
		if line_end == len(head) {
			break
		}
		start = line_end + 2
	}
	return "", false
}

@(private="file")
test_request_content_length :: proc(head: string) -> int {
	value, ok := test_header_value(head, "Content-Length")
	if !ok {
		return 0
	}
	total := 0
	for i in 0 ..< len(value) {
		b := value[i]
		if b < '0' || b > '9' {
			return 0
		}
		total = total * 10 + int(b - '0')
		if total > 65536 {
			return 0
		}
	}
	return total
}

@(private="file")
test_send_all :: proc(sock: net.TCP_Socket, data: []u8) -> bool {
	sent := 0
	for sent < len(data) {
		n, err := net.send_tcp(sock, data[sent:])
		if err != nil || n <= 0 {
			return false
		}
		sent += n
	}
	return true
}

@(private="file")
test_send_response :: proc(sock: net.TCP_Socket, resp: Test_Response) {
	head_buf: [1024]u8
	w := 0
	put_str :: proc(buf: []u8, pos: ^int, s: string) -> bool {
		if pos^ + len(s) > len(buf) {
			return false
		}
		copy(buf[pos^:], s)
		pos^ += len(s)
		return true
	}
	put_int :: proc(buf: []u8, pos: ^int, v: int) -> bool {
		digits: [20]u8
		n := 0
		x := v
		for {
			digits[n] = u8('0' + x % 10)
			n += 1
			x /= 10
			if x == 0 {
				break
			}
		}
		if pos^ + n > len(buf) {
			return false
		}
		for i := n - 1; i >= 0; i -= 1 {
			buf[pos^] = digits[i]
			pos^ += 1
		}
		return true
	}
	ok := put_str(head_buf[:], &w, "HTTP/1.1 ")
	ok = ok && put_int(head_buf[:], &w, resp.status)
	ok = ok && put_str(head_buf[:], &w, " ")
	ok = ok && put_str(head_buf[:], &w, resp.reason)
	ok = ok && put_str(head_buf[:], &w, "\r\nContent-Length: ")
	length := resp.declared_length
	if length < 0 {
		length = len(resp.body)
	}
	ok = ok && put_int(head_buf[:], &w, length)
	ok = ok && put_str(head_buf[:], &w, "\r\nConnection: close\r\n")
	ok = ok && put_str(head_buf[:], &w, resp.headers)
	ok = ok && put_str(head_buf[:], &w, "\r\n")
	if !ok {
		return
	}
	if !test_send_all(sock, head_buf[:w]) {
		return
	}
	if len(resp.body) > 0 {
		_ = test_send_all(sock, resp.body)
	}
}

@(private="file")
test_dispatch :: proc(method, target: string) -> Test_Response {
	resp := Test_Response{status = 200, reason = "OK", headers = RATE_HEADERS, declared_length = -1}
	switch {
	case method == "GET" && target == "/user":
		resp.body = http_bytes(USER_JSON)
	case method == "GET" && target == "/repos/octo/demo":
		resp.headers = LINK_HEADER + RATE_HEADERS
		resp.body = http_bytes(REPO_JSON)
	case method == "GET" && target == "/repos/octo/demo/issues?state=open&per_page=2&page=1":
		resp.headers = LINK_HEADER + RATE_HEADERS
		resp.body = http_bytes(ISSUES_JSON)
	case method == "POST" && target == "/repos/octo/demo/issues":
		resp.status = 201
		resp.reason = "Created"
		resp.body = http_bytes(ISSUE_JSON)
	case method == "GET" && target == "/repos/octo/demo/pulls?state=open&base=main":
		resp.body = http_bytes(PRS_JSON)
	case method == "GET" && target == "/repos/octo/demo/releases/latest":
		resp.body = http_bytes(RELEASE_JSON)
	case method == "GET" && target == "/repos/octo/demo/releases?per_page=1":
		resp.body = http_bytes(RELEASES_JSON)
	case method == "POST" && target == "/repos/octo/demo/releases":
		resp.status = 201
		resp.reason = "Created"
		resp.body = http_bytes(RELEASE_JSON)
	case method == "POST" && target == "/repos/octo/demo/releases/7/assets?name=app%20one.zip":
		resp.status = 201
		resp.reason = "Created"
		resp.headers = "Content-Type: application/json\r\n" + RATE_HEADERS
		resp.body = http_bytes(RELEASE_ASSET_JSON)
	case method == "POST" && target == "/repos/octo/demo/releases/7/assets?name=second.bin":
		resp.status = 201
		resp.reason = "Created"
		resp.headers = "Content-Type: application/json\r\n" + RATE_HEADERS
		resp.body = http_bytes(RELEASE_ASSET_JSON)
	case method == "GET" && target == "/repos/octo/demo/actions/runs?branch=main&status=completed&event=push&per_page=1":
		resp.body = http_bytes(WORKFLOW_JSON)
	case method == "POST" && target == "/graphql":
		resp.body = http_bytes(GRAPHQL_JSON)
	case method == "POST" && target == "/app/installations/42/access_tokens":
		resp.status = 201
		resp.reason = "Created"
		resp.body = http_bytes(INSTALLATION_TOKEN_JSON)
	case method == "GET" && target == "/repos/missing/missing":
		resp.status = 404
		resp.reason = "Not Found"
		resp.headers = ERROR_RATE_HEADERS
		resp.body = http_bytes(API_ERROR_JSON)
	case:
		resp.status = 404
		resp.reason = "Not Found"
		resp.body = http_bytes(API_ERROR_JSON)
	}
	return resp
}

@(private="file")
test_capture_request :: proc(
	server: ^Test_Server,
	head, method, target: string,
	body: []u8,
) {
	if server.request_count >= GITHUB_TEST_MAX_REQUESTS {
		return
	}
	slot := &server.requests[server.request_count]
	server.request_count += 1
	slot^ = Captured_Request{}
	copy_field(slot.method_buf[:], &slot.method_len, method)
	copy_field(slot.target_buf[:], &slot.target_len, target)
	auth, _ := test_header_value(head, "Authorization")
	accept, _ := test_header_value(head, "Accept")
	version, _ := test_header_value(head, "X-GitHub-Api-Version")
	ua, _ := test_header_value(head, "User-Agent")
	content_type, _ := test_header_value(head, "Content-Type")
	copy_field(slot.auth_buf[:], &slot.auth_len, auth)
	copy_field(slot.accept_buf[:], &slot.accept_len, accept)
	copy_field(slot.version_buf[:], &slot.version_len, version)
	copy_field(slot.ua_buf[:], &slot.ua_len, ua)
	copy_field(slot.content_type_buf[:], &slot.content_type_len, content_type)
	n := min(len(body), len(slot.body_buf))
	copy(slot.body_buf[:n], body[:n])
	slot.body_len = n
}

@(private="file")
test_serve_client :: proc(server: ^Test_Server, client: net.TCP_Socket) {
	defer net.close(client)
	buf: [8192]u8
	have := 0
	head_end := -1
	body_len := 0
	for {
		if have >= len(buf) {
			return
		}
		n, rerr := net.recv_tcp(client, buf[have:])
		if rerr != nil || n <= 0 {
			return
		}
		have += n
		if head_end < 0 {
			if idx := strings.index(string(buf[:have]), "\r\n\r\n"); idx >= 0 {
				head_end = idx
				body_len = test_request_content_length(string(buf[:head_end]))
			}
		}
		if head_end >= 0 && have >= head_end + 4 + body_len {
			break
		}
	}
	head := string(buf[:head_end])
	line_end := strings.index(head, "\r\n")
	if line_end < 0 {
		return
	}
	request_line := head[:line_end]
	space1 := strings.index_byte(request_line, ' ')
	if space1 < 0 {
		return
	}
	method := request_line[:space1]
	rest := request_line[space1 + 1:]
	space2 := strings.index_byte(rest, ' ')
	if space2 < 0 {
		return
	}
	target := rest[:space2]
	body := buf[head_end + 4:head_end + 4 + body_len]
	sync.mutex_lock(&server.mu)
	test_capture_request(server, head, method, target, body)
	resp := test_dispatch(method, target)
	sync.mutex_unlock(&server.mu)
	test_send_response(client, resp)
}

@(private="file")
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

start_test_server :: proc(
	t: ^testing.T,
	allocator: runtime.Allocator,
) -> (
	server: ^Test_Server,
	port: int,
	th: ^thread.Thread,
	ok: bool,
) {
	server = new(Test_Server, allocator)
	server.allocator = allocator
	listen, lerr := net.listen_tcp(net.Endpoint{address = net.IP4_Loopback, port = 0})
	if !testing.expect(t, lerr == nil, "github test listen failed") {
		free(server, allocator)
		return
	}
	server.listen = listen
	bound, berr := net.bound_endpoint(listen)
	if !testing.expect(t, berr == nil, "github test bound_endpoint failed") {
		net.close(listen)
		free(server, allocator)
		return
	}
	server.bound = bound
	th = thread.create_and_start_with_data(cast(rawptr)server, test_server_thread)
	if !testing.expect(t, th != nil, "github test server thread failed") {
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
	if derr == nil {
		net.close(dummy)
	}
	thread.join(th)
	thread.destroy(th)
	net.close(server.listen)
	testing.expect(t, !server.failed, "github test server failed")
	free(server, server.allocator)
}

find_request :: proc(server: ^Test_Server, method, target: string) -> ^Captured_Request {
	sync.mutex_lock(&server.mu)
	defer sync.mutex_unlock(&server.mu)
	for i in 0 ..< server.request_count {
		req := &server.requests[i]
		if field_text(req.method_buf[:], req.method_len) == method &&
		   field_text(req.target_buf[:], req.target_len) == target {
			return req
		}
	}
	return nil
}

