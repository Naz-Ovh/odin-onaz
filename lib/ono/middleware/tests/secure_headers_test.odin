package ono_middleware_tests

import "onaz:ono"
import "onaz:ono/middleware"
import secure_headers_core "onaz:ono/middleware/secure_headers"
import "core:strings"
import "core:testing"

// Tests of the security headers middleware.

@(private)
sh_own_headers :: proc(c: ^ono.Ctx(Test_State)) -> ono.Res {
	_ = ono.header(c, "X-Frame-Options", "DENY")
	_ = ono.header(c, "referrer-policy", "origin")
	return ono.text(200, "own")
}

@(private)
sh_own_csp :: proc(c: ^ono.Ctx(Test_State)) -> ono.Res {
	_ = ono.header(c, "Content-Security-Policy", "default-src 'none'")
	return ono.text(200, "csp")
}

@(private)
sh_nonce_body :: proc(c: ^ono.Ctx(Test_State)) -> ono.Res {
	return ono.text(200, secure_headers_core.nonce(c))
}

@(private)
sh_fail :: proc(c: ^ono.Ctx(Test_State)) -> ono.Res {
	return ono.Http_Error{status = 500, message = "boom"}
}

@(private)
sh_stream :: proc(c: ^ono.Ctx(Test_State)) -> ono.Res {
	if !ono.stream_begin(c, 200, "text/plain") {
		return ono.Http_Error{status = 500, message = "stream"}
	}
	_, _ = ono.write_str(c, "hi")
	_ = ono.end(c)
	return ono.streamed()
}

@(private)
sh_skip_plain :: proc(r: ^ono.Request) -> bool {
	return r.path == "/plain"
}

// sh_header checks one header value and its count in res.
@(private)
sh_header :: proc(t: ^testing.T, res: ^Test_Response, name, want: string) {
	value, has := resp_header(res, name)
	testing.expectf(t, has && value == want, "%s: %q, want %q", name, value, want)
	testing.expectf(t, resp_header_count(res, name) <= 1, "%s: sent %d times", name, resp_header_count(res, name))
}

// sh_absent checks that res has no header with that name.
@(private)
sh_absent :: proc(t: ^testing.T, res: ^Test_Response, name: string) {
	_, has := resp_header(res, name)
	testing.expectf(t, !has, "%s must not be sent", name)
}

@(private)
sh_defaults_ok :: proc(t: ^testing.T, res: ^Test_Response) {
	sh_header(t, res, "Cross-Origin-Opener-Policy", "same-origin")
	sh_header(t, res, "Cross-Origin-Resource-Policy", "same-origin")
	sh_header(t, res, "Origin-Agent-Cluster", "?1")
	sh_header(t, res, "Referrer-Policy", "no-referrer")
	sh_header(t, res, "Strict-Transport-Security", "max-age=15552000; includeSubDomains")
	sh_header(t, res, "X-Content-Type-Options", "nosniff")
	sh_header(t, res, "X-DNS-Prefetch-Control", "off")
	sh_header(t, res, "X-Download-Options", "noopen")
	sh_header(t, res, "X-Frame-Options", "SAMEORIGIN")
	sh_header(t, res, "X-Permitted-Cross-Domain-Policies", "none")
	sh_header(t, res, "X-XSS-Protection", "0")
	sh_absent(t, res, "Cross-Origin-Embedder-Policy")
	sh_absent(t, res, "Content-Security-Policy")
	sh_absent(t, res, "Content-Security-Policy-Report-Only")
	sh_absent(t, res, "Permissions-Policy")
	sh_absent(t, res, "Reporting-Endpoints")
}

@(test)
test_secure_headers_defaults :: proc(t: ^testing.T) {
	app := ono.app_init(Test_State, Test_State{})
	defer ono.app_destroy(&app)
	ono.use(&app, middleware.Secure_Headers{})
	ono.get(&app, "/x", core_ok)
	rs, ok := core_start(t, &app)
	if !ok {
		return
	}
	defer ono.stop(&rs)
	res := core_get(rs.port, "/x")
	expect_ok(t, &res, 200, "ok")
	sh_defaults_ok(t, &res)
	res = core_get(rs.port, "/missing")
	expect_ok(t, &res, 404, "Not Found\n")
	sh_defaults_ok(t, &res)
}

