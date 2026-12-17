package sui_rpc

import "base:runtime"
import json "core:encoding/json"

@(private, require_results)
decode_balance_value :: proc(v: json.Value, allocator: runtime.Allocator) -> (Balance, Error) {
	obj, ok := json_as_object(v)
	if !ok {
		return {}, Decode_Error.Wrong_Type
	}
	out: Balance
	success := false
	defer if !success {
		balance_destroy(&out, allocator)
	}
	err: Error
	out.coin_type, err = decode_required_string_field(obj, "coinType", allocator)
	if err != nil {
		return {}, err
	}
	out.coin_object_count, err = decode_required_u64_field(obj, "coinObjectCount")
	if err != nil {
		return {}, err
	}
	total_v, has_total := obj["totalBalance"]
	if !has_total {
		return {}, Decode_Error.Missing_Field
	}
	out.total_balance, err = decode_json_u128_string_value(total_v)
	if err != nil {
		return {}, err
	}
	if funds_v, has_funds := obj["fundsInAddressBalance"]; has_funds && !json_is_null(funds_v) {
		funds, ferr := decode_json_u128_string_value(funds_v)
		if ferr != nil {
			return {}, ferr
		}
		out.funds_in_address_balance = funds
	}
	success = true
	return out, nil
}

// decode_result_balance decodes a suix_getBalance result object.
@(require_results)
decode_result_balance :: proc(raw: string, allocator := context.allocator) -> (Balance, Error) {
	root, err := parse_result_json(raw, allocator)
	if err != nil {
		return {}, err
	}
	defer json.destroy_value(root, allocator)
	return decode_balance_value(root, allocator)
}

// decode_result_all_balances decodes a suix_getAllBalances result array.
@(require_results)
decode_result_all_balances :: proc(raw: string, allocator := context.allocator) -> ([]Balance, Error) {
	root, err := parse_result_json(raw, allocator)
	if err != nil {
		return nil, err
	}
	defer json.destroy_value(root, allocator)
	arr, ok := json_as_array(root)
	if !ok {
		return nil, Decode_Error.Wrong_Type
	}
	out := make([dynamic]Balance, 0, len(arr), allocator)
	success := false
	defer if !success {
		for i in 0 ..< len(out) {
			balance_destroy(&out[i], allocator)
		}
		delete(out)
	}
	for elem in arr {
		item, ierr := decode_balance_value(elem, allocator)
		if ierr != nil {
			return nil, ierr
		}
		if _, aerr := append(&out, item); aerr != nil {
			balance_destroy(&item, allocator)
			return nil, Decode_Error.Allocation_Failed
		}
	}
	success = true
	return out[:], nil
}

@(private, require_results)
decode_coin_value :: proc(v: json.Value, allocator: runtime.Allocator) -> (Coin, Error) {
	obj, ok := json_as_object(v)
	if !ok {
		return {}, Decode_Error.Wrong_Type
	}
	out: Coin
	success := false
	defer if !success {
		coin_destroy(&out, allocator)
	}
	var_err: Error
	out.coin_type, var_err = decode_required_string_field(obj, "coinType", allocator)
	if var_err != nil {
		return {}, var_err
	}
	out.coin_object_id, var_err = decode_required_address_field(obj, "coinObjectId")
	if var_err != nil {
		return {}, var_err
	}
	out.version, var_err = decode_required_u64_field(obj, "version")
	if var_err != nil {
		return {}, var_err
	}
	out.digest, var_err = decode_required_string_field(obj, "digest", allocator)
	if var_err != nil {
		return {}, var_err
	}
	out.balance, var_err = decode_required_u64_string_field(obj, "balance")
	if var_err != nil {
		return {}, var_err
	}
	out.previous_transaction, var_err = decode_required_string_field(obj, "previousTransaction", allocator)
	if var_err != nil {
		return {}, var_err
	}
	success = true
	return out, nil
}

