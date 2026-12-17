package sui_rpc

import "base:runtime"
import "core:encoding/base64"
import json "core:encoding/json"
import "core:strings"
import base58 "onaz:encoding/base58"
import sui "onaz:chain/sui/core"
import "onaz:net/jsonrpc"

// parse_u64_string strictly parses a decimal JSON string holding a u64.
// Empty input, signs, whitespace, non-digits and non-canonical leading
// zeroes yield Invalid_Number; values above u64 max yield Overflow.
@(require_results)
parse_u64_string :: proc(s: string) -> (u64, Error) {
	if len(s) == 0 {
		return 0, Decode_Error.Invalid_Number
	}
	if len(s) > 1 && s[0] == '0' {
		return 0, Decode_Error.Invalid_Number
	}
	out: u64
	for i in 0 ..< len(s) {
		c := s[i]
		if c < '0' || c > '9' {
			return 0, Decode_Error.Invalid_Number
		}
		digit := u64(c - '0')
		if out > (max(u64) - digit) / 10 {
			return 0, Decode_Error.Overflow
		}
		out = out * 10 + digit
	}
	return out, nil
}

// parse_u128_string strictly parses an unsigned decimal string into u128.
@(require_results)
parse_u128_string :: proc(s: string) -> (u128, Error) {
	if len(s) == 0 {
		return 0, Decode_Error.Invalid_Number
	}
	if len(s) > 1 && s[0] == '0' {
		return 0, Decode_Error.Invalid_Number
	}
	out: u128
	for i in 0 ..< len(s) {
		c := s[i]
		if c < '0' || c > '9' {
			return 0, Decode_Error.Invalid_Number
		}
		digit := u128(c - '0')
		if out > (max(u128) - digit) / 10 {
			return 0, Decode_Error.Overflow
		}
		out = out * 10 + digit
	}
	return out, nil
}

// parse_i128_string strictly parses a signed decimal string into i128.
// A leading '-' is accepted; leading zeroes and '+' are rejected.
@(require_results)
parse_i128_string :: proc(s: string) -> (i128, Error) {
	if len(s) == 0 {
		return 0, Decode_Error.Invalid_Number
	}
	neg := false
	body := s
	if body[0] == '-' {
		neg = true
		body = body[1:]
	}
	if len(body) == 0 {
		return 0, Decode_Error.Invalid_Number
	}
	if len(body) > 1 && body[0] == '0' {
		return 0, Decode_Error.Invalid_Number
	}
	acc: u128
	for i in 0 ..< len(body) {
		c := body[i]
		if c < '0' || c > '9' {
			return 0, Decode_Error.Invalid_Number
		}
		digit := u128(c - '0')
		if acc > (max(u128) - digit) / 10 {
			return 0, Decode_Error.Overflow
		}
		acc = acc * 10 + digit
	}
	if neg {
		limit := u128(1) << 127
		if acc > limit {
			return 0, Decode_Error.Overflow
		}
		if acc == limit {
			return min(i128), nil
		}
		return -i128(acc), nil
	}
	if acc > u128(max(i128)) {
		return 0, Decode_Error.Overflow
	}
	return i128(acc), nil
}

// parse_address parses a Sui 0x-hex address using core's short-form rules.
@(require_results)
parse_address :: proc(s: string) -> (sui.Address, Error) {
	addr, err := sui.address_from_hex(s)
	if err != .None {
		return {}, Decode_Error.Invalid_Address
	}
	return addr, nil
}

// parse_object_digest decodes a Base58 Sui object digest into 32 bytes.
@(require_results)
parse_object_digest :: proc(s: string) -> (sui.Object_Digest, Error) {
	buf: [32]u8
	n, err := base58.decode_into(buf[:], s)
	if err != .None || n != 32 {
		return {}, Decode_Error.Invalid_Digest
	}
	return sui.object_digest_from_bytes(buf), nil
}

