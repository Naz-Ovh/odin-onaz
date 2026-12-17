// Zero-DOM JSON encoding for Gemini requests and Cursor-based decoding for
// Gemini responses. All string encoders use njson.append_json_string.
package gemini

import "base:runtime"
import "core:strconv"
import "core:strings"
import "onaz:encoding/njson"

@(private)
map_njson_error :: proc (err: njson.Error) -> Error {
	if err.code == .None { return .None }
	if err.code == .No_Mem { return .Out_Of_Memory }
	return .Invalid_Json
}

@(private)
Jw :: struct {
	buf: [dynamic]u8,
	err: Error,
}

@(private)
jw_init :: proc (w: ^Jw, allocator: runtime.Allocator) {
	w.buf.allocator = allocator
	w.err = .None
}

@(private)
jw_put :: proc (w: ^Jw, text: string) {
	if w.err != .None || len(text) == 0 { return }
	if _, aerr := append(&w.buf, ..transmute([]u8)text); aerr != nil {
		w.err = .Out_Of_Memory
	}
}

@(private)
jw_byte :: proc (w: ^Jw, b: u8) {
	if w.err != .None { return }
	if _, aerr := append(&w.buf, b); aerr != nil {
		w.err = .Out_Of_Memory
	}
}

@(private)
jw_string :: proc (w: ^Jw, text: string) {
	if w.err != .None { return }
	if merr := njson.marshal_to_buffer(&w.buf, text, njson.MARSHAL_DEFAULT); merr != .None {
		w.err = .Out_Of_Memory if merr == .Out_Of_Memory else .Invalid_Argument
	}
}

@(private)
jw_int :: proc (w: ^Jw, value: i64) {
	if w.err != .None { return }
	tmp: [32]u8
	text, ok := strconv.write_int(tmp[:], value, 10)
	if !ok {
		w.err = .Invalid_Argument
		return
	}
	jw_put(w, text)
}

@(private)
jw_float :: proc (w: ^Jw, value: f64) {
	if w.err != .None { return }
	tmp: [64]u8
	text, ok := strconv.write_float(tmp[:], value, 'g', -1, 64, {})
	if !ok {
		w.err = .Invalid_Argument
		return
	}
	jw_put(w, text)
}

@(private)
jw_bool :: proc (w: ^Jw, value: bool) {
	jw_put(w, "true" if value else "false")
}

@(private)
jw_member_key :: proc (w: ^Jw, first: ^bool, key: string) {
	if !first^ { jw_byte(w, ',') }
	first^ = false
	jw_string(w, key)
	jw_byte(w, ':')
}

@(private)
json_value_valid :: proc (text: string) -> bool {
	c := njson.cursor_init_string(text)
	if err := njson.cursor_skip(&c); err.code != .None { return false }
	return njson.cursor_finish_trailing(&c).code == .None
}

@(private)
jw_raw :: proc (w: ^Jw, text, fallback: string) {
	if w.err != .None { return }
	if len(text) == 0 {
		jw_put(w, fallback)
		return
	}
	if !json_value_valid(text) {
		w.err = .Invalid_Json
		return
	}
	jw_put(w, text)
}

@(private)
encode_part :: proc (w: ^Jw, part: Part) {
	jw_byte(w, '{')
	first := true
	if len(part.text) > 0 {
		jw_member_key(w, &first, "text")
		jw_string(w, part.text)
	}
	if data, ok := part.inline_data.?; ok {
		jw_member_key(w, &first, "inlineData")
		jw_put(w, `{"mimeType":`)
		jw_string(w, data.mime_type)
		jw_put(w, `,"data":`)
		jw_string(w, data.data)
		jw_byte(w, '}')
	}
	if call, ok := part.function_call.?; ok {
		jw_member_key(w, &first, "functionCall")
		jw_put(w, `{"name":`)
		jw_string(w, call.name)
		jw_put(w, `,"args":`)
		jw_raw(w, call.args, "{}")
		jw_byte(w, '}')
	}
	if response, ok := part.function_response.?; ok {
		jw_member_key(w, &first, "functionResponse")
		jw_put(w, `{"name":`)
		jw_string(w, response.name)
		jw_put(w, `,"response":`)
		jw_raw(w, response.response, "{}")
		jw_byte(w, '}')
	}
	jw_byte(w, '}')
}

