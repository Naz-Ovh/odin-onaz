package http

import "base:runtime"
import "core:strings"

// RFC 6265 cookies: parsing of Set-Cookie, the jar, matching,
// expiry by the caller clock, bounded storage and (de)serialization.
// The package keeps no clock of its own: every jar operation takes
// now_unix (seconds since the Unix epoch), so tests and callers
// control time. Public-suffix handling is deliberately absent and
// replaced by a safe default: a Domain attribute that is a bare
// single label (a TLD such as "com") is rejected whenever the
// request host contains a dot, and an IP request host only ever
// matches a Domain equal to itself.

DEFAULT_COOKIE_MAX_TOTAL :: 1024
DEFAULT_COOKIE_MAX_PER_DOMAIN :: 50

// COOKIE_JAR_HEADER is the first line of cookie_jar_serialize output.
COOKIE_JAR_HEADER :: "#onaz-cookie-jar 1"

// Same_Site is the parsed SameSite attribute. Unspecified means the
// attribute was absent or unrecognized; the value is recorded for
// serialization but never affects whether a cookie is sent (that
// decision needs request context this package does not have).
Same_Site :: enum {
	Unspecified,
	Lax,
	Strict,
	None,
}

// Cookie is one stored cookie. All strings are owned by the Cookie
// (allocated with the jar allocator on store, freed by the jar).
// expires_unix is 0 for session cookies, which never expire.
Cookie :: struct {
	name:        string,
	value:       string,
	domain:      string,
	path:        string,
	host_only:   bool,
	secure:      bool,
	http_only:   bool,
	same_site:   Same_Site,
	expires_unix: i64,
	created_seq: u64,
}

// Cookie_Jar_Options bounds jar storage. A zero or negative field
// uses its DEFAULT_COOKIE_* value.
Cookie_Jar_Options :: struct {
	max_cookies:    int,
	max_per_domain: int,
}

// Cookie_Jar is a flat array of cookies with allocation indexes; the
// zero value is a valid empty jar using defaults and
// context.allocator. Not safe for concurrent use: serialize access
// with the caller's lock (pool_request/fetch use it on one thread).
Cookie_Jar :: struct {
	cookies:        [dynamic]Cookie,
	options:        Cookie_Jar_Options,
	allocator:      runtime.Allocator,
	next_seq:       u64,
}

// init_cookie_jar prepares jar with options and allocator. Calling
// it on a jar that already holds cookies releases them first.
init_cookie_jar :: proc(jar: ^Cookie_Jar, options: Cookie_Jar_Options, allocator := context.allocator) {
	if jar == nil {
		return
	}
	free_cookie_jar(jar)
	jar.options = options
	jar.allocator = allocator
	jar.next_seq = 1
}

// free_cookie_jar releases every string and the storage array, then
// resets jar to the valid zero (empty) state.
free_cookie_jar :: proc(jar: ^Cookie_Jar) {
	if jar == nil {
		return
	}
	allocator := cookie_jar_allocator(jar)
	for cookie in jar.cookies {
		free_cookie_strings(cookie, allocator)
	}
	if jar.cookies != nil {
		runtime.delete(jar.cookies)
	}
	jar^ = Cookie_Jar{}
}

cookie_jar_allocator :: proc(jar: ^Cookie_Jar) -> runtime.Allocator {
	if jar != nil && jar.allocator.procedure != nil {
		return jar.allocator
	}
	return context.allocator
}

cookie_caps :: proc(jar: ^Cookie_Jar) -> (total: int, per_domain: int) {
	total = jar.options.max_cookies
	if total <= 0 {
		total = DEFAULT_COOKIE_MAX_TOTAL
	}
	per_domain = jar.options.max_per_domain
	if per_domain <= 0 {
		per_domain = DEFAULT_COOKIE_MAX_PER_DOMAIN
	}
	return total, per_domain
}

// free_cookie releases a Cookie returned by parse_set_cookie that
// the caller did not store.
free_cookie :: proc(cookie: Cookie, allocator := context.allocator) {
	free_cookie_strings(cookie, allocator)
}

free_cookie_strings :: proc(cookie: Cookie, allocator: runtime.Allocator) {
	if len(cookie.name) > 0 {
		runtime.delete(cookie.name, allocator)
	}
	if len(cookie.value) > 0 {
		runtime.delete(cookie.value, allocator)
	}
	if len(cookie.domain) > 0 {
		runtime.delete(cookie.domain, allocator)
	}
	if len(cookie.path) > 0 {
		runtime.delete(cookie.path, allocator)
	}
}

is_ip_host :: proc "contextless" (host: string) -> bool {
	for i in 0 ..< len(host) {
		if host[i] == ':' {
			return true
		}
	}
	parts := 0
	part_len := 0
	part_value := 0
	for i := 0; i <= len(host); i += 1 {
		if i == len(host) || host[i] == '.' {
			if part_len == 0 || part_len > 3 || part_value > 255 {
				return false
			}
			parts += 1
			part_len = 0
			part_value = 0
			continue
		}
		c := host[i]
		if c < '0' || c > '9' {
			return false
		}
		part_value = part_value * 10 + int(c - '0')
		part_len += 1
	}
	return parts == 4
}

