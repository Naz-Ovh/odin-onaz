package rpc

import "base:runtime"
import json "core:encoding/json"
import "core:strconv"
import "core:strings"
import types "onaz:chain/evm/types"

// --- Strict Ethereum JSON value parsing ---

// parse_quantity_u256 parses an Ethereum JSON-RPC QUANTITY into a U256.
// A bare prefix ("0x"), leading zeros ("0x01") and non-hex are rejected;
// "0x0" is valid.
@(require_results)
parse_quantity_u256 :: proc(s: string) -> (types.U256, Error) {
	if len(s) < 3 || s[0] != '0' || (s[1] != 'x' && s[1] != 'X') {
		return {}, Decode_Error.Invalid_Quantity
	}
	t := s[2:]
	if len(t) > 1 && t[0] == '0' {
		return {}, Decode_Error.Invalid_Quantity
	}
	for i in 0 ..< len(t) {
		if _, ok := types.hex_nibble(t[i]); !ok {
			return {}, Decode_Error.Invalid_Quantity
		}
	}
	v, err := types.u256_from_quantity_hex(s)
	if err == .Overflow {
		return {}, Decode_Error.Overflow
	}
	if err != .None {
		return {}, Decode_Error.Invalid_Quantity
	}
	return v, nil
}

// parse_quantity_u64 parses an Ethereum QUANTITY into a u64, rejecting
// values above u64 max with Decode_Error.Overflow.
@(require_results)
parse_quantity_u64 :: proc(s: string) -> (u64, Error) {
	v, err := parse_quantity_u256(s)
	if err != nil {
		return 0, err
	}
	out, terr := types.u256_to_u64(v)
	if terr != .None {
		return 0, Decode_Error.Overflow
	}
	return out, nil
}

// parse_data_bytes parses an Ethereum DATA string (mandatory 0x prefix,
// an even number of hex digits) into a fresh caller-owned byte slice.
@(require_results)
parse_data_bytes :: proc(s: string, allocator := context.allocator) -> ([]u8, Error) {
	if len(s) < 2 || s[0] != '0' || (s[1] != 'x' && s[1] != 'X') {
		return nil, Decode_Error.Invalid_Hex
	}
	hexpart := s[2:]
	if len(hexpart) % 2 != 0 {
		return nil, Decode_Error.Invalid_Hex
	}
	if len(hexpart) == 0 {
		return nil, nil
	}
	out, aerr := make([]u8, len(hexpart) / 2, allocator)
	if aerr != nil {
		return nil, Decode_Error.Allocation_Failed
	}
	if _, herr := types.hex_decode_buf(hexpart, out); herr != .None {
		delete(out, allocator)
		return nil, Decode_Error.Invalid_Hex
	}
	return out, nil
}

// parse_data_address parses a 20-byte address DATA string.
@(require_results)
parse_data_address :: proc(s: string) -> (types.Address, Error) {
	if len(s) != 42 || s[0] != '0' || (s[1] != 'x' && s[1] != 'X') {
		return {}, Decode_Error.Invalid_Address
	}
	addr: types.Address
	if _, err := types.hex_decode_buf(s[2:], addr[:]); err != .None {
		return {}, Decode_Error.Invalid_Address
	}
	return addr, nil
}

// parse_data_hash parses a 32-byte hash DATA string.
@(require_results)
parse_data_hash :: proc(s: string) -> (types.Hash, Error) {
	if len(s) != 66 || s[0] != '0' || (s[1] != 'x' && s[1] != 'X') {
		return {}, Decode_Error.Invalid_Hash
	}
	h: types.Hash
	if _, err := types.hex_decode_buf(s[2:], h[:]); err != .None {
		return {}, Decode_Error.Invalid_Hash
	}
	return h, nil
}

@(private, require_results)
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

@(private, require_results)
decode_json_string_value :: proc(raw_quoted: string, allocator: runtime.Allocator) -> (string, Decode_Error) {
	v, jerr := json.parse_string(raw_quoted, json.DEFAULT_SPECIFICATION, true, allocator)
	if jerr != nil {
		return "", .Invalid_Json
	}
	s, ok := json_as_string_value(v)
	if !ok {
		json.destroy_value(v, allocator)
		return "", .Wrong_Type
	}
	// For a JSON string, destroy_value would free s; hand ownership over.
	return s, .None
}

@(private, require_results)
json_as_string_value :: proc(v: json.Value) -> (string, bool) {
	switch val in v {
	case json.String:
		return string(val), true
	case json.Null, json.Integer, json.Float, json.Boolean, json.Array, json.Object:
		return "", false
	}
	return "", false
}

// --- Minimal strict JSON scanner for raw envelope extraction ---

@(private)
Json_Span :: struct {
	start: int,
	end:   int,
}

@(private)
skip_ws :: proc(s: string, i: int) -> int {
	j := i
	for j < len(s) && (s[j] == ' ' || s[j] == '\t' || s[j] == '\n' || s[j] == '\r') {
		j += 1
	}
	return j
}

