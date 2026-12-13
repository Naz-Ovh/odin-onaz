package detect

import "core:strings"

// Allocation-free URL splitting plus RFC 3986 style resolution for
// manifest references. Only http/https bases are expected from callers,
// but an absolute reference with any scheme (skd://key...) passes
// through verbatim, as Rust's Url::join did.

Url_Parts :: struct {
	scheme:    string,
	authority: string,
	host:      string,
	path:      string,
	query:     string,
	has_query: bool,
	fragment:  string,
	has_frag:  bool,
}

valid_scheme_byte :: proc "contextless" (c: byte, first: bool) -> bool {
	if (c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z') {
		return true
	}
	if first {
		return false
	}
	return (c >= '0' && c <= '9') || c == '+' || c == '-' || c == '.'
}

has_scheme :: proc(ref: string) -> bool {
	colon := strings.index_byte(ref, ':')
	if colon <= 0 {
		return false
	}
	for i := 0; i < colon; i += 1 {
		if ref[i] == '/' || ref[i] == '?' || ref[i] == '#' {
			return false
		}
		if !valid_scheme_byte(ref[i], i == 0) {
			return false
		}
	}
	return true
}

url_bytes_ok :: proc "contextless" (s: string) -> bool {
	for i in 0 ..< len(s) {
		if s[i] <= ' ' || s[i] == 127 {
			return false
		}
	}
	return true
}

host_of_authority :: proc(authority: string) -> string {
	hostport := authority
	if at := strings.last_index_byte(authority, '@'); at >= 0 {
		hostport = authority[at + 1:]
	}
	if strings.has_prefix(hostport, "[") {
		if close := strings.index_byte(hostport, ']'); close >= 0 {
			return hostport[1:close]
		}
		return ""
	}
	if colon := strings.index_byte(hostport, ':'); colon >= 0 {
		return hostport[:colon]
	}
	return hostport
}

parse_url_parts :: proc(url: string) -> (parts: Url_Parts, ok: bool) {
	if !url_bytes_ok(url) {
		return {}, false
	}
	rest := url
	if frag := strings.index_byte(rest, '#'); frag >= 0 {
		parts.fragment = rest[frag + 1:]
		parts.has_frag = true
		rest = rest[:frag]
	}
	scheme_end := strings.index(rest, "://")
	if scheme_end <= 0 {
		return {}, false
	}
	parts.scheme = rest[:scheme_end]
	for i in 0 ..< len(parts.scheme) {
		if !valid_scheme_byte(parts.scheme[i], i == 0) {
			return {}, false
		}
	}
	auth_start := scheme_end + 3
	auth_end := len(rest)
	if slash := strings.index_byte(rest[auth_start:], '/'); slash >= 0 {
		auth_end = auth_start + slash
	}
	if quest := strings.index_byte(rest[auth_start:], '?'); quest >= 0 && auth_start + quest < auth_end {
		auth_end = auth_start + quest
	}
	parts.authority = rest[auth_start:auth_end]
	if len(parts.authority) == 0 {
		return {}, false
	}
	parts.host = host_of_authority(parts.authority)
	if len(parts.host) == 0 {
		return {}, false
	}
	tail := rest[auth_end:]
	if len(tail) > 0 && tail[0] == '/' {
		if q := strings.index_byte(tail, '?'); q >= 0 {
			parts.path = tail[:q]
			parts.query = tail[q + 1:]
			parts.has_query = true
		} else {
			parts.path = tail
		}
	} else if len(tail) > 0 && tail[0] == '?' {
		parts.query = tail[1:]
		parts.has_query = true
	}
	return parts, true
}

url_path :: proc(url: string) -> string {
	parts, ok := parse_url_parts(url)
	if !ok {
		return ""
	}
	return parts.path
}

url_host :: proc(url: string) -> string {
	parts, ok := parse_url_parts(url)
	if !ok {
		return ""
	}
	return parts.host
}

url_query_of :: proc(url: string) -> string {
	parts, ok := parse_url_parts(url)
	if !ok || !parts.has_query {
		return ""
	}
	return parts.query
}

