package mcp

// Sans-I/O JSON-RPC 2.0 / MCP framing, zero-DOM Cursor parsing, and raw
// result writers shared by the server core and the HTTP client.

import "base:runtime"
import "core:strconv"
import njson "onaz:encoding/njson"

// Standard JSON-RPC 2.0 error codes.
JSONRPC_PARSE_ERROR :: i64(-32700)
JSONRPC_INVALID_REQUEST :: i64(-32600)
JSONRPC_METHOD_NOT_FOUND :: i64(-32601)
JSONRPC_INVALID_PARAMS :: i64(-32602)
JSONRPC_INTERNAL_ERROR :: i64(-32603)

// MCP method names implemented by this package.
METHOD_INITIALIZE :: "initialize"
METHOD_INITIALIZED_NOTIFICATION :: "notifications/initialized"
METHOD_PING :: "ping"
METHOD_TOOLS_LIST :: "tools/list"
METHOD_TOOLS_CALL :: "tools/call"
METHOD_RESOURCES_LIST :: "resources/list"
METHOD_RESOURCES_READ :: "resources/read"
METHOD_PROMPTS_LIST :: "prompts/list"
METHOD_PROMPTS_GET :: "prompts/get"
METHOD_PROGRESS_NOTIFICATION :: "notifications/progress"

@(private)
Parse_Scratch :: struct {
	key:    [dynamic]u8,
	method: [dynamic]u8,
	value:  [dynamic]u8,
}

@(private)
parse_scratch_init :: proc(s: ^Parse_Scratch, allocator: runtime.Allocator) {
	s^ = {}
	s.key.allocator = allocator
	s.method.allocator = allocator
	s.value.allocator = allocator
}

@(private)
parse_scratch_destroy :: proc(s: ^Parse_Scratch) {
	if s == nil {
		return
	}
	delete(s.key)
	delete(s.method)
	delete(s.value)
	s^ = {}
}

@(private, require_results)
json_append_raw :: proc(out: ^[dynamic]u8, text: string) -> bool {
	if len(text) == 0 {
		return true
	}
	_, aerr := append(out, ..transmute([]u8)text)
	return aerr == nil
}

@(private, require_results)
json_append_byte :: proc(out: ^[dynamic]u8, c: u8) -> bool {
	_, aerr := append(out, c)
	return aerr == nil
}

@(private, require_results)
json_append_i64 :: proc(out: ^[dynamic]u8, value: i64) -> bool {
	buf: [24]u8
	text, _ := strconv.write_int(buf[:], value, 10)
	return json_append_raw(out, text)
}

@(private, require_results)
json_append_u64 :: proc(out: ^[dynamic]u8, value: u64) -> bool {
	buf: [24]u8
	text, _ := strconv.write_uint(buf[:], value, 10)
	return json_append_raw(out, text)
}

@(private, require_results)
json_append_string :: proc(out: ^[dynamic]u8, s: string) -> bool {
	if !json_append_byte(out, '"') {
		return false
	}
	run_start := 0
	for i in 0 ..< len(s) {
		c := s[i]
		if c != '"' && c != '\\' && c >= 0x20 {
			continue
		}
		if i > run_start {
			if _, aerr := append(out, ..transmute([]u8)s[run_start:i]); aerr != nil {
				return false
			}
		}
		ok := true
		switch c {
		case '"':
			ok = json_append_raw(out, `\"`)
		case '\\':
			ok = json_append_raw(out, `\\`)
		case 0x08:
			ok = json_append_raw(out, `\b`)
		case 0x0c:
			ok = json_append_raw(out, `\f`)
		case '\n':
			ok = json_append_raw(out, `\n`)
		case '\r':
			ok = json_append_raw(out, `\r`)
		case '\t':
			ok = json_append_raw(out, `\t`)
		case:
			hex := "0123456789abcdef"
			esc: [6]u8 = {'\\', 'u', '0', '0', hex[c >> 4], hex[c & 0x0f]}
			_, aerr := append(out, ..esc[:])
			ok = aerr == nil
		}
		if !ok {
			return false
		}
		run_start = i + 1
	}
	if run_start < len(s) {
		if _, aerr := append(out, ..transmute([]u8)s[run_start:]); aerr != nil {
			return false
		}
	}
	return json_append_byte(out, '"')
}

