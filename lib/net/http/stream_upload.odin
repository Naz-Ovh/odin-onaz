package http

// Constant-memory streaming request body uploads: request_stream, put_file and
// post_file. Bytes are read from an io.Reader into a fixed 64 KiB stack buffer
// and written straight to the connection, either with an exact Content-Length
// or as Transfer-Encoding: chunked when content_length is negative.

import "base:runtime"
import "core:io"
import "core:os"
import "core:strings"
import "core:time"
import "onaz:net/dial"

// UPLOAD_BUFFER_SIZE is the fixed stack transfer buffer used for uploads.
UPLOAD_BUFFER_SIZE :: 64 * 1024

// Upload_Progress_Proc observes an upload after each written chunk. total_bytes
// is the declared Content-Length or -1 for chunked uploads.
Upload_Progress_Proc :: #type proc(user_data: rawptr, bytes_sent: u64, total_bytes: i64)

// Stream_Options tunes a streaming request upload.
Stream_Options :: struct {
	options:       Options,
	content_type:  string,
	progress:      Upload_Progress_Proc,
	progress_data: rawptr,
}

stream_extras :: struct {
	content_type:    string,
	user_agent:      string,
	accept_encoding: bool,
}

write_stream_head :: proc(
	b: ^strings.Builder,
	parsed: Parsed_Url,
	method: Method,
	headers: []Header,
	extras: stream_extras,
	content_length: i64,
) {
	strings.write_string(b, method_string(method))
	strings.write_byte(b, ' ')
	strings.write_string(b, parsed.path)
	if parsed.has_query {
		strings.write_byte(b, '?')
		strings.write_string(b, parsed.query)
	}
	strings.write_string(b, " HTTP/1.1\r\nHost: ")
	strings.write_string(b, parsed.host_header)
	if parsed.explicit_port {
		strings.write_byte(b, ':')
		write_u64_to_builder(b, parsed.port)
	}
	strings.write_string(b, "\r\n")
	for header in headers {
		strings.write_string(b, header.name)
		strings.write_string(b, ": ")
		strings.write_string(b, header.value)
		strings.write_string(b, "\r\n")
	}
	if len(extras.content_type) > 0 {
		strings.write_string(b, "Content-Type: ")
		strings.write_string(b, extras.content_type)
		strings.write_string(b, "\r\n")
	}
	if len(extras.user_agent) > 0 {
		strings.write_string(b, "User-Agent: ")
		strings.write_string(b, extras.user_agent)
		strings.write_string(b, "\r\n")
	}
	if extras.accept_encoding {
		strings.write_string(b, "Accept-Encoding: gzip, deflate\r\n")
	}
	if content_length >= 0 {
		strings.write_string(b, "Content-Length: ")
		write_u64_to_builder(b, u64(content_length))
		strings.write_string(b, "\r\n")
	} else {
		strings.write_string(b, "Transfer-Encoding: chunked\r\n")
	}
	strings.write_string(b, "Connection: Keep-Alive\r\n\r\n")
}

plan_stream_extras :: proc(
	headers: []Header,
	opts: Stream_Options,
	settings: request_settings,
) -> (extras: stream_extras, err: Error) {
	if len(opts.content_type) > 0 && !has_header(headers, "Content-Type") {
		if !header_field_valid(Header{name = "Content-Type", value = opts.content_type}) {
			return {}, Http_Error.Bad_Header
		}
		extras.content_type = opts.content_type
	}
	if !has_header(headers, "User-Agent") {
		if !header_field_valid(Header{name = "User-Agent", value = settings.user_agent}) {
			return {}, Http_Error.Bad_Header
		}
		extras.user_agent = settings.user_agent
	}
	if settings.decode && !has_header(headers, "Accept-Encoding") {
		extras.accept_encoding = true
	}
	return extras, nil
}

