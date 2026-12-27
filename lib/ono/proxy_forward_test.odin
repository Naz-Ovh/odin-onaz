package ono

import "core:fmt"
import "core:strconv"
import "core:strings"
import "core:testing"
import "onaz:net/loop"
import "onaz:ono/middleware"

// Tests of the proxy middleware on a real target app running on its own loops.

Proxy_Test_State :: struct {}

Proxy_Target_State :: struct {
	hits: int,
}

Proxy_Target :: struct {
	app: ^App(Proxy_Target_State),
	rs:  Running_Server(Proxy_Target_State),
	url: string,
}

@(private)
proxy_target_echo :: proc(c: ^Ctx(Proxy_Target_State)) -> Res {
	b := strings.builder_make(c.arena)
	strings.write_string(&b, c.method)
	strings.write_byte(&b, '|')
	strings.write_string(&b, c.path)
	strings.write_byte(&b, '|')
	strings.write_string(&b, c.query)
	strings.write_byte(&b, '\n')
	for h in c.req_headers {
		strings.write_string(&b, h.name)
		strings.write_string(&b, ": ")
		strings.write_string(&b, h.value)
		strings.write_byte(&b, '\n')
	}
	return text(200, strings.to_string(b))
}

@(private)
proxy_target_body :: proc(c: ^Ctx(Proxy_Target_State)) -> Res {
	return bytes(200, "application/octet-stream", c.body)
}

@(private)
proxy_target_bytes :: proc(c: ^Ctx(Proxy_Target_State)) -> Res {
	n_text := param(c, "n") or_return
	n, ok := strconv.parse_int(n_text)
	if !ok || n < 0 || n > 8 * 1024 * 1024 {
		return err(400, "bad size")
	}
	data, aerr := make([]u8, n, c.arena)
	if aerr != nil {
		return err(500, "out of memory")
	}
	for i in 0 ..< n {
		data[i] = u8(i * 7 + (i >> 8))
	}
	return bytes(200, "application/octet-stream", data)
}

@(private)
proxy_target_chunks :: proc(c: ^Ctx(Proxy_Target_State)) -> Res {
	n_text := param(c, "n") or_return
	n, ok := strconv.parse_int(n_text)
	if !ok || n < 0 || n > 8 * 1024 * 1024 {
		return err(400, "bad size")
	}
	if !stream_begin(c, 200, "application/octet-stream") {
		return err(500, "stream")
	}
	chunk_size := 64 * 1024
	chunk := make([]u8, chunk_size, c.arena)
	pos := 0
	for pos < n {
		take := min(chunk_size, n - pos)
		for i in 0 ..< take {
			chunk[i] = u8((pos + i) * 7 + ((pos + i) >> 8))
		}
		if _, werr := write(c, chunk[:take]); werr != .None {
			break
		}
		pos += take
	}
	_ = end(c)
	return streamed()
}

@(private)
proxy_target_chunked :: proc(c: ^Ctx(Proxy_Target_State)) -> Res {
	if !stream_begin(c, 200, "text/plain") {
		return err(500, "stream")
	}
	_, _ = write_str(c, "abc")
	_, _ = write_str(c, "defgh")
	_ = end(c)
	return streamed()
}

@(private)
proxy_target_head_route :: proc(c: ^Ctx(Proxy_Target_State)) -> Res {
	return text(200, "head body")
}

@(private)
proxy_target_nocontent :: proc(c: ^Ctx(Proxy_Target_State)) -> Res {
	return empty(204)
}

@(private)
proxy_target_notmodified :: proc(c: ^Ctx(Proxy_Target_State)) -> Res {
	_ = header(c, "ETag", "\"v1\"")
	return empty(304)
}

@(private)
proxy_target_cookies :: proc(c: ^Ctx(Proxy_Target_State)) -> Res {
	_ = set_cookie(c, Cookie{name = "a", value = "1", path = "/"})
	_ = set_cookie(c, Cookie{name = "b", value = "2", path = "/"})
	return text(200, "cookies")
}

@(private)
proxy_target_hop :: proc(c: ^Ctx(Proxy_Target_State)) -> Res {
	_ = header(c, "Connection", "X-Hop")
	_ = header(c, "X-Hop", "secret")
	_ = header(c, "Keep-Alive", "timeout=5")
	_ = header(c, "Proxy-Authenticate", "Basic")
	return text(200, "hop")
}

