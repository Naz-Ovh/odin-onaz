package sol_rpc

import "base:runtime"
import "core:strings"
import njson "onaz:encoding/njson"
import core "onaz:chain/solana/core"

@(private, require_results)
decode_u64_json :: proc(v: Json_Val) -> (u64, Error) {
	switch njson.node_kind(v.doc, v.id) {
	case .Int:
		n, ok := njson.node_as_i64(v.doc, v.id)
		if !ok {
			return 0, Decode_Error.Wrong_Type
		}
		if n < 0 {
			return 0, Decode_Error.Overflow
		}
		return u64(n), nil
	case .Uint:
		n, ok := njson.node_as_u64(v.doc, v.id)
		if !ok {
			return 0, Decode_Error.Wrong_Type
		}
		return n, nil
	case .String:
		s, ok := json_as_string(v)
		if !ok {
			return 0, Decode_Error.Wrong_Type
		}
		return parse_decimal_u64(s)
	case .Null, .Float, .Bool, .Array, .Object:
		return 0, Decode_Error.Wrong_Type
	}
	return 0, Decode_Error.Wrong_Type
}

@(private, require_results)
decode_i64_json :: proc(v: Json_Val) -> (i64, Error) {
	switch njson.node_kind(v.doc, v.id) {
	case .Int:
		n, ok := njson.node_as_i64(v.doc, v.id)
		if !ok {
			return 0, Decode_Error.Wrong_Type
		}
		return n, nil
	case .Uint:
		return 0, Decode_Error.Overflow
	case .Null, .Float, .Bool, .String, .Array, .Object:
		return 0, Decode_Error.Wrong_Type
	}
	return 0, Decode_Error.Wrong_Type
}

@(private, require_results)
decode_f64_json :: proc(v: Json_Val) -> (f64, Error) {
	switch njson.node_kind(v.doc, v.id) {
	case .Float:
		n, ok := njson.node_as_f64(v.doc, v.id)
		if !ok {
			return 0, Decode_Error.Wrong_Type
		}
		return n, nil
	case .Int:
		n, ok := njson.node_as_i64(v.doc, v.id)
		if !ok {
			return 0, Decode_Error.Wrong_Type
		}
		return f64(n), nil
	case .Uint:
		return 0, Decode_Error.Overflow
	case .Null, .Bool, .String, .Array, .Object:
		return 0, Decode_Error.Wrong_Type
	}
	return 0, Decode_Error.Wrong_Type
}

@(private, require_results)
decode_bool_json :: proc(v: Json_Val) -> (bool, Error) {
	if njson.node_kind(v.doc, v.id) != .Bool {
		return false, Decode_Error.Wrong_Type
	}
	b, ok := njson.node_as_bool(v.doc, v.id)
	if !ok {
		return false, Decode_Error.Wrong_Type
	}
	return b, nil
}

@(private, require_results)
decode_string_json :: proc(v: Json_Val) -> (string, Error) {
	s, ok := json_as_string(v)
	if !ok {
		return "", Decode_Error.Wrong_Type
	}
	return s, nil
}

