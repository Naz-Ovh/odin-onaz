package http

// Internal code uses runtime.delete because the public delete helper shadows builtin delete.

// High-level one-call HTTP API in Odin idiom: get, post, put, patch, delete,
// query and their json/form variants plus head and request. They share Options
// (redirects, decoding, body caps, proxy, pool, TLS roots, cancellation,
// cookies and Basic auth) and return owned values with explicit allocators.
// The low-level Conn/dial*/send/read_head/read_body API in conn.odin and
// request.odin remains available for callers that want to drive connections
// and stream bodies themselves.

import "base:runtime"
import "core:crypto/cert_store"
import "core:crypto/tls"
import "core:net"
import "core:strings"
import "core:time"
import "onaz:net/dial"

DEFAULT_USER_AGENT :: "onaz-http/1"
DEFAULT_TIMEOUT :: 30 * time.Second
DEFAULT_MAX_BODY_BYTES :: 64 * 1024 * 1024

// Options tunes the high-level request helpers. Zero fields fall back to the
// defaults below, so Options{} (the default argument) is the full default set:
//   - headers: extra request headers, sent in order after Host. A User-Agent
//     header here wins over user_agent. Range is not a header; use range.
//   - user_agent: empty uses DEFAULT_USER_AGENT ("onaz-http/1").
//   - timeout: overall connect/read/write socket window; zero uses 30 s,
//     negative disables the socket windows.
//   - max_redirects: zero uses 10; -1 (or any negative value) follows none.
//   - max_body_bytes: zero (or negative) uses 64 MiB; a larger response body
//     (or decoded body unless no_decode is set) fails with Body_Too_Large or
//     Decoded_Body_Too_Large.
//   - no_decode: false (zero) decodes gzip/deflate; true returns the raw body.
//   - proxy, pool, cancel, tls_root_store, allow_downgrade work as in
//     Dial_Options/redirects; pool nil means one connection per call.
//   - range: when non-nil, sends Range: bytes=start-end (or bytes=start-
//     when end is nil) and disables content decoding so the ranged bytes
//     stay exact. A 206 response is a success for get when range was asked
//     for (all 2xx statuses are success for get).
//   - cookies, now_unix and basic_auth expose the opt-in cookie jar and Basic
//     auth helpers across redirect hops.
Options :: struct {
	headers:         []Header,
	user_agent:      string,
	timeout:         time.Duration,
	max_redirects:   int,
	max_body_bytes:  int,
	no_decode:       bool,
	range:           Maybe(Byte_Range),
	proxy:           Proxy_Options,
	pool:            ^Pool,
	cancel:          ^dial.Cancel_Token,
	tls_root_store:  ^cert_store.Store,
	allow_downgrade: bool,
	cookies:         ^Cookie_Jar,
	now_unix:        i64,
	basic_auth:      Basic_Credentials,
}

// Result is the full response returned by request: any status is returned
// (no Bad_Status error). request returns once the headers are in; the body is
// unread and owned by Result as a streaming Body (see body_next, body_read,
// body_copy, body_read_all and body_reader). headers, reason and
// content_encoding are borrowed from one owned storage block; final_url is
// separately owned with the allocator passed to request. Release everything
// with result_destroy; a zero Result is valid and result_destroy accepts nil.
Result :: struct {
	status:           u16,
	headers:          []Header,
	body:             Body,
	final_url:        string,
	reason:           string,
	content_length:   Maybe(u64),
	content_encoding: Content_Encoding,
	allocator:        runtime.Allocator,
	owned_storage:    []u8,
}

// result_destroy closes the response body (draining a small leftover of at
// most BODY_DRAIN_MAX bytes so a pooled connection can be reused, otherwise
// closing the connection), frees the headers block and final_url, and resets r
// to zero. Safe on nil and on an already destroyed Result.
result_destroy :: proc(r: ^Result) {
	if r == nil {
		return
	}
	allocator := r.allocator
	body_destroy(&r.body, allocator)
	if r.owned_storage != nil {
		runtime.delete(r.owned_storage, allocator)
	}
	if len(r.final_url) > 0 {
		runtime.delete(r.final_url, allocator)
	}
	r^ = {}
}