@(private)
proxy_target_count :: proc(c: ^Ctx(Proxy_Target_State)) -> Res {
	c.app.hits += 1
	return text(200, fmt.aprintf("%d", c.app.hits, allocator = c.arena))
}

@(private)
proxy_target_start :: proc(t: ^testing.T) -> (tg: Proxy_Target, ok: bool) {
	app := new(App(Proxy_Target_State))
	if app == nil {
		return {}, false
	}
	app^ = app_init(Proxy_Target_State, Proxy_Target_State{})
	get(app, "/echo", proxy_target_echo)
	post(app, "/echo", proxy_target_echo)
	put(app, "/echo", proxy_target_echo)
	all(app, "/body", proxy_target_body)
	get(app, "/bytes/:n", proxy_target_bytes)
	get(app, "/chunks/:n", proxy_target_chunks)
	get(app, "/chunked", proxy_target_chunked)
	get(app, "/head", proxy_target_head_route)
	head(app, "/head", proxy_target_head_route)
	get(app, "/nocontent", proxy_target_nocontent)
	get(app, "/notmodified", proxy_target_notmodified)
	get(app, "/cookies", proxy_target_cookies)
	get(app, "/hop", proxy_target_hop)
	get(app, "/count", proxy_target_count)
	get(app, "/*path", proxy_target_echo)
	rs, serr := start(app, "127.0.0.1", 0, 1)
	if !testing.expect_value(t, serr, loop.Error.None) {
		app_destroy(app)
		free(app)
		return {}, false
	}
	tg = Proxy_Target{app = app, rs = rs, url = fmt.aprintf("http://127.0.0.1:%d", rs.port)}
	return tg, true
}

@(private)
proxy_target_stop :: proc(tg: ^Proxy_Target) {
	if tg.app == nil {
		return
	}
	stop(&tg.rs)
	app_destroy(tg.app)
	free(tg.app)
	if len(tg.url) > 0 {
		delete(tg.url)
	}
	tg^ = {}
}

@(private)
Proxy_Client_Rig :: struct {
	app:    ^App(Proxy_Test_State),
	client: ^Test_Client(Proxy_Test_State),
}

@(private)
proxy_rig_start :: proc(t: ^testing.T, cfg: middleware.Proxy, opts := Test_Options{timeout_ms = 2000}) -> (rig: Proxy_Client_Rig, ok: bool) {
	app := new(App(Proxy_Test_State))
	if app == nil {
		return {}, false
	}
	app^ = app_init(Proxy_Test_State, Proxy_Test_State{})
	all(app, "/api/*", cfg)
	client, cerr := test_client(app, opts)
	if !testing.expect_value(t, cerr, loop.Error.None) {
		if len(app_error(app)) > 0 {
			testing.expectf(t, false, "app error: %s", app_error(app))
		}
		app_destroy(app)
		free(app)
		return {}, false
	}
	return Proxy_Client_Rig{app = app, client = client}, true
}

@(private)
proxy_rig_end :: proc(rig: ^Proxy_Client_Rig) {
	if rig.client != nil {
		test_end(rig.client)
	}
	if rig.app != nil {
		app_destroy(rig.app)
		free(rig.app)
	}
	rig^ = {}
}

@(test)
test_proxy_forwards_strips_and_adds_prefix :: proc(t: ^testing.T) {
	tg, tok := proxy_target_start(t)
	if !tok {
		return
	}
	defer proxy_target_stop(&tg)
	cfg := middleware.Proxy{
		targets = []string{tg.url},
		strip_prefix = "/api",
		add_prefix = "/v1",
	}
	rig, rok := proxy_rig_start(t, cfg)
	if !rok {
		return
	}
	defer proxy_rig_end(&rig)
	a := test_send(rig.client, "GET", "/api/echo?q=1", nil, []Header_Pair{{name = "X-Test", value = "yes"}})
	testing.expect_value(t, a.error, Test_Error.None)
	testing.expect_value(t, a.status, 200)
	body := string(a.body)
	testing.expect(t, strings.has_prefix(body, "GET|/v1/echo|q=1\n"), body)
	testing.expect(t, strings.contains(body, "X-Test: yes\n"), body)
	testing.expect(t, strings.contains(body, "X-Forwarded-Proto: http\n"), body)
	testing.expect(t, strings.contains(body, "X-Forwarded-Host: localhost\n"), body)
	// The target gets the host of the target, not the host of the client.
	testing.expect(t, strings.contains(body, "Host: 127.0.0.1:"), body)
}

