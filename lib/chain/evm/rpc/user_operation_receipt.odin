package evm_rpc

import "base:runtime"
import json "core:encoding/json"
import njson "onaz:encoding/njson"
import types "onaz:chain/evm/types"

// USER_OPERATION_RECEIPT_MAX_JSON_BYTES bounds one untrusted receipt result.
// Longer inputs are rejected before JSON parsing; MAX_JSON_DEPTH bounds nesting.
USER_OPERATION_RECEIPT_MAX_JSON_BYTES :: 4 * 1024 * 1024
USER_OPERATION_RECEIPT_MAX_JSON_DEPTH :: 32

@(private)
UOR_SCAN_MAX_FIELDS :: 64

@(private)
UOR_SCAN_MAX_KEY_BYTES :: 4096

// User_Operation_Receipt is one decoded ERC-7769 eth_getUserOperationReceipt
// result. success describes the UserOperation; receipt is the enclosing bundle
// transaction and preserves its own status separately. reason and logs are
// owned by this value and duplicated independently from receipt.logs.
// Release everything with user_operation_receipt_destroy.
User_Operation_Receipt :: struct {
	user_op_hash:    types.Hash,
	entry_point:     types.Address,
	sender:          types.Address,
	nonce:           types.U256,
	paymaster:       Maybe(types.Address),
	actual_gas_cost: types.U256,
	actual_gas_used: types.U256,
	success:         bool,
	reason:          Maybe([]u8),
	logs:            []Log,
	receipt:         Receipt,
}

// user_operation_receipt_destroy releases reason, top-level logs and nested
// receipt logs with allocator, then clears the value. Does not infer finality.
// Safe on nil, zero and already-destroyed values.
user_operation_receipt_destroy :: proc(r: ^User_Operation_Receipt, allocator := context.allocator) {
	if r == nil {
		return
	}
	if reason, has_reason := r.reason.?; has_reason {
		delete(reason, allocator)
	}
	logs_destroy(&r.logs, allocator)
	receipt_destroy(&r.receipt, allocator)
	r^ = {}
}

@(private, require_results)
user_operation_receipt_opt_reason :: proc(
	obj: json.Object,
	allocator: runtime.Allocator,
) -> (Maybe([]u8), Error) {
	v, has := obj["reason"]
	if !has || json_is_null(v) {
		return nil, nil
	}
	s, ok := json_as_string_value(v)
	if !ok {
		return nil, Decode_Error.Wrong_Type
	}
	data, err := parse_data_bytes(s, allocator)
	if err != nil {
		return nil, err
	}
	return data, nil
}

@(private, require_results)
user_operation_receipt_scan_object :: proc(
	c: ^njson.Cursor,
	scan_receipt: bool,
	allocator: runtime.Allocator,
) -> Error {
	if err := njson.cursor_enter_object(c); err.code != .None {
		return Decode_Error.Invalid_Json
	}
	scratch := [dynamic]u8{}
	scratch.allocator = allocator
	defer delete(scratch)
	keys: [UOR_SCAN_MAX_FIELDS]string
	storage: [UOR_SCAN_MAX_KEY_BYTES]u8
	key_count := 0
	used := 0
	first := true
	for {
		key, has_more, ferr := njson.cursor_next_field(c, &first, &scratch)
		if ferr.code != .None {
			if ferr.code == .No_Mem {
				return Decode_Error.Allocation_Failed
			}
			return Decode_Error.Invalid_Json
		}
		if !has_more {
			break
		}
		for i in 0 ..< key_count {
			if keys[i] == key {
				return Decode_Error.Invalid_Json
			}
		}
		if key_count >= len(keys) || len(key) > len(storage) - used {
			return Decode_Error.Invalid_Json
		}
		copy(storage[used:used + len(key)], transmute([]u8)key)
		keys[key_count] = string(storage[used:used + len(key)])
		used += len(key)
		key_count += 1
		if scan_receipt && key == "receipt" {
			kind, kerr := njson.cursor_peek_kind(c)
			if kerr.code != .None {
				return Decode_Error.Invalid_Json
			}
			if kind == .Object {
				if nerr := user_operation_receipt_scan_object(c, false, allocator); nerr != nil {
					return nerr
				}
				continue
			}
		}
		if serr := njson.cursor_skip(c); serr.code != .None {
			if serr.code == .No_Mem {
				return Decode_Error.Allocation_Failed
			}
			return Decode_Error.Invalid_Json
		}
	}
	return nil
}