@(test)
test_secure_headers_settings :: proc(t: ^testing.T) {
	cfg := middleware.Secure_Headers{
		cross_origin_embedder_policy      = "require-corp",
		cross_origin_opener_policy        = false,
		cross_origin_resource_policy      = "cross-origin",
		origin_agent_cluster              = false,
		referrer_policy                   = "strict-origin",
		strict_transport_security         = "max-age=60",
		x_content_type_options            = false,
		x_dns_prefetch_control            = "on",
		x_download_options                = false,
		x_frame_options                   = "DENY",
		x_permitted_cross_domain_policies = false,
		x_xss_protection                  = false,
	}
	app := ono.app_init(Test_State, Test_State{})
	defer ono.app_destroy(&app)
	ono.use(&app, cfg)
	ono.get(&app, "/x", core_ok)
	rs, ok := core_start(t, &app)
	if !ok {
		return
	}
	defer ono.stop(&rs)
	res := core_get(rs.port, "/x")
	expect_ok(t, &res, 200, "ok")
	sh_header(t, &res, "Cross-Origin-Embedder-Policy", "require-corp")
	sh_absent(t, &res, "Cross-Origin-Opener-Policy")
	sh_header(t, &res, "Cross-Origin-Resource-Policy", "cross-origin")
	sh_absent(t, &res, "Origin-Agent-Cluster")
	sh_header(t, &res, "Referrer-Policy", "strict-origin")
	sh_header(t, &res, "Strict-Transport-Security", "max-age=60")
	sh_absent(t, &res, "X-Content-Type-Options")
	sh_header(t, &res, "X-DNS-Prefetch-Control", "on")
	sh_absent(t, &res, "X-Download-Options")
	sh_header(t, &res, "X-Frame-Options", "DENY")
	sh_absent(t, &res, "X-Permitted-Cross-Domain-Policies")
	sh_absent(t, &res, "X-XSS-Protection")

	all_on := middleware.Secure_Headers{
		cross_origin_opener_policy  = true,
		origin_agent_cluster        = true,
		referrer_policy             = true,
		x_content_type_options      = true,
		x_frame_options             = true,
		x_xss_protection            = true,
	}
	app2 := ono.app_init(Test_State, Test_State{})
	defer ono.app_destroy(&app2)
	ono.use(&app2, all_on)
	ono.get(&app2, "/x", core_ok)
	rs2, ok2 := core_start(t, &app2)
	if !ok2 {
		return
	}
	defer ono.stop(&rs2)
	res = core_get(rs2.port, "/x")
	expect_ok(t, &res, 200, "ok")
	sh_header(t, &res, "Cross-Origin-Opener-Policy", "same-origin")
	sh_header(t, &res, "Origin-Agent-Cluster", "?1")
	sh_header(t, &res, "Referrer-Policy", "no-referrer")
	sh_header(t, &res, "X-Content-Type-Options", "nosniff")
	sh_header(t, &res, "X-Frame-Options", "SAMEORIGIN")
	sh_header(t, &res, "X-XSS-Protection", "0")
}

@(test)
test_secure_headers_all_off_is_idle :: proc(t: ^testing.T) {
	cfg := middleware.Secure_Headers{
		cross_origin_opener_policy        = false,
		cross_origin_resource_policy      = false,
		origin_agent_cluster              = false,
		referrer_policy                   = false,
		strict_transport_security         = false,
		x_content_type_options            = false,
		x_dns_prefetch_control            = false,
		x_download_options                = false,
		x_frame_options                   = false,
		x_permitted_cross_domain_policies = false,
		x_xss_protection                  = false,
	}
	app := ono.app_init(Test_State, Test_State{})
	defer ono.app_destroy(&app)
	ono.use(&app, cfg)
	ono.get(&app, "/x", core_ok)
	rs, ok := core_start(t, &app)
	if !ok {
		return
	}
	defer ono.stop(&rs)
	res := core_get(rs.port, "/x")
	expect_ok(t, &res, 200, "ok")
	sh_absent(t, &res, "X-Frame-Options")
	sh_absent(t, &res, "Referrer-Policy")
	sh_absent(t, &res, "Cross-Origin-Resource-Policy")
}

