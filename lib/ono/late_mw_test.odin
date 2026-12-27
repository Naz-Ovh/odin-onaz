package ono

import "onaz:ono/middleware"
import session_core "onaz:ono/middleware/session"
import "core:strings"
import "core:testing"
import "onaz:crypto/jwt"

// late_reply_inline defers the answer and posts its late_run immediately from the loop.
@(private)
late_reply_inline :: proc(c: ^Ctx($S), run: proc(c: ^Ctx(S), data: rawptr) -> Res, data: rawptr = nil) -> Res {
	late, ok := defer_reply(c, 2)
	if !ok {
		_ = header(c, "Retry-After", "1")
		return Http_Error{status = 503, message = "busy"}
	}
	if !late_run(late, run, data) {
		return Http_Error{status = 500, message = "late_run"}
	}
	return later()
}

@(private)
late_inline_handler :: proc(c: ^Ctx(Test_State)) -> Res {
	return late_reply_inline(c, proc(c: ^Ctx(Test_State), d: rawptr) -> Res {
		_ = d
		id := param(c, "id") or_return
		return text(200, strings.concatenate({id, "|", req_header(c, "X-Test"), "|", c.path}, c.arena))
	})
}

@(test)
test_late_test_client_inline :: proc(t: ^testing.T) {
	app := app_init(Test_State, Test_State{})
	defer app_destroy(&app)
	get(&app, "/items/:id", late_inline_handler)
	client, err := test_client(&app, Test_Options{timeout_ms = 1000})
	if !testing.expect_value(t, err, .None) {
		return
	}
	defer test_end(client)
	a := test_send(client, "GET", "/items/42?q=1", nil, []Header_Pair{{name = "X-Test", value = "abc"}})
	testing.expect_value(t, a.error, Test_Error.None)
	testing.expect_value(t, a.status, 200)
	testing.expect_value(t, string(a.body), "42|abc|/items/42")
}

@(private = "file")
late_redefer_handler :: proc(c: ^Ctx(Test_State)) -> Res {
	late, ok := defer_reply(c, 2)
	if !ok {
		return err(503, "busy")
	}
	if !late_run(late, proc(c: ^Ctx(Test_State), d: rawptr) -> Res {
		_ = d
		late2, ok2 := defer_reply(c, 2)
		if !ok2 {
			return err(500, "defer 2")
		}
		if !late_run(late2, proc(c: ^Ctx(Test_State), d2: rawptr) -> Res {
			_ = d2
			return text(200, "second")
		}) {
			return err(500, "run 2")
		}
		return later()
	}) {
		return err(500, "run 1")
	}
	return later()
}

@(test)
test_late_redefer_after_a_new_defer_reply :: proc(t: ^testing.T) {
	app := app_init(Test_State, Test_State{})
	defer app_destroy(&app)
	get(&app, "/x", late_redefer_handler)
	client, err := test_client(&app, Test_Options{timeout_ms = 1000})
	if !testing.expect_value(t, err, .None) {
		return
	}
	defer test_end(client)
	a := test_send(client, "GET", "/x")
	testing.expect_value(t, a.error, Test_Error.None)
	testing.expect_value(t, a.status, 200)
	testing.expect_value(t, string(a.body), "second")
}

@(private = "file")
late_wait_handler :: proc(c: ^Ctx(Test_State)) -> Res {
	late, ok := defer_reply(c, 2)
	if !ok {
		return err(503, "busy")
	}
	if !late_run(late, proc(c: ^Ctx(Test_State), d: rawptr) -> Res {
		_ = d
		return next(c)
	}) {
		return err(500, "late_run")
	}
	return later()
}

@(private = "file")
late_alt_reject :: proc(c: ^Ctx(Test_State)) -> Res {
	_ = c
	return err(401, "rejected")
}

@(private = "file")
late_chain_handler :: proc(c: ^Ctx(Test_State)) -> Res {
	id := param(c, "id") or_return
	return text(200, strings.concatenate({"ok:", id}, c.arena))
}

@(test)
test_late_middleware_wait_and_some :: proc(t: ^testing.T) {
	app := app_init(Test_State, Test_State{})
	defer app_destroy(&app)
	use(&app, some(&app, late_wait_handler, late_alt_reject))
	get(&app, "/x/:id", late_chain_handler)
	client, err := test_client(&app, Test_Options{timeout_ms = 1000})
	if !testing.expect_value(t, err, .None) {
		return
	}
	defer test_end(client)
	a := test_send(client, "GET", "/x/7")
	testing.expect_value(t, a.error, Test_Error.None)
	testing.expect_value(t, a.status, 200)
	testing.expect_value(t, string(a.body), "ok:7")
}

