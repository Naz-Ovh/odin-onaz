package eip712

import json "core:encoding/json"
import "core:strings"
import types "onaz:chain/evm/types"

// eth_signTypedData_v4 JSON parsing: the MetaMask/WalletConnect shape
// {"types":{...},"primaryType":"...","domain":{...},"message":{...}}.
// Numbers: parsed with json.parse_bytes(parse_integers=true), so JSON
// integers arrive as json.Integer (i64) and fractional/exponent forms
// as json.Float. Uint accepts a non-negative Integer, a decimal
// string, or a 0x hex string; Float is always .Type_Mismatch (big
// uint256 values travel as strings). Every string and slice in the
// result is cloned into the allocator; the parsed JSON tree is
// destroyed before returning and partial results are released on
// every error path.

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

// parse_hex_bytes decodes a 0x-prefixed even-length hex string into
// a fresh allocator slice (nil for "0x").
@(require_results)
parse_hex_bytes :: proc(s: string, allocator := context.allocator) -> ([]u8, Error) {
	if !strings.has_prefix(s, "0x") && !strings.has_prefix(s, "0X") {
		return nil, .Invalid_Hex
	}
	hexpart := s[2:]
	if len(hexpart) % 2 != 0 {
		return nil, .Invalid_Hex
	}
	if len(hexpart) == 0 {
		return nil, .None
	}
	out, aerr := make([]u8, len(hexpart) / 2, allocator)
	if aerr != nil {
		return nil, .Alloc_Failed
	}
	if _, err := types.hex_decode_buf(hexpart, out); err != .None {
		delete(out, allocator)
		return nil, .Invalid_Hex
	}
	return out, .None
}

@(require_results)
map_u256_parse_error :: proc(err: types.Error) -> Error {
	switch err {
	case .Invalid_Hex:
		return .Invalid_Hex
	case .Invalid_Decimal:
		return .Invalid_Decimal
	case .Overflow:
		return .Out_Of_Range
	case .Invalid_Length, .Invalid_Checksum, .Underflow, .Divide_By_Zero:
		return .Invalid_Hex
	case .None, .Buffer_Too_Small, .Invalid_Signature, .High_S, .Invalid_V:
		return .Invalid_Decimal
	}
	return .Invalid_Decimal
}

// parse_uint_string accepts a 0x hex string or a decimal string.
// A leading '-' is .Out_Of_Range for an unsigned target.
@(require_results)
parse_uint_string :: proc(s: string) -> (types.U256, Error) {
	if strings.has_prefix(s, "0x") || strings.has_prefix(s, "0X") {
		v, err := types.u256_from_hex(s)
		if err != .None {
			return {}, map_u256_parse_error(err)
		}
		return v, .None
	}
	if strings.has_prefix(s, "-") {
		return {}, .Out_Of_Range
	}
	v, err := types.u256_from_dec(s)
	if err != .None {
		return {}, map_u256_parse_error(err)
	}
	return v, .None
}

// parse_int_string accepts an optionally signed decimal string or
// an optionally signed 0x hex string (magnitude form).
@(require_results)
parse_int_string :: proc(s: string) -> (types.I256, Error) {
	rest := s
	neg := false
	if strings.has_prefix(rest, "-") {
		neg = true
		rest = rest[1:]
	} else if strings.has_prefix(rest, "+") {
		rest = rest[1:]
	}
	if strings.has_prefix(rest, "0x") || strings.has_prefix(rest, "0X") {
		mag, err := types.u256_from_hex(rest)
		if err != .None {
			return {}, map_u256_parse_error(err)
		}
		v, serr := types.i256_from_sign_mag(neg, mag)
		if serr != .None {
			return {}, .Out_Of_Range
		}
		return v, .None
	}
	v, err := types.i256_from_dec(s)
	if err != .None {
		return {}, map_u256_parse_error(err)
	}
	return v, .None
}

// parse_json_uint converts a JSON value to a range-checked U256.
@(require_results)
parse_json_uint :: proc(v: json.Value, bits: int) -> (types.U256, Error) {
	switch val in v {
	case json.Integer:
		if i64(val) < 0 {
			return {}, .Out_Of_Range
		}
		u := types.u256_from_u64(u64(val))
		if rerr := check_uint_bits(u, bits); rerr != .None {
			return {}, rerr
		}
		return u, .None
	case json.Float:
		return {}, .Type_Mismatch
	case json.String:
		u, perr := parse_uint_string(string(val))
		if perr != .None {
			return {}, perr
		}
		if rerr := check_uint_bits(u, bits); rerr != .None {
			return {}, rerr
		}
		return u, .None
	case json.Null, json.Boolean, json.Array, json.Object:
		return {}, .Type_Mismatch
	}
	return {}, .Type_Mismatch
}