request_settings :: struct {
	headers:          []Header,
	user_agent:       string,
	timeout:          time.Duration,
	max_redirects:    int,
	follow_redirects: bool,
	max_body_bytes:   int,
	decode:           bool,
	range:            Maybe(Byte_Range),
	proxy:            Proxy_Options,
	pool:             ^Pool,
	cancel:           ^dial.Cancel_Token,
	tls_root_store:   ^cert_store.Store,
	allow_downgrade:  bool,
	cookies:          ^Cookie_Jar,
	now_unix:         i64,
	basic_auth:       Basic_Credentials,
}

resolve_options :: proc(options: Options) -> request_settings {
	s := request_settings{
		headers = options.headers,
		user_agent = options.user_agent,
		timeout = options.timeout,
		max_redirects = options.max_redirects,
		max_body_bytes = options.max_body_bytes,
		decode = !options.no_decode,
		range = options.range,
		proxy = options.proxy,
		pool = options.pool,
		cancel = options.cancel,
		tls_root_store = options.tls_root_store,
		allow_downgrade = options.allow_downgrade,
		cookies = options.cookies,
		now_unix = options.now_unix,
		basic_auth = options.basic_auth,
	}
	if len(s.user_agent) == 0 {
		s.user_agent = DEFAULT_USER_AGENT
	}
	if s.timeout == 0 {
		s.timeout = DEFAULT_TIMEOUT
	}
	if s.max_redirects == 0 {
		s.max_redirects = DEFAULT_MAX_REDIRECTS
	}
	s.follow_redirects = s.max_redirects > 0
	if s.max_redirects < 0 {
		s.max_redirects = 0
	}
	if s.max_body_bytes <= 0 {
		s.max_body_bytes = DEFAULT_MAX_BODY_BYTES
	}
	return s
}

@(require_results)
with_user_agent :: proc(headers: []Header, user_agent: string, allocator: runtime.Allocator) -> (out: []Header, owned: bool, err: Error) {
	if has_header(headers, "User-Agent") {
		return headers, false, nil
	}
	merged, merr := make([]Header, len(headers) + 1, allocator)
	if merr != nil {
		return nil, false, merr
	}
	copy(merged, headers)
	merged[len(headers)] = Header{name = "User-Agent", value = user_agent}
	return merged, true, nil
}

request_state :: struct {
	settings:         request_settings,
	dial_options:     Dial_Options,
	allocator:        runtime.Allocator,
	current_url:      string,
	owned_url:        string,
	current_method:   Method,
	current_body:     []u8,
	current_range:    Maybe(Byte_Range),
	current_headers:  []Header,
	owned_headers:    []Header,
	auth_owned:       string,
	conn:             ^Conn,
	now_unix:         i64,
	limit:            int,
	cap_body:         int,
	effective_decode: bool,
	hops:             int,
}

request_state_destroy :: proc(st: ^request_state) {
	if st.conn != nil {
		if st.settings.pool != nil {
			pool_checkin(st.settings.pool, st.conn)
		} else {
			close(st.conn)
			free(st.conn, st.allocator)
		}
		st.conn = nil
	}
	if st.owned_headers != nil {
		runtime.delete(st.owned_headers, st.allocator)
	}
	if len(st.auth_owned) > 0 {
		runtime.delete(st.auth_owned, st.allocator)
	}
	if len(st.owned_url) > 0 {
		runtime.delete(st.owned_url, st.allocator)
	}
}