@(private = "file")
late_basic_handler :: proc(c: ^Ctx(Test_State)) -> Res {
	return late_reply_inline(c, proc(c: ^Ctx(Test_State), d: rawptr) -> Res {
		_ = d
		return text(200, middleware.basic_user(c))
	})
}

@(private = "file")
late_bearer_handler :: proc(c: ^Ctx(Test_State)) -> Res {
	return late_reply_inline(c, proc(c: ^Ctx(Test_State), d: rawptr) -> Res {
		_ = d
		return text(200, req_header(c, "Authorization"))
	})
}

@(private = "file")
late_jwt_handler :: proc(c: ^Ctx(Test_State)) -> Res {
	return late_reply_inline(c, proc(c: ^Ctx(Test_State), d: rawptr) -> Res {
		_ = d
		return text(200, strings.concatenate({
			c.jwt_claims.sub, "|", c.jwt_claims.iss, "|", string(c.jwt_payload),
		}, c.arena))
	})
}

@(test)
test_late_login_middleware_identity :: proc(t: ^testing.T) {
	app := app_init(Test_State, Test_State{})
	defer app_destroy(&app)
	use(&app, middleware.Basic{users = []middleware.Basic_User{{"alice", "pass"}}, realm = "members"})
	get(&app, "/x", late_basic_handler)
	client, err := test_client(&app, Test_Options{timeout_ms = 1000})
	if !testing.expect_value(t, err, .None) {
		return
	}
	headers := []Header_Pair{
		{name = "Authorization", value = "Basic YWxpY2U6cGFzcw=="},
	}
	a := test_send(client, "GET", "/x", nil, headers)
	testing.expect_value(t, a.error, Test_Error.None)
	testing.expect_value(t, string(a.body), "alice")
	test_end(client)

	app2 := app_init(Test_State, Test_State{})
	defer app_destroy(&app2)
	use(&app2, middleware.Bearer{tokens = []string{"secret"}})
	get(&app2, "/x", late_bearer_handler)
	c2, err2 := test_client(&app2, Test_Options{timeout_ms = 1000})
	if !testing.expect_value(t, err2, .None) {
		return
	}
	a = test_send(c2, "GET", "/x", nil, []Header_Pair{{name = "Authorization", value = "Bearer secret"}})
	testing.expect_value(t, a.error, Test_Error.None)
	testing.expect_value(t, string(a.body), "Bearer secret")
	test_end(c2)

	app3 := app_init(Test_State, Test_State{})
	defer app_destroy(&app3)
	use(&app3, batteries_jwt_config())
	get(&app3, "/x", late_jwt_handler)
	c3, err3 := test_client(&app3, Test_Options{timeout_ms = 1000})
	if !testing.expect_value(t, err3, .None) {
		return
	}
	token, terr := jwt.sign_claims(.HS256, jwt.Key(jwt.hmac_key_prepare(batteries_secret(JWT_TEST_SECRET))), jwt.Claims{sub = "alice", iss = "issuer"}, "")
	if !testing.expect_value(t, terr, jwt.Error.None) {
		test_end(c3)
		return
	}
	defer delete(token)
	bearer := strings.concatenate({"Bearer ", token})
	defer delete(bearer)
	a = test_send(c3, "GET", "/x", nil, []Header_Pair{{name = "Authorization", value = bearer}})
	testing.expect_value(t, a.error, Test_Error.None)
	testing.expect_value(t, string(a.body), "alice|issuer|{\"iss\":\"issuer\",\"sub\":\"alice\"}")
	test_end(c3)
}

@(private = "file")
late_session_set_before :: proc(c: ^Ctx(Test_State)) -> Res {
	if !session_core.set(c, "name", "alice") {
		return err(500, "set")
	}
	return late_reply_inline(c, proc(c: ^Ctx(Test_State), d: rawptr) -> Res {
		_ = d
		return text(200, "set-before")
	})
}

@(private = "file")
late_session_set_after :: proc(c: ^Ctx(Test_State)) -> Res {
	return late_reply_inline(c, proc(c: ^Ctx(Test_State), d: rawptr) -> Res {
		_ = d
		if !session_core.set(c, "name", "bob") {
			return err(500, "set")
		}
		return text(200, "set-after")
	})
}

@(private = "file")
late_session_get_after :: proc(c: ^Ctx(Test_State)) -> Res {
	return late_reply_inline(c, proc(c: ^Ctx(Test_State), d: rawptr) -> Res {
		_ = d
		v, ok := session_core.get(c, "name")
		return text(200, v if ok else "empty")
	})
}

