// SSE streaming driver and Cursor-based Generate_Response decoding for Gemini.
package gemini

import "base:runtime"
import "onaz:encoding/njson"
import "onaz:net/http"
import "onaz:net/sse"

// Generate_Stream is one open SSE response. The zero value is a valid closed
// stream; release with stream_close.
Generate_Stream :: struct {
	res:       http.Result,
	parser:    sse.Parser,
	status:    u16,
	http_err:  http.Error,
	allocator: runtime.Allocator,
	closed:    bool,
}

@(private, require_results)
parse_inline_data :: proc (c: ^njson.Cursor, allocator: runtime.Allocator) -> (Inline_Data, Error) {
	data: Inline_Data
	if err := njson.cursor_enter_object(c); err.code != .None { return {}, map_njson_error(err) }
	scratch: [dynamic]u8
	scratch.allocator = allocator
	defer delete(scratch)
	first := true
	for {
		key, has_more, ferr := njson.cursor_next_field(c, &first, &scratch)
		if ferr.code != .None { free_owned_string(data.mime_type, allocator); free_owned_string(data.data, allocator); return {}, map_njson_error(ferr) }
		if !has_more { break }
		switch key {
		case "mimeType":
			s, serr := read_owned_string(c, allocator)
			if serr != .None { free_owned_string(data.mime_type, allocator); free_owned_string(data.data, allocator); return {}, serr }
			free_owned_string(data.mime_type, allocator)
			data.mime_type = s
		case "data":
			s, serr := read_owned_string(c, allocator)
			if serr != .None { free_owned_string(data.mime_type, allocator); free_owned_string(data.data, allocator); return {}, serr }
			free_owned_string(data.data, allocator)
			data.data = s
		case:
			serr := njson.cursor_skip(c)
			if serr.code != .None { free_owned_string(data.mime_type, allocator); free_owned_string(data.data, allocator); return {}, map_njson_error(serr) }
		}
	}
	return data, .None
}

@(private, require_results)
parse_function_call :: proc (c: ^njson.Cursor, allocator: runtime.Allocator) -> (Function_Call, Error) {
	call: Function_Call
	if err := njson.cursor_enter_object(c); err.code != .None { return {}, map_njson_error(err) }
	scratch: [dynamic]u8
	scratch.allocator = allocator
	defer delete(scratch)
	first := true
	for {
		key, has_more, ferr := njson.cursor_next_field(c, &first, &scratch)
		if ferr.code != .None { free_owned_string(call.name, allocator); free_owned_string(call.args, allocator); return {}, map_njson_error(ferr) }
		if !has_more { break }
		switch key {
		case "name":
			s, serr := read_owned_string(c, allocator)
			if serr != .None { free_owned_string(call.name, allocator); free_owned_string(call.args, allocator); return {}, serr }
			free_owned_string(call.name, allocator)
			call.name = s
		case "args":
			s, serr := read_owned_raw(c, allocator)
			if serr != .None { free_owned_string(call.name, allocator); free_owned_string(call.args, allocator); return {}, serr }
			free_owned_string(call.args, allocator)
			call.args = s
		case:
			serr := njson.cursor_skip(c)
			if serr.code != .None { free_owned_string(call.name, allocator); free_owned_string(call.args, allocator); return {}, map_njson_error(serr) }
		}
	}
	return call, .None
}

