package jsonrpc

import "base:runtime"
import "core:strconv"
import "core:strings"
import njson "onaz:encoding/njson"

@(require_results)
clone_string_alloc :: proc(s: string, allocator: runtime.Allocator) -> (string, Decode_Error) {
	if len(s) == 0 {
		return "", .None
	}
	cloned, aerr := strings.clone(s, allocator)
	if aerr != nil {
		return "", .Allocation_Failed
	}
	return cloned, .None
}

@(require_results)
decode_json_string_value :: proc(raw_quoted: string, allocator: runtime.Allocator) -> (string, Decode_Error) {
	c := njson.cursor_init_string(raw_quoted)
	kind, kerr := njson.cursor_peek_kind(&c)
	if kerr.code != .None {
		return "", .Invalid_Json
	}
	if kind != .String {
		if !validate_whole_json(raw_quoted) {
			return "", .Invalid_Json
		}
		return "", .Wrong_Type
	}
	s, serr := njson.cursor_read_string_alloc(&c, allocator, true)
	if serr.code != .None {
		if serr.code == .No_Mem {
			return "", .Allocation_Failed
		}
		return "", .Invalid_Json
	}
	if terr := njson.cursor_finish_trailing(&c); terr.code != .None {
		delete(s, allocator)
		return "", .Invalid_Json
	}
	return s, .None
}

// json_as_string_value extracts the string payload from any JSON string union.
@(require_results)
json_as_string_value :: proc(v: $T) -> (string, bool) {
	#partial switch val in v {
	case string:
		return val, true
	}
	return "", false
}

// --- On-demand raw envelope scanner backed by onaz:encoding/njson ---

Json_Span :: struct {
	start: int,
	end:   int,
}

skip_ws :: proc(s: string, i: int) -> int {
	c := njson.cursor_init_string(s)
	c.pos = i
	njson.cursor_skip_ws(&c)
	return c.pos
}

@(require_results)
scan_string :: proc(s: string, start: int) -> (int, bool) {
	if start < 0 || start >= len(s) || s[start] != '"' {
		return 0, false
	}
	c := njson.cursor_init_string(s)
	c.pos = start
	if err := njson.cursor_skip(&c); err.code != .None {
		return 0, false
	}
	return c.pos, true
}

@(require_results)
scan_number :: proc(s: string, start: int) -> (int, bool) {
	if start < 0 || start >= len(s) {
		return 0, false
	}
	ch := s[start]
	if ch != '-' && (ch < '0' || ch > '9') {
		return 0, false
	}
	c := njson.cursor_init_string(s)
	c.pos = start
	if err := njson.cursor_skip(&c); err.code != .None {
		return 0, false
	}
	return c.pos, true
}

@(require_results)
scan_value :: proc(s: string, start: int, depth: int) -> (int, bool) {
	if depth > 64 {
		return 0, false
	}
	c := njson.cursor_init_string(s, u32(65 - depth))
	c.pos = start
	if err := njson.cursor_skip(&c); err.code != .None {
		return 0, false
	}
	return c.pos, true
}

// find_field_span finds the first top-level member of the object starting at
// obj_start and returns its raw value span.
@(require_results)
find_field_span :: proc(data: string, obj_start: int, key: string) -> (Json_Span, bool) {
	c := njson.cursor_init_string(data)
	c.pos = obj_start
	if err := njson.cursor_enter_object(&c); err.code != .None {
		return {}, false
	}
	key_scratch: [dynamic]u8
	key_scratch.allocator = context.allocator
	defer delete(key_scratch)
	first := true
	for {
		k, has_more, ferr := njson.cursor_next_field(&c, &first, &key_scratch)
		if ferr.code != .None {
			return {}, false
		}
		if !has_more {
			return {}, false
		}
		njson.cursor_skip_ws(&c)
		val_start := c.pos
		if serr := njson.cursor_skip(&c); serr.code != .None {
			return {}, false
		}
		if k == key {
			return Json_Span{start = val_start, end = c.pos}, true
		}
	}
}