@(private, require_results)
scan_string :: proc(s: string, start: int) -> (int, bool) {
	if start >= len(s) || s[start] != '"' {
		return 0, false
	}
	i := start + 1
	for i < len(s) {
		c := s[i]
		if c == '"' {
			return i + 1, true
		}
		if c < 0x20 {
			return 0, false
		}
		if c == '\\' {
			i += 1
			if i >= len(s) {
				return 0, false
			}
			switch s[i] {
			case '"', '\\', '/', 'b', 'f', 'n', 'r', 't':
				i += 1
			case 'u':
				if i + 4 >= len(s) {
					return 0, false
				}
				for k in 1 ..= 4 {
					if _, ok := types.hex_nibble(s[i + k]); !ok {
						return 0, false
					}
				}
				i += 5
			case:
				return 0, false
			}
		} else {
			i += 1
		}
	}
	return 0, false
}

@(private, require_results)
scan_number :: proc(s: string, start: int) -> (int, bool) {
	i := start
	if i < len(s) && s[i] == '-' {
		i += 1
	}
	if i >= len(s) {
		return 0, false
	}
	if s[i] == '0' {
		i += 1
	} else if s[i] >= '1' && s[i] <= '9' {
		i += 1
		for i < len(s) && s[i] >= '0' && s[i] <= '9' {
			i += 1
		}
	} else {
		return 0, false
	}
	if i < len(s) && s[i] == '.' {
		i += 1
		if i >= len(s) || s[i] < '0' || s[i] > '9' {
			return 0, false
		}
		for i < len(s) && s[i] >= '0' && s[i] <= '9' {
			i += 1
		}
	}
	if i < len(s) && (s[i] == 'e' || s[i] == 'E') {
		i += 1
		if i < len(s) && (s[i] == '+' || s[i] == '-') {
			i += 1
		}
		if i >= len(s) || s[i] < '0' || s[i] > '9' {
			return 0, false
		}
		for i < len(s) && s[i] >= '0' && s[i] <= '9' {
			i += 1
		}
	}
	return i, true
}

@(private, require_results)
scan_value :: proc(s: string, start: int, depth: int) -> (int, bool) {
	if depth > 64 {
		return 0, false
	}
	i := skip_ws(s, start)
	if i >= len(s) {
		return 0, false
	}
	switch s[i] {
	case '"':
		return scan_string(s, i)
	case '{':
		i += 1
		i = skip_ws(s, i)
		if i < len(s) && s[i] == '}' {
			return i + 1, true
		}
		for {
			i = skip_ws(s, i)
			key_end, kok := scan_string(s, i)
			if !kok {
				return 0, false
			}
			i = skip_ws(s, key_end)
			if i >= len(s) || s[i] != ':' {
				return 0, false
			}
			val_end, vok := scan_value(s, i + 1, depth + 1)
			if !vok {
				return 0, false
			}
			i = skip_ws(s, val_end)
			if i >= len(s) {
				return 0, false
			}
			if s[i] == ',' {
				i += 1
				continue
			}
			if s[i] == '}' {
				return i + 1, true
			}
			return 0, false
		}
	case '[':
		i += 1
		i = skip_ws(s, i)
		if i < len(s) && s[i] == ']' {
			return i + 1, true
		}
		for {
			val_end, vok := scan_value(s, i, depth + 1)
			if !vok {
				return 0, false
			}
			i = skip_ws(s, val_end)
			if i >= len(s) {
				return 0, false
			}
			if s[i] == ',' {
				i += 1
				i = skip_ws(s, i)
				continue
			}
			if s[i] == ']' {
				return i + 1, true
			}
			return 0, false
		}
	case 't':
		if i + 4 <= len(s) && s[i:i + 4] == "true" {
			return i + 4, true
		}
		return 0, false
	case 'f':
		if i + 5 <= len(s) && s[i:i + 5] == "false" {
			return i + 5, true
		}
		return 0, false
	case 'n':
		if i + 4 <= len(s) && s[i:i + 4] == "null" {
			return i + 4, true
		}
		return 0, false
	case:
		return scan_number(s, i)
	}
}

// find_field_span finds a top-level member of the object starting at
// obj_start and returns its raw value span. Keys are matched literally
// (the package only looks up fixed ASCII member names).
@(private, require_results)
find_field_span :: proc(data: string, obj_start: int, key: string) -> (Json_Span, bool) {
	i := skip_ws(data, obj_start)
	if i >= len(data) || data[i] != '{' {
		return {}, false
	}
	i += 1
	for {
		i = skip_ws(data, i)
		if i >= len(data) {
			return {}, false
		}
		if data[i] == '}' {
			return {}, false
		}
		if data[i] != '"' {
			return {}, false
		}
		key_end, kok := scan_string(data, i)
		if !kok {
			return {}, false
		}
		key_raw := data[i + 1:key_end - 1]
		matches := key_raw == key
		i = skip_ws(data, key_end)
		if i >= len(data) || data[i] != ':' {
			return {}, false
		}
		val_start := skip_ws(data, i + 1)
		val_end, vok := scan_value(data, val_start, 0)
		if !vok {
			return {}, false
		}
		if matches {
			return Json_Span{start = val_start, end = val_end}, true
		}
		i = skip_ws(data, val_end)
		if i >= len(data) {
			return {}, false
		}
		if data[i] == ',' {
			i += 1
			continue
		}
		if data[i] == '}' {
			return {}, false
		}
		return {}, false
	}
}