@(require_results)
redirect_step :: proc(st: ^request_state, resp: Response, allocator: runtime.Allocator) -> (hop: Redirect_Hop, reusable_conn: bool, err: Error) {
	if st.hops >= st.limit {
		return {}, false, Http_Error.Too_Many_Redirects
	}
	planned, herr := plan_redirect_hop(
		st.current_url,
		resp,
		st.current_method,
		st.current_body,
		st.current_headers,
		st.settings.allow_downgrade,
		allocator,
	)
	if herr != nil {
		return {}, false, herr
	}
	if planned.same_origin {
		drain_len_ok := true
		if content_length, has_length := resp.content_length.(u64); has_length && content_length > u64(REDIRECT_DRAIN_MAX) {
			drain_len_ok = false
		}
		if drain_len_ok && drain_redirect_body(st.conn, REDIRECT_DRAIN_MAX, allocator) && reusable(st.conn) {
			reusable_conn = true
		}
	}
	return planned, reusable_conn, nil
}

apply_redirect :: proc(st: ^request_state, hop: Redirect_Hop, reusable_conn: bool, allocator: runtime.Allocator) {
	if st.settings.pool != nil {
		pool_checkin(st.settings.pool, st.conn)
		st.conn = nil
	} else if !reusable_conn {
		close(st.conn)
		free(st.conn, allocator)
		st.conn = nil
	}
	if st.owned_headers != nil {
		runtime.delete(st.owned_headers, allocator)
		st.owned_headers = nil
	}
	st.current_headers = hop.headers
	if len(hop.headers) > 0 {
		st.owned_headers = hop.headers
	}
	st.current_method = hop.method
	st.current_body = hop.body
	if len(st.owned_url) > 0 {
		runtime.delete(st.owned_url, allocator)
	}
	st.owned_url = hop.url
	st.current_url = hop.url
	st.hops += 1
}

// request_can_retry reports whether method is idempotent enough to
// retry once on a fresh connection after a reused pooled connection
// fails before any response byte arrives. The body is a retained
// slice, so it can be replayed byte-for-byte.
request_can_retry :: proc "contextless" (method: Method, body: []u8) -> bool {
	_ = body
	switch method {
	case .GET, .HEAD, .OPTIONS, .PUT, .DELETE, .QUERY:
		return true
	case .POST, .PATCH, .TRACE, .CONNECT:
		return false
	}
	return false
}

// retryable_transport_error narrows the retry to connection failures,
// never application/protocol errors such as Bad_Status or Bad_Header.
retryable_transport_error :: proc "contextless" (err: Error) -> bool {
	#partial switch e in err {
	case Http_Error:
		#partial switch e {
		case .Closed, .Timed_Out, .Bad_State:
			return true
		}
		return false
	case net.Network_Error:
		return true
	case tls.Error:
		return true
	}
	return false
}

@(require_results)
run_request :: proc(st: ^request_state) -> (res: Result, err: Error) {
	allocator := st.allocator
	retried := false
	for {
		send_headers, added_cookie, send_herr := hop_send_headers(st.current_headers, st.current_url, st.settings.cookies, st.now_unix, allocator)
		if send_herr != nil {
			return {}, send_herr
		}
		current_resp, reused, rerr := dial_and_send(
			&st.conn,
			st.current_url,
			st.current_method,
			st.current_body,
			send_headers,
			st.current_range,
			st.effective_decode,
			max(u64),
			st.dial_options,
			st.settings.pool,
			allocator,
			!retried,
		)
		if len(added_cookie) > 0 {
			runtime.delete(added_cookie, allocator)
			runtime.delete(send_headers, allocator)
		}
		if rerr != nil {
			if !retried && reused && st.settings.pool != nil && st.conn != nil &&
			   request_can_retry(st.current_method, st.current_body) &&
			   retryable_transport_error(rerr) && !st.conn.received_input {
				retried = true
				pool_checkin(st.settings.pool, st.conn)
				st.conn = nil
				continue
			}
			return {}, rerr
		}
		if st.settings.cookies != nil {
			if serr := cookie_jar_store_response(st.settings.cookies, current_resp.headers, st.current_url, st.now_unix); serr != nil {
				free_response(current_resp, allocator)
				return {}, serr
			}
		}
		location := ""
		if is_redirect_status(current_resp.status) {
			location = header(current_resp, "Location")
		}
		if st.settings.follow_redirects && is_redirect_status(current_resp.status) && len(trim_ows(location)) > 0 {
			hop, reusable_conn, herr := redirect_step(st, current_resp, allocator)
			if herr != nil {
				free_response(current_resp, allocator)
				return {}, herr
			}
			free_response(current_resp, allocator)
			apply_redirect(st, hop, reusable_conn, allocator)
			retried = false
			continue
		}
		final_url, ferr := strings.clone(st.current_url, allocator)
		if ferr != nil {
			free_response(current_resp, allocator)
			return {}, ferr
		}
		body := Body{
			conn = st.conn,
			pool = st.settings.pool,
			allocator = allocator,
			max_body_bytes = st.cap_body,
		}
		st.conn = nil
		return Result{
			status = current_resp.status,
			headers = current_resp.headers,
			body = body,
			final_url = final_url,
			reason = current_resp.reason,
			content_length = current_resp.content_length,
			content_encoding = current_resp.content_encoding,
			allocator = allocator,
			owned_storage = current_resp.owned_storage,
		}, nil
	}
}

