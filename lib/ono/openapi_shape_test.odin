package ono

import "core:strings"
import "core:testing"
import njson "onaz:encoding/njson"
import v "onaz:valo"

// oa_doc builds the document of the app and checks its structure. The caller frees both results.
oa_doc :: proc(t: ^testing.T, app: ^App(Test_State), info: Openapi_Info, loc := #caller_location) -> (text: string, doc: njson.Document, ok: bool) {
	text, ok = openapi_json(app, info)
	if !ok {
		testing.expectf(t, false, "openapi_json failed: %s", app_error(app), loc = loc)
		return
	}
	doc, ok = check_document(t, text, loc)
	return
}

@(test)
test_openapi_same_shape_gets_one_path :: proc(t: ^testing.T) {
	app := app_init(Test_State, Test_State{})
	defer app_destroy(&app)
	get(&app, "/users/:id", ar_show)
	put(&app, "/users/:name", ar_show)
	text, doc, ok := oa_doc(t, &app, {include_undescribed = true})
	if !ok {
		return
	}
	defer delete(text)
	defer njson.document_destroy(&doc)
	testing.expect(t, strings.contains(text, `"/users/{id}"`), text)
	testing.expect(t, !strings.contains(text, `{name}`), "the second name must not appear")
	testing.expect(t, strings.contains(text, `"description":"The route calls it name."`), "the renamed parameter needs a note")
	testing.expect(t, strings.count(text, "The route calls it") == 1, "only the renamed parameter has the note")
}

@(test)
test_openapi_same_shape_described_wins :: proc(t: ^testing.T) {
	app := app_init(Test_State, Test_State{})
	defer app_destroy(&app)
	get(&app, "/a/:id{[0-9]+}", ar_show)
	get(&app, "/a/:slug", ar_show)
	describe(&app, "GET", "/a/:slug", Route_Doc{summary = "by slug", params = {v.str("slug", v.max(20))}})
	text, doc, ok := oa_doc(t, &app, {include_undescribed = true})
	if !ok {
		return
	}
	defer delete(text)
	defer njson.document_destroy(&doc)
	summary, _ := doc_str_at(&doc, "paths", "/a/{slug}", "get", "summary")
	testing.expect_value(t, summary, "by slug")
	testing.expect(t, !strings.contains(text, `"/a/{id}"`), "the undescribed route must not make a second path")
	testing.expect(t, !strings.contains(text, "[0-9]+"), "the rule of the dropped route must not appear")
	// Without the description of either, the first registered stays.
	app2 := app_init(Test_State, Test_State{})
	defer app_destroy(&app2)
	get(&app2, "/a/:id{[0-9]+}", ar_show)
	get(&app2, "/a/:slug", ar_show)
	text2, doc2, ok2 := oa_doc(t, &app2, {include_undescribed = true})
	if !ok2 {
		return
	}
	defer delete(text2)
	defer njson.document_destroy(&doc2)
	testing.expect(t, strings.contains(text2, `"/a/{id}"`) && strings.contains(text2, "[0-9]+"), text2)
}

@(test)
test_openapi_same_shape_keeps_own_rules :: proc(t: ^testing.T) {
	app := app_init(Test_State, Test_State{})
	defer app_destroy(&app)
	get(&app, "/u/:id", ar_show)
	put(&app, "/u/:name{[a-z]+}", ar_show)
	describe(&app, "GET", "/u/:id", Route_Doc{id = "readU", params = {v.u64_rule("id", v.min_u64(1))}})
	describe(&app, "PUT", "/u/:name{[a-z]+}", Route_Doc{id = "writeU", params = {v.str("name", v.max(9))}})
	text, doc, ok := oa_doc(t, &app, {})
	if !ok {
		return
	}
	defer delete(text)
	defer njson.document_destroy(&doc)
	testing.expect(t, strings.contains(text, `"maxLength":9`), "the own schema of the renamed parameter is missing")
	testing.expect(t, strings.contains(text, `"pattern":"^(?:[a-z]+)$"`), "the own rule of the renamed parameter is missing")
	testing.expect(t, strings.contains(text, `"The route calls it name."`) || strings.contains(text, `The route calls it name.`), text)
}