@(private)
encode_content :: proc (w: ^Jw, content: Content) {
	jw_byte(w, '{')
	first := true
	if len(content.role) > 0 {
		jw_member_key(w, &first, "role")
		jw_string(w, content.role)
	}
	jw_member_key(w, &first, "parts")
	jw_byte(w, '[')
	for part, i in content.parts {
		if i > 0 { jw_byte(w, ',') }
		encode_part(w, part)
	}
	jw_byte(w, ']')
	jw_byte(w, '}')
}

@(private)
encode_tool :: proc (w: ^Jw, tool: Tool) {
	jw_put(w, `{"functionDeclarations":[`)
	for decl, i in tool.function_declarations {
		if i > 0 { jw_byte(w, ',') }
		jw_byte(w, '{')
		first := true
		jw_member_key(w, &first, "name")
		jw_string(w, decl.name)
		if len(decl.description) > 0 {
			jw_member_key(w, &first, "description")
			jw_string(w, decl.description)
		}
		if len(decl.parameters) > 0 {
			jw_member_key(w, &first, "parameters")
			jw_raw(w, decl.parameters, "{}")
		}
		jw_byte(w, '}')
	}
	jw_put(w, "]}")
}

@(private)
encode_generation_config :: proc (w: ^Jw, cfg: Generation_Config) {
	jw_byte(w, '{')
	first := true
	if v, ok := cfg.temperature.?; ok {
		jw_member_key(w, &first, "temperature"); jw_float(w, v)
	}
	if v, ok := cfg.top_p.?; ok {
		jw_member_key(w, &first, "topP"); jw_float(w, v)
	}
	if v, ok := cfg.top_k.?; ok {
		jw_member_key(w, &first, "topK"); jw_int(w, i64(v))
	}
	if v, ok := cfg.candidate_count.?; ok {
		jw_member_key(w, &first, "candidateCount"); jw_int(w, i64(v))
	}
	if v, ok := cfg.max_output_tokens.?; ok {
		jw_member_key(w, &first, "maxOutputTokens"); jw_int(w, i64(v))
	}
	if len(cfg.stop_sequences) > 0 {
		jw_member_key(w, &first, "stopSequences")
		jw_byte(w, '[')
		for seq, i in cfg.stop_sequences {
			if i > 0 { jw_byte(w, ',') }
			jw_string(w, seq)
		}
		jw_byte(w, ']')
	}
	if len(cfg.response_mime_type) > 0 {
		jw_member_key(w, &first, "responseMimeType")
		jw_string(w, cfg.response_mime_type)
	}
	if len(cfg.response_schema) > 0 {
		jw_member_key(w, &first, "responseSchema")
		jw_raw(w, cfg.response_schema, "{}")
	}
	if v, ok := cfg.presence_penalty.?; ok {
		jw_member_key(w, &first, "presencePenalty"); jw_float(w, v)
	}
	if v, ok := cfg.frequency_penalty.?; ok {
		jw_member_key(w, &first, "frequencyPenalty"); jw_float(w, v)
	}
	if v, ok := cfg.seed.?; ok {
		jw_member_key(w, &first, "seed"); jw_int(w, i64(v))
	}
	if v, ok := cfg.response_logprobs.?; ok {
		jw_member_key(w, &first, "responseLogprobs"); jw_bool(w, v)
	}
	jw_byte(w, '}')
}

