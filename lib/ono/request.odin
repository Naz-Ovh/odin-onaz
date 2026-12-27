package ono

import "base:runtime"
import "core:strings"
import server "onaz:net/http/server"

// Static_Header is a fixed response header that was checked once, at startup. header_static sends it
// in one copy, with no check of its bytes.
Static_Header :: server.Prepared_Header

// static_header checks a fixed header and builds its text in allocator. Call it from a prepare procedure.
// It fails for a bad name or value, and for Content-Length, Transfer-Encoding, Connection and Date.
@(require_results)
static_header :: proc(name, value: string, allocator: runtime.Allocator) -> (Static_Header, bool) {
	return server.prepared_header_make(name, value, allocator)
}

// arena returns the arena of the request. It is reset after the answer is sent.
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
@(private)
resp_headers :: proc(r: ^Request) -> []Resp_Header {
	if len(r._more_headers) > 0 {
		return r._more_headers[:r.resp_hdr_len]
	}
	return r.resp_headers[:r.resp_hdr_len]
}

// resp_header_append adds a header; past the inline room it moves them to the arena, so none is dropped.
@(private)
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

// header sets or replaces a response header by case-insensitive name. The value is checked for line
// breaks when the answer is sent. It returns false for an empty name or when the arena has no memory.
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

// header_static sets or replaces a response header that was prepared at startup. It is the fastest way
// to send a fixed header. A later header call with the same name replaces it.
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

// has_resp_header tells if a response header of that name was set.
@(private)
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

@(private)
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
