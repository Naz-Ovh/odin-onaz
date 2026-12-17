package mcp

// Sans-I/O MCP server registry and request dispatcher. server_handle_line
// works identically over stdio, Streamable HTTP POST, and in-memory tests.

import "base:runtime"
import njson "onaz:encoding/njson"

DEFAULT_SERVER_NAME :: "onaz-mcp"
DEFAULT_SERVER_VERSION :: "0.1.0"
DEFAULT_INPUT_SCHEMA :: `{"type":"object"}`

// Server is a valid zero-init registry of tools, resources and prompts.
// Definitions borrow their strings for the server lifetime. Calls are
// single-threaded; server_handle_line is not concurrent-safe.
Server :: struct {
	tools:          [dynamic]Tool_Def,
	resources:      [dynamic]Resource_Def,
	prompts:        [dynamic]Prompt_Def,
	result_buf:     [dynamic]u8,
	allocator:      runtime.Allocator,
	initialized:    bool,
	server_name:    string,
	server_version: string,
}

@(private)
server_ensure_alloc :: proc(srv: ^Server) {
	if srv.allocator.procedure == nil { srv.allocator = context.allocator }
	if srv.tools.allocator.procedure == nil { srv.tools.allocator = srv.allocator }
	if srv.resources.allocator.procedure == nil { srv.resources.allocator = srv.allocator }
	if srv.prompts.allocator.procedure == nil { srv.prompts.allocator = srv.allocator }
	if srv.result_buf.allocator.procedure == nil { srv.result_buf.allocator = srv.allocator }
}

// server_init prepares srv with allocator. A zero Server also works.
server_init :: proc(srv: ^Server, allocator := context.allocator) {
	if srv == nil { return }
	srv^ = {}
	alloc := allocator
	if alloc.procedure == nil { alloc = context.allocator }
	srv.allocator = alloc
	srv.tools.allocator = alloc
	srv.resources.allocator = alloc
	srv.prompts.allocator = alloc
	srv.result_buf.allocator = alloc
}

// server_destroy releases the registry slices and scratch buffer.
server_destroy :: proc(srv: ^Server) {
	if srv == nil { return }
	delete(srv.tools)
	delete(srv.resources)
	delete(srv.prompts)
	delete(srv.result_buf)
	srv^ = {}
}

// server_add_tool registers a tool, rejecting empty names, nil handlers,
// invalid schemas and duplicate names.
@(require_results)
server_add_tool :: proc(srv: ^Server, def: Tool_Def) -> Error {
	if srv == nil || len(def.name) == 0 || def.handler == nil { return .Invalid_Argument }
	server_ensure_alloc(srv)
	entry := def
	if len(entry.input_schema_json) == 0 {
		entry.input_schema_json = DEFAULT_INPUT_SCHEMA
	} else if contains_crlf(transmute([]u8)entry.input_schema_json) || !validate_json_kind(transmute([]u8)entry.input_schema_json, .Object) {
		return .Invalid_Argument
	}
	for existing in srv.tools {
		if existing.name == entry.name { return .Invalid_Argument }
	}
	if _, aerr := append(&srv.tools, entry); aerr != nil { return .Out_Of_Memory }
	return .None
}

// server_add_resource registers a resource, rejecting duplicate URIs.
@(require_results)
server_add_resource :: proc(srv: ^Server, def: Resource_Def) -> Error {
	if srv == nil || len(def.uri) == 0 || len(def.name) == 0 || def.handler == nil { return .Invalid_Argument }
	server_ensure_alloc(srv)
	for existing in srv.resources {
		if existing.uri == def.uri { return .Invalid_Argument }
	}
	if _, aerr := append(&srv.resources, def); aerr != nil { return .Out_Of_Memory }
	return .None
}

// server_add_prompt registers a prompt, rejecting duplicate names and empty
// argument names.
@(require_results)
server_add_prompt :: proc(srv: ^Server, def: Prompt_Def) -> Error {
	if srv == nil || len(def.name) == 0 || def.handler == nil { return .Invalid_Argument }
	for arg in def.arguments {
		if len(arg.name) == 0 { return .Invalid_Argument }
	}
	server_ensure_alloc(srv)
	for existing in srv.prompts {
		if existing.name == def.name { return .Invalid_Argument }
	}
	if _, aerr := append(&srv.prompts, def); aerr != nil { return .Out_Of_Memory }
	return .None
}

