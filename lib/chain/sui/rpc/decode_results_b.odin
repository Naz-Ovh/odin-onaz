package sui_rpc

import "base:runtime"
import base58 "onaz:encoding/base58"

@(private, require_results)
decode_execution_status_value :: proc(
	v: Json_Val,
	allocator: runtime.Allocator,
) -> (Execution_Status, Error) {
	obj, ok := json_as_object(v)
	if !ok {
		return {}, Decode_Error.Wrong_Type
	}
	out: Execution_Status
	success := false
	defer if !success {
		execution_status_destroy(&out, allocator)
	}
	status, err := decode_required_string_field(obj, "status", allocator)
	if err != nil {
		return {}, err
	}
	switch status {
	case "success":
		out.success = true
		delete(status, allocator)
	case "failure":
		out.success = false
		delete(status, allocator)
		out.error, err = decode_required_string_field(obj, "error", allocator)
		if err != nil {
			return {}, err
		}
	case:
		delete(status, allocator)
		return {}, Decode_Error.Wrong_Type
	}
	success = true
	return out, nil
}

@(private, require_results)
decode_gas_used_value :: proc(v: Json_Val) -> (Gas_Used, Error) {
	obj, ok := json_as_object(v)
	if !ok {
		return {}, Decode_Error.Wrong_Type
	}
	out: Gas_Used
	err: Error
	out.computation_cost, err = decode_required_u64_string_field(obj, "computationCost")
	if err != nil {
		return {}, err
	}
	out.storage_cost, err = decode_required_u64_string_field(obj, "storageCost")
	if err != nil {
		return {}, err
	}
	out.storage_rebate, err = decode_required_u64_string_field(obj, "storageRebate")
	if err != nil {
		return {}, err
	}
	fee, ferr := decode_optional_u64_string_field(obj, "nonRefundableStorageFee")
	if ferr != nil {
		return {}, ferr
	}
	if n, has := fee.?; has {
		out.non_refundable_storage_fee = n
	}
	return out, nil
}

@(private, require_results)
decode_transaction_effects_value :: proc(
	v: Json_Val,
	allocator: runtime.Allocator,
) -> (Transaction_Effects, Error) {
	obj, ok := json_as_object(v)
	if !ok {
		return {}, Decode_Error.Wrong_Type
	}
	out: Transaction_Effects
	success := false
	defer if !success {
		transaction_effects_destroy(&out, allocator)
	}
	status_v, has_status := json_field(obj, "status")
	if !has_status {
		return {}, Decode_Error.Missing_Field
	}
	status, serr := decode_execution_status_value(status_v, allocator)
	if serr != nil {
		return {}, serr
	}
	out.status = status
	gas_v, has_gas := json_field(obj, "gasUsed")
	if !has_gas {
		return {}, Decode_Error.Missing_Field
	}
	gas, gerr := decode_gas_used_value(gas_v)
	if gerr != nil {
		return {}, gerr
	}
	out.gas_used = gas
	digest, derr := decode_optional_string_field(obj, "transactionDigest", allocator)
	if derr != nil {
		return {}, derr
	}
	if d, has := digest.?; has {
		out.transaction_digest = d
	}
	epoch, eerr := decode_optional_u64_field(obj, "executedEpoch")
	if eerr != nil {
		return {}, eerr
	}
	if e, has := epoch.?; has {
		out.executed_epoch = e
	}
	success = true
	return out, nil
}

@(private, require_results)
decode_balance_change_value :: proc(
	v: Json_Val,
	allocator: runtime.Allocator,
) -> (Balance_Change, Error) {
	obj, ok := json_as_object(v)
	if !ok {
		return {}, Decode_Error.Wrong_Type
	}
	out: Balance_Change
	success := false
	defer if !success {
		balance_change_destroy(&out, allocator)
	}
	owner_v, has_owner := json_field(obj, "owner")
	if !has_owner {
		return {}, Decode_Error.Missing_Field
	}
	owner, oerr := decode_owner_value(owner_v)
	if oerr != nil {
		return {}, oerr
	}
	out.owner = owner
	coin_type, cerr := decode_required_string_field(obj, "coinType", allocator)
	if cerr != nil {
		return {}, cerr
	}
	out.coin_type = coin_type
	amount_v, has_amount := json_field(obj, "amount")
	if !has_amount {
		return {}, Decode_Error.Missing_Field
	}
	amount, aerr := decode_json_i128_string_value(amount_v)
	if aerr != nil {
		return {}, aerr
	}
	out.amount = amount
	success = true
	return out, nil
}