@(private, require_results)
user_operation_receipt_validate_json :: proc(raw: string, allocator: runtime.Allocator) -> Error {
	c := njson.cursor_init_string(raw, u32(USER_OPERATION_RECEIPT_MAX_JSON_DEPTH))
	kind, kerr := njson.cursor_peek_kind(&c)
	if kerr.code != .None {
		return Decode_Error.Invalid_Json
	}
	if kind == .Object {
		if err := user_operation_receipt_scan_object(&c, true, allocator); err != nil {
			return err
		}
	} else if serr := njson.cursor_skip(&c); serr.code != .None {
		return Decode_Error.Invalid_Json
	}
	if terr := njson.cursor_finish_trailing(&c); terr.code != .None {
		return Decode_Error.Invalid_Json
	}
	return nil
}

// decode_result_user_operation_receipt decodes one raw JSON result value.
// null remains pending and returns nil with no error. A present receipt must
// match expected_user_op_hash and expected_entry_point; optional sender/nonce
// expectations are enforced when present. Mismatches return Wrong_Type.
// The input is parsed once through shared receipt/log helpers; partial
// allocations are released on every failure. The caller owns the result and
// must call user_operation_receipt_destroy with the same allocator.
@(require_results)
decode_result_user_operation_receipt :: proc(
	raw: string,
	expected_user_op_hash: types.Hash,
	expected_entry_point: types.Address,
	expected_sender: Maybe(types.Address) = nil,
	expected_nonce: Maybe(types.U256) = nil,
	allocator := context.allocator,
) -> (Maybe(User_Operation_Receipt), Error) {
	if len(raw) > USER_OPERATION_RECEIPT_MAX_JSON_BYTES {
		return nil, Decode_Error.Overflow
	}
	if jerr := user_operation_receipt_validate_json(raw, allocator); jerr != nil {
		return nil, jerr
	}
	root, perr := parse_result_json(raw, allocator)
	if perr != nil {
		return nil, perr
	}
	defer json.destroy_value(root, allocator)
	if json_is_null(root) {
		return nil, nil
	}
	obj, ok := json_as_object(root)
	if !ok {
		return nil, Decode_Error.Wrong_Type
	}
	out: User_Operation_Receipt
	err: Error
	out.user_op_hash, err = decode_required_hash(obj, "userOpHash")
	if err != nil {
		return nil, err
	}
	out.entry_point, err = decode_required_address(obj, "entryPoint")
	if err != nil {
		return nil, err
	}
	out.sender, err = decode_required_address(obj, "sender")
	if err != nil {
		return nil, err
	}
	out.nonce, err = decode_required_u256(obj, "nonce")
	if err != nil {
		return nil, err
	}
	if out.user_op_hash != expected_user_op_hash || out.entry_point != expected_entry_point {
		return nil, Decode_Error.Wrong_Type
	}
	if sender, has_sender := expected_sender.?; has_sender && out.sender != sender {
		return nil, Decode_Error.Wrong_Type
	}
	if nonce, has_nonce := expected_nonce.?; has_nonce && !types.u256_eq(out.nonce, nonce) {
		return nil, Decode_Error.Wrong_Type
	}
	out.paymaster, err = decode_opt_address_field(obj, "paymaster")
	if err != nil {
		return nil, err
	}
	out.actual_gas_cost, err = decode_required_u256(obj, "actualGasCost")
	if err != nil {
		return nil, err
	}
	out.actual_gas_used, err = decode_required_u256(obj, "actualGasUsed")
	if err != nil {
		return nil, err
	}
	success_v, has_success := obj["success"]
	if !has_success {
		return nil, Decode_Error.Missing_Field
	}
	out.success, err = decode_bool_json(success_v)
	if err != nil {
		return nil, err
	}
	out.reason, err = user_operation_receipt_opt_reason(obj, allocator)
	if err != nil {
		return nil, err
	}
	logs_v, has_logs := obj["logs"]
	if !has_logs {
		user_operation_receipt_destroy(&out, allocator)
		return nil, Decode_Error.Missing_Field
	}
	out.logs, err = decode_logs_array(logs_v, allocator)
	if err != nil {
		user_operation_receipt_destroy(&out, allocator)
		return nil, err
	}
	receipt_v, has_receipt := obj["receipt"]
	if !has_receipt {
		user_operation_receipt_destroy(&out, allocator)
		return nil, Decode_Error.Missing_Field
	}
	out.receipt, err = decode_receipt_value(receipt_v, allocator)
	if err != nil {
		user_operation_receipt_destroy(&out, allocator)
		return nil, err
	}
	return out, nil
}