@(private, require_results)
decode_coin_page_value :: proc(raw: string, allocator: runtime.Allocator) -> (Coin_Page, Error) {
	root, err := parse_result_json(raw, allocator)
	if err != nil {
		return {}, err
	}
	defer json.destroy_value(root, allocator)
	obj, ok := json_as_object(root)
	if !ok {
		return {}, Decode_Error.Wrong_Type
	}
	out: Coin_Page
	success := false
	defer if !success {
		coin_page_destroy(&out, allocator)
	}
	data_v, has_data := obj["data"]
	if !has_data {
		return {}, Decode_Error.Missing_Field
	}
	arr, aok := json_as_array(data_v)
	if !aok {
		return {}, Decode_Error.Wrong_Type
	}
	coins := make([dynamic]Coin, 0, len(arr), allocator)
	moved := false
	defer if !moved {
		for i in 0 ..< len(coins) {
			coin_destroy(&coins[i], allocator)
		}
		delete(coins)
	}
	for elem in arr {
		coin, cerr := decode_coin_value(elem, allocator)
		if cerr != nil {
			return {}, cerr
		}
		if _, ap_err := append(&coins, coin); ap_err != nil {
			coin_destroy(&coin, allocator)
			return {}, Decode_Error.Allocation_Failed
		}
	}
	out.data = coins[:]
	moved = true
	out.has_next_page, err = decode_required_bool_field(obj, "hasNextPage")
	if err != nil {
		return {}, err
	}
	cursor, cerr := decode_optional_string_field(obj, "nextCursor", allocator)
	if cerr != nil {
		return {}, cerr
	}
	out.next_cursor = cursor
	success = true
	return out, nil
}

// decode_result_coins decodes a suix_getCoins CoinPage result.
@(require_results)
decode_result_coins :: proc(raw: string, allocator := context.allocator) -> (Coin_Page, Error) {
	return decode_coin_page_value(raw, allocator)
}

@(private, require_results)
decode_object_data_value :: proc(v: json.Value, allocator: runtime.Allocator) -> (Object_Data, Error) {
	obj, ok := json_as_object(v)
	if !ok {
		return {}, Decode_Error.Wrong_Type
	}
	out: Object_Data
	success := false
	defer if !success {
		object_data_destroy(&out, allocator)
	}
	err: Error
	out.object_id, err = decode_required_address_field(obj, "objectId")
	if err != nil {
		return {}, err
	}
	out.version, err = decode_required_u64_field(obj, "version")
	if err != nil {
		return {}, err
	}
	out.digest, err = decode_required_string_field(obj, "digest", allocator)
	if err != nil {
		return {}, err
	}
	out.type_name, err = decode_optional_string_field(obj, "type", allocator)
	if err != nil {
		return {}, err
	}
	if owner_v, has_owner := obj["owner"]; has_owner && !json_is_null(owner_v) {
		owner, oerr := decode_owner_value(owner_v)
		if oerr != nil {
			return {}, oerr
		}
		out.owner = owner
	}
	out.previous_transaction, err = decode_optional_string_field(obj, "previousTransaction", allocator)
	if err != nil {
		return {}, err
	}
	out.storage_rebate, err = decode_optional_u64_field(obj, "storageRebate")
	if err != nil {
		return {}, err
	}
	out.content_json, err = decode_optional_content_json(obj, "content", allocator)
	if err != nil {
		return {}, err
	}
	success = true
	return out, nil
}

@(private, require_results)
decode_object_error_value :: proc(v: json.Value, allocator: runtime.Allocator) -> (Object_Response_Error, Error) {
	obj, ok := json_as_object(v)
	if !ok {
		return {}, Decode_Error.Wrong_Type
	}
	out: Object_Response_Error
	success := false
	defer if !success {
		object_response_error_destroy(&out, allocator)
	}
	code_v, has_code := obj["code"]
	if !has_code {
		return {}, Decode_Error.Missing_Field
	}
	code, is_string := json_as_string(code_v)
	if !is_string {
		return {}, Decode_Error.Wrong_Type
	}
	switch code {
	case "notExists":
		out.code = .Not_Exists
		err: Error
		out.object_id, err = decode_optional_address_field(obj, "object_id")
		if err != nil {
			return {}, err
		}
	case "dynamicFieldNotFound":
		out.code = .Dynamic_Field_Not_Found
		err: Error
		out.parent_object_id, err = decode_optional_address_field(obj, "parent_object_id")
		if err != nil {
			return {}, err
		}
	case "deleted":
		out.code = .Deleted
		err: Error
		out.object_id, err = decode_optional_address_field(obj, "object_id")
		if err != nil {
			return {}, err
		}
		out.version, err = decode_optional_u64_field(obj, "version")
		if err != nil {
			return {}, err
		}
		out.digest, err = decode_optional_string_field(obj, "digest", allocator)
		if err != nil {
			return {}, err
		}
	case "displayError":
		out.code = .Display_Error
		err: Error
		out.message, err = decode_required_string_field(obj, "error", allocator)
		if err != nil {
			return {}, err
		}
	case:
		out.code = .Unknown
	}
	success = true
	return out, nil
}