// prepare_stream_head validates caller headers, augments auth/cookies and
// builds the request head; the returned string is owned with allocator.
prepare_stream_head :: proc(
	parsed: Parsed_Url,
	url: string,
	method: Method,
	opts: Stream_Options,
	settings: request_settings,
	content_length: i64,
	now_unix: i64,
	allocator: runtime.Allocator,
) -> (head: string, err: Error) {
	for header in opts.options.headers {
		if is_forbidden_request_header(header.name) ||
		   eq_ignore_case(header.name, "Transfer-Encoding") ||
		   !header_field_valid(header) {
			return "", Http_Error.Bad_Header
		}
	}
	aug, added_auth, added_cookie, aerr := augment_request_headers(
		opts.options.headers,
		url,
		settings.basic_auth,
		settings.cookies,
		now_unix,
		allocator,
	)
	if aerr != nil {
		return "", aerr
	}
	defer if len(added_auth) > 0 {
		runtime.delete(added_auth, allocator)
	}
	defer if len(added_cookie) > 0 {
		runtime.delete(added_cookie, allocator)
	}
	defer if len(added_auth) > 0 || len(added_cookie) > 0 {
		runtime.delete(aug, allocator)
	}
	extras, eerr := plan_stream_extras(aug, opts, settings)
	if eerr != nil {
		return "", eerr
	}
	b := strings.builder_make(allocator)
	write_stream_head(&b, parsed, method, aug, extras, content_length)
	return strings.to_string(b), nil
}

open_upload_connection :: proc(
	url: string,
	settings: request_settings,
	pool: ^Pool,
	allocator: runtime.Allocator,
) -> (conn: ^Conn, err: Error) {
	dial_options := Dial_Options{
		connect_timeout = settings.timeout,
		read_timeout    = settings.timeout,
		write_timeout   = settings.timeout,
		tls_root_store  = settings.tls_root_store,
		proxy           = settings.proxy,
		cancel          = settings.cancel,
	}
	if pool != nil {
		checked, _, cerr := pool_checkout_ex(pool, url, dial_options, allocator, true)
		if cerr != nil {
			return nil, cerr
		}
		return checked, nil
	}
	new_conn, merr := new(Conn, allocator)
	if merr != nil {
		return nil, merr
	}
	if derr := dial_with_options(new_conn, url, dial_options, allocator); derr != nil {
		free(new_conn, allocator)
		return nil, derr
	}
	return new_conn, nil
}

abort_upload_connection :: proc(conn: ^Conn, pool: ^Pool, allocator: runtime.Allocator) {
	if conn == nil {
		return
	}
	conn.broken = true
	conn.reusable = false
	if pool != nil {
		pool_checkin(pool, conn)
	} else {
		close(conn)
		free(conn, allocator)
	}
}

write_chunk_size_line :: proc(conn: ^Conn, size: u64) -> Error {
	digits := "0123456789abcdef"
	rev: [16]u8
	n := 0
	v := size
	for v > 0 {
		rev[n] = digits[v % 16]
		n += 1
		v /= 16
	}
	line: [20]u8
	at := 0
	for i := n - 1; i >= 0; i -= 1 {
		line[at] = rev[i]
		at += 1
	}
	line[at] = '\r'
	at += 1
	line[at] = '\n'
	at += 1
	line_slice := ([^]u8)(rawptr(&line[0]))[:at]
	return write_all(conn, line_slice)
}

map_reader_error :: proc "contextless" (err: io.Error, remaining: u64) -> Error {
	if err == .EOF {
		if remaining > 0 {
			return Http_Error.Unexpected_Eof
		}
		return nil
	}
	return Http_Error.Bad_State
}

