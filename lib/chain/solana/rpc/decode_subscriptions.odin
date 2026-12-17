package sol_rpc

import json "core:encoding/json"

// decode_account_update decodes an accountNotification result payload
// ({"context":{...},"value":{...}}).
@(require_results)
decode_account_update :: proc(raw: string, allocator := context.allocator) -> (Account_Update, Error) {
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
	out: Account_Update
	var_err: Error
	out.ctx, var_err = decode_context_value(ctx_v)
	if var_err != nil {
		return {}, var_err
	}
	out.value, var_err = decode_account_info_value(val_v, allocator)
	if var_err != nil {
		return {}, var_err
	}
	return out, nil
}

// decode_signature_update decodes a signatureNotification result payload.
@(require_results)
decode_signature_update :: proc(raw: string, allocator := context.allocator) -> (Signature_Update, Error) {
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
	val_obj, vok := json_as_object(val_v)
	if !vok {
		return {}, Decode_Error.Wrong_Type
	}
	out: Signature_Update
	var_err: Error
	out.ctx, var_err = decode_context_value(ctx_v)
	if var_err != nil {
		return {}, var_err
	}
	out.err, var_err = decode_opt_raw_json_field(val_obj, "err", allocator)
	if var_err != nil {
		return {}, var_err
	}
	out.confirmation_status, var_err = decode_opt_commitment_field(val_obj, "confirmationStatus")
	if var_err != nil {
		signature_update_destroy(&out, allocator)
		return {}, var_err
	}
	return out, nil
}

// decode_logs_update decodes a logsNotification result payload.
@(require_results)
decode_logs_update :: proc(raw: string, allocator := context.allocator) -> (Logs_Update, Error) {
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
	val_obj, vok := json_as_object(val_v)
	if !vok {
		return {}, Decode_Error.Wrong_Type
	}
	out: Logs_Update
	var_err: Error
	out.ctx, var_err = decode_context_value(ctx_v)
	if var_err != nil {
		return {}, var_err
	}
	out.signature, var_err = decode_opt_signature_field(val_obj, "signature")
	if var_err != nil {
		return {}, var_err
	}
	out.err, var_err = decode_opt_raw_json_field(val_obj, "err", allocator)
	if var_err != nil {
		logs_update_destroy(&out, allocator)
		return {}, var_err
	}
	if logs_v, has_logs := val_obj["logs"]; has_logs && !json_is_null(logs_v) {
		out.logs, var_err = decode_string_array_value(logs_v, allocator)
		if var_err != nil {
			logs_update_destroy(&out, allocator)
			return {}, var_err
		}
	}
	return out, nil
}

// decode_slot_update decodes a slotNotification result payload.
@(require_results)
decode_slot_update :: proc(raw: string, allocator := context.allocator) -> (Slot_Update, Error) {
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
	out: Slot_Update
	var_err: Error
	out.ctx, var_err = decode_context_value(ctx_v)
	if var_err != nil {
		return {}, var_err
	}
	out.slot, var_err = decode_u64_json(val_v)
	if var_err != nil {
		return {}, var_err
	}
	return out, nil
}