build_url :: proc(scheme, authority, path, query: string, has_query: bool, allocator := context.allocator) -> string {
	b := strings.builder_make(allocator)
	strings.write_string(&b, scheme)
	strings.write_string(&b, "://")
	strings.write_string(&b, authority)
	strings.write_string(&b, path)
	if has_query {
		strings.write_byte(&b, '?')
		strings.write_string(&b, query)
	}
	return strings.to_string(b)
}

remove_dot_segments :: proc(path: string, allocator := context.allocator) -> string {
	if len(path) == 0 {
		return ""
	}
	absolute := path[0] == '/'
	trailing := strings.has_suffix(path, "/") || strings.has_suffix(path, "/.") || strings.has_suffix(path, "/..")
	segs := make([dynamic]string, context.temp_allocator)
	defer delete(segs)
	rest := path
	for len(rest) > 0 {
		slash := strings.index_byte(rest, '/')
		seg := rest
		if slash >= 0 {
			seg = rest[:slash]
			rest = rest[slash + 1:]
		} else {
			rest = ""
		}
		if seg == "." {
			continue
		}
		if seg == ".." {
			if len(segs) > 0 {
				pop(&segs)
			}
			continue
		}
		if len(seg) > 0 || !absolute {
			append(&segs, seg)
		}
	}
	b := strings.builder_make(allocator)
	if absolute {
		strings.write_byte(&b, '/')
	}
	for i in 0 ..< len(segs) {
		if i > 0 {
			strings.write_byte(&b, '/')
		}
		strings.write_string(&b, segs[i])
	}
	if trailing && len(segs) > 0 {
		strings.write_byte(&b, '/')
	}
	return strings.to_string(b)
}

split_query :: proc(ref: string) -> (path, query: string, has_query: bool) {
	if q := strings.index_byte(ref, '?'); q >= 0 {
		return ref[:q], ref[q + 1:], true
	}
	return ref, "", false
}

@(require_results)
resolve_url :: proc(base, ref: string, allocator := context.allocator) -> (url: string, err: Error) {
	parts, ok := parse_url_parts(base)
	if !ok {
		return "", Detect_Error.Bad_Url
	}
	target := trim_space(ref)
	if frag := strings.index_byte(target, '#'); frag >= 0 {
		target = target[:frag]
	}
	if !url_bytes_ok(target) {
		return "", Detect_Error.Bad_Url
	}
	if len(target) == 0 {
		return build_url(parts.scheme, parts.authority, parts.path, parts.query, parts.has_query, allocator), nil
	}
	if has_scheme(target) {
		if strings.contains(target, "://") {
			if _, ok2 := parse_url_parts(target); !ok2 {
				return "", Detect_Error.Bad_Url
			}
		}
		return clone_string(target, allocator), nil
	}
	if strings.has_prefix(target, "//") {
		candidate := strings.concatenate([]string{parts.scheme, ":", target}, allocator)
		if _, ok2 := parse_url_parts(candidate); !ok2 {
			free_string(candidate, allocator)
			return "", Detect_Error.Bad_Url
		}
		return candidate, nil
	}
	ref_path, ref_query, ref_has_query := split_query(target)
	if strings.has_prefix(ref_path, "/") {
		cleaned := remove_dot_segments(ref_path, allocator)
		defer free_string(cleaned, allocator)
		return build_url(parts.scheme, parts.authority, cleaned, ref_query, ref_has_query, allocator), nil
	}
	if len(ref_path) == 0 {
		return build_url(parts.scheme, parts.authority, parts.path, ref_query, ref_has_query, allocator), nil
	}
	dir_end := strings.last_index_byte(parts.path, '/')
	dir := ""
	if dir_end >= 0 {
		dir = parts.path[:dir_end + 1]
	}
	merged := strings.concatenate([]string{dir, ref_path}, context.temp_allocator)
	cleaned := remove_dot_segments(merged, allocator)
	defer free_string(cleaned, allocator)
	return build_url(parts.scheme, parts.authority, cleaned, ref_query, ref_has_query, allocator), nil
}

