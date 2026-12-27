package ono

import "onaz:ono/middleware"
import "core:mem"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:testing"
import jwt "onaz:crypto/jwt"
import "onaz:net/http/multipart"
import "onaz:net/sse"
import "onaz:ratelimit"

JWT_TEST_SECRET :: "ono-batteries-jwt-secret-key-0123456789"
JWT_TEST_NOW :: i64(1_700_000_000)

@(private)
batteries_secret :: proc(s: string) -> []u8 {
	return transmute([]u8)s
}

@(private)
batteries_jwt_config :: proc() -> middleware.Jwt {
	opts := jwt.Verify_Options{
		now_unix = JWT_TEST_NOW,
		validate_exp = true,
		validate_nbf = true,
		issuer = "issuer",
	}
	key := jwt.Key(jwt.hmac_key_prepare(batteries_secret(JWT_TEST_SECRET)))
	return middleware.Jwt{algorithm = .HS256, key = key, verify_options = opts}
}

@(private)
batteries_auth_req :: proc(port: int, path, scheme, tok: string) -> Test_Response {
	req := strings.concatenate([]string{
		"GET ", path, " HTTP/1.1\r\nHost: x\r\nAuthorization: ", scheme, " ", tok,
		"\r\nConnection: close\r\n\r\n",
	}, context.allocator)
	defer delete(req, context.allocator)
	return raw_request(port, req)
}

@(private)
batteries_jwt_mw :: proc(c: ^Ctx(Test_State)) -> Res {
	return jwt_auth_middleware(c, batteries_jwt_config())
}

@(private)
Batteries_Jwt_Body :: struct {
	sub:      string `json:"sub"`,
	iss:      string `json:"iss"`,
	verified: bool   `json:"verified"`,
	payload:  string `json:"payload"`,
}

@(private)
batteries_jwt_handler :: proc(c: ^Ctx(Test_State)) -> Res {
	return json(c, 200, Batteries_Jwt_Body{
		c.jwt_claims.sub, c.jwt_claims.iss, c.jwt_verified, string(c.jwt_payload),
	})
}

@(private)
batteries_direct_file :: proc(c: ^Ctx(Test_State)) -> Res {
	return send_file(c, c.app.name)
}

@(private)
batteries_missing_file :: proc(c: ^Ctx(Test_State)) -> Res {
	_ = c
	return send_file(c, "/ono/definitely/missing/file.txt")
}

@(private)
batteries_make_bytes :: proc(size: int) -> []u8 {
	data := make([]u8, size, context.allocator)
	for i in 0 ..< size {
		data[i] = u8('A' + i % 26)
	}
	return data
}

