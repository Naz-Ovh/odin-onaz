package ono

import "core:strconv"
import "core:strings"
import njson "onaz:encoding/njson"
import pb "onaz:encoding/protobuf"
import server "onaz:net/http/server"

PROTO_CONTENT_TYPE :: "application/x-protobuf"

@(private)
eq_ci_ascii :: proc(a, b: string) -> bool {
	if len(a) != len(b) {
		return false
	}
	for i in 0 ..< len(a) {
		ca := a[i]
		cb := b[i]
		if ca >= 'A' && ca <= 'Z' {
			ca += 'a' - 'A'
		}
		if cb >= 'A' && cb <= 'Z' {
			cb += 'a' - 'A'
		}
		if ca != cb {
			return false
		}
	}
	return true
}

@(private)
append_resp_header :: proc(c: ^Ctx($S), name, value: string) -> bool {
	if len(name) == 0 || c.resp_hdr_len >= MAX_RESP_HEADERS {
		return false
	}
	c.resp_headers[c.resp_hdr_len] = Header_Pair{name = name, value = value}
	c.resp_hdr_len += 1
	return true
}

// header sets or replaces a response header by case-insensitive name.
header :: proc(c: ^Ctx($S), name, value: string) -> bool {
	if c == nil || len(name) == 0 {
		return false
	}
	for i in 0 ..< c.resp_hdr_len {
		if eq_ci_ascii(c.resp_headers[i].name, name) {
			c.resp_headers[i].value = value
			return true
		}
	}
	return append_resp_header(c, name, value)
}

