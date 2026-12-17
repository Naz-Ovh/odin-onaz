package http

import "base:runtime"
import "core:testing"

@(test)
test_parse_url_userinfo_and_port :: proc(t: ^testing.T) {
	parsed, err := parse_url("https://user:p%40ss@example.com:8443/a/b.zip?x=1#frag")
	testing.expect(t, err == nil, "parse_url failed")
	testing.expect_value(t, parsed.scheme, "https")
	testing.expect_value(t, parsed.userinfo, "user:p%40ss")
	testing.expect_value(t, parsed.username, "user")
	testing.expect_value(t, parsed.password, "p%40ss")
	testing.expect(t, parsed.has_password, "expected password flag")
	testing.expect_value(t, parsed.host, "example.com")
	testing.expect_value(t, parsed.port, u64(8443))
	testing.expect(t, parsed.explicit_port, "expected explicit port")
	testing.expect_value(t, parsed.path, "/a/b.zip")
	testing.expect_value(t, parsed.query, "x=1")
	testing.expect(t, parsed.has_query, "expected query flag")
}

@(test)
test_parse_url_defaults_and_ipv6 :: proc(t: ^testing.T) {
	plain, perr := parse_url("http://127.0.0.1")
	testing.expect(t, perr == nil, "parse plain failed")
	testing.expect_value(t, plain.port, u64(80))
	testing.expect_value(t, plain.path, "/")
	testing.expect(t, !plain.has_query, "unexpected query")
	v6, verr := parse_url("https://[::1]:8443/x")
	testing.expect(t, verr == nil, "parse ipv6 failed")
	testing.expect_value(t, v6.host, "::1")
	testing.expect_value(t, v6.host_header, "[::1]")
	testing.expect_value(t, v6.port, u64(8443))
}

@(test)
test_parse_url_rejects_garbage :: proc(t: ^testing.T) {
	bad_urls := []string{
		"",
		"example.com/no-scheme",
		"ftp://example.com/file",
		"http:///no-host",
		"http://example.com:0/file",
		"http://example.com:70000/file",
		"http://example.com:99999999999999999999/file",
		"http://exa mple.com/file",
		"http://[::1/file",
		"http://example.com:8x/file",
	}
	for bad in bad_urls {
		_, err := parse_url(bad)
		testing.expect(t, err != nil, "expected parse failure")
	}
	_, scheme_err := parse_url("ftp://example.com/file")
	testing.expect(t, scheme_err == Http_Error.Unsupported_Scheme, "expected Unsupported_Scheme")
}

@(test)
test_resolve_location_table :: proc(t: ^testing.T) {
	Cases := []struct {
		base, location, want: string,
	}{
		{"https://example.com/a/b.zip", "https://other.com/x", "https://other.com/x"},
		{"https://example.com/a/b.zip", "//cdn.com/x", "https://cdn.com/x"},
		{"https://example.com/a/b.zip", "/root.zip", "https://example.com/root.zip"},
		{"https://example.com/a/b.zip", "c.zip", "https://example.com/a/c.zip"},
		{"https://example.com/a/b.zip", "../c.zip", "https://example.com/c.zip"},
		{"https://example.com/a/b.zip?old=1", "c.zip?new=2", "https://example.com/a/c.zip?new=2"},
		{"https://example.com/a/b.zip", "?q=9", "https://example.com/a/b.zip?q=9"},
		{"https://example.com/a/b.zip", "", "https://example.com/a/b.zip"},
		{"https://example.com/a/b.zip#frag", "c.zip#other", "https://example.com/a/c.zip"},
		{"http://127.0.0.1:8080/a/b", "c", "http://127.0.0.1:8080/a/c"},
		{"https://user@example.com/a/b", "/c", "https://user@example.com/c"},
	}
	for entry in Cases {
		got, err := resolve_location(entry.base, entry.location)
		if !testing.expect(t, err == nil, "resolve_location failed") {
			continue
		}
		testing.expect_value(t, got, entry.want)
		runtime.delete(got)
	}
	_, bad_err := resolve_location("https://example.com/a", "ftp://other.com/x")
	testing.expect(t, bad_err == Http_Error.Unsupported_Scheme, "expected Unsupported_Scheme for ftp location")
}

@(test)
test_remove_dot_segments :: proc(t: ^testing.T) {
	cases := []struct {
		input, want: string,
	}{
		{"/a/b/../c", "/a/c"},
		{"/a/./b", "/a/b"},
		{"/a/b/../../c", "/c"},
		{"/a/b/..", "/a/"},
		{"/a/b/.", "/a/b/"},
		{"/x", "/x"},
	}
	for entry in cases {
		got, err := remove_dot_segments(entry.input, context.temp_allocator)
		testing.expect(t, err == nil, "remove_dot_segments failed")
		testing.expect_value(t, got, entry.want)
	}
}