@(test)
test_batteries_send_file_and_static_dir :: proc(t: ^testing.T) {
	dir, derr := os.make_directory_temp("", "onaz-ono-static-*", context.allocator)
	if !testing.expectf(t, derr == nil, "make temp dir: %v", derr) {
		return
	}
	defer {
		_ = os.remove_all(dir)
		delete(dir, context.allocator)
	}
	file_path, _ := strings.concatenate([]string{dir, "/sample.txt"}, context.allocator)
	defer delete(file_path, context.allocator)
	static_file, _ := strings.concatenate([]string{dir, "/hello.txt"}, context.allocator)
	defer delete(static_file, context.allocator)
	content := batteries_make_bytes(1024)
	defer delete(content)
	if !testing.expectf(t, os.write_entire_file(file_path, content) == nil, "write sample") {
		return
	}
	if !testing.expectf(t, os.write_entire_file(static_file, "hello static") == nil, "write static") {
		return
	}

	app := app_init(Test_State, Test_State{name = file_path})
	defer app_destroy(&app)
	get(&app, "/direct", batteries_direct_file)
	get(&app, "/missing", batteries_missing_file)
	testing.expect(t, static_dir(&app, "/static", dir), "static_dir registration")
	rs, err := start(&app, "127.0.0.1", 0)
	if err != .None {
		testing.expectf(t, false, "start failed: %v", err)
		return
	}
	defer stop(&rs)
	res := raw_request(rs.port, "GET /direct HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n")
	testing.expectf(t, res.ok && res.status == 200, "direct status=%d", res.status)
	if res.ok && res.status == 200 {
		testing.expect_value(t, res.body_len, len(content))
		same := res.body_len == len(content)
		if same {
			for b, i in res.body[:res.body_len] {
				if b != content[i] {
					same = false
					break
				}
			}
		}
		testing.expect(t, same, "file body mismatch")
	}
	etag, has_etag := resp_header(&res, "ETag")
	testing.expect(t, has_etag && len(etag) > 4, "etag header")
	etag_copy, _ := strings.clone(etag, context.allocator)
	defer delete(etag_copy, context.allocator)
	range_req := "GET /direct HTTP/1.1\r\nHost: x\r\nRange: bytes=10-19\r\nConnection: close\r\n\r\n"
	res = raw_request(rs.port, range_req)
	testing.expectf(t, res.ok && res.status == 206, "range status=%d", res.status)
	if res.ok && res.status == 206 {
		testing.expect_value(t, string(res.body[:res.body_len]), string(content[10:20]))
		cr, has_cr := resp_header(&res, "Content-Range")
		testing.expect(t, has_cr && cr == "bytes 10-19/1024", "content-range")
	}
	etag_req := strings.concatenate([]string{
		"GET /direct HTTP/1.1\r\nHost: x\r\nIf-None-Match: ", etag_copy,
		"\r\nConnection: close\r\n\r\n",
	}, context.allocator)
	defer delete(etag_req, context.allocator)
	res = raw_request(rs.port, etag_req)
	testing.expectf(t, res.ok && res.status == 304, "304 status=%d", res.status)

	res = raw_request(rs.port, "GET /missing HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n")
	testing.expectf(t, res.ok && res.status == 404, "missing status=%d", res.status)
	res = raw_request(rs.port, "GET /static/hello.txt HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n")
	expect_ok(t, &res, 200, "hello static")
	res = raw_request(rs.port, "GET /static/%2e%2e/escape.txt HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n")
	testing.expectf(t, res.ok && res.status == 403, "traversal status=%d", res.status)
	res = raw_request(rs.port, "GET /static/..%2fescape.txt HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n")
	testing.expectf(t, res.ok && res.status == 403, "encoded traversal status=%d", res.status)
	res = raw_request(rs.port, "GET /static/nope.txt HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n")
	testing.expectf(t, res.ok && res.status == 404, "static missing status=%d", res.status)
}

@(test)
test_batteries_jwt_auth :: proc(t: ^testing.T) {
	app := app_init(Test_State, Test_State{})
	defer app_destroy(&app)
	get(&app, "/protected", batteries_jwt_handler, batteries_jwt_mw)
	rs, err := start(&app, "127.0.0.1", 0)
	if err != .None {
		testing.expectf(t, false, "start failed: %v", err)
		return
	}
	defer stop(&rs)
	key := jwt.Key(jwt.hmac_key_prepare(batteries_secret(JWT_TEST_SECRET)))
	valid_tok, verr := jwt.sign_claims(.HS256, key, jwt.Claims{
		iss = "issuer",
		sub = "user-1",
		exp = JWT_TEST_NOW + 60,
		has_exp = true,
	}, "kid-1")
	testing.expect_value(t, verr, jwt.Error.None)
	defer delete(valid_tok)
	expired_tok, eerr := jwt.sign_claims(.HS256, key, jwt.Claims{
		iss = "issuer",
		sub = "expired",
		exp = JWT_TEST_NOW - 10,
		has_exp = true,
	}, "kid-1")
	testing.expect_value(t, eerr, jwt.Error.None)
	defer delete(expired_tok)
	other_key := jwt.Key(jwt.hmac_key_prepare(batteries_secret("wrong-secret-key-0123456789")))
	tampered_tok, terr := jwt.sign_claims(.HS256, other_key, jwt.Claims{
		iss = "issuer",
		sub = "user-1",
		exp = JWT_TEST_NOW + 60,
		has_exp = true,
	}, "kid-1")
	testing.expect_value(t, terr, jwt.Error.None)
	defer delete(tampered_tok)

	res := raw_request(rs.port, "GET /protected HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n")
	testing.expectf(t, res.ok && res.status == 401, "missing token status=%d", res.status)

	res = batteries_auth_req(rs.port, "/protected", "Basic", valid_tok)
	testing.expectf(t, res.ok && res.status == 401, "bad scheme status=%d", res.status)

	cases := [3]struct{ label, tok: string }{
		{"valid", valid_tok}, {"expired", expired_tok}, {"tampered", tampered_tok},
	}
	for tc in cases {
		res = batteries_auth_req(rs.port, "/protected", "Bearer", tc.tok)
		if tc.label == "valid" {
			testing.expectf(t, res.ok && res.status == 200, "valid token status=%d", res.status)
			if res.ok && res.status == 200 {
				body := string(res.body[:res.body_len])
				testing.expect(t, contains_sub(body, `"sub":"user-1"`), "claims sub")
				testing.expect(t, contains_sub(body, `"iss":"issuer"`), "claims iss")
				testing.expect(t, contains_sub(body, `"verified":true`), "claims verified")
				testing.expect(t, contains_sub(body, `"payload":`), "payload")
			}
		} else {
			testing.expectf(t, res.ok && res.status == 401, "%s token status=%d", tc.label, res.status)
		}
	}
}

