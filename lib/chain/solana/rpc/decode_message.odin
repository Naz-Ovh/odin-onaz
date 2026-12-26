package sol_rpc

import "base:runtime"
import core "onaz:chain/solana/core"
import "onaz:encoding/base58"

@(private, require_results)
decode_message_header_value :: proc(v: Json_Val) -> (core.Message_Header, Error) {
	obj, ok := json_as_object(v)
	if !ok {
		return {}, Decode_Error.Wrong_Type
	}
	out: core.Message_Header
	v1, has1 := json_field(obj, "numRequiredSignatures")
	if !has1 {
		return {}, Decode_Error.Missing_Field
	}
	n1, e1 := decode_u8_json(v1)
	if e1 != nil {
		return {}, e1
	}
	out.num_required_signatures = n1
	v2, has2 := json_field(obj, "numReadonlySignedAccounts")
	if !has2 {
		return {}, Decode_Error.Missing_Field
	}
	n2, e2 := decode_u8_json(v2)
	if e2 != nil {
		return {}, e2
	}
	out.num_readonly_signed_accounts = n2
	v3, has3 := json_field(obj, "numReadonlyUnsignedAccounts")
	if !has3 {
		return {}, Decode_Error.Missing_Field
	}
	n3, e3 := decode_u8_json(v3)
	if e3 != nil {
		return {}, e3
	}
	out.num_readonly_unsigned_accounts = n3
	return out, nil
}

@(private, require_results)
decode_u8_index_array_value :: proc(v: Json_Val, allocator: runtime.Allocator) -> ([]u8, Error) {
	arr, ok := json_as_array(v)
	if !ok {
		return nil, Decode_Error.Wrong_Type
	}
	n := json_array_len(arr)
	if n == 0 {
		return nil, nil
	}
	out, aerr := make([]u8, n, allocator)
	if aerr != nil {
		return nil, Decode_Error.Allocation_Failed
	}
	it := json_array_iter(arr)
	for i in 0 ..< n {
		elem, elem_ok := json_array_next(&it)
		if !elem_ok {
			delete(out, allocator)
			return nil, Decode_Error.Wrong_Type
		}
		val, nerr := decode_u8_json(elem)
		if nerr != nil {
			delete(out, allocator)
			return nil, nerr
		}
		out[i] = val
	}
	return out, nil
}

@(private, require_results)
decode_account_key_value :: proc(v: Json_Val) -> (core.Pubkey, Error) {
	if obj, ok := json_as_object(v); ok {
		return decode_required_pubkey(obj, "pubkey")
	}
	return decode_pubkey_json(v)
}

@(private, require_results)
decode_account_keys_value :: proc(v: Json_Val, allocator: runtime.Allocator) -> ([]core.Pubkey, Error) {
	arr, ok := json_as_array(v)
	if !ok {
		return nil, Decode_Error.Wrong_Type
	}
	n := json_array_len(arr)
	if n == 0 {
		return nil, nil
	}
	out, aerr := make([]core.Pubkey, n, allocator)
	if aerr != nil {
		return nil, Decode_Error.Allocation_Failed
	}
	it := json_array_iter(arr)
	for i in 0 ..< n {
		elem, elem_ok := json_array_next(&it)
		if !elem_ok {
			delete(out, allocator)
			return nil, Decode_Error.Wrong_Type
		}
		pk, perr := decode_account_key_value(elem)
		if perr != nil {
			delete(out, allocator)
			return nil, perr
		}
		out[i] = pk
	}
	return out, nil
}

@(private, require_results)
decode_base58_data :: proc(s: string, allocator: runtime.Allocator) -> ([]u8, Error) {
	decoded, err := base58.decode(s, allocator)
	if err != .None {
		if err == .Alloc_Failed {
			return nil, Decode_Error.Allocation_Failed
		}
		return nil, Decode_Error.Invalid_Base58
	}
	return decoded, nil
}

@(private, require_results)
decode_instruction_value :: proc(v: Json_Val, allocator: runtime.Allocator) -> (core.Compiled_Instruction, Error) {
	obj, ok := json_as_object(v)
	if !ok {
		return {}, Decode_Error.Wrong_Type
	}
	out: core.Compiled_Instruction
	var_err: Error
	pidx_v, has_pidx := json_field(obj, "programIdIndex")
	if !has_pidx {
		return {}, Decode_Error.Missing_Field
	}
	out.program_id_index, var_err = decode_u8_json(pidx_v)
	if var_err != nil {
		return {}, var_err
	}
	accounts_v, has_accounts := json_field(obj, "accounts")
	if !has_accounts {
		return {}, Decode_Error.Missing_Field
	}
	out.accounts, var_err = decode_u8_index_array_value(accounts_v, allocator)
	if var_err != nil {
		return {}, var_err
	}
	data_s, str_err := decode_required_string(obj, "data")
	if str_err != nil {
		delete(out.accounts, allocator)
		return {}, str_err
	}
	out.data, var_err = decode_base58_data(data_s, allocator)
	if var_err != nil {
		delete(out.accounts, allocator)
		return {}, var_err
	}
	return out, nil
}

@(private)
destroy_compiled_prefix :: proc(items: []core.Compiled_Instruction, allocator: runtime.Allocator) {
	for i in 0 ..< len(items) {
		delete(items[i].accounts, allocator)
		delete(items[i].data, allocator)
	}
}