@(private, require_results)
parse_function_response :: proc (c: ^njson.Cursor, allocator: runtime.Allocator) -> (Function_Response, Error) {
	resp: Function_Response
	if err := njson.cursor_enter_object(c); err.code != .None { return {}, map_njson_error(err) }
	scratch: [dynamic]u8
	scratch.allocator = allocator
	defer delete(scratch)
	first := true
	for {
		key, has_more, ferr := njson.cursor_next_field(c, &first, &scratch)
		if ferr.code != .None { free_owned_string(resp.name, allocator); free_owned_string(resp.response, allocator); return {}, map_njson_error(ferr) }
		if !has_more { break }
		switch key {
		case "name":
			s, serr := read_owned_string(c, allocator)
			if serr != .None { free_owned_string(resp.name, allocator); free_owned_string(resp.response, allocator); return {}, serr }
			free_owned_string(resp.name, allocator)
			resp.name = s
		case "response":
			s, serr := read_owned_raw(c, allocator)
			if serr != .None { free_owned_string(resp.name, allocator); free_owned_string(resp.response, allocator); return {}, serr }
			free_owned_string(resp.response, allocator)
			resp.response = s
		case:
			serr := njson.cursor_skip(c)
			if serr.code != .None { free_owned_string(resp.name, allocator); free_owned_string(resp.response, allocator); return {}, map_njson_error(serr) }
		}
	}
	return resp, .None
}

@(private, require_results)
parse_part :: proc (c: ^njson.Cursor, allocator: runtime.Allocator) -> (Part, Error) {
	part: Part
	if err := njson.cursor_enter_object(c); err.code != .None { return {}, map_njson_error(err) }
	scratch: [dynamic]u8
	scratch.allocator = allocator
	defer delete(scratch)
	first := true
	for {
		key, has_more, ferr := njson.cursor_next_field(c, &first, &scratch)
		if ferr.code != .None { part_destroy(&part, allocator); return {}, map_njson_error(ferr) }
		if !has_more { break }
		switch key {
		case "text":
			s, serr := read_owned_string(c, allocator)
			if serr != .None { part_destroy(&part, allocator); return {}, serr }
			free_owned_string(part.text, allocator)
			part.text = s
		case "inlineData":
			v, verr := parse_inline_data(c, allocator)
			if verr != .None { part_destroy(&part, allocator); return {}, verr }
			part.inline_data = v
		case "functionCall":
			v, verr := parse_function_call(c, allocator)
			if verr != .None { part_destroy(&part, allocator); return {}, verr }
			part.function_call = v
		case "functionResponse":
			v, verr := parse_function_response(c, allocator)
			if verr != .None { part_destroy(&part, allocator); return {}, verr }
			part.function_response = v
		case:
			serr := njson.cursor_skip(c)
			if serr.code != .None { part_destroy(&part, allocator); return {}, map_njson_error(serr) }
		}
	}
	return part, .None
}

@(private, require_results)
parse_parts :: proc (c: ^njson.Cursor, allocator: runtime.Allocator) -> ([]Part, Error) {
	kind, kerr := njson.cursor_peek_kind(c)
	if kerr.code != .None { return nil, map_njson_error(kerr) }
	if kind == .Null {
		nerr := njson.cursor_read_null(c)
		if nerr.code != .None { return nil, map_njson_error(nerr) }
		return nil, .None
	}
	if err := njson.cursor_enter_array(c); err.code != .None { return nil, map_njson_error(err) }
	arr: [dynamic]Part
	arr.allocator = allocator
	first := true
	for {
		more, merr := njson.cursor_next_elem(c, &first)
		if merr.code != .None { for i in 0 ..< len(arr) { part_destroy(&arr[i], allocator) }; delete(arr); return nil, map_njson_error(merr) }
		if !more { break }
		part, perr := parse_part(c, allocator)
		if perr != .None { for i in 0 ..< len(arr) { part_destroy(&arr[i], allocator) }; delete(arr); return nil, perr }
		if _, aerr := append(&arr, part); aerr != nil {
			part_destroy(&part, allocator)
			for i in 0 ..< len(arr) { part_destroy(&arr[i], allocator) }
			delete(arr)
			return nil, .Out_Of_Memory
		}
	}
	out, ferr := finish_array(&arr, allocator)
	if ferr != .None {
		for i in 0 ..< len(arr) { part_destroy(&arr[i], allocator) }
		delete(arr)
		return nil, ferr
	}
	return out, .None
}

