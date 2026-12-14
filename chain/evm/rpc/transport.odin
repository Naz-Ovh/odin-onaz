package rpc

import "base:runtime"
import "core:strconv"
import "core:strings"
import "onaz:net/http"

// Transport is the tagged union of JSON-RPC transports. It has no vtables
// and holds no global state. Custom_Transport is the escape hatch for WASM
// fetch or an EIP-1193 bridge; Mock_Transport is for offline tests.
Transport :: union {
	Http_Transport,
	Mock_Transport,
	Custom_Transport,
	Ws_Transport,
}

// Http_State is the heap-owned keep-alive pool behind an Http_Transport
// created by http_transport_init.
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

// transport_destroy releases transport-owned resources (only Http_Transport
// currently owns any). Mock and Custom transports borrow their tables and
// callbacks.
transport_destroy :: proc(t: ^Transport, allocator := context.allocator) {
	if t == nil {
		return
	}
	switch &v in t^ {
	case Http_Transport:
		http_transport_destroy(&v, allocator)
	case Mock_Transport:
		// borrowed entries
	case Custom_Transport:
		// borrowed callback/user
	case Ws_Transport:
		ws_transport_destroy(&v)
	}
}

// Mock_Entry maps method plus canonical params JSON to a recorded JSON-RPC
// response object. params "" matches any params; response must be a full
// JSON-RPC response object whose top-level id is replaced with the request
// id when the mock replies.
Mock_Entry :: struct {
	method:   string,
	params:   string,
	response: string,
}

// Mock_Transport is an offline response table. reverse_batch makes batch
// replies come back in reverse order, exercising id matching.
Mock_Transport :: struct {
	entries:       []Mock_Entry,
	reverse_batch: bool,
}

// Custom_Transport forwards request bytes to send(user, request, allocator).
// The callback returns an owned response byte slice, released by the client.
Custom_Transport :: struct {
	user: rawptr,
	send: proc(user: rawptr, request: []u8, allocator: runtime.Allocator) -> ([]u8, Error),
}

// transport_send sends one serialized JSON-RPC request (single or batch)
// through the chosen transport and returns the owned response bytes.
@(require_results)
transport_send :: proc(t: Transport, request_bytes: []u8, allocator := context.allocator) -> ([]u8, Error) {
	switch v in t {
	case Http_Transport:
		return http_transport_send(v, request_bytes, allocator)
	case Mock_Transport:
		return mock_transport_send(v, request_bytes, allocator)
	case Custom_Transport:
		return custom_transport_send(v, request_bytes, allocator)
	case Ws_Transport:
		return ws_transport_send(v, request_bytes, allocator)
	}
	return nil, Transport_Error.Unsupported_Transport
}

@(private, require_results)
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

@(private, require_results)
custom_transport_send :: proc(t: Custom_Transport, request_bytes: []u8, allocator: runtime.Allocator) -> ([]u8, Error) {
	if t.send == nil {
		return nil, Transport_Error.Not_Configured
	}
	return t.send(t.user, request_bytes, allocator)
}

@(private)
Mock_Request :: struct {
	id:     u64,
	method: string,
	params: string,
}

@(private, require_results)
parse_mock_request :: proc(data: string) -> (Mock_Request, Decode_Error) {
	if !validate_whole_json(data) {
		return {}, .Invalid_Json
	}
	start := skip_ws(data, 0)
	if data[start] != '{' {
		return {}, .Invalid_Envelope
	}
	method_span, has_method := find_field_span(data, start, "method")
	if !has_method || data[method_span.start] != '"' {
		return {}, .Invalid_Envelope
	}
	method_raw := data[method_span.start + 1:method_span.end - 1]
	if strings.index_byte(method_raw, '\\') >= 0 {
		return {}, .Invalid_Envelope
	}
	params_span, has_params := find_field_span(data, start, "params")
	if !has_params {
		return {}, .Invalid_Envelope
	}
	id_span, has_id := find_field_span(data, start, "id")
	if !has_id {
		return {}, .Invalid_Id
	}
	id, id_ok := parse_u64_raw(data[id_span.start:id_span.end])
	if !id_ok {
		return {}, .Invalid_Id
	}
	return Mock_Request{
		id     = id,
		method = method_raw,
		params = data[params_span.start:params_span.end],
	}, .None
}