@(test)
test_proxy_keeps_encoded_path_and_query :: proc(t: ^testing.T) {
	tg, tok := proxy_target_start(t)
	if !tok {
		return
	}
	defer proxy_target_stop(&tg)
	cfg := middleware.Proxy{targets = []string{tg.url}, strip_prefix = "/api"}
	rig, rok := proxy_rig_start(t, cfg)
	if !rok {
		return
	}
	defer proxy_rig_end(&rig)
	a := test_send(rig.client, "GET", "/api/a%2Fb/c%20d?x=%2F&y=1")
	testing.expect_value(t, a.error, Test_Error.None)
	testing.expect_value(t, a.status, 200)
	body := string(a.body)
	testing.expect(t, strings.has_prefix(body, "GET|/a%2Fb/c%20d|x=%2F&y=1\n"), body)
}

@(test)
test_proxy_refuses_path_traversal :: proc(t: ^testing.T) {
	tg, tok := proxy_target_start(t)
	if !tok {
		return
	}
	defer proxy_target_stop(&tg)
	cfg := middleware.Proxy{targets = []string{tg.url}, strip_prefix = "/api", add_prefix = "/v1"}
	rig, rok := proxy_rig_start(t, cfg)
	if !rok {
		return
	}
	defer proxy_rig_end(&rig)
	bad := []string{
		"/api/../secret",
		"/api/%2e%2e/secret",
		"/api/%2E%2E%2Fsecret",
		"/api/a/../../secret",
		"/api/..%5csecret",
		"/api/%2e%2e/%2e%2e/x",
	}
	for path in bad {
		a := test_send(rig.client, "GET", path)
		testing.expectf(t, a.error == Test_Error.None && a.status == 400, "%s: status %d error %v", path, a.status, a.error)
	}
	// A dot segment that stays inside the prefix is passed on as the client sent it.
	a := test_send(rig.client, "GET", "/api/a/../b")
	testing.expect_value(t, a.status, 200)
	testing.expect(t, strings.has_prefix(string(a.body), "GET|/v1/a/../b|"), string(a.body))
}

@(test)
test_proxy_host_setting :: proc(t: ^testing.T) {
	tg, tok := proxy_target_start(t)
	if !tok {
		return
	}
	defer proxy_target_stop(&tg)
	cfg := middleware.Proxy{targets = []string{tg.url}, strip_prefix = "/api", host = "keep"}
	rig, rok := proxy_rig_start(t, cfg)
	if !rok {
		return
	}
	defer proxy_rig_end(&rig)
	a := test_send(rig.client, "GET", "/api/echo", nil, []Header_Pair{{name = "Host", value = "front.example"}})
	testing.expect_value(t, a.error, Test_Error.None)
	testing.expect(t, strings.contains(string(a.body), "Host: front.example\n"), string(a.body))
	testing.expect(t, !strings.contains(string(a.body), "Host: 127.0.0.1:"), string(a.body))
	proxy_rig_end(&rig)

	cfg2 := middleware.Proxy{targets = []string{tg.url}, strip_prefix = "/api", host = "fixed.example"}
	rig2, rok2 := proxy_rig_start(t, cfg2)
	if !rok2 {
		return
	}
	defer proxy_rig_end(&rig2)
	b := test_send(rig2.client, "GET", "/api/echo", nil, []Header_Pair{{name = "Host", value = "front.example"}})
	testing.expect_value(t, b.error, Test_Error.None)
	testing.expect(t, strings.contains(string(b.body), "Host: fixed.example\n"), string(b.body))
}

