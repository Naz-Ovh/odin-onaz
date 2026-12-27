package ono

import "onaz:ono/middleware"
import "core:strconv"
import "core:strings"
import "core:testing"

// Tests of the language middleware: sources, names, remember, Vary, Content-Language,
// settings, skip, every kind of answer and app, group and route level.

@(private)
lang_echo :: proc(c: ^Ctx(Test_State)) -> Res {
	b := strings.builder_make(c.arena)
	strings.write_string(&b, middleware.language(c))
	strings.write_byte(&b, ':')
	num: [16]u8
	strings.write_string(&b, strconv.write_int(num[:], i64(middleware.language_index(c)), 10))
	return text(200, strings.to_string(b))
}

@(private)
lang_skip_plain :: proc(r: ^Request) -> bool {
	return r.path == "/plain"
}

@(private)
lang_stream :: proc(c: ^Ctx(Test_State)) -> Res {
	if !stream_begin(c, 200, "text/plain") {
		return Http_Error{status = 500, message = "stream"}
	}
	_, _ = write_str(c, "hello")
	_ = end(c)
	return streamed()
}

@(private)
lang_on_error :: proc(c: ^Ctx(Test_State), e: Http_Error) -> Res {
	if e.message == "handled" {
		return text(e.status, "handled")
	}
	return e
}

@(private)
lang_fail :: proc(c: ^Ctx(Test_State)) -> Res {
	return Http_Error{status = 500, message = "handled"}
}

@(private)
lang_fail_plain :: proc(c: ^Ctx(Test_State)) -> Res {
	return Http_Error{status = 500, message = "plain"}
}

@(test)
test_language_without_middleware_is_empty :: proc(t: ^testing.T) {
	zero: Request
	testing.expect_value(t, middleware.language(&zero), "")
	testing.expect_value(t, middleware.language_index(&zero), 0)
	testing.expect_value(t, middleware.language(nil), "")
	testing.expect_value(t, middleware.language_index(nil), 0)

	app := app_init(Test_State, Test_State{})
	defer app_destroy(&app)
	get(&app, "/x", lang_echo)
	rs, ok := core_start(t, &app)
	if !ok {
		return
	}
	defer stop(&rs)
	res := core_get(rs.port, "/x", "Accept-Language: pt-BR\r\n")
	expect_ok(t, &res, 200, ":0")
	_, has_language := resp_header(&res, "Content-Language")
	_, has_vary := resp_header(&res, "Vary")
	testing.expect(t, !has_language && !has_vary, "no language headers without the middleware")
}

