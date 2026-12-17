package sol_rpc

import "base:runtime"
import json "core:encoding/json"
import "core:strings"
import core "onaz:chain/solana/core"

// decode_result_balance decodes a getBalance result.
@(require_results)
decode_result_balance :: proc(raw: string, allocator := context.allocator) -> (Balance_Result, Error) {
	root, perr := parse_result_json(raw, allocator)
	if perr != nil {
		return {}, perr
	}
	defer json.destroy_value(root, allocator)
	obj, ok := json_as_object(root)
	if !ok {
		return {}, Decode_Error.Wrong_Type
	}
	ctx_v, has_ctx := obj["context"]
	if !has_ctx {
		return {}, Decode_Error.Missing_Field
	}
	out: Balance_Result
	var_err: Error
	out.ctx, var_err = decode_context_value(ctx_v)
	if var_err != nil {
		return {}, var_err
	}
	out.value, var_err = decode_required_u64(obj, "value")
	if var_err != nil {
		return {}, var_err
	}
	return out, nil
}

// decode_result_account_info decodes a getAccountInfo result.
@(require_results)
decode_result_account_info :: proc(raw: string, allocator := context.allocator) -> (Account_Info_Result, Error) {
	root, perr := parse_result_json(raw, allocator)
	if perr != nil {
		return {}, perr
	}
	defer json.destroy_value(root, allocator)
	obj, ok := json_as_object(root)
	if !ok {
		return {}, Decode_Error.Wrong_Type
	}
	ctx_v, has_ctx := obj["context"]
	if !has_ctx {
		return {}, Decode_Error.Missing_Field
	}
	val_v, has_val := obj["value"]
	if !has_val {
		return {}, Decode_Error.Missing_Field
	}
	out: Account_Info_Result
	var_err: Error
	out.ctx, var_err = decode_context_value(ctx_v)
	if var_err != nil {
		return {}, var_err
	}
	out.value, var_err = decode_account_info_maybe_value(val_v, allocator)
	if var_err != nil {
		return {}, var_err
	}
	return out, nil
}

// decode_result_multiple_accounts decodes a getMultipleAccounts result.
@(require_results)
decode_result_multiple_accounts :: proc(raw: string, allocator := context.allocator) -> (Multiple_Accounts_Result, Error) {
	root, perr := parse_result_json(raw, allocator)
	if perr != nil {
		return {}, perr
	}
	defer json.destroy_value(root, allocator)
	obj, ok := json_as_object(root)
	if !ok {
		return {}, Decode_Error.Wrong_Type
	}
	ctx_v, has_ctx := obj["context"]
	if !has_ctx {
		return {}, Decode_Error.Missing_Field
	}
	val_v, has_val := obj["value"]
	if !has_val {
		return {}, Decode_Error.Missing_Field
	}
	arr, arr_ok := json_as_array(val_v)
	if !arr_ok {
		return {}, Decode_Error.Wrong_Type
	}
	out: Multiple_Accounts_Result
	var_err: Error
	out.ctx, var_err = decode_context_value(ctx_v)
	if var_err != nil {
		return {}, var_err
	}
	if len(arr) == 0 {
		return out, nil
	}
	values, aerr := make([]Maybe(Account_Info), len(arr), allocator)
	if aerr != nil {
		return {}, Decode_Error.Allocation_Failed
	}
	out.value = values
	for i in 0 ..< len(arr) {
		item, ierr := decode_account_info_maybe_value(arr[i], allocator)
		if ierr != nil {
			multiple_accounts_result_destroy(&out, allocator)
			return {}, ierr
		}
		out.value[i] = item
	}
	return out, nil
}

// decode_result_latest_blockhash decodes a getLatestBlockhash result.
@(require_results)
decode_result_latest_blockhash :: proc(raw: string, allocator := context.allocator) -> (Latest_Blockhash_Result, Error) {
	root, perr := parse_result_json(raw, allocator)
	if perr != nil {
		return {}, perr
	}
	defer json.destroy_value(root, allocator)
	obj, ok := json_as_object(root)
	if !ok {
		return {}, Decode_Error.Wrong_Type
	}
	ctx_v, has_ctx := obj["context"]
	if !has_ctx {
		return {}, Decode_Error.Missing_Field
	}
	val_v, has_val := obj["value"]
	if !has_val {
		return {}, Decode_Error.Missing_Field
	}
	val_obj, val_ok := json_as_object(val_v)
	if !val_ok {
		return {}, Decode_Error.Wrong_Type
	}
	out: Latest_Blockhash_Result
	var_err: Error
	out.ctx, var_err = decode_context_value(ctx_v)
	if var_err != nil {
		return {}, var_err
	}
	out.value.blockhash, var_err = decode_required_hash(val_obj, "blockhash")
	if var_err != nil {
		return {}, var_err
	}
	out.value.last_valid_block_height, var_err = decode_required_u64(val_obj, "lastValidBlockHeight")
	if var_err != nil {
		return {}, var_err
	}
	return out, nil
}

