package ono

import "onaz:ono/middleware"
import "core:strings"
import "core:testing"

@(private = "file")
Late_Head_Value :: struct {
	one:  string,
	two:  string,
	path: string,
}

@(private = "file")
late_head_value_mw :: proc(c: ^Ctx(Test_State)) -> Res {
	_ = set_value(c, Late_Head_Value{
		one = req_header(c, "X-One"),
		two = req_header(c, "X-Two"),
		path = c.path,
	})
	return next(c)
}

@(private = "file")
late_value_handler :: proc(c: ^Ctx(Test_State)) -> Res {
	return late_reply_inline(c, proc(c: ^Ctx(Test_State), d: rawptr) -> Res {
		_ = d
		v, ok := value(c, Late_Head_Value)
		if !ok {
			return err(500, "no value")
		}
		return text(200, strings.concatenate({
			v.one, "|", v.two, "|", v.path, "|", middleware.language(c), "|", middleware.request_id(c),
		}, c.arena))
	})
}

@(test)
test_late_values_and_request_metadata :: proc(t: ^testing.T) {
	app := app_init(Test_State, Test_State{})
	defer app_destroy(&app)
	use(&app, late_head_value_mw, middleware.Request_Id{}, middleware.Language{supported = []string{"en", "de"}})
	get(&app, "/meta/:id", late_value_handler)
	client, err := test_client(&app, Test_Options{timeout_ms = 1000})
	if !testing.expect_value(t, err, .None) {
		return
	}
	defer test_end(client)
	a := test_send(client, "GET", "/meta/5?lang=de", nil, []Header_Pair{
		{name = "X-One", value = "first"},
		{name = "X-Two", value = "second"},
	})
	testing.expect_value(t, a.error, Test_Error.None)
	testing.expect_value(t, a.status, 200)
	got := string(a.body)
	testing.expect(t, strings.has_prefix(got, "first|second|/meta/5|de|"), "runtime values lost")
	testing.expect_value(t, len(got) - len("first|second|/meta/5|de|"), 32)
}

@(private = "file")
late_body_handler :: proc(c: ^Ctx(Test_State)) -> Res {
	return late_reply_inline(c, proc(c: ^Ctx(Test_State), d: rawptr) -> Res {
		_ = d
		id := param(c, "id") or_return
		v, ok := form_value(c, "b")
		if !ok {
			v = "!"
		}
		return text(200, strings.concatenate({id, "|", v, "|", string(body(c))}, c.arena))
	})
}

@(test)
test_late_body_form_and_path_values :: proc(t: ^testing.T) {
	app := app_init(Test_State, Test_State{})
	defer app_destroy(&app)
	post(&app, "/form/:id", late_body_handler)
	client, err := test_client(&app, Test_Options{timeout_ms = 1000})
	if !testing.expect_value(t, err, .None) {
		return
	}
	defer test_end(client)
	a := test_send(client, "POST", "/form/42", transmute([]u8)string("a=1&b=two"), []Header_Pair{
		{name = "Content-Type", value = "application/x-www-form-urlencoded"},
	})
	testing.expect_value(t, a.error, Test_Error.None)
	testing.expect_value(t, a.status, 200)
	testing.expect_value(t, string(a.body), "42|two|a=1&b=two")
}

@(private = "file")
late_head_handler :: proc(c: ^Ctx(Test_State)) -> Res {
	return late_reply_inline(c, proc(c: ^Ctx(Test_State), d: rawptr) -> Res {
		_ = d
		return text(200, "body that HEAD hides")
	})
}

@(test)
test_late_head_request_has_no_body :: proc(t: ^testing.T) {
	app := app_init(Test_State, Test_State{})
	defer app_destroy(&app)
	head(&app, "/h", late_head_handler)
	client, err := test_client(&app, Test_Options{timeout_ms = 1000})
	if !testing.expect_value(t, err, .None) {
		return
	}
	defer test_end(client)
	a := test_send(client, "HEAD", "/h")
	testing.expect_value(t, a.error, Test_Error.None)
	testing.expect_value(t, a.status, 200)
	testing.expect_value(t, len(a.body), 0)
}
