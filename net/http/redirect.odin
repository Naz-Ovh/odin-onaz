package http

// Redirect following for one-shot requests. fetch_with_redirects
// dials (or reuses, when the previous response drained cleanly on
// the same origin) a fresh connection per origin hop, follows
// 301/302/303/307/308 responses that carry a Location, and returns
// the final response head together with its whole body, bounded by
// Redirect_Options.max_body_bytes. The caller owns both results
// (free_response for the head, delete for the body on the same
// allocator); on error both are released and zero returns.

import "base:runtime"
import "core:crypto/cert_store"
import "core:time"
import "onaz:net/dial"

DEFAULT_MAX_REDIRECTS :: 10
DEFAULT_MAX_REDIRECT_BODY_BYTES :: 16 * 1024 * 1024
REDIRECT_DRAIN_MAX :: 1024 * 1024

Redirect_Options :: struct {
	max_redirects:           int,
	allow_downgrade:         bool,
	max_body_bytes:          int,
	connect_timeout:         time.Duration,
	read_timeout:            time.Duration,
	write_timeout:           time.Duration,
	tls_root_store:          ^cert_store.Store,
	decode_content_encoding: bool,
	max_decoded_bytes:       u64,
	proxy:                   Proxy_Options,
	cancel:                  ^dial.Cancel_Token,
	// pool, when non-nil, supplies connections per hop via
	// pool_checkout/pool_checkin instead of fresh dials.
	pool:                    ^Pool,
	// cookies, when non-nil, receives every hop's Set-Cookie
	// headers and supplies each hop's Cookie header (matched
	// against that hop's URL at now_unix; 0 means current time).
	cookies:                 ^Cookie_Jar,
	now_unix:                i64,
	// basic_auth supplies explicit Basic credentials for the
	// first origin; when set is false, the initial URL's userinfo
	// is used instead. The generated Authorization header rides
	// the normal cross-origin stripping rules below.
	basic_auth:              Basic_Credentials,
}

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
		current_origin, _ := origin_of(parsed_current, context.temp_allocator)
		next_origin, _ := origin_of(parsed_next, context.temp_allocator)
		same_origin = current_origin == next_origin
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