@(test)
test_language_default_order_and_fallback :: proc(t: ^testing.T) {
	supported := [3]string{"en", "pt-BR", "de"}
	app := app_init(Test_State, Test_State{})
	defer app_destroy(&app)
	use(&app, middleware.Language{supported = supported[:]})
	get(&app, "/x", lang_echo)
	rs, ok := core_start(t, &app)
	if !ok {
		return
	}
	defer stop(&rs)

	res := core_get(rs.port, "/x")
	expect_ok(t, &res, 200, "en:0")
	lang, _ := resp_header(&res, "Content-Language")
	vary, has_vary := resp_header(&res, "Vary")
	testing.expect_value(t, lang, "en")
	testing.expect(t, has_vary && contains_sub(vary, "Accept-Language"), "Vary when the header could decide")

	res = core_get(rs.port, "/x?lang=pt_br")
	expect_ok(t, &res, 200, "pt-BR:1")
	lang, _ = resp_header(&res, "Content-Language")
	_, has_vary = resp_header(&res, "Vary")
	testing.expect_value(t, lang, "pt-BR")
	testing.expect(t, !has_vary, "query decided before the header source")

	res = core_get(rs.port, "/x?lang=fr")
	expect_ok(t, &res, 200, "en:0")
	lang, _ = resp_header(&res, "Content-Language")
	_, has_vary = resp_header(&res, "Vary")
	testing.expect(t, lang == "en" && has_vary, "unknown query falls back and still varies")

	res = core_get(rs.port, "/x?lang=fr", "Cookie: lang=de\r\n")
	expect_ok(t, &res, 200, "de:2")
	lang, _ = resp_header(&res, "Content-Language")
	_, has_vary = resp_header(&res, "Vary")
	testing.expect(t, lang == "de" && !has_vary, "cookie after an unknown query")

	res = core_get(rs.port, "/x", "Cookie: lang=pt_br\r\nAccept-Language: de\r\n")
	expect_ok(t, &res, 200, "pt-BR:1")
	lang, _ = resp_header(&res, "Content-Language")
	_, has_vary = resp_header(&res, "Vary")
	testing.expect(t, lang == "pt-BR" && !has_vary, "cookie before header, exact supported text")

	res = core_get(rs.port, "/x", "Accept-Language: de;q=0.9, pt-BR;q=0.8\r\n")
	expect_ok(t, &res, 200, "de:2")
	lang, _ = resp_header(&res, "Content-Language")
	vary, has_vary = resp_header(&res, "Vary")
	testing.expect_value(t, lang, "de")
	testing.expect(t, has_vary && contains_sub(vary, "Accept-Language"), "Vary when the header decides")

	res = core_get(rs.port, "/x", "Accept-Language: PT_br;q=0.9\r\n")
	expect_ok(t, &res, 200, "pt-BR:1")
	lang, _ = resp_header(&res, "Content-Language")
	testing.expect_value(t, lang, "pt-BR")

	res = core_get(rs.port, "/x?lang=de", "Accept-Language: pt-BR\r\n")
	expect_ok(t, &res, 200, "de:2")
	_, has_vary = resp_header(&res, "Vary")
	testing.expect(t, !has_vary, "query beats the header")

	res = core_get(rs.port, "/x?lang=en%0d%0aX-Evil:%201")
	expect_ok(t, &res, 200, "en:0")
	_, has_evil := resp_header(&res, "X-Evil")
	lang, _ = resp_header(&res, "Content-Language")
	testing.expect(t, !has_evil && lang == "en", "a hostile query value never reaches a header")
}

@(test)
test_language_custom_sources_and_names :: proc(t: ^testing.T) {
	supported := [3]string{"en", "pt-BR", "de"}
	app := app_init(Test_State, Test_State{})
	defer app_destroy(&app)

	path_group := group(&app, "/p", middleware.Language{
		supported = supported[:],
		from = []middleware.Language_Source{.Path, .Query, .Cookie, .Header},
		path_param = "locale",
	})
	get(&path_group, "/:locale/x", lang_echo)

	custom_group := group(&app, "/c", middleware.Language{
		supported = supported[:],
		query_name = "hl",
		cookie_name = "site_lang",
	})
	get(&custom_group, "/x", lang_echo)

	header_first := group(&app, "/h", middleware.Language{
		supported = supported[:],
		from = []middleware.Language_Source{.Header, .Query},
	})
	get(&header_first, "/x", lang_echo)

	query_only := group(&app, "/q", middleware.Language{
		supported = supported[:],
		from = []middleware.Language_Source{.Query},
	})
	get(&query_only, "/x", lang_echo)

	rs, ok := core_start(t, &app)
	if !ok {
		return
	}
	defer stop(&rs)

	res := core_get(rs.port, "/p/pt-BR/x?lang=de")
	expect_ok(t, &res, 200, "pt-BR:1")
	lang, _ := resp_header(&res, "Content-Language")
	_, has_vary := resp_header(&res, "Vary")
	testing.expect(t, lang == "pt-BR" && !has_vary, "path source with a custom parameter")

	res = core_get(rs.port, "/p/fr/x?lang=de")
	expect_ok(t, &res, 200, "de:2")
	_, has_vary = resp_header(&res, "Vary")
	testing.expect(t, !has_vary, "an unknown path value falls to query before the header")

	res = core_get(rs.port, "/c/x?hl=de")
	expect_ok(t, &res, 200, "de:2")
	lang, _ = resp_header(&res, "Content-Language")
	testing.expect_value(t, lang, "de")

	res = core_get(rs.port, "/c/x?lang=de")
	expect_ok(t, &res, 200, "en:0")
	_, has_vary = resp_header(&res, "Vary")
	testing.expect(t, has_vary, "the default query name is ignored when query_name is custom")

	res = core_get(rs.port, "/c/x?lang=de", "Cookie: site_lang=pt-BR\r\n")
	expect_ok(t, &res, 200, "pt-BR:1")
	lang, _ = resp_header(&res, "Content-Language")
	testing.expect_value(t, lang, "pt-BR")

	res = core_get(rs.port, "/h/x?lang=de", "Accept-Language: pt-BR\r\n")
	expect_ok(t, &res, 200, "pt-BR:1")
	_, has_vary = resp_header(&res, "Vary")
	testing.expect(t, has_vary, "header beats query when listed first")

	res = core_get(rs.port, "/h/x?lang=de")
	expect_ok(t, &res, 200, "de:2")
	_, has_vary = resp_header(&res, "Vary")
	testing.expect(t, has_vary, "Vary stays when an earlier header source could have decided")

	res = core_get(rs.port, "/q/x")
	expect_ok(t, &res, 200, "en:0")
	lang, _ = resp_header(&res, "Content-Language")
	_, has_vary = resp_header(&res, "Vary")
	testing.expect(t, lang == "en" && !has_vary, "without the header source there is no Vary")
}