@(private, require_results)
parse_content :: proc (c: ^njson.Cursor, allocator: runtime.Allocator) -> (Content, Error) {
	content: Content
	if err := njson.cursor_enter_object(c); err.code != .None { return {}, map_njson_error(err) }
	scratch: [dynamic]u8
	scratch.allocator = allocator
	defer delete(scratch)
	first := true
	for {
		key, has_more, ferr := njson.cursor_next_field(c, &first, &scratch)
		if ferr.code != .None { content_destroy(&content, allocator); return {}, map_njson_error(ferr) }
		if !has_more { break }
		switch key {
		case "role":
			s, serr := read_owned_string(c, allocator)
			if serr != .None { content_destroy(&content, allocator); return {}, serr }
			free_owned_string(content.role, allocator)
			content.role = s
		case "parts":
			parts, perr := parse_parts(c, allocator)
			if perr != .None { content_destroy(&content, allocator); return {}, perr }
			for i in 0 ..< len(content.parts) { part_destroy(&content.parts[i], allocator) }
			if content.parts != nil { runtime.delete(content.parts, allocator) }
			content.parts = parts
		case:
			serr := njson.cursor_skip(c)
			if serr.code != .None { content_destroy(&content, allocator); return {}, map_njson_error(serr) }
		}
	}
	return content, .None
}

@(private, require_results)
parse_candidate :: proc (c: ^njson.Cursor, allocator: runtime.Allocator) -> (Candidate, Error) {
	cand: Candidate
	if err := njson.cursor_enter_object(c); err.code != .None { return {}, map_njson_error(err) }
	scratch: [dynamic]u8
	scratch.allocator = allocator
	defer delete(scratch)
	first := true
	for {
		key, has_more, ferr := njson.cursor_next_field(c, &first, &scratch)
		if ferr.code != .None { candidate_destroy(&cand, allocator); return {}, map_njson_error(ferr) }
		if !has_more { break }
		switch key {
		case "content":
			v, verr := parse_content(c, allocator)
			if verr != .None { candidate_destroy(&cand, allocator); return {}, verr }
			content_destroy(&cand.content, allocator)
			cand.content = v
		case "finishReason":
			s, serr := read_owned_string(c, allocator)
			if serr != .None { candidate_destroy(&cand, allocator); return {}, serr }
			free_owned_string(cand.finish_reason, allocator)
			cand.finish_reason = s
		case "index":
			v, verr := read_maybe_int(c)
			if verr != .None { candidate_destroy(&cand, allocator); return {}, verr }
			cand.index = v
		case "tokenCount":
			v, verr := read_maybe_int(c)
			if verr != .None { candidate_destroy(&cand, allocator); return {}, verr }
			cand.token_count = v
		case "avgLogprobs":
			v, verr := read_maybe_f64(c)
			if verr != .None { candidate_destroy(&cand, allocator); return {}, verr }
			cand.avg_logprobs = v
		case:
			serr := njson.cursor_skip(c)
			if serr.code != .None { candidate_destroy(&cand, allocator); return {}, map_njson_error(serr) }
		}
	}
	return cand, .None
}

@(private, require_results)
parse_candidates :: proc (c: ^njson.Cursor, allocator: runtime.Allocator) -> ([]Candidate, Error) {
	kind, kerr := njson.cursor_peek_kind(c)
	if kerr.code != .None { return nil, map_njson_error(kerr) }
	if kind == .Null {
		nerr := njson.cursor_read_null(c)
		if nerr.code != .None { return nil, map_njson_error(nerr) }
		return nil, .None
	}
	if err := njson.cursor_enter_array(c); err.code != .None { return nil, map_njson_error(err) }
	arr: [dynamic]Candidate
	arr.allocator = allocator
	first := true
	for {
		more, merr := njson.cursor_next_elem(c, &first)
		if merr.code != .None { for i in 0 ..< len(arr) { candidate_destroy(&arr[i], allocator) }; delete(arr); return nil, map_njson_error(merr) }
		if !more { break }
		cand, cerr := parse_candidate(c, allocator)
		if cerr != .None { for i in 0 ..< len(arr) { candidate_destroy(&arr[i], allocator) }; delete(arr); return nil, cerr }
		if _, aerr := append(&arr, cand); aerr != nil {
			candidate_destroy(&cand, allocator)
			for i in 0 ..< len(arr) { candidate_destroy(&arr[i], allocator) }
			delete(arr)
			return nil, .Out_Of_Memory
		}
	}
	out, ferr := finish_array(&arr, allocator)
	if ferr != .None {
		for i in 0 ..< len(arr) { candidate_destroy(&arr[i], allocator) }
		delete(arr)
		return nil, ferr
	}
	return out, .None
}

