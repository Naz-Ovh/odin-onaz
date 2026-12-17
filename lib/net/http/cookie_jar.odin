package http

import "base:runtime"
import "core:strings"

// Cookie jar storage, matching, caps and serialization. Storage is
// one flat [dynamic]Cookie; ordering for the Cookie header is
// longest path first, then earliest creation (RFC 6265 section
// 5.4), applied at read time.

cookie_expired :: proc "contextless" (cookie: Cookie, now_unix: i64) -> bool {
	return cookie.expires_unix != 0 && now_unix >= cookie.expires_unix
}

cookie_identity_matches :: proc "contextless" (a: Cookie, b: Cookie) -> bool {
	return a.name == b.name && a.domain == b.domain && a.path == b.path
}

// cookie_jar_purge_expired removes every expired cookie.
cookie_jar_purge_expired :: proc(jar: ^Cookie_Jar, now_unix: i64) {
	allocator := cookie_jar_allocator(jar)
	i := 0
	for i < len(jar.cookies) {
		if cookie_expired(jar.cookies[i], now_unix) {
			free_cookie_strings(jar.cookies[i], allocator)
			unordered_remove(&jar.cookies, i)
			continue
		}
		i += 1
	}
}

// cookie_jar_evict enforces the total and per-domain caps after an
// insert: expired cookies first (already purged by the caller),
// then the oldest created_seq, never the cookie just inserted
// unless it is the only candidate.
cookie_jar_evict :: proc(jar: ^Cookie_Jar, now_unix: i64, keep_seq: u64) {
	max_total, max_per_domain := cookie_caps(jar)
	allocator := cookie_jar_allocator(jar)
	_ = now_unix
	for len(jar.cookies) > max_total {
		victim := -1
		victim_seq: u64 = max(u64)
		for i in 0 ..< len(jar.cookies) {
			if jar.cookies[i].created_seq != keep_seq && jar.cookies[i].created_seq < victim_seq {
				victim = i
				victim_seq = jar.cookies[i].created_seq
			}
		}
		if victim < 0 {
			break
		}
		free_cookie_strings(jar.cookies[victim], allocator)
		unordered_remove(&jar.cookies, victim)
	}
	// Per-domain: group by domain, evict its oldest beyond the cap.
	for {
		over_domain: string
		found_over := false
		for i in 0 ..< len(jar.cookies) {
			count := 0
			for j in 0 ..< len(jar.cookies) {
				if jar.cookies[j].domain == jar.cookies[i].domain {
					count += 1
				}
			}
			if count > max_per_domain {
				over_domain = jar.cookies[i].domain
				found_over = true
				break
			}
		}
		if !found_over {
			break
		}
		victim := -1
		victim_seq: u64 = max(u64)
		for i in 0 ..< len(jar.cookies) {
			c := jar.cookies[i]
			if c.domain == over_domain && c.created_seq != keep_seq && c.created_seq < victim_seq {
				victim = i
				victim_seq = c.created_seq
			}
		}
		if victim < 0 {
			break
		}
		free_cookie_strings(jar.cookies[victim], allocator)
		unordered_remove(&jar.cookies, victim)
	}
}

// cookie_jar_remove deletes the cookie with parsed's identity.
cookie_jar_remove :: proc(jar: ^Cookie_Jar, parsed: Cookie) {
	allocator := cookie_jar_allocator(jar)
	for i in 0 ..< len(jar.cookies) {
		if cookie_identity_matches(jar.cookies[i], parsed) {
			free_cookie_strings(jar.cookies[i], allocator)
			unordered_remove(&jar.cookies, i)
			return
		}
	}
}

