package sol_rpc

import "base:runtime"
import json "core:encoding/json"
import "core:strconv"
import "core:strings"
import core "onaz:chain/solana/core"
import "onaz:encoding/base58"

@(private, require_results)
decode_u64_array_value :: proc(v: json.Value, allocator: runtime.Allocator) -> ([]u64, Error) {
	arr, ok := json_as_array(v)
	if !ok {
		return nil, Decode_Error.Wrong_Type
	}
	if len(arr) == 0 {
		return nil, nil
	}
	out, aerr := make([]u64, len(arr), allocator)
	if aerr != nil {
		return nil, Decode_Error.Allocation_Failed
	}
	for i in 0 ..< len(arr) {
		n, nerr := decode_u64_json(arr[i])
		if nerr != nil {
			delete(out, allocator)
			return nil, nerr
		}
		out[i] = n
	}
	return out, nil
}

@(private, require_results)
decode_signature_array_value :: proc(v: json.Value, allocator: runtime.Allocator) -> ([]core.Signature, Error) {
	arr, ok := json_as_array(v)
	if !ok {
		return nil, Decode_Error.Wrong_Type
	}
	if len(arr) == 0 {
		return nil, nil
	}
	out, aerr := make([]core.Signature, len(arr), allocator)
	if aerr != nil {
		return nil, Decode_Error.Allocation_Failed
	}
	for i in 0 ..< len(arr) {
		sig, serr := decode_signature_json(arr[i])
		if serr != nil {
			delete(out, allocator)
			return nil, serr
		}
		out[i] = sig
	}
	return out, nil
}

@(private, require_results)
decode_version_field :: proc(obj: json.Object, allocator: runtime.Allocator) -> (Maybe(string), Error) {
	v, has := obj["version"]
	if !has || json_is_null(v) {
		return nil, nil
	}
	switch val in v {
	case json.String:
		cloned, cerr := strings.clone(string(val), allocator)
		if cerr != nil {
			return nil, Decode_Error.Allocation_Failed
		}
		return cloned, nil
	case json.Integer:
		buf: [24]u8
		s, _ := strconv.write_int(buf[:], i64(val), 10)
		cloned, cerr := strings.clone(s, allocator)
		if cerr != nil {
			return nil, Decode_Error.Allocation_Failed
		}
		return cloned, nil
	case json.Null, json.Float, json.Boolean, json.Array, json.Object:
		return nil, Decode_Error.Wrong_Type
	}
	return nil, Decode_Error.Wrong_Type
}

@(private, require_results)
decode_transaction_meta_value :: proc(v: json.Value, allocator: runtime.Allocator) -> (Transaction_Meta, Error) {
	obj, ok := json_as_object(v)
	if !ok {
		return {}, Decode_Error.Wrong_Type
	}
	out: Transaction_Meta
	var_err: Error
	out.fee, var_err = decode_required_u64(obj, "fee")
	if var_err != nil {
		return {}, var_err
	}
	out.err, var_err = decode_opt_raw_json_field(obj, "err", allocator)
	if var_err != nil {
		return {}, var_err
	}
	if pre_v, has_pre := obj["preBalances"]; has_pre && !json_is_null(pre_v) {
		out.pre_balances, var_err = decode_u64_array_value(pre_v, allocator)
		if var_err != nil {
			transaction_meta_destroy(&out, allocator)
			return {}, var_err
		}
	}
	if post_v, has_post := obj["postBalances"]; has_post && !json_is_null(post_v) {
		out.post_balances, var_err = decode_u64_array_value(post_v, allocator)
		if var_err != nil {
			transaction_meta_destroy(&out, allocator)
			return {}, var_err
		}
	}
	if logs_v, has_logs := obj["logMessages"]; has_logs && !json_is_null(logs_v) {
		out.log_messages, var_err = decode_string_array_value(logs_v, allocator)
		if var_err != nil {
			transaction_meta_destroy(&out, allocator)
			return {}, var_err
		}
	}
	out.compute_units_consumed, var_err = decode_opt_u64_field(obj, "computeUnitsConsumed")
	if var_err != nil {
		transaction_meta_destroy(&out, allocator)
		return {}, var_err
	}
	return out, nil
}