@(private)
Batteries_Rate_State :: struct {
	limiter: ratelimit.Keyed_Limiter,
}

@(private)
batteries_rate_key :: proc(c: ^Ctx(Batteries_Rate_State)) -> string {
	return req_header(c, "X-Client")
}

@(private)
batteries_rate_now :: proc() -> i64 {
	return 0
}

@(private)
batteries_rate_mw :: proc(c: ^Ctx(Batteries_Rate_State)) -> Res {
	cfg := Rate_Limit_Config(Batteries_Rate_State){
		limiter = &c.app.limiter,
		key_fn = batteries_rate_key,
		now_ns_fn = batteries_rate_now,
	}
	return ratelimit_middleware(c, cfg)
}

@(private)
batteries_rate_handler :: proc(c: ^Ctx(Batteries_Rate_State)) -> Res {
	_ = c
	return text(200, "ok")
}

@(test)
test_batteries_ratelimit_middleware :: proc(t: ^testing.T) {
	app := app_init(Batteries_Rate_State, Batteries_Rate_State{})
	defer app_destroy(&app)
	rate, rok := ratelimit.rate_per_second(1, 2)
	testing.expect(t, rok, "rate constructor")
	if !testing.expect(t, ratelimit.keyed_init(&app.state.limiter, rate, 16), "keyed init") {
		return
	}
	defer ratelimit.keyed_destroy(&app.state.limiter)
	get(&app, "/limited", batteries_rate_handler, batteries_rate_mw)
	rs, err := start(&app, "127.0.0.1", 0)
	if err != .None {
		testing.expectf(t, false, "start failed: %v", err)
		return
	}
	defer stop(&rs)
	for i in 0 ..< 3 {
		res := raw_request(rs.port, "GET /limited HTTP/1.1\r\nHost: x\r\nX-Client: alpha\r\nConnection: close\r\n\r\n")
		testing.expectf(t, res.ok && res.status == 200, "burst %d status=%d", i, res.status)
		_, has_rem := resp_header(&res, "X-RateLimit-Remaining")
		testing.expect(t, has_rem, "allowed remaining header")
		if i == 0 {
			rem, _ := resp_header(&res, "X-RateLimit-Remaining")
			testing.expect_value(t, rem, "2")
		}
	}
	res := raw_request(rs.port, "GET /limited HTTP/1.1\r\nHost: x\r\nX-Client: alpha\r\nConnection: close\r\n\r\n")
	testing.expectf(t, res.ok && res.status == 429, "denied status=%d", res.status)
	retry, has_retry := resp_header(&res, "Retry-After")
	testing.expect(t, has_retry && len(retry) > 0, "retry-after header")
	rem, has_rem := resp_header(&res, "X-RateLimit-Remaining")
	testing.expect(t, has_rem && rem == "0", "denied remaining header")
	res = raw_request(rs.port, "GET /limited HTTP/1.1\r\nHost: x\r\nX-Client: beta\r\nConnection: close\r\n\r\n")
	testing.expectf(t, res.ok && res.status == 200, "other key status=%d", res.status)
}