@(private)
dynamic_allocator :: proc(out: ^[dynamic]u8) -> runtime.Allocator {
	if out != nil && out.allocator.procedure != nil { return out.allocator }
	return context.allocator
}

@(private)
truncate_out :: proc(out: ^[dynamic]u8, length: int) {
	if out != nil && len(out^) > length { _ = resize(out, length) }
}

@(private, require_results)
append_field_string :: proc(buf: ^[dynamic]u8, prefix, value: string) -> bool {
	return json_append_raw(buf, prefix) && json_append_string(buf, value)
}

@(private, require_results)
write_result_reply :: proc(out: ^[dynamic]u8, id_raw: []u8, result_raw: []u8) -> bool {
	if !json_append_raw(out, `{"jsonrpc":"2.0","id":`) { return false }
	if len(id_raw) > 0 {
		if _, aerr := append(out, ..id_raw); aerr != nil { return false }
	} else if !json_append_raw(out, "null") {
		return false
	}
	if !json_append_raw(out, `,"result":`) { return false }
	if _, aerr := append(out, ..result_raw); aerr != nil { return false }
	return json_append_byte(out, '}')
}

@(private, require_results)
write_error_reply :: proc(out: ^[dynamic]u8, id_raw: []u8, code: i64, message: string) -> bool {
	if !json_append_raw(out, `{"jsonrpc":"2.0","id":`) { return false }
	if len(id_raw) > 0 {
		if _, aerr := append(out, ..id_raw); aerr != nil { return false }
	} else if !json_append_raw(out, "null") {
		return false
	}
	if !json_append_raw(out, `,"error":{"code":`) || !json_append_i64(out, code) { return false }
	if !json_append_raw(out, `,"message":`) || !json_append_string(out, message) { return false }
	return json_append_raw(out, `}}`)
}

@(private)
Dispatch_Error :: struct {
	code:    i64,
	message: string,
	err:     Error,
}

@(private, require_results)
dispatch_error :: proc(code: i64, message: string, err: Error) -> Dispatch_Error {
	return Dispatch_Error{code = code, message = message, err = err}
}

@(private, require_results)
dispatch_oom :: proc() -> Dispatch_Error {
	return dispatch_error(JSONRPC_INTERNAL_ERROR, "Internal error", .Out_Of_Memory)
}

@(private, require_results)
dispatch_invalid_params :: proc() -> Dispatch_Error {
	return dispatch_error(JSONRPC_INVALID_PARAMS, "Invalid params", .Invalid_Params)
}

@(private, require_results)
handler_error :: proc(herr: Error) -> Dispatch_Error {
	switch herr {
	case .None: return {}
	case .Invalid_Argument, .Invalid_Params: return dispatch_invalid_params()
	case .Method_Not_Found: return dispatch_error(JSONRPC_METHOD_NOT_FOUND, "Method not found", .Method_Not_Found)
	case .Out_Of_Memory: return dispatch_error(JSONRPC_INTERNAL_ERROR, "Internal error", .Out_Of_Memory)
	case .Invalid_Json, .Protocol_Error, .Rpc_Error, .Http_Error, .Sse_Error, .Closed, .Eof:
		return dispatch_error(JSONRPC_INTERNAL_ERROR, "Internal error", .Rpc_Error)
	}
	return dispatch_error(JSONRPC_INTERNAL_ERROR, "Internal error", .Rpc_Error)
}

@(private, require_results)
validate_handler_output :: proc(srv: ^Server) -> Dispatch_Error {
	raw := srv.result_buf[:]
	if len(raw) == 0 || contains_crlf(raw) || !validate_whole_json(raw) {
		return dispatch_error(JSONRPC_INTERNAL_ERROR, "Internal error", .Rpc_Error)
	}
	return {}
}

@(private, require_results)
params_enter :: proc(params_raw: []u8, has_params: bool) -> (c: njson.Cursor, ok: bool) {
	if !has_params || len(params_raw) == 0 { return {}, false }
	c = njson.cursor_init(params_raw)
	if njson.cursor_enter_object(&c).code != .None { return {}, false }
	return c, true
}