@(private, require_results)
decode_balance_changes_array :: proc(
	v: Json_Val,
	allocator: runtime.Allocator,
) -> ([]Balance_Change, Error) {
	if json_is_null(v) {
		return nil, nil
	}
	arr, ok := json_as_array(v)
	if !ok {
		return nil, Decode_Error.Wrong_Type
	}
	out := make([dynamic]Balance_Change, 0, json_array_len(arr), allocator)
	success := false
	defer if !success {
		for i in 0 ..< len(out) {
			balance_change_destroy(&out[i], allocator)
		}
		delete(out)
	}
	it := json_array_iter(arr)
	for {
		elem, next_ok := json_array_next(&it)
		if !next_ok {
			break
		}
		item, ierr := decode_balance_change_value(elem, allocator)
		if ierr != nil {
			return nil, ierr
		}
		if _, aerr := append(&out, item); aerr != nil {
			balance_change_destroy(&item, allocator)
			return nil, Decode_Error.Allocation_Failed
		}
	}
	success = true
	return out[:], nil
}

@(private, require_results)
decode_event_id_value :: proc(
	v: Json_Val,
	allocator: runtime.Allocator,
) -> (Event_Id, Error) {
	obj, ok := json_as_object(v)
	if !ok {
		return {}, Decode_Error.Wrong_Type
	}
	out: Event_Id
	success := false
	defer if !success {
		event_id_destroy(&out, allocator)
	}
	err: Error
	out.tx_digest, err = decode_required_string_field(obj, "txDigest", allocator)
	if err != nil {
		return {}, err
	}
	out.event_seq, err = decode_required_u64_string_field(obj, "eventSeq")
	if err != nil {
		return {}, err
	}
	success = true
	return out, nil
}

@(private, require_results)
decode_event_bcs :: proc(
	obj: Json_Val,
	allocator: runtime.Allocator,
) -> ([]u8, Error) {
	bcs_v, has_bcs := json_field(obj, "bcs")
	if !has_bcs || json_is_null(bcs_v) {
		return nil, nil
	}
	encoded, ok := json_as_string(bcs_v)
	if !ok {
		return nil, Decode_Error.Wrong_Type
	}
	encoding, eerr := decode_required_string_field(obj, "bcsEncoding", allocator)
	if eerr != nil {
		return nil, eerr
	}
	defer delete(encoding, allocator)
	switch encoding {
	case "base64":
		return parse_base64_bytes(encoded, allocator)
	case "base58":
		decoded, derr := base58.decode(encoded, allocator)
		if derr != .None {
			return nil, Decode_Error.Invalid_Base64
		}
		return decoded, nil
	case:
		return nil, Decode_Error.Invalid_Base64
	}
}

@(private, require_results)
decode_event_value :: proc(
	v: Json_Val,
	allocator: runtime.Allocator,
) -> (Event, Error) {
	obj, ok := json_as_object(v)
	if !ok {
		return {}, Decode_Error.Wrong_Type
	}
	out: Event
	success := false
	defer if !success {
		event_destroy(&out, allocator)
	}
	id_v, has_id := json_field(obj, "id")
	if !has_id {
		return {}, Decode_Error.Missing_Field
	}
	id, ierr := decode_event_id_value(id_v, allocator)
	if ierr != nil {
		return {}, ierr
	}
	out.id = id
	err: Error
	out.package_id, err = decode_required_address_field(obj, "packageId")
	if err != nil {
		return {}, err
	}
	out.sender, err = decode_required_address_field(obj, "sender")
	if err != nil {
		return {}, err
	}
	out.transaction_module, err = decode_required_string_field(obj, "transactionModule", allocator)
	if err != nil {
		return {}, err
	}
	out.type, err = decode_required_string_field(obj, "type", allocator)
	if err != nil {
		return {}, err
	}
	parsed_v, has_parsed := json_field(obj, "parsedJson")
	if !has_parsed {
		return {}, Decode_Error.Missing_Field
	}
	out.parsed_json, err = json_unparse_value(parsed_v, allocator)
	if err != nil {
		return {}, err
	}
	out.bcs, err = decode_event_bcs(obj, allocator)
	if err != nil {
		return {}, err
	}
	out.timestamp_ms, err = decode_optional_u64_field(obj, "timestampMs")
	if err != nil {
		return {}, err
	}
	success = true
	return out, nil
}

@(private, require_results)
decode_events_array :: proc(
	v: Json_Val,
	allocator: runtime.Allocator,
) -> ([]Event, Error) {
	if json_is_null(v) {
		return nil, nil
	}
	arr, ok := json_as_array(v)
	if !ok {
		return nil, Decode_Error.Wrong_Type
	}
	out := make([dynamic]Event, 0, json_array_len(arr), allocator)
	success := false
	defer if !success {
		for i in 0 ..< len(out) {
			event_destroy(&out[i], allocator)
		}
		delete(out)
	}
	it := json_array_iter(arr)
	for {
		elem, next_ok := json_array_next(&it)
		if !next_ok {
			break
		}
		item, ierr := decode_event_value(elem, allocator)
		if ierr != nil {
			return nil, ierr
		}
		if _, aerr := append(&out, item); aerr != nil {
			event_destroy(&item, allocator)
			return nil, Decode_Error.Allocation_Failed
		}
	}
	success = true
	return out[:], nil
}