@(private, require_results)
decode_object_response_value :: proc(v: json.Value, allocator: runtime.Allocator) -> (Object_Response, Error) {
	obj, ok := json_as_object(v)
	if !ok {
		return {}, Decode_Error.Wrong_Type
	}
	out: Object_Response
	success := false
	defer if !success {
		object_response_destroy(&out, allocator)
	}
	if data_v, has_data := obj["data"]; has_data && !json_is_null(data_v) {
		data, derr := decode_object_data_value(data_v, allocator)
		if derr != nil {
			return {}, derr
		}
		out.data = data
	}
	if err_v, has_err := obj["error"]; has_err && !json_is_null(err_v) {
		resp_err, rerr := decode_object_error_value(err_v, allocator)
		if rerr != nil {
			return {}, rerr
		}
		out.error = resp_err
	}
	success = true
	return out, nil
}

// decode_result_object decodes a sui_getObject SuiObjectResponse. A missing
// object is a normal result whose error field holds the notExists details.
@(require_results)
decode_result_object :: proc(raw: string, allocator := context.allocator) -> (Object_Response, Error) {
	root, err := parse_result_json(raw, allocator)
	if err != nil {
		return {}, err
	}
	defer json.destroy_value(root, allocator)
	return decode_object_response_value(root, allocator)
}

// decode_result_objects decodes a sui_multiGetObjects result array.
@(require_results)
decode_result_objects :: proc(raw: string, allocator := context.allocator) -> ([]Object_Response, Error) {
	root, err := parse_result_json(raw, allocator)
	if err != nil {
		return nil, err
	}
	defer json.destroy_value(root, allocator)
	arr, ok := json_as_array(root)
	if !ok {
		return nil, Decode_Error.Wrong_Type
	}
	out := make([dynamic]Object_Response, 0, len(arr), allocator)
	success := false
	defer if !success {
		for i in 0 ..< len(out) {
			object_response_destroy(&out[i], allocator)
		}
		delete(out)
	}
	for elem in arr {
		item, ierr := decode_object_response_value(elem, allocator)
		if ierr != nil {
			return nil, ierr
		}
		if _, aerr := append(&out, item); aerr != nil {
			object_response_destroy(&item, allocator)
			return nil, Decode_Error.Allocation_Failed
		}
	}
	success = true
	res := out[:]
	return res, nil
}

// decode_result_u64 decodes a u64 JSON-RPC result sent as a decimal string
// (or a JSON integer for older servers).
@(require_results)
decode_result_u64 :: proc(raw: string, allocator := context.allocator) -> (u64, Error) {
	root, err := parse_result_json(raw, allocator)
	if err != nil {
		return 0, err
	}
	defer json.destroy_value(root, allocator)
	return decode_json_u64_value(root)
}

// decode_result_chain_identifier decodes sui_getChainIdentifier's string.
@(require_results)
decode_result_chain_identifier :: proc(
	raw: string,
	allocator := context.allocator,
) -> (string, Error) {
	root, err := parse_result_json(raw, allocator)
	if err != nil {
		return "", err
	}
	defer json.destroy_value(root, allocator)
	s, ok := json_as_string(root)
	if !ok {
		return "", Decode_Error.Wrong_Type
	}
	return clone_string_alloc(s, allocator)
}
