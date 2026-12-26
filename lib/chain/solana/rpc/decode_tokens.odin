package sol_rpc

import "base:runtime"
import "core:strings"

@(private, require_results)
decode_token_amount_value :: proc(v: Json_Val, allocator: runtime.Allocator) -> (Token_Amount, Error) {
	obj, ok := json_as_object(v)
	if !ok {
		return {}, Decode_Error.Wrong_Type
	}
	out: Token_Amount
	amount_s, aerr := decode_required_string(obj, "amount")
	if aerr != nil {
		return {}, aerr
	}
	out.amount, aerr = parse_decimal_u64(amount_s)
	if aerr != nil {
		return {}, aerr
	}
	decimals_v, has_dec := json_field(obj, "decimals")
	if !has_dec {
		return {}, Decode_Error.Missing_Field
	}
	out.decimals, aerr = decode_u8_json(decimals_v)
	if aerr != nil {
		return {}, aerr
	}
	out.ui_amount, aerr = decode_opt_f64_field(obj, "uiAmount")
	if aerr != nil {
		return {}, aerr
	}
	ui_s, has_ui := json_field(obj, "uiAmountString")
	if !has_ui {
		token_amount_destroy(&out, allocator)
		return {}, Decode_Error.Missing_Field
	}
	ui_string, uerr := decode_string_json(ui_s)
	if uerr != nil {
		token_amount_destroy(&out, allocator)
		return {}, uerr
	}
	cloned, cerr := strings.clone(ui_string, allocator)
	if cerr != nil {
		token_amount_destroy(&out, allocator)
		return {}, Decode_Error.Allocation_Failed
	}
	out.ui_amount_string = cloned
	return out, nil
}

@(private, require_results)
decode_token_account_value :: proc(v: Json_Val, allocator: runtime.Allocator) -> (Token_Account, Error) {
	obj, ok := json_as_object(v)
	if !ok {
		return {}, Decode_Error.Wrong_Type
	}
	out: Token_Account
	var_err: Error
	out.pubkey, var_err = decode_required_pubkey(obj, "pubkey")
	if var_err != nil {
		return {}, var_err
	}
	account_v, has_account := json_field(obj, "account")
	if !has_account {
		return {}, Decode_Error.Missing_Field
	}
	account, aok := json_as_object(account_v)
	if !aok {
		return {}, Decode_Error.Wrong_Type
	}
	out.lamports, var_err = decode_required_u64(account, "lamports")
	if var_err != nil {
		return {}, var_err
	}
	out.owner, var_err = decode_required_pubkey(account, "owner")
	if var_err != nil {
		return {}, var_err
	}
	out.executable, var_err = decode_required_bool(account, "executable")
	if var_err != nil {
		return {}, var_err
	}
	out.rent_epoch, var_err = decode_required_u64(account, "rentEpoch")
	if var_err != nil {
		return {}, var_err
	}
	data_v, has_data := json_field(account, "data")
	if !has_data {
		return {}, Decode_Error.Missing_Field
	}
	data_obj, dok := json_as_object(data_v)
	if !dok {
		return {}, Decode_Error.Wrong_Type
	}
	parsed_v, has_parsed := json_field(data_obj, "parsed")
	if !has_parsed {
		return {}, Decode_Error.Missing_Field
	}
	parsed_obj, pok := json_as_object(parsed_v)
	if !pok {
		return {}, Decode_Error.Wrong_Type
	}
	info_v, has_info := json_field(parsed_obj, "info")
	if !has_info {
		return {}, Decode_Error.Missing_Field
	}
	info_obj, iok := json_as_object(info_v)
	if !iok {
		return {}, Decode_Error.Wrong_Type
	}
	out.mint, var_err = decode_required_pubkey(info_obj, "mint")
	if var_err != nil {
		return {}, var_err
	}
	out.token_owner, var_err = decode_required_pubkey(info_obj, "owner")
	if var_err != nil {
		return {}, var_err
	}
	amount_v, has_amount := json_field(info_obj, "tokenAmount")
	if !has_amount {
		return {}, Decode_Error.Missing_Field
	}
	out.token_amount, var_err = decode_token_amount_value(amount_v, allocator)
	if var_err != nil {
		return {}, var_err
	}
	state, state_err := decode_opt_string_owned(info_obj, "state", allocator)
	if state_err != nil {
		token_account_destroy(&out, allocator)
		return {}, state_err
	}
	if s, has_state := state.?; has_state {
		out.state = s
	}
	native, native_err := decode_opt_bool_field(info_obj, "isNative")
	if native_err != nil {
		token_account_destroy(&out, allocator)
		return {}, native_err
	}
	if is_native, has_native := native.?; has_native {
		out.is_native = is_native
	}
	return out, nil
}

