// Sans-I/O JSON codecs for Chat Completions requests, responses and SSE deltas.
// Requests append directly to a caller-owned buffer with njson; streaming
// deltas decode zero-DOM through njson.Cursor.
package openai
import "base:runtime"
import "onaz:encoding/njson"
@(private) Json_Writer :: struct {
	buf:    ^[dynamic]u8,
	failed: bool,
}
@(private) jw_put :: proc (w: ^Json_Writer, text: string) {
	if w.failed { return }
	if _, aerr := append(w.buf, ..transmute([]u8)text); aerr != nil { w.failed = true }
}
@(private) jw_byte :: proc (w: ^Json_Writer, b: u8) {
	if w.failed { return }
	if _, aerr := append(w.buf, b); aerr != nil { w.failed = true }
}
@(private) jw_next :: proc (w: ^Json_Writer, first: ^bool) {
	if !first^ { jw_byte(w, ',') }
	first^ = false
}
@(private) jw_key :: proc (w: ^Json_Writer, first: ^bool, key: string) {
	jw_next(w, first)
	jw_put(w, "\"")
	jw_put(w, key)
	jw_put(w, "\":")
}
@(private) jw_str :: proc (w: ^Json_Writer, text: string) {
	if w.failed { return }
	if njson.marshal_to_buffer(w.buf, text) != .None { w.failed = true }
}
@(private) jw_i64 :: proc (w: ^Json_Writer, value: i64) {
	if w.failed { return }
	if njson.marshal_to_buffer(w.buf, value) != .None { w.failed = true }
}
@(private) jw_f64 :: proc (w: ^Json_Writer, value: f64) {
	if w.failed { return }
	if njson.marshal_to_buffer(w.buf, value) != .None { w.failed = true }
}
@(private) jw_bool :: proc (w: ^Json_Writer, value: bool) {
	if w.failed { return }
	if njson.marshal_to_buffer(w.buf, value) != .None { w.failed = true }
}
@(private) jw_raw :: proc (w: ^Json_Writer, text: string) { jw_put(w, text) }
@(private) write_tool_call :: proc (w: ^Json_Writer, call: Tool_Call) {
	type_text := call.type
	if len(type_text) == 0 { type_text = "function" }
	first := true
	jw_byte(w, '{')
	jw_key(w, &first, "id")
	jw_str(w, call.id)
	jw_key(w, &first, "type")
	jw_str(w, type_text)
	jw_key(w, &first, "function")
	jw_put(w, "{\"name\":")
	jw_str(w, call.name)
	jw_put(w, ",\"arguments\":")
	jw_str(w, call.arguments)
	jw_raw(w, "}}")
}
@(private) write_message :: proc (w: ^Json_Writer, msg: Message) {
	first := true
	jw_byte(w, '{')
	jw_key(w, &first, "role")
	jw_str(w, msg.role)
	jw_key(w, &first, "content")
	if len(msg.tool_calls) > 0 && len(msg.content) == 0 && msg.role == "assistant" {
		jw_raw(w, "null")
	} else {
		jw_str(w, msg.content)
	}
	if len(msg.name) > 0 {
		jw_key(w, &first, "name")
		jw_str(w, msg.name)
	}
	if len(msg.tool_call_id) > 0 {
		jw_key(w, &first, "tool_call_id")
		jw_str(w, msg.tool_call_id)
	}
	if len(msg.tool_calls) > 0 {
		jw_key(w, &first, "tool_calls")
		jw_byte(w, '[')
		for call, i in msg.tool_calls {
			if i > 0 { jw_byte(w, ',') }
			write_tool_call(w, call)
		}
		jw_byte(w, ']')
	}
	jw_byte(w, '}')
}
@(private) write_tool_def :: proc (w: ^Json_Writer, tool: Tool_Def) {
	first := true
	jw_byte(w, '{')
	jw_put(w, "\"type\":\"function\",\"function\":{\"name\":")
	jw_str(w, tool.name)
	if len(tool.description) > 0 {
		jw_put(w, ",\"description\":")
		jw_str(w, tool.description)
	}
	if len(tool.parameters) > 0 {
		jw_put(w, ",\"parameters\":")
		jw_raw(w, tool.parameters)
	}
	if strict, ok := tool.strict.?; ok {
		jw_put(w, ",\"strict\":")
		jw_bool(w, strict)
	}
	jw_raw(w, "}}")
	_ = first
}
@(private) write_response_format :: proc (w: ^Json_Writer, format: Response_Format) {
	if len(format.type) == 0 { return }
	jw_put(w, ",\"response_format\":{\"type\":")
	jw_str(w, format.type)
	if format.type == "json_schema" {
		jw_put(w, ",\"json_schema\":{\"name\":")
		jw_str(w, format.name)
		if len(format.description) > 0 {
			jw_put(w, ",\"description\":")
			jw_str(w, format.description)
		}
		jw_put(w, ",\"schema\":")
		if len(format.schema) > 0 { jw_raw(w, format.schema) } else { jw_raw(w, "{}") }
		if strict, ok := format.strict.?; ok {
			jw_put(w, ",\"strict\":")
			jw_bool(w, strict)
		}
		jw_byte(w, '}')
	}
	jw_byte(w, '}')
}
@(private) write_chat_request :: proc (w: ^Json_Writer, req: ^Chat_Request) {
	first := true
	jw_byte(w, '{')
	jw_key(w, &first, "model")
	jw_str(w, req.model)
	jw_key(w, &first, "messages")
	jw_byte(w, '[')
	for msg, i in req.messages {
		if i > 0 { jw_byte(w, ',') }
		write_message(w, msg)
	}
	jw_byte(w, ']')
	if len(req.tools) > 0 {
		jw_key(w, &first, "tools")
		jw_byte(w, '[')
		for tool, i in req.tools {
			if i > 0 { jw_byte(w, ',') }
			write_tool_def(w, tool)
		}
		jw_byte(w, ']')
	}
	if len(req.tool_choice) > 0 {
		jw_key(w, &first, "tool_choice")
		jw_str(w, req.tool_choice)
	}
	if value, ok := req.parallel_tool_calls.?; ok {
		jw_key(w, &first, "parallel_tool_calls")
		jw_bool(w, value)
	}
	write_response_format(w, req.response_format)
	if value, ok := req.temperature.?; ok {
		jw_key(w, &first, "temperature")
		jw_f64(w, value)
	}
	if value, ok := req.top_p.?; ok {
		jw_key(w, &first, "top_p")
		jw_f64(w, value)
	}
	if value, ok := req.max_tokens.?; ok {
		jw_key(w, &first, "max_tokens")
		jw_i64(w, value)
	}
	if value, ok := req.max_completion_tokens.?; ok {
		jw_key(w, &first, "max_completion_tokens")
		jw_i64(w, value)
	}
	if len(req.stop) > 0 {
		jw_key(w, &first, "stop")
		jw_byte(w, '[')
		for stop, i in req.stop {
			if i > 0 { jw_byte(w, ',') }
			jw_str(w, stop)
		}
		jw_byte(w, ']')
	}
	if value, ok := req.seed.?; ok {
		jw_key(w, &first, "seed")
		jw_i64(w, value)
	}
	if len(req.user) > 0 {
		jw_key(w, &first, "user")
		jw_str(w, req.user)
	}
	if req.stream {
		jw_key(w, &first, "stream")
		jw_raw(w, "true")
	}
	if req.include_usage {
		jw_key(w, &first, "stream_options")
		jw_raw(w, "{\"include_usage\":true}")
	}
	jw_byte(w, '}')
}
// encode_chat_request serializes req into an owned JSON body allocated with allocator.
@(require_results) encode_chat_request :: proc (req: ^Chat_Request, allocator := context.allocator) -> (body: []u8, err: Error) {
	if req == nil || len(req.model) == 0 || len(req.messages) == 0 { return nil, .Invalid_Argument }
	for msg in req.messages {
		if len(msg.role) == 0 { return nil, .Invalid_Argument }
	}
	alloc := resolve_allocator(allocator)
	buf: [dynamic]u8
	buf.allocator = alloc
	w := Json_Writer{buf = &buf}
	write_chat_request(&w, req)
	if w.failed {
		delete(buf)
		return nil, .Out_Of_Memory
	}
	return buf[:], .None
}
@(private) Dec :: struct {
	c:       njson.Cursor,
	scratch: [dynamic]u8,
	alloc:   runtime.Allocator,
	err:     Error,
}
@(private) dec_init :: proc (dec: ^Dec, src: []u8, allocator: runtime.Allocator) {
	dec^ = Dec{c = njson.cursor_init(src), alloc = resolve_allocator(allocator)}
	dec.scratch.allocator = dec.alloc
}
@(private) dec_destroy :: proc (dec: ^Dec) {
	if raw_data(dec.scratch) != nil { delete(dec.scratch) }
}
@(private) dec_fail :: proc (dec: ^Dec, e: njson.Error) {
	if dec.err != .None || e.code == .None { return }
	if e.code == .No_Mem { dec.err = .Out_Of_Memory } else { dec.err = .Invalid_Json }
}
@(private) dec_peek :: proc (dec: ^Dec) -> njson.Kind {
	if dec.err != .None { return .Null }
	kind, e := njson.cursor_peek_kind(&dec.c)
	if e.code != .None {
		dec_fail(dec, e)
		return .Null
	}
	return kind
}
@(private) dec_enter_object :: proc (dec: ^Dec) -> bool {
	if dec.err != .None { return false }
	if e := njson.cursor_enter_object(&dec.c); e.code != .None {
		dec_fail(dec, e)
		return false
	}
	return true
}
@(private) dec_enter_array :: proc (dec: ^Dec) -> bool {
	if dec.err != .None { return false }
	if e := njson.cursor_enter_array(&dec.c); e.code != .None {
		dec_fail(dec, e)
		return false
	}
	return true
}
@(private) dec_next_field :: proc (dec: ^Dec, first: ^bool) -> (key: string, has_more: bool) {
	if dec.err != .None { return "", false }
	k, has, e := njson.cursor_next_field(&dec.c, first, &dec.scratch)
	if e.code != .None {
		dec_fail(dec, e)
		return "", false
	}
	return k, has
}
@(private) dec_read_null :: proc (dec: ^Dec) {
	if dec.err != .None { return }
	if e := njson.cursor_read_null(&dec.c); e.code != .None { dec_fail(dec, e) }
}
@(private) dec_skip :: proc (dec: ^Dec) {
	if dec.err != .None { return }
	if e := njson.cursor_skip(&dec.c); e.code != .None { dec_fail(dec, e) }
}
@(private) dec_finish :: proc (dec: ^Dec) {
	if dec.err != .None { return }
	if e := njson.cursor_finish_trailing(&dec.c); e.code != .None { dec_fail(dec, e) }
}
@(private) dec_read_string_owned :: proc (dec: ^Dec) -> string {
	if dec.err != .None { return "" }
	kind := dec_peek(dec)
	if dec.err != .None { return "" }
	if kind == .Null {
		dec_read_null(dec)
		return ""
	}
	if kind != .String {
		dec.err = .Invalid_Json
		return ""
	}
	s, e := njson.cursor_read_string_alloc(&dec.c, dec.alloc, true)
	if e.code != .None {
		dec_fail(dec, e)
		return ""
	}
	return s
}
@(private) dec_read_string_transient :: proc (dec: ^Dec) -> string {
	if dec.err != .None { return "" }
	kind := dec_peek(dec)
	if dec.err != .None { return "" }
	if kind == .Null {
		dec_read_null(dec)
		return ""
	}
	if kind != .String {
		dec.err = .Invalid_Json
		return ""
	}
	s, _, e := njson.cursor_read_string(&dec.c, &dec.scratch)
	if e.code != .None {
		dec_fail(dec, e)
		return ""
	}
	return s
}
@(private) dec_read_i64 :: proc (dec: ^Dec) -> i64 {
	if dec.err != .None { return 0 }
	kind := dec_peek(dec)
	if dec.err != .None { return 0 }
	if kind == .Null {
		dec_read_null(dec)
		return 0
	}
	v, e := njson.cursor_read_i64(&dec.c)
	if e.code != .None {
		dec_fail(dec, e)
		return 0
	}
	return v
}
@(private) parse_usage_value :: proc (dec: ^Dec) -> (usage: Usage, present: bool) {
	if dec.err != .None { return {}, false }
	kind := dec_peek(dec)
	if dec.err != .None { return {}, false }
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
		key, has_more := dec_next_field(dec, &first)
		if !has_more { break }
		switch key {
		case "prompt_tokens": usage.prompt_tokens = dec_read_i64(dec)
		case "completion_tokens": usage.completion_tokens = dec_read_i64(dec)
		case "input_tokens": usage.input_tokens = dec_read_i64(dec)
		case "output_tokens": usage.output_tokens = dec_read_i64(dec)
		case "total_tokens": usage.total_tokens = dec_read_i64(dec)
		case: dec_skip(dec)
		}
		if dec.err != .None { return {}, false }
	}
	return usage, dec.err == .None
}
@(private) free_tool_call_fields :: proc (call: Tool_Call, allocator: runtime.Allocator) {
	free_string(call.id, allocator)
	free_string(call.type, allocator)
	free_string(call.name, allocator)
	free_string(call.arguments, allocator)
}
@(private) parse_tool_call_value :: proc (dec: ^Dec) -> (call: Tool_Call, ok: bool) {
	if !dec_enter_object(dec) { return {}, false }
	success := false
	defer if !success { free_tool_call_fields(call, dec.alloc) }
	first := true
	for {
		key, has_more := dec_next_field(dec, &first)
		if !has_more { break }
		switch key {
		case "id":
			replace_owned_string(&call.id, dec_read_string_owned(dec), dec.alloc)
		case "type":
			replace_owned_string(&call.type, dec_read_string_owned(dec), dec.alloc)
		case "index":
			v := dec_read_i64(dec)
			if dec.err == .None && (v < 0 || v > i64(max(int))) { dec.err = .Invalid_Json }
			if dec.err == .None { call.index = int(v) }
		case "function":
			kind := dec_peek(dec)
			if kind == .Null {
				dec_read_null(dec)
			} else if kind == .Object {
				if !dec_enter_object(dec) { return {}, false }
				func_first := true
				for {
					fkey, fmore := dec_next_field(dec, &func_first)
					if !fmore { break }
					switch fkey {
					case "name":
						replace_owned_string(&call.name, dec_read_string_owned(dec), dec.alloc)
					case "arguments":
						replace_owned_string(&call.arguments, dec_read_string_owned(dec), dec.alloc)
					case: dec_skip(dec)
					}
					if dec.err != .None { return {}, false }
				}
			} else {
				dec.err = .Invalid_Json
			}
		case: dec_skip(dec)
		}
		if dec.err != .None { return {}, false }
	}
	success = dec.err == .None
	return call, success
}
@(private) parse_tool_calls_value :: proc (dec: ^Dec) -> []Tool_Call {
	kind := dec_peek(dec)
	if dec.err != .None { return nil }
	if kind == .Null {
		dec_read_null(dec)
		return nil
	}
	if kind != .Array || !dec_enter_array(dec) {
		dec.err = .Invalid_Json
		return nil
	}
	calls: [dynamic]Tool_Call
	calls.allocator = dec.alloc
	success := false
	defer if !success {
		for call in calls { free_tool_call_fields(call, dec.alloc) }
		if raw_data(calls) != nil { runtime.delete(calls[:], dec.alloc) }
	}
	elem_first := true
	for {
		has_elem, eerr := njson.cursor_next_elem(&dec.c, &elem_first)
		if eerr.code != .None {
			dec_fail(dec, eerr)
			return nil
		}
		if !has_elem { break }
		call, ok := parse_tool_call_value(dec)
		if !ok { return nil }
		if _, aerr := append(&calls, call); aerr != nil {
			free_tool_call_fields(call, dec.alloc)
			dec.err = .Out_Of_Memory
			return nil
		}
	}
	if dec.err != .None { return nil }
	success = true
	return calls[:]
}
@(private) Message_Fields :: struct {
	role:              string,
	content:           string,
	reasoning_content: string,
	reasoning:         string,
	refusal:           string,
	tool_calls:        []Tool_Call,
}
@(private) free_message_fields :: proc (fields: ^Message_Fields, allocator: runtime.Allocator) {
	free_string(fields.role, allocator)
	free_string(fields.content, allocator)
	free_string(fields.reasoning_content, allocator)
	free_string(fields.reasoning, allocator)
	free_string(fields.refusal, allocator)
	destroy_tool_calls(fields.tool_calls, allocator)
	fields^ = {}
}
@(private) parse_message_value :: proc (dec: ^Dec) -> (fields: Message_Fields, ok: bool) {
	if !dec_enter_object(dec) { return {}, false }
	success := false
	defer if !success { free_message_fields(&fields, dec.alloc) }
	first := true
	for {
		key, has_more := dec_next_field(dec, &first)
		if !has_more { break }
		switch key {
		case "role":
			replace_owned_string(&fields.role, dec_read_string_owned(dec), dec.alloc)
		case "content":
			kind := dec_peek(dec)
			if kind == .String {
				replace_owned_string(&fields.content, dec_read_string_owned(dec), dec.alloc)
			} else if kind == .Null {
				replace_owned_string(&fields.content, "", dec.alloc)
				dec_read_null(dec)
			} else {
				dec_skip(dec)
			}
		case "reasoning_content":
			replace_owned_string(&fields.reasoning_content, dec_read_string_owned(dec), dec.alloc)
		case "reasoning":
			replace_owned_string(&fields.reasoning, dec_read_string_owned(dec), dec.alloc)
		case "refusal":
			replace_owned_string(&fields.refusal, dec_read_string_owned(dec), dec.alloc)
		case "tool_calls":
			new_calls := parse_tool_calls_value(dec)
			if dec.err != .None { return {}, false }
			destroy_tool_calls(fields.tool_calls, dec.alloc)
			fields.tool_calls = new_calls
		case: dec_skip(dec)
		}
		if dec.err != .None { return {}, false }
	}
	success = dec.err == .None
	return fields, success
}
@(private) take_message_fields :: proc (fields: ^Message_Fields, role, content, reasoning_content, reasoning, refusal: ^string, calls: ^[]Tool_Call, alloc: runtime.Allocator) {
	replace_owned_string(role, fields.role, alloc)
	fields.role = ""
	replace_owned_string(content, fields.content, alloc)
	fields.content = ""
	replace_owned_string(reasoning_content, fields.reasoning_content, alloc)
	fields.reasoning_content = ""
	replace_owned_string(reasoning, fields.reasoning, alloc)
	fields.reasoning = ""
	replace_owned_string(refusal, fields.refusal, alloc)
	fields.refusal = ""
	destroy_tool_calls(calls^, alloc)
	calls^ = fields.tool_calls
	fields.tool_calls = nil
}
