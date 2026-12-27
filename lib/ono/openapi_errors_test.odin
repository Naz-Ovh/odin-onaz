package ono

import oa_core "onaz:ono/middleware/openapi"
import "core:fmt"
import "core:log"
import "core:strings"
import "core:testing"
import "core:time"
import njson "onaz:encoding/njson"
import v "onaz:valo"

// oa_expect_error checks that the first problem of the app has this text, and that it names the pattern.
oa_expect_error :: proc(t: ^testing.T, app: ^App(Test_State), want, pattern: string, loc := #caller_location) {
	got := app_error(app)
	testing.expectf(t, strings.contains(got, want), "problem %q should have %q", got, want, loc = loc)
	testing.expectf(t, strings.contains(got, pattern), "problem %q should name %q", got, pattern, loc = loc)
}

@(test)
test_openapi_describe_unknown_route :: proc(t: ^testing.T) {
	app := app_init(Test_State, Test_State{})
	defer app_destroy(&app)
	get(&app, "/a", ar_tag_a)
	testing.expect(t, describe(&app, "POST", "/a", Route_Doc{summary = "no such method"}))
	testing.expect(t, describe(&app, "GET", "/b", Route_Doc{summary = "no such path"}))
	testing.expect_value(t, app_error(&app), "")
	app_compile(&app)
	oa_expect_error(t, &app, "no route has this method and pattern", "POST /a")
}

@(test)
test_openapi_describe_refusals :: proc(t: ^testing.T) {
	app := app_init(Test_State, Test_State{})
	defer app_destroy(&app)
	get(&app, "/a/:id", ar_tag_a)
	get(&app, "/b", ar_tag_a)
	testing.expect(t, describe(&app, "GET", "/a/:id", Route_Doc{id = "one"}))
	testing.expect(t, !describe(&app, "GET", "/a/:id", Route_Doc{id = "two"}))
	oa_expect_error(t, &app, "described twice", "GET /a/:id")

	app2 := app_init(Test_State, Test_State{})
	defer app_destroy(&app2)
	get(&app2, "/a", ar_tag_a)
	get(&app2, "/b", ar_tag_a)
	testing.expect(t, describe(&app2, "GET", "/a", Route_Doc{id = "same"}))
	testing.expect(t, !describe(&app2, "GET", "/b", Route_Doc{id = "same"}))
	oa_expect_error(t, &app2, "the id is used", "GET /b")

	app3 := app_init(Test_State, Test_State{})
	defer app_destroy(&app3)
	get(&app3, "/a/:id", ar_tag_a)
	testing.expect(t, !describe(&app3, "GET", "/a/:id", Route_Doc{params = {v.str("other")}}))
	oa_expect_error(t, &app3, "not in the pattern", "GET /a/:id")

	app4 := app_init(Test_State, Test_State{})
	defer app_destroy(&app4)
	name := "x"
	target_field := v.field_str("q", &name)
	testing.expect(t, !describe(&app4, "GET", "/q", Route_Doc{query = {target_field}}))
	oa_expect_error(t, &app4, "has a target", "GET /q")

	app5 := app_init(Test_State, Test_State{})
	defer app_destroy(&app5)
	testing.expect(t, !describe(&app5, "PURGE", "/q", Route_Doc{}))
	oa_expect_error(t, &app5, "no operation for this method", "PURGE /q")
	app6 := app_init(Test_State, Test_State{})
	defer app_destroy(&app6)
	testing.expect(t, !describe(&app6, "GET", "/q", Route_Doc{answers = {{status = 200}, {status = 200}}}))
	oa_expect_error(t, &app6, "same status", "GET /q")
}

@(test)
test_openapi_unknown_security :: proc(t: ^testing.T) {
	app := app_init(Test_State, Test_State{})
	defer app_destroy(&app)
	get(&app, "/a", ar_tag_a)
	testing.expect(t, describe(&app, "GET", "/a", Route_Doc{security = {"nope"}}))
	doc, ok := openapi_json(&app, {title = "x"})
	testing.expect(t, !ok)
	testing.expect_value(t, doc, "")
	oa_expect_error(t, &app, "security name", "GET /a")
}

@(test)
test_openapi_bad_info :: proc(t: ^testing.T) {
	app := app_init(Test_State, Test_State{})
	defer app_destroy(&app)
	bad := [?]Security_Doc{{name = "has space", kind = .Basic}}
	_, ok := openapi_json(&app, {title = "x", security = bad[:]})
	testing.expect(t, !ok)
	testing.expect(t, strings.contains(app_error(&app), "security name"), app_error(&app))
	twice := [?]Security_Doc{{name = "a", kind = .Basic}, {name = "a", kind = .Bearer}}
	app2 := app_init(Test_State, Test_State{})
	defer app_destroy(&app2)
	_, ok = openapi_json(&app2, {security = twice[:]})
	testing.expect(t, !ok)
	testing.expect(t, strings.contains(app_error(&app2), "used twice"), app_error(&app2))
}

