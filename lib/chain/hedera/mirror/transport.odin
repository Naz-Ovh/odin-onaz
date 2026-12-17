package mirror

import "base:runtime"
import "core:strings"
import "onaz:net/http"

// Transport_Response is one transport reply: the HTTP status and
// the owned response bytes (released by the client layer, or by the
// caller of transport_send).
Transport_Response :: struct {
	status: u16,
	body:   []u8,
}

// Transport is the tagged union of mirror transports, mirroring
// chain/evm/rpc: Http_Transport over onaz:net/http with a keep-alive
// pool, Mock_Transport for offline tests, and Custom_Transport as
// the escape hatch (WASM fetch or an embedding bridge). Requests
// are (method, path, body) triples; path is the api path plus query
// ("/api/v1/..."), never a full URL. No vtables, no global state.
Transport :: union {
	Http_Transport,
	Mock_Transport,
	Custom_Transport,
}

// Http_State is the heap-owned keep-alive pool behind an
// Http_Transport created by http_transport_init.
Http_State :: struct {
	pool:      http.Pool,
	allocator: runtime.Allocator,
}

// Http_Transport sends requests to base_url (trimmed of trailing
// slashes) through onaz:net/http. Use http_transport_init for an
// owned url copy and a reusable pool; a literal Http_Transport{url =
// "..."} also works with a one-shot pool per request. headers are
// optional extra HTTP headers borrowed from the caller.
Http_Transport :: struct {
	url:       string,
	headers:   []http.Header,
	state:     ^Http_State,
	owned_url: bool,
}

// http_transport_init creates an HTTP transport with an owned url
// copy and an initialized connection pool. Release it with
// http_transport_destroy or by passing it to client_init and
// calling client_destroy.
http_transport_init :: proc(url: string, allocator := context.allocator) -> Http_Transport {
	state := new(Http_State, allocator)
	if state == nil {
		return Http_Transport{}
	}
	state.allocator = allocator
	http.init_pool(&state.pool, {}, allocator)
	cloned, cerr := strings.clone(trim_trailing_slashes(url), allocator)
	if cerr != nil {
		cloned = ""
	}
	return Http_Transport{
		url       = cloned,
		state     = state,
		owned_url = len(cloned) > 0,
	}
}

@(private, require_results)
trim_trailing_slashes :: proc(url: string) -> string {
	end := len(url)
	for end > 0 && url[end - 1] == '/' {
		end -= 1
	}
	return url[:end]
}

// http_transport_destroy closes the connection pool and releases
// the owned url. Safe on an Http_Transport with no state.
http_transport_destroy :: proc(t: ^Http_Transport, allocator := context.allocator) {
	if t == nil {
		return
	}
	if t.state != nil {
		state_alloc := t.state.allocator
		http.pool_close(&t.state.pool)
		free(t.state, state_alloc)
		t.state = nil
	}
	if t.owned_url && len(t.url) > 0 {
		delete(t.url, allocator)
	}
	t.url = ""
	t.owned_url = false
}

// transport_destroy releases transport-owned resources (only
// Http_Transport currently owns any). Mock and Custom transports
// borrow their tables and callbacks.
transport_destroy :: proc(t: ^Transport, allocator := context.allocator) {
	if t == nil {
		return
	}
	switch &v in t^ {
	case Http_Transport:
		http_transport_destroy(&v, allocator)
	case Mock_Transport:
	case Custom_Transport:
	}
}

// Mock_Entry maps one request to a recorded response. Matching:
// method "" matches any method, path "" matches any path,
// request_body "" matches any body; otherwise all three must match
// exactly (method case-insensitively). status 0 means 200. response
// is the recorded body text (the mirror error object for 4xx tests).
Mock_Entry :: struct {
	method:       string,
	path:         string,
	request_body: string,
	response:     string,
	status:       u16,
}

// Mock_Transport is an offline response table keyed by
// method + path (+ exact request body when set).
Mock_Transport :: struct {
	entries: []Mock_Entry,
}

// Custom_Transport forwards requests to
// send(user, method, path, body, allocator). The callback returns
// an owned Transport_Response; the client releases body.
Custom_Transport :: struct {
	user: rawptr,
	send: proc(user: rawptr, method: http.Method, path: string, body: []u8, allocator: runtime.Allocator) -> (Transport_Response, Error),
}