@(test)
test_secure_headers_csp_static_and_report_only :: proc(t: ^testing.T) {
	app := ono.app_init(Test_State, Test_State{})
	defer ono.app_destroy(&app)
	ono.use(&app, middleware.Secure_Headers{
		content_security_policy = secure_headers_core.Csp{
			default_src = []string{"'self'"},
			img_src = []string{"*", "data:"},
			report_uri = "/report",
			report_to = "csp-endpoint",
			sandbox = []string{"allow-scripts"},
			require_trusted_types_for = []string{"'script'"},
			trusted_types = []string{"'none'"},
			upgrade_insecure_requests = true,
			block_all_mixed_content = true,
		},
		content_security_policy_report_only = secure_headers_core.Csp{
			default_src = []string{"'none'"},
		},
	})
	ono.get(&app, "/x", core_ok)
	rs, ok := core_start(t, &app)
	if !ok {
		return
	}
	defer ono.stop(&rs)
	res := core_get(rs.port, "/x")
	expect_ok(t, &res, 200, "ok")
	sh_header(t, &res, "Content-Security-Policy",
		"default-src 'self'; img-src * data:; require-trusted-types-for 'script'; " +
		"trusted-types 'none'; sandbox allow-scripts; report-uri /report; report-to csp-endpoint; " +
		"upgrade-insecure-requests; block-all-mixed-content")
	sh_header(t, &res, "Content-Security-Policy-Report-Only", "default-src 'none'")
}

@(test)
test_secure_headers_permissions_and_reporting :: proc(t: ^testing.T) {
	app := ono.app_init(Test_State, Test_State{})
	defer ono.app_destroy(&app)
	ono.use(&app, middleware.Secure_Headers{
		permissions_policy = []secure_headers_core.Permission{
			{name = "camera"},
			{name = "microphone", allow = []string{"self"}},
			{name = "geolocation", allow = []string{"self", "https://app.example"}},
			{name = "fullscreen", allow = []string{"*"}},
		},
		reporting_endpoints = []secure_headers_core.Reporting_Endpoint{
			{name = "default", url = "https://app.example/reports"},
			{name = "csp-endpoint", url = "https://app.example/csp"},
		},
	})
	ono.get(&app, "/x", core_ok)
	rs, ok := core_start(t, &app)
	if !ok {
		return
	}
	defer ono.stop(&rs)
	res := core_get(rs.port, "/x")
	expect_ok(t, &res, 200, "ok")
	sh_header(t, &res, "Permissions-Policy",
		"camera=(), microphone=(self), geolocation=(self \"https://app.example\"), fullscreen=*")
	sh_header(t, &res, "Reporting-Endpoints",
		"default=\"https://app.example/reports\", csp-endpoint=\"https://app.example/csp\"")
}

// sh_nonce_in checks that nonce looks like the base64 of 16 bytes.
@(private)
sh_nonce_ok :: proc(nonce: string) -> bool {
	if len(nonce) != secure_headers_core.NONCE_B64_BYTES || nonce[len(nonce) - 2] != '=' || nonce[len(nonce) - 1] != '=' {
		return false
	}
	for i in 0 ..< len(nonce) - 2 {
		ch := nonce[i]
		ok := (ch >= 'a' && ch <= 'z') || (ch >= 'A' && ch <= 'Z') || (ch >= '0' && ch <= '9') ||
			ch == '+' || ch == '/'
		if !ok {
			return false
		}
	}
	return true
}