@(private, require_results)
mock_find_entry :: proc(t: Mock_Transport, req: Mock_Request) -> (int, bool) {
	for i in 0 ..< len(t.entries) {
		entry := t.entries[i]
		if entry.method != req.method {
			continue
		}
		if len(entry.params) == 0 || entry.params == req.params {
			return i, true
		}
	}
	return -1, false
}

@(private, require_results)
write_mock_response :: proc(b: ^strings.Builder, template: string, id: u64) -> bool {
	start := skip_ws(template, 0)
	if start >= len(template) || template[start] != '{' {
		return false
	}
	id_span, has_id := find_field_span(template, start, "id")
	if !has_id {
		return false
	}
	strings.write_string(b, template[:id_span.start])
	buf: [24]u8
	id_str, _ := strconv.write_uint(buf[:], id, 10)
	strings.write_string(b, id_str)
	strings.write_string(b, template[id_span.end:])
	return true
}

@(private, require_results)
clone_bytes_alloc :: proc(s: string, allocator: runtime.Allocator) -> ([]u8, bool) {
	if len(s) == 0 {
		return nil, true
	}
	out, aerr := make([]u8, len(s), allocator)
	if aerr != nil {
		return nil, false
	}
	copy(out, transmute([]u8)s)
	return out, true
}

@(private, require_results)
mock_send_single :: proc(t: Mock_Transport, data: string, allocator: runtime.Allocator) -> ([]u8, Error) {
	req, rerr := parse_mock_request(data)
	if rerr != .None {
		return nil, rerr
	}
	idx, found := mock_find_entry(t, req)
	if !found {
		return nil, Transport_Error.Not_Found
	}
	b := strings.builder_make(allocator)
	defer strings.builder_destroy(&b)
	if !write_mock_response(&b, t.entries[idx].response, req.id) {
		return nil, Transport_Error.Mock_Response_Invalid
	}
	out, ok := clone_bytes_alloc(strings.to_string(b), allocator)
	if !ok {
		return nil, Decode_Error.Allocation_Failed
	}
	return out, nil
}

@(private, require_results)
mock_transport_send :: proc(t: Mock_Transport, request_bytes: []u8, allocator: runtime.Allocator) -> ([]u8, Error) {
	data := string(request_bytes)
	if !validate_whole_json(data) {
		return nil, Decode_Error.Invalid_Json
	}
	start := skip_ws(data, 0)
	if data[start] == '{' {
		return mock_send_single(t, data, allocator)
	}
	if data[start] != '[' {
		return nil, Decode_Error.Invalid_Envelope
	}
	Matched :: struct {
		entry: int,
		id:    u64,
	}
	matches := make([dynamic]Matched, 0, 4, allocator)
	defer delete(matches)
	i := skip_ws(data, start + 1)
	if i < len(data) && data[i] == ']' {
		empty_out, ok := clone_bytes_alloc("[]", allocator)
		if !ok {
			return nil, Decode_Error.Allocation_Failed
		}
		return empty_out, nil
	}
	for {
		val_end, vok := scan_value(data, i, 0)
		if !vok {
			return nil, Decode_Error.Invalid_Json
		}
		req, rerr := parse_mock_request(data[i:val_end])
		if rerr != .None {
			return nil, rerr
		}
		idx, found := mock_find_entry(t, req)
		if !found {
			return nil, Transport_Error.Not_Found
		}
		if _, aerr := append(&matches, Matched{entry = idx, id = req.id}); aerr != nil {
			return nil, Decode_Error.Allocation_Failed
		}
		i = skip_ws(data, val_end)
		if i < len(data) && data[i] == ',' {
			i = skip_ws(data, i + 1)
			continue
		}
		if i < len(data) && data[i] == ']' {
			break
		}
		return nil, Decode_Error.Invalid_Json
	}
	b := strings.builder_make(allocator)
	defer strings.builder_destroy(&b)
	strings.write_byte(&b, '[')
	for out_idx in 0 ..< len(matches) {
		mi := out_idx
		if t.reverse_batch {
			mi = len(matches) - 1 - out_idx
		}
		if out_idx > 0 {
			strings.write_byte(&b, ',')
		}
		m := matches[mi]
		if !write_mock_response(&b, t.entries[m.entry].response, m.id) {
			return nil, Transport_Error.Mock_Response_Invalid
		}
	}
	strings.write_byte(&b, ']')
	out, ok := clone_bytes_alloc(strings.to_string(b), allocator)
	if !ok {
		return nil, Decode_Error.Allocation_Failed
	}
	return out, nil
}