@(private, require_results)
validate_whole_json :: proc(raw: []u8) -> bool {
	if len(raw) == 0 {
		return false
	}
	c := njson.cursor_init(raw)
	if err := njson.cursor_skip(&c); err.code != .None {
		return false
	}
	return njson.cursor_finish_trailing(&c).code == .None
}

@(private, require_results)
validate_json_kind :: proc(raw: []u8, want: njson.Kind) -> bool {
	if len(raw) == 0 {
		return false
	}
	c := njson.cursor_init(raw)
	kind, kerr := njson.cursor_peek_kind(&c)
	if kerr.code != .None || kind != want {
		return false
	}
	if njson.cursor_skip(&c).code != .None {
		return false
	}
	return njson.cursor_finish_trailing(&c).code == .None
}

@(private, require_results)
contains_crlf :: proc(raw: []u8) -> bool {
	for b in raw {
		if b == '\n' || b == '\r' {
			return true
		}
	}
	return false
}

// write_tool_text_result appends one MCP tools/call text result object.
@(require_results)
write_tool_text_result :: proc(out: ^[dynamic]u8, text: string, is_error := false) -> Error {
	if out == nil {
		return .Invalid_Argument
	}
	if !json_append_raw(out, `{"content":[{"type":"text","text":`) {
		return .Out_Of_Memory
	}
	if !json_append_string(out, text) {
		return .Out_Of_Memory
	}
	if !json_append_raw(out, `}]`) {
		return .Out_Of_Memory
	}
	if is_error && !json_append_raw(out, `,"isError":true`) {
		return .Out_Of_Memory
	}
	if !json_append_byte(out, '}') {
		return .Out_Of_Memory
	}
	return .None
}

// write_resource_text_result appends one MCP resources/read contents result.
@(require_results)
write_resource_text_result :: proc(out: ^[dynamic]u8, uri, mime_type, text: string) -> Error {
	if out == nil {
		return .Invalid_Argument
	}
	if !json_append_raw(out, `{"contents":[{"uri":`) {
		return .Out_Of_Memory
	}
	if !json_append_string(out, uri) {
		return .Out_Of_Memory
	}
	if len(mime_type) > 0 {
		if !json_append_raw(out, `,"mimeType":`) {
			return .Out_Of_Memory
		}
		if !json_append_string(out, mime_type) {
			return .Out_Of_Memory
		}
	}
	if !json_append_raw(out, `,"text":`) {
		return .Out_Of_Memory
	}
	if !json_append_string(out, text) {
		return .Out_Of_Memory
	}
	if !json_append_raw(out, `}]}`) {
		return .Out_Of_Memory
	}
	return .None
}

// write_prompt_text_result appends one single-message MCP prompts/get result.
@(require_results)
write_prompt_text_result :: proc(out: ^[dynamic]u8, description, role, text: string) -> Error {
	if out == nil {
		return .Invalid_Argument
	}
	if !json_append_raw(out, `{"description":`) {
		return .Out_Of_Memory
	}
	if !json_append_string(out, description) {
		return .Out_Of_Memory
	}
	if !json_append_raw(out, `,"messages":[{"role":`) {
		return .Out_Of_Memory
	}
	if !json_append_string(out, role) {
		return .Out_Of_Memory
	}
	if !json_append_raw(out, `,"content":{"type":"text","text":`) {
		return .Out_Of_Memory
	}
	if !json_append_string(out, text) {
		return .Out_Of_Memory
	}
	if !json_append_raw(out, `}}]}`) {
		return .Out_Of_Memory
	}
	return .None
}

@(private)
cursor_peek_ok :: proc(c: ^njson.Cursor) -> (njson.Kind, bool) {
	k, err := njson.cursor_peek_kind(c)
	return k, err.code == .None
}