@(private, require_results)
params_read_name_and_args :: proc(params_raw: []u8, has_params: bool, scratch: ^Parse_Scratch, name_out: ^string, args_out: ^[]u8, has_args: ^bool) -> bool {
	c, ok := params_enter(params_raw, has_params)
	if !ok { return false }
	first := true
	for {
		key, has_more, ferr := njson.cursor_next_field(&c, &first, &scratch.key)
		if ferr.code != .None { return false }
		if !has_more { break }
		switch key {
		case "name":
			kind, kok := cursor_peek_ok(&c)
			if !kok || kind != .String { return false }
			val, _, serr := njson.cursor_read_string(&c, &scratch.value)
			if serr.code != .None { return false }
			name_out^ = val
		case "arguments":
			kind, kok := cursor_peek_ok(&c)
			if !kok || kind != .Object { return false }
			raw, rerr := njson.cursor_read_raw(&c)
			if rerr.code != .None { return false }
			args_out^ = raw
			has_args^ = true
		case:
			if njson.cursor_skip(&c).code != .None { return false }
		}
	}
	return len(name_out^) > 0
}

@(private, require_results)
params_read_uri :: proc(params_raw: []u8, has_params: bool, scratch: ^Parse_Scratch, uri_out: ^string) -> bool {
	c, ok := params_enter(params_raw, has_params)
	if !ok { return false }
	first := true
	for {
		key, has_more, ferr := njson.cursor_next_field(&c, &first, &scratch.key)
		if ferr.code != .None { return false }
		if !has_more { break }
		if key == "uri" {
			kind, kok := cursor_peek_ok(&c)
			if !kok || kind != .String { return false }
			val, _, serr := njson.cursor_read_string(&c, &scratch.value)
			if serr.code != .None { return false }
			uri_out^ = val
		} else if njson.cursor_skip(&c).code != .None {
			return false
		}
	}
	return len(uri_out^) > 0
}

@(private, require_results)
json_object_has_field :: proc(raw: []u8, field: string, scratch: ^Parse_Scratch) -> bool {
	c := njson.cursor_init(raw)
	if njson.cursor_enter_object(&c).code != .None { return false }
	first := true
	for {
		key, has_more, ferr := njson.cursor_next_field(&c, &first, &scratch.key)
		if ferr.code != .None { return false }
		if !has_more { return false }
		if key == field { return true }
		if njson.cursor_skip(&c).code != .None { return false }
	}
}

@(private, require_results)
validate_prompt_args :: proc(def: ^Prompt_Def, args_raw: []u8, scratch: ^Parse_Scratch) -> bool {
	for arg in def.arguments {
		if !arg.required { continue }
		if !json_object_has_field(args_raw, arg.name, scratch) { return false }
	}
	return true
}

@(private, require_results)
dispatch_initialize :: proc(srv: ^Server) -> Dispatch_Error {
	buf := &srv.result_buf
	clear(buf)
	name := srv.server_name
	if len(name) == 0 { name = DEFAULT_SERVER_NAME }
	version := srv.server_version
	if len(version) == 0 { version = DEFAULT_SERVER_VERSION }
	if !json_append_raw(buf, `{"protocolVersion":"`+PROTOCOL_VERSION+`","capabilities":{"tools":{"listChanged":false},"resources":{"subscribe":false,"listChanged":false},"prompts":{"listChanged":false}},"serverInfo":{"name":`) {
		return dispatch_oom()
	}
	if !json_append_string(buf, name) { return dispatch_oom() }
	if !append_field_string(buf, `,"version":`, version) { return dispatch_oom() }
	if !json_append_raw(buf, `}}`) { return dispatch_oom() }
	return {}
}

@(private, require_results)
dispatch_ping :: proc(srv: ^Server) -> Dispatch_Error {
	clear(&srv.result_buf)
	if !json_append_raw(&srv.result_buf, "{}") { return dispatch_oom() }
	return {}
}

@(private, require_results)
append_tool_json :: proc(buf: ^[dynamic]u8, def: Tool_Def) -> bool {
	if !append_field_string(buf, `{"name":`, def.name) { return false }
	if !append_field_string(buf, `,"description":`, def.description) { return false }
	if !json_append_raw(buf, `,"inputSchema":`) { return false }
	if !json_append_raw(buf, def.input_schema_json) { return false }
	return json_append_byte(buf, '}')
}

