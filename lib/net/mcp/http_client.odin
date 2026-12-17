package mcp

// Blocking Streamable HTTP client over onaz:net/http and onaz:net/sse. It
// POSTs JSON-RPC requests with Accept: application/json, text/event-stream,
// tracks Mcp-Session-Id automatically, and accepts both immediate JSON and
// SSE event-stream responses.

import "base:runtime"
import "core:strings"
import "onaz:net/http"
import "onaz:net/sse"

ACCEPT_VALUE :: "application/json, text/event-stream"

// Http_Client_Options configures one Http_Client. session_id seeds the
// Mcp-Session-Id header; http_options.headers are borrowed for the client's
// lifetime and merged with the client-managed Accept, Content-Type and
// session headers.
Http_Client_Options :: struct {
	session_id:     string,
	http_options:   http.Options,
	client_name:    string,
	client_version: string,
}

// Http_Client is one synchronous Streamable HTTP MCP client. Zero value is
// safe for http_client_destroy; initialize with http_client_init.
Http_Client :: struct {
	url:               string,
	session_id:        string,
	next_id:           u64,
	options:           Http_Client_Options,
	allocator:         runtime.Allocator,
	initialized:       bool,
	last_http_status:  u16,
	rpc_error_code:    i64,
	rpc_error_message: string,
}

@(private, require_results)
resolve_alloc :: proc(allocator: runtime.Allocator) -> runtime.Allocator {
	if allocator.procedure == nil { return context.allocator }
	return allocator
}

@(private, require_results)
map_http_error :: proc(err: http.Error) -> Error {
	if err == nil { return .None }
	#partial switch e in err {
	case runtime.Allocator_Error:
		return .Out_Of_Memory
	case:
		return .Http_Error
	}
	return .Http_Error
}

