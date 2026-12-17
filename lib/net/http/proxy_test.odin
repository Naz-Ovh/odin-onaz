package http

import "base:runtime"
import "core:net"
import "core:strings"
import "core:testing"
import "core:thread"
import "core:time"
import "onaz:net/dial"

Proxy_Mode :: enum {
	Connect_Ok,
	Connect_407,
	Connect_Garbage,
	Connect_Oversize,
	Socks_NoAuth,
	Socks_Auth,
	Socks_Garbage,
}

Proxy_Server :: struct {
	listen:       net.TCP_Socket,
	allocator:    runtime.Allocator,
	mode:         Proxy_Mode,
	requests:     [dynamic]byte,
	failed:       bool,
	expected_auth: string,
	auth_ok:      bool,
	atyp_seen:    int,
	domain_seen:  string,
	user_seen:    string,
	pass_seen:    string,
}

proxy_canned_response :: "HTTP/1.1 200 OK\r\nContent-Length: 5\r\n\r\nhello"

srv_read_exact :: proc(client: net.TCP_Socket, buf: []byte) -> bool {
	got := 0
	for got < len(buf) {
		n, err := net.recv_tcp(client, buf[got:])
		if err != nil || n == 0 {
			return false
		}
		got += n
	}
	return true
}

srv_write_bytes :: proc(client: net.TCP_Socket, data: []byte) -> bool {
	sent := 0
	for sent < len(data) {
		n, err := net.send_tcp(client, data[sent:])
		if err != nil || n <= 0 {
			return false
		}
		sent += n
	}
	return true
}

srv_capture_head :: proc(server: ^Proxy_Server, client: net.TCP_Socket) -> bool {
	start := len(server.requests)
	buf: [1024]byte
	for {
		n, err := net.recv_tcp(client, buf[:])
		if err != nil || n == 0 {
			return false
		}
		for i in 0 ..< n {
			append(&server.requests, buf[i])
		}
		captured := string(server.requests[start:])
		if strings.index(captured, "\r\n\r\n") >= 0 {
			return true
		}
		if len(server.requests) - start > 65536 {
			return false
		}
	}
}

srv_serve_tunneled :: proc(server: ^Proxy_Server, client: net.TCP_Socket) -> bool {
	if !srv_capture_head(server, client) {
		return false
	}
	if !write_server_response(client, proxy_canned_response) {
		return false
	}
	buf: [256]byte
	for {
		n, err := net.recv_tcp(client, buf[:])
		if err != nil || n == 0 {
			return true
		}
	}
}

proxy_connect_thread :: proc(data: rawptr) {
	server := (^Proxy_Server)(data)
	client, _, aerr := net.accept_tcp(server.listen)
	if aerr != nil {
		server.failed = true
		return
	}
	defer net.close(client)
	#partial switch server.mode {
	case .Connect_Garbage:
		if !srv_capture_head(server, client) {
			server.failed = true
			return
		}
		// The client may hang up as soon as the first byte proves the
		// reply malformed; a late write error here is expected, not a
		// server failure.
		_ = write_server_response(client, "GARBAGE NOT HTTP\r\n\r\n")
		return
	case .Connect_Oversize:
		if !srv_capture_head(server, client) {
			server.failed = true
			return
		}
		chunk: [1024]byte
		for i in 0 ..< len(chunk) {
			chunk[i] = 'A'
		}
		for _ in 0 ..< 24 {
			if !write_server_response(client, string(chunk[:])) {
				break
			}
		}
		return
	case:
	}
	if !srv_capture_head(server, client) {
		server.failed = true
		return
	}
	captured := string(server.requests[:])
	if len(server.expected_auth) > 0 {
		server.auth_ok = strings.contains(captured, server.expected_auth)
	}
	if server.mode == .Connect_407 {
		_ = write_server_response(client, "HTTP/1.1 407 Proxy Authentication Required\r\nProxy-Authenticate: Basic\r\nContent-Length: 0\r\n\r\n")
		return
	}
	if !write_server_response(client, "HTTP/1.1 200 Connection Established\r\n\r\n") {
		server.failed = true
		return
	}
	if !srv_serve_tunneled(server, client) {
		server.failed = true
	}
}

