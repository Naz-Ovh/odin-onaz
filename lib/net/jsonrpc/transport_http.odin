#+build !js
package jsonrpc

import "base:runtime"
import "core:strings"
import "onaz:net/http"

// Http_State is the heap-owned keep-alive pool behind an Http_Transport
// created by http_transport_init. Native only: on JS targets net/http
// (and core:os) is unavailable, so transport_http_js.odin defines an
// inert stub Http_State whose sends return Unsupported_Transport.
Http_State :: struct {
	pool:      http.Pool,
	allocator: runtime.Allocator,
}

// Http_Transport sends POST application/json requests to url through
// onaz:net/http. Use http_transport_init to create one with a reusable
// connection pool and owned url; a literal Http_Transport{url = "..."}
// also works with a one-shot pool per request. headers are optional extra
// HTTP headers borrowed from the caller.
Http_Transport :: struct {
	url:       string,
	headers:   []http.Header,
	state:     ^Http_State,
	owned_url: bool,
}

// http_transport_init creates an HTTP transport with an owned url copy and
// an initialized connection pool. Release it with http_transport_destroy or
// by passing it to client_init and calling client_destroy.
http_transport_init :: proc(url: string, allocator := context.allocator) -> Http_Transport {
	state := new(Http_State, allocator)
	state.allocator = allocator
	http.init_pool(&state.pool, {}, allocator)
	cloned, cerr := strings.clone(url, allocator)
	if cerr != nil {
		cloned = ""
	}
	return Http_Transport{
		url       = cloned,
		state     = state,
		owned_url = len(cloned) > 0,
	}
}

// http_transport_destroy closes the connection pool and releases the owned
// url. It is safe on an Http_Transport with no state.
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

@(require_results)
http_transport_send :: proc(t: Http_Transport, request_bytes: []u8, allocator: runtime.Allocator) -> ([]u8, Error) {
	if len(t.url) == 0 {
		return nil, Transport_Error.Not_Configured
	}
	local_pool: http.Pool
	pool: ^http.Pool
	if t.state != nil {
		pool = &t.state.pool
	} else {
		http.init_pool(&local_pool, {}, allocator)
		pool = &local_pool
		defer http.pool_close(&local_pool)
	}
	headers := make([]http.Header, len(t.headers) + 2, allocator)
	if headers == nil {
		return nil, Transport_Error.Http_Failed
	}
	defer delete(headers, allocator)
	headers[0] = http.Header{name = "Content-Type", value = "application/json"}
	headers[1] = http.Header{name = "Accept", value = "application/json"}
	for h, i in t.headers {
		headers[2 + i] = h
	}
	req := http.Request{
		method  = .POST,
		url     = t.url,
		headers = headers,
		body    = request_bytes,
	}
	opts := http.Pool_Request_Options{
		max_body_bytes = DEFAULT_MAX_RESPONSE_BYTES,
	}
	resp, body, herr := http.pool_request(pool, req, opts, allocator)
	if herr != nil {
		if herr == http.Http_Error.Body_Too_Large {
			return nil, Transport_Error.Response_Too_Large
		}
		return nil, Transport_Error.Http_Failed
	}
	defer http.free_response(resp, allocator)
	if resp.status < 200 || resp.status > 299 {
		if len(body) > 0 {
			delete(body, allocator)
		}
		return nil, Transport_Error.Http_Status
	}
	return body, nil
}