@(private, require_results)
trim_ows :: proc(text: string) -> string {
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

// http_client_init creates a client for url. Own strings are cloned with
// allocator and released by http_client_destroy.
@(require_results)
http_client_init :: proc(url: string, options := Http_Client_Options{}, allocator := context.allocator) -> (client: Http_Client, err: Error) {
	if len(url) == 0 { return {}, .Invalid_Argument }
	alloc := resolve_alloc(allocator)
	owned_url, uerr := strings.clone(url, alloc)
	if uerr != nil { return {}, .Out_Of_Memory }
	owned_session := ""
	if len(options.session_id) > 0 {
		cloned, serr := strings.clone(options.session_id, alloc)
		if serr != nil {
			delete(owned_url, alloc)
			return {}, .Out_Of_Memory
		}
		owned_session = cloned
	}
	client = Http_Client{
		url        = owned_url,
		session_id = owned_session,
		next_id    = 1,
		options    = options,
		allocator  = alloc,
	}
	return client, .None
}

// http_client_destroy releases owned strings and zeroes client. Idempotent.
http_client_destroy :: proc(client: ^Http_Client) {
	if client == nil { return }
	alloc := client.allocator
	if len(client.url) > 0 { delete(client.url, alloc) }
	if len(client.session_id) > 0 { delete(client.session_id, alloc) }
	if len(client.rpc_error_message) > 0 { delete(client.rpc_error_message, alloc) }
	client^ = {}
}

@(private, require_results)
client_next_id :: proc(c: ^Http_Client) -> u64 {
	id := c.next_id
	if id == 0 { id = 1 }
	c.next_id = id + 1
	if c.next_id == 0 { c.next_id = 1 }
	return id
}

@(private, require_results)
replace_session_id :: proc(c: ^Http_Client, value: string) -> Error {
	next := ""
	if len(value) > 0 {
		cloned, cerr := strings.clone(value, c.allocator)
		if cerr != nil { return .Out_Of_Memory }
		next = cloned
	}
	if len(c.session_id) > 0 { delete(c.session_id, c.allocator) }
	c.session_id = next
	return .None
}

@(private)
record_rpc_error :: proc(c: ^Http_Client, code: i64, message: string) {
	c.rpc_error_code = code
	if len(c.rpc_error_message) > 0 {
		delete(c.rpc_error_message, c.allocator)
		c.rpc_error_message = ""
	}
	if len(message) > 0 {
		cloned, cerr := strings.clone(message, c.allocator)
		if cerr == nil { c.rpc_error_message = cloned }
	}
}

@(private, require_results)
find_header_value :: proc(headers: []http.Header, name: string) -> (value: string, found: bool) {
	for header in headers {
		if http.eq_ignore_case(header.name, name) { return header.value, true }
	}
	return "", false
}

@(private, require_results)
response_media_type :: proc(headers: []http.Header) -> (media: string, present: bool) {
	for header in headers {
		if !http.eq_ignore_case(header.name, "Content-Type") { continue }
		value := trim_ows(header.value)
		for i in 0 ..< len(value) {
			if value[i] == ';' {
				value = trim_ows(value[:i])
				break
			}
		}
		return value, true
	}
	return "", false
}

@(private, require_results)
is_managed_header :: proc(name: string) -> bool {
	if http.eq_ignore_case(name, "Accept") { return true }
	if http.eq_ignore_case(name, "Content-Type") { return true }
	return http.eq_ignore_case(name, "Mcp-Session-Id")
}

@(private, require_results)
build_request_headers :: proc(c: ^Http_Client, allocator: runtime.Allocator) -> (headers: []http.Header, err: Error) {
	user_headers := c.options.http_options.headers
	kept := 0
	for header in user_headers {
		if !is_managed_header(header.name) { kept += 1 }
	}
	total := kept + 2
	if len(c.session_id) > 0 { total += 1 }
	built, merr := make([]http.Header, total, allocator)
	if merr != nil { return nil, .Out_Of_Memory }
	at := 0
	for header in user_headers {
		if is_managed_header(header.name) { continue }
		built[at] = header
		at += 1
	}
	built[at] = http.Header{name = "Accept", value = ACCEPT_VALUE}
	at += 1
	built[at] = http.Header{name = "Content-Type", value = "application/json"}
	at += 1
	if len(c.session_id) > 0 { built[at] = http.Header{name = "Mcp-Session-Id", value = c.session_id} }
	return built, .None
}

@(private, require_results)
build_rpc_message :: proc(allocator: runtime.Allocator, method, params_json: string, id: u64, has_id: bool) -> (body: [dynamic]u8, err: Error) {
	body.allocator = allocator
	fail := false
	if !json_append_raw(&body, `{"jsonrpc":"2.0"`) {
		fail = true
	} else if has_id {
		if !json_append_raw(&body, `,"id":`) || !json_append_u64(&body, id) { fail = true }
	}
	if !fail && (!json_append_raw(&body, `,"method":`) || !json_append_string(&body, method)) { fail = true }
	if !fail && len(params_json) > 0 {
		if !json_append_raw(&body, `,"params":`) || !json_append_raw(&body, params_json) { fail = true }
	}
	if !fail && !json_append_byte(&body, '}') { fail = true }
	if fail {
		delete(body)
		return {}, .Out_Of_Memory
	}
	return body, .None
}

@(private, require_results)
http_read_json_response :: proc(c: ^Http_Client, res: ^http.Result, expected_id: u64, allocator: runtime.Allocator) -> (string, Error) {
	body, berr := http.body_read_all(res, allocator)
	if berr != nil { return "", map_http_error(berr) }
	defer delete(body, allocator)
	scratch: Parse_Scratch
	parse_scratch_init(&scratch, allocator)
	defer parse_scratch_destroy(&scratch)
	resp, perr := parse_rpc_response(body, &scratch)
	if perr != .None { return "", perr }
	if resp.has_method || !resp.has_id || !rpc_id_matches(resp.id_raw, expected_id) { return "", .Protocol_Error }
	if resp.has_error {
		record_rpc_error(c, resp.error_code, resp.error_message)
		return "", .Rpc_Error
	}
	if !resp.has_result { return "", .Protocol_Error }
	result, cerr := strings.clone(transmute(string)resp.result_raw, allocator)
	if cerr != nil { return "", .Out_Of_Memory }
	return result, .None
}

@(private)
Sse_Event_Action :: enum {
	Ignore,
	Found,
	Failed,
}

@(private, require_results)
sse_handle_event :: proc(c: ^Http_Client, ev: sse.Event, expected_id: u64, scratch: ^Parse_Scratch, allocator: runtime.Allocator) -> (action: Sse_Event_Action, result: string, err: Error) {
	if len(ev.data) == 0 { return .Ignore, "", .None }
	resp, perr := parse_rpc_response(transmute([]u8)ev.data, scratch)
	if perr != .None { return .Failed, "", perr }
	if resp.has_method || !resp.has_id || !rpc_id_matches(resp.id_raw, expected_id) { return .Ignore, "", .None }
	if resp.has_error {
		record_rpc_error(c, resp.error_code, resp.error_message)
		return .Failed, "", .Rpc_Error
	}
	if !resp.has_result { return .Failed, "", .Protocol_Error }
	cloned, cerr := strings.clone(transmute(string)resp.result_raw, allocator)
	if cerr != nil { return .Failed, "", .Out_Of_Memory }
	return .Found, cloned, .None
}

@(private, require_results)
http_read_sse_response :: proc(c: ^Http_Client, res: ^http.Result, expected_id: u64, allocator: runtime.Allocator) -> (string, Error) {
	p: sse.Parser
	sse.parser_init(&p, {}, allocator)
	defer sse.parser_destroy(&p)
	scratch: Parse_Scratch
	parse_scratch_init(&scratch, allocator)
	defer parse_scratch_destroy(&scratch)
	finished := false
	for {
		if !finished {
			chunk, has_chunk := http.body_next(res)
			if has_chunk {
				if ferr := sse.parser_feed(&p, chunk); ferr != .None { return "", .Sse_Error }
			} else {
				if res.body.err != nil { return "", map_http_error(res.body.err) }
				if ferr := sse.parser_finish(&p); ferr != .None { return "", .Sse_Error }
				finished = true
			}
		}
		for {
			ev: sse.Event
			ok, perr := sse.parser_next(&p, &ev)
			if ok {
				action, result, eerr := sse_handle_event(c, ev, expected_id, &scratch, allocator)
				if action == .Found { return result, .None }
				if action == .Failed { return "", eerr }
				continue
			}
			if perr == .Eof { return "", .Protocol_Error }
			if perr != .None { return "", .Sse_Error }
			break
		}
		if finished { return "", .Protocol_Error }
	}
}

@(private, require_results)
http_send_post :: proc(c: ^Http_Client, body: []u8, allocator: runtime.Allocator, expected_id: u64, expects_body: bool) -> (string, Error) {
	if c == nil || len(c.url) == 0 || c.allocator.procedure == nil { return "", .Invalid_Argument }
	headers, herr := build_request_headers(c, allocator)
	if herr != .None { return "", herr }
	defer delete(headers, allocator)
	opts := c.options.http_options
	opts.headers = headers
	res, rerr := http.request(.POST, c.url, body, opts, allocator)
	if rerr != nil { return "", map_http_error(rerr) }
	defer http.result_destroy(&res)
	c.last_http_status = res.status
	if value, found := find_header_value(res.headers, "Mcp-Session-Id"); found {
		if serr := replace_session_id(c, value); serr != .None { return "", serr }
	}
	if res.status < 200 || res.status >= 300 { return "", .Http_Error }
	if !expects_body { return "", .None }
	media, present := response_media_type(res.headers)
	if present && http.eq_ignore_case(media, sse.CONTENT_TYPE) { return http_read_sse_response(c, &res, expected_id, allocator) }
	if present && !http.eq_ignore_case(media, "application/json") { return "", .Protocol_Error }
	return http_read_json_response(c, &res, expected_id, allocator)
}

// http_call_raw sends one JSON-RPC request and returns the owned raw result
// JSON text. params_json empty omits params; otherwise it must be valid JSON.
@(require_results)
http_call_raw :: proc(c: ^Http_Client, method: string, params_json: string, allocator := context.allocator) -> (result_json: string, err: Error) {
	if c == nil || len(method) == 0 || c.allocator.procedure == nil { return "", .Invalid_Argument }
	if len(params_json) > 0 && !validate_whole_json(transmute([]u8)params_json) { return "", .Invalid_Json }
	alloc := resolve_alloc(allocator)
	id := client_next_id(c)
	body, berr := build_rpc_message(alloc, method, params_json, id, true)
	if berr != .None { return "", berr }
	defer delete(body)
	return http_send_post(c, body[:], alloc, id, true)
}

// http_notify sends one JSON-RPC notification (no id); any 2xx reply is
// accepted without parsing a response body.
@(require_results)
http_notify :: proc(c: ^Http_Client, method: string, params_json: string = "", allocator := context.allocator) -> Error {
	if c == nil || len(method) == 0 || c.allocator.procedure == nil { return .Invalid_Argument }
	if len(params_json) > 0 && !validate_whole_json(transmute([]u8)params_json) { return .Invalid_Json }
	alloc := resolve_alloc(allocator)
	body, berr := build_rpc_message(alloc, method, params_json, 0, false)
	if berr != .None { return berr }
	defer delete(body)
	_, err := http_send_post(c, body[:], alloc, 0, false)
	return err
}

// http_initialize runs the MCP initialize request and then sends the
// notifications/initialized notification. It returns the raw initialize
// result and stores any Mcp-Session-Id response header.
@(require_results)
http_initialize :: proc(c: ^Http_Client, allocator := context.allocator) -> (result_json: string, err: Error) {
	if c == nil || c.allocator.procedure == nil { return "", .Invalid_Argument }
	alloc := resolve_alloc(allocator)
	name := c.options.client_name
	if len(name) == 0 { name = "onaz-mcp-client" }
	version := c.options.client_version
	if len(version) == 0 { version = "0.1.0" }
	params: [dynamic]u8
	params.allocator = alloc
	defer delete(params)
	ok := json_append_raw(&params, `{"protocolVersion":`) &&
		json_append_string(&params, PROTOCOL_VERSION) &&
		json_append_raw(&params, `,"capabilities":{},"clientInfo":{"name":`) &&
		json_append_string(&params, name) &&
		json_append_raw(&params, `,"version":`) &&
		json_append_string(&params, version) &&
		json_append_raw(&params, `}}`)
	if !ok { return "", .Out_Of_Memory }
	result, call_err := http_call_raw(c, METHOD_INITIALIZE, string(params[:]), alloc)
	if call_err != .None { return "", call_err }
	if nerr := http_notify(c, METHOD_INITIALIZED_NOTIFICATION, "", alloc); nerr != .None {
		delete(result, alloc)
		return "", nerr
	}
	c.initialized = true
	return result, .None
}

// http_list_tools calls tools/list and returns the raw result JSON.
@(require_results)
http_list_tools :: proc(c: ^Http_Client, allocator := context.allocator) -> (string, Error) {
	return http_call_raw(c, METHOD_TOOLS_LIST, "", resolve_alloc(allocator))
}

// http_call_tool calls tools/call with arguments_json (default "{}").
@(require_results)
http_call_tool :: proc(c: ^Http_Client, name: string, arguments_json: string = "{}", allocator := context.allocator) -> (string, Error) {
	if c == nil || len(name) == 0 { return "", .Invalid_Argument }
	alloc := resolve_alloc(allocator)
	args := arguments_json
	if len(args) == 0 { args = "{}" }
	params: [dynamic]u8
	params.allocator = alloc
	defer delete(params)
	ok := json_append_raw(&params, `{"name":`) &&
		json_append_string(&params, name) &&
		json_append_raw(&params, `,"arguments":`) &&
		json_append_raw(&params, args) &&
		json_append_byte(&params, '}')
	if !ok { return "", .Out_Of_Memory }
	return http_call_raw(c, METHOD_TOOLS_CALL, string(params[:]), alloc)
}

// http_list_resources calls resources/list and returns the raw result JSON.
@(require_results)
http_list_resources :: proc(c: ^Http_Client, allocator := context.allocator) -> (string, Error) {
	return http_call_raw(c, METHOD_RESOURCES_LIST, "", resolve_alloc(allocator))
}

// http_read_resource calls resources/read for uri and returns the raw result.
@(require_results)
http_read_resource :: proc(c: ^Http_Client, uri: string, allocator := context.allocator) -> (string, Error) {
	if c == nil || len(uri) == 0 { return "", .Invalid_Argument }
	alloc := resolve_alloc(allocator)
	params: [dynamic]u8
	params.allocator = alloc
	defer delete(params)
	ok := json_append_raw(&params, `{"uri":`) &&
		json_append_string(&params, uri) &&
		json_append_byte(&params, '}')
	if !ok { return "", .Out_Of_Memory }
	return http_call_raw(c, METHOD_RESOURCES_READ, string(params[:]), alloc)
}

// http_list_prompts calls prompts/list and returns the raw result JSON.
@(require_results)
http_list_prompts :: proc(c: ^Http_Client, allocator := context.allocator) -> (string, Error) {
	return http_call_raw(c, METHOD_PROMPTS_LIST, "", resolve_alloc(allocator))
}

// http_get_prompt calls prompts/get with arguments_json (default "{}").
@(require_results)
http_get_prompt :: proc(c: ^Http_Client, name: string, arguments_json: string = "{}", allocator := context.allocator) -> (string, Error) {
	if c == nil || len(name) == 0 { return "", .Invalid_Argument }
	alloc := resolve_alloc(allocator)
	args := arguments_json
	if len(args) == 0 { args = "{}" }
	params: [dynamic]u8
	params.allocator = alloc
	defer delete(params)
	ok := json_append_raw(&params, `{"name":`) &&
		json_append_string(&params, name) &&
		json_append_raw(&params, `,"arguments":`) &&
		json_append_raw(&params, args) &&
		json_append_byte(&params, '}')
	if !ok { return "", .Out_Of_Memory }
	return http_call_raw(c, METHOD_PROMPTS_GET, string(params[:]), alloc)
}

// http_ping sends ping and discards its empty result object.
@(require_results)
http_ping :: proc(c: ^Http_Client, allocator := context.allocator) -> Error {
	alloc := resolve_alloc(allocator)
	result, err := http_call_raw(c, METHOD_PING, "", alloc)
	if err != .None { return err }
	delete(result, alloc)
	return .None
}
