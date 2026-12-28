package ono

import "base:intrinsics"
import session_core "onaz:ono/middleware/session"
import ono_request "onaz:ono/request"
import njson "onaz:encoding/njson"
import pb "onaz:encoding/protobuf"
import server "onaz:net/http/server"
// PROTO_CONTENT_TYPE is the Content-Type of proto and proto_raw answers.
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

append_digits :: ono_request.append_digits

// set_cookie appends one Set-Cookie response header for ck. Empty attributes are left out.
// Fails: false for a nil request, an empty name, or when the arena has no memory.
// Memory: the header is built in the request arena; ck itself is not kept.
// See: Cookie, cookie
set_cookie :: ono_request.set_cookie

// json marshals value as JSON in the request arena and answers with it.
// Fails: 500 when the value cannot be encoded as JSON.
// Memory: the JSON bytes live in the request arena until the answer is sent.
// Use: return ono.json(c, 200, value)
// See: json_raw, text, proto
json :: proc(c: ^Ctx($S), status: u16, value: any) -> Res {
	data, merr := njson.marshal(value, json_marshal_opts(c, value.id), c.arena)
	if merr != .None {
		return Http_Error{status = 500, message = "json encode error"}
	}
	return Body{status = status, content_type = "application/json", data = data}
}

// json_raw answers with already-encoded JSON text. It does not copy or check it.
// Memory: raw is not copied; it must live until the answer is sent. Use arena text to be safe.
// See: json, bytes
json_raw :: proc(status: u16, raw: string) -> Res {
	return Body{status = status, content_type = "application/json", data = transmute([]u8)raw}
}

// proto marshals value as a protobuf3 message in the request arena and answers with it.
// Fails: 500 for a nil context or a value that cannot be encoded.
// Memory: the wire bytes live in the request arena until the answer is sent.
// See: proto_raw, bind_proto, json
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

// proto_raw answers with pre-encoded protobuf wire bytes. It does not copy them.
// Memory: raw is not copied; it must live until the answer is sent.
// See: proto, bind_proto
proto_raw :: proc(status: u16, raw: []u8) -> Res {
	return Body{status = status, content_type = PROTO_CONTENT_TYPE, data = raw}
}

// text answers with s as text/plain; charset=utf-8. It does not copy s.
// Memory: s is not copied; it must live until the answer is sent.
// See: html, bytes, json_raw
text :: proc(status: u16, s: string) -> Res {
	return Body{status = status, content_type = "text/plain; charset=utf-8", data = transmute([]u8)s}
}

// html answers with s as text/html; charset=utf-8. It does not copy s.
// Memory: s is not copied; it must live until the answer is sent.
// See: text, render, bytes
html :: proc(status: u16, s: string) -> Res {
	return Body{status = status, content_type = "text/html; charset=utf-8", data = transmute([]u8)s}
}

// bytes answers with data and content_type. It does not copy data.
// Memory: data is not copied; it must live until the answer is sent.
// See: text, html, json_raw
bytes :: proc(status: u16, content_type: string, data: []u8) -> Res {
	return Body{status = status, content_type = content_type, data = data}
}

// empty answers with status and no body, no Content-Type and no Content-Length of its own.
// See: text, redirect
empty :: proc(status: u16) -> Res {
	return Body{status = status}
}

// redirect answers with status and a Location header for location, and no body.
// Memory: location is not copied; it must live until the answer is sent.
// See: empty, url_for
redirect :: proc(status: u16, location: string) -> Res {
	return Body{status = status, location = location}
}

// err returns an Http_Error with status and msg. The error handler may change it.
// Status 0 becomes 500 and an empty msg becomes "Error" when no handler takes it.
// Memory: msg is not copied; it must live until the error handler has read it.
// See: guard, Http_Error
err :: proc(status: u16, msg: string) -> Res {
	return Http_Error{status = status, message = msg}
}

// streamed marks the answer as a stream started with stream_begin, sse_begin or live_open.
// Return it after starting the stream. With no open stream the answer is 204.
// See: stream_begin, sse_begin, live_open, write
streamed :: proc() -> Res {
	return Streamed{}
}

