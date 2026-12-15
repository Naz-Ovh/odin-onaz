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
// HEAD stays HEAD on the rewriting statuses (no body either way).
redirect_method_body :: proc "contextless" (status: u16, method: Method) -> (next: Method, drop_body: bool) {
	switch status {
	case 307, 308:
		return method, false
	case:
		if method == .HEAD {
			return .HEAD, true
		}
		return .GET, true
	}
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

drain_redirect_body :: proc(conn: ^Conn, cap_bytes: int) -> bool {
	scratch := make([]u8, 8192, context.temp_allocator)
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
		delete(next_url, allocator)
		return {}, Http_Error.Bad_Url
	}
	if redirect_downgrade_refused(current_url, next_url, allow_downgrade) {
		delete(next_url, allocator)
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
		delete(next_url, allocator)
		return {}, herr
	}
	return Redirect_Hop{url = next_url, method = next_method, body = next_body, headers = next_headers, same_origin = same_origin}, nil
}

// read_final_body reads conn's whole body under cap_body bytes.
// Plain bodies are pre-checked against Content-Length; decoded
// bodies are bounded by the accumulation cap (and read_body's own
// decoded cap). The result is owned with allocator.
read_final_body :: proc(conn: ^Conn, resp: Response, cap_body: int, effective_decode: bool, allocator: runtime.Allocator) -> ([]u8, Error) {
	if !effective_decode {
		if content_length, has_length := resp.content_length.(u64); has_length && content_length > u64(cap_body) {
			return nil, Http_Error.Body_Too_Large
		}
	}
	dyn_body := make([dynamic]u8, 0, 8192, allocator)
	buf := make([]u8, 8192, allocator)
	defer delete(buf, allocator)
	for {
		count, done, berr := read_body(conn, buf)
		if berr != nil {
			delete(dyn_body)
			return nil, berr
		}
		if count > 0 {
			if count > cap_body - len(dyn_body) {
				delete(dyn_body)
				return nil, Http_Error.Body_Too_Large
			}
			for i in 0 ..< count {
				if _, aerr := append(&dyn_body, buf[i]); aerr != nil {
					delete(dyn_body)
					return nil, aerr
				}
			}
		}
		if done {
			break
		}
		if count == 0 {
			delete(dyn_body)
			return nil, Http_Error.Unexpected_Eof
		}
	}
	exact := make([]u8, len(dyn_body), allocator)
	copy(exact, dyn_body[:])
	delete(dyn_body)
	return exact, nil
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
		delete(value, allocator)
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
		delete(auth_value, allocator)
		return nil, "", merr
	}
	copy(merged, headers)
	merged[len(headers)] = Header{name = "Authorization", value = auth_value}
	return merged, auth_value, nil
}

// dial_and_send dials conn_slot when empty (or checks one out of
// pool when non-nil), sends send_req and reads the response head.
dial_and_send :: proc(conn_slot: ^^Conn, url: string, method: Method, body: []u8, headers: []Header, decode: bool, max_decoded: u64, dial_options: Dial_Options, pool: ^Pool, allocator: runtime.Allocator) -> (Response, Error) {
	conn := conn_slot^
	if conn == nil && pool != nil {
		checked, cerr := pool_checkout(pool, url, dial_options, allocator)
		if cerr != nil {
			return {}, cerr
		}
		conn = checked
		conn_slot^ = checked
	}
	if conn == nil {
		new_conn, merr := new(Conn, allocator)
		if merr != nil {
			return {}, merr
		}
		conn = new_conn
		conn_slot^ = new_conn
		if derr := dial_with_options(conn, url, dial_options, allocator); derr != nil {
			return {}, derr
		}
	}
	send_req := Request{method = method, url = url, headers = headers, body = body, decode_content_encoding = decode, max_decoded_bytes = max_decoded}
	if serr := send(conn, send_req); serr != nil {
		return {}, serr
	}
	return read_head(conn, allocator)
}