// parse_base64_bytes strictly decodes a standard padded Base64 string.
@(require_results)
parse_base64_bytes :: proc(s: string, allocator := context.allocator) -> ([]u8, Error) {
	out, err := base64.decode(s, base64.DEC_TABLE, allocator, {.Strict})
	if err != nil {
		return nil, Decode_Error.Invalid_Base64
	}
	return out, nil
}

@(private, require_results)
generic_decode_error :: proc(err: jsonrpc.Decode_Error) -> Decode_Error {
	switch err {
	case .None:
		return .None
	case .Invalid_Json:
		return .Invalid_Json
	case .Invalid_Envelope:
		return .Invalid_Envelope
	case .Missing_Result:
		return .Missing_Result
	case .Missing_Error:
		return .Missing_Error
	case .Invalid_Id:
		return .Invalid_Id
	case .Overflow:
		return .Overflow
	case .Missing_Field:
		return .Missing_Field
	case .Wrong_Type:
		return .Wrong_Type
	case .Allocation_Failed:
		return .Allocation_Failed
	}
	return .Invalid_Json
}

@(private, require_results)
generic_error :: proc(err: jsonrpc.Error) -> Error {
	switch e in err {
	case nil:
		return nil
	case jsonrpc.Decode_Error:
		return generic_decode_error(e)
	case Transport_Error:
		return e
	case Rpc_Error:
		return e
	case jsonrpc.Opaque_Error:
		return Decode_Error.Wrong_Type
	}
	return nil
}

@(require_results)
parse_response :: proc(data: string, allocator := context.allocator) -> (Rpc_Response, Error) {
	v, err := jsonrpc.parse_response(data, allocator)
	return v, generic_error(err)
}

@(require_results)
parse_batch_responses :: proc(data: string, allocator := context.allocator) -> ([]Rpc_Response, Error) {
	v, err := jsonrpc.parse_batch_responses(data, allocator)
	return v, generic_error(err)
}

batch_response_find :: jsonrpc.batch_response_find
batch_responses_destroy :: jsonrpc.batch_responses_destroy

@(private, require_results)
clone_string_alloc :: proc(s: string, allocator: runtime.Allocator) -> (string, Error) {
	if len(s) == 0 {
		return "", nil
	}
	cloned, err := strings.clone(s, allocator)
	if err != nil {
		return "", Decode_Error.Allocation_Failed
	}
	return cloned, nil
}

@(private, require_results)
parse_result_json :: proc(raw: string, allocator: runtime.Allocator) -> (json.Value, Error) {
	v, err := json.parse_string(raw, json.DEFAULT_SPECIFICATION, true, allocator)
	if err != nil {
		return nil, Decode_Error.Invalid_Json
	}
	return v, nil
}

@(private, require_results)
json_as_object :: proc(v: json.Value) -> (json.Object, bool) {
	switch val in v {
	case json.Object:
		return val, true
	case json.Null, json.Integer, json.Float, json.Boolean, json.String, json.Array:
		return nil, false
	}
	return nil, false
}

@(private, require_results)
json_as_array :: proc(v: json.Value) -> (json.Array, bool) {
	switch val in v {
	case json.Array:
		return val, true
	case json.Null, json.Integer, json.Float, json.Boolean, json.String, json.Object:
		return nil, false
	}
	return nil, false
}

@(private, require_results)
json_as_string :: proc(v: json.Value) -> (string, bool) {
	switch val in v {
	case json.String:
		return string(val), true
	case json.Null, json.Integer, json.Float, json.Boolean, json.Array, json.Object:
		return "", false
	}
	return "", false
}

@(private, require_results)
json_is_null :: proc(v: json.Value) -> bool {
	switch _ in v {
	case json.Null:
		return true
	case json.Integer, json.Float, json.Boolean, json.String, json.Array, json.Object:
		return false
	}
	return false
}

@(private, require_results)
json_unparse_value :: proc(v: json.Value, allocator: runtime.Allocator) -> (string, Error) {
	s, err := json.unparse(v, {}, allocator)
	if err != nil {
		return "", Decode_Error.Allocation_Failed
	}
	return s, nil
}