// encode_generate_request serializes a Generate_Request into owned JSON bytes.
@(require_results)
encode_generate_request :: proc (
	req: Generate_Request,
	allocator := context.allocator,
) -> (
	[]u8,
	Error,
) {
	alloc := allocator
	if alloc.procedure == nil { alloc = context.allocator }
	w: Jw
	jw_init(&w, alloc)
	jw_byte(&w, '{')
	first := true
	jw_member_key(&w, &first, "contents")
	jw_byte(&w, '[')
	for content, i in req.contents {
		if i > 0 { jw_byte(&w, ',') }
		encode_content(&w, content)
	}
	jw_byte(&w, ']')
	if sys, ok := req.system_instruction.?; ok {
		jw_member_key(&w, &first, "systemInstruction")
		encode_content(&w, sys)
	}
	if len(req.tools) > 0 {
		jw_member_key(&w, &first, "tools")
		jw_byte(&w, '[')
		for tool, i in req.tools {
			if i > 0 { jw_byte(&w, ',') }
			encode_tool(&w, tool)
		}
		jw_byte(&w, ']')
	}
	if tc, ok := req.tool_config.?; ok {
		jw_member_key(&w, &first, "toolConfig")
		jw_put(&w, `{"functionCallingConfig":{`)
		fcc_first := true
		if fcc, f_ok := tc.function_calling_config.?; f_ok {
			if len(fcc.mode) > 0 {
				jw_member_key(&w, &fcc_first, "mode")
				jw_string(&w, fcc.mode)
			}
			if len(fcc.allowed_function_names) > 0 {
				jw_member_key(&w, &fcc_first, "allowedFunctionNames")
				jw_byte(&w, '[')
				for name, i in fcc.allowed_function_names {
					if i > 0 { jw_byte(&w, ',') }
					jw_string(&w, name)
				}
				jw_byte(&w, ']')
			}
		}
		jw_put(&w, `}}`)
	}
	if cfg, ok := req.generation_config.?; ok {
		jw_member_key(&w, &first, "generationConfig")
		encode_generation_config(&w, cfg)
	}
	jw_byte(&w, '}')
	if w.err != .None {
		delete(w.buf)
		return nil, w.err
	}
	return w.buf[:], .None
}

@(private, require_results)
finish_array :: proc (arr: ^[dynamic]$T, allocator: runtime.Allocator) -> ([]T, Error) {
	n := len(arr^)
	if n == 0 {
		delete(arr^)
		return nil, .None
	}
	out, aerr := make([]T, n, allocator)
	if aerr != nil { return nil, .Out_Of_Memory }
	copy(out, arr^[:])
	delete(arr^)
	return out, .None
}

@(private, require_results)
read_owned_string :: proc (c: ^njson.Cursor, allocator: runtime.Allocator) -> (string, Error) {
	kind, kerr := njson.cursor_peek_kind(c)
	if kerr.code != .None { return "", map_njson_error(kerr) }
	if kind == .Null {
		nerr := njson.cursor_read_null(c)
		if nerr.code != .None { return "", map_njson_error(nerr) }
		return "", .None
	}
	if kind != .String { return "", .Invalid_Json }
	text, serr := njson.cursor_read_string_alloc(c, allocator, true)
	if serr.code != .None { return "", map_njson_error(serr) }
	return text, .None
}

@(private, require_results)
read_owned_raw :: proc (c: ^njson.Cursor, allocator: runtime.Allocator) -> (string, Error) {
	kind, kerr := njson.cursor_peek_kind(c)
	if kerr.code != .None { return "", map_njson_error(kerr) }
	if kind == .Null {
		nerr := njson.cursor_read_null(c)
		if nerr.code != .None { return "", map_njson_error(nerr) }
		return "", .None
	}
	raw, rerr := njson.cursor_read_raw(c)
	if rerr.code != .None { return "", map_njson_error(rerr) }
	if len(raw) == 0 { return "", .None }
	out, aerr := make([]u8, len(raw), allocator)
	if aerr != nil { return "", .Out_Of_Memory }
	copy(out, raw)
	return string(out), .None
}

