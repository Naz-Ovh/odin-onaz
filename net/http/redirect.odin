package http

// Internal redirect machinery for the high-level request layer: hop planning,
// header filtering, body draining and final bounded body reads. The public
// entry point is request in client.odin.

import "base:runtime"

DEFAULT_MAX_REDIRECTS :: 10
DEFAULT_MAX_REDIRECT_BODY_BYTES :: 16 * 1024 * 1024
REDIRECT_DRAIN_MAX :: 1024 * 1024

is_redirect_status :: proc "contextless" (status: u16) -> bool {
	switch status {
	case 301, 302, 303, 307, 308:
		return true
	case:
		return false
	}
}

// redirect_method_body maps a redirect status to the next method:
// 301/302/303 become a bodyless GET, 307/308 keep method and body.
// HEAD stays HEAD on the rewriting statuses (no body either way). QUERY
// keeps its method and body on 301/302/307/308; only 303 rewrites it to GET.
redirect_method_body :: proc "contextless" (status: u16, method: Method) -> (next: Method, drop_body: bool) {
	if status == 307 || status == 308 {
		return method, false
	}
	if method == .QUERY && (status == 301 || status == 302) {
		return method, false
	}
	if method == .HEAD {
		return .HEAD, true
	}
	return .GET, true
}

// redirect_downgrade_refused reports whether following from_url to
// to_url drops https to http without permission.
redirect_downgrade_refused :: proc(from_url: string, to_url: string, allow_downgrade: bool) -> bool {
	if allow_downgrade {
		return false
	}
	from_parsed, ferr := parse_url(from_url)
	if ferr != nil {
		return false
	}
	to_parsed, terr := parse_url(to_url)
	if terr != nil {
		return false
	}
	was_https := eq_ignore_case(from_parsed.scheme, "https")
	is_https := eq_ignore_case(to_parsed.scheme, "https")
	return was_https && !is_https
}

redirect_headers :: proc(headers: []Header, drop_body: bool, strip_auth: bool, allocator: runtime.Allocator) -> ([]Header, Error) {
	kept := 0
	for header in headers {
		if drop_body && (eq_ignore_case(header.name, "Content-Type") || eq_ignore_case(header.name, "Content-Length") || eq_ignore_case(header.name, "Transfer-Encoding")) {
			continue
		}
		if strip_auth && eq_ignore_case(header.name, "Authorization") {
			continue
		}
		kept += 1
	}
	if kept == 0 {
		return nil, nil
	}
	out, merr := make([]Header, kept, allocator)
	if merr != nil {
		return nil, merr
	}
	at := 0
	for header in headers {
		if drop_body && (eq_ignore_case(header.name, "Content-Type") || eq_ignore_case(header.name, "Content-Length") || eq_ignore_case(header.name, "Transfer-Encoding")) {
			continue
		}
		if strip_auth && eq_ignore_case(header.name, "Authorization") {
			continue
		}
		out[at] = header
		at += 1
	}
	return out, nil
}

drain_redirect_body :: proc(conn: ^Conn, cap_bytes: int, allocator: runtime.Allocator) -> bool {
	scratch, aerr := make([]u8, 8192, allocator)
	if aerr != nil {
		return false
	}
	defer runtime.delete(scratch, allocator)
	total := 0
	for {
		count, done, rerr := read_body(conn, scratch)
		if rerr != nil {
			return false
		}
		total += count
		if total > cap_bytes {
			return false
		}
		if done {
			return true
		}
		if count == 0 {
			return false
		}
	}
}

Redirect_Hop :: struct {
	url:         string,
	method:      Method,
	body:        []u8,
	headers:     []Header,
	same_origin: bool,
}