@(private, require_results)
parse_usage_metadata :: proc (c: ^njson.Cursor, allocator: runtime.Allocator) -> (Usage_Metadata, Error) {
	usage: Usage_Metadata
	if err := njson.cursor_enter_object(c); err.code != .None { return {}, map_njson_error(err) }
	scratch: [dynamic]u8
	scratch.allocator = allocator
	defer delete(scratch)
	first := true
	for {
		key, has_more, ferr := njson.cursor_next_field(c, &first, &scratch)
		if ferr.code != .None { return {}, map_njson_error(ferr) }
		if !has_more { break }
		int_target: ^int
		switch key {
		case "promptTokenCount": int_target = &usage.prompt_token_count
		case "candidatesTokenCount": int_target = &usage.candidates_token_count
		case "totalTokenCount": int_target = &usage.total_token_count
		case "cachedContentTokenCount": int_target = &usage.cached_content_token_count
		case "thoughtsTokenCount": int_target = &usage.thoughts_token_count
		}
		if int_target != nil {
			v, verr := read_maybe_int(c)
			if verr != .None { return {}, verr }
			if n, ok := v.?; ok { int_target^ = n }
			continue
		}
		serr := njson.cursor_skip(c)
		if serr.code != .None { return {}, map_njson_error(serr) }
	}
	return usage, .None
}

// parse_generate_response decodes one Generate_Response JSON object. All
// owned strings and slices are allocated with allocator; empty or invalid
// input returns a zero response and an error.
@(require_results)
parse_generate_response :: proc (
	body: []u8,
	allocator := context.allocator,
) -> (
	resp: Generate_Response,
	err: Error,
) {
	alloc := allocator
	if alloc.procedure == nil { alloc = context.allocator }
	resp.allocator = alloc
	c := njson.cursor_init(body)
	scratch: [dynamic]u8
	scratch.allocator = alloc
	defer delete(scratch)
	if oerr := njson.cursor_enter_object(&c); oerr.code != .None { return {}, map_njson_error(oerr) }
	first := true
	for {
		key, has_more, ferr := njson.cursor_next_field(&c, &first, &scratch)
		if ferr.code != .None { generate_response_destroy(&resp); return {}, map_njson_error(ferr) }
		if !has_more { break }
		switch key {
		case "candidates":
			cands, cerr := parse_candidates(&c, alloc)
			if cerr != .None { generate_response_destroy(&resp); return {}, cerr }
			resp.candidates = cands
		case "usageMetadata":
			usage, uerr := parse_usage_metadata(&c, alloc)
			if uerr != .None { generate_response_destroy(&resp); return {}, uerr }
			resp.usage_metadata = usage
		case "modelVersion":
			s, serr := read_owned_string(&c, alloc)
			if serr != .None { generate_response_destroy(&resp); return {}, serr }
			free_owned_string(resp.model_version, alloc)
			resp.model_version = s
		case "responseId":
			s, serr := read_owned_string(&c, alloc)
			if serr != .None { generate_response_destroy(&resp); return {}, serr }
			free_owned_string(resp.response_id, alloc)
			resp.response_id = s
		case:
			serr := njson.cursor_skip(&c)
			if serr.code != .None { generate_response_destroy(&resp); return {}, map_njson_error(serr) }
		}
	}
	if terr := njson.cursor_finish_trailing(&c); terr.code != .None {
		generate_response_destroy(&resp)
		return {}, map_njson_error(terr)
	}
	return resp, .None
}