@(private, require_results)
decode_message_header_value :: proc(v: json.Value) -> (core.Message_Header, Error) {
	obj, ok := json_as_object(v)
	if !ok {
		return {}, Decode_Error.Wrong_Type
	}
	out: core.Message_Header
	v1, has1 := obj["numRequiredSignatures"]
	if !has1 {
		return {}, Decode_Error.Missing_Field
	}
	n1, e1 := decode_u8_json(v1)
	if e1 != nil {
		return {}, e1
	}
	out.num_required_signatures = n1
	v2, has2 := obj["numReadonlySignedAccounts"]
	if !has2 {
		return {}, Decode_Error.Missing_Field
	}
	n2, e2 := decode_u8_json(v2)
	if e2 != nil {
		return {}, e2
	}
	out.num_readonly_signed_accounts = n2
	v3, has3 := obj["numReadonlyUnsignedAccounts"]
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
decode_u8_index_array_value :: proc(v: json.Value, allocator: runtime.Allocator) -> ([]u8, Error) {
	arr, ok := json_as_array(v)
	if !ok {
		return nil, Decode_Error.Wrong_Type
	}
	if len(arr) == 0 {
		return nil, nil
	}
	out, aerr := make([]u8, len(arr), allocator)
	if aerr != nil {
		return nil, Decode_Error.Allocation_Failed
	}
	for i in 0 ..< len(arr) {
		n, nerr := decode_u8_json(arr[i])
		if nerr != nil {
			delete(out, allocator)
			return nil, nerr
		}
		out[i] = n
	}
	return out, nil
}

@(private, require_results)
decode_account_key_value :: proc(v: json.Value) -> (core.Pubkey, Error) {
	if obj, ok := json_as_object(v); ok {
		return decode_required_pubkey(obj, "pubkey")
	}
	return decode_pubkey_json(v)
}

@(private, require_results)
decode_account_keys_value :: proc(v: json.Value, allocator: runtime.Allocator) -> ([]core.Pubkey, Error) {
	arr, ok := json_as_array(v)
	if !ok {
		return nil, Decode_Error.Wrong_Type
	}
	if len(arr) == 0 {
		return nil, nil
	}
	out, aerr := make([]core.Pubkey, len(arr), allocator)
	if aerr != nil {
		return nil, Decode_Error.Allocation_Failed
	}
	for i in 0 ..< len(arr) {
		pk, perr := decode_account_key_value(arr[i])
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
decode_instruction_value :: proc(v: json.Value, allocator: runtime.Allocator) -> (core.Compiled_Instruction, Error) {
	obj, ok := json_as_object(v)
	if !ok {
		return {}, Decode_Error.Wrong_Type
	}
	out: core.Compiled_Instruction
	var_err: Error
	pidx_v, has_pidx := obj["programIdIndex"]
	if !has_pidx {
		return {}, Decode_Error.Missing_Field
	}
	out.program_id_index, var_err = decode_u8_json(pidx_v)
	if var_err != nil {
		return {}, var_err
	}
	accounts_v, has_accounts := obj["accounts"]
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
decode_instructions_value :: proc(v: json.Value, allocator: runtime.Allocator) -> ([]core.Compiled_Instruction, Error) {
	arr, ok := json_as_array(v)
	if !ok {
		return nil, Decode_Error.Wrong_Type
	}
	if len(arr) == 0 {
		return nil, nil
	}
	out, aerr := make([]core.Compiled_Instruction, len(arr), allocator)
	if aerr != nil {
		return nil, Decode_Error.Allocation_Failed
	}
	for i in 0 ..< len(arr) {
		ix, ierr := decode_instruction_value(arr[i], allocator)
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
decode_lookup_value :: proc(v: json.Value, allocator: runtime.Allocator) -> (core.Address_Table_Lookup, Error) {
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
	w_v, has_w := obj["writableIndexes"]
	if !has_w {
		return {}, Decode_Error.Missing_Field
	}
	out.writable_indexes, var_err = decode_u8_index_array_value(w_v, allocator)
	if var_err != nil {
		return {}, var_err
	}
	r_v, has_r := obj["readonlyIndexes"]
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
decode_lookups_value :: proc(v: json.Value, allocator: runtime.Allocator) -> ([]core.Address_Table_Lookup, Error) {
	arr, ok := json_as_array(v)
	if !ok {
		return nil, Decode_Error.Wrong_Type
	}
	if len(arr) == 0 {
		return nil, nil
	}
	out, aerr := make([]core.Address_Table_Lookup, len(arr), allocator)
	if aerr != nil {
		return nil, Decode_Error.Allocation_Failed
	}
	for i in 0 ..< len(arr) {
		lookup, lerr := decode_lookup_value(arr[i], allocator)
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
	v: json.Value,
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
	if lookups_v, has_lookups := obj["addressTableLookups"]; has_lookups && !json_is_null(lookups_v) {
		is_v0 = true
	}
	header_v, has_header := obj["header"]
	if !has_header {
		return nil, Decode_Error.Missing_Field
	}
	header, herr := decode_message_header_value(header_v)
	if herr != nil {
		return nil, herr
	}
	keys_v, has_keys := obj["accountKeys"]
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
	ix_v, has_ix := obj["instructions"]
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
	if lookups_v, has_lookups := obj["addressTableLookups"]; has_lookups && !json_is_null(lookups_v) {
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

@(private, require_results)
decode_json_transaction_content :: proc(
	v: json.Value,
	version: Maybe(string),
	allocator: runtime.Allocator,
) -> ([]core.Signature, Maybe(core.Versioned_Message), Error) {
	obj, ok := json_as_object(v)
	if !ok {
		return nil, nil, Decode_Error.Wrong_Type
	}
	sigs_v, has_sigs := obj["signatures"]
	if !has_sigs {
		return nil, nil, Decode_Error.Missing_Field
	}
	sigs, serr := decode_signature_array_value(sigs_v, allocator)
	if serr != nil {
		return nil, nil, serr
	}
	msg_v, has_msg := obj["message"]
	if !has_msg {
		delete(sigs, allocator)
		return nil, nil, Decode_Error.Missing_Field
	}
	msg, merr := decode_transaction_message_value(msg_v, version, allocator)
	if merr != nil {
		delete(sigs, allocator)
		return nil, nil, merr
	}
	return sigs, msg, nil
}

@(private, require_results)
decode_base64_transaction_content :: proc(v: json.Value, allocator: runtime.Allocator) -> ([]u8, Error) {
	arr, ok := json_as_array(v)
	if !ok {
		return nil, Decode_Error.Wrong_Type
	}
	if len(arr) < 2 {
		return nil, Decode_Error.Wrong_Type
	}
	data_s, dok := json_as_string_value(arr[0])
	enc_s, eok := json_as_string_value(arr[1])
	if !dok || !eok {
		return nil, Decode_Error.Wrong_Type
	}
	if string(enc_s) != "base64" {
		return nil, Decode_Error.Invalid_Encoding
	}
	return parse_base64_bytes(string(data_s), allocator)
}

@(private, require_results)
decode_transaction_info_value :: proc(
	v: json.Value,
	encoding: Transaction_Encoding,
	allocator: runtime.Allocator,
) -> (Transaction_Info, Error) {
	obj, ok := json_as_object(v)
	if !ok {
		return {}, Decode_Error.Wrong_Type
	}
	out: Transaction_Info
	out.encoding = encoding
	var_err: Error
	out.slot, var_err = decode_required_u64(obj, "slot")
	if var_err != nil {
		return {}, var_err
	}
	out.block_time, var_err = decode_opt_i64_field(obj, "blockTime")
	if var_err != nil {
		return {}, var_err
	}
	out.version, var_err = decode_version_field(obj, allocator)
	if var_err != nil {
		return {}, var_err
	}
	if meta_v, has_meta := obj["meta"]; has_meta && !json_is_null(meta_v) {
		meta, merr := decode_transaction_meta_value(meta_v, allocator)
		if merr != nil {
			transaction_info_destroy(&out, allocator)
			return {}, merr
		}
		out.meta = meta
	}
	tx_v, has_tx := obj["transaction"]
	if !has_tx {
		transaction_info_destroy(&out, allocator)
		return {}, Decode_Error.Missing_Field
	}
	switch encoding {
	case .Json:
		sigs, msg, terr := decode_json_transaction_content(tx_v, out.version, allocator)
		if terr != nil {
			transaction_info_destroy(&out, allocator)
			return {}, terr
		}
		out.signatures = sigs
		out.message = msg
	case .Base64:
		bytes, terr := decode_base64_transaction_content(tx_v, allocator)
		if terr != nil {
			transaction_info_destroy(&out, allocator)
			return {}, terr
		}
		out.transaction_bytes = bytes
	}
	return out, nil
}

// decode_result_transaction decodes a getTransaction result according to the
// requested encoding. A JSON null result returns an unset Maybe.
@(require_results)
decode_result_transaction :: proc(
	raw: string,
	encoding: Transaction_Encoding,
	allocator := context.allocator,
) -> (Maybe(Transaction_Info), Error) {
	root, perr := parse_result_json(raw, allocator)
	if perr != nil {
		return nil, perr
	}
	defer json.destroy_value(root, allocator)
	if json_is_null(root) {
		return nil, nil
	}
	info, ierr := decode_transaction_info_value(root, encoding, allocator)
	if ierr != nil {
		return nil, ierr
	}
	return info, nil
}

// decode_result_transaction_json is the JSON-encoding convenience decoder.
@(require_results)
decode_result_transaction_json :: proc(raw: string, allocator := context.allocator) -> (Maybe(Transaction_Info), Error) {
	return decode_result_transaction(raw, .Json, allocator)
}

// decode_result_transaction_base64 is the base64-encoding convenience decoder.
@(require_results)
decode_result_transaction_base64 :: proc(raw: string, allocator := context.allocator) -> (Maybe(Transaction_Info), Error) {
	return decode_result_transaction(raw, .Base64, allocator)
}

// decode_result_recent_prioritization_fees decodes a
// getRecentPrioritizationFees result.
@(require_results)
decode_result_recent_prioritization_fees :: proc(
	raw: string,
	allocator := context.allocator,
) -> ([]Prioritization_Fee, Error) {
	root, perr := parse_result_json(raw, allocator)
	if perr != nil {
		return nil, perr
	}
	defer json.destroy_value(root, allocator)
	arr, ok := json_as_array(root)
	if !ok {
		return nil, Decode_Error.Wrong_Type
	}
	if len(arr) == 0 {
		return nil, nil
	}
	out, aerr := make([]Prioritization_Fee, len(arr), allocator)
	if aerr != nil {
		return nil, Decode_Error.Allocation_Failed
	}
	for i in 0 ..< len(arr) {
		obj, obj_ok := json_as_object(arr[i])
		if !obj_ok {
			delete(out, allocator)
			return nil, Decode_Error.Wrong_Type
		}
		slot, serr := decode_required_u64(obj, "slot")
		if serr != nil {
			delete(out, allocator)
			return nil, serr
		}
		fee, ferr := decode_required_u64(obj, "prioritizationFee")
		if ferr != nil {
			delete(out, allocator)
			return nil, ferr
		}
		out[i] = Prioritization_Fee{slot = slot, prioritization_fee = fee}
	}
	return out, nil
}