// plan_redirect_hop validates and resolves one redirect response
// into the next request. The hop url and any filtered headers are
// owned with allocator; on error nothing is retained.
plan_redirect_hop :: proc(current_url: string, resp: Response, current_method: Method, current_body: []u8, current_headers: []Header, allow_downgrade: bool, allocator: runtime.Allocator) -> (Redirect_Hop, Error) {
	next_url, nerr := resolve_location(current_url, header(resp, "Location"), allocator)
	if nerr != nil {
		return {}, nerr
	}
	parsed_next, perr := parse_url(next_url)
	if perr != nil || len(parsed_next.userinfo) > 0 {
		runtime.delete(next_url, allocator)
		return {}, Http_Error.Bad_Url
	}
	if redirect_downgrade_refused(current_url, next_url, allow_downgrade) {
		runtime.delete(next_url, allocator)
		return {}, Http_Error.Redirect_Downgrade
	}
	next_method, drop_body := redirect_method_body(resp.status, current_method)
	next_body := current_body
	if drop_body {
		next_body = nil
	}
	same_origin := false
	strip_auth := true
	parsed_current, cerr := parse_url(current_url)
	if cerr == nil {
		same_origin = parsed_current.scheme == parsed_next.scheme && parsed_current.host_header == parsed_next.host_header && parsed_current.port == parsed_next.port
		strip_auth = !same_origin
	}
	next_headers, herr := redirect_headers(current_headers, drop_body, strip_auth, allocator)
	if herr != nil {
		runtime.delete(next_url, allocator)
		return {}, herr
	}
	return Redirect_Hop{url = next_url, method = next_method, body = next_body, headers = next_headers, same_origin = same_origin}, nil
}

// grow_body_buffer doubles buf (starting at 8192, capped at limit)
// and releases the old block immediately after copying the filled
// prefix, so growth never keeps two full bodies alive.
@(require_results)
grow_body_buffer :: proc(buf: []u8, filled: int, limit: int, allocator: runtime.Allocator) -> ([]u8, Error) {
	old_cap := len(buf)
	new_cap := 8192
	if new_cap > limit {
		new_cap = limit
	}
	if old_cap > 0 {
		if old_cap > limit / 2 {
			new_cap = limit
		} else {
			new_cap = old_cap * 2
		}
	}
	if new_cap <= old_cap {
		return nil, Http_Error.Body_Too_Large
	}
	next, aerr := make([]u8, new_cap, allocator)
	if aerr != nil {
		return nil, aerr
	}
	if filled > 0 {
		copy(next, buf[:filled])
	}
	if buf != nil {
		runtime.delete(buf, allocator)
	}
	return next, nil
}

@(require_results)
read_body_exact_length :: proc(conn: ^Conn, total: u64, allocator: runtime.Allocator) -> ([]u8, Error) {
	if total > u64(max(int)) {
		return nil, Http_Error.Body_Too_Large
	}
	if total == 0 {
		return make([]u8, 0, allocator), nil
	}
	body, aerr := make([]u8, int(total), allocator)
	if aerr != nil {
		return nil, aerr
	}
	filled := 0
	for filled < len(body) {
		count, done, berr := read_body(conn, body[filled:])
		if berr != nil {
			runtime.delete(body, allocator)
			return nil, berr
		}
		filled += count
		if done {
			if filled < len(body) {
				runtime.delete(body, allocator)
				return nil, Http_Error.Unexpected_Eof
			}
			break
		}
		if count == 0 {
			runtime.delete(body, allocator)
			return nil, Http_Error.Unexpected_Eof
		}
	}
	return body, nil
}

// read_final_body reads conn's whole body under cap_body bytes.
// Plain bodies with a known Content-Length are allocated once at
// their final size and read straight into that buffer. Chunked or
// unknown-length (and decoded) bodies grow geometrically and shrink
// once at the end. The result is owned with allocator.
@(require_results)
read_final_body :: proc(conn: ^Conn, resp: Response, cap_body: int, effective_decode: bool, allocator: runtime.Allocator) -> ([]u8, Error) {
	if !effective_decode {
		if content_length, has_length := resp.content_length.(u64); has_length && content_length > u64(cap_body) {
			return nil, Http_Error.Body_Too_Large
		}
	}
	raw := !(conn.want_decode && conn.decode_kind != .Identity)
	if raw && conn.framing == .Length && conn.remaining <= u64(cap_body) {
		return read_body_exact_length(conn, conn.remaining, allocator)
	}
	buf: []u8 = nil
	filled := 0
	for {
		if filled == len(buf) {
			if len(buf) >= cap_body {
				if buf != nil {
					runtime.delete(buf, allocator)
				}
				return nil, Http_Error.Body_Too_Large
			}
			next, gerr := grow_body_buffer(buf, filled, cap_body, allocator)
			if gerr != nil {
				if buf != nil {
					runtime.delete(buf, allocator)
				}
				return nil, gerr
			}
			buf = next
		}
		count, done, berr := read_body(conn, buf[filled:])
		if berr != nil {
			if buf != nil {
				runtime.delete(buf, allocator)
			}
			return nil, berr
		}
		if count > 0 {
			filled += count
		}
		if done {
			break
		}
		if count == 0 {
			if buf != nil {
				runtime.delete(buf, allocator)
			}
			return nil, Http_Error.Unexpected_Eof
		}
	}
	if filled == 0 {
		if buf != nil {
			runtime.delete(buf, allocator)
		}
		return make([]u8, 0, allocator), nil
	}
	out, oerr := make([]u8, filled, allocator)
	if oerr != nil {
		if buf != nil {
			runtime.delete(buf, allocator)
		}
		return nil, oerr
	}
	copy(out, buf[:filled])
	runtime.delete(buf, allocator)
	return out, nil
}