redirect_bounds :: proc(options: Redirect_Options) -> (limit: int, follow: bool, cap_body: int) {
	limit = options.max_redirects
	follow = true
	if limit == 0 {
		limit = DEFAULT_MAX_REDIRECTS
	} else if limit < 0 {
		follow = false
		limit = 0
	}
	cap_body = options.max_body_bytes
	if cap_body <= 0 {
		cap_body = DEFAULT_MAX_REDIRECT_BODY_BYTES
	}
	return limit, follow, cap_body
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

// fetch_with_redirects performs req, following redirects per
// options. Options semantics: max_redirects 0 means
// DEFAULT_MAX_REDIRECTS, a negative value follows none (the
// redirect response itself is the final result); max_body_bytes 0
// (or negative) means DEFAULT_MAX_REDIRECT_BODY_BYTES. A redirect
// target with userinfo is refused (Bad_Url), an https-to-http
// downgrade is refused (Redirect_Downgrade) unless allow_downgrade,
// and a redirect response without Location is returned as final.
// Authorization is stripped when a hop changes origin, and entity
// headers are stripped when a hop drops the body.
@(require_results)
fetch_with_redirects :: proc(req: Request, options: Redirect_Options, allocator := context.allocator) -> (resp: Response, body: []u8, err: Error) {
	if _, perr := parse_url(req.url); perr != nil {
		return {}, nil, perr
	}
	limit, follow, cap_body := redirect_bounds(options)
	effective_decode := options.decode_content_encoding || req.decode_content_encoding
	effective_max_decoded := options.max_decoded_bytes
	if effective_max_decoded == 0 {
		effective_max_decoded = req.max_decoded_bytes
	}
	dial_options := Dial_Options{
		connect_timeout = options.connect_timeout,
		read_timeout = options.read_timeout,
		write_timeout = options.write_timeout,
		tls_root_store = options.tls_root_store,
		proxy = options.proxy,
		cancel = options.cancel,
	}
	current_url := req.url
	owned_url: string = ""
	defer if len(owned_url) > 0 {
		delete(owned_url, allocator)
	}
	current_method := req.method
	current_body := req.body
	current_headers := req.headers
	owned_headers: []Header = nil
	defer if owned_headers != nil {
		delete(owned_headers, allocator)
	}
	conn: ^Conn = nil
	defer {
		if conn != nil {
			if options.pool != nil {
				pool_checkin(options.pool, conn)
			} else {
				close(conn)
				free(conn, allocator)
			}
		}
	}
	now_unix := options.now_unix
	if now_unix == 0 {
		now_unix = time.time_to_unix(time.now())
	}
	// Bake the first origin's Authorization header into the base
	// headers so the usual cross-origin stripping governs it.
	{
		baked, auth_value_str, aerr := initial_auth_headers(current_headers, current_url, options.basic_auth, allocator)
		if aerr != nil {
			return {}, nil, aerr
		}
		if len(auth_value_str) > 0 {
			defer delete(auth_value_str, allocator)
			if owned_headers != nil {
				delete(owned_headers, allocator)
			}
			owned_headers = baked
			current_headers = baked
		}
	}
	hops := 0
	for {
		send_headers, added_cookie, send_herr := hop_send_headers(current_headers, current_url, options.cookies, now_unix, allocator)
		if send_herr != nil {
			return {}, nil, send_herr
		}
		current_resp, rerr := dial_and_send(&conn, current_url, current_method, current_body, send_headers, effective_decode, effective_max_decoded, dial_options, options.pool, allocator)
		if len(added_cookie) > 0 {
			delete(added_cookie, allocator)
			delete(send_headers, allocator)
		}
		if rerr != nil {
			return {}, nil, rerr
		}
		if options.cookies != nil {
			if serr := cookie_jar_store_response(options.cookies, current_resp.headers, current_url, now_unix); serr != nil {
				free_response(current_resp, allocator)
				return {}, nil, serr
			}
		}
		location := ""
		if is_redirect_status(current_resp.status) {
			location = header(current_resp, "Location")
		}
		if follow && is_redirect_status(current_resp.status) && len(trim_ows(location)) > 0 {
			if hops >= limit {
				free_response(current_resp, allocator)
				return {}, nil, Http_Error.Too_Many_Redirects
			}
			hop, herr := plan_redirect_hop(current_url, current_resp, current_method, current_body, current_headers, options.allow_downgrade, allocator)
			if herr != nil {
				free_response(current_resp, allocator)
				return {}, nil, herr
			}
			reusable_conn := false
			if hop.same_origin {
				drain_len_ok := true
				if content_length, has_length := current_resp.content_length.(u64); has_length && content_length > u64(REDIRECT_DRAIN_MAX) {
					drain_len_ok = false
				}
				if drain_len_ok && drain_redirect_body(conn, REDIRECT_DRAIN_MAX) && reusable(conn) {
					reusable_conn = true
				}
			}
			free_response(current_resp, allocator)
			if options.pool != nil {
				pool_checkin(options.pool, conn)
				conn = nil
			} else if !reusable_conn {
				close(conn)
				free(conn, allocator)
				conn = nil
			}
			if owned_headers != nil {
				delete(owned_headers, allocator)
				owned_headers = nil
			}
			current_headers = hop.headers
			if len(hop.headers) > 0 {
				owned_headers = hop.headers
			}
			current_method = hop.method
			current_body = hop.body
			if len(owned_url) > 0 {
				delete(owned_url, allocator)
			}
			owned_url = hop.url
			current_url = hop.url
			hops += 1
			continue
		}
		final_body, berr := read_final_body(conn, current_resp, cap_body, effective_decode, allocator)
		if berr != nil {
			free_response(current_resp, allocator)
			return {}, nil, berr
		}
		if options.pool != nil {
			pool_checkin(options.pool, conn)
			conn = nil
		}
		return current_resp, final_body, nil
	}
}