stream_body_length :: proc(
	conn: ^Conn,
	reader: io.Reader,
	total: u64,
	progress: Upload_Progress_Proc,
	progress_data: rawptr,
	cancel: ^dial.Cancel_Token,
) -> Error {
	buf: [UPLOAD_BUFFER_SIZE]u8
	buf_slice := ([^]u8)(rawptr(&buf[0]))[:UPLOAD_BUFFER_SIZE]
	remaining := total
	sent: u64
	stalled := 0
	for remaining > 0 {
		if dial.cancel_token_is_cancelled(cancel) {
			return Http_Error.Cancelled
		}
		want := int(min(u64(UPLOAD_BUFFER_SIZE), remaining))
		n, rerr := io.read(reader, buf_slice[:want])
		if n < 0 || n > want {
			return Http_Error.Bad_State
		}
		if n > 0 {
			if werr := write_all(conn, buf_slice[:n]); werr != nil {
				return werr
			}
			remaining -= u64(n)
			sent += u64(n)
			if progress != nil {
				progress(progress_data, sent, i64(total))
			}
			stalled = 0
		} else if rerr == nil {
			stalled += 1
			if stalled > 100 {
				return Http_Error.Bad_State
			}
		}
		if rerr != nil {
			if merr := map_reader_error(rerr, remaining); merr != nil {
				return merr
			}
			if remaining == 0 {
				break
			}
		}
	}
	return nil
}

stream_body_chunked :: proc(
	conn: ^Conn,
	reader: io.Reader,
	progress: Upload_Progress_Proc,
	progress_data: rawptr,
	cancel: ^dial.Cancel_Token,
) -> Error {
	buf: [UPLOAD_BUFFER_SIZE]u8
	buf_slice := ([^]u8)(rawptr(&buf[0]))[:UPLOAD_BUFFER_SIZE]
	sent: u64
	stalled := 0
	for {
		if dial.cancel_token_is_cancelled(cancel) {
			return Http_Error.Cancelled
		}
		n, rerr := io.read(reader, buf_slice[:])
		if n < 0 || n > UPLOAD_BUFFER_SIZE {
			return Http_Error.Bad_State
		}
		if n > 0 {
			if werr := write_chunk_size_line(conn, u64(n)); werr != nil {
				return werr
			}
			if werr := write_all(conn, buf_slice[:n]); werr != nil {
				return werr
			}
			crlf: [2]u8 = {'\r', '\n'}
			crlf_slice := ([^]u8)(rawptr(&crlf[0]))[:2]
			if werr := write_all(conn, crlf_slice); werr != nil {
				return werr
			}
			sent += u64(n)
			if progress != nil {
				progress(progress_data, sent, -1)
			}
			stalled = 0
		} else if rerr == nil {
			stalled += 1
			if stalled > 100 {
				return Http_Error.Bad_State
			}
		}
		if rerr != nil {
			if rerr == .EOF {
				break
			}
			return Http_Error.Bad_State
		}
	}
	end_chunk: [5]u8 = {'0', '\r', '\n', '\r', '\n'}
	end_slice := ([^]u8)(rawptr(&end_chunk[0]))[:5]
	return write_all(conn, end_slice)
}

finish_stream_result :: proc(
	conn: ^Conn,
	resp: Response,
	url: string,
	opts: Stream_Options,
	settings: request_settings,
	now_unix: i64,
	allocator: runtime.Allocator,
) -> (res: Result, err: Error) {
	if settings.cookies != nil {
		if serr := cookie_jar_store_response(settings.cookies, resp.headers, url, now_unix); serr != nil {
			free_response(resp, allocator)
			return {}, serr
		}
	}
	final_url, ferr := strings.clone(url, allocator)
	if ferr != nil {
		free_response(resp, allocator)
		return {}, ferr
	}
	body := Body{
		conn           = conn,
		pool           = opts.options.pool,
		allocator      = allocator,
		max_body_bytes = settings.max_body_bytes,
	}
	return Result{
		status           = resp.status,
		headers          = resp.headers,
		body             = body,
		final_url        = final_url,
		reason           = resp.reason,
		content_length   = resp.content_length,
		content_encoding = resp.content_encoding,
		allocator        = allocator,
		owned_storage    = resp.owned_storage,
	}, nil
}