// decode_result_dry_run decodes a sui_dryRunTransactionBlock result.
@(require_results)
decode_result_dry_run :: proc(
	raw: string,
	allocator := context.allocator,
) -> (Dry_Run_Result, Error) {
	doc: Json_Doc
	root, err := parse_result_json(raw, allocator, &doc)
	if err != nil {
		return {}, err
	}
	defer destroy_json_doc(&doc)
	obj, ok := json_as_object(root)
	if !ok {
		return {}, Decode_Error.Wrong_Type
	}
	out: Dry_Run_Result
	success := false
	defer if !success {
		dry_run_result_destroy(&out, allocator)
	}
	digest, derr := decode_optional_string_field(obj, "digest", allocator)
	if derr != nil {
		return {}, derr
	}
	if d, has := digest.?; has {
		out.digest = d
	}
	effects_v, has_effects := json_field(obj, "effects")
	if !has_effects {
		return {}, Decode_Error.Missing_Field
	}
	effects, eerr := decode_transaction_effects_value(effects_v, allocator)
	if eerr != nil {
		return {}, eerr
	}
	out.effects = effects
	if changes_v, has_changes := json_field(obj, "balanceChanges"); has_changes {
		changes, cerr := decode_balance_changes_array(changes_v, allocator)
		if cerr != nil {
			return {}, cerr
		}
		out.balance_changes = changes
	}
	if events_v, has_events := json_field(obj, "events"); has_events {
		events, everr := decode_events_array(events_v, allocator)
		if everr != nil {
			return {}, everr
		}
		out.events = events
	}
	success = true
	return out, nil
}

// decode_result_transaction_block decodes a SuiTransactionBlockResponse
// (from sui_executeTransactionBlock or sui_getTransactionBlock).
@(require_results)
decode_result_transaction_block :: proc(
	raw: string,
	allocator := context.allocator,
) -> (Transaction_Block_Result, Error) {
	doc: Json_Doc
	root, err := parse_result_json(raw, allocator, &doc)
	if err != nil {
		return {}, err
	}
	defer destroy_json_doc(&doc)
	obj, ok := json_as_object(root)
	if !ok {
		return {}, Decode_Error.Wrong_Type
	}
	out: Transaction_Block_Result
	success := false
	defer if !success {
		transaction_block_result_destroy(&out, allocator)
	}
	out.digest, err = decode_required_string_field(obj, "digest", allocator)
	if err != nil {
		return {}, err
	}
	if effects_v, has_effects := json_field(obj, "effects"); has_effects && !json_is_null(effects_v) {
		effects, eerr := decode_transaction_effects_value(effects_v, allocator)
		if eerr != nil {
			return {}, eerr
		}
		out.effects = effects
	}
	if changes_v, has_changes := json_field(obj, "balanceChanges"); has_changes {
		changes, cerr := decode_balance_changes_array(changes_v, allocator)
		if cerr != nil {
			return {}, cerr
		}
		out.balance_changes = changes
	}
	if events_v, has_events := json_field(obj, "events"); has_events {
		events, everr := decode_events_array(events_v, allocator)
		if everr != nil {
			return {}, everr
		}
		out.events = events
	}
	success = true
	return out, nil
}

// decode_result_events decodes a suix_queryEvents EventPage result.
@(require_results)
decode_result_events :: proc(
	raw: string,
	allocator := context.allocator,
) -> (Event_Page, Error) {
	doc: Json_Doc
	root, err := parse_result_json(raw, allocator, &doc)
	if err != nil {
		return {}, err
	}
	defer destroy_json_doc(&doc)
	obj, ok := json_as_object(root)
	if !ok {
		return {}, Decode_Error.Wrong_Type
	}
	out: Event_Page
	success := false
	defer if !success {
		event_page_destroy(&out, allocator)
	}
	data_v, has_data := json_field(obj, "data")
	if !has_data {
		return {}, Decode_Error.Missing_Field
	}
	events, everr := decode_events_array(data_v, allocator)
	if everr != nil {
		return {}, everr
	}
	out.data = events
	out.has_next_page, err = decode_required_bool_field(obj, "hasNextPage")
	if err != nil {
		return {}, err
	}
	if cursor_v, has_cursor := json_field(obj, "nextCursor"); has_cursor && !json_is_null(cursor_v) {
		cursor, cerr := decode_event_id_value(cursor_v, allocator)
		if cerr != nil {
			return {}, cerr
		}
		out.next_cursor = cursor
	}
	success = true
	return out, nil
}