// parse_json_int converts a JSON value to a range-checked I256.
@(require_results)
parse_json_int :: proc(v: json.Value, bits: int) -> (types.I256, Error) {
	switch val in v {
	case json.Integer:
		iv := types.i256_from_i64(i64(val))
		if rerr := check_int_bits(iv, bits); rerr != .None {
			return {}, rerr
		}
		return iv, .None
	case json.Float:
		return {}, .Type_Mismatch
	case json.String:
		iv, perr := parse_int_string(string(val))
		if perr != .None {
			return {}, perr
		}
		if rerr := check_int_bits(iv, bits); rerr != .None {
			return {}, rerr
		}
		return iv, .None
	case json.Null, json.Boolean, json.Array, json.Object:
		return {}, .Type_Mismatch
	}
	return {}, .Type_Mismatch
}

// destroy_parsed_fields releases the first count fully built fields
// of an in-progress struct value, plus the fields slice itself.
destroy_parsed_fields :: proc(fields: []Named_Value, count: int, allocator := context.allocator) {
	for i in 0 ..< count {
		f := fields[i]
		value_destroy(&f.value, allocator)
		if len(f.name) > 0 {
			delete(f.name, allocator)
		}
	}
	if len(fields) > 0 {
		delete(fields, allocator)
	}
}

// parse_struct_value builds a Val_Struct from a JSON object using
// the named definition. Missing keys are .Missing_Field; extra keys
// are ignored.
@(require_results)
parse_struct_value :: proc(
	defs: []Struct_Def,
	struct_name: string,
	obj: json.Object,
	allocator := context.allocator,
	depth := 0,
) -> (Val_Struct, Error) {
	if depth > MAX_DEPTH {
		return {}, .Max_Depth_Exceeded
	}
	idx := find_struct_index(defs, struct_name)
	if idx < 0 {
		return {}, .Unknown_Type
	}
	def_fields := defs[idx].fields
	if len(def_fields) == 0 {
		return Val_Struct{}, .None
	}
	fields, aerr := make([]Named_Value, len(def_fields), allocator)
	if aerr != nil {
		return {}, .Alloc_Failed
	}
	for i in 0 ..< len(def_fields) {
		jv, has := obj[def_fields[i].name]
		if !has {
			destroy_parsed_fields(fields, i, allocator)
			return {}, .Missing_Field
		}
		val, verr := parse_value_typed(defs, def_fields[i].type, jv, allocator, depth + 1)
		if verr != .None {
			destroy_parsed_fields(fields, i, allocator)
			return {}, verr
		}
		fields[i].value = val
		cloned, nerr := clone_string_alloc(def_fields[i].name, allocator)
		if nerr != .None {
			tmp := fields[i].value
			value_destroy(&tmp, allocator)
			destroy_parsed_fields(fields, i, allocator)
			return {}, nerr
		}
		fields[i].name = cloned
	}
	return Val_Struct{fields = fields}, .None
}

// parse_array_value builds a Val_Array from a JSON array.
@(require_results)
parse_array_value :: proc(
	defs: []Struct_Def,
	elem_type: string,
	fixed_len: int,
	jv: json.Value,
	allocator := context.allocator,
	depth := 0,
) -> (Value, Error) {
	arr, ok := json_as_array(jv)
	if !ok {
		return {}, .Type_Mismatch
	}
	if fixed_len >= 0 && len(arr) != fixed_len {
		return {}, .Type_Mismatch
	}
	if len(arr) == 0 {
		return Val_Array{}, .None
	}
	items, aerr := make([]Value, len(arr), allocator)
	if aerr != nil {
		return {}, .Alloc_Failed
	}
	for i in 0 ..< len(arr) {
		item, ierr := parse_value_typed(defs, elem_type, arr[i], allocator, depth + 1)
		if ierr != .None {
			for k in 0 ..< i {
				it := items[k]
				value_destroy(&it, allocator)
			}
			delete(items, allocator)
			return {}, ierr
		}
		items[i] = item
	}
	return Val_Array{items = items}, .None
}

