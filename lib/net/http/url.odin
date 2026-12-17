package http

import "base:runtime"
import "core:strings"

// Parsed_Url is a URL split without allocation: every string slices into
// the input URL and is only valid while that input lives. The userinfo is
// exposed (username/password) so the caller can build an Authorization
// header; it is never sent in the request line or the Host header.
Parsed_Url :: struct {
	scheme:       string,
	authority:    string,
	userinfo:     string,
	username:     string,
	password:     string,
	has_password: bool,
	host:         string,
	host_header:  string,
	explicit_port: bool,
	port:         u64,
	path:         string,
	query:        string,
	has_query:    bool,
}

parse_url_path_query :: proc(parsed: ^Parsed_Url, rest: string, auth_end: int) {
	if auth_end < len(rest) && rest[auth_end] == '/' {
		remainder := rest[auth_end:]
		if q := strings.index_byte(remainder, '?'); q >= 0 {
			parsed.path = remainder[:q]
			parsed.query = remainder[q + 1:]
			parsed.has_query = true
		} else {
			parsed.path = remainder
		}
	} else if auth_end < len(rest) && rest[auth_end] == '?' {
		parsed.path = "/"
		parsed.query = rest[auth_end + 1:]
		parsed.has_query = true
	} else {
		parsed.path = "/"
	}
}

parse_url_host_port :: proc(parsed: ^Parsed_Url, hostport: string, is_https: bool) -> Error {
	parsed.port = is_https ? 443 : 80
	if strings.has_prefix(hostport, "[") {
		close := strings.index_byte(hostport, ']')
		if close < 0 {
			return Http_Error.Bad_Url
		}
		parsed.host = hostport[1:close]
		parsed.host_header = hostport[:close + 1]
		rem := hostport[close + 1:]
		if len(rem) > 0 {
			if rem[0] != ':' {
				return Http_Error.Bad_Url
			}
			port, ok := parse_u64_decimal(rem[1:])
			if !ok || port == 0 || port > 65535 {
				return Http_Error.Bad_Url
			}
			parsed.port = port
			parsed.explicit_port = true
		}
	} else {
		colon := strings.index_byte(hostport, ':')
		if colon >= 0 {
			if strings.index_byte(hostport[colon + 1:], ':') >= 0 {
				return Http_Error.Bad_Url
			}
			parsed.host = hostport[:colon]
			parsed.host_header = parsed.host
			port, ok := parse_u64_decimal(hostport[colon + 1:])
			if !ok || port == 0 || port > 65535 {
				return Http_Error.Bad_Url
			}
			parsed.port = port
			parsed.explicit_port = true
		} else {
			parsed.host = hostport
			parsed.host_header = hostport
		}
	}
	return nil
}

@(require_results)
parse_url :: proc(url: string) -> (parsed: Parsed_Url, err: Error) {
	for i in 0 ..< len(url) {
		if url[i] <= ' ' || url[i] == 127 {
			return {}, Http_Error.Bad_Url
		}
	}
	scheme_end := strings.index(url, "://")
	if scheme_end < 0 {
		return {}, Http_Error.Bad_Url
	}
	scheme := url[:scheme_end]
	is_http := eq_ignore_case(scheme, "http")
	is_https := eq_ignore_case(scheme, "https")
	if !is_http && !is_https {
		return {}, Http_Error.Unsupported_Scheme
	}
	rest := url[scheme_end + 3:]
	if frag := strings.index_byte(rest, '#'); frag >= 0 {
		rest = rest[:frag]
	}
	auth_end := len(rest)
	if slash := strings.index_byte(rest, '/'); slash >= 0 && slash < auth_end {
		auth_end = slash
	}
	if quest := strings.index_byte(rest, '?'); quest >= 0 && quest < auth_end {
		auth_end = quest
	}
	authority := rest[:auth_end]
	if len(authority) == 0 {
		return {}, Http_Error.Bad_Url
	}
	parsed.scheme = scheme
	parsed.authority = authority
	parse_url_path_query(&parsed, rest, auth_end)
	hostport := authority
	if at := strings.last_index_byte(authority, '@'); at >= 0 {
		parsed.userinfo = authority[:at]
		hostport = authority[at + 1:]
		if colon := strings.index_byte(parsed.userinfo, ':'); colon >= 0 {
			parsed.username = parsed.userinfo[:colon]
			parsed.password = parsed.userinfo[colon + 1:]
			parsed.has_password = true
		} else {
			parsed.username = parsed.userinfo
		}
	}
	if herr := parse_url_host_port(&parsed, hostport, is_https); herr != nil {
		return {}, herr
	}
	if len(parsed.host) == 0 {
		return {}, Http_Error.Bad_Url
	}
	return parsed, nil
}

