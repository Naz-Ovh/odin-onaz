// Public types, errors, owning destructors and zero-init defaults for onaz:sdk/openai.
package openai
import "base:runtime"
import "core:math"
import "onaz:encoding/njson"
import "onaz:net/http"
import "onaz:net/sse"
DEFAULT_BASE_URL :: "https://api.openai.com/v1"
Error :: enum u8 {
	None,
	Invalid_Argument,
	Http_Error,
	Sse_Error,
	Api_Error,
	Invalid_Json,
	Closed,
	Eof,
	Out_Of_Memory,
}
// Config configures one client. Empty base_url selects DEFAULT_BASE_URL and an
// empty api_key is accepted for local Ollama/vLLM servers.
Config :: struct {
	api_key:       string,
	base_url:      string,
	organization:  string,
	project:       string,
	extra_headers: []http.Header,
	http_options:  http.Options,
}
// Client owns a cloned Config; the zero value is valid and uses defaults.
Client :: struct {
	config:           Config,
	owned_extra:      []http.Header,
	owned_http:       []http.Header,
	allocator:        runtime.Allocator,
}
// Api_Error_Info is the parsed provider error body and Retry-After hints.
Api_Error_Info :: struct {
	status:          u16,
	message:         string,
	type:            string,
	param:           string,
	code:            string,
	retry_after_sec: i64,
	allocator:       runtime.Allocator,
}
// Usage carries token counts across Chat, Embedding and Responses payloads.
Usage :: struct {
	prompt_tokens:     i64,
	completion_tokens: i64,
	input_tokens:      i64,
	output_tokens:     i64,
	total_tokens:      i64,
}
// Message is one Chat Completions request message.
Message :: struct {
	role:         string,
	content:      string,
	name:         string,
	tool_call_id: string,
	tool_calls:   []Tool_Call,
}
// Tool_Def defines one function tool; parameters is raw JSON schema text.
Tool_Def :: struct {
	name:        string,
	description: string,
	parameters:  string,
	strict:      Maybe(bool),
}
// Tool_Call is a function call in a request, synchronous response or SSE delta.
// index is meaningful for streaming tool-call deltas and ignored on requests.
Tool_Call :: struct {
	id:        string,
	type:      string,
	name:      string,
	arguments: string,
	index:     int,
}
// Response_Format selects text, json_object or json_schema structured output.
// For json_schema, schema is raw JSON object text for json_schema.schema.
Response_Format :: struct {
	type:        string,
	name:        string,
	description: string,
	schema:      string,
	strict:      Maybe(bool),
}
Chat_Request :: struct {
	model:                 string,
	messages:              []Message,
	tools:                 []Tool_Def,
	tool_choice:           string,
	parallel_tool_calls:   Maybe(bool),
	response_format:       Response_Format,
	temperature:           Maybe(f64),
	top_p:                 Maybe(f64),
	max_tokens:            Maybe(i64),
	max_completion_tokens: Maybe(i64),
	stop:                  []string,
	seed:                  Maybe(i64),
	user:                  string,
	stream:                bool,
	include_usage:         bool,
}
// Chat_Response is the first choice of a synchronous Chat Completions reply.
Chat_Response :: struct {
	id:                string,
	object:            string,
	created:           i64,
	model:             string,
	role:              string,
	content:           string,
	reasoning_content: string,
	reasoning:         string,
	refusal:           string,
	tool_calls:        []Tool_Call,
	finish_reason:     string,
	usage:             Usage,
	has_usage:         bool,
	allocator:         runtime.Allocator,
}
// Chat_Chunk is one decoded SSE data delta from Chat Completions streaming.
Chat_Chunk :: struct {
	id:                string,
	object:            string,
	created:           i64,
	model:             string,
	choice_index:      int,
	role:              string,
	content:           string,
	reasoning_content: string,
	reasoning:         string,
	refusal:           string,
	tool_calls:        []Tool_Call,
	finish_reason:     string,
	has_finish_reason: bool,
	usage:             Usage,
	has_usage:         bool,
	allocator:         runtime.Allocator,
}
// Chat_Stream is one open Chat Completions SSE connection.
Chat_Stream :: struct {
	stream:    sse.Stream,
	allocator: runtime.Allocator,
	status:    u16,
	started:   bool,
	done:      bool,
	closed:    bool,
}
Embedding_Request :: struct {
	model:           string,
	input:           string,
	inputs:          []string,
	encoding_format: string,
	dimensions:      Maybe(i64),
	user:            string,
}
Embedding_Item :: struct {
	index:     int,
	embedding: []f32,
}
Embedding_Response :: struct {
	object:    string,
	model:     string,
	data:      []Embedding_Item,
	usage:     Usage,
	has_usage: bool,
	allocator: runtime.Allocator,
}
Model_Info :: struct {
	id:       string,
	object:   string,
	created:  i64,
	owned_by: string,
}
Models_Response :: struct {
	object:    string,
	data:      []Model_Info,
	allocator: runtime.Allocator,
}
File_Object :: struct {
	id:         string,
	object:     string,
	filename:   string,
	purpose:    string,
	status:     string,
	bytes:      i64,
	created_at: i64,
	allocator:  runtime.Allocator,
}
Responses_Request :: struct {
	model:               string,
	input:               string,
	instructions:        string,
	previous_response_id: string,
	max_output_tokens:   Maybe(i64),
	temperature:         Maybe(f64),
	stream:              bool,
}
Responses_Response :: struct {
	id:          string,
	object:      string,
	status:      string,
	model:       string,
	created_at:  i64,
	output_text: string,
	tool_calls:  []Tool_Call,
	usage:       Usage,
	has_usage:   bool,
	allocator:   runtime.Allocator,
}
Responses_Chunk :: struct {
	type:         string,
	delta:        string,
	text:         string,
	response:     Responses_Response,
	has_response: bool,
	allocator:    runtime.Allocator,
}
Responses_Stream :: struct {
	stream:    sse.Stream,
	allocator: runtime.Allocator,
	status:    u16,
	started:   bool,
	done:      bool,
	closed:    bool,
}
// resolve_allocator returns the caller allocator or context.allocator for zero values.
resolve_allocator :: proc (allocator: runtime.Allocator) -> runtime.Allocator {
	if allocator.procedure == nil { return context.allocator }
	return allocator
}
// free_string releases one owned string; empty strings carry no allocation.
free_string :: proc (s: string, allocator: runtime.Allocator) {
	if len(s) == 0 { return }
	alloc := resolve_allocator(allocator)
	runtime.delete(s, alloc)
}
// replace_owned_string frees an existing value before storing a new owned string.
replace_owned_string :: proc (dst: ^string, value: string, allocator: runtime.Allocator) {
	free_string(dst^, allocator)
	dst^ = value
}
// destroy_tool_calls frees tool-call strings and the backing slice.
destroy_tool_calls :: proc (calls: []Tool_Call, allocator: runtime.Allocator) {
	alloc := resolve_allocator(allocator)
	for call in calls {
		free_string(call.id, alloc)
		free_string(call.type, alloc)
		free_string(call.name, alloc)
		free_string(call.arguments, alloc)
	}
	if raw_data(calls) != nil { runtime.delete(calls, alloc) }
}
// free_bytes releases an owned byte slice if it has storage.
free_bytes :: proc (data: []u8, allocator: runtime.Allocator) {
	if raw_data(data) == nil { return }
	alloc := resolve_allocator(allocator)
	runtime.delete(data, alloc)
}
// api_error_destroy frees an Api_Error_Info and resets it.
api_error_destroy :: proc (info: ^Api_Error_Info) {
	if info == nil { return }
	alloc := resolve_allocator(info.allocator)
	free_string(info.message, alloc)
	free_string(info.type, alloc)
	free_string(info.param, alloc)
	free_string(info.code, alloc)
	info^ = Api_Error_Info{allocator = alloc}
}
// chat_response_destroy frees a Chat_Response and resets it.
chat_response_destroy :: proc (resp: ^Chat_Response) {
	if resp == nil { return }
	alloc := resolve_allocator(resp.allocator)
	free_string(resp.id, alloc)
	free_string(resp.object, alloc)
	free_string(resp.model, alloc)
	free_string(resp.role, alloc)
	free_string(resp.content, alloc)
	free_string(resp.reasoning_content, alloc)
	free_string(resp.reasoning, alloc)
	free_string(resp.refusal, alloc)
	destroy_tool_calls(resp.tool_calls, alloc)
	free_string(resp.finish_reason, alloc)
	resp^ = Chat_Response{allocator = alloc}
}
// chat_chunk_destroy frees a Chat_Chunk and resets it.
chat_chunk_destroy :: proc (chunk: ^Chat_Chunk) {
	if chunk == nil { return }
	alloc := resolve_allocator(chunk.allocator)
	free_string(chunk.id, alloc)
	free_string(chunk.object, alloc)
	free_string(chunk.model, alloc)
	free_string(chunk.role, alloc)
	free_string(chunk.content, alloc)
	free_string(chunk.reasoning_content, alloc)
	free_string(chunk.reasoning, alloc)
	free_string(chunk.refusal, alloc)
	destroy_tool_calls(chunk.tool_calls, alloc)
	free_string(chunk.finish_reason, alloc)
	chunk^ = Chat_Chunk{allocator = alloc}
}
// embedding_response_destroy frees an Embedding_Response and resets it.
embedding_response_destroy :: proc (resp: ^Embedding_Response) {
	if resp == nil { return }
	alloc := resolve_allocator(resp.allocator)
	free_string(resp.object, alloc)
	free_string(resp.model, alloc)
	for item in resp.data {
		if raw_data(item.embedding) != nil { runtime.delete(item.embedding, alloc) }
	}
	if raw_data(resp.data) != nil { runtime.delete(resp.data, alloc) }
	resp^ = Embedding_Response{allocator = alloc}
}
// models_response_destroy frees a Models_Response and resets it.
models_response_destroy :: proc (resp: ^Models_Response) {
	if resp == nil { return }
	alloc := resolve_allocator(resp.allocator)
	free_string(resp.object, alloc)
	for model in resp.data {
		free_string(model.id, alloc)
		free_string(model.object, alloc)
		free_string(model.owned_by, alloc)
	}
	if raw_data(resp.data) != nil { runtime.delete(resp.data, alloc) }
	resp^ = Models_Response{allocator = alloc}
}
// file_object_destroy frees a File_Object and resets it.
file_object_destroy :: proc (file: ^File_Object) {
	if file == nil { return }
	alloc := resolve_allocator(file.allocator)
	free_string(file.id, alloc)
	free_string(file.object, alloc)
	free_string(file.filename, alloc)
	free_string(file.purpose, alloc)
	free_string(file.status, alloc)
	file^ = File_Object{allocator = alloc}
}
// responses_response_destroy frees a Responses_Response and resets it.
responses_response_destroy :: proc (resp: ^Responses_Response) {
	if resp == nil { return }
	alloc := resolve_allocator(resp.allocator)
	free_string(resp.id, alloc)
	free_string(resp.object, alloc)
	free_string(resp.status, alloc)
	free_string(resp.model, alloc)
	free_string(resp.output_text, alloc)
	destroy_tool_calls(resp.tool_calls, alloc)
	resp^ = Responses_Response{allocator = alloc}
}
// responses_chunk_destroy frees a Responses_Chunk and resets it.
responses_chunk_destroy :: proc (chunk: ^Responses_Chunk) {
	if chunk == nil { return }
	alloc := resolve_allocator(chunk.allocator)
	free_string(chunk.type, alloc)
	free_string(chunk.delta, alloc)
	free_string(chunk.text, alloc)
	if chunk.has_response { responses_response_destroy(&chunk.response) }
	chunk^ = Responses_Chunk{allocator = alloc}
}
@(private) encode_embedding_request :: proc (req: ^Embedding_Request, allocator: runtime.Allocator) -> (body: []u8, err: Error) {
	if req == nil || len(req.model) == 0 || (len(req.inputs) == 0 && len(req.input) == 0) { return nil, .Invalid_Argument }
	buf: [dynamic]u8
	buf.allocator = allocator
	w := Json_Writer{buf = &buf}
	first := true
	jw_byte(&w, '{')
	jw_key(&w, &first, "model")
	jw_str(&w, req.model)
	jw_key(&w, &first, "input")
	if len(req.inputs) > 0 {
		jw_byte(&w, '[')
		for item, i in req.inputs {
			if i > 0 { jw_byte(&w, ',') }
			jw_str(&w, item)
		}
		jw_byte(&w, ']')
	} else {
		jw_str(&w, req.input)
	}
	if len(req.encoding_format) > 0 {
		jw_key(&w, &first, "encoding_format")
		jw_str(&w, req.encoding_format)
	}
	if value, ok := req.dimensions.?; ok {
		jw_key(&w, &first, "dimensions")
		jw_i64(&w, value)
	}
	if len(req.user) > 0 {
		jw_key(&w, &first, "user")
		jw_str(&w, req.user)
	}
	jw_byte(&w, '}')
	if w.failed {
		delete(buf)
		return nil, .Out_Of_Memory
	}
	return buf[:], .None
}
@(private) parse_embedding_item_value :: proc (dec: ^Dec) -> (item: Embedding_Item, ok: bool) {
	if !dec_enter_object(dec) { return {}, false }
	success := false
	defer if !success && raw_data(item.embedding) != nil { runtime.delete(item.embedding, dec.alloc) }
	first := true
	for {
		key, has_more := dec_next_field(dec, &first)
		if !has_more { break }
		switch key {
		case "index":
			v := dec_read_i64(dec)
			if dec.err == .None && (v < 0 || v > i64(max(int))) { dec.err = .Invalid_Json }
			if dec.err == .None { item.index = int(v) }
		case "embedding":
			kind := dec_peek(dec)
			if kind != .Array || !dec_enter_array(dec) { dec.err = .Invalid_Json; return {}, false }
			values: [dynamic]f32
			values.allocator = dec.alloc
			vec_ok := false
			defer if !vec_ok && raw_data(values) != nil { runtime.delete(values[:], dec.alloc) }
			elem_first := true
			for {
				has_elem, eerr := njson.cursor_next_elem(&dec.c, &elem_first)
				if eerr.code != .None { dec_fail(dec, eerr); return {}, false }
				if !has_elem { break }
				v, verr := njson.cursor_read_f64(&dec.c)
				if verr.code != .None { dec_fail(dec, verr); return {}, false }
				f := f32(v)
				if math.is_nan(f) || math.is_inf(f) { dec.err = .Invalid_Json; return {}, false }
				if _, aerr := append(&values, f); aerr != nil { dec.err = .Out_Of_Memory; return {}, false }
			}
			if dec.err != .None { return {}, false }
			if raw_data(item.embedding) != nil { runtime.delete(item.embedding, dec.alloc) }
			item.embedding = values[:]
			vec_ok = true
		case: dec_skip(dec)
		}
		if dec.err != .None { return {}, false }
	}
	success = dec.err == .None
	return item, success
}
@(private) parse_embedding_response :: proc (body: []u8, allocator: runtime.Allocator) -> (resp: Embedding_Response, err: Error) {
	dec: Dec
	dec_init(&dec, body, allocator)
	defer dec_destroy(&dec)
	resp.allocator = dec.alloc
	success := false
	defer if !success { embedding_response_destroy(&resp) }
	if !dec_enter_object(&dec) { return {}, dec.err }
	items: [dynamic]Embedding_Item
	items.allocator = dec.alloc
	items_ok := false
	defer if !items_ok && raw_data(items) != nil {
		for item in items { if raw_data(item.embedding) != nil { runtime.delete(item.embedding, dec.alloc) } }
		runtime.delete(items[:], dec.alloc)
	}
	first := true
	for {
		key, has_more := dec_next_field(&dec, &first)
		if !has_more { break }
		switch key {
		case "object": replace_owned_string(&resp.object, dec_read_string_owned(&dec), dec.alloc)
		case "model": replace_owned_string(&resp.model, dec_read_string_owned(&dec), dec.alloc)
		case "data":
			kind := dec_peek(&dec)
			if kind == .Null {
				dec_read_null(&dec)
			} else if kind != .Array || !dec_enter_array(&dec) {
				dec.err = .Invalid_Json
			} else {
				elem_first := true
				for {
					has_elem, eerr := njson.cursor_next_elem(&dec.c, &elem_first)
					if eerr.code != .None { dec_fail(&dec, eerr); break }
					if !has_elem { break }
					item, ok := parse_embedding_item_value(&dec)
					if !ok { break }
					if _, aerr := append(&items, item); aerr != nil {
						if raw_data(item.embedding) != nil { runtime.delete(item.embedding, dec.alloc) }
						dec.err = .Out_Of_Memory
						break
					}
				}
			}
		case "usage":
			usage, present := parse_usage_value(&dec)
			if dec.err == .None { resp.usage = usage; resp.has_usage = present }
		case: dec_skip(&dec)
		}
		if dec.err != .None { break }
	}
	dec_finish(&dec)
	if dec.err != .None { return {}, dec.err }
	resp.data = items[:]
	items_ok = true
	success = true
	return resp, .None
}
// embeddings_create creates embeddings through POST /embeddings.
@(require_results) embeddings_create :: proc (c: ^Client, req: ^Embedding_Request, api_error: ^Api_Error_Info = nil, allocator := context.allocator) -> (resp: Embedding_Response, err: Error) {
	alloc := resolve_allocator(allocator)
	body, eerr := encode_embedding_request(req, alloc)
	if eerr != .None { return {}, eerr }
	defer free_bytes(body, alloc)
	raw, _, api_err, derr := do_request(c, .POST, "/embeddings", body, "application/json", alloc)
	if derr != .None {
		deliver_api_error(api_error, &api_err)
		return {}, derr
	}
	defer free_bytes(raw, alloc)
	return parse_embedding_response(raw, alloc)
}
@(private) parse_responses_part_value :: proc (dec: ^Dec, out: ^[dynamic]u8) -> bool {
	if !dec_enter_object(dec) { return false }
	text := ""
	defer free_string(text, dec.alloc)
	is_text := true
	first := true
	for {
		key, has_more := dec_next_field(dec, &first)
		if !has_more { break }
		switch key {
		case "type":
			t := dec_read_string_transient(dec)
			is_text = t == "output_text" || t == "text"
		case "text":
			replace_owned_string(&text, dec_read_string_owned(dec), dec.alloc)
		case: dec_skip(dec)
		}
		if dec.err != .None { return false }
	}
	if is_text && len(text) > 0 {
		if _, aerr := append(out, ..transmute([]u8)text); aerr != nil {
			dec.err = .Out_Of_Memory
			return false
		}
	}
	return dec.err == .None
}
@(private) append_text_part :: proc (dec: ^Dec, out: ^[dynamic]u8) -> bool {
	if dec_peek(dec) != .Array || !dec_enter_array(dec) { dec.err = .Invalid_Json; return false }
	elem_first := true
	for {
		has_elem, eerr := njson.cursor_next_elem(&dec.c, &elem_first)
		if eerr.code != .None { dec_fail(dec, eerr); return false }
		if !has_elem { break }
		if !parse_responses_part_value(dec, out) { return false }
	}
	return true
}