// cookie_jar_store parses one Set-Cookie value received from
// request_url at now_unix and stores it. accepted is true only
// when a cookie was stored; an already-expired cookie deletes any
// stored cookie with the same name/domain/path and reports false.
// Storage beyond the caps evicts the oldest cookies.
@(require_results)
cookie_jar_store :: proc(jar: ^Cookie_Jar, set_cookie_value: string, request_url: string, now_unix: i64) -> (accepted: bool, err: Error) {
	if jar == nil {
		return false, nil
	}
	parsed_url, perr := parse_url(request_url)
	if perr != nil {
		return false, perr
	}
	allocator := cookie_jar_allocator(jar)
	parsed, ok, perr2 := parse_set_cookie(set_cookie_value, parsed_url.host, parsed_url.path, now_unix, allocator)
	if perr2 != nil {
		return false, perr2
	}
	if !ok {
		return false, nil
	}
	if cookie_expired(parsed, now_unix) {
		cookie_jar_remove(jar, parsed)
		free_cookie_strings(parsed, allocator)
		return false, nil
	}
	for i in 0 ..< len(jar.cookies) {
		if cookie_identity_matches(jar.cookies[i], parsed) {
			seq := jar.cookies[i].created_seq
			free_cookie_strings(jar.cookies[i], allocator)
			parsed.created_seq = seq
			jar.cookies[i] = parsed
			return true, nil
		}
	}
	if jar.next_seq == 0 {
		jar.next_seq = 1
	}
	parsed.created_seq = jar.next_seq
	jar.next_seq += 1
	if _, aerr := append(&jar.cookies, parsed); aerr != nil {
		free_cookie_strings(parsed, allocator)
		return false, aerr
	}
	cookie_jar_purge_expired(jar, now_unix)
	cookie_jar_evict(jar, now_unix, parsed.created_seq)
	return true, nil
}

// cookie_jar_store_response stores every Set-Cookie header in
// headers (a response head for request_url) received at now_unix.
@(require_results)
cookie_jar_store_response :: proc(jar: ^Cookie_Jar, headers: []Header, request_url: string, now_unix: i64) -> Error {
	if jar == nil {
		return nil
	}
	for header in headers {
		if eq_ignore_case(header.name, "Set-Cookie") {
			if _, serr := cookie_jar_store(jar, header.value, request_url, now_unix); serr != nil {
				return serr
			}
		}
	}
	return nil
}

// cookie_jar_count returns the number of live (unexpired at
// now_unix) cookies, purging expired ones.
cookie_jar_count :: proc(jar: ^Cookie_Jar, now_unix: i64) -> int {
	if jar == nil {
		return 0
	}
	cookie_jar_purge_expired(jar, now_unix)
	return len(jar.cookies)
}

lower_eq_stored :: proc "contextless" (text, lower_expected: string) -> bool {
	if len(text) != len(lower_expected) {
		return false
	}
	for i in 0 ..< len(text) {
		if lower_byte(text[i]) != lower_expected[i] {
			return false
		}
	}
	return true
}