@(test)
test_proxy_request_and_response_callbacks :: proc(t: ^testing.T) {
	tg, tok := proxy_target_start(t)
	if !tok {
		return
	}
	defer proxy_target_stop(&tg)
	cfg := middleware.Proxy{
		targets = []string{tg.url},
		strip_prefix = "/api",
		on_request = proc(r: ^Request, up: ^middleware.Proxy_Request) {
			_ = r
			up.method = "PUT"
			up.path = "/echo?changed=1"
			append(&up.headers, Header_Pair{name = "X-Added", value = "yes"})
		},
		on_response = proc(r: ^Request, down: ^middleware.Proxy_Response) {
			_ = r
			down.status = 201
			append(&down.headers, Header_Pair{name = "X-Down", value = "yes"})
		},
	}
	rig, rok := proxy_rig_start(t, cfg)
	if !rok {
		return
	}
	defer proxy_rig_end(&rig)
	a := test_send(rig.client, "GET", "/api/echo")
	testing.expect_value(t, a.error, Test_Error.None)
	testing.expect_value(t, a.status, 201)
	value, has := test_header(&a, "X-Down")
	testing.expect(t, has && value == "yes", "down header")
	body := string(a.body)
	testing.expect(t, strings.has_prefix(body, "PUT|/echo|changed=1\n"), body)
	testing.expect(t, strings.contains(body, "X-Added: yes\n"), body)
}

@(test)
test_proxy_request_hop_headers_are_removed :: proc(t: ^testing.T) {
	tg, tok := proxy_target_start(t)
	if !tok {
		return
	}
	defer proxy_target_stop(&tg)
	cfg := middleware.Proxy{targets = []string{tg.url}, strip_prefix = "/api"}
	rig, rok := proxy_rig_start(t, cfg)
	if !rok {
		return
	}
	defer proxy_rig_end(&rig)
	headers := []Header_Pair{
		{name = "Connection", value = "X-Client-Hop, X-Forwarded-For"},
		{name = "X-Client-Hop", value = "secret"},
		{name = "Keep-Alive", value = "timeout=5"},
		{name = "Proxy-Authorization", value = "Basic c2VjcmV0"},
		{name = "TE", value = "trailers"},
		{name = "Trailer", value = "X-T"},
		{name = "X-Kept", value = "yes"},
		{name = "X-Forwarded-For", value = "6.6.6.6"},
	}
	a := test_send(rig.client, "GET", "/api/echo", nil, headers)
	testing.expect_value(t, a.error, Test_Error.None)
	body := string(a.body)
	for gone in ([]string{"X-Client-Hop", "Keep-Alive", "Proxy-Authorization", "TE: ", "Trailer", "Connection:", "6.6.6.6"}) {
		testing.expectf(t, !strings.contains(body, gone), "%s must be removed: %s", gone, body)
	}
	testing.expect(t, strings.contains(body, "X-Kept: yes\n"), body)
	testing.expect(t, strings.contains(body, "X-Forwarded-Proto: http\n"), body)
}

@(test)
test_proxy_response_headers_and_cookies :: proc(t: ^testing.T) {
	tg, tok := proxy_target_start(t)
	if !tok {
		return
	}
	defer proxy_target_stop(&tg)
	cfg := middleware.Proxy{targets = []string{tg.url}, strip_prefix = "/api"}
	rig, rok := proxy_rig_start(t, cfg)
	if !rok {
		return
	}
	defer proxy_rig_end(&rig)
	a := test_send(rig.client, "GET", "/api/hop")
	testing.expect_value(t, a.error, Test_Error.None)
	testing.expect_value(t, a.status, 200)
	testing.expect_value(t, string(a.body), "hop")
	_, has_hop := test_header(&a, "X-Hop")
	_, has_keep := test_header(&a, "Keep-Alive")
	_, has_proxy := test_header(&a, "Proxy-Authenticate")
	testing.expect(t, !has_hop && !has_keep && !has_proxy, "response hop headers must be removed")

	b := test_send(rig.client, "GET", "/api/cookies")
	testing.expect_value(t, b.error, Test_Error.None)
	testing.expect_value(t, b.status, 200)
	cookies := 0
	for h in b.headers {
		if eq_ci_ascii(h.name, "Set-Cookie") {
			cookies += 1
		}
	}
	testing.expect_value(t, cookies, 2)
}

