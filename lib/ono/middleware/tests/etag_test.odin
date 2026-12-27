package ono_middleware_tests

import "onaz:ono"
import "onaz:ono/middleware"
import "core:strings"
import "core:testing"
import loop "onaz:net/loop"

@(private)
etag_decorated :: proc(c: ^ono.Ctx(Test_State)) -> ono.Res {
	_ = ono.header(c, "Cache-Control", "max-age=60")
	return ono.text(200, "hello")
}

@(private)
etag_preloaded :: proc(c: ^ono.Ctx(Test_State)) -> ono.Res {
	_ = ono.header(c, "ETag", "\"custom\"")
	return ono.text(200, "hello")
}

@(private)
etag_text :: proc(c: ^ono.Ctx(Test_State)) -> ono.Res {
	_ = c
	return ono.text(200, "hello")
}

@(private)
etag_created :: proc(c: ^ono.Ctx(Test_State)) -> ono.Res {
	_ = c
	return ono.text(201, "made")
}

@(private)
etag_small_ok :: proc(c: ^ono.Ctx(Test_State)) -> ono.Res {
	_ = c
	return ono.text(200, "ok")
}

@(private)
etag_no_content :: proc(c: ^ono.Ctx(Test_State)) -> ono.Res {
	_ = c
	return ono.empty(204)
}

@(private)
etag_empty_ok :: proc(c: ^ono.Ctx(Test_State)) -> ono.Res {
	_ = c
	return ono.empty(200)
}

@(private)
etag_stream :: proc(c: ^ono.Ctx(Test_State)) -> ono.Res {
	if !ono.stream_begin(c, 200, "text/plain") {
		return ono.err(500, "stream")
	}
	_, _ = ono.write_str(c, "stream")
	_ = ono.end(c)
	return ono.streamed()
}

@(private)
etag_hash_fixed :: proc(data: []u8) -> u64 {
	_ = data
	return 42
}

@(private)
etag_skip_path :: proc(r: ^ono.Request) -> bool {
	return r.path == "/skip"
}

@(test)
test_etag_middleware_get_head_and_conditions :: proc(t: ^testing.T) {
	app := ono.app_init(Test_State, Test_State{})
	defer ono.app_destroy(&app)
	ono.use(&app, middleware.Etag{})
	ono.get(&app, "/text", etag_text)
	ono.get(&app, "/cache", etag_decorated)
	ono.get(&app, "/existing", etag_preloaded)
	ono.post(&app, "/posttext", etag_text)
	ono.get(&app, "/created", etag_created)
	ono.get(&app, "/empty", etag_no_content)
	ono.get(&app, "/get-empty", etag_empty_ok)
	ono.get(&app, "/stream", etag_stream)
	ono.head(&app, "/head-empty", etag_empty_ok)
	rs, serr := ono.start(&app, "127.0.0.1", 0, 1)
	testing.expect_value(t, serr, loop.Error.None)
	if serr != .None {
		return
	}
	defer ono.stop(&rs)
	res := core_get(rs.port, "/text")
	expect_ok(t, &res, 200, "hello")
	etag, has_etag := resp_header(&res, "ETag")
	testing.expect(t, has_etag && len(etag) == 18 && etag[0] == '"' && etag[17] == '"', "strong quoted tag")
	tag, _ := strings.clone(etag)
	defer delete(tag)
	res = core_get(rs.port, "/text")
	etag2, _ := resp_header(&res, "ETag")
	testing.expect_value(t, etag2, tag)
	none_match := strings.concatenate({"If-None-Match: ", tag, "\r\n"})
	defer delete(none_match)
	res = core_get(rs.port, "/text", none_match)
	testing.expect_value(t, res.status, 304)
	testing.expect_value(t, res.body_len, 0)
	etag304, has304 := resp_header(&res, "ETag")
	testing.expect(t, has304 && etag304 == tag, "304 keeps ETag")
	list_header := strings.concatenate({"If-None-Match: \"other\", W/", tag, "\r\n"})
	defer delete(list_header)
	res = core_get(rs.port, "/cache", list_header)
	testing.expect_value(t, res.status, 304)
	cc, has_cc := resp_header(&res, "Cache-Control")
	testing.expect(t, has_cc && cc == "max-age=60", "304 keeps Cache-Control")
	res = core_get(rs.port, "/text", "If-None-Match: *\r\n")
	testing.expect_value(t, res.status, 304)
	res = core_get(rs.port, "/text", "If-None-Match: \"nope\"\r\n")
	expect_ok(t, &res, 200, "hello")
	res = met_http(rs.port, "HEAD", "/text")
	testing.expect_value(t, res.status, 200)
	_, has_head_etag := resp_header(&res, "ETag")
	testing.expect(t, has_head_etag, "HEAD has ETag")
	head_header := strings.concatenate({"If-None-Match: ", tag, "\r\n"})
	defer delete(head_header)
	res = met_http(rs.port, "HEAD", "/text", head_header)
	testing.expect_value(t, res.status, 304)
	res = met_http(rs.port, "POST", "/posttext")
	expect_ok(t, &res, 200, "hello")
	_, has_post_etag := resp_header(&res, "ETag")
	testing.expect(t, !has_post_etag, "POST has no ETag")
	res = core_get(rs.port, "/created")
	expect_ok(t, &res, 201, "made")
	_, has_created_etag := resp_header(&res, "ETag")
	testing.expect(t, !has_created_etag, "201 has no ETag")
	res = core_get(rs.port, "/empty")
	testing.expect_value(t, res.status, 204)
	_, has_empty_etag := resp_header(&res, "ETag")
	testing.expect(t, !has_empty_etag, "204 has no ETag")
	res = core_get(rs.port, "/get-empty")
	testing.expect_value(t, res.status, 200)
	_, has_get_empty_etag := resp_header(&res, "ETag")
	testing.expect(t, has_get_empty_etag, "GET empty body gets a tag")
	res = met_http(rs.port, "HEAD", "/head-empty")
	testing.expect_value(t, res.status, 200)
	_, has_head_empty_etag := resp_header(&res, "ETag")
	testing.expect(t, !has_head_empty_etag, "HEAD empty body has no ETag")
	res = core_get(rs.port, "/stream")
	expect_ok(t, &res, 200, "stream")
	_, has_stream_etag := resp_header(&res, "ETag")
	testing.expect(t, !has_stream_etag, "stream has no ETag")
	res = core_get(rs.port, "/existing")
	expect_ok(t, &res, 200, "hello")
	existing, _ := resp_header(&res, "ETag")
	testing.expect_value(t, existing, "\"custom\"")
}