@(test)
test_language_remember_cookie :: proc(t: ^testing.T) {
	supported := [2]string{"en", "pt-BR"}
	app := app_init(Test_State, Test_State{})
	defer app_destroy(&app)
	remember := group(&app, "/r", middleware.Language{supported = supported[:], remember = true})
	get(&remember, "/x", lang_echo)
	path_group := group(&app, "/p", middleware.Language{
		supported = supported[:],
		from = []middleware.Language_Source{.Path},
		remember = true,
	})
	get(&path_group, "/:lang/x", lang_echo)
	plain_group := group(&app, "/n", middleware.Language{supported = supported[:]})
	get(&plain_group, "/x", lang_echo)
	rs, ok := core_start(t, &app)
	if !ok {
		return
	}
	defer stop(&rs)

	res := core_get(rs.port, "/r/x?lang=PT_br")
	expect_ok(t, &res, 200, "pt-BR:1")
	cookie_line, has_cookie := resp_header(&res, "Set-Cookie")
	testing.expect(t, has_cookie && contains_sub(cookie_line, "lang=pt-BR"), "the cookie keeps the supported tag")
	testing.expect(t, !contains_sub(cookie_line, "PT_br"), "the client value is not copied to the cookie")
	testing.expect(t, contains_sub(cookie_line, "Path=/"), "the cookie has a root path")

	res = core_get(rs.port, "/r/x?lang=pt-BR", "Cookie: lang=en\r\n")
	expect_ok(t, &res, 200, "pt-BR:1")
	cookie_line, has_cookie = resp_header(&res, "Set-Cookie")
	testing.expect(t, has_cookie && contains_sub(cookie_line, "lang=pt-BR"), "a query pick updates the cookie")

	res = core_get(rs.port, "/r/x", "Cookie: lang=pt-BR\r\nAccept-Language: en\r\n")
	expect_ok(t, &res, 200, "pt-BR:1")
	_, has_cookie = resp_header(&res, "Set-Cookie")
	testing.expect(t, !has_cookie, "a cookie source does not set the cookie again")

	res = core_get(rs.port, "/r/x", "Accept-Language: pt-BR\r\n")
	expect_ok(t, &res, 200, "pt-BR:1")
	_, has_cookie = resp_header(&res, "Set-Cookie")
	testing.expect(t, !has_cookie, "a header source does not set the cookie")

	res = core_get(rs.port, "/r/x")
	expect_ok(t, &res, 200, "en:0")
	_, has_cookie = resp_header(&res, "Set-Cookie")
	testing.expect(t, !has_cookie, "the fallback does not set the cookie")

	res = core_get(rs.port, "/p/pt_br/x")
	expect_ok(t, &res, 200, "pt-BR:1")
	cookie_line, has_cookie = resp_header(&res, "Set-Cookie")
	testing.expect(t, has_cookie && contains_sub(cookie_line, "lang=pt-BR"), "a path pick is remembered")

	res = core_get(rs.port, "/n/x?lang=pt-BR")
	expect_ok(t, &res, 200, "pt-BR:1")
	_, has_cookie = resp_header(&res, "Set-Cookie")
	testing.expect(t, !has_cookie, "remember off leaves the cookie out")
}