@(private)
Batteries_Multipart_Body :: struct {
	title:        string `json:"title"`,
	filename:     string `json:"filename"`,
	content_type: string `json:"content_type"`,
	size:         int    `json:"size"`,
	zero_copy:    bool   `json:"zero_copy"`,
}

@(private)
batteries_multipart_handler :: proc(c: ^Ctx(Test_State)) -> Res {
	form, ferr := multipart_form(c)
	if ferr != .None {
		return err(400, "invalid multipart")
	}
	defer multipart.form_destroy(&form)
	value, vok := multipart.form_value(&form, "title")
	file, fok := multipart.form_file(&form, "upload")
	if !vok || !fok {
		return err(400, "missing part")
	}
	zero_copy := false
	if len(file.body) > 0 && len(c.body) > 0 {
		base := uintptr(raw_data(c.body))
		ptr := uintptr(raw_data(file.body))
		zero_copy = ptr >= base && ptr < base + uintptr(len(c.body))
	}
	return json(c, 200, Batteries_Multipart_Body{
		title = value,
		filename = file.filename,
		content_type = file.content_type,
		size = len(file.body),
		zero_copy = zero_copy,
	})
}

@(private)
batteries_post_raw :: proc(port: int, path, content_type: string, payload: []u8) -> Test_Response {
	b := strings.builder_make()
	defer strings.builder_destroy(&b)
	strings.write_string(&b, "POST ")
	strings.write_string(&b, path)
	strings.write_string(&b, " HTTP/1.1\r\nHost: x\r\nContent-Type: ")
	strings.write_string(&b, content_type)
	strings.write_string(&b, "\r\nContent-Length: ")
	len_buf: [32]u8
	strings.write_string(&b, strconv.write_int(len_buf[:], i64(len(payload)), 10))
	strings.write_string(&b, "\r\nConnection: close\r\n\r\n")
	head := strings.to_string(b)
	buf := make([]u8, len(head) + len(payload), context.allocator)
	defer delete(buf, context.allocator)
	copy(buf[:len(head)], transmute([]u8)head)
	copy(buf[len(head):], payload)
	return raw_request(port, transmute(string)buf)
}

@(test)
test_batteries_multipart_form :: proc(t: ^testing.T) {
	app := app_init(Test_State, Test_State{})
	defer app_destroy(&app)
	post(&app, "/upload", batteries_multipart_handler)
	rs, err := start(&app, "127.0.0.1", 0)
	if err != .None {
		testing.expectf(t, false, "start failed: %v", err)
		return
	}
	defer stop(&rs)
	body: [dynamic]u8
	defer delete(body)
	w: multipart.Writer
	testing.expect_value(t, multipart.writer_init(&w, &body, "ono-battery-boundary"), multipart.Error.None)
	field := transmute([]u8)string("hello field")
	testing.expect_value(t, multipart.writer_write_field(&w, "title", field), multipart.Error.None)
	bin := []u8{0, 1, 2, 127, 128, 254, 255, 42}
	ferr := multipart.writer_write_file(&w, "upload", "blob.bin", "application/octet-stream", bin)
	testing.expect_value(t, ferr, multipart.Error.None)
	testing.expect_value(t, multipart.writer_close(&w), multipart.Error.None)
	ct, cerr := multipart.writer_content_type(&w, context.allocator)
	testing.expect_value(t, cerr, multipart.Error.None)
	defer delete(ct, context.allocator)

	res := batteries_post_raw(rs.port, "/upload", ct, body[:])
	testing.expectf(t, res.ok && res.status == 200, "multipart status=%d", res.status)
	if res.ok && res.status == 200 {
		got := string(res.body[:res.body_len])
		testing.expect(t, contains_sub(got, `"title":"hello field"`), "field value")
		testing.expect(t, contains_sub(got, `"filename":"blob.bin"`), "filename")
		testing.expect(t, contains_sub(got, `"content_type":"application/octet-stream"`), "part content type")
		testing.expect(t, contains_sub(got, `"size":8`), "binary size")
		testing.expect(t, contains_sub(got, `"zero_copy":true`), "zero-copy view")
	}
	bad := batteries_post_raw(rs.port, "/upload", "text/plain", transmute([]u8)string("not multipart"))
	testing.expectf(t, bad.ok && bad.status == 400, "bad multipart status=%d", bad.status)
}