@(test)
test_proxy_body_forwarding_chunked_and_head :: proc(t: ^testing.T) {
	tg, tok := proxy_target_start(t)
	if !tok {
		return
	}
	defer proxy_target_stop(&tg)
	cfg := middleware.Proxy{targets = []string{tg.url}, strip_prefix = "/api"}
	rig, rok := proxy_rig_start(t, cfg)
	if !rok {
		return
	}
	defer proxy_rig_end(&rig)
	payload := make([]u8, 200_000)
	defer delete(payload)
	for i in 0 ..< len(payload) {
		payload[i] = u8(i * 13 + 5)
	}
	a := test_send(rig.client, "POST", "/api/body", payload)
	testing.expect_value(t, a.error, Test_Error.None)
	testing.expect_value(t, a.status, 200)
	testing.expect_value(t, len(a.body), len(payload))
	testing.expect(t, string(a.body) == string(payload), "body must match")

	b := test_send(rig.client, "GET", "/api/chunked")
	testing.expect_value(t, b.error, Test_Error.None)
	testing.expect_value(t, b.status, 200)
	testing.expect_value(t, string(b.body), "abcdefgh")

	c := test_send(rig.client, "HEAD", "/api/head")
	testing.expect_value(t, c.error, Test_Error.None)
	testing.expect_value(t, c.status, 200)
	length, has_len := test_header(&c, "Content-Length")
	testing.expect(t, has_len && length == "9", "HEAD keeps the length of the target answer")
	testing.expect_value(t, len(c.body), 0)

	d := test_send(rig.client, "GET", "/api/nocontent")
	testing.expect_value(t, d.error, Test_Error.None)
	testing.expect_value(t, d.status, 204)
	testing.expect_value(t, len(d.body), 0)

	e := test_send(rig.client, "GET", "/api/notmodified")
	testing.expect_value(t, e.error, Test_Error.None)
	testing.expect_value(t, e.status, 304)
	testing.expect_value(t, len(e.body), 0)
	tag, has_tag := test_header(&e, "ETag")
	testing.expect(t, has_tag && tag == "\"v1\"", "304 keeps ETag")
}

@(test)
test_proxy_websocket_is_501 :: proc(t: ^testing.T) {
	tg, tok := proxy_target_start(t)
	if !tok {
		return
	}
	defer proxy_target_stop(&tg)
	cfg := middleware.Proxy{targets = []string{tg.url}, strip_prefix = "/api"}
	rig, rok := proxy_rig_start(t, cfg)
	if !rok {
		return
	}
	defer proxy_rig_end(&rig)
	a := test_send(rig.client, "GET", "/api/echo", nil, []Header_Pair{
		{name = "Connection", value = "Upgrade"},
		{name = "Upgrade", value = "websocket"},
	})
	testing.expect_value(t, a.error, Test_Error.None)
	testing.expect_value(t, a.status, 501)
}

@(test)
test_proxy_https_and_bad_targets_fail_at_start :: proc(t: ^testing.T) {
	bad := []middleware.Proxy{
		{},
		{targets = []string{"https://example.test"}},
		{targets = []string{"ftp://example.test"}},
		{targets = []string{"http://bad host:80"}},
		{targets = []string{"http://127.0.0.1:80"}, strip_prefix = "api"},
		{targets = []string{"http://127.0.0.1:80"}, add_prefix = "/v1/../x"},
		{targets = []string{"http://127.0.0.1:80"}, host = "bad host"},
	}
	for cfg, i in bad {
		app := app_init(Proxy_Test_State, Proxy_Test_State{})
		all(&app, "/api/*", cfg)
		client, err := test_client(&app, Test_Options{timeout_ms = 500})
		testing.expectf(t, err == .Invalid && len(app_error(&app)) > 0, "case %d: %v %q", i, err, app_error(&app))
		if err == .None {
			test_end(client)
		}
		if i == 1 {
			testing.expect(t, strings.contains(app_error(&app), "https"), app_error(&app))
			testing.expect(t, strings.contains(app_error(&app), "TLS"), app_error(&app))
		}
		app_destroy(&app)
	}
}

