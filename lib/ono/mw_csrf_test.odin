package ono

import "core:testing"

@(private)
csrf_test_check :: proc(r: ^Request, origin: string) -> bool {
	return r.path == "/x" && origin == "https://check.example"
}

@(test)
test_csrf_requests :: proc(t: ^testing.T) {
	app := app_init(Test_State, Test_State{})
	defer app_destroy(&app)
	use(&app, Csrf_Config{trusted_origins = []string{"https://trusted.example"}, check = csrf_test_check})
	post(&app, "/x", core_ok)
	get(&app, "/x", core_ok)
	rs, ok := core_start(t, &app)
	if !ok {
		return
	}
	defer stop(&rs)
	cases := [?]struct {method, headers: string, status: int}{
		{"GET", "Origin: null\r\n", 200},
		{"POST", "", 200},
		{"POST", "Origin: http://X:80\r\n", 200},
		{"POST", "Origin: https://x:443\r\n", 200},
		{"POST", "Origin: https://x:444\r\n", 403},
		{"POST", "Origin: null\r\n", 403},
		{"POST", "Sec-Fetch-Site: same-origin\r\n", 200},
		{"POST", "Sec-Fetch-Site: none\r\n", 200},
		{"POST", "Sec-Fetch-Site: cross-site\r\n", 403},
		{"POST", "Sec-Fetch-Site: cross-site\r\nOrigin: https://trusted.example:443\r\n", 200},
		{"POST", "Sec-Fetch-Site: cross-site\r\nOrigin: https://check.example\r\n", 200},
		{"POST", "Origin: https://evil.example\r\n", 403},
	}
	for item in cases {
		res := cors_req(rs.port, item.method, "/x", item.headers)
		testing.expectf(t, res.status == item.status, "%s %q: got %d, want %d", item.method, item.headers, res.status, item.status)
	}
}

@(test)
test_csrf_authorities :: proc(t: ^testing.T) {
	invalid := [?]string{"", "user@x", "x/path", "x:", "x:99999", "x:80:80", "[::1", "[::1]x"}
	for value in invalid {
		testing.expectf(t, !csrf_authority_valid(value), "%q must be rejected", value)
	}
	valid := [?]string{"x", "X:443", "[::1]", "[::1]:80"}
	for value in valid {
		testing.expectf(t, csrf_authority_valid(value), "%q must be accepted", value)
	}
}

@(private)
csrf_skip_test :: proc(r: ^Request) -> bool {
	return r.path == "/skip"
}

@(test)
test_csrf_scopes_and_skip :: proc(t: ^testing.T) {
	app := app_init(Test_State, Test_State{})
	defer app_destroy(&app)
	use(&app, Csrf_Config{skip = csrf_skip_test, trusted_origins = []string{"https://app.example"}})
	post(&app, "/skip", core_ok)
	post(&app, "/app", core_ok)
	g := group(&app, "/group", Csrf_Config{trusted_origins = []string{"https://group.example"}})
	post(&g, "/x", core_ok)
	post(&app, "/route", core_ok, Csrf_Config{trusted_origins = []string{"https://route.example"}})
	rs, ok := core_start(t, &app)
	if !ok {
		return
	}
	defer stop(&rs)
	cross := "Sec-Fetch-Site: cross-site\r\nOrigin: https://app.example\r\n"
	res := cors_req(rs.port, "POST", "/skip", "Origin: null\r\n")
	expect_ok(t, &res, 200, "ok")
	res = cors_req(rs.port, "POST", "/app", cross)
	expect_ok(t, &res, 200, "ok")
	res = cors_req(rs.port, "POST", "/group/x", cross)
	expect_ok(t, &res, 403, "Forbidden")
	res = cors_req(rs.port, "POST", "/route", cross)
	expect_ok(t, &res, 403, "Forbidden")
}

@(test)
test_csrf_invalid_settings :: proc(t: ^testing.T) {
	invalid := [?]string{"null", "https://", "https://x/path", "ftp://x", "https://x:99999"}
	for origin in invalid {
		err, has_text := core_bad_app(Csrf_Config{trusted_origins = []string{origin}})
		testing.expectf(t, err == .Invalid && has_text, "origin %q must fail setup", origin)
	}
}
