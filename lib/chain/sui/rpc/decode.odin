package sui_rpc

import "base:runtime"
import json "core:encoding/json"
import sui "onaz:chain/sui/core"

@(private, require_results)
decode_json_u64_value :: proc(v: json.Value) -> (u64, Error) {
	switch val in v {
	case json.String:
		return parse_u64_string(string(val))
	case json.Integer:
		if i64(val) < 0 {
			return 0, Decode_Error.Invalid_Number
		}
		return u64(val), nil
	case json.Null, json.Float, json.Boolean, json.Array, json.Object:
		return 0, Decode_Error.Wrong_Type
	}
	return 0, Decode_Error.Wrong_Type
}

@(private, require_results)
decode_json_u64_string_value :: proc(v: json.Value) -> (u64, Error) {
	s, ok := json_as_string(v)
	if !ok {
		return 0, Decode_Error.Wrong_Type
	}
	return parse_u64_string(s)
}

@(private, require_results)
decode_json_u128_string_value :: proc(v: json.Value) -> (u128, Error) {
	s, ok := json_as_string(v)
	if !ok {
		return 0, Decode_Error.Wrong_Type
	}
	return parse_u128_string(s)
}

@(private, require_results)
decode_json_i128_string_value :: proc(v: json.Value) -> (i128, Error) {
	s, ok := json_as_string(v)
	if !ok {
		return 0, Decode_Error.Wrong_Type
	}
	return parse_i128_string(s)
}

@(private, require_results)
decode_json_bool_value :: proc(v: json.Value) -> (bool, Error) {
	switch val in v {
	case json.Boolean:
		return bool(val), nil
	case json.Null, json.Integer, json.Float, json.String, json.Array, json.Object:
		return false, Decode_Error.Wrong_Type
	}
	return false, Decode_Error.Wrong_Type
}

@(private, require_results)
decode_required_string_field :: proc(
	obj: json.Object,
	key: string,
	allocator: runtime.Allocator,
) -> (string, Error) {
	v, has := obj[key]
	if !has {
		return "", Decode_Error.Missing_Field
	}
	s, ok := json_as_string(v)
	if !ok {
		return "", Decode_Error.Wrong_Type
	}
	return clone_string_alloc(s, allocator)
}

@(private, require_results)
decode_optional_string_field :: proc(
	obj: json.Object,
	key: string,
	allocator: runtime.Allocator,
) -> (Maybe(string), Error) {
	v, has := obj[key]
	if !has || json_is_null(v) {
		return nil, nil
	}
	s, ok := json_as_string(v)
	if !ok {
		return nil, Decode_Error.Wrong_Type
	}
	cloned, err := clone_string_alloc(s, allocator)
	if err != nil {
		return nil, err
	}
	if len(cloned) == 0 {
		return nil, nil
	}
	return cloned, nil
}

@(private, require_results)
decode_required_u64_field :: proc(obj: json.Object, key: string) -> (u64, Error) {
	v, has := obj[key]
	if !has {
		return 0, Decode_Error.Missing_Field
	}
	return decode_json_u64_value(v)
}

@(private, require_results)
decode_optional_u64_field :: proc(obj: json.Object, key: string) -> (Maybe(u64), Error) {
	v, has := obj[key]
	if !has || json_is_null(v) {
		return nil, nil
	}
	n, err := decode_json_u64_value(v)
	if err != nil {
		return nil, err
	}
	return n, nil
}

@(private, require_results)
decode_required_u64_string_field :: proc(obj: json.Object, key: string) -> (u64, Error) {
	v, has := obj[key]
	if !has {
		return 0, Decode_Error.Missing_Field
	}
	return decode_json_u64_string_value(v)
}

@(private, require_results)
decode_optional_u64_string_field :: proc(obj: json.Object, key: string) -> (Maybe(u64), Error) {
	v, has := obj[key]
	if !has || json_is_null(v) {
		return nil, nil
	}
	n, err := decode_json_u64_string_value(v)
	if err != nil {
		return nil, err
	}
	return n, nil
}

@(private, require_results)
decode_required_bool_field :: proc(obj: json.Object, key: string) -> (bool, Error) {
	v, has := obj[key]
	if !has {
		return false, Decode_Error.Missing_Field
	}
	return decode_json_bool_value(v)
}

@(private, require_results)
decode_required_address_field :: proc(obj: json.Object, key: string) -> (sui.Address, Error) {
	v, has := obj[key]
	if !has {
		return {}, Decode_Error.Missing_Field
	}
	s, ok := json_as_string(v)
	if !ok {
		return {}, Decode_Error.Wrong_Type
	}
	return parse_address(s)
}

@(private, require_results)
decode_optional_address_field :: proc(obj: json.Object, key: string) -> (Maybe(sui.Address), Error) {
	v, has := obj[key]
	if !has || json_is_null(v) {
		return nil, nil
	}
	s, ok := json_as_string(v)
	if !ok {
		return nil, Decode_Error.Wrong_Type
	}
	addr, err := parse_address(s)
	if err != nil {
		return nil, err
	}
	return addr, nil
}

@(private, require_results)
decode_optional_owner_value :: proc(v: json.Value) -> (Maybe(Owner), Error) {
	if json_is_null(v) {
		return nil, nil
	}
	owner, err := decode_owner_value(v)
	if err != nil {
		return nil, err
	}
	return owner, nil
}

@(private, require_results)
decode_owner_value :: proc(v: json.Value) -> (Owner, Error) {
	if s, ok := json_as_string(v); ok {
		if s == "Immutable" {
			return Owner_Immutable{}, nil
		}
		return nil, Decode_Error.Wrong_Type
	}
	obj, ok := json_as_object(v)
	if !ok {
		return nil, Decode_Error.Wrong_Type
	}
	if raw, has := obj["AddressOwner"]; has {
		s, sok := json_as_string(raw)
		if !sok {
			return nil, Decode_Error.Wrong_Type
		}
		addr, err := parse_address(s)
		if err != nil {
			return nil, err
		}
		return Owner_Address{address = addr}, nil
	}
	if raw, has := obj["ObjectOwner"]; has {
		s, sok := json_as_string(raw)
		if !sok {
			return nil, Decode_Error.Wrong_Type
		}
		addr, err := parse_address(s)
		if err != nil {
			return nil, err
		}
		return Owner_Object{object = addr}, nil
	}
	if raw, has := obj["Shared"]; has {
		shared, sok := json_as_object(raw)
		if !sok {
			return nil, Decode_Error.Wrong_Type
		}
		version, verr := decode_required_u64_field(shared, "initial_shared_version")
		if verr != nil {
			return nil, verr
		}
		return Owner_Shared{initial_shared_version = version}, nil
	}
	if raw, has := obj["ConsensusAddressOwner"]; has {
		consensus, sok := json_as_object(raw)
		if !sok {
			return nil, Decode_Error.Wrong_Type
		}
		addr, aerr := decode_required_address_field(consensus, "owner")
		if aerr != nil {
			return nil, aerr
		}
		version, verr := decode_required_u64_field(consensus, "start_version")
		if verr != nil {
			return nil, verr
		}
		return Owner_Consensus_Address{owner = addr, start_version = version}, nil
	}
	return nil, Decode_Error.Wrong_Type
}

@(private, require_results)
decode_optional_content_json :: proc(
	obj: json.Object,
	key: string,
	allocator: runtime.Allocator,
) -> (Maybe(string), Error) {
	v, has := obj[key]
	if !has || json_is_null(v) {
		return nil, nil
	}
	raw, err := json_unparse_value(v, allocator)
	if err != nil {
		return nil, err
	}
	return raw, nil
}