// parse_base_json_value converts one JSON value for a primitive base
// type (struct bases are handled by the caller).
@(require_results)
parse_base_json_value :: proc(
	info: Base_Info,
	jv: json.Value,
	allocator := context.allocator,
) -> (Value, Error) {
	s, is_str := json_as_string(jv)
	switch info.kind {
	case .Uint:
		u, err := parse_json_uint(jv, info.bits)
		if err != .None {
			return {}, err
		}
		return Val_Uint{value = u}, .None
	case .Int:
		iv, err := parse_json_int(jv, info.bits)
		if err != .None {
			return {}, err
		}
		return Val_Int{value = iv}, .None
	case .Address:
		if !is_str {
			return {}, .Type_Mismatch
		}
		addr, aerr := types.address_from_hex(s)
		if aerr != .None {
			return {}, map_u256_parse_error(aerr)
		}
		return Val_Address{value = addr}, .None
	case .Bool:
		switch val in jv {
		case json.Boolean:
			return Val_Bool{value = bool(val)}, .None
		case json.Null, json.Integer, json.Float, json.String, json.Array, json.Object:
			return {}, .Type_Mismatch
		}
		return {}, .Type_Mismatch
	case .String:
		if !is_str {
			return {}, .Type_Mismatch
		}
		cloned, cerr := clone_string_alloc(s, allocator)
		if cerr != .None {
			return {}, cerr
		}
		return Val_String{value = cloned}, .None
	case .Bytes:
		if !is_str {
			return {}, .Type_Mismatch
		}
		data, herr := parse_hex_bytes(s, allocator)
		if herr != .None {
			return {}, herr
		}
		return Val_Bytes{data = data}, .None
	case .Fixed_Bytes:
		if !is_str {
			return {}, .Type_Mismatch
		}
		data, herr := parse_hex_bytes(s, allocator)
		if herr != .None {
			return {}, herr
		}
		if len(data) != info.size {
			if len(data) > 0 {
				delete(data, allocator)
			}
			return {}, .Type_Mismatch
		}
		out: Val_Fixed_Bytes
		out.len = u8(info.size)
		copy(out.data[:], data)
		if len(data) > 0 {
			delete(data, allocator)
		}
		return out, .None
	case .Struct:
		return {}, .Invalid_Type
	}
	return {}, .Invalid_Type
}

// parse_value_typed converts a JSON value according to a full type
// string (array suffixes and struct recursion included).
@(require_results)
parse_value_typed :: proc(
	defs: []Struct_Def,
	type_str: string,
	jv: json.Value,
	allocator := context.allocator,
	depth := 0,
) -> (Value, Error) {
	if depth > MAX_DEPTH {
		return {}, .Max_Depth_Exceeded
	}
	elem_type, fixed_len, is_array, serr := strip_outer_array(type_str)
	if serr != .None {
		return {}, serr
	}
	if is_array {
		return parse_array_value(defs, elem_type, fixed_len, jv, allocator, depth)
	}
	info, cerr := classify_base(type_str)
	if cerr != .None {
		return {}, cerr
	}
	if info.kind == .Struct {
		obj, ok := json_as_object(jv)
		if !ok {
			return {}, .Type_Mismatch
		}
		sv, perr := parse_struct_value(defs, type_str, obj, allocator, depth)
		if perr != .None {
			return {}, perr
		}
		return sv, .None
	}
	return parse_base_json_value(info, jv, allocator)
}

// build_one_struct_def builds one Struct_Def from a JSON array of
// {"name":..., "type":...} objects with keyed_name as the struct name.
@(require_results)
build_one_struct_def :: proc(
	keyed_name: string,
	jv: json.Value,
	allocator := context.allocator,
) -> (Struct_Def, Error) {
	arr, ok := json_as_array(jv)
	if !ok {
		return {}, .Invalid_Json
	}
	name_cloned, nerr := clone_string_alloc(keyed_name, allocator)
	if nerr != .None {
		return {}, nerr
	}
	if len(arr) == 0 {
		return Struct_Def{name = name_cloned}, .None
	}
	fields, aerr := make([]Field, len(arr), allocator)
	if aerr != nil {
		delete(name_cloned, allocator)
		return {}, .Alloc_Failed
	}
	for i in 0 ..< len(arr) {
		obj, o_ok := json_as_array_entry_object(arr[i])
		if !o_ok {
			destroy_partial_fields(fields, i, allocator)
			delete(name_cloned, allocator)
			return {}, .Invalid_Json
		}
		fn, ferr := build_field_from_obj(obj, &fields[i], allocator)
		if ferr != .None {
			destroy_partial_fields(fields, i, allocator)
			delete(name_cloned, allocator)
			return {}, ferr
		}
		_ = fn
	}
	return Struct_Def{name = name_cloned, fields = fields}, .None
}

@(private, require_results)
json_as_array_entry_object :: proc(v: json.Value) -> (json.Object, bool) {
	return json_as_object(v)
}

destroy_partial_fields :: proc(fields: []Field, count: int, allocator := context.allocator) {
	for i in 0 ..< count {
		if len(fields[i].name) > 0 {
			delete(fields[i].name, allocator)
		}
		if len(fields[i].type) > 0 {
			delete(fields[i].type, allocator)
		}
	}
	if len(fields) > 0 {
		delete(fields, allocator)
	}
}

