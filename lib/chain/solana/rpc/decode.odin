package sol_rpc

import "base:runtime"
import json "core:encoding/json"
import "core:strconv"
import "core:strings"
import core "onaz:chain/solana/core"
import "onaz:net/jsonrpc"

@(private, require_results)
parse_result_json :: proc(raw: string, allocator: runtime.Allocator) -> (json.Value, Error) {
	v, jerr := json.parse_string(raw, json.DEFAULT_SPECIFICATION, true, allocator)
	if jerr != nil {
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
decode_u64_json :: proc(v: json.Value) -> (u64, Error) {
	switch val in v {
	case json.Integer:
		// core:encoding/json stores u64 values above i64 max as the
		// two's-complement bit pattern; casting back recovers the value.
		return u64(val), nil
	case json.String:
		return parse_decimal_u64(string(val))
	case json.Null, json.Float, json.Boolean, json.Array, json.Object:
		return 0, Decode_Error.Wrong_Type
	}
	return 0, Decode_Error.Wrong_Type
}

@(private, require_results)
decode_i64_json :: proc(v: json.Value) -> (i64, Error) {
	switch val in v {
	case json.Integer:
		return i64(val), nil
	case json.Null, json.Float, json.Boolean, json.String, json.Array, json.Object:
		return 0, Decode_Error.Wrong_Type
	}
	return 0, Decode_Error.Wrong_Type
}

@(private, require_results)
decode_f64_json :: proc(v: json.Value) -> (f64, Error) {
	switch val in v {
	case json.Float:
		return f64(val), nil
	case json.Integer:
		return f64(i64(val)), nil
	case json.Null, json.Boolean, json.String, json.Array, json.Object:
		return 0, Decode_Error.Wrong_Type
	}
	return 0, Decode_Error.Wrong_Type
}

@(private, require_results)
decode_bool_json :: proc(v: json.Value) -> (bool, Error) {
	switch val in v {
	case json.Boolean:
		return bool(val), nil
	case json.Null, json.Integer, json.Float, json.String, json.Array, json.Object:
		return false, Decode_Error.Wrong_Type
	}
	return false, Decode_Error.Wrong_Type
}

@(private, require_results)
decode_string_json :: proc(v: json.Value) -> (string, Error) {
	switch val in v {
	case json.String:
		return string(val), nil
	case json.Null, json.Integer, json.Float, json.Boolean, json.Array, json.Object:
		return "", Decode_Error.Wrong_Type
	}
	return "", Decode_Error.Wrong_Type
}

@(private, require_results)
decode_u8_json :: proc(v: json.Value) -> (u8, Error) {
	n, err := decode_u64_json(v)
	if err != nil {
		return 0, err
	}
	if n > 255 {
		return 0, Decode_Error.Overflow
	}
	return u8(n), nil
}

@(private, require_results)
decode_pubkey_json :: proc(v: json.Value) -> (core.Pubkey, Error) {
	s, err := decode_string_json(v)
	if err != nil {
		return {}, err
	}
	return parse_pubkey(s)
}

@(private, require_results)
decode_hash_json :: proc(v: json.Value) -> (core.Hash, Error) {
	s, err := decode_string_json(v)
	if err != nil {
		return {}, err
	}
	return parse_hash(s)
}

@(private, require_results)
decode_signature_json :: proc(v: json.Value) -> (core.Signature, Error) {
	s, err := decode_string_json(v)
	if err != nil {
		return {}, err
	}
	return parse_signature(s)
}

@(private, require_results)
decode_required_u64 :: proc(obj: json.Object, key: string) -> (u64, Error) {
	v, has := obj[key]
	if !has {
		return 0, Decode_Error.Missing_Field
	}
	return decode_u64_json(v)
}

@(private, require_results)
decode_required_i64 :: proc(obj: json.Object, key: string) -> (i64, Error) {
	v, has := obj[key]
	if !has {
		return 0, Decode_Error.Missing_Field
	}
	return decode_i64_json(v)
}

@(private, require_results)
decode_required_bool :: proc(obj: json.Object, key: string) -> (bool, Error) {
	v, has := obj[key]
	if !has {
		return false, Decode_Error.Missing_Field
	}
	return decode_bool_json(v)
}

@(private, require_results)
decode_required_string :: proc(obj: json.Object, key: string) -> (string, Error) {
	v, has := obj[key]
	if !has {
		return "", Decode_Error.Missing_Field
	}
	return decode_string_json(v)
}

@(private, require_results)
decode_required_pubkey :: proc(obj: json.Object, key: string) -> (core.Pubkey, Error) {
	v, has := obj[key]
	if !has {
		return {}, Decode_Error.Missing_Field
	}
	return decode_pubkey_json(v)
}

@(private, require_results)
decode_required_hash :: proc(obj: json.Object, key: string) -> (core.Hash, Error) {
	v, has := obj[key]
	if !has {
		return {}, Decode_Error.Missing_Field
	}
	return decode_hash_json(v)
}

@(private, require_results)
decode_opt_u64_field :: proc(obj: json.Object, key: string) -> (Maybe(u64), Error) {
	v, has := obj[key]
	if !has || json_is_null(v) {
		return nil, nil
	}
	n, err := decode_u64_json(v)
	if err != nil {
		return nil, err
	}
	return n, nil
}

@(private, require_results)
decode_opt_i64_field :: proc(obj: json.Object, key: string) -> (Maybe(i64), Error) {
	v, has := obj[key]
	if !has || json_is_null(v) {
		return nil, nil
	}
	n, err := decode_i64_json(v)
	if err != nil {
		return nil, err
	}
	return n, nil
}

@(private, require_results)
decode_opt_bool_field :: proc(obj: json.Object, key: string) -> (Maybe(bool), Error) {
	v, has := obj[key]
	if !has || json_is_null(v) {
		return nil, nil
	}
	b, err := decode_bool_json(v)
	if err != nil {
		return nil, err
	}
	return b, nil
}

@(private, require_results)
decode_opt_f64_field :: proc(obj: json.Object, key: string) -> (Maybe(f64), Error) {
	v, has := obj[key]
	if !has || json_is_null(v) {
		return nil, nil
	}
	f, err := decode_f64_json(v)
	if err != nil {
		return nil, err
	}
	return f, nil
}

@(private, require_results)
decode_opt_string_field :: proc(obj: json.Object, key: string) -> (Maybe(string), Error) {
	v, has := obj[key]
	if !has || json_is_null(v) {
		return nil, nil
	}
	s, err := decode_string_json(v)
	if err != nil {
		return nil, err
	}
	return s, nil
}

@(private, require_results)
decode_opt_string_owned :: proc(obj: json.Object, key: string, allocator: runtime.Allocator) -> (Maybe(string), Error) {
	v, has := obj[key]
	if !has || json_is_null(v) {
		return nil, nil
	}
	s, err := decode_string_json(v)
	if err != nil {
		return nil, err
	}
	cloned, cerr := strings.clone(s, allocator)
	if cerr != nil {
		return nil, Decode_Error.Allocation_Failed
	}
	return cloned, nil
}

@(private, require_results)
decode_opt_signature_field :: proc(obj: json.Object, key: string) -> (Maybe(core.Signature), Error) {
	v, has := obj[key]
	if !has || json_is_null(v) {
		return nil, nil
	}
	sig, err := decode_signature_json(v)
	if err != nil {
		return nil, err
	}
	return sig, nil
}

@(private, require_results)
decode_opt_commitment_field :: proc(obj: json.Object, key: string) -> (Maybe(Commitment), Error) {
	v, has := obj[key]
	if !has || json_is_null(v) {
		return nil, nil
	}
	s, err := decode_string_json(v)
	if err != nil {
		return nil, err
	}
	c, cerr := parse_commitment(s)
	if cerr != nil {
		return nil, cerr
	}
	return c, nil
}

@(private)
write_json_value :: proc(b: ^strings.Builder, v: json.Value) {
	switch val in v {
	case json.Null:
		strings.write_string(b, "null")
	case json.Integer:
		buf: [32]u8
		s, _ := strconv.write_int(buf[:], i64(val), 10)
		strings.write_string(b, s)
	case json.Float:
		buf: [64]u8
		s, ok := strconv.write_float(buf[:], f64(val), 'g', -1, 64, {})
		if !ok || len(s) == 0 {
			strings.write_string(b, "0")
		} else {
			strings.write_string(b, s)
		}
	case json.Boolean:
		strings.write_string(b, bool(val) ? "true" : "false")
	case json.String:
		jsonrpc.write_json_string(b, string(val))
	case json.Array:
		strings.write_byte(b, '[')
		for elem, i in val {
			if i > 0 {
				strings.write_byte(b, ',')
			}
			write_json_value(b, elem)
		}
		strings.write_byte(b, ']')
	case json.Object:
		strings.write_byte(b, '{')
		first := true
		for key, elem in val {
			if !first {
				strings.write_byte(b, ',')
			}
			first = false
			jsonrpc.write_json_string(b, key)
			strings.write_byte(b, ':')
			write_json_value(b, elem)
		}
		strings.write_byte(b, '}')
	}
}

@(private, require_results)
json_value_to_raw_string :: proc(v: json.Value, allocator: runtime.Allocator) -> (string, Error) {
	b := strings.builder_make(allocator)
	defer strings.builder_destroy(&b)
	write_json_value(&b, v)
	cloned, cerr := strings.clone(strings.to_string(b), allocator)
	if cerr != nil {
		return "", Decode_Error.Allocation_Failed
	}
	return cloned, nil
}

@(private, require_results)
decode_opt_raw_json_field :: proc(obj: json.Object, key: string, allocator: runtime.Allocator) -> (Maybe(string), Error) {
	v, has := obj[key]
	if !has || json_is_null(v) {
		return nil, nil
	}
	raw, err := json_value_to_raw_string(v, allocator)
	if err != nil {
		return nil, err
	}
	return raw, nil
}

@(private, require_results)
decode_context_value :: proc(v: json.Value) -> (Context, Error) {
	obj, ok := json_as_object(v)
	if !ok {
		return {}, Decode_Error.Wrong_Type
	}
	slot, err := decode_required_u64(obj, "slot")
	if err != nil {
		return {}, err
	}
	return Context{slot = slot}, nil
}

@(private, require_results)
decode_account_info_value :: proc(v: json.Value, allocator: runtime.Allocator) -> (Account_Info, Error) {
	obj, ok := json_as_object(v)
	if !ok {
		return {}, Decode_Error.Wrong_Type
	}
	out: Account_Info
	data_v, has_data := obj["data"]
	if !has_data {
		return {}, Decode_Error.Missing_Field
	}
	data_arr, arr_ok := json_as_array(data_v)
	if !arr_ok || len(data_arr) < 2 {
		return {}, Decode_Error.Wrong_Type
	}
	data_s, sok := json_as_string_value(data_arr[0])
	if !sok {
		return {}, Decode_Error.Wrong_Type
	}
	encoding_s, eok := json_as_string_value(data_arr[1])
	if !eok || string(encoding_s) != "base64" {
		return {}, Decode_Error.Invalid_Encoding
	}
	data, derr := parse_base64_bytes(string(data_s), allocator)
	if derr != nil {
		return {}, derr
	}
	out.data = data
	var_err: Error
	out.executable, var_err = decode_required_bool(obj, "executable")
	if var_err != nil {
		account_info_destroy(&out, allocator)
		return {}, var_err
	}
	out.lamports, var_err = decode_required_u64(obj, "lamports")
	if var_err != nil {
		account_info_destroy(&out, allocator)
		return {}, var_err
	}
	out.owner, var_err = decode_required_pubkey(obj, "owner")
	if var_err != nil {
		account_info_destroy(&out, allocator)
		return {}, var_err
	}
	out.rent_epoch, var_err = decode_required_u64(obj, "rentEpoch")
	if var_err != nil {
		account_info_destroy(&out, allocator)
		return {}, var_err
	}
	out.space, var_err = decode_opt_u64_field(obj, "space")
	if var_err != nil {
		account_info_destroy(&out, allocator)
		return {}, var_err
	}
	return out, nil
}

@(private, require_results)
decode_account_info_maybe_value :: proc(v: json.Value, allocator: runtime.Allocator) -> (Maybe(Account_Info), Error) {
	if json_is_null(v) {
		return nil, nil
	}
	info, err := decode_account_info_value(v, allocator)
	if err != nil {
		return nil, err
	}
	return info, nil
}