@(test)
test_language_skip :: proc(t: ^testing.T) {
	supported := [2]string{"en", "pt-BR"}
	app := app_init(Test_State, Test_State{})
	defer app_destroy(&app)
	use(&app, middleware.Language{supported = supported[:], remember = true, skip = lang_skip_plain})
	get(&app, "/plain", lang_echo)
	get(&app, "/x", lang_echo)
	rs, ok := core_start(t, &app)
	if !ok {
		return
	}
	defer stop(&rs)

	res := core_get(rs.port, "/plain?lang=pt-BR", "Accept-Language: pt-BR\r\n")
	expect_ok(t, &res, 200, ":0")
	_, has_language := resp_header(&res, "Content-Language")
	_, has_vary := resp_header(&res, "Vary")
	_, has_cookie := resp_header(&res, "Set-Cookie")
	testing.expect(t, !has_language && !has_vary && !has_cookie, "skip does no language work")

	res = core_get(rs.port, "/x?lang=pt-BR")
	expect_ok(t, &res, 200, "pt-BR:1")
}

@(test)
test_language_app_group_and_route_level :: proc(t: ^testing.T) {
	app_supported := [2]string{"en", "de"}
	group_supported := [2]string{"en", "pt-BR"}
	route_supported := [2]string{"en", "fr"}
	app := app_init(Test_State, Test_State{})
	defer app_destroy(&app)
	use(&app, middleware.Language{supported = app_supported[:]})
	get(&app, "/a", lang_echo)
	g := group(&app, "/g", middleware.Language{supported = group_supported[:], query_name = "g_lang"})
	get(&g, "/x", lang_echo)
	get(&app, "/r", lang_echo, middleware.Language{supported = route_supported[:], query_name = "r_lang"})
	rs, ok := core_start(t, &app)
	if !ok {
		return
	}
	defer stop(&rs)

	res := core_get(rs.port, "/a?lang=de")
	expect_ok(t, &res, 200, "de:1")
	lang, _ := resp_header(&res, "Content-Language")
	testing.expect_value(t, lang, "de")

	res = core_get(rs.port, "/g/x?g_lang=pt-BR")
	expect_ok(t, &res, 200, "pt-BR:1")
	lang, _ = resp_header(&res, "Content-Language")
	testing.expect_value(t, lang, "pt-BR")

	res = core_get(rs.port, "/r?r_lang=fr")
	expect_ok(t, &res, 200, "fr:1")
	lang, _ = resp_header(&res, "Content-Language")
	testing.expect_value(t, lang, "fr")
}

@(test)
test_language_headers_on_every_answer :: proc(t: ^testing.T) {
	supported := [2]string{"en", "pt-BR"}
	app := app_init(Test_State, Test_State{})
	defer app_destroy(&app)
	use(&app, middleware.Language{supported = supported[:]})
	on_error(&app, lang_on_error)
	get(&app, "/ok", lang_echo)
	get(&app, "/fail", lang_fail)
	get(&app, "/fail-plain", lang_fail_plain)
	post(&app, "/only", core_ok)
	get(&app, "/stream", lang_stream)
	rs, ok := core_start(t, &app)
	if !ok {
		return
	}
	defer stop(&rs)
	accept := "Accept-Language: pt-BR\r\n"

	res := core_get(rs.port, "/ok", accept)
	expect_ok(t, &res, 200, "pt-BR:1")
	lang, _ := resp_header(&res, "Content-Language")
	testing.expect_value(t, lang, "pt-BR")

	res = core_get(rs.port, "/missing", accept)
	expect_ok(t, &res, 404, "Not Found\n")
	lang, _ = resp_header(&res, "Content-Language")
	testing.expect_value(t, lang, "pt-BR")

	res = core_get(rs.port, "/only", accept)
	expect_ok(t, &res, 405, "Method Not Allowed\n")
	lang, _ = resp_header(&res, "Content-Language")
	testing.expect_value(t, lang, "pt-BR")

	res = core_get(rs.port, "/fail", accept)
	expect_ok(t, &res, 500, "handled")
	lang, _ = resp_header(&res, "Content-Language")
	testing.expect_value(t, lang, "pt-BR")

	res = core_get(rs.port, "/fail-plain", accept)
	expect_ok(t, &res, 500, "plain")
	lang, _ = resp_header(&res, "Content-Language")
	testing.expect_value(t, lang, "pt-BR")

	res = core_get(rs.port, "/stream", accept)
	testing.expect(t, res.ok && res.status == 200, "stream answer")
	lang, _ = resp_header(&res, "Content-Language")
	testing.expect_value(t, lang, "pt-BR")
}