@(test)
test_late_session_loaded_and_saved_after_move :: proc(t: ^testing.T) {
	secret: [32]u8
	secret[0], secret[1] = 7, 9
	for store in ([2]session_core.Store{.Cookie, .Memory}) {
		app := app_init(Test_State, Test_State{})
		use(&app, middleware.Session{store = store, secret = secret[:], max_sessions = 4, max_bytes = 4096})
		get(&app, "/set-before", late_session_set_before)
		get(&app, "/set-after", late_session_set_after)
		get(&app, "/get-after", late_session_get_after)
		client, err := test_client(&app, Test_Options{timeout_ms = 1000, keep_cookies = true})
		if !testing.expect_value(t, err, .None) {
			app_destroy(&app)
			continue
		}
		a := test_send(client, "GET", "/set-before")
		testing.expect_value(t, a.error, Test_Error.None)
		testing.expect_value(t, string(a.body), "set-before")
		a = test_send(client, "GET", "/get-after")
		testing.expect_value(t, a.error, Test_Error.None)
		testing.expect_value(t, string(a.body), "alice")
		a = test_send(client, "GET", "/set-after")
		testing.expect_value(t, a.error, Test_Error.None)
		testing.expect_value(t, string(a.body), "set-after")
		a = test_send(client, "GET", "/get-after")
		testing.expect_value(t, a.error, Test_Error.None)
		testing.expect_value(t, string(a.body), "bob")
		test_end(client)
		app_destroy(&app)
	}
}

@(private = "file")
Mount_Outer :: struct {
	name: string,
	ans:  int,
	fin:  int,
}

@(private = "file")
Mount_Mid :: struct {
	name: string,
	ans:  int,
	fin:  int,
}

@(private = "file")
Mount_Inner :: struct {
	name: string,
	ans:  int,
	fin:  int,
}

@(private = "file")
mount_hook_ans :: proc(r: ^Request, res: ^Res, data: rawptr) {
	_ = r
	_ = res
	(cast(^int)data)^ += 1
}

@(private = "file")
mount_hook_fin :: proc(r: ^Request, status: u16, bytes: int, data: rawptr) {
	_ = r
	_ = status
	_ = bytes
	(cast(^int)data)^ += 1
}

@(private = "file")
mount_outer_mw :: proc(c: ^Ctx(Mount_Outer)) -> Res {
	_ = on_answer(c, mount_hook_ans, &c.app.ans)
	_ = on_finish(c, mount_hook_fin, &c.app.fin)
	return next(c)
}

@(private = "file")
mount_mid_mw :: proc(c: ^Ctx(Mount_Mid)) -> Res {
	_ = on_answer(c, mount_hook_ans, &c.app.ans)
	_ = on_finish(c, mount_hook_fin, &c.app.fin)
	return next(c)
}

@(private = "file")
mount_inner_mw :: proc(c: ^Ctx(Mount_Inner)) -> Res {
	_ = on_answer(c, mount_hook_ans, &c.app.ans)
	_ = on_finish(c, mount_hook_fin, &c.app.fin)
	return next(c)
}

@(private = "file")
mount_late_handler :: proc(c: ^Ctx(Mount_Inner)) -> Res {
	return late_reply_inline(c, proc(c: ^Ctx(Mount_Inner), d: rawptr) -> Res {
		_ = d
		id := param(c, "id") or_return
		return text(200, strings.concatenate({
			c.app.name, "|", id, "|", c.path, "|", full_path(c), "|", route_pattern(c),
		}, c.arena))
	})
}

@(test)
test_late_mounted_twice_with_hooks_of_all_apps :: proc(t: ^testing.T) {
	inner := app_init(Mount_Inner, Mount_Inner{name = "inner"})
	defer app_destroy(&inner)
	use(&inner, mount_inner_mw)
	get(&inner, "/leaf/:id", mount_late_handler)
	mid := app_init(Mount_Mid, Mount_Mid{name = "mid"})
	defer app_destroy(&mid)
	use(&mid, mount_mid_mw)
	if !testing.expect(t, mount(&mid, "/in", &inner)) {
		return
	}
	outer := app_init(Mount_Outer, Mount_Outer{name = "outer"})
	defer app_destroy(&outer)
	use(&outer, mount_outer_mw)
	if !testing.expect(t, mount(&outer, "/mid", &mid)) {
		return
	}
	client, err := test_client(&outer, Test_Options{timeout_ms = 1000})
	if !testing.expect_value(t, err, .None) {
		return
	}
	defer test_end(client)
	a := test_send(client, "GET", "/mid/in/leaf/9")
	testing.expect_value(t, a.error, Test_Error.None)
	testing.expect_value(t, a.status, 200)
	testing.expect_value(t, string(a.body), "inner|9|/leaf/9|/mid/in/leaf/9|/mid/in/leaf/:id")
	testing.expect_value(t, outer.state.ans, 1)
	testing.expect_value(t, outer.state.fin, 1)
	testing.expect_value(t, mid.state.ans, 1)
	testing.expect_value(t, mid.state.fin, 1)
	testing.expect_value(t, inner.state.ans, 1)
	testing.expect_value(t, inner.state.fin, 1)
}