// decode_result_fee_for_message decodes a getFeeForMessage result.
@(require_results)
decode_result_fee_for_message :: proc(raw: string, allocator := context.allocator) -> (Fee_For_Message_Result, Error) {
	root, perr := parse_result_json(raw, allocator)
	if perr != nil {
		return {}, perr
	}
	defer json.destroy_value(root, allocator)
	obj, ok := json_as_object(root)
	if !ok {
		return {}, Decode_Error.Wrong_Type
	}
	ctx_v, has_ctx := obj["context"]
	if !has_ctx {
		return {}, Decode_Error.Missing_Field
	}
	val_v, has_val := obj["value"]
	if !has_val {
		return {}, Decode_Error.Missing_Field
	}
	out: Fee_For_Message_Result
	var_err: Error
	out.ctx, var_err = decode_context_value(ctx_v)
	if var_err != nil {
		return {}, var_err
	}
	if !json_is_null(val_v) {
		fee, ferr := decode_u64_json(val_v)
		if ferr != nil {
			return {}, ferr
		}
		out.value = fee
	}
	return out, nil
}

@(private, require_results)
decode_result_u64_raw :: proc(raw: string, allocator: runtime.Allocator) -> (u64, Error) {
	root, perr := parse_result_json(raw, allocator)
	if perr != nil {
		return 0, perr
	}
	defer json.destroy_value(root, allocator)
	return decode_u64_json(root)
}

// decode_result_minimum_balance decodes a getMinimumBalanceForRentExemption
// result.
@(require_results)
decode_result_minimum_balance :: proc(raw: string, allocator := context.allocator) -> (u64, Error) {
	return decode_result_u64_raw(raw, allocator)
}

// decode_result_slot decodes a getSlot result.
@(require_results)
decode_result_slot :: proc(raw: string, allocator := context.allocator) -> (u64, Error) {
	return decode_result_u64_raw(raw, allocator)
}

// decode_result_block_height decodes a getBlockHeight result.
@(require_results)
decode_result_block_height :: proc(raw: string, allocator := context.allocator) -> (u64, Error) {
	return decode_result_u64_raw(raw, allocator)
}

@(private, require_results)
decode_signature_status_value :: proc(v: json.Value, allocator: runtime.Allocator) -> (Signature_Status, Error) {
	obj, ok := json_as_object(v)
	if !ok {
		return {}, Decode_Error.Wrong_Type
	}
	out: Signature_Status
	var_err: Error
	out.slot, var_err = decode_required_u64(obj, "slot")
	if var_err != nil {
		return {}, var_err
	}
	out.confirmations, var_err = decode_opt_u64_field(obj, "confirmations")
	if var_err != nil {
		return {}, var_err
	}
	out.err, var_err = decode_opt_raw_json_field(obj, "err", allocator)
	if var_err != nil {
		signature_status_destroy(&out, allocator)
		return {}, var_err
	}
	out.confirmation_status, var_err = decode_opt_commitment_field(obj, "confirmationStatus")
	if var_err != nil {
		signature_status_destroy(&out, allocator)
		return {}, var_err
	}
	return out, nil
}