@(require_results)
validate_whole_json :: proc(data: string) -> bool {
	c := njson.cursor_init_string(data)
	if err := njson.cursor_skip(&c); err.code != .None {
		return false
	}
	return njson.cursor_finish_trailing(&c).code == .None
}

@(require_results)
parse_u64_raw :: proc(raw: string) -> (u64, bool) {
	if len(raw) == 0 {
		return 0, false
	}
	v: u64 = 0
	for i in 0 ..< len(raw) {
		c := raw[i]
		if c < '0' || c > '9' {
			return 0, false
		}
		d := u64(c - '0')
		if v > (max(u64) - d) / 10 {
			return 0, false
		}
		v = v * 10 + d
	}
	return v, true
}

@(require_results)
parse_i64_raw :: proc(raw: string) -> (i64, bool) {
	n: int
	v, ok := strconv.parse_i64(raw, 10, &n)
	if !ok || n != len(raw) {
		return 0, false
	}
	return v, true
}

@(require_results)
parse_error_object :: proc(data: string, span: Json_Span, allocator: runtime.Allocator) -> (Rpc_Error, Decode_Error) {
	if span.start >= span.end || data[span.start] != '{' {
		return {}, .Invalid_Envelope
	}
	c := njson.cursor_init_string(data)
	c.pos = span.start
	if err := njson.cursor_enter_object(&c); err.code != .None {
		return {}, .Invalid_Envelope
	}
	key_scratch: [dynamic]u8
	key_scratch.allocator = allocator
	defer delete(key_scratch)
	first := true
	code_span: Json_Span
	msg_span: Json_Span
	data_span: Json_Span
	has_code, has_msg, has_data: bool
	for {
		k, has_more, ferr := njson.cursor_next_field(&c, &first, &key_scratch)
		if ferr.code != .None {
			return {}, .Invalid_Envelope
		}
		if !has_more {
			break
		}
		njson.cursor_skip_ws(&c)
		val_start := c.pos
		if serr := njson.cursor_skip(&c); serr.code != .None {
			return {}, .Invalid_Envelope
		}
		val_span := Json_Span{start = val_start, end = c.pos}
		switch k {
		case "code":
			if !has_code {
				code_span = val_span
				has_code = true
			}
		case "message":
			if !has_msg {
				msg_span = val_span
				has_msg = true
			}
		case "data":
			if !has_data {
				data_span = val_span
				has_data = true
			}
		}
	}
	if !has_code {
		return {}, .Invalid_Envelope
	}
	code, cok := parse_i64_raw(data[code_span.start:code_span.end])
	if !cok {
		return {}, .Invalid_Envelope
	}
	if !has_msg || data[msg_span.start] != '"' {
		return {}, .Invalid_Envelope
	}
	message, merr := decode_json_string_value(data[msg_span.start:msg_span.end], allocator)
	if merr != .None {
		return {}, merr
	}
	out := Rpc_Error{code = code, message = message}
	if has_data {
		raw := data[data_span.start:data_span.end]
		if raw == "null" {
			// no data
		} else if data[data_span.start] == '"' {
			d, derr := decode_json_string_value(raw, allocator)
			if derr != .None {
				if len(message) > 0 {
					delete(message, allocator)
				}
				return {}, derr
			}
			out.data = d
		} else {
			d, derr := clone_string_alloc(raw, allocator)
			if derr != .None {
				if len(message) > 0 {
					delete(message, allocator)
				}
				return {}, derr
			}
			out.data = d
		}
	}
	return out, .None
}