@(test)
test_secure_headers_nonce_per_request :: proc(t: ^testing.T) {
	app := ono.app_init(Test_State, Test_State{})
	defer ono.app_destroy(&app)
	ono.use(&app, middleware.Secure_Headers{
		content_security_policy = secure_headers_core.Csp{
			default_src = []string{"'self'"},
			script_src = []string{"'self'", secure_headers_core.CSP_NONCE},
			style_src = []string{secure_headers_core.CSP_NONCE},
		},
		content_security_policy_report_only = secure_headers_core.Csp{
			script_src = []string{secure_headers_core.CSP_NONCE},
		},
	})
	ono.get(&app, "/nonce", sh_nonce_body)
	ono.get(&app, "/x", core_ok)
	rs, ok := core_start(t, &app)
	if !ok {
		return
	}
	defer ono.stop(&rs)
	seen: [24][secure_headers_core.NONCE_B64_BYTES]u8
	count := 0
	for _ in 0 ..< 24 {
		res := core_get(rs.port, "/nonce")
		testing.expectf(t, res.ok && res.status == 200, "nonce request failed (status=%d)", res.status)
		nonce := string(res.body[:res.body_len])
		if !testing.expectf(t, sh_nonce_ok(nonce), "nonce %q is not base64 of 16 bytes", nonce) {
			continue
		}
		for i in 0 ..< count {
			if string(seen[i][:]) == nonce {
				testing.expectf(t, false, "nonce %q was used twice", nonce)
			}
		}
		if count < len(seen) {
			copy(seen[count][:], nonce)
			count += 1
		}
		phrase := strings.concatenate({"'nonce-", nonce, "'"})
		defer delete(phrase)
		value, has := resp_header(&res, "Content-Security-Policy")
		testing.expect(t, has, "CSP header is sent")
		want := strings.concatenate({"default-src 'self'; script-src 'self' ", phrase, "; style-src ", phrase})
		defer delete(want)
		testing.expectf(t, value == want, "CSP %q, want %q", value, want)
		report, has_report := resp_header(&res, "Content-Security-Policy-Report-Only")
		want_report := strings.concatenate({"script-src ", phrase})
		defer delete(want_report)
		testing.expect(t, has_report && report == want_report, "report-only shares the nonce")
	}
	// A route whose policy has no nonce still returns no nonce for templates.
	res := core_get(rs.port, "/x")
	expect_ok(t, &res, 200, "ok")
	_, has_csp := resp_header(&res, "Content-Security-Policy")
	testing.expect(t, has_csp, "CSP is on every route of the app")
}

@(test)
test_secure_headers_nonce_unused_is_empty :: proc(t: ^testing.T) {
	app := ono.app_init(Test_State, Test_State{})
	defer ono.app_destroy(&app)
	ono.use(&app, middleware.Secure_Headers{
		content_security_policy = secure_headers_core.Csp{default_src = []string{"'self'"}},
	})
	ono.get(&app, "/nonce", sh_nonce_body)
	rs, ok := core_start(t, &app)
	if !ok {
		return
	}
	defer ono.stop(&rs)
	res := core_get(rs.port, "/nonce")
	expect_ok(t, &res, 200, "")
	testing.expect_value(t, string(res.body[:res.body_len]), "")
	sh_header(t, &res, "Content-Security-Policy", "default-src 'self'")
}

@(test)
test_secure_headers_handler_header_wins :: proc(t: ^testing.T) {
	app := ono.app_init(Test_State, Test_State{})
	defer ono.app_destroy(&app)
	ono.use(&app, middleware.Secure_Headers{
		content_security_policy = secure_headers_core.Csp{script_src = []string{secure_headers_core.CSP_NONCE}},
	})
	ono.get(&app, "/own", sh_own_headers)
	ono.get(&app, "/csp", sh_own_csp)
	rs, ok := core_start(t, &app)
	if !ok {
		return
	}
	defer ono.stop(&rs)
	res := core_get(rs.port, "/own")
	expect_ok(t, &res, 200, "own")
	sh_header(t, &res, "X-Frame-Options", "DENY")
	sh_header(t, &res, "Referrer-Policy", "origin")
	sh_header(t, &res, "X-Content-Type-Options", "nosniff")
	res = core_get(rs.port, "/csp")
	expect_ok(t, &res, 200, "csp")
	sh_header(t, &res, "Content-Security-Policy", "default-src 'none'")
}