// hop_send_headers copies headers plus the jar's Cookie header
// for url when no Cookie header is present. added owns its string
// ("" when nothing was added and out is headers unchanged).
hop_send_headers :: proc(headers: []Header, url: string, jar: ^Cookie_Jar, now_unix: i64, allocator: runtime.Allocator) -> (out: []Header, added: string, err: Error) {
	if jar == nil || has_header(headers, "Cookie") {
		return headers, "", nil
	}
	value, cerr := cookie_jar_cookie_header(jar, url, now_unix, allocator)
	if cerr != nil {
		return nil, "", cerr
	}
	if len(value) == 0 {
		return headers, "", nil
	}
	merged, merr := make([]Header, len(headers) + 1, allocator)
	if merr != nil {
		runtime.delete(value, allocator)
		return nil, "", merr
	}
	copy(merged, headers)
	merged[len(headers)] = Header{name = "Cookie", value = value}
	return merged, value, nil
}

// initial_auth_headers bakes the generated Authorization header
// (explicit creds, else the initial URL userinfo) into a copy of
// headers when the caller supplied none. value owns its string.
initial_auth_headers :: proc(headers: []Header, url: string, creds: Basic_Credentials, allocator: runtime.Allocator) -> (out: []Header, value: string, err: Error) {
	if has_header(headers, "Authorization") {
		return headers, "", nil
	}
	auth_creds := creds
	url_creds: Basic_Credentials
	if !auth_creds.set {
		extracted, cerr := basic_credentials_from_url(url, allocator)
		if cerr != nil {
			return nil, "", cerr
		}
		if !extracted.set {
			return headers, "", nil
		}
		auth_creds = extracted
		url_creds = extracted
	}
	auth_value, verr := basic_auth_header_value(auth_creds, allocator)
	if url_creds.set {
		free_basic_credentials(url_creds, allocator)
	}
	if verr != nil {
		return nil, "", verr
	}
	merged, merr := make([]Header, len(headers) + 1, allocator)
	if merr != nil {
		runtime.delete(auth_value, allocator)
		return nil, "", merr
	}
	copy(merged, headers)
	merged[len(headers)] = Header{name = "Authorization", value = auth_value}
	return merged, auth_value, nil
}

// dial_and_send dials conn_slot when empty (or checks one out of
// pool when non-nil), sends send_req and reads the response head.
dial_and_send :: proc(
	conn_slot: ^^Conn,
	url: string,
	method: Method,
	body: []u8,
	headers: []Header,
	range_header: Maybe(Byte_Range),
	decode: bool,
	max_decoded: u64,
	dial_options: Dial_Options,
	pool: ^Pool,
	allocator: runtime.Allocator,
	allow_pool_reuse: bool,
) -> (resp: Response, reused: bool, err: Error) {
	conn := conn_slot^
	if conn == nil && pool != nil {
		checked, was_reused, cerr := pool_checkout_ex(pool, url, dial_options, allocator, allow_pool_reuse)
		if cerr != nil {
			return {}, false, cerr
		}
		conn = checked
		reused = was_reused
		conn_slot^ = checked
	}
	if conn == nil {
		new_conn, merr := new(Conn, allocator)
		if merr != nil {
			return {}, false, merr
		}
		conn = new_conn
		conn_slot^ = new_conn
		if derr := dial_with_options(conn, url, dial_options, allocator); derr != nil {
			return {}, false, derr
		}
	}
	send_req := Request{
		method                  = method,
		url                     = url,
		headers                 = headers,
		range                   = range_header,
		body                    = body,
		decode_content_encoding = decode,
		max_decoded_bytes       = max_decoded,
	}
	if serr := send(conn, send_req); serr != nil {
		return {}, reused, serr
	}
	response, rerr := read_head(conn, allocator)
	if rerr != nil {
		return {}, reused, rerr
	}
	return response, reused, nil
}