@(private, require_results)
validate_whole_json :: proc(data: string) -> bool {
	start := skip_ws(data, 0)
	if start >= len(data) {
		return false
	}
	end, ok := scan_value(data, start, 0)
	if !ok {
		return false
	}
	return skip_ws(data, end) == len(data)
}

@(private, require_results)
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

@(private, require_results)
parse_i64_raw :: proc(raw: string) -> (i64, bool) {
	n: int
	v, ok := strconv.parse_i64(raw, 10, &n)
	if !ok || n != len(raw) {
		return 0, false
	}
	return v, true
}

@(private, require_results)
parse_error_object :: proc(data: string, span: Json_Span, allocator: runtime.Allocator) -> (Rpc_Error, Decode_Error) {
	if span.start >= span.end || data[span.start] != '{' {
		return {}, .Invalid_Envelope
	}
	code_span, has_code := find_field_span(data, span.start, "code")
	if !has_code {
		return {}, .Invalid_Envelope
	}
	code, cok := parse_i64_raw(data[code_span.start:code_span.end])
	if !cok {
		return {}, .Invalid_Envelope
	}
	msg_span, has_msg := find_field_span(data, span.start, "message")
	if !has_msg || data[msg_span.start] != '"' {
		return {}, .Invalid_Envelope
	}
	message, merr := decode_json_string_value(data[msg_span.start:msg_span.end], allocator)
	if merr != .None {
		return {}, merr
	}
	out := Rpc_Error{code = code, message = message}
	if data_span, has_data := find_field_span(data, span.start, "data"); has_data {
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
	if !validate_whole_json(data) {
		return {}, Decode_Error.Invalid_Json
	}
	start := skip_ws(data, 0)
	if data[start] != '{' {
		return {}, Decode_Error.Invalid_Envelope
	}
	ver_span, has_ver := find_field_span(data, start, "jsonrpc")
	if !has_ver || data[ver_span.start] != '"' {
		return {}, Decode_Error.Invalid_Envelope
	}
	if data[ver_span.start:ver_span.end] != "\"2.0\"" {
		return {}, Decode_Error.Invalid_Envelope
	}

	resp: Rpc_Response
	id_span, has_id := find_field_span(data, start, "id")
	if !has_id {
		return {}, Decode_Error.Invalid_Envelope
	}
	id_raw := data[id_span.start:id_span.end]
	if id_raw != "null" {
		id, id_ok := parse_u64_raw(id_raw)
		if !id_ok {
			return {}, Decode_Error.Invalid_Id
		}
		resp.id = id
	}

	err_span, has_err := find_field_span(data, start, "error")
	has_error_obj := false
	if has_err && data[err_span.start:err_span.end] != "null" {
		has_error_obj = true
	}
	res_span, has_res := find_field_span(data, start, "result")
	if has_error_obj && has_res {
		return {}, Decode_Error.Invalid_Envelope
	}
	if has_error_obj {
		rerr, perr := parse_error_object(data, err_span, allocator)
		if perr != .None {
			return {}, perr
		}
		resp.error = rerr
		return resp, nil
	}
	if !has_res {
		return {}, Decode_Error.Invalid_Envelope
	}
	raw := data[res_span.start:res_span.end]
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
	i := skip_ws(data, 0)
	if data[i] != '[' {
		return nil, Decode_Error.Invalid_Envelope
	}
	out := make([dynamic]Rpc_Response, 0, 4, allocator)
	i = skip_ws(data, i + 1)
	if i < len(data) && data[i] == ']' {
		return out[:], nil
	}
	for {
		val_end, vok := scan_value(data, i, 0)
		if !vok {
			for idx in 0 ..< len(out) {
				rpc_response_destroy(&out[idx], allocator)
			}
			delete(out)
			return nil, Decode_Error.Invalid_Json
		}
		resp, perr := parse_response(data[i:val_end], allocator)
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
		i = skip_ws(data, val_end)
		if i < len(data) && data[i] == ',' {
			i = skip_ws(data, i + 1)
			continue
		}
		if i < len(data) && data[i] == ']' {
			break
		}
		for idx in 0 ..< len(out) {
			rpc_response_destroy(&out[idx], allocator)
		}
		delete(out)
		return nil, Decode_Error.Invalid_Json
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
