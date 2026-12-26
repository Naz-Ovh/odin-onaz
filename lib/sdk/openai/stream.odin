// SSE streaming drivers over onaz:net/sse for Chat Completions and Responses.
package openai
import "base:runtime"
import "core:strings"
import "onaz:encoding/njson"
import "onaz:net/sse"
@(private) map_sse_error :: proc (err: sse.Error) -> Error {
	switch err {
	case .None: return .None
	case .Invalid_Argument: return .Invalid_Argument
	case .Line_Too_Long, .Event_Too_Large, .Invalid_Content_Type: return .Sse_Error
	case .Out_Of_Memory: return .Out_Of_Memory
	case .Bad_Status, .Http_Error: return .Http_Error
	case .Closed: return .Closed
	case .Eof: return .Eof
	}
	return .Sse_Error
}
@(private) is_done_marker :: proc (data: string) -> bool {
	start := 0
	end := len(data)
	for start < end && (data[start] == ' ' || data[start] == '\t') { start += 1 }
	for end > start && (data[end - 1] == ' ' || data[end - 1] == '\t') { end -= 1 }
	return data[start:end] == "[DONE]"
}
// chat_completions_stream opens a streaming POST /chat/completions SSE response.
@(require_results) chat_completions_stream :: proc (c: ^Client, req: ^Chat_Request, allocator := context.allocator) -> (stream: Chat_Stream, err: Error) {
	if c == nil || req == nil { return {}, .Invalid_Argument }
	alloc := resolve_allocator(allocator)
	local := req^
	local.stream = true
	body, eerr := encode_chat_request(&local, alloc)
	if eerr != .None { return {}, eerr }
	defer free_bytes(body, alloc)
	url, uerr := build_url(c, "/chat/completions", alloc)
	if uerr != .None { return {}, uerr }
	defer free_string(url, alloc)
	headers, herr := build_headers(&c.config, "application/json", true, alloc)
	if herr != .None { return {}, herr }
	defer destroy_headers_bundle(&headers)
	options := c.config.http_options
	options.pool = client_pool(c)
	options.headers = headers.headers
	sse_stream, serr := sse.connect(url, sse.Client_Options{method = .POST, body = body, http_options = options}, alloc)
	if serr != .None {
		status := sse_stream.status
		sse.stream_close(&sse_stream)
		return Chat_Stream{status = status, allocator = alloc}, map_sse_error(serr)
	}
	return Chat_Stream{stream = sse_stream, allocator = alloc, status = sse_stream.status, started = true}, .None
}
// chat_stream_next returns the next decoded chat delta; .Eof marks [DONE] or clean stream end.
@(require_results) chat_stream_next :: proc (s: ^Chat_Stream) -> (chunk: Chat_Chunk, err: Error) {
	if s == nil { return {}, .Invalid_Argument }
	if s.closed { return {}, .Closed }
	if !s.started || s.done { return {}, .Eof }
	for {
		event: sse.Event
		ok, serr := sse.stream_next(&s.stream, &event)
		if !ok {
			if serr == .Eof {
				s.done = true
				return {}, .Eof
			}
			return {}, map_sse_error(serr)
		}
		if len(event.data) == 0 { continue }
		if is_done_marker(event.data) {
			s.done = true
			return {}, .Eof
		}
		parsed, perr := parse_chat_chunk(transmute([]u8)event.data, s.allocator)
		if perr != .None { return {}, perr }
		return parsed, .None
	}
}
// chat_stream_close closes the SSE stream and parser; it is idempotent.
chat_stream_close :: proc (s: ^Chat_Stream) {
	if s == nil { return }
	if s.stream.res.body.conn != nil { s.stream.res.body.failed = true }
	sse.stream_close(&s.stream)
	alloc := s.allocator
	s^ = Chat_Stream{allocator = alloc, closed = true}
}
@(private) parse_responses_chunk :: proc (data: []u8, allocator: runtime.Allocator) -> (chunk: Responses_Chunk, err: Error) {
	dec: Dec
	dec_init(&dec, data, allocator)
	defer dec_destroy(&dec)
	chunk.allocator = dec.alloc
	success := false
	defer if !success { responses_chunk_destroy(&chunk) }
	if !dec_enter_object(&dec) { return {}, dec.err }
	first := true
	for {
		key, has_more := dec_next_field(&dec, &first)
		if !has_more { break }
		switch key {
		case "type": replace_owned_string(&chunk.type, dec_read_string_owned(&dec), dec.alloc)
		case "delta": replace_owned_string(&chunk.delta, dec_read_string_owned(&dec), dec.alloc)
		case "text": replace_owned_string(&chunk.text, dec_read_string_owned(&dec), dec.alloc)
		case "response":
			kind := dec_peek(&dec)
			if kind == .Null {
				dec_read_null(&dec)
			} else if kind == .Object {
				if !parse_responses_response_value(&dec, &chunk.response) {
					if dec.err == .None { dec.err = .Invalid_Json }
					return {}, dec.err
				}
				chunk.has_response = true
			} else { dec.err = .Invalid_Json }
		case: dec_skip(&dec)
		}
		if dec.err != .None { break }
	}
	dec_finish(&dec)
	if dec.err != .None { return {}, dec.err }
	success = true
	return chunk, .None
}
// responses_stream opens a streaming POST /responses SSE connection.
@(require_results) responses_stream :: proc (c: ^Client, req: ^Responses_Request, allocator := context.allocator) -> (stream: Responses_Stream, err: Error) {
	if c == nil || req == nil { return {}, .Invalid_Argument }
	alloc := resolve_allocator(allocator)
	local := req^
	local.stream = true
	body, eerr := encode_responses_request(&local, alloc)
	if eerr != .None { return {}, eerr }
	defer free_bytes(body, alloc)
	url, uerr := build_url(c, "/responses", alloc)
	if uerr != .None { return {}, uerr }
	defer free_string(url, alloc)
	headers, herr := build_headers(&c.config, "application/json", true, alloc)
	if herr != .None { return {}, herr }
	defer destroy_headers_bundle(&headers)
	options := c.config.http_options
	options.pool = client_pool(c)
	options.headers = headers.headers
	sse_stream, serr := sse.connect(url, sse.Client_Options{method = .POST, body = body, http_options = options}, alloc)
	if serr != .None {
		status := sse_stream.status
		sse.stream_close(&sse_stream)
		return Responses_Stream{status = status, allocator = alloc}, map_sse_error(serr)
	}
	return Responses_Stream{stream = sse_stream, allocator = alloc, status = sse_stream.status, started = true}, .None
}
// responses_stream_next returns the next Responses SSE event chunk.
@(require_results) responses_stream_next :: proc (s: ^Responses_Stream) -> (chunk: Responses_Chunk, err: Error) {
	if s == nil { return {}, .Invalid_Argument }
	if s.closed { return {}, .Closed }
	if !s.started || s.done { return {}, .Eof }
	for {
		event: sse.Event
		ok, serr := sse.stream_next(&s.stream, &event)
		if !ok {
			if serr == .Eof {
				s.done = true
				return {}, .Eof
			}
			return {}, map_sse_error(serr)
		}
		if len(event.data) == 0 { continue }
		if is_done_marker(event.data) {
			s.done = true
			return {}, .Eof
		}
		parsed, perr := parse_responses_chunk(transmute([]u8)event.data, s.allocator)
		if perr != .None { return {}, perr }
		if parsed.type == "response.completed" || parsed.type == "response.failed" || parsed.type == "response.incomplete" { s.done = true }
		return parsed, .None
	}
}
// responses_stream_close closes the SSE stream and parser; it is idempotent.
responses_stream_close :: proc (s: ^Responses_Stream) {
	if s == nil { return }
	if s.stream.res.body.conn != nil { s.stream.res.body.failed = true }
	sse.stream_close(&s.stream)
	alloc := s.allocator
	s^ = Responses_Stream{allocator = alloc, closed = true}
}
@(private) parse_chat_choice :: proc (dec: ^Dec, resp: ^Chat_Response) {
	if !dec_enter_object(dec) { return }
	alloc := dec.alloc
	first := true
	for {
		key, has_more := dec_next_field(dec, &first)
		if !has_more { break }
		switch key {
		case "message":
			kind := dec_peek(dec)
			if kind == .Null {
				dec_read_null(dec)
			} else if kind == .Object {
				fields, ok := parse_message_value(dec)
				if !ok { return }
				take_message_fields(&fields, &resp.role, &resp.content, &resp.reasoning_content, &resp.reasoning, &resp.refusal, &resp.tool_calls, alloc)
			} else { dec.err = .Invalid_Json }
		case "finish_reason":
			replace_owned_string(&resp.finish_reason, dec_read_string_owned(dec), alloc)
		case: dec_skip(dec)
		}
		if dec.err != .None { return }
	}
}
// parse_chat_response decodes a synchronous Chat Completions JSON body.
@(require_results) parse_chat_response :: proc (body: []u8, allocator := context.allocator) -> (resp: Chat_Response, err: Error) {
	dec: Dec
	dec_init(&dec, body, allocator)
	defer dec_destroy(&dec)
	resp.allocator = dec.alloc
	success := false
	defer if !success { chat_response_destroy(&resp) }
	if !dec_enter_object(&dec) { return {}, dec.err }
	first := true
	for {
		key, has_more := dec_next_field(&dec, &first)
		if !has_more { break }
		switch key {
		case "id": replace_owned_string(&resp.id, dec_read_string_owned(&dec), dec.alloc)
		case "object": replace_owned_string(&resp.object, dec_read_string_owned(&dec), dec.alloc)
		case "created": resp.created = dec_read_i64(&dec)
		case "model": replace_owned_string(&resp.model, dec_read_string_owned(&dec), dec.alloc)
		case "choices":
			kind := dec_peek(&dec)
			if kind == .Null {
				dec_read_null(&dec)
			} else if kind != .Array || !dec_enter_array(&dec) {
				dec.err = .Invalid_Json
			} else {
				elem_first := true
				first_choice := true
				for {
					has_elem, eerr := njson.cursor_next_elem(&dec.c, &elem_first)
					if eerr.code != .None {
						dec_fail(&dec, eerr)
						break
					}
					if !has_elem { break }
					if first_choice {
						first_choice = false
						parse_chat_choice(&dec, &resp)
					} else {
						dec_skip(&dec)
					}
					if dec.err != .None { break }
				}
			}
		case "usage":
			usage, present := parse_usage_value(&dec)
			if dec.err == .None {
				resp.usage = usage
				resp.has_usage = present
			}
		case: dec_skip(&dec)
		}
		if dec.err != .None { break }
	}
	dec_finish(&dec)
	if dec.err != .None { return {}, dec.err }
	success = true
	return resp, .None
}
@(private) parse_chat_chunk_choice :: proc (dec: ^Dec, chunk: ^Chat_Chunk) {
	if !dec_enter_object(dec) { return }
	alloc := dec.alloc
	first := true
	for {
		key, has_more := dec_next_field(dec, &first)
		if !has_more { break }
		switch key {
		case "index":
			v := dec_read_i64(dec)
			if dec.err == .None && (v < 0 || v > i64(max(int))) { dec.err = .Invalid_Json }
			if dec.err == .None { chunk.choice_index = int(v) }
		case "delta":
			kind := dec_peek(dec)
			if kind == .Null {
				dec_read_null(dec)
			} else if kind == .Object {
				fields, ok := parse_message_value(dec)
				if !ok { return }
				take_message_fields(&fields, &chunk.role, &chunk.content, &chunk.reasoning_content, &chunk.reasoning, &chunk.refusal, &chunk.tool_calls, alloc)
			} else { dec.err = .Invalid_Json }
		case "finish_reason":
			kind := dec_peek(dec)
			if kind == .Null {
				dec_read_null(dec)
			} else if kind == .String {
				replace_owned_string(&chunk.finish_reason, dec_read_string_owned(dec), alloc)
				chunk.has_finish_reason = true
			} else { dec.err = .Invalid_Json }
		case: dec_skip(dec)
		}
		if dec.err != .None { return }
	}
}
// parse_chat_chunk decodes one SSE data payload (without the "data: " prefix).
@(require_results) parse_chat_chunk :: proc (data: []u8, allocator := context.allocator) -> (chunk: Chat_Chunk, err: Error) {
	dec: Dec
	dec_init(&dec, data, allocator)
	defer dec_destroy(&dec)
	chunk.allocator = dec.alloc
	success := false
	defer if !success { chat_chunk_destroy(&chunk) }
	if !dec_enter_object(&dec) { return {}, dec.err }
	first := true
	for {
		key, has_more := dec_next_field(&dec, &first)
		if !has_more { break }
		switch key {
		case "id": replace_owned_string(&chunk.id, dec_read_string_owned(&dec), dec.alloc)
		case "object": replace_owned_string(&chunk.object, dec_read_string_owned(&dec), dec.alloc)
		case "created": chunk.created = dec_read_i64(&dec)
		case "model": replace_owned_string(&chunk.model, dec_read_string_owned(&dec), dec.alloc)
		case "choices":
			kind := dec_peek(&dec)
			if kind == .Null {
				dec_read_null(&dec)
			} else if kind != .Array || !dec_enter_array(&dec) {
				dec.err = .Invalid_Json
			} else {
				elem_first := true
				first_choice := true
				for {
					has_elem, eerr := njson.cursor_next_elem(&dec.c, &elem_first)
					if eerr.code != .None {
						dec_fail(&dec, eerr)
						break
					}
					if !has_elem { break }
					if first_choice {
						first_choice = false
						parse_chat_chunk_choice(&dec, &chunk)
					} else {
						dec_skip(&dec)
					}
					if dec.err != .None { break }
				}
			}
		case "usage":
			usage, present := parse_usage_value(&dec)
			if dec.err == .None {
				chunk.usage = usage
				chunk.has_usage = present
			}
		case: dec_skip(&dec)
		}
		if dec.err != .None { break }
	}
	dec_finish(&dec)
	if dec.err != .None { return {}, dec.err }
	success = true
	return chunk, .None
}
@(private) encode_responses_request :: proc (req: ^Responses_Request, allocator: runtime.Allocator) -> (body: []u8, err: Error) {
	if req == nil || len(req.model) == 0 || len(req.input) == 0 { return nil, .Invalid_Argument }
	buf: [dynamic]u8
	buf.allocator = allocator
	w := Json_Writer{buf = &buf}
	first := true
	jw_byte(&w, '{')
	jw_key(&w, &first, "model")
	jw_str(&w, req.model)
	jw_key(&w, &first, "input")
	jw_str(&w, req.input)
	if len(req.instructions) > 0 {
		jw_key(&w, &first, "instructions")
		jw_str(&w, req.instructions)
	}
	if len(req.previous_response_id) > 0 {
		jw_key(&w, &first, "previous_response_id")
		jw_str(&w, req.previous_response_id)
	}
	if value, ok := req.max_output_tokens.?; ok {
		jw_key(&w, &first, "max_output_tokens")
		jw_i64(&w, value)
	}
	if value, ok := req.temperature.?; ok {
		jw_key(&w, &first, "temperature")
		jw_f64(&w, value)
	}
	if req.stream {
		jw_key(&w, &first, "stream")
		jw_raw(&w, "true")
	}
	jw_byte(&w, '}')
	if w.failed {
		delete(buf)
		return nil, .Out_Of_Memory
	}
	return buf[:], .None
}
@(private) parse_responses_item_value :: proc (dec: ^Dec, out_text: ^[dynamic]u8, calls: ^[dynamic]Tool_Call) -> bool {
	if !dec_enter_object(dec) { return false }
	id := ""
	call_id := ""
	name := ""
	arguments := ""
	defer {
		free_string(id, dec.alloc)
		free_string(call_id, dec.alloc)
		free_string(name, dec.alloc)
		free_string(arguments, dec.alloc)
	}
	item_text: [dynamic]u8
	item_text.allocator = dec.alloc
	defer delete(item_text)
	has_type := false
	is_function := false
	is_message := false
	first := true
	for {
		key, has_more := dec_next_field(dec, &first)
		if !has_more { break }
		switch key {
		case "type":
			t := dec_read_string_transient(dec)
			has_type = true
			is_function = t == "function_call"
			is_message = t == "message"
		case "content":
			kind := dec_peek(dec)
			if kind == .Null {
				dec_read_null(dec)
			} else if kind == .Array {
				if !append_text_part(dec, &item_text) { return false }
			} else { dec_skip(dec) }
		case "id": replace_owned_string(&id, dec_read_string_owned(dec), dec.alloc)
		case "call_id": replace_owned_string(&call_id, dec_read_string_owned(dec), dec.alloc)
		case "name": replace_owned_string(&name, dec_read_string_owned(dec), dec.alloc)
		case "arguments": replace_owned_string(&arguments, dec_read_string_owned(dec), dec.alloc)
		case: dec_skip(dec)
		}
		if dec.err != .None { return false }
	}
	if is_function {
		call := Tool_Call{name = name, arguments = arguments, type = ""}
		name = ""
		arguments = ""
		if len(call_id) > 0 {
			call.id = call_id
			call_id = ""
		} else {
			call.id = id
			id = ""
		}
		type_text, cerr := strings.clone("function", dec.alloc)
		if cerr != nil { free_tool_call_fields(call, dec.alloc); dec.err = .Out_Of_Memory; return false }
		call.type = type_text
		if _, aerr := append(calls, call); aerr != nil {
			free_tool_call_fields(call, dec.alloc)
			dec.err = .Out_Of_Memory
			return false
		}
		return true
	}
	if !has_type || is_message {
		if len(item_text) > 0 {
			if _, aerr := append(out_text, ..item_text[:]); aerr != nil {
				dec.err = .Out_Of_Memory
				return false
			}
		}
	}
	return true
}
@(private) parse_responses_response_value :: proc (dec: ^Dec, resp: ^Responses_Response) -> bool {
	resp.allocator = dec.alloc
	if !dec_enter_object(dec) { return false }
	success := false
	defer if !success { responses_response_destroy(resp) }
	text_buf: [dynamic]u8
	text_buf.allocator = dec.alloc
	defer delete(text_buf)
	calls: [dynamic]Tool_Call
	calls.allocator = dec.alloc
	defer if !success {
		for call in calls { free_tool_call_fields(call, dec.alloc) }
		if raw_data(calls) != nil { runtime.delete(calls[:], dec.alloc) }
	}
	first := true
	for {
		key, has_more := dec_next_field(dec, &first)
		if !has_more { break }
		switch key {
		case "id": replace_owned_string(&resp.id, dec_read_string_owned(dec), dec.alloc)
		case "object": replace_owned_string(&resp.object, dec_read_string_owned(dec), dec.alloc)
		case "status": replace_owned_string(&resp.status, dec_read_string_owned(dec), dec.alloc)
		case "model": replace_owned_string(&resp.model, dec_read_string_owned(dec), dec.alloc)
		case "created_at": resp.created_at = dec_read_i64(dec)
		case "output":
			kind := dec_peek(dec)
			if kind == .Null {
				dec_read_null(dec)
			} else if kind != .Array || !dec_enter_array(dec) {
				dec.err = .Invalid_Json
			} else {
				elem_first := true
				for {
					has_elem, eerr := njson.cursor_next_elem(&dec.c, &elem_first)
					if eerr.code != .None {
						dec_fail(dec, eerr)
						break
					}
					if !has_elem { break }
					if !parse_responses_item_value(dec, &text_buf, &calls) { break }
				}
			}
		case "usage":
			usage, present := parse_usage_value(dec)
			if dec.err == .None {
				resp.usage = usage
				resp.has_usage = present
			}
		case: dec_skip(dec)
		}
		if dec.err != .None { break }
	}
	if dec.err != .None { return false }
	if len(text_buf) > 0 {
		text, cerr := strings.clone(string(text_buf[:]), dec.alloc)
		if cerr != nil { dec.err = .Out_Of_Memory; return false }
		resp.output_text = text
	}
	resp.tool_calls = calls[:]
	success = true
	return true
}
@(private) parse_responses_response :: proc (body: []u8, allocator: runtime.Allocator) -> (resp: Responses_Response, err: Error) {
	dec: Dec
	dec_init(&dec, body, allocator)
	defer dec_destroy(&dec)
	resp.allocator = dec.alloc
	success := false
	defer if !success { responses_response_destroy(&resp) }
	if !parse_responses_response_value(&dec, &resp) {
		if dec.err == .None { dec.err = .Invalid_Json }
		return {}, dec.err
	}
	dec_finish(&dec)
	if dec.err != .None { return {}, dec.err }
	success = true
	return resp, .None
}