@(private, require_results)
read_maybe_int :: proc (c: ^njson.Cursor) -> (Maybe(int), Error) {
	kind, kerr := njson.cursor_peek_kind(c)
	if kerr.code != .None { return nil, map_njson_error(kerr) }
	if kind == .Null {
		nerr := njson.cursor_read_null(c)
		if nerr.code != .None { return nil, map_njson_error(nerr) }
		return nil, .None
	}
	v, ierr := njson.cursor_read_i64(c)
	if ierr.code != .None { return nil, map_njson_error(ierr) }
	if v < i64(min(int)) || v > i64(max(int)) { return nil, .Invalid_Json }
	return int(v), .None
}

@(private, require_results)
read_maybe_f64 :: proc (c: ^njson.Cursor) -> (Maybe(f64), Error) {
	kind, kerr := njson.cursor_peek_kind(c)
	if kerr.code != .None { return nil, map_njson_error(kerr) }
	if kind == .Null {
		nerr := njson.cursor_read_null(c)
		if nerr.code != .None { return nil, map_njson_error(nerr) }
		return nil, .None
	}
	v, ferr := njson.cursor_read_f64(c)
	if ferr.code != .None { return nil, map_njson_error(ferr) }
	return v, .None
}


@(private, require_results)
encode_embed_request :: proc (
	req: Embed_Request,
	model: string,
	allocator: runtime.Allocator,
) -> (
	[]u8,
	Error,
) {
	w: Jw
	jw_init(&w, allocator)
	jw_byte(&w, '{')
	first := true
	jw_member_key(&w, &first, "model")
	m := req.model
	if len(m) == 0 { m = model }
	if strings.has_prefix(m, "/") { m = m[1:] }
	if strings.has_prefix(m, "models/") {
		jw_string(&w, m)
	} else {
		jw_put(&w, `"models/`)
		jw_put(&w, m)
		jw_byte(&w, '"')
	}
	jw_member_key(&w, &first, "content")
	encode_content(&w, req.content)
	if len(req.task_type) > 0 {
		jw_member_key(&w, &first, "taskType")
		jw_string(&w, req.task_type)
	}
	if len(req.title) > 0 {
		jw_member_key(&w, &first, "title")
		jw_string(&w, req.title)
	}
	if v, ok := req.output_dimensionality.?; ok {
		jw_member_key(&w, &first, "outputDimensionality")
		jw_int(&w, i64(v))
	}
	jw_byte(&w, '}')
	if w.err != .None {
		delete(w.buf)
		return nil, w.err
	}
	return w.buf[:], .None
}

@(private, require_results)
parse_embed_response :: proc (
	body: []u8,
	allocator: runtime.Allocator,
) -> (
	resp: Embed_Response,
	err: Error,
) {
	resp.allocator = allocator
	c := njson.cursor_init(body)
	scratch: [dynamic]u8
	scratch.allocator = allocator
	defer delete(scratch)
	if oerr := njson.cursor_enter_object(&c); oerr.code != .None { return {}, map_njson_error(oerr) }
	first := true
	for {
		key, has_more, ferr := njson.cursor_next_field(&c, &first, &scratch)
		if ferr.code != .None { embed_response_destroy(&resp); return {}, map_njson_error(ferr) }
		if !has_more { break }
		if key != "embedding" {
			if serr := njson.cursor_skip(&c); serr.code != .None { embed_response_destroy(&resp); return {}, map_njson_error(serr) }
			continue
		}
		if eerr := njson.cursor_enter_object(&c); eerr.code != .None { embed_response_destroy(&resp); return {}, map_njson_error(eerr) }
		efirst := true
		for {
			ekey, emore, eferr := njson.cursor_next_field(&c, &efirst, &scratch)
			if eferr.code != .None { embed_response_destroy(&resp); return {}, map_njson_error(eferr) }
			if !emore { break }
			if ekey != "values" {
				if serr := njson.cursor_skip(&c); serr.code != .None { embed_response_destroy(&resp); return {}, map_njson_error(serr) }
				continue
			}
			if aerr := njson.cursor_enter_array(&c); aerr.code != .None { embed_response_destroy(&resp); return {}, map_njson_error(aerr) }
			values: [dynamic]f64
			values.allocator = allocator
			vfirst := true
			for {
				vmore, vmerr := njson.cursor_next_elem(&c, &vfirst)
				if vmerr.code != .None { delete(values); embed_response_destroy(&resp); return {}, map_njson_error(vmerr) }
				if !vmore { break }
				v, verr := njson.cursor_read_f64(&c)
				if verr.code != .None { delete(values); embed_response_destroy(&resp); return {}, map_njson_error(verr) }
				if _, ap := append(&values, v); ap != nil { delete(values); embed_response_destroy(&resp); return {}, .Out_Of_Memory }
			}
			sliced, ferr2 := finish_array(&values, allocator)
			if ferr2 != .None { delete(values); embed_response_destroy(&resp); return {}, ferr2 }
			embed_response_destroy(&resp)
			resp.values = sliced
		}
	}
	if terr := njson.cursor_finish_trailing(&c); terr.code != .None { embed_response_destroy(&resp); return {}, map_njson_error(terr) }
	return resp, .None
}