@(test)
test_openapi_same_shape_swapped_names :: proc(t: ^testing.T) {
	app := app_init(Test_State, Test_State{})
	defer app_destroy(&app)
	get(&app, "/p/:a/:b", ar_show)
	put(&app, "/p/:b/:a", ar_show)
	text, doc, ok := oa_doc(t, &app, {include_undescribed = true})
	if !ok {
		return
	}
	defer delete(text)
	defer njson.document_destroy(&doc)
	testing.expect(t, strings.contains(text, `"/p/{a}/{b}"`), text)
	testing.expect(t, strings.count(text, "The route calls it") == 2, "both parameters of the put route were renamed")
}

@(test)
test_openapi_same_shape_through_optional_part :: proc(t: ^testing.T) {
	app := app_init(Test_State, Test_State{})
	defer app_destroy(&app)
	get(&app, "/o/:x?", ar_show)
	post(&app, "/o", ar_tag_a)
	get(&app, "/o/:y", ar_show)
	text, doc, ok := oa_doc(t, &app, {include_undescribed = true})
	if !ok {
		return
	}
	defer delete(text)
	defer njson.document_destroy(&doc)
	testing.expect(t, strings.contains(text, `"/o"`) && strings.contains(text, `"/o/{x}"`), text)
	testing.expect(t, !strings.contains(text, `{y}`), text)
}

@(test)
test_openapi_group_hides_its_own_route :: proc(t: ^testing.T) {
	app := app_init(Test_State, Test_State{})
	defer app_destroy(&app)
	api := group(&app, "/api")
	get(&api, "/x", ar_tag_a)
	testing.expect(t, openapi(&api, "/openapi.json", {include_undescribed = true}))
	text, doc, ok := oa_doc(t, &app, {include_undescribed = true})
	if !ok {
		return
	}
	defer delete(text)
	defer njson.document_destroy(&doc)
	testing.expect(t, strings.contains(text, `"/api/x"`), text)
	testing.expect(t, !strings.contains(text, "openapi.json"), "the document lists its own route")
	testing.expect_value(t, app_error(&app), "")
}

@(test)
test_openapi_on_a_host_is_served_there :: proc(t: ^testing.T) {
	app := app_init(Test_State, Test_State{})
	defer app_destroy(&app)
	get(&app, "/hello", ar_tag_a)
	get(&app, "/openapi.json", ar_tag_b) // An app route with the same path is not the document and stays in it.
	h := host(&app, "api.example.com")
	testing.expect(t, openapi(&h, "/openapi.json", {title = "Host", include_undescribed = true}))
	rs, err := start(&app, "127.0.0.1", 0, 1)
	testing.expectf(t, err == .None, "start failed: %v (%s)", err, app_error(&app))
	if err != .None {
		return
	}
	defer stop(&rs)
	res := ask(rs.port, "GET", "/openapi.json", "api.example.com")
	testing.expect_value(t, res.status, 200)
	body := string(res.body[:res.body_len])
	parsed, valid := check_document(t, body)
	defer njson.document_destroy(&parsed)
	testing.expect(t, valid && strings.contains(body, `"/hello"`) && strings.contains(body, `"/openapi.json"`), body)
	other := ask(rs.port, "GET", "/openapi.json", "other.example.com")
	testing.expect_value(t, other.status, 200)
	testing.expect_value(t, string(other.body[:other.body_len]), "B") // The app route, not the document.
}

@(test)
test_openapi_answer_note :: proc(t: ^testing.T) {
	app := app_init(Test_State, Test_State{})
	defer app_destroy(&app)
	get(&app, "/t", ar_tag_a)
	// A field with no name is a gap that belongs to no field: its note goes to the answer.
	body := [?]v.Field{v.str("", v.check(proc(s: string) -> bool {
		return len(s) > 0
	}))}
	describe(&app, "GET", "/t", Route_Doc{answers = {{status = 200, description = "Fine.", body = body[:]}, {status = 201, body = body[:]}}})
	text, doc, ok := oa_doc(t, &app, {})
	if !ok {
		return
	}
	defer delete(text)
	defer njson.document_destroy(&doc)
	d200, _ := doc_str_at(&doc, "paths", "/t", "get", "responses", "200", "description")
	testing.expect(t, strings.has_prefix(d200, "Fine. Not fully described by the schema:"), d200)
	d201, _ := doc_str_at(&doc, "paths", "/t", "get", "responses", "201", "description")
	testing.expect(t, strings.has_prefix(d201, "Created Not fully described"), d201)
}