@(private)
header_list_contains :: proc(list, token: string) -> bool {
	i := 0
	for i < len(list) {
		j := i
		for j < len(list) && list[j] != ',' {
			j += 1
		}
		part := list[i:j]
		start := 0
		for start < len(part) && (part[start] == ' ' || part[start] == '\t') {
			start += 1
		}
		end := len(part)
		for end > start && (part[end - 1] == ' ' || part[end - 1] == '\t') {
			end -= 1
		}
		part = part[start:end]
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

@(private)
append_vary :: proc(c: ^Ctx($S), token: string) {
	if c == nil || len(token) == 0 {
		return
	}
	for i in 0 ..< c.resp_hdr_len {
		if eq_ci_ascii(c.resp_headers[i].name, "Vary") {
			existing := c.resp_headers[i].value
			if header_list_contains(existing, token) {
				return
			}
			b := strings.builder_make(c.arena)
			strings.write_string(&b, existing)
			strings.write_string(&b, ", ")
			strings.write_string(&b, token)
			c.resp_headers[i].value = strings.to_string(b)
			return
		}
	}
	_ = append_resp_header(c, "Vary", token)
}

@(private)
append_digits :: proc(b: ^strings.Builder, value: int) {
	buf: [32]u8
	text := strconv.write_int(buf[:], i64(value), 10)
	strings.write_string(b, text)
}

// set_cookie appends a Set-Cookie response header for ck.
set_cookie :: proc(c: ^Ctx($S), ck: Cookie) -> bool {
	if c == nil || len(ck.name) == 0 {
		return false
	}
	b := strings.builder_make(c.arena)
	strings.write_string(&b, ck.name)
	strings.write_byte(&b, '=')
	strings.write_string(&b, ck.value)
	if len(ck.path) > 0 {
		strings.write_string(&b, "; Path=")
		strings.write_string(&b, ck.path)
	}
	if len(ck.domain) > 0 {
		strings.write_string(&b, "; Domain=")
		strings.write_string(&b, ck.domain)
	}
	if ck.max_age > 0 {
		strings.write_string(&b, "; Max-Age=")
		append_digits(&b, ck.max_age)
	} else if ck.max_age < 0 {
		strings.write_string(&b, "; Max-Age=0")
	}
	if ck.http_only {
		strings.write_string(&b, "; HttpOnly")
	}
	if ck.secure {
		strings.write_string(&b, "; Secure")
	}
	if len(ck.same_site) > 0 {
		strings.write_string(&b, "; SameSite=")
		strings.write_string(&b, ck.same_site)
	}
	text := strings.to_string(b)
	return append_resp_header(c, "Set-Cookie", text)
}

json :: proc(c: ^Ctx($S), status: u16, value: any) -> Res {
	data, merr := njson.marshal(value, njson.MARSHAL_DEFAULT, c.arena)
	if merr != .None {
		return Http_Error{status = 500, message = "json encode error"}
	}
	return Body{status = status, content_type = "application/json", data = data}
}

json_raw :: proc(status: u16, raw: string) -> Res {
	return Body{status = status, content_type = "application/json", data = transmute([]u8)raw}
}

// proto marshals value as a protobuf3 message into the request arena.
proto :: proc(c: ^Ctx($S), status: u16, value: any) -> Res {
	if c == nil {
		return Http_Error{status = 500, message = "protobuf encode error"}
	}
	data, perr := pb.marshal(value, c.arena)
	if perr != .None {
		return Http_Error{status = 500, message = "protobuf encode error"}
	}
	return Body{status = status, content_type = PROTO_CONTENT_TYPE, data = data}
}

// proto_raw returns pre-encoded protobuf wire bytes without copying.
proto_raw :: proc(status: u16, raw: []u8) -> Res {
	return Body{status = status, content_type = PROTO_CONTENT_TYPE, data = raw}
}

text :: proc(status: u16, s: string) -> Res {
	return Body{status = status, content_type = "text/plain; charset=utf-8", data = transmute([]u8)s}
}

html :: proc(status: u16, s: string) -> Res {
	return Body{status = status, content_type = "text/html; charset=utf-8", data = transmute([]u8)s}
}

bytes :: proc(status: u16, content_type: string, data: []u8) -> Res {
	return Body{status = status, content_type = content_type, data = data}
}

empty :: proc(status: u16) -> Res {
	return Body{status = status}
}

redirect :: proc(status: u16, location: string) -> Res {
	return Body{status = status, location = location}
}

err :: proc(status: u16, msg: string) -> Res {
	return Http_Error{status = status, message = msg}
}

streamed :: proc() -> Res {
	return Streamed{}
}

// next invokes the remaining middleware chain and returns its Res.
next :: proc(c: ^Ctx($S)) -> Res {
	if c == nil {
		return nil
	}
	idx := c._cursor
	if idx >= len(c._chain) {
		return nil
	}
	c._cursor = idx + 1
	r := c._chain[idx](c)
	c._cursor = idx
	return r
}

@(private)
ctx_has_header :: proc(c: ^Ctx($S), name: string) -> bool {
	if c == nil {
		return false
	}
	for i in 0 ..< c.resp_hdr_len {
		if eq_ci_ascii(c.resp_headers[i].name, name) {
			return true
		}
	}
	return false
}

@(private)
apply_resp_headers :: proc(c: ^Ctx($S), h: server.Response_Handle) {
	for i in 0 ..< c.resp_hdr_len {
		pair := c.resp_headers[i]
		_ = server.response_header(h, pair.name, pair.value)
	}
	c.resp_hdr_len = 0
}

@(private)
flush_body :: proc(c: ^Ctx($S), b: Body) {
	if c == nil {
		return
	}
	status := int(b.status)
	if status <= 0 {
		status = 200
	}
	h := c.raw_resp
	if !server.response_status(h, status) {
		return
	}
	has_location := ctx_has_header(c, "Location")
	has_content_type := ctx_has_header(c, "Content-Type")
	apply_resp_headers(c, h)
	if len(b.location) > 0 && !has_location {
		_ = server.response_header(h, "Location", b.location)
	}
	if len(b.content_type) > 0 && !has_content_type {
		_ = server.response_header(h, "Content-Type", b.content_type)
	}
	_ = server.response_end_with_body(h, b.data)
}

@(private)
flush_default_error :: proc(c: ^Ctx($S), e: Http_Error) {
	status := e.status
	if status == 0 {
		status = 500
	}
	msg := e.message
	if len(msg) == 0 {
		msg = "Error"
	}
	flush_body(c, Body{
		status = status,
		content_type = "text/plain; charset=utf-8",
		data = transmute([]u8)msg,
	})
}

@(private)
flush_streamed :: proc(c: ^Ctx($S)) {
	if c.stream_active {
		_ = server.response_end(c.raw_resp)
		c.stream_active = false
	} else if !c._stream_open {
		flush_body(c, Body{status = 204})
	}
}

// flush_outcome writes the final handler Res through the raw server writer.
flush_outcome :: proc(c: ^Ctx($S), r: Res) {
	if c == nil {
		return
	}
	if r == nil {
		if c.stream_active {
			_ = server.response_end(c.raw_resp)
			c.stream_active = false
		} else if !c._stream_open {
			flush_body(c, Body{status = 204})
		}
		return
	}
	switch v in r {
	case Body:
		flush_body(c, v)
	case Streamed:
		flush_streamed(c)
	case Http_Error:
		flush_default_error(c, v)
	}
}

// stream_begin starts a streamed response with status and optional media type.
stream_begin :: proc(c: ^Ctx($S), status: u16, content_type := "") -> bool {
	if c == nil || c.stream_active {
		return false
	}
	h := c.raw_resp
	if !server.response_status(h, int(status)) {
		return false
	}
	apply_resp_headers(c, h)
	if len(content_type) > 0 {
		if !server.response_header(h, "Content-Type", content_type) {
			return false
		}
	}
	c.stream_active = true
	c._stream_open = true
	return true
}

// write sends a chunk of a streamed response.
write :: proc(c: ^Ctx($S), data: []u8) -> (int, server.Response_Error) {
	if c == nil || !c.stream_active {
		return 0, .Invalid
	}
	return server.response_write(c.raw_resp, data)
}

// write_str sends a string chunk of a streamed response.
write_str :: proc(c: ^Ctx($S), s: string) -> (int, server.Response_Error) {
	return write(c, transmute([]u8)s)
}

// end finishes a streamed response.
end :: proc(c: ^Ctx($S)) -> bool {
	if c == nil || !c.stream_active {
		return false
	}
	ok := server.response_end(c.raw_resp)
	c.stream_active = false
	return ok
}