@(private)
map_sse_error :: proc (err: sse.Error) -> Error {
	switch err {
	case .None:
		return .None
	case .Out_Of_Memory:
		return .Out_Of_Memory
	case .Closed:
		return .Closed
	case .Eof:
		return .Eof
	case .Invalid_Argument, .Line_Too_Long, .Event_Too_Large, .Invalid_Content_Type, .Bad_Status, .Http_Error:
		return .Sse_Error
	}
	return .Sse_Error
}

// stream_next yields the next decoded Generate_Response. Clean end of stream
// returns Error.Eof. Each returned response is owned by the caller and must be
// released with generate_response_destroy.
@(require_results)
stream_next :: proc (s: ^Generate_Stream) -> (Generate_Response, Error) {
	if s == nil { return {}, .Invalid_Argument }
	if s.closed { return {}, .Closed }
	for {
		ev: sse.Event
		got, perr := sse.parser_next(&s.parser, &ev)
		if got {
			if len(ev.data) == 0 { continue }
			return parse_generate_response(transmute([]u8)ev.data, s.allocator)
		}
		if perr != .None {
			return {}, map_sse_error(perr)
		}
		chunk, has_chunk := http.body_next(&s.res)
		if has_chunk {
			_ = sse.parser_feed(&s.parser, chunk)
			continue
		}
		if s.res.body.err != nil {
			s.http_err = s.res.body.err
			if _, is_oom := s.http_err.(runtime.Allocator_Error); is_oom {
				return {}, .Out_Of_Memory
			}
			return {}, .Http_Error
		}
		if ferr := sse.parser_finish(&s.parser); ferr != .None && ferr != .Eof {
			return {}, map_sse_error(ferr)
		}
	}
}

// stream_close discards an unfinished SSE response connection; it is idempotent
// and safe on nil or a zero stream.
stream_close :: proc (s: ^Generate_Stream) {
	if s == nil || s.closed { return }
	if s.res.body.conn != nil { s.res.body.failed = true }
	http.result_destroy(&s.res)
	sse.parser_destroy(&s.parser)
	allocator := s.allocator
	s^ = Generate_Stream{allocator = allocator, closed = true}
}

// stream_generate_content opens an SSE stream for streamGenerateContent.
// Release the returned stream with stream_close on every path after success.
@(require_results)
stream_generate_content :: proc (
	c: ^Client,
	model: string,
	req: Generate_Request,
	error_info: ^Api_Error_Info = nil,
	allocator := context.allocator,
) -> (
	Generate_Stream,
	Error,
) {
	if c == nil || len(model) == 0 { return {}, .Invalid_Argument }
	alloc := allocator
	if alloc.procedure == nil { alloc = context.allocator }
	body, eerr := encode_generate_request(req, alloc)
	if eerr != .None { return {}, eerr }
	defer runtime.delete(body, alloc)
	path, perr := build_model_path(model, "streamGenerateContent", alloc)
	if perr != .None { return {}, perr }
	url_bytes, uerr := build_url(c, string(path), "alt=sse", alloc)
	runtime.delete(path, alloc)
	if uerr != .None { return {}, uerr }
	defer runtime.delete(url_bytes, alloc)
	headers, herr := build_headers(c, nil, "application/json", alloc)
	if herr != .None { return {}, herr }
	defer runtime.delete(headers, alloc)
	opts := c.config.http_options
	opts.pool = client_pool(c)
	opts.headers = headers
	res, http_err := http.request(.POST, string(url_bytes), body, opts, alloc)
	if http_err != nil { return Generate_Stream{}, map_http_error(http_err) }
	if res.status < 200 || res.status > 299 {
		status := res.status
		aerr := fill_api_error(&res, status, error_info, alloc)
		http.result_destroy(&res)
		return Generate_Stream{}, aerr
	}
	s := Generate_Stream{res = res, status = res.status, allocator = alloc}
	sse.parser_init(&s.parser, sse.Limits{}, alloc)
	return s, .None
}
