package ono_middleware_tests

import "onaz:ono"
import "onaz:ono/middleware"
import compress_core "onaz:ono/middleware/compress"
import "core:compress/deflate"
import "core:mem"
import "core:strings"
import "core:testing"
import zstdpkg "onaz:compress/zstd"

// Tests of the compression middleware.

@(private)
compress_json :: proc(c: ^ono.Ctx(Test_State)) -> ono.Res {
	data := make([]u8, 600, c.arena)
	pattern := "{\"id\":123,\"name\":\"item\",\"ok\":true},"
	n := 0
	for n < len(data) {
		n += copy(data[n:], transmute([]u8)pattern)
	}
	return ono.bytes(200, "application/json", data[:n])
}

@(private)
compress_plain :: proc(c: ^ono.Ctx(Test_State)) -> ono.Res {
	data := make([]u8, 300, c.arena)
	for i in 0 ..< len(data) {
		data[i] = 'a'
	}
	return ono.bytes(200, "text/plain; charset=utf-8", data)
}

@(private)
compress_incompressible :: proc(c: ^ono.Ctx(Test_State)) -> ono.Res {
	data := make([]u8, 400, c.arena)
	rng: u32 = 0x1234567
	for i in 0 ..< len(data) {
		rng ~= rng << 13
		rng ~= rng >> 17
		rng ~= rng << 5
		data[i] = u8(rng >> 24)
	}
	return ono.bytes(200, "text/plain", data)
}

@(private)
compress_status :: proc(c: ^ono.Ctx(Test_State)) -> ono.Res {
	switch c.path {
	case "/204":
		return ono.empty(204)
	case "/304":
		return ono.Body{status = 304, content_type = "text/plain", data = transmute([]u8)string("not modified")}
	case "/206":
		data := make([]u8, 300, c.arena)
		for i in 0 ..< len(data) {
			data[i] = 'p'
		}
		return ono.Body{status = 206, content_type = "text/plain", data = data}
	}
	return compress_plain(c)
}

@(private)
compress_etag_strong :: proc(c: ^ono.Ctx(Test_State)) -> ono.Res {
	_ = ono.header(c, "ETag", "\"abc123\"")
	return compress_plain(c)
}

@(private)
compress_etag_weak :: proc(c: ^ono.Ctx(Test_State)) -> ono.Res {
	_ = ono.header(c, "ETag", "W/\"weak\"")
	return compress_plain(c)
}

@(private)
compress_etag_tiny :: proc(c: ^ono.Ctx(Test_State)) -> ono.Res {
	_ = ono.header(c, "ETag", "\"small\"")
	return ono.text(200, "tiny")
}

@(private)
compress_no_transform_handler :: proc(c: ^ono.Ctx(Test_State)) -> ono.Res {
	_ = ono.header(c, "Cache-Control", "public, no-transform, max-age=60")
	return compress_plain(c)
}

@(private)
compress_pre_encoded :: proc(c: ^ono.Ctx(Test_State)) -> ono.Res {
	_ = ono.header(c, "Content-Encoding", "br")
	return compress_plain(c)
}

@(private)
compress_tiny :: proc(c: ^ono.Ctx(Test_State)) -> ono.Res {
	_ = c
	return ono.text(200, "tiny")
}

@(private)
compress_type_handler :: proc(c: ^ono.Ctx(Test_State)) -> ono.Res {
	data := make([]u8, 300, c.arena)
	for i in 0 ..< len(data) {
		data[i] = 't'
	}
	switch c.path {
	case "/json":
		return ono.bytes(200, "application/json; charset=utf-8", data)
	case "/svg":
		return ono.bytes(200, "image/svg+xml", data)
	case "/ldjson":
		return ono.bytes(200, "application/ld+json", data)
	case "/png":
		return ono.bytes(200, "image/png", data)
	case "/octet":
		return ono.bytes(200, "application/octet-stream", data)
	case "/custom":
		return ono.bytes(200, "application/x-custom", data)
	}
	return ono.bytes(200, "text/html; charset=utf-8", data)
}

@(private)
compress_req :: proc(port: int, method, path, extra: string) -> Test_Response {
	buf: [768]u8
	n := copy(buf[:], method)
	n += copy(buf[n:], " ")
	n += copy(buf[n:], path)
	n += copy(buf[n:], " HTTP/1.1\r\nHost: x\r\n")
	n += copy(buf[n:], extra)
	n += copy(buf[n:], "Connection: close\r\n\r\n")
	return raw_request(port, string(buf[:n]))
}