@(test)
test_secure_headers_answers_and_skip :: proc(t: ^testing.T) {
	app := ono.app_init(Test_State, Test_State{})
	defer ono.app_destroy(&app)
	ono.use(&app, middleware.Secure_Headers{skip = sh_skip_plain})
	ono.get(&app, "/x", core_ok)
	ono.get(&app, "/plain", core_ok)
	ono.get(&app, "/fail", sh_fail)
	ono.get(&app, "/stream", sh_stream)
	rs, ok := core_start(t, &app)
	if !ok {
		return
	}
	defer ono.stop(&rs)
	res := core_get(rs.port, "/fail")
	expect_ok(t, &res, 500, "boom")
	sh_header(t, &res, "X-Frame-Options", "SAMEORIGIN")
	res = core_get(rs.port, "/stream")
	expect_ok(t, &res, 200, "hi")
	sh_header(t, &res, "X-Frame-Options", "SAMEORIGIN")
	res = core_get(rs.port, "/plain")
	expect_ok(t, &res, 200, "ok")
	sh_absent(t, &res, "X-Frame-Options")
	sh_absent(t, &res, "Referrer-Policy")
}

@(test)
test_secure_headers_app_group_and_route_levels :: proc(t: ^testing.T) {
	app := ono.app_init(Test_State, Test_State{})
	defer ono.app_destroy(&app)
	ono.use(&app, middleware.Secure_Headers{})
	api := ono.group(&app, "/api", middleware.Secure_Headers{
		x_frame_options = "DENY",
		cross_origin_opener_policy = "same-origin-allow-popups",
	})
	sub := ono.group(&api, "/v1", middleware.Secure_Headers{
		x_frame_options = false,
		referrer_policy = "strict-origin",
	})
	ono.get(&sub, "/x", core_ok)
	ono.get(&api, "/y", core_ok)
	ono.get(&app, "/z", core_ok)
	rs, ok := core_start(t, &app)
	if !ok {
		return
	}
	defer ono.stop(&rs)
	res := core_get(rs.port, "/z")
	expect_ok(t, &res, 200, "ok")
	sh_header(t, &res, "X-Frame-Options", "SAMEORIGIN")
	sh_header(t, &res, "Cross-Origin-Opener-Policy", "same-origin")
	res = core_get(rs.port, "/api/y")
	expect_ok(t, &res, 200, "ok")
	sh_header(t, &res, "X-Frame-Options", "DENY")
	sh_header(t, &res, "Cross-Origin-Opener-Policy", "same-origin-allow-popups")
	res = core_get(rs.port, "/api/v1/x")
	expect_ok(t, &res, 200, "ok")
	sh_header(t, &res, "X-Frame-Options", "DENY")
	sh_header(t, &res, "Referrer-Policy", "strict-origin")
	sh_header(t, &res, "X-Download-Options", "noopen")

	route_app := ono.app_init(Test_State, Test_State{})
	defer ono.app_destroy(&route_app)
	ono.get(&route_app, "/a", core_ok)
	ono.get(&route_app, "/b", core_ok, middleware.Secure_Headers{x_frame_options = "DENY"})
	rs2, ok2 := core_start(t, &route_app)
	if !ok2 {
		return
	}
	defer ono.stop(&rs2)
	res = core_get(rs2.port, "/a")
	expect_ok(t, &res, 200, "ok")
	sh_absent(t, &res, "X-Frame-Options")
	res = core_get(rs2.port, "/b")
	expect_ok(t, &res, 200, "ok")
	sh_header(t, &res, "X-Frame-Options", "DENY")
}