// parse_api_error decodes a Google error envelope into info. Non-JSON or
// malformed bodies still produce an Api_Error_Info carrying http_status with
// empty message/status strings.
@(require_results)
parse_api_error :: proc (
	body: []u8,
	http_status: u16,
	allocator: runtime.Allocator,
) -> (
	info: Api_Error_Info,
) {
	info.http_status = http_status
	info.allocator = allocator
	c := njson.cursor_init(body)
	scratch: [dynamic]u8
	scratch.allocator = allocator
	defer delete(scratch)
	if err := njson.cursor_enter_object(&c); err.code != .None { return info }
	first := true
	for {
		key, has_more, ferr := njson.cursor_next_field(&c, &first, &scratch)
		if ferr.code != .None { api_error_destroy(&info); return Api_Error_Info{http_status = http_status, allocator = allocator} }
		if !has_more { break }
		if key != "error" {
			if serr := njson.cursor_skip(&c); serr.code != .None { api_error_destroy(&info); return Api_Error_Info{http_status = http_status, allocator = allocator} }
			continue
		}
		kind, kerr := njson.cursor_peek_kind(&c)
		if kerr.code != .None || kind != .Object {
			api_error_destroy(&info)
			return Api_Error_Info{http_status = http_status, allocator = allocator}
		}
		if eerr := njson.cursor_enter_object(&c); eerr.code != .None { api_error_destroy(&info); return Api_Error_Info{http_status = http_status, allocator = allocator} }
		efirst := true
		for {
			ekey, emore, eferr := njson.cursor_next_field(&c, &efirst, &scratch)
			if eferr.code != .None { api_error_destroy(&info); return Api_Error_Info{http_status = http_status, allocator = allocator} }
			if !emore { break }
			switch ekey {
			case "code":
				v, verr := read_maybe_int(&c)
				if verr != .None { api_error_destroy(&info); return Api_Error_Info{http_status = http_status, allocator = allocator} }
				if n, ok := v.?; ok { info.code = n }
			case "message":
				s, serr := read_owned_string(&c, allocator)
				if serr != .None { api_error_destroy(&info); return Api_Error_Info{http_status = http_status, allocator = allocator} }
				free_owned_string(info.message, allocator)
				info.message = s
			case "status":
				s, serr := read_owned_string(&c, allocator)
				if serr != .None { api_error_destroy(&info); return Api_Error_Info{http_status = http_status, allocator = allocator} }
				free_owned_string(info.status, allocator)
				info.status = s
			case:
				if serr := njson.cursor_skip(&c); serr.code != .None { api_error_destroy(&info); return Api_Error_Info{http_status = http_status, allocator = allocator} }
			}
		}
	}
	return info
}