lower_into_builder :: proc(b: ^strings.Builder, s: string) {
	for i in 0 ..< len(s) {
		strings.write_byte(b, lower_byte(s[i]))
	}
}

lower_clone :: proc(s: string, allocator: runtime.Allocator) -> (string, Error) {
	b := strings.builder_make(allocator)
	lower_into_builder(&b, s)
	return strings.to_string(b), nil
}

// domain_match is the RFC 6265 domain-match: identical, or host is a
// subdomain of domain. IP hosts match only identically. Both inputs
// must already be lowercased.
domain_match :: proc "contextless" (host: string, domain: string) -> bool {
	if host == domain {
		return true
	}
	if is_ip_host(host) {
		return false
	}
	if len(host) <= len(domain) + 1 {
		return false
	}
	if host[len(host) - len(domain) - 1] != '.' {
		return false
	}
	return host[len(host) - len(domain):] == domain
}

// path_match is the RFC 6265 path-match: equal, or request path is
// prefixed by cookie path and the cookie path ends with '/' or the
// next request-path character is '/'.
path_match :: proc "contextless" (request_path: string, cookie_path: string) -> bool {
	if request_path == cookie_path {
		return true
	}
	if len(request_path) < len(cookie_path) || request_path[:len(cookie_path)] != cookie_path {
		return false
	}
	if len(cookie_path) > 0 && cookie_path[len(cookie_path) - 1] == '/' {
		return true
	}
	return len(request_path) > len(cookie_path) && request_path[len(cookie_path)] == '/'
}

// default_cookie_path is the RFC 6265 default path for a request
// path: "/" when the request path is empty, lacks a leading '/', or
// contains only one '/'; otherwise everything up to (excluding) the
// last '/'. The result slices into request_path (or is "/").
default_cookie_path :: proc "contextless" (request_path: string) -> string {
	if len(request_path) == 0 || request_path[0] != '/' {
		return "/"
	}
	last := strings.last_index_byte(request_path, '/')
	if last == 0 {
		return "/"
	}
	return request_path[:last]
}

is_token_char :: proc "contextless" (c: byte) -> bool {
	if c <= ' ' || c >= 127 {
		return false
	}
	switch c {
	case '(', ')', '<', '>', '@', ',', ';', ':', 92, '"', '/', '[', ']', '?', '=', '{', '}':
		return false
	}
	return true
}

valid_cookie_name :: proc "contextless" (name: string) -> bool {
	if len(name) == 0 {
		return false
	}
	for i in 0 ..< len(name) {
		if !is_token_char(name[i]) {
			return false
		}
	}
	return true
}

// parse_max_age parses a Max-Age value: optional '-' then digits.
// Returns the signed seconds, saturating on overflow.
parse_max_age :: proc "contextless" (s: string) -> (seconds: i64, ok: bool) {
	t := trim_ows(s)
	if len(t) == 0 {
		return 0, false
	}
	negative := false
	at := 0
	if t[0] == '-' {
		negative = true
		at = 1
	}
	if at >= len(t) {
		return 0, false
	}
	value: i64 = 0
	for i := at; i < len(t); i += 1 {
		if !is_digit(t[i]) {
			return 0, false
		}
		digit := i64(t[i] - '0')
		if value > (max(i64) - digit) / 10 {
			value = max(i64)
		} else {
			value = value * 10 + digit
		}
	}
	if negative {
		return -value, true
	}
	return value, true
}

same_site_from_value :: proc "contextless" (value: string) -> Same_Site {
	t := trim_ows(value)
	if eq_ignore_case(t, "Lax") {
		return .Lax
	}
	if eq_ignore_case(t, "Strict") {
		return .Strict
	}
	if eq_ignore_case(t, "None") {
		return .None
	}
	return .Unspecified
}

cookie_value_valid :: proc "contextless" (value: string) -> bool {
	for i in 0 ..< len(value) {
		c := value[i]
		if (c < ' ' && c != 9) || c == 127 {
			return false
		}
	}
	return true
}