// request performs one HTTP request with the given method and optional body,
// following redirects according to options. It returns as soon as the final
// response headers are in; any response status is returned in Result with an
// unread streaming Body. Consume the body with body_next/body_read/body_copy/
// body_read_all/body_reader and release the result with result_destroy. On
// error the returned Result is zero.
@(require_results)
request :: proc(method: Method, url: string, body: []u8 = nil, options: Options = {}, allocator := context.allocator) -> (res: Result, err: Error) {
	if _, perr := parse_url(url); perr != nil {
		return {}, perr
	}
	settings := resolve_options(options)
	now_unix := settings.now_unix
	if now_unix == 0 {
		now_unix = time.time_to_unix(time.now())
	}
	st := request_state{
		settings = settings,
		dial_options = Dial_Options{
			connect_timeout = settings.timeout,
			read_timeout = settings.timeout,
			write_timeout = settings.timeout,
			tls_root_store = settings.tls_root_store,
			proxy = settings.proxy,
			cancel = settings.cancel,
		},
		allocator = allocator,
		current_url = url,
		current_method = method,
		current_body = body,
		current_range = settings.range,
		current_headers = settings.headers,
		now_unix = now_unix,
		limit = settings.max_redirects,
		cap_body = settings.max_body_bytes,
		effective_decode = settings.decode,
	}
	defer request_state_destroy(&st)
	ua_headers, ua_owned, ua_err := with_user_agent(st.current_headers, settings.user_agent, allocator)
	if ua_err != nil {
		return {}, ua_err
	}
	if ua_owned {
		st.owned_headers = ua_headers
		st.current_headers = ua_headers
	}
	// Bake the first origin's Authorization header into the base headers so
	// the usual cross-origin stripping governs it.
	baked, auth_value_str, aerr := initial_auth_headers(st.current_headers, st.current_url, settings.basic_auth, allocator)
	if aerr != nil {
		return {}, aerr
	}
	if len(auth_value_str) > 0 {
		st.auth_owned = auth_value_str
		if st.owned_headers != nil {
			runtime.delete(st.owned_headers, allocator)
		}
		st.owned_headers = baked
		st.current_headers = baked
	}
	return run_request(&st)
}

@(require_results)
take_body :: proc(res: ^Result) -> ([]u8, Error) {
	if res.status < 200 || res.status >= 300 {
		result_destroy(res)
		return nil, Http_Error.Bad_Status
	}
	body, berr := body_read_all(res)
	if berr != nil {
		result_destroy(res)
		return nil, berr
	}
	result_destroy(res)
	return body, nil
}