// next runs the rest of the chain (the next middleware, then the handler) and returns its Res. A nil context, or
// no chain left, returns nil. Code after next sees the chain answer only, not one the error handler makes later.
// Thread: call it in a middleware or handler, on the request loop. Use: res := ono.next(c)
// See: on_answer for the final answer, on_finish
next :: proc(c: ^Ctx($S)) -> Res {
	if c == nil {
		return nil
	}
	idx := c._cursor
	if idx >= len(c._chain) {
		return nil
	}
	c._cursor = idx + 1
	e := &c._chain[idx]
	r: Res
	if e.plain != nil {
		r = e.plain(c)
	} else {
		r = e.run(c, e.data)
	}
	c._cursor = idx
	return r
}

// apply_resp_note records if a header name is Location or Content-Type.
@(private)
apply_resp_note :: proc(name: string, has_location, has_content_type: ^bool) {
	switch len(name) {
	case len("Location"):
		has_location^ = has_location^ || eq_ci_ascii(name, "Location")
	case len("Content-Type"):
		has_content_type^ = has_content_type^ || eq_ci_ascii(name, "Content-Type")
	}
}

// apply_resp_headers gives the headers to the engine and clears them. It tells if a Location or a
// Content-Type header was among them. A run of prepared headers goes in as one call.
@(private)
apply_resp_headers :: proc(r: ^Request, h: server.Response_Handle) -> (has_location, has_content_type: bool) {
	headers := resp_headers(r)
	batch: [16]server.Prepared_Header = ---
	i := 0
	for i < len(headers) {
		e := headers[i]
		if len(e.line) == 0 {
			_ = server.response_header(h, e.name, e.value)
			apply_resp_note(e.name, &has_location, &has_content_type)
			i += 1
			continue
		}
		n := 0
		for i < len(headers) && len(headers[i].line) > 0 && n < len(batch) {
			item := headers[i]
			batch[n] = server.Prepared_Header{line = item.line, name_len = len(item.name)}
			apply_resp_note(item.name, &has_location, &has_content_type)
			n += 1
			i += 1
		}
		if n == 1 {
			_ = server.response_header_prepared(h, batch[0])
		} else {
			_ = server.response_headers_prepared(h, batch[:n])
		}
	}
	r.resp_hdr_len = 0
	return
}

// content_type_clean tells whether s holds no CR, LF or NUL, in 8-byte words.
@(private)
content_type_clean :: proc(s: string) -> bool #no_bounds_check {
	// Bounds: the 8-byte load runs only when i + 8 <= len(s); the tail reads
	// s[i] only while i < len(s). The string outlives the call.
	has_zero :: #force_inline proc "contextless" (w: u64) -> bool {
		return (w - 0x0101_0101_0101_0101) & ~w & 0x8080_8080_8080_8080 != 0
	}
	bytes := transmute([]u8)s
	i := 0
	for i + 8 <= len(bytes) {
		w := intrinsics.unaligned_load((^u64)(uintptr(raw_data(bytes)) + uintptr(i)))
		if has_zero(w) || has_zero(w ~ 0x0d0d_0d0d_0d0d_0d0d) || has_zero(w ~ 0x0a0a_0a0a_0a0a_0a0a) {
			return false
		}
		i += 8
	}
	for ; i < len(bytes); i += 1 {
		c := bytes[i]
		if c == '\r' || c == '\n' || c == 0 {
			return false
		}
	}
	return true
}

@(private)
flush_body :: proc(r: ^Request, b: ^Body) -> u16 {
	status := int(b^.status)
	if status <= 0 {
		status = 200
	}
	h := r.raw_resp
	// No app headers and no Location: the answer is exactly the engine's
	// one-call response (status, Content-Type, end), in one lookup, with
	// the Content-Type checked here and not again in the engine. A bad
	// Content-Type keeps the general path, which drops that header only.
	if r.resp_hdr_len == 0 && len(b^.location) == 0 && content_type_clean(b^.content_type) {
		_ = server.response_send_checked(&r.raw_resp, status, b^.data, b^.content_type)
		return u16(status)
	}
	if !server.response_status(h, status) {
		return u16(status)
	}
	has_location, has_content_type := apply_resp_headers(r, h)
	if len(b^.location) > 0 && !has_location {
		_ = server.response_header(h, "Location", b^.location)
	}
	if len(b^.content_type) > 0 && !has_content_type {
		_ = server.response_header(h, "Content-Type", b^.content_type)
	}
	_ = server.response_end_with_body(h, b^.data)
	return u16(status)
}

// error_body makes the plain answer for an Http_Error that no error handler took.
@(private)
error_body :: proc(e: Http_Error) -> Body {
	status := e.status
	if status == 0 {
		status = 500
	}
	msg := e.message
	if len(msg) == 0 {
		msg = "Error"
	}
	return Body{status = status, content_type = "text/plain; charset=utf-8", data = transmute([]u8)msg}
}