proxy_socks_thread :: proc(data: rawptr) {
	server := (^Proxy_Server)(data)
	client, _, aerr := net.accept_tcp(server.listen)
	if aerr != nil {
		server.failed = true
		return
	}
	defer net.close(client)
if server.mode == .Socks_Garbage {
	// Consume the greeting first, so closing after the garbage
	// reply is a graceful FIN (closing with the greeting unread
	// would RST and race the client's classification).
	greet: [2]byte
	if !srv_read_exact(client, greet[:]) {
		server.failed = true
		return
	}
	methods: [16]byte
	if int(greet[1]) > len(methods) || !srv_read_exact(client, methods[:int(greet[1])]) {
		server.failed = true
		return
	}
	_ = srv_write_bytes(client, []byte{4, 0})
	return
}

	head: [2]byte
	if !srv_read_exact(client, head[:]) || head[0] != 5 {
		server.failed = true
		return
	}
	methods: [16]byte
	nmeth := int(head[1])
	if nmeth > len(methods) || !srv_read_exact(client, methods[:nmeth]) {
		server.failed = true
		return
	}
	wants_auth := server.mode == .Socks_Auth
	if wants_auth {
		if !srv_write_bytes(client, []byte{5, 2}) {
			server.failed = true
			return
		}
		auth_head: [2]byte
		if !srv_read_exact(client, auth_head[:]) || auth_head[0] != 1 {
			server.failed = true
			return
		}
		ubuf: [256]byte
		if !srv_read_exact(client, ubuf[:int(auth_head[1])]) {
			server.failed = true
			return
		}
		server.user_seen = strings.clone(string(ubuf[:int(auth_head[1])]), server.allocator)
		plen: [1]byte
		if !srv_read_exact(client, plen[:]) || !srv_read_exact(client, ubuf[:int(plen[0])]) {
			server.failed = true
			return
		}
		server.pass_seen = strings.clone(string(ubuf[:int(plen[0])]), server.allocator)
		if !srv_write_bytes(client, []byte{1, 0}) {
			server.failed = true
			return
		}
	} else {
		if !srv_write_bytes(client, []byte{5, 0}) {
			server.failed = true
			return
		}
	}
	req: [4]byte
	if !srv_read_exact(client, req[:]) || req[0] != 5 || req[1] != 1 {
		server.failed = true
		return
	}
	server.atyp_seen = int(req[3])
	addr_buf: [272]byte
	addr_len := 0
	switch req[3] {
	case 1:
		addr_len = 4
	case 4:
		addr_len = 16
	case 3:
		len_byte: [1]byte
		if !srv_read_exact(client, len_byte[:]) {
			server.failed = true
			return
		}
		addr_len = int(len_byte[0])
		if !srv_read_exact(client, addr_buf[:addr_len]) {
			server.failed = true
			return
		}
		server.domain_seen = strings.clone(string(addr_buf[:addr_len]), server.allocator)
	case:
		server.failed = true
		return
	}
	if req[3] != 3 {
		if !srv_read_exact(client, addr_buf[:addr_len]) {
			server.failed = true
			return
		}
	}
	port_buf: [2]byte
	if !srv_read_exact(client, port_buf[:]) {
		server.failed = true
		return
	}
	bound := []byte{5, 0, 0, 1, 127, 0, 0, 1, 0, 0}
	if !srv_write_bytes(client, bound) {
		server.failed = true
		return
	}
	if !srv_serve_tunneled(server, client) {
		server.failed = true
	}
}