domain_match_lower_host :: proc "contextless" (host: string, domain: string) -> bool {
	if len(host) == len(domain) {
		return lower_eq_stored(host, domain)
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
	return lower_eq_stored(host[len(host) - len(domain):], domain)
}

cookie_matches_url :: proc(cookie: Cookie, parsed: Parsed_Url, now_unix: i64) -> bool {
	if cookie_expired(cookie, now_unix) {
		return false
	}
	if cookie.secure && !eq_ignore_case(parsed.scheme, "https") {
		return false
	}
	if cookie.host_only {
		if !lower_eq_stored(parsed.host, cookie.domain) {
			return false
		}
	} else if !domain_match_lower_host(parsed.host, cookie.domain) {
		return false
	}
	request_path := parsed.path
	if len(request_path) == 0 {
		request_path = "/"
	}
	return path_match(request_path, cookie.path)
}

// cookie_jar_cookie_header builds the Cookie header value for
// request_url at now_unix: matching cookies (unexpired, domain- and
// path-matched, Secure only over https), longest path first then
// earliest creation, joined with "; ". Empty string when nothing
// matches. Expired cookies are purged.
@(require_results)
cookie_jar_cookie_header :: proc(jar: ^Cookie_Jar, request_url: string, now_unix: i64, allocator := context.allocator) -> (string, Error) {
	if jar == nil {
		return "", nil
	}
	parsed, perr := parse_url(request_url)
	if perr != nil {
		return "", perr
	}
	cookie_jar_purge_expired(jar, now_unix)
	indexes := make([dynamic]int, 0, allocator)
	defer if indexes != nil {
		runtime.delete(indexes)
	}
	for i in 0 ..< len(jar.cookies) {
		if cookie_matches_url(jar.cookies[i], parsed, now_unix) {
			if _, aerr := append(&indexes, i); aerr != nil {
				return "", aerr
			}
		}
	}
	// Insertion sort: longest path first, then earliest creation.
	for i := 1; i < len(indexes); i += 1 {
		j := i
		for j > 0 {
			a := jar.cookies[indexes[j - 1]]
			b := jar.cookies[indexes[j]]
			before := len(a.path) > len(b.path) || (len(a.path) == len(b.path) && a.created_seq < b.created_seq)
			if before {
				break
			}
			indexes[j - 1], indexes[j] = indexes[j], indexes[j - 1]
			j -= 1
		}
	}
	b := strings.builder_make(allocator)
	for index, at in indexes {
		if at > 0 {
			strings.write_string(&b, "; ")
		}
		strings.write_string(&b, jar.cookies[index].name)
		strings.write_byte(&b, '=')
		strings.write_string(&b, jar.cookies[index].value)
	}
	return strings.to_string(b), nil
}

escape_cookie_field :: proc(b: ^strings.Builder, s: string) {
	for i in 0 ..< len(s) {
		switch s[i] {
		case 92:
			strings.write_string(b, "\\")
		case 9:
			strings.write_string(b, "\t")
		case 10:
			strings.write_string(b, "\n")
		case:
			strings.write_byte(b, s[i])
		}
	}
}

same_site_letter :: proc "contextless" (site: Same_Site) -> byte {
	switch site {
	case .Lax:
		return 'L'
	case .Strict:
		return 'S'
	case .None:
		return 'N'
	case .Unspecified:
		return '-'
	}
	return '-'
}

same_site_from_letter :: proc "contextless" (c: byte) -> Same_Site {
	switch c {
	case 'L':
		return .Lax
	case 'S':
		return .Strict
	case 'N':
		return .None
	}
	return .Unspecified
}

// cookie_jar_serialize writes the jar (live cookies at now_unix, in
// creation order) as text: a header line, then one tab-separated
// line per cookie with backslash escaping in name/value/domain/
// path. The caller writes the result crash-safely (temp file,
// flush, rename); this package never touches files.
@(require_results)
cookie_jar_serialize :: proc(jar: ^Cookie_Jar, now_unix: i64, allocator := context.allocator) -> (string, Error) {
	if jar == nil {
		return COOKIE_JAR_HEADER + "\n", nil
	}
	cookie_jar_purge_expired(jar, now_unix)
	b := strings.builder_make(allocator)
	strings.write_string(&b, COOKIE_JAR_HEADER)
	strings.write_byte(&b, 10)
	for cookie in jar.cookies {
		escape_cookie_field(&b, cookie.name)
		strings.write_byte(&b, 9)
		escape_cookie_field(&b, cookie.value)
		strings.write_byte(&b, 9)
		escape_cookie_field(&b, cookie.domain)
		strings.write_byte(&b, 9)
		escape_cookie_field(&b, cookie.path)
		strings.write_byte(&b, 9)
		write_i64_to_builder(&b, cookie.expires_unix)
		strings.write_byte(&b, 9)
		strings.write_byte(&b, same_site_letter(cookie.same_site))
		if cookie.host_only {
			strings.write_byte(&b, 'h')
		}
		if cookie.secure {
			strings.write_byte(&b, 's')
		}
		if cookie.http_only {
			strings.write_byte(&b, 't')
		}
	strings.write_byte(&b, 10)
	}
	return strings.to_string(b), nil
}

write_i64_to_builder :: proc(b: ^strings.Builder, value: i64) {
	if value < 0 {
		strings.write_byte(b, '-')
		write_u64_to_builder(b, u64(-(value + 1)) + 1)
		return
	}
	write_u64_to_builder(b, u64(value))
}

parse_i64_decimal :: proc "contextless" (s: string) -> (value: i64, ok: bool) {
	if len(s) == 0 {
		return 0, false
	}
	negative := false
	at := 0
	if s[0] == '-' {
		negative = true
		at = 1
	}
	if at >= len(s) {
		return 0, false
	}
	magnitude: u64 = 0
	for i := at; i < len(s); i += 1 {
		if !is_digit(s[i]) {
			return 0, false
		}
		digit := u64(s[i] - '0')
		if magnitude > (max(u64) - digit) / 10 {
			return 0, false
		}
		magnitude = magnitude * 10 + digit
	}
	if negative {
		if magnitude > u64(max(i64)) + 1 {
			return 0, false
		}
		if magnitude == u64(max(i64)) + 1 {
			return min(i64), true
		}
		return -i64(magnitude), true
	}
	if magnitude > u64(max(i64)) {
		return 0, false
	}
	return i64(magnitude), true
}

// unescape_cookie_field reverses escape_cookie_field. Unknown
// escapes keep the escaped character literally.
unescape_cookie_field :: proc(s: string, allocator: runtime.Allocator) -> (string, Error) {
	b := strings.builder_make(allocator)
	for i := 0; i < len(s); {
		if s[i] == 92 && i + 1 < len(s) {
			switch s[i + 1] {
			case 't':
				strings.write_byte(&b, 9)
			case 'n':
	strings.write_byte(&b, 10)
		case 92:
				strings.write_byte(&b, 92)
			case:
				strings.write_byte(&b, s[i + 1])
			}
			i += 2
			continue
		}
		strings.write_byte(&b, s[i])
		i += 1
	}
	return strings.to_string(b), nil
}

// cookie_jar_deserialize replaces jar's contents with the cookies
// in data (cookie_jar_serialize output), allocated with allocator
// (which becomes the jar allocator). A missing or wrong header
// line is Http_Error.Bad_Cookie; a malformed cookie line is
// skipped. Caps are enforced as cookies load.
@(require_results)
cookie_jar_deserialize :: proc(jar: ^Cookie_Jar, data: string, allocator := context.allocator) -> Error {
	if jar == nil {
		return Http_Error.Bad_Cookie
	}
	first_nl := strings.index_byte(data, '\n')
	header_line := data
	if first_nl >= 0 {
		header_line = data[:first_nl]
	}
	if trim_ows(header_line) != COOKIE_JAR_HEADER {
		return Http_Error.Bad_Cookie
	}
	options := jar.options
	free_cookie_jar(jar)
	jar.options = options
	jar.allocator = allocator
	jar.next_seq = 1
	rest := ""
	if first_nl >= 0 {
		rest = data[first_nl + 1:]
	}
	line_at := 0
	for line_at <= len(rest) {
		line_end := strings.index_byte(rest[line_at:], '\n')
		line := ""
		last := false
		if line_end < 0 {
			line = rest[line_at:]
			last = true
		} else {
			line = rest[line_at:line_at + line_end]
		}
		if len(trim_ows(line)) > 0 {
			if cerr := cookie_jar_load_line(jar, line, allocator); cerr != nil {
				return cerr
			}
		}
		if last {
			break
		}
		line_at = line_at + line_end + 1
	}
	return nil
}

// cookie_jar_load_line parses one serialized line; malformed lines
// are skipped silently (returns nil without storing).
cookie_jar_load_line :: proc(jar: ^Cookie_Jar, line: string, allocator: runtime.Allocator) -> Error {
	fields: [6]string
	field_count := 0
	at := 0
	for field_count < 6 {
		end := at
		for end < len(line) {
			if line[end] == 92 && end + 1 < len(line) {
				end += 2
				continue
			}
			if line[end] == 9 {
				break
			}
			end += 1
		}
		fields[field_count] = line[at:end]
		field_count += 1
		if end >= len(line) {
			break
		}
		at = end + 1
	}
	if field_count != 6 {
		return nil
	}
	expires, ok := parse_i64_decimal(fields[4])
	if !ok {
		return nil
	}
	name, err1 := unescape_cookie_field(fields[0], allocator)
	if err1 != nil {
		return err1
	}
	value, err2 := unescape_cookie_field(fields[1], allocator)
	if err2 != nil {
		runtime.delete(name, allocator)
		return err2
	}
	domain, err3 := unescape_cookie_field(fields[2], allocator)
	if err3 != nil {
		runtime.delete(name, allocator)
		runtime.delete(value, allocator)
		return err3
	}
	path, err4 := unescape_cookie_field(fields[3], allocator)
	if err4 != nil {
		runtime.delete(name, allocator)
		runtime.delete(value, allocator)
		runtime.delete(domain, allocator)
		return err4
	}
	flags := fields[5]
	cookie := Cookie{
		name = name,
		value = value,
		domain = domain,
		path = path,
		expires_unix = expires,
	}
	if len(flags) > 0 {
		cookie.same_site = same_site_from_letter(flags[0])
		for i := 1; i < len(flags); i += 1 {
			switch flags[i] {
			case 'h':
				cookie.host_only = true
			case 's':
				cookie.secure = true
			case 't':
				cookie.http_only = true
			}
		}
	}
	if jar.next_seq == 0 {
		jar.next_seq = 1
	}
	cookie.created_seq = jar.next_seq
	jar.next_seq += 1
	if _, aerr := append(&jar.cookies, cookie); aerr != nil {
		free_cookie_strings(cookie, allocator)
		return aerr
	}
	cookie_jar_evict(jar, 0, cookie.created_seq)
	return nil
}
