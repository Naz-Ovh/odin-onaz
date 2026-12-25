// Test-only snapshot of the old DOM result decoder used by differential
// tests. Production decoding lives in decode*.odin and uses only njson.
package evm_rpc

import "base:runtime"
import json "core:encoding/json"
import types "onaz:chain/evm/types"


@(private, require_results)
parse_result_json :: proc(raw: string, allocator: runtime.Allocator) -> (json.Value, Error) {
	if len(raw) > RPC_MAX_JSON_BYTES {
		return nil, Decode_Error.Overflow
	}
	if err := validate_result_json(raw); err != nil {
		return nil, err
	}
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
dom_decode_u256_json :: proc(v: json.Value) -> (types.U256, Error) {
	switch val in v {
	case json.String:
		return parse_quantity_u256(string(val))
	case json.Integer:
		if i64(val) < 0 {
			return {}, Decode_Error.Invalid_Quantity
		}
		return types.u256_from_u64(u64(val)), nil
	case json.Null, json.Float, json.Boolean, json.Array, json.Object:
		return {}, Decode_Error.Wrong_Type
	}
	return {}, Decode_Error.Wrong_Type
}

@(private, require_results)
dom_decode_u64_json :: proc(v: json.Value) -> (u64, Error) {
	switch val in v {
	case json.String:
		return parse_quantity_u64(string(val))
	case json.Integer:
		if i64(val) < 0 {
			return 0, Decode_Error.Invalid_Quantity
		}
		return u64(val), nil
	case json.Null, json.Float, json.Boolean, json.Array, json.Object:
		return 0, Decode_Error.Wrong_Type
	}
	return 0, Decode_Error.Wrong_Type
}

@(private, require_results)
dom_decode_f64_json :: proc(v: json.Value) -> (f64, Error) {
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
dom_decode_address_json :: proc(v: json.Value) -> (types.Address, Error) {
	switch val in v {
	case json.String:
		return parse_data_address(string(val))
	case json.Null, json.Integer, json.Float, json.Boolean, json.Array, json.Object:
		return {}, Decode_Error.Wrong_Type
	}
	return {}, Decode_Error.Wrong_Type
}

@(private, require_results)
dom_decode_hash_json :: proc(v: json.Value) -> (types.Hash, Error) {
	switch val in v {
	case json.String:
		return parse_data_hash(string(val))
	case json.Null, json.Integer, json.Float, json.Boolean, json.Array, json.Object:
		return {}, Decode_Error.Wrong_Type
	}
	return {}, Decode_Error.Wrong_Type
}

@(private, require_results)
dom_decode_bool_json :: proc(v: json.Value) -> (bool, Error) {
	switch val in v {
	case json.Boolean:
		return bool(val), nil
	case json.Null, json.Integer, json.Float, json.String, json.Array, json.Object:
		return false, Decode_Error.Wrong_Type
	}
	return false, Decode_Error.Wrong_Type
}

@(private, require_results)
dom_decode_opt_u64_field :: proc(obj: json.Object, key: string) -> (Maybe(u64), Error) {
	v, has := obj[key]
	if !has || json_is_null(v) {
		return nil, nil
	}
	n, err := dom_decode_u64_json(v)
	if err != nil {
		return nil, err
	}
	return n, nil
}

@(private, require_results)
dom_decode_opt_u256_field :: proc(obj: json.Object, key: string) -> (Maybe(types.U256), Error) {
	v, has := obj[key]
	if !has || json_is_null(v) {
		return nil, nil
	}
	n, err := dom_decode_u256_json(v)
	if err != nil {
		return nil, err
	}
	return n, nil
}

@(private, require_results)
dom_decode_opt_address_field :: proc(obj: json.Object, key: string) -> (Maybe(types.Address), Error) {
	v, has := obj[key]
	if !has || json_is_null(v) {
		return nil, nil
	}
	a, err := dom_decode_address_json(v)
	if err != nil {
		return nil, err
	}
	return a, nil
}

@(private, require_results)
dom_decode_opt_hash_field :: proc(obj: json.Object, key: string) -> (Maybe(types.Hash), Error) {
	v, has := obj[key]
	if !has || json_is_null(v) {
		return nil, nil
	}
	h, err := dom_decode_hash_json(v)
	if err != nil {
		return nil, err
	}
	return h, nil
}

@(private, require_results)
dom_decode_required_u64 :: proc(obj: json.Object, key: string) -> (u64, Error) {
	v, has := obj[key]
	if !has {
		return 0, Decode_Error.Missing_Field
	}
	return dom_decode_u64_json(v)
}

@(private, require_results)
dom_decode_required_u256 :: proc(obj: json.Object, key: string) -> (types.U256, Error) {
	v, has := obj[key]
	if !has {
		return {}, Decode_Error.Missing_Field
	}
	return dom_decode_u256_json(v)
}

@(private, require_results)
dom_decode_required_address :: proc(obj: json.Object, key: string) -> (types.Address, Error) {
	v, has := obj[key]
	if !has {
		return {}, Decode_Error.Missing_Field
	}
	return dom_decode_address_json(v)
}

@(private, require_results)
dom_decode_required_hash :: proc(obj: json.Object, key: string) -> (types.Hash, Error) {
	v, has := obj[key]
	if !has {
		return {}, Decode_Error.Missing_Field
	}
	return dom_decode_hash_json(v)
}

@(private, require_results)
dom_decode_topics_array :: proc(v: json.Value, allocator: runtime.Allocator) -> ([]types.Hash, Error) {
	arr, ok := json_as_array(v)
	if !ok {
		return nil, Decode_Error.Wrong_Type
	}
	if len(arr) == 0 {
		return nil, nil
	}
	topics, aerr := make([]types.Hash, len(arr), allocator)
	if aerr != nil {
		return nil, Decode_Error.Allocation_Failed
	}
	for i in 0 ..< len(arr) {
		h, herr := dom_decode_hash_json(arr[i])
		if herr != nil {
			delete(topics, allocator)
			return nil, herr
		}
		topics[i] = h
	}
	return topics, nil
}

@(private, require_results)
dom_decode_log_value :: proc(v: json.Value, allocator: runtime.Allocator) -> (Log, Error) {
	obj, ok := json_as_object(v)
	if !ok {
		return {}, Decode_Error.Wrong_Type
	}
	out: Log
	address, aerr := dom_decode_required_address(obj, "address")
	if aerr != nil {
		return {}, aerr
	}
	out.address = address
	topics_v, has_topics := obj["topics"]
	if !has_topics {
		return {}, Decode_Error.Missing_Field
	}
	topics, terr := dom_decode_topics_array(topics_v, allocator)
	if terr != nil {
		return {}, terr
	}
	data_v, has_data := obj["data"]
	if !has_data {
		delete(topics, allocator)
		return {}, Decode_Error.Missing_Field
	}
	data_s, sok := json_as_string_value(data_v)
	if !sok {
		delete(topics, allocator)
		return {}, Decode_Error.Wrong_Type
	}
	data, derr := parse_data_bytes(data_s, allocator)
	if derr != nil {
		delete(topics, allocator)
		return {}, derr
	}
	out.topics = topics
	out.data = data

	out.block_number, aerr = dom_decode_opt_u64_field(obj, "blockNumber")
	if aerr != nil {
		log_destroy(&out, allocator)
		return {}, aerr
	}
	out.block_hash, aerr = dom_decode_opt_hash_field(obj, "blockHash")
	if aerr != nil {
		log_destroy(&out, allocator)
		return {}, aerr
	}
	out.transaction_hash, aerr = dom_decode_opt_hash_field(obj, "transactionHash")
	if aerr != nil {
		log_destroy(&out, allocator)
		return {}, aerr
	}
	out.transaction_index, aerr = dom_decode_opt_u64_field(obj, "transactionIndex")
	if aerr != nil {
		log_destroy(&out, allocator)
		return {}, aerr
	}
	out.log_index, aerr = dom_decode_opt_u64_field(obj, "logIndex")
	if aerr != nil {
		log_destroy(&out, allocator)
		return {}, aerr
	}
	if rem_v, has_rem := obj["removed"]; has_rem {
		rem, rerr := dom_decode_bool_json(rem_v)
		if rerr != nil {
			log_destroy(&out, allocator)
			return {}, rerr
		}
		out.removed = rem
	}
	return out, nil
}

@(private, require_results)
dom_decode_logs_array :: proc(v: json.Value, allocator: runtime.Allocator) -> ([]Log, Error) {
	arr, ok := json_as_array(v)
	if !ok {
		return nil, Decode_Error.Wrong_Type
	}
	if len(arr) == 0 {
		return nil, nil
	}
	logs, aerr := make([]Log, len(arr), allocator)
	if aerr != nil {
		return nil, Decode_Error.Allocation_Failed
	}
	for i in 0 ..< len(arr) {
		l, lerr := dom_decode_log_value(arr[i], allocator)
		if lerr != nil {
			for j in 0 ..< i {
				log_destroy(&logs[j], allocator)
			}
			delete(logs, allocator)
			return nil, lerr
		}
		logs[i] = l
	}
	return logs, nil
}

@(private, require_results)
dom_decode_receipt_value :: proc(v: json.Value, allocator: runtime.Allocator) -> (Receipt, Error) {
	obj, ok := json_as_object(v)
	if !ok {
		return {}, Decode_Error.Wrong_Type
	}
	out: Receipt
	tx_hash, err := dom_decode_required_hash(obj, "transactionHash")
	if err != nil {
		return {}, err
	}
	out.transaction_hash = tx_hash
	out.transaction_index, err = dom_decode_required_u64(obj, "transactionIndex")
	if err != nil {
		return {}, err
	}
	out.from, err = dom_decode_required_address(obj, "from")
	if err != nil {
		return {}, err
	}
	out.cumulative_gas_used, err = dom_decode_required_u64(obj, "cumulativeGasUsed")
	if err != nil {
		return {}, err
	}
	out.gas_used, err = dom_decode_required_u64(obj, "gasUsed")
	if err != nil {
		return {}, err
	}
	out.block_hash, err = dom_decode_opt_hash_field(obj, "blockHash")
	if err != nil {
		return {}, err
	}
	out.block_number, err = dom_decode_opt_u64_field(obj, "blockNumber")
	if err != nil {
		return {}, err
	}
	out.to, err = dom_decode_opt_address_field(obj, "to")
	if err != nil {
		return {}, err
	}
	out.contract_address, err = dom_decode_opt_address_field(obj, "contractAddress")
	if err != nil {
		return {}, err
	}
	out.effective_gas_price, err = dom_decode_opt_u256_field(obj, "effectiveGasPrice")
	if err != nil {
		return {}, err
	}
	out.status, err = dom_decode_opt_u64_field(obj, "status")
	if err != nil {
		return {}, err
	}
	out.tx_type, err = dom_decode_opt_u64_field(obj, "type")
	if err != nil {
		return {}, err
	}
	logs_v, has_logs := obj["logs"]
	if !has_logs {
		return {}, Decode_Error.Missing_Field
	}
	out.logs, err = dom_decode_logs_array(logs_v, allocator)
	if err != nil {
		return {}, err
	}
	return out, nil
}

@(private, require_results)
dom_decode_transaction_value :: proc(v: json.Value, allocator: runtime.Allocator) -> (Transaction_Info, Error) {
	obj, ok := json_as_object(v)
	if !ok {
		return {}, Decode_Error.Wrong_Type
	}
	out: Transaction_Info
	var_err: Error
	out.hash, var_err = dom_decode_required_hash(obj, "hash")
	if var_err != nil {
		return {}, var_err
	}
	out.from, var_err = dom_decode_required_address(obj, "from")
	if var_err != nil {
		return {}, var_err
	}
	out.nonce, var_err = dom_decode_required_u64(obj, "nonce")
	if var_err != nil {
		return {}, var_err
	}
	out.value, var_err = dom_decode_required_u256(obj, "value")
	if var_err != nil {
		return {}, var_err
	}
	out.gas, var_err = dom_decode_required_u64(obj, "gas")
	if var_err != nil {
		return {}, var_err
	}
	out.to, var_err = dom_decode_opt_address_field(obj, "to")
	if var_err != nil {
		return {}, var_err
	}
	out.gas_price, var_err = dom_decode_opt_u256_field(obj, "gasPrice")
	if var_err != nil {
		return {}, var_err
	}
	out.max_fee_per_gas, var_err = dom_decode_opt_u256_field(obj, "maxFeePerGas")
	if var_err != nil {
		return {}, var_err
	}
	out.max_priority_fee_per_gas, var_err = dom_decode_opt_u256_field(obj, "maxPriorityFeePerGas")
	if var_err != nil {
		return {}, var_err
	}
	out.block_number, var_err = dom_decode_opt_u64_field(obj, "blockNumber")
	if var_err != nil {
		return {}, var_err
	}
	out.block_hash, var_err = dom_decode_opt_hash_field(obj, "blockHash")
	if var_err != nil {
		return {}, var_err
	}
	out.transaction_index, var_err = dom_decode_opt_u64_field(obj, "transactionIndex")
	if var_err != nil {
		return {}, var_err
	}
	out.tx_type, var_err = dom_decode_opt_u64_field(obj, "type")
	if var_err != nil {
		return {}, var_err
	}
	out.chain_id, var_err = dom_decode_opt_u64_field(obj, "chainId")
	if var_err != nil {
		return {}, var_err
	}
	input_v, has_input := obj["input"]
	if !has_input {
		return {}, Decode_Error.Missing_Field
	}
	input_s, sok := json_as_string_value(input_v)
	if !sok {
		return {}, Decode_Error.Wrong_Type
	}
	input, ierr := parse_data_bytes(input_s, allocator)
	if ierr != nil {
		return {}, ierr
	}
	out.input = input
	return out, nil
}
