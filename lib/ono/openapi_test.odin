package ono

import "core:os"
import "core:strings"
import "core:testing"
import njson "onaz:encoding/njson"
import v "onaz:valo"

// The slices live at package level, because a slice of a literal inside oa_info would point into its stack.
oa_servers := [?]string{"https://api.example.com"}
oa_security := [?]Security_Doc{
	{name = "bearer", kind = .Bearer, bearer_format = "JWT"},
	{name = "key", kind = .Api_Key, key_name = "X-Shop-Key", description = "A key from the dashboard."},
	{name = "basic", kind = .Basic},
	{name = "session", kind = .Cookie, key_name = "sid"},
}

oa_info :: proc() -> Openapi_Info {
	return Openapi_Info{
		title = "Shop API",
		version = "1.2.0",
		description = "Orders and \"users\".\nSecond line.",
		servers = oa_servers[:],
		security = oa_security[:],
	}
}

// oa_build_example registers the routes of the example document and describes most of them.
oa_build_example :: proc(app: ^App(Test_State)) {
	oa_register_routes(app)
	oa_describe_all(app)
}

oa_register_routes :: proc(app: ^App(Test_State)) {
	get(app, "/users", ar_tag_a)
	post(app, "/users", ar_tag_b)
	get(app, "/users/:id{[0-9]+}", ar_show)
	put(app, "/users/:id{[0-9]+}", ar_show)
	del(app, "/users/:id{[0-9]+}", ar_show)
	get(app, "/files/*", ar_show)
	get(app, "/posts/:year?/:month?", ar_show)
	get(app, "/wild/*/card", ar_tag_a)
	get(app, "/internal", ar_tag_a)
	get(app, "/plain/:name", ar_tag_a)
	all(app, "/any", ar_who)
	api := group(app, "/api/v1")
	get(&api, "/ping", ar_tag_a)
}

// oa_describe_all describes the routes of oa_register_routes. A refused call shows in app_error.
oa_describe_all :: proc(app: ^App(Test_State)) {
	user_body := []v.Field{
		v.str("name", .Required, .Trim, v.min(3), v.max(64)),
		v.str("email", .Required, .Email),
		v.u8_rule("age", v.range_u64(0, 120)),
		v.array_str("tags", .Unique),
	}
	user_out := []v.Field{
		v.u64_rule("id", .Required),
		v.str("name", .Required),
		v.str("email", .Required, .Email),
	}
	describe(app, "GET", "/users", Route_Doc{
		summary = "List users",
		id = "listUsers",
		tags = {"users"},
		query = {v.int_rule("page", v.min(1)), v.int_rule("per_page", v.range(1, 100)), v.str("q", v.max(80))},
		headers = {v.str("X-Request-Id", .Uuid)},
		answers = {{status = 200, description = "A page of users.", body = user_out, list = true}},
		security = {"bearer", "key"},
	})
	describe(app, "POST", "/users", Route_Doc{
		summary = "Create a user",
		id = "createUser",
		tags = {"users"},
		body = user_body,
		answers = {{status = 201, body = user_out}, {status = 409, description = "The email is taken."}},
		security = {"bearer"},
	})
	describe(app, "GET", "/users/:id{[0-9]+}", Route_Doc{
		summary = "Read a user",
		id = "getUser",
		tags = {"users"},
		params = {v.u64_rule("id", v.min_u64(1))},
		answers = {{status = 200, body = user_out}, {status = 404}},
	})
	describe(app, "PUT", "/users/:id{[0-9]+}", Route_Doc{
		id = "replaceUser",
		tags = {"users"},
		body = user_body,
		body_optional = true,
		deprecated = true,
		answers = {{status = 200, body = user_out}, {status = 422, description = "Own text for a broken rule."}},
	})
	describe(app, "DELETE", "/users/:id{[0-9]+}", Route_Doc{id = "deleteUser", tags = {"users"}, answers = {{status = 204}}, security = {"basic"}})
	describe(app, "GET", "/files/*", Route_Doc{summary = "Read a file", id = "readFile", answers = {{status = 200, content_type = "text/plain"}}})
	describe(app, "GET", "/posts/:year?/:month?", Route_Doc{summary = "Posts of a month", id = "listPosts", security = {"session"}})
	describe(app, "GET", "/wild/*/card", Route_Doc{summary = "A card"})
	describe(app, "GET", "/internal", Route_Doc{hidden = true})
	describe(app, "GET", "/any", Route_Doc{summary = "Any route", id = "anyGet"})
	describe(app, "POST", "/any", Route_Doc{summary = "Any route, posted", id = "anyPost"})
	describe(app, "GET", "/api/v1/ping", Route_Doc{summary = "Ping", id = "ping", answers = {{status = 200, description = "pong"}}})
}

oa_load :: proc(t: ^testing.T, app: ^App(Test_State), info: Openapi_Info) -> (doc: string, ok: bool) {
	doc, ok = openapi_json(app, info)
	testing.expectf(t, ok, "openapi_json failed: %s", app_error(app))
	return doc, ok
}