@(test)
test_openapi_host_and_groups :: proc(t: ^testing.T) {
	app := app_init(Test_State, Test_State{})
	defer app_destroy(&app)
	api := group(&app, "/v1")
	nested := group(&api, "/users")
	get(&nested, "/:id", ar_show)
	testing.expect(t, describe(&nested, "GET", "/:id", Route_Doc{summary = "nested"}))
	doc, ok := openapi_json(&app, {})
	if !ok {
		testing.expect(t, false, app_error(&app))
		return
	}
	defer delete(doc)
	testing.expect(t, strings.contains(doc, `"/v1/users/{id}"`), doc)
	h := host(&app, "api.example.com")
	testing.expect(t, !describe(&h, "GET", "/x", Route_Doc{}))
	oa_expect_error(t, &app, "host", "GET /x")
}

@(test)
test_openapi_served_with_etag :: proc(t: ^testing.T) {
	app := app_init(Test_State, Test_State{})
	defer app_destroy(&app)
	get(&app, "/hello", ar_tag_a)
	describe(&app, "GET", "/hello", Route_Doc{summary = "Hello", id = "hello"})
	testing.expect(t, openapi(&app, "/openapi.json", {title = "Served", version = "1"}))
	testing.expect(t, !openapi(&app, "/second.json", {}))
	testing.expect(t, strings.contains(app_error(&app), "twice"))
	app._error_len = 0 // The second openapi call was a deliberate mistake.

	rs, err := start(&app, "127.0.0.1", 0, 1)
	testing.expectf(t, err == .None, "start failed: %v", err)
	if err != .None {
		return
	}
	defer stop(&rs)
	res := ask(rs.port, "GET", "/openapi.json")
	testing.expect_value(t, res.status, 200)
	etag, has := resp_header(&res, "etag")
	testing.expect(t, has && len(etag) == oa_core.ETAG_LEN, "the answer needs an ETag")
	ctype, _ := resp_header(&res, "content-type")
	testing.expect_value(t, ctype, "application/json")
	body := string(res.body[:res.body_len])
	doc, valid := check_document(t, body)
	defer njson.document_destroy(&doc)
	testing.expect(t, valid && strings.contains(body, `"operationId":"hello"`))
	testing.expect(t, !strings.contains(body, "openapi.json"), "the document lists itself")

	buf: [256]u8
	raw := fmt.bprintf(buf[:], "GET /openapi.json HTTP/1.1\r\nHost: x\r\nIf-None-Match: W/%s\r\nConnection: close\r\n\r\n", etag)
	cached := raw_request(rs.port, raw)
	testing.expect_value(t, cached.status, 304)
	raw = fmt.bprintf(buf[:], "GET /openapi.json HTTP/1.1\r\nHost: x\r\nIf-None-Match: \"other\"\r\nConnection: close\r\n\r\n")
	other := raw_request(rs.port, raw)
	testing.expect_value(t, other.status, 200)
}

@(test)
test_openapi_start_refuses_missing_route :: proc(t: ^testing.T) {
	app := app_init(Test_State, Test_State{})
	defer app_destroy(&app)
	get(&app, "/hello", ar_tag_a)
	describe(&app, "GET", "/nope", Route_Doc{})
	_, err := start(&app, "127.0.0.1", 0, 1)
	testing.expect_value(t, err, .Invalid)
	oa_expect_error(t, &app, "no route", "GET /nope")
}

@(test)
test_openapi_thousand_routes :: proc(t: ^testing.T) {
	app := app_init(Test_State, Test_State{})
	defer app_destroy(&app)
	oa_many_fields := [?]v.Field{v.str("name", .Required, v.max(40)), v.int_rule("age", v.range(0, 150))}
	for i in 0 ..< 1000 {
		buf: [64]u8
		pattern := strings.concatenate({fmt.bprintf(buf[:], "/r%d", i), "/:id{[0-9]+}/item"}) // fmt reads braces.
		defer delete(pattern)
		get(&app, pattern, ar_show)
		ok := describe(&app, "GET", pattern, Route_Doc{
			summary = "Route",
			query = oa_many_fields[:],
			answers = {{status = 200, body = oa_many_fields[:]}},
		})
		if !ok {
			testing.expect(t, false, app_error(&app))
			return
		}
	}
	start_time := time.now()
	doc, ok := openapi_json(&app, {title = "Big"})
	took := time.since(start_time)
	if !ok {
		testing.expect(t, false, app_error(&app))
		return
	}
	defer delete(doc)
	testing.expectf(t, took < time.Second, "1000 routes took %v", took)
	log.infof("document of 1000 described routes: %v, %d bytes", took, len(doc))
	parsed, valid := check_document(t, doc)
	defer njson.document_destroy(&parsed)
	testing.expect(t, valid)
}