@(private, require_results)
decode_u8_json :: proc(v: Json_Val) -> (u8, Error) {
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
decode_pubkey_json :: proc(v: Json_Val) -> (core.Pubkey, Error) {
	s, err := decode_string_json(v)
	if err != nil {
		return {}, err
	}
	return parse_pubkey(s)
}

@(private, require_results)
decode_hash_json :: proc(v: Json_Val) -> (core.Hash, Error) {
	s, err := decode_string_json(v)
	if err != nil {
		return {}, err
	}
	return parse_hash(s)
}

@(private, require_results)
decode_signature_json :: proc(v: Json_Val) -> (core.Signature, Error) {
	s, err := decode_string_json(v)
	if err != nil {
		return {}, err
	}
	return parse_signature(s)
}

@(private, require_results)
decode_required_u64 :: proc(obj: Json_Val, key: string) -> (u64, Error) {
	v, has := json_field(obj, key)
	if !has {
		return 0, Decode_Error.Missing_Field
	}
	return decode_u64_json(v)
}

@(private, require_results)
decode_required_i64 :: proc(obj: Json_Val, key: string) -> (i64, Error) {
	v, has := json_field(obj, key)
	if !has {
		return 0, Decode_Error.Missing_Field
	}
	return decode_i64_json(v)
}

@(private, require_results)
decode_required_bool :: proc(obj: Json_Val, key: string) -> (bool, Error) {
	v, has := json_field(obj, key)
	if !has {
		return false, Decode_Error.Missing_Field
	}
	return decode_bool_json(v)
}

@(private, require_results)
decode_required_string :: proc(obj: Json_Val, key: string) -> (string, Error) {
	v, has := json_field(obj, key)
	if !has {
		return "", Decode_Error.Missing_Field
	}
	return decode_string_json(v)
}

@(private, require_results)
decode_required_pubkey :: proc(obj: Json_Val, key: string) -> (core.Pubkey, Error) {
	v, has := json_field(obj, key)
	if !has {
		return {}, Decode_Error.Missing_Field
	}
	return decode_pubkey_json(v)
}

@(private, require_results)
decode_required_hash :: proc(obj: Json_Val, key: string) -> (core.Hash, Error) {
	v, has := json_field(obj, key)
	if !has {
		return {}, Decode_Error.Missing_Field
	}
	return decode_hash_json(v)
}

@(private, require_results)
decode_opt_u64_field :: proc(obj: Json_Val, key: string) -> (Maybe(u64), Error) {
	v, has := json_field(obj, key)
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
decode_opt_i64_field :: proc(obj: Json_Val, key: string) -> (Maybe(i64), Error) {
	v, has := json_field(obj, key)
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
decode_opt_bool_field :: proc(obj: Json_Val, key: string) -> (Maybe(bool), Error) {
	v, has := json_field(obj, key)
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
decode_opt_f64_field :: proc(obj: Json_Val, key: string) -> (Maybe(f64), Error) {
	v, has := json_field(obj, key)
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
decode_opt_string_field :: proc(obj: Json_Val, key: string) -> (Maybe(string), Error) {
	v, has := json_field(obj, key)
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
decode_opt_string_owned :: proc(obj: Json_Val, key: string, allocator: runtime.Allocator) -> (Maybe(string), Error) {
	v, has := json_field(obj, key)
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
decode_opt_signature_field :: proc(obj: Json_Val, key: string) -> (Maybe(core.Signature), Error) {
	v, has := json_field(obj, key)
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
decode_opt_commitment_field :: proc(obj: Json_Val, key: string) -> (Maybe(Commitment), Error) {
	v, has := json_field(obj, key)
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

@(private, require_results)
decode_opt_raw_json_field :: proc(obj: Json_Val, key: string, allocator: runtime.Allocator) -> (Maybe(string), Error) {
	v, has := json_field(obj, key)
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
decode_context_value :: proc(v: Json_Val) -> (Context, Error) {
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
decode_account_info_value :: proc(v: Json_Val, allocator: runtime.Allocator) -> (Account_Info, Error) {
	obj, ok := json_as_object(v)
	if !ok {
		return {}, Decode_Error.Wrong_Type
	}
	out: Account_Info
	data_v, has_data := json_field(obj, "data")
	if !has_data {
		return {}, Decode_Error.Missing_Field
	}
	data_arr, arr_ok := json_as_array(data_v)
	if !arr_ok || json_array_len(data_arr) < 2 {
		return {}, Decode_Error.Wrong_Type
	}
	data_el, data_ok := json_array_at(data_arr, 0)
	encoding_el, enc_ok := json_array_at(data_arr, 1)
	if !data_ok || !enc_ok {
		return {}, Decode_Error.Wrong_Type
	}
	data_s, sok := json_as_string(data_el)
	if !sok {
		return {}, Decode_Error.Wrong_Type
	}
	encoding_s, eok := json_as_string(encoding_el)
	if !eok || encoding_s != "base64" {
		return {}, Decode_Error.Invalid_Encoding
	}
	data, derr := parse_base64_bytes(data_s, allocator)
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
decode_account_info_maybe_value :: proc(v: Json_Val, allocator: runtime.Allocator) -> (Maybe(Account_Info), Error) {
	if json_is_null(v) {
		return nil, nil
	}
	info, err := decode_account_info_value(v, allocator)
	if err != nil {
		return nil, err
	}
	return info, nil
}