// parse_response parses one JSON-RPC 2.0 response envelope. The returned
// Rpc_Response owns its result or error strings; release it with
// rpc_response_destroy. A JSON-RPC error object is a successful parse with
// response.error set, not a returned Error.
@(require_results)
parse_response :: proc(data: string, allocator := context.allocator) -> (Rpc_Response, Error) {
	r: Response_Reader
	if serr := response_setup(&r, data, 0, allocator); serr != nil {
		return {}, serr
	}
	if _, serr := response_scan_fields(&r, false); serr != nil {
		return {}, serr
	}
	id, rpc_err, ferr := response_finalize(&r)
	if ferr != nil {
		return {}, ferr
	}
	resp: Rpc_Response
	resp.id = id
	if e, has := rpc_err.?; has {
		resp.error = e
		return resp, nil
	}
	raw := data[r.res_span.start:r.res_span.end]
	cloned, cerr := clone_string_alloc(raw, allocator)
	if cerr != .None {
		return {}, cerr
	}
	resp.result = cloned
	return resp, nil
}

// parse_batch_responses parses a JSON array of JSON-RPC responses. The
// server may return responses in any order; use batch_response_find to
// match them by id. Release with batch_responses_destroy.
@(require_results)
parse_batch_responses :: proc(data: string, allocator := context.allocator) -> ([]Rpc_Response, Error) {
	if !validate_whole_json(data) {
		return nil, Decode_Error.Invalid_Json
	}
	c := njson.cursor_init_string(data)
	njson.cursor_skip_ws(&c)
	if c.pos >= len(data) || data[c.pos] != '[' {
		return nil, Decode_Error.Invalid_Envelope
	}
	if err := njson.cursor_enter_array(&c); err.code != .None {
		return nil, Decode_Error.Invalid_Json
	}
	first := true
	has_more, eerr := njson.cursor_next_elem(&c, &first)
	if eerr.code != .None {
		return nil, Decode_Error.Invalid_Json
	}
	if !has_more {
		return nil, nil
	}
	out := make([dynamic]Rpc_Response, 0, 4, allocator)
	for {
		njson.cursor_skip_ws(&c)
		val_start := c.pos
		if serr := njson.cursor_skip(&c); serr.code != .None {
			for idx in 0 ..< len(out) {
				rpc_response_destroy(&out[idx], allocator)
			}
			delete(out)
			return nil, Decode_Error.Invalid_Json
		}
		resp, perr := parse_response(data[val_start:c.pos], allocator)
		if perr != nil {
			for idx in 0 ..< len(out) {
				rpc_response_destroy(&out[idx], allocator)
			}
			delete(out)
			return nil, perr
		}
		if _, aerr := append(&out, resp); aerr != nil {
			rpc_response_destroy(&resp, allocator)
			for idx in 0 ..< len(out) {
				rpc_response_destroy(&out[idx], allocator)
			}
			delete(out)
			return nil, Decode_Error.Allocation_Failed
		}
		has_more, eerr = njson.cursor_next_elem(&c, &first)
		if eerr.code != .None {
			for idx in 0 ..< len(out) {
				rpc_response_destroy(&out[idx], allocator)
			}
			delete(out)
			return nil, Decode_Error.Invalid_Json
		}
		if !has_more {
			break
		}
	}
	return out[:], nil
}

// batch_responses_destroy releases every response in the slice and the
// slice itself.
batch_responses_destroy :: proc(responses: ^[]Rpc_Response, allocator := context.allocator) {
	if responses == nil {
		return
	}
	for i in 0 ..< len(responses^) {
		rpc_response_destroy(&responses^[i], allocator)
	}
	if len(responses^) > 0 {
		delete(responses^, allocator)
	}
	responses^ = nil
}

// batch_response_find finds the response whose id equals id. It returns
// a pointer into responses or nil when absent.
batch_response_find :: proc(responses: []Rpc_Response, id: u64) -> (^Rpc_Response, bool) {
	for i in 0 ..< len(responses) {
		if rid, ok := responses[i].id.?; ok && rid == id {
			return &responses[i], true
		}
	}
	return nil, false
}