// decode_result_signature_statuses decodes a getSignatureStatuses result.
@(require_results)
decode_result_signature_statuses :: proc(raw: string, allocator := context.allocator) -> (Signature_Statuses_Result, Error) {
	root, perr := parse_result_json(raw, allocator)
	if perr != nil {
		return {}, perr
	}
	defer json.destroy_value(root, allocator)
	obj, ok := json_as_object(root)
	if !ok {
		return {}, Decode_Error.Wrong_Type
	}
	ctx_v, has_ctx := obj["context"]
	if !has_ctx {
		return {}, Decode_Error.Missing_Field
	}
	val_v, has_val := obj["value"]
	if !has_val {
		return {}, Decode_Error.Missing_Field
	}
	arr, arr_ok := json_as_array(val_v)
	if !arr_ok {
		return {}, Decode_Error.Wrong_Type
	}
	out: Signature_Statuses_Result
	var_err: Error
	out.ctx, var_err = decode_context_value(ctx_v)
	if var_err != nil {
		return {}, var_err
	}
	if len(arr) == 0 {
		return out, nil
	}
	values, aerr := make([]Maybe(Signature_Status), len(arr), allocator)
	if aerr != nil {
		return {}, Decode_Error.Allocation_Failed
	}
	out.value = values
	for i in 0 ..< len(arr) {
		if json_is_null(arr[i]) {
			continue
		}
		status, serr := decode_signature_status_value(arr[i], allocator)
		if serr != nil {
			signature_statuses_result_destroy(&out, allocator)
			return {}, serr
		}
		out.value[i] = status
	}
	return out, nil
}

// decode_result_signature decodes a signature string result (requestAirdrop,
// sendTransaction).
@(require_results)
decode_result_signature :: proc(raw: string, allocator := context.allocator) -> (core.Signature, Error) {
	root, perr := parse_result_json(raw, allocator)
	if perr != nil {
		return {}, perr
	}
	defer json.destroy_value(root, allocator)
	return decode_signature_json(root)
}

@(private, require_results)
decode_string_array_value :: proc(v: json.Value, allocator: runtime.Allocator) -> ([]string, Error) {
	arr, arr_ok := json_as_array(v)
	if !arr_ok {
		return nil, Decode_Error.Wrong_Type
	}
	if len(arr) == 0 {
		return nil, nil
	}
	out, aerr := make([]string, len(arr), allocator)
	if aerr != nil {
		return nil, Decode_Error.Allocation_Failed
	}
	for i in 0 ..< len(arr) {
		s, sok := json_as_string_value(arr[i])
		if !sok {
			for j in 0 ..< i {
				delete(out[j], allocator)
			}
			delete(out, allocator)
			return nil, Decode_Error.Wrong_Type
		}
		cloned, cerr := strings.clone(string(s), allocator)
		if cerr != nil {
			for j in 0 ..< i {
				delete(out[j], allocator)
			}
			delete(out, allocator)
			return nil, Decode_Error.Allocation_Failed
		}
		out[i] = cloned
	}
	return out, nil
}

@(private, require_results)
decode_simulate_value :: proc(v: json.Value, allocator: runtime.Allocator) -> (Simulate_Value, Error) {
	obj, ok := json_as_object(v)
	if !ok {
		return {}, Decode_Error.Wrong_Type
	}
	out: Simulate_Value
	var_err: Error
	out.err, var_err = decode_opt_raw_json_field(obj, "err", allocator)
	if var_err != nil {
		return {}, var_err
	}
	if logs_v, has_logs := obj["logs"]; has_logs && !json_is_null(logs_v) {
		out.logs, var_err = decode_string_array_value(logs_v, allocator)
		if var_err != nil {
			simulate_value_destroy(&out, allocator)
			return {}, var_err
		}
	}
	out.units_consumed, var_err = decode_opt_u64_field(obj, "unitsConsumed")
	if var_err != nil {
		simulate_value_destroy(&out, allocator)
		return {}, var_err
	}
	return out, nil
}

// decode_result_simulate_transaction decodes a simulateTransaction result.
@(require_results)
decode_result_simulate_transaction :: proc(raw: string, allocator := context.allocator) -> (Simulate_Transaction_Result, Error) {
	root, perr := parse_result_json(raw, allocator)
	if perr != nil {
		return {}, perr
	}
	defer json.destroy_value(root, allocator)
	obj, ok := json_as_object(root)
	if !ok {
		return {}, Decode_Error.Wrong_Type
	}
	ctx_v, has_ctx := obj["context"]
	if !has_ctx {
		return {}, Decode_Error.Missing_Field
	}
	val_v, has_val := obj["value"]
	if !has_val {
		return {}, Decode_Error.Missing_Field
	}
	out: Simulate_Transaction_Result
	var_err: Error
	out.ctx, var_err = decode_context_value(ctx_v)
	if var_err != nil {
		return {}, var_err
	}
	out.value, var_err = decode_simulate_value(val_v, allocator)
	if var_err != nil {
		return {}, var_err
	}
	return out, nil
}