// build_field_from_obj fills one Field by cloning its name/type.
@(require_results)
build_field_from_obj :: proc(
	obj: json.Object,
	out: ^Field,
	allocator := context.allocator,
) -> (bool, Error) {
	name_val, has_name := obj["name"]
	type_val, has_type := obj["type"]
	if !has_name || !has_type {
		return false, .Invalid_Json
	}
	name_s, n_ok := json_as_string(name_val)
	type_s, t_ok := json_as_string(type_val)
	if !n_ok || !t_ok || len(name_s) == 0 || len(type_s) == 0 {
		return false, .Invalid_Json
	}
	cloned_name, nerr := clone_string_alloc(name_s, allocator)
	if nerr != .None {
		return false, nerr
	}
	cloned_type, terr := clone_string_alloc(type_s, allocator)
	if terr != .None {
		delete(cloned_name, allocator)
		return false, terr
	}
	out.name = cloned_name
	out.type = cloned_type
	return true, .None
}

// build_struct_defs turns the JSON "types" object into sorted
// Struct_Def entries (map iteration order is not trusted).
@(require_results)
build_struct_defs :: proc(
	types_obj: json.Object,
	allocator := context.allocator,
) -> ([]Struct_Def, Error) {
	if len(types_obj) == 0 {
		return nil, .None
	}
	keys, aerr := make([]string, len(types_obj), allocator)
	if aerr != nil {
		return nil, .Alloc_Failed
	}
	ki := 0
	for key in types_obj {
		keys[ki] = key
		ki += 1
	}
	sort_strings(keys)
	out, oerr := make([]Struct_Def, len(keys), allocator)
	if oerr != nil {
		delete(keys, allocator)
		return nil, .Alloc_Failed
	}
	for i in 0 ..< len(keys) {
		jv := types_obj[keys[i]]
		def, derr := build_one_struct_def(keys[i], jv, allocator)
		if derr != .None {
			for k in 0 ..< i {
				d := out[k]
				destroy_struct_def(&d, allocator)
			}
			delete(out, allocator)
			delete(keys, allocator)
			return nil, derr
		}
		out[i] = def
	}
	delete(keys, allocator)
	return out, .None
}

// parse_typed_data_json parses an eth_signTypedData_v4 payload into
// a Typed_Data. "EIP712Domain" must be present in "types" and the
// domain/message values are converted against the declared schema.
// The result is caller-owned: release with typed_data_destroy.
@(require_results)
parse_typed_data_json :: proc(
	json_bytes: []u8,
	allocator := context.allocator,
) -> (Typed_Data, Error) {
	root, jerr := json.parse_bytes(json_bytes, .JSON, true, allocator)
	if jerr != .None {
		if jerr == .Out_Of_Memory {
			return {}, .Alloc_Failed
		}
		return {}, .Invalid_Json
	}
	defer json.destroy_value(root, allocator)
	obj, ok := json_as_object(root)
	if !ok {
		return {}, .Invalid_Json
	}
	types_val, has_types := obj["types"]
	primary_val, has_primary := obj["primaryType"]
	domain_val, has_domain := obj["domain"]
	message_val, has_message := obj["message"]
	if !has_types || !has_primary || !has_domain || !has_message {
		return {}, .Invalid_Json
	}
	types_obj, t_ok := json_as_object(types_val)
	primary_s, p_ok := json_as_string(primary_val)
	if !t_ok || !p_ok || len(primary_s) == 0 {
		return {}, .Invalid_Json
	}
	defs, derr := build_struct_defs(types_obj, allocator)
	if derr != .None {
		return {}, derr
	}
	out: Typed_Data
	out.types = defs
	cloned_primary, perr := clone_string_alloc(primary_s, allocator)
	if perr != .None {
		destroy_struct_defs(out.types, allocator)
		return {}, perr
	}
	out.primary_type = cloned_primary
	if find_struct_index(out.types, "EIP712Domain") < 0 {
		typed_data_destroy(&out, allocator)
		return {}, .Unknown_Type
	}
	if find_struct_index(out.types, primary_s) < 0 {
		typed_data_destroy(&out, allocator)
		return {}, .Unknown_Type
	}
	domain_obj, d_ok := json_as_object(domain_val)
	if !d_ok {
		typed_data_destroy(&out, allocator)
		return {}, .Invalid_Json
	}
	domain_sv, dom_err := parse_struct_value(out.types, "EIP712Domain", domain_obj, allocator, 0)
	if dom_err != .None {
		typed_data_destroy(&out, allocator)
		return {}, dom_err
	}
	out.domain = domain_sv
	if primary_s == "EIP712Domain" {
		return out, .None
	}
	message_obj, m_ok := json_as_object(message_val)
	if !m_ok {
		typed_data_destroy(&out, allocator)
		return {}, .Invalid_Json
	}
	message_sv, msg_err := parse_struct_value(out.types, primary_s, message_obj, allocator, 0)
	if msg_err != .None {
		typed_data_destroy(&out, allocator)
		return {}, msg_err
	}
	out.message = message_sv
	return out, .None
}