// transport_send sends one request through the chosen transport and
// returns the owned response (status + body). Non-2xx statuses are
// returned, not raised: the client layer turns them into
// Mirror_Error values from the body.
@(require_results)
transport_send :: proc(t: Transport, method: http.Method, path: string, body: []u8, allocator := context.allocator) -> (Transport_Response, Error) {
	switch v in t {
	case Http_Transport:
		return http_transport_send(v, method, path, body, allocator)
	case Mock_Transport:
		return mock_transport_send(v, method, path, body, allocator)
	case Custom_Transport:
		return custom_transport_send(v, method, path, body, allocator)
	}
	return {}, Transport_Error.Unsupported_Transport
}

@(private, require_results)
custom_transport_send :: proc(t: Custom_Transport, method: http.Method, path: string, body: []u8, allocator: runtime.Allocator) -> (Transport_Response, Error) {
	if t.send == nil {
		return {}, Transport_Error.Not_Configured
	}
	return t.send(t.user, method, path, body, allocator)
}

@(private, require_results)
http_transport_send :: proc(t: Http_Transport, method: http.Method, path: string, body: []u8, allocator: runtime.Allocator) -> (Transport_Response, Error) {
	base := trim_trailing_slashes(t.url)
	if len(base) == 0 {
		return {}, Transport_Error.Not_Configured
	}
	full_url, uerr := join_url(base, path, allocator)
	if uerr != nil {
		return {}, uerr
	}
	defer delete(full_url, allocator)
	local_pool: http.Pool
	pool: ^http.Pool
	if t.state != nil {
		pool = &t.state.pool
	} else {
		http.init_pool(&local_pool, {}, allocator)
		pool = &local_pool
		defer http.pool_close(&local_pool)
	}
	extra := 1
	if body != nil {
		extra = 2
	}
	headers := make([]http.Header, extra + len(t.headers), allocator)
	if headers == nil {
		return {}, Transport_Error.Http_Failed
	}
	defer delete(headers, allocator)
	headers[0] = http.Header{name = "Accept", value = "application/json"}
	idx := 1
	if body != nil {
		headers[idx] = http.Header{name = "Content-Type", value = "application/json"}
		idx += 1
	}
	for h in t.headers {
		headers[idx] = h
		idx += 1
	}
	req := http.Request{
		method  = method,
		url     = full_url,
		headers = headers,
		body    = body,
	}
	opts := http.Pool_Request_Options{
		max_body_bytes = DEFAULT_MAX_RESPONSE_BYTES,
	}
	// A pooled keep-alive connection the server has silently
	// dropped (the public mirror front-end does this) fails the
	// request it carried; pool_request closes it at checkin.
	// Idempotent GETs retry once on a fresh connection. POSTs are
	// never retried.
	attempts := 1
	if method == .GET {
		attempts = 2
	}
	for attempt in 0 ..< attempts {
		resp, resp_body, herr := http.pool_request(pool, req, opts, allocator)
		if herr != nil {
			if herr == http.Http_Error.Body_Too_Large {
				return {}, Transport_Error.Response_Too_Large
			}
			if attempt + 1 < attempts {
				continue
			}
			return {}, Transport_Error.Http_Failed
		}
		defer http.free_response(resp, allocator)
		return Transport_Response{status = resp.status, body = resp_body}, nil
	}
	return {}, Transport_Error.Http_Failed
}

@(private, require_results)
join_url :: proc(base, path: string, allocator: runtime.Allocator) -> (string, Error) {
	if len(path) == 0 || path[0] != '/' {
		return "", Decode_Error.Invalid_Query
	}
	b := strings.builder_make(allocator)
	defer strings.builder_destroy(&b)
	strings.write_string(&b, base)
	strings.write_string(&b, path)
	cloned, cerr := strings.clone(strings.to_string(b), allocator)
	if cerr != nil {
		return "", Decode_Error.Allocation_Failed
	}
	return cloned, nil
}

@(private, require_results)
mock_transport_send :: proc(t: Mock_Transport, method: http.Method, path: string, body: []u8, allocator: runtime.Allocator) -> (Transport_Response, Error) {
	method_text := http.method_string(method)
	for entry in t.entries {
		if len(entry.method) > 0 && !eq_ignore_case(entry.method, method_text) {
			continue
		}
		if len(entry.path) > 0 && entry.path != path {
			continue
		}
		if len(entry.request_body) > 0 && entry.request_body != string(body) {
			continue
		}
		status := entry.status
		if status == 0 {
			status = 200
		}
		out, oerr := clone_bytes_owned(transmute([]u8)entry.response, allocator)
		if oerr != nil {
			return {}, oerr
		}
		return Transport_Response{status = status, body = out}, nil
	}
	return {}, Transport_Error.Not_Found
}

@(private, require_results)
eq_ignore_case :: proc(a, b: string) -> bool {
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