@(private)
compress_unpack_all :: proc(t: ^testing.T, res: ^Test_Response, encoding: string, want_ch: u8, want_len: int) {
	data := res.body[:res.body_len]
	plain: []u8
	switch encoding {
	case "zstd":
		out, err := zstdpkg.decompress(data, context.allocator)
		testing.expect_value(t, err, zstdpkg.Error.None)
		if err != zstdpkg.Error.None {
			return
		}
		defer delete(out)
		plain = out
	case "gzip":
		out: [dynamic]u8
		err := deflate.decompress_gzip(&out, data, -1, {}, context.allocator)
		testing.expectf(t, err == nil, "gzip unpack failed: %v", err)
		if err != nil {
			return
		}
		defer delete(out)
		plain = out[:]
	}
	if want_ch == 0 {
		testing.expectf(t, len(plain) == want_len, "unpacked length %d want %d", len(plain), want_len)
		return
	}
	testing.expectf(t, len(plain) == want_len, "unpacked length %d want %d", len(plain), want_len)
	same := true
	for b in plain {
		same = same && b == want_ch
	}
	testing.expect(t, same, "unpacked bytes differ")
}

@(test)
test_compress_negotiates_zstd_and_gzip :: proc(t: ^testing.T) {
	app := ono.app_init(Test_State, Test_State{})
	defer ono.app_destroy(&app)
	ono.use(&app, middleware.Compress{})
	ono.get(&app, "/json", compress_json)
	rs, ok := core_start(t, &app)
	if !ok {
		return
	}
	defer ono.stop(&rs)
	res := compress_req(rs.port, "GET", "/json", "Accept-Encoding: gzip, zstd\r\n")
	testing.expect_value(t, res.status, 200)
	encoding, _ := resp_header(&res, "Content-Encoding")
	testing.expect_value(t, encoding, "zstd")
	vary, _ := resp_header(&res, "Vary")
	testing.expect(t, strings.contains(vary, "Accept-Encoding"), "Vary: Accept-Encoding")
	compress_unpack_all(t, &res, "zstd", 0, 600)

	res = compress_req(rs.port, "GET", "/json", "Accept-Encoding: gzip\r\n")
	encoding, _ = resp_header(&res, "Content-Encoding")
	testing.expect_value(t, encoding, "gzip")
	compress_unpack_all(t, &res, "gzip", 0, 600)

	res = compress_req(rs.port, "GET", "/json", "Accept-Encoding: zstd;q=0.5, gzip;q=1.0\r\n")
	encoding, _ = resp_header(&res, "Content-Encoding")
	testing.expect_value(t, encoding, "gzip")
	res = compress_req(rs.port, "GET", "/json", "Accept-Encoding: gzip;q=0.5, zstd;q=0.5\r\n")
	encoding, _ = resp_header(&res, "Content-Encoding")
	testing.expect_value(t, encoding, "zstd")
	res = compress_req(rs.port, "GET", "/json", "Accept-Encoding: zstd;q=0, *\r\n")
	encoding, _ = resp_header(&res, "Content-Encoding")
	testing.expect_value(t, encoding, "gzip")
	compress_unpack_all(t, &res, "gzip", 0, 600)
	res = compress_req(rs.port, "GET", "/json", "Accept-Encoding: *\r\n")
	encoding, _ = resp_header(&res, "Content-Encoding")
	testing.expect_value(t, encoding, "zstd")
	res = compress_req(rs.port, "GET", "/json", "Accept-Encoding: identity\r\n")
	_, has := resp_header(&res, "Content-Encoding")
	testing.expect(t, !has, "identity gets no encoding")
	_, has_vary := resp_header(&res, "Vary")
	testing.expect(t, has_vary, "Vary is still sent when the type can be compressed")
	testing.expect_value(t, res.body_len, 600)
	res = compress_req(rs.port, "GET", "/json", "")
	_, has = resp_header(&res, "Content-Encoding")
	testing.expect(t, !has, "no Accept-Encoding gets no encoding")
}