@(test)
test_secure_headers_wrong_settings :: proc(t: ^testing.T) {
	bad := [?]ono.Middleware(Test_State){
		middleware.Secure_Headers{cross_origin_embedder_policy = true},
		middleware.Secure_Headers{content_security_policy = secure_headers_core.Csp{default_src = []string{"a\r\nb"}}},
		middleware.Secure_Headers{content_security_policy = secure_headers_core.Csp{default_src = []string{"a;b"}}},
		middleware.Secure_Headers{content_security_policy = secure_headers_core.Csp{default_src = []string{"a,b"}}},
		middleware.Secure_Headers{content_security_policy = secure_headers_core.Csp{script_src = []string{"self"}}},
		middleware.Secure_Headers{content_security_policy = secure_headers_core.Csp{script_src = []string{"unsafe-inline"}}},
		middleware.Secure_Headers{content_security_policy = secure_headers_core.Csp{style_src = []string{"'self"}}},
		middleware.Secure_Headers{content_security_policy_report_only = secure_headers_core.Csp{script_src = []string{"none"}}},
		middleware.Secure_Headers{permissions_policy = []secure_headers_core.Permission{{name = "camera", allow = []string{"example.com"}}}},
		middleware.Secure_Headers{permissions_policy = []secure_headers_core.Permission{{name = "camera", allow = []string{"'self'"}}}},
		middleware.Secure_Headers{permissions_policy = []secure_headers_core.Permission{{name = "Camera"}}},
		middleware.Secure_Headers{permissions_policy = []secure_headers_core.Permission{{name = "camera", allow = []string{"none"}}}},
		middleware.Secure_Headers{reporting_endpoints = []secure_headers_core.Reporting_Endpoint{{name = "a b", url = "https://a.example/r"}}},
		middleware.Secure_Headers{reporting_endpoints = []secure_headers_core.Reporting_Endpoint{{name = "default", url = "no-scheme"}}},
		middleware.Secure_Headers{reporting_endpoints = []secure_headers_core.Reporting_Endpoint{{name = "default", url = "https://a.example/a,b"}}},
		middleware.Secure_Headers{x_frame_options = "a\nb"},
	}
	for mw, i in bad {
		err, has_text := core_bad_app(mw)
		testing.expectf(t, err == .Invalid && has_text, "case %d: error %v, has text %v", i, err, has_text)
	}
}

@(test)
test_secure_headers_valid_settings_start :: proc(t: ^testing.T) {
	good := [?]ono.Middleware(Test_State){
		middleware.Secure_Headers{},
		middleware.Secure_Headers{cross_origin_embedder_policy = "require-corp"},
		middleware.Secure_Headers{cross_origin_embedder_policy = false},
		middleware.Secure_Headers{content_security_policy = secure_headers_core.Csp{script_src = []string{"'self'", secure_headers_core.CSP_NONCE}}},
		middleware.Secure_Headers{content_security_policy = secure_headers_core.Csp{sandbox = []string{}}},
		middleware.Secure_Headers{
			permissions_policy = []secure_headers_core.Permission{{name = "camera"}, {name = "geolocation", allow = []string{"self", "*"}}},
		},
		middleware.Secure_Headers{reporting_endpoints = []secure_headers_core.Reporting_Endpoint{{name = "default", url = "https://a.example/r"}}},
	}
	for mw, i in good {
		err, has_text := core_bad_app(mw)
		testing.expectf(t, err == .None && !has_text, "case %d: error %v, has text %v", i, err, has_text)
	}
}

@(private = "file")
secure_from_setup :: proc(app: ^ono.App(Test_State)) {
	sources := [?]string{"'self'", secure_headers_core.CSP_NONCE}
	allow := [?]string{"self"}
	permissions := [?]secure_headers_core.Permission{{name = "camera", allow = allow[:]}}
	endpoints := [?]secure_headers_core.Reporting_Endpoint{{name = "default", url = "https://app.example/reports"}}
	ono.use(app, middleware.Secure_Headers{
		content_security_policy = secure_headers_core.Csp{script_src = sources[:]},
		permissions_policy = permissions[:],
		reporting_endpoints = endpoints[:],
	})
}

@(test)
test_secure_headers_settings_may_live_on_the_stack :: proc(t: ^testing.T) {
	app := ono.app_init(Test_State, Test_State{})
	defer ono.app_destroy(&app)
	secure_from_setup(&app)
	testing.expect(t, core_overwrite_stack() > 0)
	ono.get(&app, "/x", core_ok)
	rs, err := ono.start(&app, "127.0.0.1", 0, 1)
	testing.expectf(t, err == .None, "start: %v (%s)", err, ono.app_error(&app))
	if err != .None {
		return
	}
	defer ono.stop(&rs)
	res := raw_request(rs.port, "GET /x HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n")
	csp, _ := resp_header(&res, "Content-Security-Policy")
	testing.expectf(t, strings.has_prefix(csp, "script-src 'self' 'nonce-"), "csp %q", csp)
	permissions, _ := resp_header(&res, "Permissions-Policy")
	testing.expect_value(t, permissions, "camera=(self)")
	endpoints, _ := resp_header(&res, "Reporting-Endpoints")
	testing.expect_value(t, endpoints, "default=\"https://app.example/reports\"")
}
