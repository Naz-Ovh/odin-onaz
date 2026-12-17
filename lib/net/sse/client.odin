package sse

// Thin blocking SSE driver over onaz:net/http: injects the SSE request
// headers, validates the response status and media type, and feeds streaming
// body chunks into the sans-I/O Parser.

import "base:runtime"
import "onaz:net/http"

// Client_Options tunes connect. The zero method is .GET because http.Method's
// zero value is .GET. body is borrowed for the duration of connect. The caller
// controls method, body, headers and timeout through http_options, and headers
// supplied there are never duplicated by the injected SSE headers.
Client_Options :: struct {
	method:                  http.Method,
	body:                    []u8,
	http_options:            http.Options,
	limits:                  Limits,
	last_event_id:           string,
	accept_any_content_type: bool,
}

// Stream is one open SSE response. The zero value is a valid empty stream;
// connect initializes it and stream_close releases it.
Stream :: struct {
	res:       http.Result,
	parser:    Parser,
	status:    u16,
	http_err:  http.Error,
	allocator: runtime.Allocator,
	closed:    bool,
}

@(private)
map_http_error :: proc(err: http.Error) -> Error {
	if err == nil {
		return .None
	}
	#partial switch e in err {
	case runtime.Allocator_Error:
		return .Out_Of_Memory
	case:
		return .Http_Error
	}
}

@(private)
trim_http_ows :: proc(text: string) -> string {
	start := 0
	end := len(text)
	for start < end && (text[start] == ' ' || text[start] == '\t') {
		start += 1
	}
	for end > start && (text[end - 1] == ' ' || text[end - 1] == '\t') {
		end -= 1
	}
	return text[start:end]
}

@(private)
valid_event_stream_content_type :: proc(headers: []http.Header) -> bool {
	for header in headers {
		if !http.eq_ignore_case(header.name, "Content-Type") {
			continue
		}
		value := trim_http_ows(header.value)
		for i in 0 ..< len(value) {
			if value[i] == ';' {
				value = trim_http_ows(value[:i])
				break
			}
		}
		return http.eq_ignore_case(value, CONTENT_TYPE)
	}
	return false
}

// connect performs one SSE request and returns a ready Stream. It injects
// Accept: text/event-stream, Cache-Control: no-cache and, when last_event_id
// is non-empty, Last-Event-ID unless http_options.headers already supplies a
// header with the same name (case-insensitive). Any non-2xx status fails with
// .Bad_Status; a non-text/event-stream response fails with
// .Invalid_Content_Type unless accept_any_content_type is set. Error paths
// destroy the HTTP result before returning.
@(require_results)
connect :: proc(url: string, opts := Client_Options{}, allocator := context.allocator) -> (s: Stream, err: Error) {
	if len(url) == 0 {
		return {}, .Invalid_Argument
	}
	alloc := allocator
	if alloc.procedure == nil {
		alloc = context.allocator
	}
	user_headers := opts.http_options.headers
	extra := 0
	if !http.has_header(user_headers, "Accept") {
		extra += 1
	}
	if !http.has_header(user_headers, "Cache-Control") {
		extra += 1
	}
	if len(opts.last_event_id) > 0 && !http.has_header(user_headers, "Last-Event-ID") {
		extra += 1
	}
	headers := user_headers
	merged: []http.Header
	if extra > 0 {
		built, merr := make([]http.Header, len(user_headers) + extra, alloc)
		if merr != nil {
			return {}, .Out_Of_Memory
		}
		copy(built, user_headers)
		at := len(user_headers)
		if !http.has_header(user_headers, "Accept") {
			built[at] = http.Header{name = "Accept", value = CONTENT_TYPE}
			at += 1
		}
		if !http.has_header(user_headers, "Cache-Control") {
			built[at] = http.Header{name = "Cache-Control", value = "no-cache"}
			at += 1
		}
		if len(opts.last_event_id) > 0 && !http.has_header(user_headers, "Last-Event-ID") {
			built[at] = http.Header{name = "Last-Event-ID", value = opts.last_event_id}
			at += 1
		}
		merged = built
		headers = built
	}
	defer if merged != nil {
		runtime.delete(merged, alloc)
	}
	http_options := opts.http_options
	http_options.headers = headers
	res, herr := http.request(opts.method, url, opts.body, http_options, alloc)
	if herr != nil {
		s.allocator = alloc
		s.http_err = herr
		return s, map_http_error(herr)
	}
	status := res.status
	bad_status := status < 200 || status >= 300
	bad_type := !opts.accept_any_content_type && !valid_event_stream_content_type(res.headers)
	if bad_status || bad_type {
		http.result_destroy(&res)
		s.status = status
		s.allocator = alloc
		if bad_status {
			return s, .Bad_Status
		}
		return s, .Invalid_Content_Type
	}
	parser_init(&s.parser, opts.limits, alloc)
	if len(opts.last_event_id) > 0 {
		if perr := parser_seed_last_event_id(&s.parser, opts.last_event_id); perr != .None {
			parser_destroy(&s.parser)
			http.result_destroy(&res)
			return Stream{status = status, allocator = alloc}, perr
		}
	}
	s.res = res
	s.status = status
	s.http_err = nil
	s.allocator = alloc
	return s, .None
}

// stream_next yields the next complete event, reading more body chunks from
// the response as needed. Clean end of stream returns (false, .Eof); transport
// failures return (false, .Http_Error) and store the underlying error in
// s.http_err. out borrows Stream/parser storage until the next stream_next or
// stream_close call.
@(require_results)
stream_next :: proc(s: ^Stream, out: ^Event) -> (ok: bool, err: Error) {
	if s == nil || out == nil {
		return false, .Invalid_Argument
	}
	if s.closed {
		return false, .Closed
	}
	out^ = {}
	for {
		got, perr := parser_next(&s.parser, out)
		if got {
			return true, .None
		}
		if perr != .None {
			return false, perr
		}
		chunk, has_chunk := http.body_next(&s.res)
		if has_chunk {
			ferr := parser_feed(&s.parser, chunk)
			if ferr != .None {
				// parser remembers the fatal error and still yields events
				// queued before it, so loop to drain them first.
				continue
			}
			continue
		}
		if s.res.body.err != nil {
			s.http_err = s.res.body.err
			return false, map_http_error(s.http_err)
		}
		if ferr := parser_finish(&s.parser); ferr != .None {
			return false, ferr
		}
	}
}

// stream_last_event_id returns the committed last event ID, seeded from
// Client_Options.last_event_id when supplied.
stream_last_event_id :: proc(s: ^Stream) -> string {
	if s == nil {
		return ""
	}
	return parser_last_event_id(&s.parser)
}

// stream_retry_ms returns the most recent valid retry value seen on the stream.
stream_retry_ms :: proc(s: ^Stream) -> (i64, bool) {
	if s == nil {
		return 0, false
	}
	return parser_retry_ms(&s.parser)
}

// stream_close releases the HTTP response/body and parser storage and leaves
// s in a closed state. It is idempotent and safe on nil or a zero Stream.
stream_close :: proc(s: ^Stream) {
	if s == nil {
		return
	}
	http.result_destroy(&s.res)
	parser_destroy(&s.parser)
	s^ = Stream{closed = true}
}
