// Sans-I/O JSON codecs for Anthropic Messages requests, responses and errors.
// Requests append directly with njson scalar writers; responses and SSE payloads
// decode zero-DOM through njson.Cursor.
package anthropic
import "base:runtime"
import "onaz:encoding/njson"
@(private) Json_Writer :: struct {
	buf:    ^[dynamic]u8,
	failed: bool,
}
@(private) jw_put :: proc(w: ^Json_Writer, text: string) {
	if w.failed { return }
	if _, aerr := append(w.buf, ..transmute([]u8)text); aerr != nil { w.failed = true }
}
@(private) jw_byte :: proc(w: ^Json_Writer, b: u8) {
	if w.failed { return }
	if _, aerr := append(w.buf, b); aerr != nil { w.failed = true }
}
@(private) jw_next :: #force_inline proc(w: ^Json_Writer, first: ^bool) {
	if !first^ { jw_byte(w, ',') }
	first^ = false
}
@(private) jw_str :: proc(w: ^Json_Writer, text: string) {
	if w.failed { return }
	if njson.marshal_to_buffer(w.buf, text) != .None { w.failed = true }
}
@(private) jw_i64 :: proc(w: ^Json_Writer, value: i64) {
	if w.failed { return }
	if njson.marshal_to_buffer(w.buf, value) != .None { w.failed = true }
}
@(private) jw_f64 :: proc(w: ^Json_Writer, value: f64) {
	if w.failed { return }
	if njson.marshal_to_buffer(w.buf, value) != .None { w.failed = true }
}
@(private) jw_bool :: proc(w: ^Json_Writer, value: bool) {
	if w.failed { return }
	if njson.marshal_to_buffer(w.buf, value) != .None { w.failed = true }
}
@(private) jw_raw :: proc(w: ^Json_Writer, text: string) {
	jw_put(w, text)
}
@(private) write_cache_control :: proc(w: ^Json_Writer, first: ^bool, cc: Cache_Control) {
	if len(cc.type) == 0 { return }
	jw_next(w, first)
	jw_put(w, `"cache_control":{"type":`)
	jw_str(w, cc.type)
	jw_byte(w, '}')
}
@(private) write_content_block :: proc(w: ^Json_Writer, block: Content_Block) {
	kind := block.type
	if len(kind) == 0 { kind = "text" }
	first := true
	jw_byte(w, '{')
	jw_next(w, &first)
	jw_put(w, `"type":`)
	jw_str(w, kind)
	switch kind {
	case "text":
		jw_next(w, &first)
		jw_put(w, `"text":`)
		jw_str(w, block.text)
	case "tool_use":
		jw_next(w, &first)
		jw_put(w, `"id":`)
		jw_str(w, block.id)
		jw_next(w, &first)
		jw_put(w, `"name":`)
		jw_str(w, block.name)
		jw_next(w, &first)
		jw_put(w, `"input":`)
		if len(block.input_json) > 0 {
			jw_raw(w, block.input_json)
		} else {
			jw_raw(w, "{}")
		}
	case "tool_result":
		jw_next(w, &first)
		jw_put(w, `"tool_use_id":`)
		jw_str(w, block.tool_use_id)
		jw_next(w, &first)
		jw_put(w, `"content":`)
		if len(block.content_blocks) > 0 {
			write_content_blocks(w, block.content_blocks)
		} else {
			jw_str(w, block.content)
		}
		if block.is_error {
			jw_next(w, &first)
			jw_put(w, `"is_error":true`)
		}
	case "thinking":
		jw_next(w, &first)
		jw_put(w, `"thinking":`)
		jw_str(w, block.thinking)
		if len(block.signature) > 0 {
			jw_next(w, &first)
			jw_put(w, `"signature":`)
			jw_str(w, block.signature)
		}
	case "redacted_thinking":
		if len(block.data) > 0 {
			jw_next(w, &first)
			jw_put(w, `"data":`)
			jw_str(w, block.data)
		}
	case:
		if len(block.text) > 0 {
			jw_next(w, &first)
			jw_put(w, `"text":`)
			jw_str(w, block.text)
		}
	}
	write_cache_control(w, &first, block.cache_control)
	jw_byte(w, '}')
}
@(private) write_content_blocks :: proc(w: ^Json_Writer, blocks: []Content_Block) {
	jw_byte(w, '[')
	for block, i in blocks {
		if i > 0 { jw_byte(w, ',') }
		write_content_block(w, block)
	}
	jw_byte(w, ']')
}
@(private) write_message :: proc(w: ^Json_Writer, msg: Message) {
	first := true
	jw_byte(w, '{')
	jw_next(w, &first)
	jw_put(w, `"role":`)
	jw_str(w, msg.role)
	jw_next(w, &first)
	jw_put(w, `"content":`)
	if len(msg.blocks) > 0 {
		write_content_blocks(w, msg.blocks)
	} else {
		jw_str(w, msg.content)
	}
	jw_byte(w, '}')
}
@(private) write_tool_def :: proc(w: ^Json_Writer, tool: Tool_Def) {
	first := true
	jw_byte(w, '{')
	jw_next(w, &first)
	jw_put(w, `"name":`)
	jw_str(w, tool.name)
	if len(tool.description) > 0 {
		jw_next(w, &first)
		jw_put(w, `"description":`)
		jw_str(w, tool.description)
	}
	jw_next(w, &first)
	jw_put(w, `"input_schema":`)
	if len(tool.input_schema) > 0 {
		jw_raw(w, tool.input_schema)
	} else {
		jw_raw(w, `{"type":"object","properties":{}}`)
	}
	write_cache_control(w, &first, tool.cache_control)
	jw_byte(w, '}')
}
@(private) write_request :: proc(w: ^Json_Writer, req: ^Message_Request, include_max_tokens, force_stream: bool) {
	first := true
	jw_byte(w, '{')
	jw_next(w, &first)
	jw_put(w, `"model":`)
	jw_str(w, req.model)
	if include_max_tokens {
		jw_next(w, &first)
		jw_put(w, `"max_tokens":`)
		jw_i64(w, req.max_tokens)
	}
	if len(req.system_blocks) > 0 {
		jw_next(w, &first)
		jw_put(w, `"system":`)
		write_content_blocks(w, req.system_blocks)
	} else if len(req.system) > 0 {
		jw_next(w, &first)
		jw_put(w, `"system":`)
		jw_str(w, req.system)
	}
	jw_next(w, &first)
	jw_put(w, `"messages":[`)
	for msg, i in req.messages {
		if i > 0 { jw_byte(w, ',') }
		write_message(w, msg)
	}
	jw_byte(w, ']')
	if len(req.tools) > 0 {
		jw_next(w, &first)
		jw_put(w, `"tools":[`)
		for tool, i in req.tools {
			if i > 0 { jw_byte(w, ',') }
			write_tool_def(w, tool)
		}
		jw_byte(w, ']')
	}
	if len(req.tool_choice.type) > 0 {
		jw_next(w, &first)
		jw_put(w, `"tool_choice":{"type":`)
		jw_str(w, req.tool_choice.type)
		if len(req.tool_choice.name) > 0 {
			jw_put(w, `,"name":`)
			jw_str(w, req.tool_choice.name)
		}
		if disable, ok := req.tool_choice.disable_parallel_tool_use.?; ok {
			jw_put(w, `,"disable_parallel_tool_use":`)
			jw_bool(w, disable)
		}
		jw_byte(w, '}')
	}
	if value, ok := req.temperature.?; ok {
		jw_next(w, &first)
		jw_put(w, `"temperature":`)
		jw_f64(w, value)
	}
	if value, ok := req.top_p.?; ok {
		jw_next(w, &first)
		jw_put(w, `"top_p":`)
		jw_f64(w, value)
	}
	if value, ok := req.top_k.?; ok {
		jw_next(w, &first)
		jw_put(w, `"top_k":`)
		jw_i64(w, value)
	}
	if len(req.stop_sequences) > 0 {
		jw_next(w, &first)
		jw_put(w, `"stop_sequences":[`)
		for seq, i in req.stop_sequences {
			if i > 0 { jw_byte(w, ',') }
			jw_str(w, seq)
		}
		jw_byte(w, ']')
	}
	if req.stream || force_stream {
		jw_next(w, &first)
		jw_put(w, `"stream":true`)
	}
	if thinking, ok := req.thinking.?; ok && len(thinking.type) > 0 {
		jw_next(w, &first)
		jw_put(w, `"thinking":{"type":`)
		jw_str(w, thinking.type)
		if budget, bok := thinking.budget_tokens.?; bok {
			jw_put(w, `,"budget_tokens":`)
			jw_i64(w, budget)
		}
		jw_byte(w, '}')
	}
	jw_byte(w, '}')
}
@(private) json_text_is_object :: proc(text: string) -> bool {
	if len(text) == 0 { return false }
	c := njson.cursor_init_string(text)
	kind, kerr := njson.cursor_peek_kind(&c)
	if kerr.code != .None || kind != .Object { return false }
	if njson.cursor_skip(&c).code != .None { return false }
	return njson.cursor_finish_trailing(&c).code == .None
}
@(private) validate_request :: proc(req: ^Message_Request, require_max_tokens: bool) -> Error {
	if req == nil || len(req.model) == 0 || len(req.messages) == 0 { return .Invalid_Argument }
	if require_max_tokens && req.max_tokens <= 0 { return .Invalid_Argument }
	for msg in req.messages {
		if len(msg.role) == 0 { return .Invalid_Argument }
		if len(msg.blocks) == 0 && len(msg.content) == 0 { return .Invalid_Argument }
		for block in msg.blocks {
			if block.type == "tool_use" && len(block.input_json) > 0 && !json_text_is_object(block.input_json) { return .Invalid_Argument }
		}
	}
	for tool in req.tools {
		if len(tool.name) == 0 { return .Invalid_Argument }
		if len(tool.input_schema) > 0 && !json_text_is_object(tool.input_schema) { return .Invalid_Argument }
	}
	return .None
}
// encode_message_request serializes req into an owned JSON body allocated with allocator.
@(require_results) encode_message_request :: proc(req: ^Message_Request, allocator := context.allocator) -> (body: []u8, err: Error) {
	if verr := validate_request(req, true); verr != .None { return nil, verr }
	alloc := resolve_allocator(allocator)
	buf: [dynamic]u8
	buf.allocator = alloc
	w := Json_Writer{buf = &buf}
	write_request(&w, req, true, false)
	if w.failed {
		delete(buf)
		return nil, .Out_Of_Memory
	}
	return buf[:], .None
}
// encode_count_tokens_request serializes a count_tokens body without max_tokens.
@(require_results) encode_count_tokens_request :: proc(req: ^Message_Request, allocator := context.allocator) -> (body: []u8, err: Error) {
	if verr := validate_request(req, false); verr != .None { return nil, verr }
	alloc := resolve_allocator(allocator)
	buf: [dynamic]u8
	buf.allocator = alloc
	w := Json_Writer{buf = &buf}
	write_request(&w, req, false, false)
	if w.failed {
		delete(buf)
		return nil, .Out_Of_Memory
	}
	return buf[:], .None
}
// encode_stream_request serializes req with stream=true into an owned JSON body.
@(require_results) encode_stream_request :: proc(req: ^Message_Request, allocator := context.allocator) -> (body: []u8, err: Error) {
	if verr := validate_request(req, true); verr != .None { return nil, verr }
	alloc := resolve_allocator(allocator)
	buf: [dynamic]u8
	buf.allocator = alloc
	w := Json_Writer{buf = &buf}
	write_request(&w, req, true, true)
	if w.failed {
		delete(buf)
		return nil, .Out_Of_Memory
	}
	return buf[:], .None
}
@(private, require_results) parse_usage_object :: proc(dec: ^Dec) -> (usage: Usage, present: bool) {
	if dec.err != .None {
		return {}, false
	}
	kind := dec_peek(dec)
	if dec.err != .None {
		return {}, false
	}
	if kind == .Null {
		dec_read_null(dec)
		return {}, false
	}
	if kind != .Object || !dec_enter_object(dec) {
		dec.err = .Invalid_Json
		return {}, false
	}
	first := true
	for {
		key, more := dec_next_field(dec, &first)
		if dec.err != .None {
			return {}, false
		}
		if !more { break }
		switch key {
		case "input_tokens":
			usage.input_tokens = dec_read_i64(dec)
		case "output_tokens":
			usage.output_tokens = dec_read_i64(dec)
		case "cache_creation_input_tokens":
			usage.cache_creation_input_tokens = dec_read_i64(dec)
		case "cache_read_input_tokens":
			usage.cache_read_input_tokens = dec_read_i64(dec)
		case:
			dec_skip(dec)
		}
	}
	return usage, dec.err == .None
}
@(private, require_results) parse_message_object :: proc(dec: ^Dec, resp: ^Message_Response) -> bool {
	if !dec_enter_object(dec) { return false }
	first := true
	for {
		key, more := dec_next_field(dec, &first)
		if dec.err != .None { return false }
		if !more { break }
		switch key {
		case "id":
			replace_owned_string(&resp.id, dec_read_string_owned(dec), dec.alloc)
		case "type":
			replace_owned_string(&resp.type, dec_read_string_owned(dec), dec.alloc)
		case "role":
			replace_owned_string(&resp.role, dec_read_string_owned(dec), dec.alloc)
		case "model":
			replace_owned_string(&resp.model, dec_read_string_owned(dec), dec.alloc)
		case "stop_reason":
			replace_owned_string(&resp.stop_reason, dec_read_string_owned(dec), dec.alloc)
		case "stop_sequence":
			replace_owned_string(&resp.stop_sequence, dec_read_string_owned(dec), dec.alloc)
		case "content":
			kind := dec_peek(dec)
			if dec.err != .None { return false }
			if kind == .Null {
				dec_read_null(dec)
			} else if kind == .Array {
				if !dec_enter_array(dec) { return false }
				blocks, bok := parse_content_blocks_array(dec)
				if !bok { return false }
				if raw_data(resp.content) != nil {
					for i in 0 ..< len(resp.content) { content_block_destroy(&resp.content[i], dec.alloc) }
					runtime.delete(resp.content, dec.alloc)
				}
				resp.content = blocks
			} else {
				dec.err = .Invalid_Json
				return false
			}
		case "usage":
			usage, present := parse_usage_object(dec)
			if dec.err != .None { return false }
			resp.usage = usage
			resp.has_usage = present
		case:
			dec_skip(dec)
		}
		if dec.err != .None { return false }
	}
	return dec.err == .None
}
// parse_message_response decodes one synchronous Messages API response body.
@(require_results) parse_message_response :: proc(body: []u8, allocator := context.allocator) -> (resp: Message_Response, err: Error) {
	alloc := resolve_allocator(allocator)
	resp.allocator = alloc
	dec: Dec
	dec_init(&dec, body, alloc)
	defer dec_destroy(&dec)
	if !parse_message_object(&dec, &resp) {
		derr := dec.err
		if derr == .None { derr = .Invalid_Json }
		message_response_destroy(&resp)
		return Message_Response{allocator = alloc}, derr
	}
	dec_finish(&dec)
	if dec.err != .None {
		message_response_destroy(&resp)
		return Message_Response{allocator = alloc}, dec.err
	}
	return resp, .None
}
@(private, require_results) parse_error_envelope_object :: proc(dec: ^Dec, info: ^Api_Error_Info) -> bool {
	if !dec_enter_object(dec) { return false }
	first := true
	for {
		key, more := dec_next_field(dec, &first)
		if dec.err != .None { return false }
		if !more { break }
		switch key {
		case "type":
			replace_owned_string(&info.type, dec_read_string_owned(dec), dec.alloc)
		case "message":
			replace_owned_string(&info.message, dec_read_string_owned(dec), dec.alloc)
		case:
			dec_skip(dec)
		}
		if dec.err != .None { return false }
	}
	return dec.err == .None
}
@(private) parse_api_error_body :: proc(body: []u8, info: ^Api_Error_Info, allocator: runtime.Allocator) {
	if info == nil || len(body) == 0 { return }
	dec: Dec
	dec_init(&dec, body, allocator)
	defer dec_destroy(&dec)
	if dec_peek(&dec) != .Object || dec.err != .None { return }
	if !dec_enter_object(&dec) { return }
	first := true
	success := true
	for {
		key, more := dec_next_field(&dec, &first)
		if dec.err != .None {
			success = false
			break
		}
		if !more { break }
		if key == "error" {
			kind := dec_peek(&dec)
			if dec.err != .None {
				success = false
				break
			}
			if kind == .Object {
				if !parse_error_envelope_object(&dec, info) {
					success = false
					break
				}
			} else {
				dec_skip(&dec)
			}
		} else {
			dec_skip(&dec)
		}
		if dec.err != .None {
			success = false
			break
		}
	}
	dec_finish(&dec)
	if dec.err != .None { success = false }
	if !success {
		free_owned_string(info.type, allocator)
		free_owned_string(info.message, allocator)
		info.type = ""
		info.message = ""
	}
}
