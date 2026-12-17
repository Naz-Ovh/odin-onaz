package oauth2
import "base:runtime"
import "core:mem"
import "core:net"
import "core:strings"
import "core:testing"
import "core:thread"
@(private)
test_has :: proc(t: ^testing.T, haystack, needle, msg: string) {
	testing.expect(t, strings.contains(haystack, needle), msg)
}
@(private)
test_url :: proc(base, path: string, allocator: runtime.Allocator) -> string {
	b := strings.builder_make(allocator)
	strings.write_string(&b, base)
	strings.write_string(&b, path)
	return strings.to_string(b)
}
@(test)
test_pkce_rfc7636_and_generation :: proc(t: ^testing.T) {
	verifier := "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk"
	challenge: [43]u8
	got, err := pkce_challenge_s256(verifier, &challenge)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, string(got), "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM")
	_, nil_err := pkce_challenge_s256(verifier, nil)
	testing.expect_value(t, nil_err, Error.Invalid_Argument)
	_, short_err := pkce_challenge_s256("short", &challenge)
	testing.expect_value(t, short_err, Error.Invalid_Argument)
	bad_verifier := "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjX!"
	_, char_err := pkce_challenge_s256(bad_verifier, &challenge)
	testing.expect_value(t, char_err, Error.Invalid_Argument)
	too_long := strings.concatenate([]string{verifier, verifier, verifier}, context.allocator)
	defer runtime.delete(too_long, context.allocator)
	_, long_err := pkce_challenge_s256(too_long, &challenge)
	testing.expect_value(t, long_err, Error.Invalid_Argument)
	p1, p1_err := pkce_generate()
	testing.expect_value(t, p1_err, Error.None)
	testing.expect_value(t, p1.verifier_len, 43)
	p2, p2_err := pkce_generate()
	testing.expect_value(t, p2_err, Error.None)
	testing.expect(t, string(p1.verifier[:p1.verifier_len]) != string(p2.verifier[:p2.verifier_len]), "verifiers must differ")
	testing.expect(t, string(p1.challenge[:]) != string(p2.challenge[:]), "challenges must differ")
	recomputed: [43]u8
	_, rerr := pkce_challenge_s256(string(p1.verifier[:p1.verifier_len]), &recomputed)
	testing.expect_value(t, rerr, Error.None)
	testing.expect_value(t, string(p1.challenge[:]), string(recomputed[:]))
}
@(test)
test_generate_state :: proc(t: ^testing.T) {
	buf: [40]u8
	state, err := generate_state(buf[:])
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, len(state), 40)
	for i in 0 ..< len(state) {
		c := state[i]
		ok := (c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') || c == '-' || c == '_'
		testing.expect(t, ok, "state must be URL-safe")
	}
	second: [40]u8
	state2, err2 := generate_state(second[:])
	testing.expect_value(t, err2, Error.None)
	testing.expect(t, state != state2, "state must be random")
	_, empty_err := generate_state(nil)
	testing.expect_value(t, empty_err, Error.Invalid_Argument)
}
@(test)
test_build_auth_url :: proc(t: ^testing.T) {
	allocator := context.allocator
	p, p_err := pkce_generate()
	testing.expect_value(t, p_err, Error.None)
	cfg := Config{client_id = "client id", auth_url = "https://idp.example/authorize", redirect_url = "https://app.example/cb?a=1", scopes = []string{"openid", "profile"}}
	url, err := build_auth_url(cfg, "state&x", &p, []Param{{name = "prompt", value = "login"}}, allocator)
	testing.expect_value(t, err, Error.None)
	defer runtime.delete(url, allocator)
	test_has(t, url, "https://idp.example/authorize?response_type=code", "missing query prefix")
	test_has(t, url, "client_id=client%20id", "client id must be encoded")
	test_has(t, url, "redirect_uri=https%3A%2F%2Fapp.example%2Fcb%3Fa%3D1", "redirect uri must be encoded")
	test_has(t, url, "state=state%26x", "state must be encoded")
	test_has(t, url, "scope=openid%20profile", "scope must be joined and encoded")
	test_has(t, url, "code_challenge=", "missing challenge")
	test_has(t, url, string(p.challenge[:]), "missing challenge value")
	test_has(t, url, "code_challenge_method=S256", "missing challenge method")
	test_has(t, url, "prompt=login", "missing extra param")
	cfg_existing := cfg
	cfg_existing.auth_url = "https://idp.example/authorize?tenant=1"
	url_existing, existing_err := build_auth_url(cfg_existing, "s", nil, nil, allocator)
	testing.expect_value(t, existing_err, Error.None)
	defer runtime.delete(url_existing, allocator)
	test_has(t, url_existing, "?tenant=1&response_type=code", "existing query delimiter wrong")
	cfg_trailing := cfg
	cfg_trailing.auth_url = "https://idp.example/authorize?"
	url_trailing, trailing_err := build_auth_url(cfg_trailing, "s", nil, nil, allocator)
	testing.expect_value(t, trailing_err, Error.None)
	defer runtime.delete(url_trailing, allocator)
	test_has(t, url_trailing, "authorize?response_type=code", "trailing ? delimiter wrong")
	testing.expect(t, !strings.contains(url_trailing, "??"), "must not double ?")
	bad := cfg
	bad.auth_url = ""
	_, bad_err := build_auth_url(bad, "s", nil, nil, allocator)
	testing.expect_value(t, bad_err, Error.Invalid_Argument)
	bad = cfg
	bad.client_id = ""
	_, bad_err = build_auth_url(bad, "s", nil, nil, allocator)
	testing.expect_value(t, bad_err, Error.Invalid_Argument)
	bad = cfg
	bad.redirect_url = ""
	_, bad_err = build_auth_url(bad, "s", nil, nil, allocator)
	testing.expect_value(t, bad_err, Error.Invalid_Argument)
	_, extra_err := build_auth_url(cfg, "s", nil, []Param{{name = "", value = "x"}}, allocator)
	testing.expect_value(t, extra_err, Error.Invalid_Argument)
}
@(test)
test_parse_callback :: proc(t: ^testing.T) {
	allocator := context.allocator
	res, err := parse_callback("https://app.example/cb?code=abc%2Fdef&state=s%261&extra=1#frag", "s&1", allocator)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, res.code, "abc/def")
	testing.expect_value(t, res.state, "s&1")
	callback_destroy(&res)
	testing.expect_value(t, res.code, "")
	raw, raw_err := parse_callback("?code=a+b&state=st", "st", allocator)
	testing.expect_value(t, raw_err, Error.None)
	testing.expect_value(t, raw.code, "a+b")
	callback_destroy(&raw)
	_, mismatch_err := parse_callback("https://app.example/cb?code=abc&state=wrong", "right", allocator)
	testing.expect_value(t, mismatch_err, Error.State_Mismatch)
	_, missing_state := parse_callback("https://app.example/cb?code=abc", "right", allocator)
	testing.expect_value(t, missing_state, Error.State_Mismatch)
	err_res, oauth_err := parse_callback("https://app.example/cb?error=access_denied&error_description=User%20denied&error_uri=https%3A%2F%2Fe&state=s", "s", allocator)
	testing.expect_value(t, oauth_err, Error.OAuth_Error)
	testing.expect_value(t, err_res.error_code, "access_denied")
	testing.expect_value(t, err_res.error_description, "User denied")
	testing.expect_value(t, err_res.error_uri, "https://e")
	callback_destroy(&err_res)
	_, no_code := parse_callback("https://app.example/cb?state=s", "s", allocator)
	testing.expect_value(t, no_code, Error.Invalid_Response)
	_, bad_pct := parse_callback("https://app.example/cb?code=%ZZ&state=s", "s", allocator)
	testing.expect_value(t, bad_pct, Error.Invalid_Response)
	_, no_query := parse_callback("https://app.example/cb", "s", allocator)
	testing.expect_value(t, no_query, Error.State_Mismatch)
}
@(test)
test_build_token_bodies :: proc(t: ^testing.T) {
	allocator := context.allocator
	p, p_err := pkce_generate()
	testing.expect_value(t, p_err, Error.None)
	base := Config{client_id = "cid", client_secret = "sec ret", redirect_url = "https://app/cb", scopes = []string{"read", "write"}}
	basic := base
	basic.auth_style = .Client_Secret_Basic
	post := base
	post.auth_style = .Client_Secret_Post
	none := base
	none.auth_style = .None
	body, err := build_exchange_body(basic, "co de", &p, allocator)
	testing.expect_value(t, err, Error.None)
	defer runtime.delete(body, allocator)
	test_has(t, body, "grant_type=authorization_code", "exchange grant type")
	test_has(t, body, "code=co%20de", "exchange code encoding")
	test_has(t, body, "redirect_uri=https%3A%2F%2Fapp%2Fcb", "exchange redirect encoding")
	test_has(t, body, "code_verifier=", "exchange verifier key")
	test_has(t, body, string(p.verifier[:p.verifier_len]), "exchange verifier value")
	testing.expect(t, !strings.contains(body, "client_id="), "basic exchange must omit client_id")
	testing.expect(t, !strings.contains(body, "client_secret"), "basic exchange must omit secret")
	post_body, post_err := build_exchange_body(post, "code", &p, allocator)
	testing.expect_value(t, post_err, Error.None)
	defer runtime.delete(post_body, allocator)
	test_has(t, post_body, "client_id=cid", "post exchange client_id")
	test_has(t, post_body, "client_secret=sec%20ret", "post exchange secret encoding")
	none_body, none_err := build_exchange_body(none, "code", nil, allocator)
	testing.expect_value(t, none_err, Error.None)
	defer runtime.delete(none_body, allocator)
	test_has(t, none_body, "client_id=cid", "public exchange client_id")
	testing.expect(t, !strings.contains(none_body, "client_secret"), "public exchange must omit secret")
	_, bad_code := build_exchange_body(basic, "", &p, allocator)
	testing.expect_value(t, bad_code, Error.Invalid_Argument)
	no_redirect := basic
	no_redirect.redirect_url = ""
	_, bad_redirect := build_exchange_body(no_redirect, "code", &p, allocator)
	testing.expect_value(t, bad_redirect, Error.Invalid_Argument)
}
@(test)
test_build_grant_and_revoke_bodies :: proc(t: ^testing.T) {
	allocator := context.allocator
	base := Config{client_id = "cid", client_secret = "secret", scopes = []string{"a", "b"}, auth_style = .Client_Secret_Post}
	ref, ref_err := build_refresh_body(base, "rt-1", allocator)
	testing.expect_value(t, ref_err, Error.None)
	defer runtime.delete(ref, allocator)
	test_has(t, ref, "grant_type=refresh_token", "refresh grant type")
	test_has(t, ref, "refresh_token=rt-1", "refresh token")
	test_has(t, ref, "client_id=cid&client_secret=secret", "refresh client auth")
	testing.expect(t, !strings.contains(ref, "scope="), "refresh must not send scope")
	cc, cc_err := build_client_credentials_body(base, allocator)
	testing.expect_value(t, cc_err, Error.None)
	defer runtime.delete(cc, allocator)
	test_has(t, cc, "grant_type=client_credentials", "client credentials grant")
	test_has(t, cc, "scope=a%20b", "client credentials scope")
	da, da_err := build_device_authorize_body(base, allocator)
	testing.expect_value(t, da_err, Error.None)
	defer runtime.delete(da, allocator)
	test_has(t, da, "client_id=cid", "device authorize client_id")
	test_has(t, da, "client_secret=secret", "device authorize post secret")
	test_has(t, da, "scope=a%20b", "device authorize scope")
	dt, dt_err := build_device_token_body(base, "dev-code", allocator)
	testing.expect_value(t, dt_err, Error.None)
	defer runtime.delete(dt, allocator)
	test_has(t, dt, "grant_type=urn%3Aietf%3Aparams%3Aoauth%3Agrant-type%3Adevice_code", "device grant type")
	test_has(t, dt, "device_code=dev-code", "device code")
	rev, rev_err := build_revoke_body(base, "tok-1", "refresh_token", allocator)
	testing.expect_value(t, rev_err, Error.None)
	defer runtime.delete(rev, allocator)
	test_has(t, rev, "token=tok-1", "revoke token")
	test_has(t, rev, "token_type_hint=refresh_token", "revoke hint")
	basic := base
	basic.auth_style = .Client_Secret_Basic
	rev_basic, rb_err := build_revoke_body(basic, "tok-1", "", allocator)
	testing.expect_value(t, rb_err, Error.None)
	defer runtime.delete(rev_basic, allocator)
	testing.expect(t, !strings.contains(rev_basic, "client_id="), "basic revoke must omit client_id")
	_, empty_tok := build_revoke_body(base, "", "", allocator)
	testing.expect_value(t, empty_tok, Error.Invalid_Argument)
}
@(test)
test_parse_token_response_json :: proc(t: ^testing.T) {
	allocator := context.allocator
	body := transmute([]u8)string(`{"access_token":"tok","token_type":"Bearer","refresh_token":"ref","scope":"a b","id_token":"id","expires_in":3600}`)
	tok, info, err := parse_token_response(body, 1000, allocator)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, info.code, "")
	testing.expect_value(t, tok.access_token, "tok")
	testing.expect_value(t, tok.token_type, "Bearer")
	testing.expect_value(t, tok.refresh_token, "ref")
	testing.expect_value(t, tok.scope, "a b")
	testing.expect_value(t, tok.id_token, "id")
	testing.expect_value(t, tok.expires_in, i64(3600))
	testing.expect_value(t, tok.expires_at_unix, i64(4600))
	testing.expect(t, !token_is_expired(&tok, 4569, 30), "token must not be expired before leeway")
	testing.expect(t, token_is_expired(&tok, 4570, 30), "token must be expired at leeway")
	token_destroy(&tok)
	testing.expect_value(t, tok.access_token, "")
	escaped_body := transmute([]u8)string(`{"access_token":"a\"b","expires_in":"120"}`)
	escaped, esc_info, esc_err := parse_token_response(escaped_body, 0, allocator)
	testing.expect_value(t, esc_err, Error.None)
	testing.expect_value(t, esc_info.code, "")
	testing.expect_value(t, escaped.access_token, "a\"b")
	testing.expect_value(t, escaped.expires_at_unix, i64(0))
	token_destroy(&escaped)
	unknown_body := transmute([]u8)string(`{"access_token":"x","extra":{"a":[1,2]},"expires_in":10}`)
	unknown, _, unknown_err := parse_token_response(unknown_body, 5, allocator)
	testing.expect_value(t, unknown_err, Error.None)
	testing.expect_value(t, unknown.expires_at_unix, i64(15))
	token_destroy(&unknown)
	bad_negative := transmute([]u8)string(`{"access_token":"x","expires_in":-1}`)
	_, _, neg_err := parse_token_response(bad_negative, 0, allocator)
	testing.expect_value(t, neg_err, Error.Invalid_Response)
	no_token := transmute([]u8)string(`{"token_type":"Bearer"}`)
	_, _, missing_err := parse_token_response(no_token, 0, allocator)
	testing.expect_value(t, missing_err, Error.Invalid_Response)
	trailing := transmute([]u8)string(`{"access_token":"x"} junk`)
	_, _, trailing_err := parse_token_response(trailing, 0, allocator)
	testing.expect_value(t, trailing_err, Error.Invalid_Response)
}
@(test)
test_parse_token_response_form_and_errors :: proc(t: ^testing.T) {
	allocator := context.allocator
	form_body := transmute([]u8)string(`access_token=gho_x&token_type=bearer&scope=repo+user&expires_in=1800`)
	tok, info, err := parse_token_response(form_body, 50, allocator)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, info.code, "")
	testing.expect_value(t, tok.access_token, "gho_x")
	testing.expect_value(t, tok.scope, "repo user")
	testing.expect_value(t, tok.expires_at_unix, i64(1850))
	token_destroy(&tok)
	encoded_form := transmute([]u8)string(`access_token=a%2Bb&expires_in=10`)
	enc, _, enc_err := parse_token_response(encoded_form, 0, allocator)
	testing.expect_value(t, enc_err, Error.None)
	testing.expect_value(t, enc.access_token, "a+b")
	token_destroy(&enc)
	json_err_body := transmute([]u8)string(`{"error":"invalid_grant","error_description":"code expired","error_uri":"https://e"}`)
	err_tok, err_info, oauth_err := parse_token_response(json_err_body, 100, allocator)
	testing.expect_value(t, oauth_err, Error.OAuth_Error)
	testing.expect_value(t, err_tok.access_token, "")
	testing.expect_value(t, err_info.code, "invalid_grant")
	testing.expect_value(t, err_info.description, "code expired")
	testing.expect_value(t, err_info.uri, "https://e")
	error_info_destroy(&err_info)
	form_err_body := transmute([]u8)string(`error=access_denied&error_description=User+denied`)
	_, form_info, form_err := parse_token_response(form_err_body, 0, allocator)
	testing.expect_value(t, form_err, Error.OAuth_Error)
	testing.expect_value(t, form_info.code, "access_denied")
	testing.expect_value(t, form_info.description, "User denied")
	error_info_destroy(&form_info)
	_, _, empty_err := parse_token_response(nil, 0, allocator)
	testing.expect_value(t, empty_err, Error.Invalid_Response)
	_, _, garbage_err := parse_token_response(transmute([]u8)string(`garbage`), 0, allocator)
	testing.expect_value(t, garbage_err, Error.Invalid_Response)
	_, _, broken_json_err := parse_token_response(transmute([]u8)string(`{`), 0, allocator)
	testing.expect_value(t, broken_json_err, Error.Invalid_Response)
	_, _, bad_form := parse_token_response(transmute([]u8)string(`access_token=%ZZ`), 0, allocator)
	testing.expect_value(t, bad_form, Error.Invalid_Response)
}
@(test)
test_parse_device_response :: proc(t: ^testing.T) {
	allocator := context.allocator
	body := transmute([]u8)string(`{"device_code":"dc","user_code":"ABCD","verification_uri":"https://v","verification_uri_complete":"https://v?c=ABCD","expires_in":600,"interval":5}`)
	dev, info, err := parse_device_response(body, allocator)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, info.code, "")
	testing.expect_value(t, dev.device_code, "dc")
	testing.expect_value(t, dev.user_code, "ABCD")
	testing.expect_value(t, dev.verification_uri, "https://v")
	testing.expect_value(t, dev.verification_uri_complete, "https://v?c=ABCD")
	testing.expect_value(t, dev.expires_in, i64(600))
	testing.expect_value(t, dev.interval, i64(5))
	device_code_destroy(&dev)
	no_interval := transmute([]u8)string(`{"device_code":"dc","user_code":"U","verification_uri":"https://v","expires_in":60}`)
	default_dev, _, default_err := parse_device_response(no_interval, allocator)
	testing.expect_value(t, default_err, Error.None)
	testing.expect_value(t, default_dev.interval, i64(5))
	device_code_destroy(&default_dev)
	err_body := transmute([]u8)string(`{"error":"invalid_client","error_description":"bad client"}`)
	err_dev, err_info, err_res := parse_device_response(err_body, allocator)
	testing.expect_value(t, err_res, Error.OAuth_Error)
	testing.expect_value(t, err_dev.device_code, "")
	testing.expect_value(t, err_info.code, "invalid_client")
	testing.expect_value(t, err_info.description, "bad client")
	error_info_destroy(&err_info)
	missing := transmute([]u8)string(`{"user_code":"U","verification_uri":"https://v"}`)
	_, _, missing_err := parse_device_response(missing, allocator)
	testing.expect_value(t, missing_err, Error.Invalid_Response)
}
@(test)
test_owned_results_tracking_no_leaks :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	tracked := mem.tracking_allocator(&track)
	tok_body := transmute([]u8)string(`{"access_token":"tok","token_type":"Bearer","refresh_token":"ref","scope":"s","id_token":"i","expires_in":60}`)
	tok, _, tok_err := parse_token_response(tok_body, 10, tracked)
	testing.expect_value(t, tok_err, Error.None)
	testing.expect(t, track.current_memory_allocated > 0, "token fields must be owned")
	token_destroy(&tok)
	testing.expect_value(t, track.current_memory_allocated, i64(0))
	err_body := transmute([]u8)string(`{"error":"e","error_description":"d","error_uri":"u"}`)
	_, info, err_res := parse_token_response(err_body, 0, tracked)
	testing.expect_value(t, err_res, Error.OAuth_Error)
	error_info_destroy(&info)
	testing.expect_value(t, track.current_memory_allocated, i64(0))
	partial_err := transmute([]u8)string(`{"access_token":"tok","refresh_token":"ref","expires_in":-1}`)
	_, _, partial := parse_token_response(partial_err, 0, tracked)
	testing.expect_value(t, partial, Error.Invalid_Response)
	testing.expect_value(t, track.current_memory_allocated, i64(0))
	cb, cb_err := parse_callback("https://cb?code=abc&state=s", "s", tracked)
	testing.expect_value(t, cb_err, Error.None)
	callback_destroy(&cb)
	testing.expect_value(t, track.current_memory_allocated, i64(0))
	dev_body := transmute([]u8)string(`{"device_code":"dc","user_code":"U","verification_uri":"https://v","verification_uri_complete":"https://vc","expires_in":10}`)
	dev, _, dev_err := parse_device_response(dev_body, tracked)
	testing.expect_value(t, dev_err, Error.None)
	device_code_destroy(&dev)
	testing.expect_value(t, track.current_memory_allocated, i64(0))
}
Http_Test_Server :: struct {
	listen:    net.TCP_Socket,
	response:  string,
	captured:  string,
	allocator: runtime.Allocator,
	failed:    bool,
}
@(private)
test_write_all :: proc(sock: net.TCP_Socket, data: []u8) -> bool {
	sent := 0
	for sent < len(data) {
		n, err := net.send_tcp(sock, data[sent:])
		if err != nil || n <= 0 {
			return false
		}
		sent += n
	}
	return true
}
@(private)
test_request_body_length :: proc(head: string) -> int {
	needle := "content-length:"
	start := 0
	for start <= len(head) {
		rel := strings.index(head[start:], "\r\n")
		line_end := len(head)
		if rel >= 0 {
			line_end = start + rel
		}
		line := head[start:line_end]
		if len(line) >= len(needle) {
			match := true
			for i in 0 ..< len(needle) {
				c := line[i]
				if c >= 'A' && c <= 'Z' {
					c += 'a' - 'A'
				}
				if c != needle[i] {
					match = false
					break
				}
			}
			if match {
				value := 0
				digits := false
				for i in len(needle) ..< len(line) {
					c := line[i]
					if c == ' ' || c == '\t' {
						if digits {
							break
						}
						continue
					}
					if c < '0' || c > '9' {
						return 0
					}
					digits = true
					if value <= 65536 {
						value = value * 10 + int(c - '0')
					}
				}
				return value
			}
		}
		if rel < 0 {
			break
		}
		start = line_end + 2
	}
	return 0
}
@(private)
http_test_server_thread :: proc(data: rawptr) {
	server := (^Http_Test_Server)(data)
	client, _, aerr := net.accept_tcp(server.listen)
	if aerr != nil {
		server.failed = true
		return
	}
	defer net.close(client)
	buf: [8192]u8
	have := 0
	head_end := -1
	need := -1
	for {
		if have >= len(buf) {
			server.failed = true
			return
		}
		n, rerr := net.recv_tcp(client, buf[have:])
		if rerr != nil || n <= 0 {
			server.failed = true
			return
		}
		have += n
		if head_end < 0 {
			if idx := strings.index(string(buf[:have]), "\r\n\r\n"); idx >= 0 {
				head_end = idx
				need = head_end + 4 + test_request_body_length(string(buf[:head_end]))
			}
		}
		if need >= 0 && have >= need {
			break
		}
	}
	if need < 4 || need > len(buf) {
		server.failed = true
		return
	}
	captured, cerr := strings.clone(string(buf[:need]), server.allocator)
	if cerr != nil {
		server.failed = true
		return
	}
	server.captured = captured
	if !test_write_all(client, transmute([]u8)server.response) {
		server.failed = true
	}
}
@(private)
test_start_server :: proc(t: ^testing.T, response: string) -> (server: ^Http_Test_Server, base_url: string, th: ^thread.Thread) {
	allocator := context.allocator
	server = new(Http_Test_Server, allocator)
	server.allocator = allocator
	server.response = response
	listen, lerr := net.listen_tcp(net.Endpoint{address = net.IP4_Address{127, 0, 0, 1}, port = 0})
	if !testing.expect(t, lerr == nil, "oauth2 test listen failed") {
		testing.fail_now(t, "oauth2 test listen failed")
	}
	server.listen = listen
	ep, eperr := net.bound_endpoint(listen)
	if !testing.expect(t, eperr == nil, "oauth2 test bound_endpoint failed") {
		testing.fail_now(t, "oauth2 test bound_endpoint failed")
	}
	th = thread.create_and_start_with_data(rawptr(server), http_test_server_thread)
	b := strings.builder_make(allocator)
	strings.write_string(&b, "http://127.0.0.1:")
	strings.write_int(&b, ep.port)
	base_url = strings.to_string(b)
	return server, base_url, th
}
@(private)
test_stop_server :: proc(t: ^testing.T, server: ^Http_Test_Server, th: ^thread.Thread) -> string {
	thread.join(th)
	thread.destroy(th)
	net.close(server.listen)
	testing.expect(t, !server.failed, "oauth2 test server failed")
	captured := server.captured
	free(server, server.allocator)
	return captured
}
@(private)
test_make_response :: proc(status, content_type, body: string, allocator: runtime.Allocator) -> string {
	b := strings.builder_make(allocator)
	strings.write_string(&b, "HTTP/1.1 ")
	strings.write_string(&b, status)
	strings.write_string(&b, "\r\nContent-Length: ")
	strings.write_int(&b, len(body))
	if len(content_type) > 0 {
		strings.write_string(&b, "\r\nContent-Type: ")
		strings.write_string(&b, content_type)
	}
	strings.write_string(&b, "\r\nConnection: close\r\n\r\n")
	strings.write_string(&b, body)
	return strings.to_string(b)
}
@(test)
test_http_exchange_code_basic :: proc(t: ^testing.T) {
	allocator := context.allocator
	response := test_make_response("200 OK", "application/json", `{"access_token":"at-1","token_type":"Bearer","refresh_token":"rt-1","expires_in":3600}`, allocator)
	defer runtime.delete(response, allocator)
	server, base_url, th := test_start_server(t, response)
	url := test_url(base_url, "/token", allocator)
	cfg := Config{client_id     = "cid", client_secret = "csecret", token_url     = url, redirect_url  = "https://app.example/cb", auth_style    = .Client_Secret_Basic,}
	p, p_err := pkce_generate()
	testing.expect_value(t, p_err, Error.None)
	tok, info, err := exchange_code(cfg, "auth code", &p, {}, 1000, allocator)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, info.code, "")
	testing.expect_value(t, tok.access_token, "at-1")
	testing.expect_value(t, tok.expires_at_unix, i64(4600))
	token_destroy(&tok)
	captured := test_stop_server(t, server, th)
	defer runtime.delete(captured, allocator)
	defer runtime.delete(url, allocator)
	defer runtime.delete(base_url, allocator)
	test_has(t, captured, "POST /token HTTP/1.1", "exchange method/path")
	test_has(t, captured, "Authorization: Basic Y2lkOmNzZWNyZXQ=", "basic auth header")
	test_has(t, captured, "application/x-www-form-urlencoded", "exchange content type")
	test_has(t, captured, "grant_type=authorization_code", "exchange grant type")
	test_has(t, captured, "code=auth%20code", "exchange code encoding")
	test_has(t, captured, "redirect_uri=https%3A%2F%2Fapp.example%2Fcb", "exchange redirect")
	test_has(t, captured, "code_verifier=", "exchange verifier key")
	test_has(t, captured, string(p.verifier[:p.verifier_len]), "exchange verifier value")
	testing.expect(t, !strings.contains(captured, "client_id="), "basic exchange must omit client_id")
	testing.expect(t, !strings.contains(captured, "csecret"), "secret must not appear in body")
}
@(test)
test_http_exchange_code_post_form_response :: proc(t: ^testing.T) {
	allocator := context.allocator
	form := "access_token=gho_token&token_type=bearer&scope=repo+user&expires_in=1800"
	response := test_make_response("200 OK", "application/x-www-form-urlencoded", form, allocator)
	defer runtime.delete(response, allocator)
	server, base_url, th := test_start_server(t, response)
	url := test_url(base_url, "/token", allocator)
	cfg := Config{client_id     = "cid", client_secret = "post secret", token_url     = url, redirect_url  = "https://app.example/cb", auth_style    = .Client_Secret_Post,}
	tok, info, err := exchange_code(cfg, "code", nil, {}, 2000, allocator)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, info.code, "")
	testing.expect_value(t, tok.access_token, "gho_token")
	testing.expect_value(t, tok.scope, "repo user")
	testing.expect_value(t, tok.expires_at_unix, i64(3800))
	token_destroy(&tok)
	captured := test_stop_server(t, server, th)
	defer runtime.delete(captured, allocator)
	defer runtime.delete(url, allocator)
	defer runtime.delete(base_url, allocator)
	test_has(t, captured, "client_id=cid", "post client_id")
	test_has(t, captured, "client_secret=post%20secret", "post secret encoding")
	testing.expect(t, !strings.contains(captured, "Authorization: Basic"), "post style must not send basic header")
	testing.expect(t, !strings.contains(captured, "post secret"), "secret must not appear raw")
}
@(test)
test_http_refresh_token :: proc(t: ^testing.T) {
	allocator := context.allocator
	response := test_make_response("200 OK", "application/json", `{"access_token":"at-2","token_type":"Bearer","expires_in":120}`, allocator)
	defer runtime.delete(response, allocator)
	server, base_url, th := test_start_server(t, response)
	url := test_url(base_url, "/token", allocator)
	cfg := Config{client_id     = "cid", client_secret = "secret", token_url     = url, auth_style    = .Client_Secret_Basic,}
	tok, _, err := refresh_token(cfg, "rt-1", {}, 500, allocator)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, tok.access_token, "at-2")
	testing.expect_value(t, tok.expires_at_unix, i64(620))
	token_destroy(&tok)
	captured := test_stop_server(t, server, th)
	defer runtime.delete(captured, allocator)
	defer runtime.delete(url, allocator)
	defer runtime.delete(base_url, allocator)
	test_has(t, captured, "grant_type=refresh_token", "refresh grant type")
	test_has(t, captured, "refresh_token=rt-1", "refresh token body")
	test_has(t, captured, "Authorization: Basic Y2lkOnNlY3JldA==", "refresh basic auth")
}
@(test)
test_http_client_credentials :: proc(t: ^testing.T) {
	allocator := context.allocator
	response := test_make_response("200 OK", "application/json", `{"access_token":"cc-1","token_type":"Bearer","scope":"read write"}`, allocator)
	defer runtime.delete(response, allocator)
	server, base_url, th := test_start_server(t, response)
	url := test_url(base_url, "/token", allocator)
	cfg := Config{client_id = "pub", token_url = url, scopes = []string{"read", "write"}, auth_style = .None}
	tok, _, err := client_credentials(cfg, {}, 0, allocator)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, tok.access_token, "cc-1")
	testing.expect_value(t, tok.scope, "read write")
	token_destroy(&tok)
	captured := test_stop_server(t, server, th)
	defer runtime.delete(captured, allocator)
	defer runtime.delete(url, allocator)
	defer runtime.delete(base_url, allocator)
	test_has(t, captured, "grant_type=client_credentials", "client credentials grant")
	test_has(t, captured, "scope=read%20write", "client credentials scope")
	test_has(t, captured, "client_id=pub", "public client_id in body")
	testing.expect(t, !strings.contains(captured, "Authorization: Basic"), "none style must not send basic header")
}
@(test)
test_http_device_authorize_and_poll :: proc(t: ^testing.T) {
	allocator := context.allocator
	dev_response := test_make_response("200 OK", "application/json", `{"device_code":"dc-1","user_code":"WXYZ","verification_uri":"https://v","verification_uri_complete":"https://v?c=WXYZ","expires_in":600,"interval":5}`, allocator)
	defer runtime.delete(dev_response, allocator)
	server1, base1, th1 := test_start_server(t, dev_response)
	device_url := test_url(base1, "/device", allocator)
	cfg := Config{client_id = "cid", client_secret = "secret", device_auth_url = device_url, auth_style = .Client_Secret_Basic, scopes = []string{"openid"}}
	dev, info, err := device_authorize(cfg, {}, allocator)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, info.code, "")
	testing.expect_value(t, dev.device_code, "dc-1")
	testing.expect_value(t, dev.user_code, "WXYZ")
	testing.expect_value(t, dev.verification_uri_complete, "https://v?c=WXYZ")
	testing.expect_value(t, dev.interval, i64(5))
	captured1 := test_stop_server(t, server1, th1)
	defer runtime.delete(captured1, allocator)
	defer runtime.delete(device_url, allocator)
	defer runtime.delete(base1, allocator)
	test_has(t, captured1, "POST /device HTTP/1.1", "device authorize path")
	test_has(t, captured1, "client_id=cid", "device authorize client_id")
	test_has(t, captured1, "scope=openid", "device authorize scope")
	testing.expect(t, !strings.contains(captured1, "client_secret"), "basic device authorize must omit secret body")
	token_response := test_make_response("200 OK", "application/json", `{"access_token":"at-3","token_type":"Bearer","expires_in":60}`, allocator)
	defer runtime.delete(token_response, allocator)
	server2, base2, th2 := test_start_server(t, token_response)
	token_url := test_url(base2, "/token", allocator)
	cfg.token_url = token_url
	tok, _, poll_err := poll_device_token(cfg, dev.device_code, {}, 700, allocator)
	testing.expect_value(t, poll_err, Error.None)
	testing.expect_value(t, tok.access_token, "at-3")
	testing.expect_value(t, tok.expires_at_unix, i64(760))
	token_destroy(&tok)
	device_code_destroy(&dev)
	captured2 := test_stop_server(t, server2, th2)
	defer runtime.delete(captured2, allocator)
	defer runtime.delete(token_url, allocator)
	defer runtime.delete(base2, allocator)
	test_has(t, captured2, "grant_type=urn%3Aietf%3Aparams%3Aoauth%3Agrant-type%3Adevice_code", "device grant type")
	test_has(t, captured2, "device_code=dc-1", "device code poll body")
	test_has(t, captured2, "Authorization: Basic Y2lkOnNlY3JldA==", "device poll basic auth")
}
@(test)
test_http_revoke_token :: proc(t: ^testing.T) {
	allocator := context.allocator
	response := test_make_response("200 OK", "", "", allocator)
	defer runtime.delete(response, allocator)
	server, base_url, th := test_start_server(t, response)
	url := test_url(base_url, "/revoke", allocator)
	cfg := Config{client_id     = "cid", client_secret = "secret", revoke_url    = url, auth_style    = .Client_Secret_Post,}
	info, err := revoke_token(cfg, "tok-1", "refresh_token", {}, allocator)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, info.code, "")
	captured := test_stop_server(t, server, th)
	defer runtime.delete(captured, allocator)
	defer runtime.delete(url, allocator)
	defer runtime.delete(base_url, allocator)
	test_has(t, captured, "POST /revoke HTTP/1.1", "revoke path")
	test_has(t, captured, "token=tok-1", "revoke token")
	test_has(t, captured, "token_type_hint=refresh_token", "revoke hint")
	test_has(t, captured, "client_id=cid&client_secret=secret", "revoke post auth")
}
@(test)
test_http_oauth_error_response :: proc(t: ^testing.T) {
	allocator := context.allocator
	response := test_make_response("400 Bad Request", "application/json", `{"error":"invalid_grant","error_description":"code expired"}`, allocator)
	defer runtime.delete(response, allocator)
	server, base_url, th := test_start_server(t, response)
	url := test_url(base_url, "/token", allocator)
	cfg := Config{client_id     = "cid", client_secret = "secret", token_url     = url, redirect_url  = "https://app/cb", auth_style    = .Client_Secret_Basic,}
	tok, info, err := exchange_code(cfg, "bad-code", nil, {}, 0, allocator)
	testing.expect_value(t, err, Error.OAuth_Error)
	testing.expect_value(t, tok.access_token, "")
	testing.expect_value(t, tok.refresh_token, "")
	testing.expect_value(t, info.code, "invalid_grant")
	testing.expect_value(t, info.description, "code expired")
	error_info_destroy(&info)
	captured := test_stop_server(t, server, th)
	defer runtime.delete(captured, allocator)
	defer runtime.delete(url, allocator)
	defer runtime.delete(base_url, allocator)
	test_has(t, captured, "POST /token HTTP/1.1", "error request path")
}
@(test)
test_http_bad_status_and_malformed :: proc(t: ^testing.T) {
	allocator := context.allocator
	response500 := test_make_response("500 Internal Server Error", "text/plain", "upstream down", allocator)
	defer runtime.delete(response500, allocator)
	server1, base1, th1 := test_start_server(t, response500)
	url1 := test_url(base1, "/token", allocator)
	cfg := Config{client_id = "cid", token_url = url1, redirect_url = "https://app/cb", auth_style = .None}
	tok, info, err := exchange_code(cfg, "code", nil, {}, 0, allocator)
	testing.expect_value(t, err, Error.Bad_Status)
	testing.expect_value(t, tok.access_token, "")
	testing.expect_value(t, info.code, "")
	captured1 := test_stop_server(t, server1, th1)
	defer runtime.delete(captured1, allocator)
	defer runtime.delete(url1, allocator)
	defer runtime.delete(base1, allocator)
	response_bad := test_make_response("200 OK", "application/json", "not-json", allocator)
	defer runtime.delete(response_bad, allocator)
	server2, base2, th2 := test_start_server(t, response_bad)
	url2 := test_url(base2, "/token", allocator)
	cfg.token_url = url2
	_, _, bad_err := exchange_code(cfg, "code", nil, {}, 0, allocator)
	testing.expect_value(t, bad_err, Error.Invalid_Response)
	captured2 := test_stop_server(t, server2, th2)
	defer runtime.delete(captured2, allocator)
	defer runtime.delete(url2, allocator)
	defer runtime.delete(base2, allocator)
	_, _, arg_err := exchange_code(cfg, "", nil, {}, 0, allocator)
	testing.expect_value(t, arg_err, Error.Invalid_Argument)
	_, _, dev_arg := device_authorize(Config{}, {}, allocator)
	testing.expect_value(t, dev_arg, Error.Invalid_Argument)
}
@(test)
test_http_tracking_allocator_no_leaks :: proc(t: ^testing.T) {
	context_alloc := context.allocator
	response := test_make_response("200 OK", "application/json", `{"access_token":"at","token_type":"Bearer","refresh_token":"rt","scope":"s","expires_in":30}`, context_alloc)
	defer runtime.delete(response, context_alloc)
	server, base_url, th := test_start_server(t, response)
	url := test_url(base_url, "/token", context_alloc)
	cfg := Config{client_id     = "cid", client_secret = "secret", token_url     = url, redirect_url  = "https://app/cb", auth_style    = .Client_Secret_Basic,}
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context_alloc)
	tracked := mem.tracking_allocator(&track)
	tok, _, err := exchange_code(cfg, "code", nil, {}, 100, tracked)
	token_destroy(&tok)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, track.current_memory_allocated, i64(0))
	mem.tracking_allocator_destroy(&track)
	captured := test_stop_server(t, server, th)
	defer runtime.delete(captured, context_alloc)
	defer runtime.delete(url, context_alloc)
	defer runtime.delete(base_url, context_alloc)
	test_has(t, captured, "POST /token HTTP/1.1", "tracked request path")
}