@(test)
test_proxy_skip_and_error_handler :: proc(t: ^testing.T) {
	tg, tok := proxy_target_start(t)
	if !tok {
		return
	}
	defer proxy_target_stop(&tg)
	app := app_init(Proxy_Test_State, Proxy_Test_State{})
	defer app_destroy(&app)
	use(&app, middleware.Proxy{
		targets = []string{tg.url},
		strip_prefix = "/api",
		skip = proc(r: ^Request) -> bool {
			return r.path == "/local"
		},
	})
	on_error(&app, proc(c: ^Ctx(Proxy_Test_State), e: Http_Error) -> Res {
		_ = header(c, "X-Error", "yes")
		return text(e.status, fmt.aprintf("err %d", e.status, allocator = c.arena))
	})
	get(&app, "/local", proc(c: ^Ctx(Proxy_Test_State)) -> Res {
		return text(200, "local")
	})
	client, cerr := test_client(&app, Test_Options{timeout_ms = 2000})
	if !testing.expect_value(t, cerr, loop.Error.None) {
		return
	}
	defer test_end(client)
	a := test_send(client, "GET", "/local")
	testing.expect_value(t, a.error, Test_Error.None)
	testing.expect_value(t, a.status, 200)
	testing.expect_value(t, string(a.body), "local")
	b := test_send(client, "GET", "/api/echo")
	testing.expect_value(t, b.error, Test_Error.None)
	testing.expect_value(t, b.status, 200)
	// Stop the target, then the proxy must answer 502 through the error handler.
	proxy_target_stop(&tg)
	c := test_send(client, "GET", "/api/echo")
	testing.expect_value(t, c.error, Test_Error.None)
	testing.expect_value(t, c.status, 502)
	testing.expect_value(t, string(c.body), "err 502")
	value, has := test_header(&c, "X-Error")
	testing.expect(t, has && value == "yes", "error handler header")
}

@(test)
test_proxy_forwarded_headers_only_trust_client_behind_proxy :: proc(t: ^testing.T) {
	tg, tok := proxy_target_start(t)
	if !tok {
		return
	}
	defer proxy_target_stop(&tg)
	// Untrusted test client: forged X-Forwarded-* must not reach the target.
	cfg := middleware.Proxy{targets = []string{tg.url}, strip_prefix = "/api"}
	rig, rok := proxy_rig_start(t, cfg)
	if !rok {
		return
	}
	a := test_send(rig.client, "GET", "/api/echo", nil, []Header_Pair{
		{name = "X-Forwarded-For", value = "6.6.6.6"},
		{name = "X-Forwarded-Proto", value = "https"},
		{name = "X-Forwarded-Host", value = "evil.example"},
	})
	testing.expect_value(t, a.error, Test_Error.None)
	body := string(a.body)
	testing.expect(t, !strings.contains(body, "6.6.6.6"), body)
	testing.expect(t, !strings.contains(body, "https"), body)
	testing.expect(t, !strings.contains(body, "evil.example"), body)
	testing.expect(t, strings.contains(body, "X-Forwarded-Proto: http\n"), body)
	proxy_rig_end(&rig)

	// Trusted unix peer: the values of the client count.
	forged := App_Options{trusted_proxies = []string{"unix"}}
	app := app_init(Proxy_Test_State, Proxy_Test_State{}, forged)
	defer app_destroy(&app)
	all(&app, "/api/*", middleware.Proxy{targets = []string{tg.url}, strip_prefix = "/api"})
	client, cerr := test_client(&app, Test_Options{timeout_ms = 2000})
	if !testing.expect_value(t, cerr, loop.Error.None) {
		return
	}
	defer test_end(client)
	b := test_send(client, "GET", "/api/echo", nil, []Header_Pair{
		{name = "X-Forwarded-For", value = "203.0.113.9"},
		{name = "X-Forwarded-Proto", value = "https"},
		{name = "X-Forwarded-Host", value = "app.example"},
	})
	testing.expect_value(t, b.error, Test_Error.None)
	body2 := string(b.body)
	testing.expect(t, strings.contains(body2, "X-Forwarded-For: 203.0.113.9\n"), body2)
	testing.expect(t, strings.contains(body2, "X-Forwarded-Proto: https\n"), body2)
	testing.expect(t, strings.contains(body2, "X-Forwarded-Host: app.example\n"), body2)
}