@(private)
Rpc_Request :: struct {
	has_id:     bool,
	id_raw:     []u8,
	method:     string,
	params_raw: []u8,
	has_params: bool,
}

@(private)
Req_State :: struct {
	has_jsonrpc: bool,
	jsonrpc_ok:  bool,
	has_method:  bool,
	envelope_ok: bool,
}

@(private, require_results)
parse_request_field :: proc(c: ^njson.Cursor, key: string, req: ^Rpc_Request, scratch: ^Parse_Scratch, st: ^Req_State) -> Error {
	switch key {
	case "jsonrpc":
		kind, ok := cursor_peek_ok(c)
		if !ok { return .Invalid_Json }
		if kind != .String {
			st.envelope_ok = false
			if njson.cursor_skip(c).code != .None { return .Invalid_Json }
			return .None
		}
		val, _, serr := njson.cursor_read_string(c, &scratch.value)
		if serr.code != .None { return .Invalid_Json }
		st.has_jsonrpc = true
		st.jsonrpc_ok = val == "2.0"
	case "id":
		kind, ok := cursor_peek_ok(c)
		if !ok { return .Invalid_Json }
		if kind != .String && kind != .Float && kind != .Null {
			st.envelope_ok = false
			if njson.cursor_skip(c).code != .None { return .Invalid_Json }
			return .None
		}
		raw, rerr := njson.cursor_read_raw(c)
		if rerr.code != .None { return .Invalid_Json }
		req.has_id = true
		req.id_raw = raw
	case "method":
		kind, ok := cursor_peek_ok(c)
		if !ok { return .Invalid_Json }
		if kind != .String {
			st.envelope_ok = false
			if njson.cursor_skip(c).code != .None { return .Invalid_Json }
			return .None
		}
		val, _, serr := njson.cursor_read_string(c, &scratch.method)
		if serr.code != .None { return .Invalid_Json }
		st.has_method = true
		req.method = val
	case "params":
		raw, rerr := njson.cursor_read_raw(c)
		if rerr.code != .None { return .Invalid_Json }
		req.has_params = true
		req.params_raw = raw
	case:
		if njson.cursor_skip(c).code != .None { return .Invalid_Json }
	}
	return .None
}

@(private, require_results)
parse_rpc_request :: proc(data: []u8, scratch: ^Parse_Scratch) -> (req: Rpc_Request, err: Error) {
	if len(data) == 0 { return {}, .Invalid_Json }
	c := njson.cursor_init(data)
	kind, kok := cursor_peek_ok(&c)
	if !kok { return {}, .Invalid_Json }
	if kind != .Object {
		if njson.cursor_skip(&c).code != .None { return {}, .Invalid_Json }
		return {}, .Protocol_Error
	}
	if njson.cursor_enter_object(&c).code != .None { return {}, .Invalid_Json }
	st := Req_State{envelope_ok = true}
	first := true
	for {
		key, has_more, ferr := njson.cursor_next_field(&c, &first, &scratch.key)
		if ferr.code != .None { return {}, .Invalid_Json }
		if !has_more { break }
		if perr := parse_request_field(&c, key, &req, scratch, &st); perr != .None { return {}, perr }
	}
	if njson.cursor_finish_trailing(&c).code != .None { return {}, .Invalid_Json }
	if !st.envelope_ok || !st.has_jsonrpc || !st.jsonrpc_ok || !st.has_method { return {}, .Protocol_Error }
	return req, .None
}

@(private)
Rpc_Response :: struct {
	has_id:        bool,
	id_raw:        []u8,
	has_method:    bool,
	has_result:    bool,
	result_raw:    []u8,
	has_error:     bool,
	error_code:    i64,
	error_message: string,
}