@(private)
batteries_sse_handler :: proc(c: ^Ctx(Test_State)) -> Res {
	if !sse_begin(c) {
		return err(500, "sse begin failed")
	}
	_ = sse_comment(c, "keep-alive")
	_ = sse_send(c, sse.Event{
		event = "greet", data = "hello\nworld", id = "1", has_id = true,
		retry_ms = 1500, has_retry = true,
	})
	_ = sse_send(c, sse.Event{event = "done", data = "bye"})
	_ = end(c)
	return streamed()
}

@(test)
test_batteries_sse_helpers :: proc(t: ^testing.T) {
	app := app_init(Test_State, Test_State{})
	defer app_destroy(&app)
	get(&app, "/events", batteries_sse_handler)
	rs, err := start(&app, "127.0.0.1", 0)
	if err != .None {
		testing.expectf(t, false, "start failed: %v", err)
		return
	}
	defer stop(&rs)
	raw := raw_request(rs.port, "GET /events HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n")
	testing.expectf(t, raw.ok && raw.status == 200, "sse raw status=%d", raw.status)
	ct, has_ct := resp_header(&raw, "Content-Type")
	testing.expect(t, has_ct && ct == "text/event-stream; charset=utf-8", "sse content type")
	cc, has_cc := resp_header(&raw, "Cache-Control")
	testing.expect(t, has_cc && cc == "no-cache", "sse cache control")
	raw_body := string(raw.body[:raw.body_len])
	testing.expect(t, contains_sub(raw_body, ": keep-alive"), "sse comment")
	testing.expect(t, contains_sub(raw_body, "event: greet"), "sse event frame")
	url_buf := strings.builder_make()
	defer strings.builder_destroy(&url_buf)
	strings.write_string(&url_buf, "http://127.0.0.1:")
	port_buf: [24]u8
	strings.write_string(&url_buf, strconv.write_int(port_buf[:], i64(rs.port), 10))
	strings.write_string(&url_buf, "/events")
	url := strings.to_string(url_buf)
	s, serr := sse.connect(url)
	testing.expect_value(t, serr, sse.Error.None)
	if serr == .None {
		defer sse.stream_close(&s)
		testing.expect_value(t, s.status, u16(200))
		ev1: sse.Event
		ok1, err1 := sse.stream_next(&s, &ev1)
		if testing.expect(t, ok1 && err1 == sse.Error.None, "first sse event") {
			testing.expect_value(t, ev1.event, "greet")
			testing.expect_value(t, ev1.data, "hello\nworld")
			testing.expect_value(t, ev1.id, "1")
			testing.expect_value(t, ev1.has_id, true)
			testing.expect_value(t, ev1.retry_ms, i64(1500))
			testing.expect_value(t, ev1.has_retry, true)
		}
		ev2: sse.Event
		ok2, err2 := sse.stream_next(&s, &ev2)
		if testing.expect(t, ok2 && err2 == sse.Error.None, "second sse event") {
			testing.expect_value(t, ev2.event, "done")
			testing.expect_value(t, ev2.data, "bye")
		}
		ev3: sse.Event
		ok3, err3 := sse.stream_next(&s, &ev3)
		testing.expect(t, !ok3 && err3 == sse.Error.Eof, "sse stream end")
	}
}