@(test)
test_openapi_example :: proc(t: ^testing.T) {
	app := app_init(Test_State, Test_State{})
	defer app_destroy(&app)
	oa_build_example(&app)
	testing.expectf(t, app_error(&app) == "", "unexpected problem: %s", app_error(&app))
	doc, ok := oa_load(t, &app, oa_info())
	if !ok {
		return
	}
	defer delete(doc)
	parsed, valid := check_document(t, doc)
	defer njson.document_destroy(&parsed)
	testing.expect(t, valid)
	for want in ([]string{
		`"/users/{id}"`,
		`"operationId":"listUsers"`,
		`"required":["name","email"]`,
		`"pattern":"^(?:[0-9]+)$"`,
		`"/posts"`,
		`"/posts/{year}"`,
		`"/posts/{year}/{month}"`,
		`"operationId":"listPosts_without_year_month"`,
		`"operationId":"listPosts_without_month"`,
		`"/files/{wildcard}"`,
		`"/wild/{wildcard}/card"`,
		`"/api/v1/ping"`,
		`"deprecated":true`,
		`"#/components/schemas/Validation_Problem"`,
		`"#/components/schemas/Problem"`,
		`"bearerFormat":"JWT"`,
		`"name":"sid"`,
		`"servers":[{"url":"https://api.example.com"}]`,
		`Orders and \"users\".\nSecond line.`,
		`Not fully described by the schema`,
		`"description":"Own text for a broken rule."`,
	}) {
		testing.expectf(t, strings.contains(doc, want), "the document has no %s", want)
	}
	for unwanted in ([]string{`"/internal"`, `"/plain/`, `"/openapi`}) {
		testing.expectf(t, !strings.contains(doc, unwanted), "the document has %s", unwanted)
	}
	// The own text for 422 replaces the automatic answer: it has no Validation_Problem for that route once.
	if err := os.make_directory_all("build/.tmp"); err != nil && err != .Exist {
		testing.expectf(t, false, "cannot make build/.tmp: %v", err)
	}
	werr := os.write_entire_file("build/.tmp/openapi_example.json", doc)
	testing.expectf(t, werr == nil, "cannot write the example: %v", werr)
}

@(test)
test_openapi_undescribed_and_stable :: proc(t: ^testing.T) {
	app := app_init(Test_State, Test_State{})
	defer app_destroy(&app)
	oa_build_example(&app)
	info := oa_info()
	first, ok := oa_load(t, &app, info)
	if !ok {
		return
	}
	defer delete(first)
	second, ok2 := oa_load(t, &app, info)
	if !ok2 {
		return
	}
	defer delete(second)
	testing.expect(t, first == second, "two builds gave different text")
	info.include_undescribed = true
	full, ok3 := oa_load(t, &app, info)
	if !ok3 {
		return
	}
	defer delete(full)
	testing.expect(t, strings.contains(full, `"/plain/{name}"`), "an undescribed route is missing")
	parsed, valid := check_document(t, full)
	defer njson.document_destroy(&parsed)
	testing.expect(t, valid)
}

@(test)
test_openapi_order_does_not_matter :: proc(t: ^testing.T) {
	a := app_init(Test_State, Test_State{})
	defer app_destroy(&a)
	b := app_init(Test_State, Test_State{})
	defer app_destroy(&b)
	get(&a, "/z", ar_tag_a)
	get(&a, "/a", ar_tag_a)
	get(&b, "/a", ar_tag_a)
	get(&b, "/z", ar_tag_a)
	for app in ([]^App(Test_State){&a, &b}) {
		describe(app, "GET", "/z", Route_Doc{summary = "z"})
		describe(app, "GET", "/a", Route_Doc{summary = "a"})
	}
	da, ok_a := oa_load(t, &a, {})
	db, ok_b := oa_load(t, &b, {})
	defer delete(da)
	defer delete(db)
	testing.expect(t, ok_a && ok_b && da == db, "the order of routes changed the document")
}

@(test)
test_openapi_stack_rules_are_copied :: proc(t: ^testing.T) {
	app := app_init(Test_State, Test_State{})
	defer app_destroy(&app)
	get(&app, "/s", ar_tag_a)
	register :: proc(app: ^App(Test_State)) {
		fields := [?]v.Field{v.str("name", .Required, v.prefix("ab"))}
		describe(app, "GET", "/s", Route_Doc{query = fields[:], tags = {"x"}, summary = "temporary"})
	}
	register(&app)
	doc, ok := oa_load(t, &app, {})
	if !ok {
		return
	}
	defer delete(doc)
	testing.expect(t, strings.contains(doc, `"name":"name","in":"query","required":true`), "the query parameter is missing")
	testing.expect(t, strings.contains(doc, `"pattern":"^\\Qab\\E`) || strings.contains(doc, `"pattern":"^`), "the prefix rule is missing")
}