// parse_set_cookie parses one Set-Cookie header value against the
// request host/path at now_unix. accepted is false (with no error)
// when the cookie must be ignored: no '=' in the name/value pair, an
// invalid name or value, a Domain attribute the request host does
// not domain-match, a bare-TLD Domain, or an IP Domain mismatch.
// expires_unix is already resolved (Max-Age beats Expires) and may
// be in the past; storing that is the jar's deletion case. On
// acceptance the Cookie owns cloned strings; free with free_cookie
// if the caller does not store it.
@(require_results)
parse_set_cookie :: proc(value: string, request_host: string, request_path: string, now_unix: i64, allocator := context.allocator) -> (cookie: Cookie, accepted: bool, err: Error) {
	host, herr := lower_clone(request_host, allocator)
	if herr != nil {
		return {}, false, herr
	}
	defer runtime.delete(host, allocator)
	first_end := strings.index_byte(value, ';')
	pair := value
	if first_end >= 0 {
		pair = value[:first_end]
	}
	eq := strings.index_byte(pair, '=')
	if eq < 0 {
		return {}, false, nil
	}
	name := trim_ows(pair[:eq])
	raw_value := trim_ows(pair[eq + 1:])
	cookie_value := raw_value
	if len(cookie_value) >= 2 && cookie_value[0] == '"' && cookie_value[len(cookie_value) - 1] == '"' {
		cookie_value = cookie_value[1:len(cookie_value) - 1]
	}
	if !valid_cookie_name(name) || !cookie_value_valid(cookie_value) {
		return {}, false, nil
	}
	parsed := Cookie{
		host_only = true,
		path = default_cookie_path(request_path),
	}
	expires: i64
	has_expires := false
	max_age: i64
	has_max_age := false
	attr_at := first_end
	for attr_at >= 0 {
		next := strings.index_byte(value[attr_at + 1:], ';')
		attr_end := len(value)
		if next >= 0 {
			attr_end = attr_at + 1 + next
		}
		attr := value[attr_at + 1:attr_end]
		attr_eq := strings.index_byte(attr, '=')
		attr_name := trim_ows(attr)
		attr_value := ""
		if attr_eq >= 0 {
			attr_name = trim_ows(attr[:attr_eq])
			attr_value = trim_ows(attr[attr_eq + 1:])
		}
		if eq_ignore_case(attr_name, "Domain") {
			if len(attr_value) > 0 {
				domain_value := attr_value
				for len(domain_value) > 0 && domain_value[0] == '.' {
					domain_value = domain_value[1:]
				}
				domain_lower, derr := lower_clone(domain_value, allocator)
				if derr != nil {
					return {}, false, derr
				}
				if is_ip_host(host) {
					if domain_lower != host {
						runtime.delete(domain_lower, allocator)
						return {}, false, nil
					}
				} else if !domain_match(host, domain_lower) {
					runtime.delete(domain_lower, allocator)
					return {}, false, nil
				}
				if !strings.contains(domain_lower, ".") && strings.contains(host, ".") {
					runtime.delete(domain_lower, allocator)
					return {}, false, nil
				}
				domain_clone, dcerr := strings.clone(domain_lower, allocator)
				runtime.delete(domain_lower, allocator)
				if dcerr != nil {
					return {}, false, dcerr
				}
				if len(parsed.domain) > 0 {
					runtime.delete(parsed.domain, allocator)
				}
				parsed.domain = domain_clone
				parsed.host_only = false
			}
		} else if eq_ignore_case(attr_name, "Path") {
			if len(attr_value) > 0 && attr_value[0] == '/' {
				parsed.path = attr_value
			}
		} else if eq_ignore_case(attr_name, "Expires") {
			if expires_at, ok := parse_cookie_date(attr_value); ok {
				expires = expires_at
				has_expires = true
			}
		} else if eq_ignore_case(attr_name, "Max-Age") {
			if secs, ok := parse_max_age(attr_value); ok {
				max_age = secs
				has_max_age = true
			}
		} else if eq_ignore_case(attr_name, "Secure") {
			parsed.secure = true
		} else if eq_ignore_case(attr_name, "HttpOnly") {
			parsed.http_only = true
		} else if eq_ignore_case(attr_name, "SameSite") {
			parsed.same_site = same_site_from_value(attr_value)
		}
		if next < 0 {
			break
		}
		attr_at = attr_at + 1 + next
	}
	if has_max_age {
		if max_age <= 0 {
			parsed.expires_unix = now_unix - 1
		} else if now_unix > max(i64) - max_age {
			parsed.expires_unix = max(i64)
		} else {
			parsed.expires_unix = now_unix + max_age
		}
	} else if has_expires {
		parsed.expires_unix = expires
	}
	if parsed.host_only {
		// Fresh clone: host is freed by the defer above.
		domain_clone, derr := lower_clone(host, allocator)
		if derr != nil {
			return {}, false, derr
		}
		parsed.domain = domain_clone
	}
	name_clone, nerr := strings.clone(name, allocator)
	if nerr != nil {
		runtime.delete(parsed.domain, allocator)
		return {}, false, nerr
	}
	value_clone, verr := strings.clone(cookie_value, allocator)
	if verr != nil {
		runtime.delete(name_clone, allocator)
		runtime.delete(parsed.domain, allocator)
		return {}, false, verr
	}
	path_clone, perr := strings.clone(parsed.path, allocator)
	if perr != nil {
		runtime.delete(name_clone, allocator)
		runtime.delete(value_clone, allocator)
		runtime.delete(parsed.domain, allocator)
		return {}, false, perr
	}
	parsed.name = name_clone
	parsed.value = value_clone
	parsed.path = path_clone
	return parsed, true, nil
}