// flush_stream_end ends a stream, or sends 204 when the handler answered nothing. It returns the status and
// the body bytes that on_finish reports.
@(private)
flush_stream_end :: proc(r: ^Request) -> (status: u16, bytes: int) {
	if r.stream_active {
		_ = server.response_end(r.raw_resp)
		r.stream_active = false
		return r._stream_state.status, r._stream_state.bytes
	}
	if r._stream_open {
		return r._stream_state.status, r._stream_state.bytes
	}
	empty_body := Body{status = 204}
	return flush_body(r, &empty_body), 0
}

// Internal: writes the final handler Res through the raw server writer, for on_finish counts.
flush_outcome :: proc(r: ^Request, res: Res) -> (status: u16, bytes: int) {
	local := res
	return flush_outcome_ptr(r, &local)
}

// flush_outcome_ptr is flush_outcome on the caller's own Res, so the
// dispatch path copies the handler result into no further struct. The
// variant checks read the tag through the pointer; no payload is copied.
@(private)
flush_outcome_ptr :: proc(r: ^Request, res: ^Res) -> (status: u16, bytes: int) {
	if r == nil {
		return 0, 0
	}
	// The tag checks read no payload. A variant payload lies at offset 0
	// of an Odin union, so the cast reaches it in place: res points at
	// the caller's Res, alive for the call, with Body's alignment.
	if _, is_body := res^.(Body); is_body {
		b := cast(^Body)res
		return flush_body(r, b), len(b^.data)
	}
	if _, is_error := res^.(Http_Error); is_error {
		b := error_body((cast(^Http_Error)res)^)
		return flush_body(r, &b), len(b.data)
	}
	if _, is_later := res^.(Later); is_later {
		b := error_body(Http_Error{status = 500, message = "deferred reply not prepared"})
		return flush_body(r, &b), len(b.data)
	}
	// nil and Streamed both end the stream (or answer 204 when none ran).
	return flush_stream_end(r)
}

// stream_begin starts a streamed answer with status and an optional Content-Type. The head is prepared here and
// goes out with the first write. Then write chunks and return streamed() (or end the stream in the handler).
// Fails: false for a nil request, a stream already active, a refused session save, or a bad engine call.
// Memory: content_type is sent with the head; it must live until then. Thread: request loop only.
// See: write, write_str, end, streamed, sse_begin, live_open
stream_begin :: proc(r: ^Request, status: u16, content_type := "") -> bool {
	if r == nil || r.stream_active {
		return false
	}
	if r._values != nil && !session_core.stream_begin(r) {
		return false
	}
	h := r.raw_resp
	if !server.response_status(h, int(status)) {
		return false
	}
	_, _ = apply_resp_headers(r, h)
	if len(content_type) > 0 {
		if !server.response_header(h, "Content-Type", content_type) {
			return false
		}
	}
	r.stream_active = true
	r._stream_open = true
	r._stream_state = Stream_State{status = status}
	return true
}

// stream_flush_head sends the head that stream_begin prepared to the client at once.
@(private)
stream_flush_head :: proc(r: ^Request) -> bool {
	if r == nil || !r.stream_active {
		return false
	}
	return server.response_flush_head(r.raw_resp)
}

// write sends one chunk of an open stream and returns the bytes taken and the error.
// Fails: (0, .Invalid) for a nil request or no open stream. Other errors come from the engine.
// Memory: data is sent before the call returns; it need not live on.
// Thread: request loop only. See: stream_begin, write_str, end
write :: proc(r: ^Request, data: []u8) -> (int, server.Response_Error) {
	if r == nil || !r.stream_active {
		return 0, .Invalid
	}
	n, werr := server.response_write(r.raw_resp, data)
	r._stream_state.bytes += n
	return n, werr
}

// write_str sends one string chunk of an open stream. It is write for a string.
// Fails: as write. Thread: request loop only. See: write, stream_begin, end
write_str :: proc(r: ^Request, s: string) -> (int, server.Response_Error) {
	return write(r, transmute([]u8)s)
}

// end finishes an open stream. After it, write fails.
// Fails: false for a nil request, no open stream, or when the engine refuses the end.
// Thread: request loop only. See: stream_begin, write, streamed
end :: proc(r: ^Request) -> bool {
	if r == nil || !r.stream_active {
		return false
	}
	ok := server.response_end(r.raw_resp)
	r.stream_active = false
	return ok
}