// resolve_hls_url adds the Rust playlist rule: a bare name (no slash,
// no query, not absolute http(s)) also inherits the playlist's query,
// which keeps CDN tokens on relative segment names.
@(require_results)
resolve_hls_url :: proc(base, uri: string, allocator := context.allocator) -> (url: string, err: Error) {
	trimmed := trim_space(uri)
	resolved := resolve_url(base, trimmed, allocator) or_return
	bare := !strings.contains(trimmed, "/") && !strings.contains(trimmed, "?") &&
		!has_prefix_ignore_case(trimmed, "http://") && !has_prefix_ignore_case(trimmed, "https://")
	if bare {
		base_query := url_query_of(base)
		if len(base_query) > 0 {
			rp, rok := parse_url_parts(resolved)
			if rok && !rp.has_query {
				with_query := strings.concatenate([]string{resolved, "?", base_query}, allocator)
				free_string(resolved, allocator)
				return with_query, nil
			}
		}
	}
	return resolved, nil
}

url_ext_upper :: proc(url: string, allocator := context.allocator) -> (ext: string, ok: bool) {
	path := url_path(url)
	if len(path) == 0 {
		return "", false
	}
	last := path
	if slash := strings.last_index_byte(path, '/'); slash >= 0 {
		last = path[slash + 1:]
	}
	dot := strings.last_index_byte(last, '.')
	if dot < 0 {
		return "", false
	}
	raw := last[dot + 1:]
	if len(raw) == 0 || len(raw) > 5 {
		return "", false
	}
	for i in 0 ..< len(raw) {
		c := raw[i]
		if !((c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9')) {
			return "", false
		}
	}
	return upper_owned(raw, allocator), true
}

file_name_of_url :: proc(url: string, allocator := context.allocator) -> string {
	path := url_path(url)
	if len(path) > 0 {
		last := path
		if slash := strings.last_index_byte(path, '/'); slash >= 0 {
			last = path[slash + 1:]
		}
		if len(last) > 0 {
			return clone_string(last, allocator)
		}
	}
	return clone_string(url, allocator)
}

container_of_url :: proc(url: string) -> string {
	ext, ok := url_ext_upper(url, context.temp_allocator)
	if !ok {
		return ""
	}
	lower := lower_owned(ext, context.temp_allocator)
	switch lower {
	case "ts":
		return "ts"
	case "mp4", "m4v", "m4s":
		return "mp4"
	case "m4a":
		return "m4a"
	case "aac":
		return "aac"
	case "mp3":
		return "mp3"
	case "ac3":
		return "ac3"
	case "eac3":
		return "eac3"
	case "vtt":
		return "vtt"
	case "imsc":
		return "imsc"
	}
	return ""
}

hex_digit_value :: proc "contextless" (c: byte) -> (value: u8, ok: bool) {
	switch {
	case c >= '0' && c <= '9':
		return c - '0', true
	case c >= 'a' && c <= 'f':
		return c - 'a' + 10, true
	case c >= 'A' && c <= 'F':
		return c - 'A' + 10, true
	}
	return 0, false
}

percent_decode :: proc(s: string, allocator := context.allocator) -> string {
	b := strings.builder_make(allocator)
	i := 0
	for i < len(s) {
		if s[i] == '%' && i + 2 < len(s) {
			hi, ok1 := hex_digit_value(s[i + 1])
			lo, ok2 := hex_digit_value(s[i + 2])
			if ok1 && ok2 {
				strings.write_byte(&b, hi * 16 + lo)
				i += 3
				continue
			}
		}
		strings.write_byte(&b, s[i])
		i += 1
	}
	return strings.to_string(b)
}

percent_encode :: proc(s: string, allocator := context.allocator) -> string {
	hexd := "0123456789ABCDEF"
	b := strings.builder_make(allocator)
	for i in 0 ..< len(s) {
		c := s[i]
		if (c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') || c == '-' || c == '_' || c == '.' || c == '~' {
			strings.write_byte(&b, c)
		} else {
			strings.write_byte(&b, '%')
			strings.write_byte(&b, hexd[c >> 4])
			strings.write_byte(&b, hexd[c & 0x0f])
		}
	}
	return strings.to_string(b)
}