// get fetches url and returns the response body for a 2xx status. Any other
// status (including 404) is Http_Error.Bad_Status and returns nil. The body
// is owned with allocator; release it with delete(body, allocator).
@(require_results)
get :: proc(url: string, options: Options = {}, allocator := context.allocator) -> ([]u8, Error) {
	res, err := request(.GET, url, nil, options, allocator)
	if err != nil {
		return nil, err
	}
	return take_body(&res)
}

// Form_Field is one application/x-www-form-urlencoded name/value field.
Form_Field :: struct {
	name:  string,
	value: string,
}

// send_with_body is the shared one-call helper behind post, put, patch,
// delete, query and their json/form wrappers. A non-empty content_type is
// merged into options.headers unless the caller already supplied Content-Type;
// the response goes through request and body_read_all (2xx returns the owned
// body, any other status is Http_Error.Bad_Status).
@(require_results)
send_with_body :: proc(method: Method, url, content_type: string, body: []u8, options: Options, allocator: runtime.Allocator) -> ([]u8, Error) {
	opts := options
	merged: []Header = nil
	if len(content_type) > 0 && !has_header(options.headers, "Content-Type") {
		headers, merr := make([]Header, len(options.headers) + 1, allocator)
		if merr != nil {
			return nil, merr
		}
		copy(headers, options.headers)
		headers[len(options.headers)] = Header{name = "Content-Type", value = content_type}
		merged = headers
		opts.headers = headers
	}
	defer if merged != nil {
		runtime.delete(merged, allocator)
	}
	res, err := request(method, url, body, opts, allocator)
	if err != nil {
		return nil, err
	}
	return take_body(&res)
}

// send_json_with_body sends json as application/json when non-empty; an empty
// json sends no body and no Content-Type (Content-Length: 0 for body methods).
@(require_results)
send_json_with_body :: proc(method: Method, url, json: string, options: Options, allocator: runtime.Allocator) -> ([]u8, Error) {
	if len(json) == 0 {
		return send_with_body(method, url, "", nil, options, allocator)
	}
	return send_with_body(method, url, "application/json", transmute([]u8)json, options, allocator)
}

// post sends body to url with content_type and returns the response body for
// a 2xx status, otherwise Http_Error.Bad_Status. A Content-Type already in
// options.headers wins. The returned body is owned with allocator.
@(require_results)
post :: proc(url, content_type: string, body: []u8, options: Options = {}, allocator := context.allocator) -> ([]u8, Error) {
	return send_with_body(.POST, url, content_type, body, options, allocator)
}

// post_json sends json as an application/json POST body and returns the
// response body for a 2xx status, otherwise Http_Error.Bad_Status. An empty
// json sends no body and no Content-Type. The returned body is owned with
// allocator.
@(require_results)
post_json :: proc(url: string, json: string = "", options: Options = {}, allocator := context.allocator) -> ([]u8, Error) {
	return send_json_with_body(.POST, url, json, options, allocator)
}

// put sends body to url with content_type and returns the response body for
// a 2xx status, otherwise Http_Error.Bad_Status. A Content-Type already in
// options.headers wins. The returned body is owned with allocator.
@(require_results)
put :: proc(url, content_type: string, body: []u8, options: Options = {}, allocator := context.allocator) -> ([]u8, Error) {
	return send_with_body(.PUT, url, content_type, body, options, allocator)
}

// put_json sends json as an application/json PUT body and returns the
// response body for a 2xx status, otherwise Http_Error.Bad_Status. An empty
// json sends no body and no Content-Type. The returned body is owned with
// allocator.
@(require_results)
put_json :: proc(url: string, json: string = "", options: Options = {}, allocator := context.allocator) -> ([]u8, Error) {
	return send_json_with_body(.PUT, url, json, options, allocator)
}

// patch sends body to url with content_type and returns the response body for
// a 2xx status, otherwise Http_Error.Bad_Status. A Content-Type already in
// options.headers wins. The returned body is owned with allocator.
@(require_results)
patch :: proc(url, content_type: string, body: []u8, options: Options = {}, allocator := context.allocator) -> ([]u8, Error) {
	return send_with_body(.PATCH, url, content_type, body, options, allocator)
}