start_proxy_server :: proc(t: ^testing.T, mode: Proxy_Mode) -> (server: ^Proxy_Server, port: int, th: ^thread.Thread) {
	allocator := context.allocator
	server = new(Proxy_Server, allocator)
	server.allocator = allocator
	server.mode = mode
	server.requests = make([dynamic]byte, 0, allocator)
	listen, lerr := net.listen_tcp(net.Endpoint{address = net.IP4_Address{127, 0, 0, 1}, port = 0})
	if !testing.expect(t, lerr == nil, "listen failed") {
		testing.fail_now(t, "listen failed")
	}
	server.listen = listen
	ep, eperr := net.bound_endpoint(listen)
	if !testing.expect(t, eperr == nil, "bound_endpoint failed") {
		testing.fail_now(t, "bound_endpoint failed")
	}
	fn := proxy_connect_thread
	if mode == .Socks_NoAuth || mode == .Socks_Auth || mode == .Socks_Garbage {
		fn = proxy_socks_thread
	}
	th = thread.create_and_start_with_data(rawptr(server), fn)
	return server, ep.port, th
}

stop_proxy_server :: proc(t: ^testing.T, server: ^Proxy_Server, th: ^thread.Thread) {
	thread.join(th)
	thread.destroy(th)
	net.close(server.listen)
	testing.expect(t, !server.failed, "proxy server thread failed")
	runtime.delete(server.requests)
	if len(server.domain_seen) > 0 {
		runtime.delete(server.domain_seen, server.allocator)
	}
	if len(server.user_seen) > 0 {
		runtime.delete(server.user_seen, server.allocator)
	}
	if len(server.pass_seen) > 0 {
		runtime.delete(server.pass_seen, server.allocator)
	}
	free(server, server.allocator)
}

proxy_test_options :: proc(port: int, kind: Proxy_Kind, username: string, password: string) -> Dial_Options {
	return Dial_Options{
		connect_timeout = 5 * time.Second,
		read_timeout = 5 * time.Second,
		write_timeout = 5 * time.Second,
		proxy = Proxy_Options{kind = kind, host = "127.0.0.1", port = port, username = username, password = password},
	}
}

proxy_exchange_hello :: proc(t: ^testing.T, conn: ^Conn, url: string) {
	resp, body := exchange(t, conn, Request{method = .GET, url = url})
	defer free_response(resp)
	defer runtime.delete(body)
	testing.expect_value(t, string(body[:]), "hello")
}

@(test)
test_proxy_connect_tunnel_plain :: proc(t: ^testing.T) {
	server, port, th := start_proxy_server(t, .Connect_Ok)
	defer stop_proxy_server(t, server, th)
	conn: Conn
	defer close(&conn)
	url := "http://example.test:8080/hello"
	testing.expect(t, dial_with_options(&conn, url, proxy_test_options(port, .Http, "", "")) == nil, "proxied dial failed")
	proxy_exchange_hello(t, &conn, url)
	captured := string(server.requests[:])
	testing.expect(t, strings.contains(captured, "CONNECT example.test:8080"), "CONNECT line missing")
	testing.expect(t, strings.contains(captured, "GET /hello"), "tunneled request missing")
}

@(test)
test_proxy_connect_tunnel_with_auth :: proc(t: ^testing.T) {
	server, port, th := start_proxy_server(t, .Connect_Ok)
	defer stop_proxy_server(t, server, th)
	server.expected_auth = "Proxy-Authorization: Basic dTpw"
	conn: Conn
	defer close(&conn)
	url := "http://example.test:8080/hello"
	testing.expect(t, dial_with_options(&conn, url, proxy_test_options(port, .Http, "u", "p")) == nil, "authenticated proxied dial failed")
	proxy_exchange_hello(t, &conn, url)
	testing.expect(t, server.auth_ok, "proxy did not see the expected Basic credentials")
}