@(test)
test_compress_types_min_bytes_and_skip :: proc(t: ^testing.T) {
	app := ono.app_init(Test_State, Test_State{})
	defer ono.app_destroy(&app)
	skip_json :: proc(r: ^ono.Request) -> bool {
		return r.path == "/g/json"
	}
	ono.use(&app, middleware.Compress{min_bytes = 100, types = []string{"text/*", "image/*", "application/x-custom"}, skip = skip_json})
	ono.get(&app, "/json", compress_type_handler)
	ono.get(&app, "/png", compress_type_handler)
	ono.get(&app, "/svg", compress_type_handler)
	ono.get(&app, "/custom", compress_type_handler)
	rs, ok := core_start(t, &app)
	if !ok {
		return
	}
	defer ono.stop(&rs)
	res := compress_req(rs.port, "GET", "/json", "Accept-Encoding: zstd\r\n")
	_, has_enc := resp_header(&res, "Content-Encoding")
	testing.expect(t, !has_enc, "skip leaves the answer plain")
	res = compress_req(rs.port, "GET", "/png", "Accept-Encoding: zstd\r\n")
	_, has_enc = resp_header(&res, "Content-Encoding")
	_, has_vary := resp_header(&res, "Vary")
	testing.expect(t, !has_enc && !has_vary, "image/png is never compressed")
	res = compress_req(rs.port, "GET", "/svg", "Accept-Encoding: zstd\r\n")
	encoding, _ := resp_header(&res, "Content-Encoding")
	testing.expect_value(t, encoding, "zstd")
	compress_unpack_all(t, &res, "zstd", 't', 300)
	res = compress_req(rs.port, "GET", "/custom", "Accept-Encoding: zstd\r\n")
	encoding, _ = resp_header(&res, "Content-Encoding")
	testing.expect_value(t, encoding, "zstd")

	// Group-level skip passes its route on while the global middleware still runs.
	app2 := ono.app_init(Test_State, Test_State{})
	defer ono.app_destroy(&app2)
	group_skip :: proc(r: ^ono.Request) -> bool {
		return r.path == "/g/svg"
	}
	ono.use(&app2, middleware.Compress{min_bytes = 1000})
	g := ono.group(&app2, "/g", middleware.Compress{min_bytes = 10, skip = group_skip})
	ono.get(&app2, "/svg", compress_type_handler)
	ono.get(&g, "/svg", compress_type_handler)
	ono.get(&g, "/html", compress_type_handler)
	rs2, ok2 := core_start(t, &app2)
	if !ok2 {
		return
	}
	defer ono.stop(&rs2)
	res = compress_req(rs2.port, "GET", "/svg", "Accept-Encoding: zstd\r\n")
	_, has_enc = resp_header(&res, "Content-Encoding")
	testing.expect(t, !has_enc, "global min_bytes is too high")
	res = compress_req(rs2.port, "GET", "/g/svg", "Accept-Encoding: zstd\r\n")
	_, has_enc = resp_header(&res, "Content-Encoding")
	testing.expect(t, !has_enc, "group skip leaves the answer plain")
	res = compress_req(rs2.port, "GET", "/g/html", "Accept-Encoding: zstd\r\n")
	encoding, _ = resp_header(&res, "Content-Encoding")
	testing.expect_value(t, encoding, "zstd")
}

@(test)
test_compress_defaults_cover_json_svg_ldjson :: proc(t: ^testing.T) {
	app := ono.app_init(Test_State, Test_State{})
	defer ono.app_destroy(&app)
	ono.use(&app, middleware.Compress{})
	ono.get(&app, "/json", compress_type_handler)
	ono.get(&app, "/svg", compress_type_handler)
	ono.get(&app, "/ldjson", compress_type_handler)
	ono.get(&app, "/png", compress_type_handler)
	ono.get(&app, "/octet", compress_type_handler)
	ono.get(&app, "/html", compress_type_handler)
	rs, ok := core_start(t, &app)
	if !ok {
		return
	}
	defer ono.stop(&rs)
	for path in ([?]string{"/json", "/svg", "/ldjson", "/html"}) {
		res := compress_req(rs.port, "GET", path, "Accept-Encoding: gzip\r\n")
		encoding, has := resp_header(&res, "Content-Encoding")
		testing.expectf(t, has && encoding == "gzip", "%s should compress", path)
		compress_unpack_all(t, &res, "gzip", 't', 300)
	}
	for path in ([?]string{"/png", "/octet"}) {
		res := compress_req(rs.port, "GET", path, "Accept-Encoding: gzip\r\n")
		_, has := resp_header(&res, "Content-Encoding")
		testing.expectf(t, !has, "%s must stay plain", path)
	}
}