// request_stream sends one HTTP request whose body streams from reader with
// constant memory. content_length >= 0 emits Content-Length and fails with
// Unexpected_Eof if the reader ends early; content_length < 0 emits chunked
// framing and finishes with the zero chunk. Redirects are not followed.
@(require_results)
request_stream :: proc(
	method: Method,
	url: string,
	reader: io.Reader,
	content_length: i64,
	opts := Stream_Options{},
	allocator := context.allocator,
) -> (res: Result, err: Error) {
	if reader.procedure == nil {
		return {}, Http_Error.Bad_State
	}
	parsed, perr := parse_url(url)
	if perr != nil {
		return {}, perr
	}
	settings := resolve_options(opts.options)
	now_unix := settings.now_unix
	if now_unix == 0 {
		now_unix = time.time_to_unix(time.now())
	}
	head, herr := prepare_stream_head(
		parsed,
		url,
		method,
		opts,
		settings,
		content_length,
		now_unix,
		allocator,
	)
	if herr != nil {
		return {}, herr
	}
	defer runtime.delete(head, allocator)
	if dial.cancel_token_is_cancelled(settings.cancel) {
		return {}, Http_Error.Cancelled
	}
	conn, cerr := open_upload_connection(url, settings, opts.options.pool, allocator)
	if cerr != nil {
		return {}, cerr
	}
	attached := false
	defer if !attached {
		abort_upload_connection(conn, opts.options.pool, allocator)
	}
	conn.last_method = method
	conn.framing = .None
	conn.reusable = false
	conn.want_decode = settings.decode
	conn.max_decoded = max(u64)
	conn.decode_kind = .Identity
	conn.decode_done = false
	conn.received_input = false
	if werr := write_all(conn, transmute([]byte)head); werr != nil {
		return {}, werr
	}
	body_err: Error
	if content_length >= 0 {
		body_err = stream_body_length(
			conn,
			reader,
			u64(content_length),
			opts.progress,
			opts.progress_data,
			settings.cancel,
		)
	} else {
		body_err = stream_body_chunked(conn, reader, opts.progress, opts.progress_data, settings.cancel)
	}
	if body_err != nil {
		return {}, body_err
	}
	resp, rerr := read_head(conn, allocator)
	if rerr != nil {
		return {}, rerr
	}
	finished, ferr := finish_stream_result(conn, resp, url, opts, settings, now_unix, allocator)
	if ferr != nil {
		return {}, ferr
	}
	attached = true
	return finished, nil
}

map_os_error :: proc(oerr: os.Error) -> Error {
	if oerr == nil {
		return nil
	}
	#partial switch e in oerr {
	case runtime.Allocator_Error:
		return e
	case io.Error:
		if e == .EOF {
			return Http_Error.Unexpected_Eof
		}
	}
	return Http_Error.Bad_State
}

file_request_stream :: proc(
	method: Method,
	url: string,
	path: string,
	opts: Stream_Options,
	allocator: runtime.Allocator,
) -> (Result, Error) {
	file, oerr := os.open(path)
	if oerr != nil {
		return {}, map_os_error(oerr)
	}
	defer os.close(file)
	size, serr := os.file_size(file)
	if serr != nil {
		return {}, map_os_error(serr)
	}
	if size < 0 {
		return {}, Http_Error.Bad_State
	}
	return request_stream(method, url, os.to_reader(file), size, opts, allocator)
}

// put_file streams path to url as a PUT with its exact Content-Length.
@(require_results)
put_file :: proc(
	url: string,
	path: string,
	opts := Stream_Options{},
	allocator := context.allocator,
) -> (res: Result, err: Error) {
	return file_request_stream(.PUT, url, path, opts, allocator)
}

// post_file streams path to url as a POST with its exact Content-Length.
@(require_results)
post_file :: proc(
	url: string,
	path: string,
	opts := Stream_Options{},
	allocator := context.allocator,
) -> (res: Result, err: Error) {
	return file_request_stream(.POST, url, path, opts, allocator)
}