// decode_result_token_accounts_by_owner decodes a getTokenAccountsByOwner
// result requested with jsonParsed encoding.
@(require_results)
decode_result_token_accounts_by_owner :: proc(
	raw: string,
	allocator := context.allocator,
) -> (Token_Accounts_Result, Error) {
	doc: Json_Doc
	root, perr := parse_result_json(raw, allocator, &doc)
	if perr != nil {
		return {}, perr
	}
	defer destroy_json_doc(&doc)
	obj, ok := json_as_object(root)
	if !ok {
		return {}, Decode_Error.Wrong_Type
	}
	ctx_v, has_ctx := json_field(obj, "context")
	if !has_ctx {
		return {}, Decode_Error.Missing_Field
	}
	val_v, has_val := json_field(obj, "value")
	if !has_val {
		return {}, Decode_Error.Missing_Field
	}
	arr, arr_ok := json_as_array(val_v)
	if !arr_ok {
		return {}, Decode_Error.Wrong_Type
	}
	out: Token_Accounts_Result
	var_err: Error
	out.ctx, var_err = decode_context_value(ctx_v)
	if var_err != nil {
		return {}, var_err
	}
	n := json_array_len(arr)
	if n == 0 {
		return out, nil
	}
	accounts, aerr := make([]Token_Account, n, allocator)
	if aerr != nil {
		return {}, Decode_Error.Allocation_Failed
	}
	out.value = accounts
	it := json_array_iter(arr)
	for i in 0 ..< n {
		elem, elem_ok := json_array_next(&it)
		if !elem_ok {
			token_accounts_result_destroy(&out, allocator)
			return {}, Decode_Error.Wrong_Type
		}
		account, aerr2 := decode_token_account_value(elem, allocator)
		if aerr2 != nil {
			token_accounts_result_destroy(&out, allocator)
			return {}, aerr2
		}
		out.value[i] = account
	}
	return out, nil
}

// decode_result_token_account_balance decodes a getTokenAccountBalance result.
@(require_results)
decode_result_token_account_balance :: proc(
	raw: string,
	allocator := context.allocator,
) -> (Token_Account_Balance_Result, Error) {
	doc: Json_Doc
	root, perr := parse_result_json(raw, allocator, &doc)
	if perr != nil {
		return {}, perr
	}
	defer destroy_json_doc(&doc)
	obj, ok := json_as_object(root)
	if !ok {
		return {}, Decode_Error.Wrong_Type
	}
	ctx_v, has_ctx := json_field(obj, "context")
	if !has_ctx {
		return {}, Decode_Error.Missing_Field
	}
	val_v, has_val := json_field(obj, "value")
	if !has_val {
		return {}, Decode_Error.Missing_Field
	}
	out: Token_Account_Balance_Result
	var_err: Error
	out.ctx, var_err = decode_context_value(ctx_v)
	if var_err != nil {
		return {}, var_err
	}
	out.value, var_err = decode_token_amount_value(val_v, allocator)
	if var_err != nil {
		return {}, var_err
	}
	return out, nil
}