@(test)
test_compress_status_etag_no_transform_and_head :: proc(t: ^testing.T) {
	app := ono.app_init(Test_State, Test_State{})
	defer ono.app_destroy(&app)
	ono.use(&app, middleware.Compress{min_bytes = 10})
	ono.get(&app, "/204", compress_status)
	ono.get(&app, "/304", compress_status)
	ono.get(&app, "/206", compress_status)
	ono.get(&app, "/strong", compress_etag_strong)
	ono.get(&app, "/weak", compress_etag_weak)
	ono.get(&app, "/etag-tiny", compress_etag_tiny)
	ono.get(&app, "/notransform", compress_no_transform_handler)
	ono.get(&app, "/pre", compress_pre_encoded)
	ono.get(&app, "/plain", compress_plain)
	ono.get(&app, "/tiny", compress_tiny)
	ono.get(&app, "/random", compress_incompressible)
	rs, ok := core_start(t, &app)
	if !ok {
		return
	}
	defer ono.stop(&rs)
	for path in ([?]string{"/204", "/304", "/206"}) {
		res := compress_req(rs.port, "GET", path, "Accept-Encoding: zstd\r\n")
		_, has_enc := resp_header(&res, "Content-Encoding")
		_, has_vary := resp_header(&res, "Vary")
		testing.expectf(t, !has_enc && !has_vary, "%s must have no compression headers", path)
	}
	res := compress_req(rs.port, "GET", "/strong", "Accept-Encoding: gzip\r\n")
	etag, _ := resp_header(&res, "ETag")
	testing.expect_value(t, etag, "W/\"abc123\"")
	encoding, _ := resp_header(&res, "Content-Encoding")
	testing.expect_value(t, encoding, "gzip")
	compress_unpack_all(t, &res, "gzip", 'a', 300)
	res = compress_req(rs.port, "GET", "/weak", "Accept-Encoding: gzip\r\n")
	etag, _ = resp_header(&res, "ETag")
	testing.expect_value(t, etag, "W/\"weak\"")
	res = compress_req(rs.port, "GET", "/notransform", "Accept-Encoding: zstd\r\n")
	_, has_enc := resp_header(&res, "Content-Encoding")
	testing.expect(t, !has_enc, "no-transform answer stays as it is")
	testing.expect_value(t, res.body_len, 300)
	res = compress_req(rs.port, "GET", "/plain", "Accept-Encoding: zstd\r\nCache-Control: no-transform\r\n")
	_, has_enc = resp_header(&res, "Content-Encoding")
	testing.expect(t, !has_enc, "no-transform request stays as it is")
	res = compress_req(rs.port, "GET", "/pre", "Accept-Encoding: zstd\r\n")
	encoding, _ = resp_header(&res, "Content-Encoding")
	testing.expect_value(t, encoding, "br")
	res = compress_req(rs.port, "GET", "/etag-tiny", "Accept-Encoding: zstd\r\n")
	etag, _ = resp_header(&res, "ETag")
	testing.expect_value(t, etag, "\"small\"")
	res = compress_req(rs.port, "GET", "/tiny", "Accept-Encoding: zstd\r\n")
	_, has_enc = resp_header(&res, "Content-Encoding")
	_, has_vary := resp_header(&res, "Vary")
	testing.expect(t, !has_enc && has_vary, "small compressible answer has Vary only")
	res = compress_req(rs.port, "GET", "/random", "Accept-Encoding: zstd\r\n")
	_, has_enc = resp_header(&res, "Content-Encoding")
	testing.expect(t, !has_enc, "a bigger compressed body is not used")
	testing.expect_value(t, res.body_len, 400)

	get_res := compress_req(rs.port, "GET", "/plain", "Accept-Encoding: zstd\r\n")
	get_len, _ := resp_header(&get_res, "Content-Length")
	head_res := compress_req(rs.port, "HEAD", "/plain", "Accept-Encoding: zstd\r\n")
	head_encoding, _ := resp_header(&head_res, "Content-Encoding")
	head_vary, _ := resp_header(&head_res, "Vary")
	head_len, _ := resp_header(&head_res, "Content-Length")
	testing.expect_value(t, head_encoding, "zstd")
	testing.expect(t, strings.contains(head_vary, "Accept-Encoding"), "HEAD has Vary")
	testing.expect_value(t, head_len, get_len)
}