// origin_of returns "scheme://host:port" with the resolved port.
origin_of :: proc(parsed: Parsed_Url, allocator := context.allocator) -> (origin: string, err: Error) {
	b := strings.builder_make(allocator)
	defer if err != nil {
		strings.builder_destroy(&b)
	}
	strings.write_string(&b, parsed.scheme)
	strings.write_string(&b, "://")
	strings.write_string(&b, parsed.host_header)
	strings.write_byte(&b, ':')
	write_u64_to_builder(&b, parsed.port)
	return strings.to_string(b), nil
}

build_absolute_url :: proc(scheme, authority, path, query: string, has_query: bool, allocator := context.allocator) -> (url: string, err: Error) {
	b := strings.builder_make(allocator)
	defer if err != nil {
		strings.builder_destroy(&b)
	}
	strings.write_string(&b, scheme)
	strings.write_string(&b, "://")
	strings.write_string(&b, authority)
	strings.write_string(&b, path)
	if has_query {
		strings.write_byte(&b, '?')
		strings.write_string(&b, query)
	}
	return strings.to_string(b), nil
}

strip_fragment :: proc "contextless" (s: string) -> string {
	if frag := strings.index_byte(s, '#'); frag >= 0 {
		return s[:frag]
	}
	return s
}

pop_last_segment :: proc(b: ^strings.Builder, allocator := context.allocator) {
	current := strings.to_string(b^)
	idx := strings.last_index_byte(current, '/')
	if idx < 0 {
		return
	}
	next := strings.builder_make(allocator)
	strings.write_string(&next, current[:idx])
	strings.builder_destroy(b)
	b^ = next
}

remove_dot_segments :: proc(path: string, allocator := context.allocator) -> (cleaned: string, err: Error) {
	b := strings.builder_make(allocator)
	defer if err != nil {
		strings.builder_destroy(&b)
	}
	input := path
	guard := 0
	for len(input) > 0 {
		guard += 1
		if guard > len(path) + 4 {
			return "", Http_Error.Bad_Url
		}
		if strings.has_prefix(input, "../") {
			input = input[3:]
		} else if strings.has_prefix(input, "./") {
			input = input[2:]
		} else if strings.has_prefix(input, "/./") {
			input = input[2:]
		} else if input == "/." {
			input = "/"
		} else if strings.has_prefix(input, "/../") {
			input = input[3:]
			pop_last_segment(&b, allocator)
		} else if input == "/.." {
			input = "/"
			pop_last_segment(&b, allocator)
		} else if input == "." || input == ".." {
			input = ""
		} else {
			search_from := 0
			if input[0] == '/' {
				search_from = 1
			}
			next := strings.index_byte(input[search_from:], '/')
			if next < 0 {
				strings.write_string(&b, input)
				input = ""
			} else {
				strings.write_string(&b, input[:search_from + next])
				input = input[search_from + next:]
			}
		}
	}
	return strings.to_string(b), nil
}

// resolve_location resolves a Location header value against base_url
// (an RFC 3986 subset: absolute, scheme-relative, absolute-path,
// query-only, and relative references). The caller decides whether to
// follow the result. The returned string is allocated with allocator.
@(require_results)
resolve_location :: proc(base_url, location: string, allocator := context.allocator) -> (url: string, err: Error) {
	base, perr := parse_url(base_url)
	if perr != nil {
		return "", perr
	}
	loc := strip_fragment(strings.trim_space(location))
	if len(loc) == 0 || loc[0] == '#' {
		return build_absolute_url(base.scheme, base.authority, base.path, base.query, base.has_query, allocator)
	}
	if strings.contains(loc, "://") {
		if _, verr := parse_url(loc); verr != nil {
			return "", verr
		}
		return strings.clone(loc, allocator)
	}
	if strings.has_prefix(loc, "//") {
		candidate := strings.concatenate([]string{base.scheme, ":", loc}, allocator)
		defer if err != nil {
			runtime.delete(candidate, allocator)
		}
		if _, verr := parse_url(candidate); verr != nil {
			return "", verr
		}
		return candidate, nil
	}
	if loc[0] == '/' {
		return build_absolute_url(base.scheme, base.authority, loc, "", false, allocator)
	}
	if loc[0] == '?' {
		return build_absolute_url(base.scheme, base.authority, base.path, loc[1:], true, allocator)
	}
	loc_path := loc
	loc_query := ""
	loc_has_query := false
	if q := strings.index_byte(loc, '?'); q >= 0 {
		loc_path = loc[:q]
		loc_query = loc[q + 1:]
		loc_has_query = true
	}
	dir_end := strings.last_index_byte(base.path, '/')
	merged, merr := strings.concatenate([]string{base.path[:dir_end + 1], loc_path}, allocator)
	if merr != nil {
		return "", merr
	}
	defer runtime.delete(merged, allocator)
	cleaned, derr := remove_dot_segments(merged, allocator)
	if derr != nil {
		return "", derr
	}
	defer runtime.delete(cleaned, allocator)
	return build_absolute_url(base.scheme, base.authority, cleaned, loc_query, loc_has_query, allocator)
}