@(private, require_results)
decode_instructions_value :: proc(v: Json_Val, allocator: runtime.Allocator) -> ([]core.Compiled_Instruction, Error) {
	arr, ok := json_as_array(v)
	if !ok {
		return nil, Decode_Error.Wrong_Type
	}
	n := json_array_len(arr)
	if n == 0 {
		return nil, nil
	}
	out, aerr := make([]core.Compiled_Instruction, n, allocator)
	if aerr != nil {
		return nil, Decode_Error.Allocation_Failed
	}
	it := json_array_iter(arr)
	for i in 0 ..< n {
		elem, elem_ok := json_array_next(&it)
		if !elem_ok {
			destroy_compiled_prefix(out[:i], allocator)
			delete(out, allocator)
			return nil, Decode_Error.Wrong_Type
		}
		ix, ierr := decode_instruction_value(elem, allocator)
		if ierr != nil {
			destroy_compiled_prefix(out[:i], allocator)
			delete(out, allocator)
			return nil, ierr
		}
		out[i] = ix
	}
	return out, nil
}

@(private, require_results)
decode_lookup_value :: proc(v: Json_Val, allocator: runtime.Allocator) -> (core.Address_Table_Lookup, Error) {
	obj, ok := json_as_object(v)
	if !ok {
		return {}, Decode_Error.Wrong_Type
	}
	out: core.Address_Table_Lookup
	var_err: Error
	out.account_key, var_err = decode_required_pubkey(obj, "accountKey")
	if var_err != nil {
		return {}, var_err
	}
	w_v, has_w := json_field(obj, "writableIndexes")
	if !has_w {
		return {}, Decode_Error.Missing_Field
	}
	out.writable_indexes, var_err = decode_u8_index_array_value(w_v, allocator)
	if var_err != nil {
		return {}, var_err
	}
	r_v, has_r := json_field(obj, "readonlyIndexes")
	if !has_r {
		delete(out.writable_indexes, allocator)
		return {}, Decode_Error.Missing_Field
	}
	out.readonly_indexes, var_err = decode_u8_index_array_value(r_v, allocator)
	if var_err != nil {
		delete(out.writable_indexes, allocator)
		return {}, var_err
	}
	return out, nil
}

@(private)
destroy_lookup_prefix :: proc(items: []core.Address_Table_Lookup, allocator: runtime.Allocator) {
	for i in 0 ..< len(items) {
		delete(items[i].writable_indexes, allocator)
		delete(items[i].readonly_indexes, allocator)
	}
}

@(private, require_results)
decode_lookups_value :: proc(v: Json_Val, allocator: runtime.Allocator) -> ([]core.Address_Table_Lookup, Error) {
	arr, ok := json_as_array(v)
	if !ok {
		return nil, Decode_Error.Wrong_Type
	}
	n := json_array_len(arr)
	if n == 0 {
		return nil, nil
	}
	out, aerr := make([]core.Address_Table_Lookup, n, allocator)
	if aerr != nil {
		return nil, Decode_Error.Allocation_Failed
	}
	it := json_array_iter(arr)
	for i in 0 ..< n {
		elem, elem_ok := json_array_next(&it)
		if !elem_ok {
			destroy_lookup_prefix(out[:i], allocator)
			delete(out, allocator)
			return nil, Decode_Error.Wrong_Type
		}
		lookup, lerr := decode_lookup_value(elem, allocator)
		if lerr != nil {
			destroy_lookup_prefix(out[:i], allocator)
			delete(out, allocator)
			return nil, lerr
		}
		out[i] = lookup
	}
	return out, nil
}

@(private, require_results)
decode_transaction_message_value :: proc(
	v: Json_Val,
	version: Maybe(string),
	allocator: runtime.Allocator,
) -> (core.Versioned_Message, Error) {
	obj, ok := json_as_object(v)
	if !ok {
		return nil, Decode_Error.Wrong_Type
	}
	is_v0 := false
	if ver, has_ver := version.?; has_ver {
		if ver == "legacy" {
			is_v0 = false
		} else if ver == "0" {
			is_v0 = true
		} else {
			return nil, Decode_Error.Invalid_Message
		}
	}
	if lookups_v, has_lookups := json_field(obj, "addressTableLookups"); has_lookups && !json_is_null(lookups_v) {
		is_v0 = true
	}
	header_v, has_header := json_field(obj, "header")
	if !has_header {
		return nil, Decode_Error.Missing_Field
	}
	header, herr := decode_message_header_value(header_v)
	if herr != nil {
		return nil, herr
	}
	keys_v, has_keys := json_field(obj, "accountKeys")
	if !has_keys {
		return nil, Decode_Error.Missing_Field
	}
	keys, kerr := decode_account_keys_value(keys_v, allocator)
	if kerr != nil {
		return nil, kerr
	}
	bh, berr := decode_required_hash(obj, "recentBlockhash")
	if berr != nil {
		delete(keys, allocator)
		return nil, berr
	}
	ix_v, has_ix := json_field(obj, "instructions")
	if !has_ix {
		delete(keys, allocator)
		return nil, Decode_Error.Missing_Field
	}
	ixs, ierr := decode_instructions_value(ix_v, allocator)
	if ierr != nil {
		delete(keys, allocator)
		return nil, ierr
	}
	if !is_v0 {
		msg := core.Message{
			header           = header,
			account_keys     = keys,
			recent_blockhash = bh,
			instructions     = ixs,
		}
		return msg, nil
	}
	lookups: []core.Address_Table_Lookup
	if lookups_v, has_lookups := json_field(obj, "addressTableLookups"); has_lookups && !json_is_null(lookups_v) {
		l, lerr := decode_lookups_value(lookups_v, allocator)
		if lerr != nil {
			destroy_compiled_prefix(ixs, allocator)
			delete(ixs, allocator)
			delete(keys, allocator)
			return nil, lerr
		}
		lookups = l
	}
	msg_v0 := core.Message_V0{
		header                = header,
		account_keys          = keys,
		recent_blockhash      = bh,
		instructions          = ixs,
		address_table_lookups = lookups,
	}
	return msg_v0, nil
}