@(private)
Batteries_Json_Payload :: struct {
	title: string   `json:"title"`,
	count: int      `json:"count"`,
	tags:  []string `json:"tags"`,
}

@(private)
batteries_json_handler :: proc(c: ^Ctx(Test_State)) -> Res {
	v := bind_json(c, Batteries_Json_Payload) or_return
	return json(c, 201, v)
}

@(test)
test_batteries_json_njson_roundtrip :: proc(t: ^testing.T) {
	app := app_init(Test_State, Test_State{})
	defer app_destroy(&app)
	post(&app, "/json", batteries_json_handler)
	rs, err := start(&app, "127.0.0.1", 0)
	if err != .None {
		testing.expectf(t, false, "start failed: %v", err)
		return
	}
	defer stop(&rs)
	payload := transmute([]u8)string(`{"title":"njson","count":7,"tags":["a","b"]}`)
	res := batteries_post_raw(rs.port, "/json", "application/json", payload)
	testing.expectf(t, res.ok && res.status == 201, "json status=%d", res.status)
	if res.ok && res.status == 201 {
		got := string(res.body[:res.body_len])
		testing.expect(t, contains_sub(got, `"title":"njson"`), "json title")
		testing.expect(t, contains_sub(got, `"count":7`), "json count")
		testing.expect(t, contains_sub(got, `"tags":["a","b"]`), "json tags")
	}
	bad := batteries_post_raw(rs.port, "/json", "application/json", transmute([]u8)string(`{bad}`))
	testing.expectf(t, bad.ok && bad.status == 400, "invalid json status=%d", bad.status)
}

@(test)
test_batteries_zero_leaks_tracking_allocator :: proc(t: ^testing.T) {
	dir, derr := os.make_directory_temp("", "onaz-ono-leak-*", context.allocator)
	if !testing.expectf(t, derr == nil, "make temp dir: %v", derr) {
		return
	}
	defer {
		_ = os.remove_all(dir)
		delete(dir, context.allocator)
	}
	file_path, _ := strings.concatenate([]string{dir, "/file.txt"}, context.allocator)
	defer delete(file_path, context.allocator)
	if !testing.expectf(t, os.write_entire_file(file_path, "leak-file") == nil, "write file") {
		return
	}
	tracking: mem.Tracking_Allocator
	mem.tracking_allocator_init(&tracking, context.allocator)
	defer mem.tracking_allocator_destroy(&tracking)
	alloc := mem.tracking_allocator(&tracking)

	app := app_init(Test_State, Test_State{name = file_path}, allocator = alloc)
	get(&app, "/json", batteries_json_handler)
	get(&app, "/jwt", batteries_jwt_handler, batteries_jwt_mw)
	get(&app, "/sse", batteries_sse_handler)
	post(&app, "/upload", batteries_multipart_handler)
	testing.expect(t, static_dir(&app, "/static", dir), "static_dir")
	rs, err := start(&app, "127.0.0.1", 0)
	if err != .None {
		testing.expectf(t, false, "start failed: %v", err)
		app_destroy(&app)
		return
	}
	payload := transmute([]u8)string(`{"title":"leak","count":1,"tags":[]}`)
	_ = batteries_post_raw(rs.port, "/json", "application/json", payload)
	key := jwt.Key(jwt.hmac_key_prepare(batteries_secret(JWT_TEST_SECRET)))
	tok, terr := jwt.sign_claims(.HS256, key, jwt.Claims{
		iss = "issuer",
		sub = "leak-user",
		exp = JWT_TEST_NOW + 60,
		has_exp = true,
	}, "kid")
	testing.expect_value(t, terr, jwt.Error.None)
	if terr == jwt.Error.None {
		_ = batteries_auth_req(rs.port, "/jwt", "Bearer", tok)
		delete(tok, context.allocator)
	}
	_ = raw_request(rs.port, "GET /sse HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n")
	_ = raw_request(rs.port, "GET /static/file.txt HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n")
	stop(&rs)
	app_destroy(&app)

	testing.expect_value(t, len(tracking.allocation_map), 0)
	testing.expect_value(t, len(tracking.bad_free_array), 0)
}
