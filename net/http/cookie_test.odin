package http

import "base:runtime"
import "core:strings"
import "core:testing"

store_cookie :: proc(t: ^testing.T, jar: ^Cookie_Jar, set_cookie: string, url: string, now: i64) -> bool {
	accepted, err := cookie_jar_store(jar, set_cookie, url, now)
	testing.expect(t, err == nil, "cookie_jar_store errored")
	return accepted
}

cookie_header_for :: proc(t: ^testing.T, jar: ^Cookie_Jar, url: string, now: i64) -> string {
	value, err := cookie_jar_cookie_header(jar, url, now, context.allocator)
	testing.expect(t, err == nil, "cookie_jar_cookie_header errored")
	return value
}

@(test)
test_cookie_parse_rfc_examples :: proc(t: ^testing.T) {
	allocator := context.allocator
	// IMF-fixdate Expires.
	cookie, ok, err := parse_set_cookie("id=a3fWa; Expires=Wed, 21 Oct 2015 07:28:00 GMT; Path=/", "example.com", "/", 1000, allocator)
	testing.expect(t, err == nil && ok, "IMF-fixdate cookie rejected")
	if ok {
		testing.expect_value(t, cookie.expires_unix, i64(1445412480))
		testing.expect_value(t, cookie.path, "/")
		free_cookie(cookie, allocator)
	}
	// RFC 850 two-digit year.
	cookie2, ok2, err2 := parse_set_cookie("id=a3fWa; Expires=Wednesday, 21-Oct-15 07:28:00 GMT", "example.com", "/", 1000, allocator)
	testing.expect(t, err2 == nil && ok2, "RFC850 cookie rejected")
	if ok2 {
		testing.expect_value(t, cookie2.expires_unix, i64(1445412480))
		free_cookie(cookie2, allocator)
	}
	// asctime shape.
	cookie3, ok3, err3 := parse_set_cookie("id=a3fWa; Expires=Wed Oct 21 07:28:00 2015", "example.com", "/", 1000, allocator)
	testing.expect(t, err3 == nil && ok3, "asctime cookie rejected")
	if ok3 {
		testing.expect_value(t, cookie3.expires_unix, i64(1445412480))
		free_cookie(cookie3, allocator)
	}
	// All attributes at once.
	cookie4, ok4, err4 := parse_set_cookie("n=v; Domain=EXAMPLE.com; Path=/x; Max-Age=3600; Secure; HttpOnly; SameSite=Lax", "www.example.com", "/x/y", 1000, allocator)
	testing.expect(t, err4 == nil && ok4, "full cookie rejected")
	if ok4 {
		testing.expect_value(t, cookie4.domain, "example.com")
		testing.expect(t, !cookie4.host_only, "Domain cookie must not be host-only")
		testing.expect_value(t, cookie4.expires_unix, i64(4600))
		testing.expect(t, cookie4.secure && cookie4.http_only, "flags not parsed")
		testing.expect_value(t, cookie4.same_site, Same_Site.Lax)
		free_cookie(cookie4, allocator)
	}
	// Max-Age beats a past Expires.
	cookie5, ok5, err5 := parse_set_cookie("n=v; Expires=Wed, 21 Oct 2015 07:28:00 GMT; Max-Age=60", "example.com", "/", 2000000000, allocator)
	testing.expect(t, err5 == nil && ok5, "max-age cookie rejected")
	if ok5 {
		testing.expect_value(t, cookie5.expires_unix, i64(2000000060))
		free_cookie(cookie5, allocator)
	}
}

@(test)
test_cookie_parse_rejections :: proc(t: ^testing.T) {
	allocator := context.allocator
	cases := []struct {
		value: string,
		host:  string,
	}{
		{"n=v; Domain=com", "www.example.com"},
		{"n=v; Domain=other.com", "example.com"},
		{"n=v; Domain=sub.example.com", "example.com"},
		{"n=v; Domain=0.0.1", "127.0.0.1"},
		{"novalue", "example.com"},
		{"=v", "example.com"},
		{"a b=v", "example.com"},
	}
	for c in cases {
		cookie, ok, err := parse_set_cookie(c.value, c.host, "/", 1000, allocator)
		testing.expect(t, err == nil, "rejection must not error")
		if ok {
			free_cookie(cookie, allocator)
		}
		testing.expect(t, !ok, "cookie must be rejected")
	}
	// IP Domain equal to the request host is fine.
	cookie, ok, err := parse_set_cookie("n=v; Domain=127.0.0.1", "127.0.0.1", "/", 1000, allocator)
	testing.expect(t, err == nil && ok, "IP-self Domain rejected")
	if ok {
		free_cookie(cookie, allocator)
	}
	// Quoted value is unquoted.
	cookie2, ok2, err2 := parse_set_cookie("n=\"quoted\"", "example.com", "/", 1000, allocator)
	testing.expect(t, err2 == nil && ok2, "quoted cookie rejected")
	if ok2 {
		testing.expect_value(t, cookie2.value, "quoted")
		free_cookie(cookie2, allocator)
	}
}