@(test)
test_proxy_connect_407_is_auth_error :: proc(t: ^testing.T) {
	server, port, th := start_proxy_server(t, .Connect_407)
	defer stop_proxy_server(t, server, th)
	conn: Conn
	defer close(&conn)
	err := dial_with_options(&conn, "http://example.test:8080/hello", proxy_test_options(port, .Http, "", ""))
	testing.expect_value(t, err, Error(Http_Error.Proxy_Auth_Failed))
}

@(test)
test_proxy_connect_malformed_replies_rejected :: proc(t: ^testing.T) {
	modes := []Proxy_Mode{.Connect_Garbage, .Connect_Oversize}
	for mode in modes {
		server, port, th := start_proxy_server(t, mode)
		conn: Conn
		err := dial_with_options(&conn, "http://example.test:8080/hello", proxy_test_options(port, .Http, "", ""))
		close(&conn)
		testing.expect_value(t, err, Error(Http_Error.Proxy_Protocol))
		stop_proxy_server(t, server, th)
	}
}

@(test)
test_proxy_socks5_noauth_domain_atyp :: proc(t: ^testing.T) {
	server, port, th := start_proxy_server(t, .Socks_NoAuth)
	defer stop_proxy_server(t, server, th)
	conn: Conn
	defer close(&conn)
	url := "http://example.test:8080/hello"
	testing.expect(t, dial_with_options(&conn, url, proxy_test_options(port, .Socks5, "", "")) == nil, "socks5 dial failed")
	proxy_exchange_hello(t, &conn, url)
	testing.expect_value(t, server.atyp_seen, 3)
	testing.expect_value(t, server.domain_seen, "example.test")
}

@(test)
test_proxy_socks5_userpass_ipv4_atyp :: proc(t: ^testing.T) {
	server, port, th := start_proxy_server(t, .Socks_Auth)
	defer stop_proxy_server(t, server, th)
	conn: Conn
	defer close(&conn)
	url := "http://127.0.0.1:18080/hello"
	testing.expect(t, dial_with_options(&conn, url, proxy_test_options(port, .Socks5, "alice", "secret")) == nil, "socks5 auth dial failed")
	proxy_exchange_hello(t, &conn, url)
	testing.expect_value(t, server.atyp_seen, 1)
	testing.expect_value(t, server.user_seen, "alice")
	testing.expect_value(t, server.pass_seen, "secret")
}

@(test)
test_proxy_socks5_malformed_reply_rejected :: proc(t: ^testing.T) {
	server, port, th := start_proxy_server(t, .Socks_Garbage)
	defer stop_proxy_server(t, server, th)
	conn: Conn
	defer close(&conn)
	err := dial_with_options(&conn, "http://example.test:8080/hello", proxy_test_options(port, .Socks5, "", ""))
	testing.expect_value(t, err, Error(Http_Error.Proxy_Protocol))
}

Cancel_After :: struct {
	tok:   ^dial.Cancel_Token,
	delay: time.Duration,
}

cancel_after_thread :: proc(data: rawptr) {
	ca := (^Cancel_After)(data)
	time.sleep(ca.delay)
	dial.cancel_token_cancel(ca.tok)
}

@(test)
test_http_dial_cancel_aborts :: proc(t: ^testing.T) {
	tok: dial.Cancel_Token
	ca := Cancel_After{tok = &tok, delay = 100 * time.Millisecond}
	th := thread.create_and_start_with_data(rawptr(&ca), cancel_after_thread)
	defer {
		thread.join(th)
		thread.destroy(th)
	}
	conn: Conn
	defer close(&conn)
	options := Dial_Options{
		connect_timeout = 10 * time.Second,
		read_timeout = 5 * time.Second,
		write_timeout = 5 * time.Second,
		cancel = &tok,
	}
	started := time.tick_now()
	err := dial_with_options(&conn, "http://192.0.2.1:81/", options)
	elapsed := time.tick_diff(started, time.tick_now())
	testing.expect_value(t, err, Error(Http_Error.Cancelled))
	testing.expect(t, elapsed < 2 * time.Second, "http cancel took too long")
}
