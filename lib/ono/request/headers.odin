package request

import "base:runtime"
import "core:strings"
import server "onaz:net/http/server"

// arena returns the allocator of the request. Everything made in it is freed after the answer.
// Memory: valid until the request ends. Copy a text to keep it past the handler.
// See: set_value, url_decode
arena :: proc(r: ^Request) -> runtime.Allocator {
	if r == nil {
		return {}
	}
	return r.arena
}

// route_pattern returns the pattern of the matched route, such as `/users/:id`, with the prefix of its
// groups. It is empty for a 404 and a 405.
route_pattern :: proc(r: ^Request) -> string {
	if r == nil || r._pattern == nil {
		return ""
	}
	return r._pattern.pattern
}

// resp_headers returns the headers that were set so far. The slice is only good until the next header call.
resp_headers :: proc(r: ^Request) -> []Resp_Header {
	if len(r._more_headers) > 0 {
		return r._more_headers[:r.resp_hdr_len]
	}
	return r.resp_headers[:r.resp_hdr_len]
}

// resp_header_append adds a header; past the inline room it moves them to the arena, so none is dropped.
resp_header_append :: proc(r: ^Request, h: Resp_Header) -> bool {
	n := r.resp_hdr_len
	if len(r._more_headers) == 0 {
		if n < INLINE_RESP_HEADERS {
			r.resp_headers[n] = h
			r.resp_hdr_len = n + 1
			return true
		}
		more, err := make([]Resp_Header, 2 * INLINE_RESP_HEADERS, r.arena)
		if err != nil {
			return false
		}
		copy(more, r.resp_headers[:n])
		r._more_headers = more
	} else if n == len(r._more_headers) {
		more, err := make([]Resp_Header, 2 * n, r.arena)
		if err != nil {
			return false
		}
		copy(more, r._more_headers[:n])
		r._more_headers = more
	}
	r._more_headers[n] = h
	r.resp_hdr_len = n + 1
	return true
}

// header sets or replaces a response header by case-insensitive name. Value line breaks are
// checked again when the answer is sent.
// Fails: false for a nil request, an empty name, or when the arena has no memory.
// Memory: name and value are not copied; they must live until the answer is sent.
// See: header_static, add_vary, resp_headers
header :: proc(r: ^Request, name, value: string) -> bool {
	if r == nil || len(name) == 0 {
		return false
	}
	for &h in resp_headers(r) {
		if eq_ci_ascii(h.name, name) {
			h.value = value
			h.line = ""
			return true
		}
	}
	return resp_header_append(r, Resp_Header{name = name, value = value})
}

// header_static sets or replaces a response header from a header_static result. The bytes were
// checked at startup and go out as one prepared line. A later header call replaces it.
// Fails: false for a nil request, an empty Static_Header, or when the arena has no memory.
// Memory: h is not copied. It must live, in its allocator, until the answer is sent.
// See: static_header, header_static_list, header
header_static :: proc(r: ^Request, h: Static_Header) -> bool {
	if r == nil || len(h.line) == 0 {
		return false
	}
	entry := Resp_Header{name = server.prepared_header_name(h), value = server.prepared_header_value(h), line = h.line}
	for &old in resp_headers(r) {
		if eq_ci_ascii(old.name, entry.name) {
			old = entry
			return true
		}
	}
	return resp_header_append(r, entry)
}

// resp_headers_reserve makes room for want response headers, with one allocation when they pass the
// inline room. It keeps the headers that are already set.
resp_headers_reserve :: proc(r: ^Request, want: int) -> bool {
	if len(r._more_headers) == 0 && want <= INLINE_RESP_HEADERS {
		return true
	}
	if len(r._more_headers) >= want {
		return true
	}
	more, err := make([]Resp_Header, want, r.arena)
	if err != nil {
		return false
	}
	if len(r._more_headers) > 0 {
		copy(more, r._more_headers[:r.resp_hdr_len])
	} else {
		copy(more, r.resp_headers[:r.resp_hdr_len])
	}
	r._more_headers = more
	return true
}