@(test)
test_language_vary_merges_with_cors :: proc(t: ^testing.T) {
	supported := [2]string{"en", "pt-BR"}
	app := app_init(Test_State, Test_State{})
	defer app_destroy(&app)
	use(
		&app,
		middleware.Cors{allow_origins = []string{"https://a.example"}},
		middleware.Language{supported = supported[:]},
	)
	get(&app, "/x", lang_echo)
	rs, ok := core_start(t, &app)
	if !ok {
		return
	}
	defer stop(&rs)

	res := core_get(rs.port, "/x", "Origin: https://a.example\r\nAccept-Language: pt-BR\r\n")
	expect_ok(t, &res, 200, "pt-BR:1")
	vary, has_vary := resp_header(&res, "Vary")
	testing.expect(t, has_vary && contains_sub(vary, "Origin") && contains_sub(vary, "Accept-Language"), "Vary keeps both tokens")
	testing.expect_value(t, resp_header_count(&res, "Vary"), 1)

	res = core_get(rs.port, "/x", "Origin: https://a.example\r\n")
	expect_ok(t, &res, 200, "en:0")
	vary, _ = resp_header(&res, "Vary")
	lang, _ := resp_header(&res, "Content-Language")
	testing.expect(t, contains_sub(vary, "Origin") && contains_sub(vary, "Accept-Language"), "both tokens without Accept-Language")
	testing.expect_value(t, lang, "en")
}

@(test)
test_language_wrong_settings_are_an_app_error :: proc(t: ^testing.T) {
	bad := [?]Middleware(Test_State){
		middleware.Language{},
		middleware.Language{supported = []string{""}},
		middleware.Language{supported = []string{"en", "en"}},
		middleware.Language{supported = []string{"pt-BR", "PT_br"}},
		middleware.Language{supported = []string{"en!"}},
		middleware.Language{supported = []string{"abcdefghijklmnopqrstuvwxyzabcdefghij"}},
		middleware.Language{supported = []string{"en"}, cookie_name = "bad name"},
		middleware.Language{supported = []string{"en"}, cookie_name = "x\r\nY"},
		middleware.Language{supported = []string{"en"}, from = []middleware.Language_Source{middleware.Language_Source(99)}},
	}
	for mw, i in bad {
		err, has_text := core_bad_app(mw)
		testing.expectf(t, err == .Invalid && has_text, "case %d: error %v, has text %v", i, err, has_text)
	}
}

@(test)
test_language_valid_settings_start :: proc(t: ^testing.T) {
	good := [?]Middleware(Test_State){
		middleware.Language{supported = []string{"en"}},
		middleware.Language{
			supported = []string{"en", "pt-BR"},
			from = []middleware.Language_Source{.Path, .Query, .Cookie, .Header},
			path_param = "locale",
			query_name = "hl",
			cookie_name = "site_lang",
			remember = true,
		},
		middleware.Language{supported = []string{"pt-BR", "en"}, from = []middleware.Language_Source{.Header}},
	}
	for mw, i in good {
		err, has_text := core_bad_app(mw)
		testing.expectf(t, err == .None && !has_text, "case %d: error %v, has text %v", i, err, has_text)
	}
}