@(test)
test_cookie_default_path :: proc(t: ^testing.T) {
	testing.expect_value(t, default_cookie_path(""), "/")
	testing.expect_value(t, default_cookie_path("abc"), "/")
	testing.expect_value(t, default_cookie_path("/"), "/")
	testing.expect_value(t, default_cookie_path("/x"), "/")
	testing.expect_value(t, default_cookie_path("/a/b/c"), "/a/b")
	testing.expect_value(t, default_cookie_path("/a/b/"), "/a/b")
	allocator := context.allocator
	cookie, ok, err := parse_set_cookie("n=v; Path=relative", "example.com", "/a/b/c", 1000, allocator)
	testing.expect(t, err == nil && ok, "relative Path cookie rejected")
	if ok {
		testing.expect_value(t, cookie.path, "/a/b")
		free_cookie(cookie, allocator)
	}
}

@(test)
test_cookie_matching_table :: proc(t: ^testing.T) {
	allocator := context.allocator
	jar: Cookie_Jar
	init_cookie_jar(&jar, {}, allocator)
	defer free_cookie_jar(&jar)
	testing.expect(t, store_cookie(t, &jar, "host=1; Path=/", "http://example.com/", 1000), "host cookie rejected")
	testing.expect(t, store_cookie(t, &jar, "dom=2; Domain=example.com; Path=/a", "http://www.example.com/a/b", 1000), "domain cookie rejected")
	testing.expect(t, store_cookie(t, &jar, "sec=3; Secure; Path=/", "https://example.com/", 1000), "secure cookie rejected")
	// Host-only cookie is not sent to a subdomain.
	h := cookie_header_for(t, &jar, "http://sub.example.com/a/b", 1000)
	defer runtime.delete(h, allocator)
	testing.expect(t, strings.contains(h, "dom=2"), "domain cookie missing on subdomain")
	testing.expect(t, !strings.contains(h, "host=1"), "host-only cookie leaked to subdomain")
	testing.expect(t, !strings.contains(h, "sec=3"), "secure cookie sent over http")
	// Exact host, longer path first.
	h2 := cookie_header_for(t, &jar, "http://example.com/a/b/c", 1000)
	defer runtime.delete(h2, allocator)
	testing.expect_value(t, h2, "dom=2; host=1")
	// Secure cookie over https.
	h3 := cookie_header_for(t, &jar, "https://example.com/", 1000)
	defer runtime.delete(h3, allocator)
	testing.expect(t, strings.contains(h3, "sec=3"), "secure cookie missing over https")
	// Path prefix boundary: /a/b does not match /abc.
	h4 := cookie_header_for(t, &jar, "http://www.example.com/abc", 1000)
	defer runtime.delete(h4, allocator)
	testing.expect(t, !strings.contains(h4, "dom=2"), "path /a matched /abc")
	// Foreign host gets nothing.
	h5 := cookie_header_for(t, &jar, "http://other.com/a", 1000)
	defer runtime.delete(h5, allocator)
	testing.expect_value(t, h5, "")
}

@(test)
test_cookie_expiry_and_deletion :: proc(t: ^testing.T) {
	allocator := context.allocator
	jar: Cookie_Jar
	init_cookie_jar(&jar, {}, allocator)
	defer free_cookie_jar(&jar)
	testing.expect(t, store_cookie(t, &jar, "a=1; Max-Age=10; Path=/", "http://example.com/", 1000), "live cookie rejected")
	testing.expect_value(t, cookie_jar_count(&jar, 1005), 1)
	h := cookie_header_for(t, &jar, "http://example.com/", 1009)
	defer runtime.delete(h, allocator)
	testing.expect_value(t, h, "a=1")
	testing.expect_value(t, cookie_jar_count(&jar, 1011), 0)
	// Max-Age=0 deletes a stored cookie.
	testing.expect(t, store_cookie(t, &jar, "b=2; Path=/", "http://example.com/", 2000), "second cookie rejected")
	testing.expect_value(t, cookie_jar_count(&jar, 2000), 1)
	deleted := store_cookie(t, &jar, "b=gone; Max-Age=0; Path=/", "http://example.com/", 2001)
	testing.expect(t, !deleted, "expired cookie must report not accepted")
	testing.expect_value(t, cookie_jar_count(&jar, 2001), 0)
	// Session cookies never expire.
	testing.expect(t, store_cookie(t, &jar, "s=1; Path=/", "http://example.com/", 3000), "session cookie rejected")
	testing.expect_value(t, cookie_jar_count(&jar, 999999999), 1)
}