@(test)
test_compress_level_config_and_leaks :: proc(t: ^testing.T) {
	tracking: mem.Tracking_Allocator
	mem.tracking_allocator_init(&tracking, context.allocator)
	defer mem.tracking_allocator_destroy(&tracking)
	alloc := mem.tracking_allocator(&tracking)
	app := ono.app_init(Test_State, Test_State{}, allocator = alloc)
	ono.use(&app, middleware.Compress{level = 1, min_bytes = 20})
	ono.get(&app, "/json", compress_json)
	rs, ok := core_start(t, &app)
	if !ok {
		ono.app_destroy(&app)
		return
	}
	for _ in 0 ..< 4 {
		res := compress_req(rs.port, "GET", "/json", "Accept-Encoding: zstd, gzip\r\n")
		encoding, _ := resp_header(&res, "Content-Encoding")
		testing.expect_value(t, encoding, "zstd")
		res = compress_req(rs.port, "GET", "/json", "Accept-Encoding: gzip\r\n")
		encoding, _ = resp_header(&res, "Content-Encoding")
		testing.expect_value(t, encoding, "gzip")
	}
	ono.stop(&rs)
	ono.app_destroy(&app)
	testing.expect_value(t, len(tracking.allocation_map), 0)
	testing.expect_value(t, len(tracking.bad_free_array), 0)
}

@(test)
test_compress_wrong_settings :: proc(t: ^testing.T) {
	bad := [?]ono.Middleware(Test_State){
		middleware.Compress{encodings = []compress_core.Encoding{.Zstd, .Zstd}},
		middleware.Compress{level = -1},
		middleware.Compress{level = 11},
		middleware.Compress{min_bytes = -1},
		middleware.Compress{types = []string{""}},
		middleware.Compress{types = []string{"text"}},
		middleware.Compress{types = []string{"*/*"}},
		middleware.Compress{types = []string{"text/*/x"}},
		middleware.Compress{types = []string{"te xt/plain"}},
	}
	for mw, i in bad {
		err, has_text := core_bad_app(mw)
		testing.expectf(t, err == .Invalid && has_text, "case %d: error %v, has text %v", i, err, has_text)
	}
	good := [?]ono.Middleware(Test_State){
		middleware.Compress{},
		middleware.Compress{encodings = []compress_core.Encoding{.Gzip}},
		middleware.Compress{encodings = []compress_core.Encoding{.Gzip, .Zstd}},
		middleware.Compress{level = 1, min_bytes = 1},
		middleware.Compress{types = []string{"text/*", "application/*+json", "image/svg+xml"}},
	}
	for mw, i in good {
		err, has_text := core_bad_app(mw)
		testing.expectf(t, err == .None && !has_text, "case %d: error %v, has text %v", i, err, has_text)
	}
}

@(test)
test_compress_group_and_route_level :: proc(t: ^testing.T) {
	app := ono.app_init(Test_State, Test_State{})
	defer ono.app_destroy(&app)
	g := ono.group(&app, "/g", middleware.Compress{min_bytes = 20})
	ono.get(&g, "/a", compress_plain)
	ono.get(&app, "/r", compress_plain, middleware.Compress{min_bytes = 20})
	ono.get(&app, "/n", compress_plain)
	rs, ok := core_start(t, &app)
	if !ok {
		return
	}
	defer ono.stop(&rs)
	res := compress_req(rs.port, "GET", "/g/a", "Accept-Encoding: gzip\r\n")
	encoding, _ := resp_header(&res, "Content-Encoding")
	testing.expect_value(t, encoding, "gzip")
	compress_unpack_all(t, &res, "gzip", 'a', 300)
	res = compress_req(rs.port, "GET", "/r", "Accept-Encoding: zstd\r\n")
	encoding, _ = resp_header(&res, "Content-Encoding")
	testing.expect_value(t, encoding, "zstd")
	res = compress_req(rs.port, "GET", "/n", "Accept-Encoding: zstd\r\n")
	_, has_enc := resp_header(&res, "Content-Encoding")
	testing.expect(t, !has_enc, "route outside groups has no compression")
}