@(test)
test_etag_middleware_weak_max_bytes_skip_hash :: proc(t: ^testing.T) {
	weak_app := ono.app_init(Test_State, Test_State{})
	defer ono.app_destroy(&weak_app)
	ono.use(&weak_app, middleware.Etag{weak = true})
	ono.get(&weak_app, "/text", etag_text)
	rs, serr := ono.start(&weak_app, "127.0.0.1", 0, 1)
	testing.expect_value(t, serr, loop.Error.None)
	if serr != .None {
		return
	}
	res := core_get(rs.port, "/text")
	expect_ok(t, &res, 200, "hello")
	tag_raw, has := resp_header(&res, "ETag")
	testing.expect(t, has && len(tag_raw) == 20 && tag_raw[0] == 'W' && tag_raw[1] == '/', "weak tag")
	tag, _ := strings.clone(tag_raw)
	defer delete(tag)
	strong := tag[2:]
	strong_header := strings.concatenate({"If-None-Match: ", strong, "\r\n"})
	defer delete(strong_header)
	res = core_get(rs.port, "/text", strong_header)
	testing.expect_value(t, res.status, 304)
	weak_header := strings.concatenate({"If-None-Match: ", tag, "\r\n"})
	defer delete(weak_header)
	res = core_get(rs.port, "/text", weak_header)
	testing.expect_value(t, res.status, 304)
	ono.stop(&rs)

	limit_app := ono.app_init(Test_State, Test_State{})
	defer ono.app_destroy(&limit_app)
	ono.use(&limit_app, middleware.Etag{max_bytes = 4, hash = etag_hash_fixed})
	ono.get(&limit_app, "/big", etag_text)
	ono.get(&limit_app, "/small", etag_small_ok)
	rs2, serr2 := ono.start(&limit_app, "127.0.0.1", 0, 1)
	testing.expect_value(t, serr2, loop.Error.None)
	if serr2 != .None {
		return
	}
	res = core_get(rs2.port, "/big")
	expect_ok(t, &res, 200, "hello")
	_, has_big := resp_header(&res, "ETag")
	testing.expect(t, !has_big, "body larger than max_bytes has no ETag")
	res = core_get(rs2.port, "/small")
	expect_ok(t, &res, 200, "ok")
	small_tag, has_small := resp_header(&res, "ETag")
	testing.expect(t, has_small && small_tag == "\"000000000000002a\"", "small body gets custom hash tag")
	ono.stop(&rs2)

	skip_app := ono.app_init(Test_State, Test_State{})
	defer ono.app_destroy(&skip_app)
	ono.get(&skip_app, "/skip", etag_text, middleware.Etag{skip = etag_skip_path, hash = etag_hash_fixed, max_bytes = 100})
	ono.get(&skip_app, "/keep", etag_text, middleware.Etag{skip = etag_skip_path, hash = etag_hash_fixed, max_bytes = 100})
	rs3, serr3 := ono.start(&skip_app, "127.0.0.1", 0, 1)
	testing.expect_value(t, serr3, loop.Error.None)
	if serr3 != .None {
		return
	}
	defer ono.stop(&rs3)
	res = core_get(rs3.port, "/skip")
	expect_ok(t, &res, 200, "hello")
	_, has_skip := resp_header(&res, "ETag")
	testing.expect(t, !has_skip, "skip leaves the answer without ETag")
	res = core_get(rs3.port, "/keep")
	expect_ok(t, &res, 200, "hello")
	keep_tag, has_keep := resp_header(&res, "ETag")
	testing.expect(t, has_keep && keep_tag == "\"000000000000002a\"", "route level etag and custom hash")

	bad_app := ono.app_init(Test_State, Test_State{})
	defer ono.app_destroy(&bad_app)
	ono.use(&bad_app, middleware.Etag{max_bytes = -1})
	ono.get(&bad_app, "/x", etag_text)
	_, bad_err := ono.start(&bad_app, "127.0.0.1", 0, 1)
	testing.expect_value(t, bad_err, loop.Error.Invalid)
	testing.expect(t, len(ono.app_error(&bad_app)) > 0, "negative max_bytes is noted")
}