@(test)
test_cookie_caps :: proc(t: ^testing.T) {
	allocator := context.allocator
	jar: Cookie_Jar
	init_cookie_jar(&jar, Cookie_Jar_Options{max_cookies = 16, max_per_domain = 2}, allocator)
	defer free_cookie_jar(&jar)
	testing.expect(t, store_cookie(t, &jar, "c1=1; Path=/", "http://example.com/", 1000), "c1 rejected")
	testing.expect(t, store_cookie(t, &jar, "c2=2; Path=/", "http://example.com/", 1001), "c2 rejected")
	testing.expect(t, store_cookie(t, &jar, "c3=3; Path=/", "http://example.com/", 1002), "c3 rejected")
	testing.expect_value(t, cookie_jar_count(&jar, 1003), 2)
	h := cookie_header_for(t, &jar, "http://example.com/", 1003)
	defer runtime.delete(h, allocator)
	testing.expect(t, !strings.contains(h, "c1="), "oldest cookie not evicted by per-domain cap")
	testing.expect(t, strings.contains(h, "c3=3"), "newest cookie missing after eviction")
	// Total cap across domains.
	jar2: Cookie_Jar
	init_cookie_jar(&jar2, Cookie_Jar_Options{max_cookies = 2, max_per_domain = 16}, allocator)
	defer free_cookie_jar(&jar2)
	testing.expect(t, store_cookie(t, &jar2, "x=1; Path=/", "http://a.example/", 1000), "x rejected")
	testing.expect(t, store_cookie(t, &jar2, "y=1; Path=/", "http://b.example/", 1001), "y rejected")
	testing.expect(t, store_cookie(t, &jar2, "z=1; Path=/", "http://c.example/", 1002), "z rejected")
	testing.expect_value(t, cookie_jar_count(&jar2, 1003), 2)
	h2 := cookie_header_for(t, &jar2, "http://a.example/", 1003)
	defer runtime.delete(h2, allocator)
	testing.expect_value(t, h2, "")
}

@(test)
test_cookie_replace_keeps_order :: proc(t: ^testing.T) {
	allocator := context.allocator
	jar: Cookie_Jar
	init_cookie_jar(&jar, {}, allocator)
	defer free_cookie_jar(&jar)
	testing.expect(t, store_cookie(t, &jar, "a=1; Path=/", "http://example.com/", 1000), "a rejected")
	testing.expect(t, store_cookie(t, &jar, "b=2; Path=/", "http://example.com/", 1001), "b rejected")
	testing.expect(t, store_cookie(t, &jar, "a=9; Path=/", "http://example.com/", 1002), "a replace rejected")
	testing.expect_value(t, cookie_jar_count(&jar, 1003), 2)
	h := cookie_header_for(t, &jar, "http://example.com/", 1003)
	defer runtime.delete(h, allocator)
	testing.expect_value(t, h, "a=9; b=2")
}

@(test)
test_cookie_jar_round_trip :: proc(t: ^testing.T) {
	allocator := context.allocator
	jar: Cookie_Jar
	init_cookie_jar(&jar, {}, allocator)
	defer free_cookie_jar(&jar)
	testing.expect(t, store_cookie(t, &jar, "sid=abc; Path=/; HttpOnly", "http://example.com/", 1000), "sid rejected")
	testing.expect(t, store_cookie(t, &jar, "pref=dark; Domain=example.com; Path=/a; Secure; Max-Age=3600; SameSite=Strict", "https://www.example.com/a", 1000), "pref rejected")
	data, serr := cookie_jar_serialize(&jar, 1000, allocator)
	testing.expect(t, serr == nil, "serialize failed")
	defer runtime.delete(data, allocator)
	jar2: Cookie_Jar
	init_cookie_jar(&jar2, {}, allocator)
	defer free_cookie_jar(&jar2)
	testing.expect(t, cookie_jar_deserialize(&jar2, data, allocator) == nil, "deserialize failed")
	testing.expect_value(t, cookie_jar_count(&jar2, 1000), 2)
	data2, serr2 := cookie_jar_serialize(&jar2, 1000, allocator)
	testing.expect(t, serr2 == nil, "second serialize failed")
	defer runtime.delete(data2, allocator)
	testing.expect_value(t, data2, data)
	h := cookie_header_for(t, &jar2, "https://www.example.com/a/x", 1000)
	defer runtime.delete(h, allocator)
	testing.expect(t, strings.contains(h, "pref=dark"), "deserialized domain cookie missing")
	testing.expect(t, !strings.contains(h, "sid=abc"), "host-only cookie leaked after round trip")
	// Bad header is an error.
	bad_err := cookie_jar_deserialize(&jar2, "not a jar\n", allocator)
	testing.expect(t, bad_err == Http_Error.Bad_Cookie, "bad header must be Bad_Cookie")
}

@(test)
test_cookie_store_response_headers :: proc(t: ^testing.T) {
	allocator := context.allocator
	jar: Cookie_Jar
	init_cookie_jar(&jar, {}, allocator)
	defer free_cookie_jar(&jar)
	headers := []Header{
		{name = "Set-Cookie", value = "a=1; Path=/"},
		{name = "Content-Type", value = "text/plain"},
		{name = "set-cookie", value = "b=2; Path=/"},
	}
	testing.expect(t, cookie_jar_store_response(&jar, headers, "http://example.com/x", 1000) == nil, "store_response failed")
	testing.expect_value(t, cookie_jar_count(&jar, 1000), 2)
}