@(private, require_results)
parse_response_error_object :: proc(c: ^njson.Cursor, resp: ^Rpc_Response, scratch: ^Parse_Scratch, envelope_ok: ^bool) -> Error {
	if njson.cursor_enter_object(c).code != .None { return .Protocol_Error }
	first := true
	has_code := false
	has_message := false
	resp.has_error = true
	for {
		key, has_more, ferr := njson.cursor_next_field(c, &first, &scratch.key)
		if ferr.code != .None { return .Invalid_Json }
		if !has_more { break }
		switch key {
		case "code":
			kind, ok := cursor_peek_ok(c)
			if !ok { return .Invalid_Json }
			if kind != .Float {
				envelope_ok^ = false
				if njson.cursor_skip(c).code != .None { return .Invalid_Json }
				continue
			}
			val, cerr := njson.cursor_read_i64(c)
			if cerr.code != .None { return .Protocol_Error }
			resp.error_code = val
			has_code = true
		case "message":
			kind, ok := cursor_peek_ok(c)
			if !ok { return .Invalid_Json }
			if kind != .String {
				envelope_ok^ = false
				if njson.cursor_skip(c).code != .None { return .Invalid_Json }
				continue
			}
			val, _, serr := njson.cursor_read_string(c, &scratch.value)
			if serr.code != .None { return .Invalid_Json }
			resp.error_message = val
			has_message = true
		case:
			if njson.cursor_skip(c).code != .None { return .Invalid_Json }
		}
	}
	if !has_code || !has_message { envelope_ok^ = false }
	return .None
}

@(private, require_results)
parse_rpc_response :: proc(data: []u8, scratch: ^Parse_Scratch) -> (resp: Rpc_Response, err: Error) {
	if len(data) == 0 { return {}, .Invalid_Json }
	c := njson.cursor_init(data)
	kind, kok := cursor_peek_ok(&c)
	if !kok { return {}, .Invalid_Json }
	if kind != .Object {
		if njson.cursor_skip(&c).code != .None { return {}, .Invalid_Json }
		return {}, .Protocol_Error
	}
	if njson.cursor_enter_object(&c).code != .None { return {}, .Invalid_Json }
	first := true
	envelope_ok := true
	for {
		key, has_more, ferr := njson.cursor_next_field(&c, &first, &scratch.key)
		if ferr.code != .None { return {}, .Invalid_Json }
		if !has_more { break }
		switch key {
		case "id":
			ikind, ok := cursor_peek_ok(&c)
			if !ok { return {}, .Invalid_Json }
			if ikind != .String && ikind != .Float && ikind != .Null {
				envelope_ok = false
				if njson.cursor_skip(&c).code != .None { return {}, .Invalid_Json }
				continue
			}
			raw, rerr := njson.cursor_read_raw(&c)
			if rerr.code != .None { return {}, .Invalid_Json }
			resp.has_id = true
			resp.id_raw = raw
		case "result":
			raw, rerr := njson.cursor_read_raw(&c)
			if rerr.code != .None { return {}, .Invalid_Json }
			resp.has_result = true
			resp.result_raw = raw
		case "error":
			if eerr := parse_response_error_object(&c, &resp, scratch, &envelope_ok); eerr != .None { return {}, eerr }
		case "method":
			resp.has_method = true
			if njson.cursor_skip(&c).code != .None { return {}, .Invalid_Json }
		case:
			if njson.cursor_skip(&c).code != .None { return {}, .Invalid_Json }
		}
	}
	if njson.cursor_finish_trailing(&c).code != .None { return {}, .Invalid_Json }
	if !envelope_ok || (resp.has_result && resp.has_error) { return {}, .Protocol_Error }
	return resp, .None
}

@(private, require_results)
rpc_id_matches :: proc(raw: []u8, expected: u64) -> bool {
	if len(raw) == 0 { return false }
	c := njson.cursor_init(raw)
	kind, kok := cursor_peek_ok(&c)
	if !kok || kind != .Float { return false }
	value, verr := njson.cursor_read_u64(&c)
	if verr.code != .None { return false }
	if njson.cursor_finish_trailing(&c).code != .None { return false }
	return value == expected
}