@(private, require_results)
dispatch_tools_list :: proc(srv: ^Server) -> Dispatch_Error {
	buf := &srv.result_buf
	clear(buf)
	if !json_append_raw(buf, `{"tools":[`) { return dispatch_oom() }
	for i in 0 ..< len(srv.tools) {
		if i > 0 && !json_append_byte(buf, ',') { return dispatch_oom() }
		if !append_tool_json(buf, srv.tools[i]) { return dispatch_oom() }
	}
	if !json_append_raw(buf, `]}`) { return dispatch_oom() }
	return {}
}

@(private, require_results)
dispatch_tools_call :: proc(srv: ^Server, req: ^Rpc_Request, scratch: ^Parse_Scratch) -> Dispatch_Error {
	name := ""
	args_raw: []u8
	has_args := false
	if !params_read_name_and_args(req.params_raw, req.has_params, scratch, &name, &args_raw, &has_args) {
		return dispatch_invalid_params()
	}
	found: ^Tool_Def = nil
	for i in 0 ..< len(srv.tools) {
		if srv.tools[i].name == name { found = &srv.tools[i]; break }
	}
	if found == nil { return dispatch_invalid_params() }
	args := args_raw
	if !has_args { args = transmute([]u8)string("{}") }
	clear(&srv.result_buf)
	if herr := found.handler(found.user_data, args, &srv.result_buf); herr != .None { return handler_error(herr) }
	return validate_handler_output(srv)
}

@(private, require_results)
append_resource_json :: proc(buf: ^[dynamic]u8, def: Resource_Def) -> bool {
	if !append_field_string(buf, `{"uri":`, def.uri) { return false }
	if !append_field_string(buf, `,"name":`, def.name) { return false }
	if !append_field_string(buf, `,"description":`, def.description) { return false }
	if len(def.mime_type) > 0 && !append_field_string(buf, `,"mimeType":`, def.mime_type) { return false }
	return json_append_byte(buf, '}')
}

@(private, require_results)
dispatch_resources_list :: proc(srv: ^Server) -> Dispatch_Error {
	buf := &srv.result_buf
	clear(buf)
	if !json_append_raw(buf, `{"resources":[`) { return dispatch_oom() }
	for i in 0 ..< len(srv.resources) {
		if i > 0 && !json_append_byte(buf, ',') { return dispatch_oom() }
		if !append_resource_json(buf, srv.resources[i]) { return dispatch_oom() }
	}
	if !json_append_raw(buf, `]}`) { return dispatch_oom() }
	return {}
}

@(private, require_results)
dispatch_resources_read :: proc(srv: ^Server, req: ^Rpc_Request, scratch: ^Parse_Scratch) -> Dispatch_Error {
	uri := ""
	if !params_read_uri(req.params_raw, req.has_params, scratch, &uri) { return dispatch_invalid_params() }
	found: ^Resource_Def = nil
	for i in 0 ..< len(srv.resources) {
		if srv.resources[i].uri == uri { found = &srv.resources[i]; break }
	}
	if found == nil { return dispatch_invalid_params() }
	clear(&srv.result_buf)
	if herr := found.handler(found.user_data, uri, &srv.result_buf); herr != .None { return handler_error(herr) }
	return validate_handler_output(srv)
}

@(private, require_results)
append_prompt_arg_json :: proc(buf: ^[dynamic]u8, arg: Prompt_Arg) -> bool {
	if !append_field_string(buf, `{"name":`, arg.name) { return false }
	if !append_field_string(buf, `,"description":`, arg.description) { return false }
	if !json_append_raw(buf, `,"required":`) { return false }
	if arg.required {
		if !json_append_raw(buf, "true") { return false }
	} else if !json_append_raw(buf, "false") {
		return false
	}
	return true
}

@(private, require_results)
dispatch_prompts_list :: proc(srv: ^Server) -> Dispatch_Error {
	buf := &srv.result_buf
	clear(buf)
	if !json_append_raw(buf, `{"prompts":[`) { return dispatch_oom() }
	for i in 0 ..< len(srv.prompts) {
		if i > 0 && !json_append_byte(buf, ',') { return dispatch_oom() }
		def := srv.prompts[i]
		if !append_field_string(buf, `{"name":`, def.name) { return dispatch_oom() }
		if !append_field_string(buf, `,"description":`, def.description) { return dispatch_oom() }
		if !json_append_raw(buf, `,"arguments":[`) { return dispatch_oom() }
		for j in 0 ..< len(def.arguments) {
			if j > 0 && !json_append_byte(buf, ',') { return dispatch_oom() }
			if !append_prompt_arg_json(buf, def.arguments[j]) { return dispatch_oom() }
		}
		if !json_append_raw(buf, `]}`) { return dispatch_oom() }
	}
	if !json_append_raw(buf, `]}`) { return dispatch_oom() }
	return {}
}