// patch_json sends json as an application/json PATCH body and returns the
// response body for a 2xx status, otherwise Http_Error.Bad_Status. An empty
// json sends no body and no Content-Type. The returned body is owned with
// allocator.
@(require_results)
patch_json :: proc(url: string, json: string = "", options: Options = {}, allocator := context.allocator) -> ([]u8, Error) {
	return send_json_with_body(.PATCH, url, json, options, allocator)
}

// delete sends an HTTP DELETE request to url and returns the response body
// for a 2xx status, otherwise Http_Error.Bad_Status. The returned body is
// owned with allocator.
@(require_results)
delete :: proc(url: string, options: Options = {}, allocator := context.allocator) -> ([]u8, Error) {
	return send_with_body(.DELETE, url, "", nil, options, allocator)
}

// delete_json sends json as an application/json DELETE body and returns the
// response body for a 2xx status, otherwise Http_Error.Bad_Status. An empty
// json sends no body and no Content-Type. The returned body is owned with
// allocator.
@(require_results)
delete_json :: proc(url: string, json: string = "", options: Options = {}, allocator := context.allocator) -> ([]u8, Error) {
	return send_json_with_body(.DELETE, url, json, options, allocator)
}

// query sends an HTTP QUERY request with body and content_type and returns the
// response body for a 2xx status, otherwise Http_Error.Bad_Status. A
// Content-Type already in options.headers wins. The returned body is owned
// with allocator.
@(require_results)
query :: proc(url, content_type: string, body: []u8, options: Options = {}, allocator := context.allocator) -> ([]u8, Error) {
	return send_with_body(.QUERY, url, content_type, body, options, allocator)
}

// query_json sends json as an application/json QUERY body and returns the
// response body for a 2xx status, otherwise Http_Error.Bad_Status. An empty
// json sends no body and no Content-Type. The returned body is owned with
// allocator.
@(require_results)
query_json :: proc(url: string, json: string = "", options: Options = {}, allocator := context.allocator) -> ([]u8, Error) {
	return send_json_with_body(.QUERY, url, json, options, allocator)
}

form_encode_into :: proc(b: ^strings.Builder, s: string) {
	hex := "0123456789ABCDEF"
	for i in 0 ..< len(s) {
		c := s[i]
		switch c {
		case 'A' ..= 'Z', 'a' ..= 'z', '0' ..= '9', '-', '_', '.', '~':
			strings.write_byte(b, c)
		case ' ':
			strings.write_byte(b, '+')
		case:
			strings.write_byte(b, '%')
			strings.write_byte(b, hex[c >> 4])
			strings.write_byte(b, hex[c & 0x0f])
		}
	}
}

// post_form encodes fields as application/x-www-form-urlencoded (spaces as +,
// other reserved bytes as %XX) and sends them as a POST body. A Content-Type
// already in options.headers wins. The returned body is owned with allocator.
@(require_results)
post_form :: proc(url: string, fields: []Form_Field, options: Options = {}, allocator := context.allocator) -> ([]u8, Error) {
	b := strings.builder_make(allocator)
	defer strings.builder_destroy(&b)
	for field, i in fields {
		if i > 0 {
			strings.write_byte(&b, '&')
		}
		form_encode_into(&b, field.name)
		strings.write_byte(&b, '=')
		form_encode_into(&b, field.value)
	}
	encoded := transmute([]u8)strings.to_string(b)
	return send_with_body(.POST, url, "application/x-www-form-urlencoded", encoded, options, allocator)
}

// head sends a HEAD request and returns the Result for any status (no
// Bad_Status error): status, headers and final URL with no body. The caller
// releases the result with result_destroy.
@(require_results)
head :: proc(url: string, options: Options = {}, allocator := context.allocator) -> (Result, Error) {
	return request(.HEAD, url, nil, options, allocator)
}