// header_static_list sets prepared headers whose names differ from each other. It compares each name
// only with headers that were set before the call, then appends the rest in one copy. A later header
// call with the same name replaces one. It returns false when the arena has no memory.
header_static_list :: proc(r: ^Request, list: []Static_Header) -> bool {
	if r == nil {
		return false
	}
	if len(list) == 0 {
		return true
	}
	base := r.resp_hdr_len
	if base == 0 {
		if len(list) == 0 {
			return true
		}
		if !resp_headers_reserve(r, len(list)) {
			return false
		}
		dest := r._more_headers[:] if len(r._more_headers) > 0 else r.resp_headers[:]
		for h in list {
			if len(h.line) == 0 {
				continue
			}
			dest[r.resp_hdr_len] = Resp_Header{
				name  = server.prepared_header_name(h),
				value = server.prepared_header_value(h),
				line  = h.line,
			}
			r.resp_hdr_len += 1
		}
		return true
	}
	before := resp_headers(r)
	new_count := 0
	for h in list {
		if len(h.line) == 0 {
			continue
		}
		name := server.prepared_header_name(h)
		entry := Resp_Header{name = name, value = server.prepared_header_value(h), line = h.line}
		matched := false
		for &old in before {
			if eq_ci_ascii(old.name, name) {
				old = entry
				matched = true
				break
			}
		}
		if !matched {
			new_count += 1
		}
	}
	if new_count == 0 {
		return true
	}
	if !resp_headers_reserve(r, base + new_count) {
		return false
	}
	dest := r._more_headers[:] if len(r._more_headers) > 0 else r.resp_headers[:]
	for h in list {
		if len(h.line) == 0 {
			continue
		}
		name := server.prepared_header_name(h)
		matched := false
		for i in 0 ..< base {
			if eq_ci_ascii(dest[i].name, name) {
				matched = true
				break
			}
		}
		if matched {
			continue
		}
		dest[r.resp_hdr_len] = Resp_Header{name = name, value = server.prepared_header_value(h), line = h.line}
		r.resp_hdr_len += 1
	}
	return true
}

// has_resp_header tells if a response header of that name was set.
has_resp_header :: proc(r: ^Request, name: string) -> bool {
	if r == nil {
		return false
	}
	for h in resp_headers(r) {
		if eq_ci_ascii(h.name, name) {
			return true
		}
	}
	return false
}

// Internal: tells whether a comma list holds token (or "*"), ignoring case and spaces.
header_list_contains :: proc(list, token: string) -> bool {
	i := 0
	for i < len(list) {
		j := i
		for j < len(list) && list[j] != ',' {
			j += 1
		}
		part := trim_ows(list[i:j])
		if part == "*" || eq_ci_ascii(part, token) {
			return true
		}
		if j >= len(list) {
			break
		}
		i = j + 1
	}
	return false
}

// add_vary adds a token to the Vary header of the answer, once. It keeps the tokens that are there.
add_vary :: proc(r: ^Request, token: string) {
	if r == nil || len(token) == 0 {
		return
	}
	for &h in resp_headers(r) {
		if !eq_ci_ascii(h.name, "Vary") {
			continue
		}
		if header_list_contains(h.value, token) {
			return
		}
		b := strings.builder_make(r.arena)
		strings.write_string(&b, h.value)
		strings.write_string(&b, ", ")
		strings.write_string(&b, token)
		h.value = strings.to_string(b)
		h.line = ""
		return
	}
	_ = resp_header_append(r, Resp_Header{name = "Vary", value = token})
}

// full_path returns the path as the client sent it, with any mount prefix. Inside a mounted
// app, path is the inner path and full_path keeps the prefix.
// Memory: points into the request head; valid until the request ends.
// See: route_pattern
full_path :: proc(r: ^Request) -> string {
	if r == nil {
		return ""
	}
	if len(r._full_path) > 0 {
		return r._full_path
	}
	return r.path
}