@(private, require_results)
dispatch_prompts_get :: proc(srv: ^Server, req: ^Rpc_Request, scratch: ^Parse_Scratch) -> Dispatch_Error {
	name := ""
	args_raw: []u8
	has_args := false
	if !params_read_name_and_args(req.params_raw, req.has_params, scratch, &name, &args_raw, &has_args) {
		return dispatch_invalid_params()
	}
	found: ^Prompt_Def = nil
	for i in 0 ..< len(srv.prompts) {
		if srv.prompts[i].name == name { found = &srv.prompts[i]; break }
	}
	if found == nil { return dispatch_invalid_params() }
	args := args_raw
	if !has_args { args = transmute([]u8)string("{}") }
	if !validate_prompt_args(found, args, scratch) { return dispatch_invalid_params() }
	clear(&srv.result_buf)
	if herr := found.handler(found.user_data, args, &srv.result_buf); herr != .None { return handler_error(herr) }
	return validate_handler_output(srv)
}

@(private, require_results)
server_dispatch :: proc(srv: ^Server, req: ^Rpc_Request, scratch: ^Parse_Scratch) -> Dispatch_Error {
	switch req.method {
	case METHOD_INITIALIZE: return dispatch_initialize(srv)
	case METHOD_PING: return dispatch_ping(srv)
	case METHOD_TOOLS_LIST: return dispatch_tools_list(srv)
	case METHOD_TOOLS_CALL: return dispatch_tools_call(srv, req, scratch)
	case METHOD_RESOURCES_LIST: return dispatch_resources_list(srv)
	case METHOD_RESOURCES_READ: return dispatch_resources_read(srv, req, scratch)
	case METHOD_PROMPTS_LIST: return dispatch_prompts_list(srv)
	case METHOD_PROMPTS_GET: return dispatch_prompts_get(srv, req, scratch)
	case: return dispatch_error(JSONRPC_METHOD_NOT_FOUND, "Method not found", .Method_Not_Found)
	}
}

// server_handle_line parses one JSON-RPC request/notification and appends
// one compact JSON reply to out when has_reply is true. Replies do not include
// a trailing newline; use write_framed_line for stdio. Notification input
// returns (false, .None). Malformed input still writes the standard JSON-RPC
// error reply and returns the mapped Error alongside has_reply = true.
@(require_results)
server_handle_line :: proc(srv: ^Server, req_json: []u8, out: ^[dynamic]u8) -> (has_reply: bool, err: Error) {
	if srv == nil || out == nil { return false, .Invalid_Argument }
	server_ensure_alloc(srv)
	start := len(out^)
	scratch: Parse_Scratch
	parse_scratch_init(&scratch, dynamic_allocator(out))
	defer parse_scratch_destroy(&scratch)
	req, perr := parse_rpc_request(req_json, &scratch)
	if perr != .None {
		code := JSONRPC_PARSE_ERROR
		msg := "Parse error"
		if perr == .Protocol_Error { code = JSONRPC_INVALID_REQUEST; msg = "Invalid Request" }
		if !write_error_reply(out, nil, code, msg) {
			truncate_out(out, start)
			return false, .Out_Of_Memory
		}
		return true, perr
	}
	if !req.has_id {
		if req.method == METHOD_INITIALIZED_NOTIFICATION { srv.initialized = true }
		return false, .None
	}
	derr := server_dispatch(srv, &req, &scratch)
	if derr.err != .None {
		if !write_error_reply(out, req.id_raw, derr.code, derr.message) {
			truncate_out(out, start)
			return false, .Out_Of_Memory
		}
		return true, derr.err
	}
	if !write_result_reply(out, req.id_raw, srv.result_buf[:]) {
		truncate_out(out, start)
		return false, .Out_Of_Memory
	}
	return true, .None
}
