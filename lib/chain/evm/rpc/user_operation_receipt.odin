package evm_rpc

import "base:runtime"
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

@(private, rodata)
UOR_FIELDS := [?]Decode_Field{
	{key = "userOpHash", offset = u16(offset_of(User_Operation_Receipt, user_op_hash)), kind = .Hash, required = true},
	{key = "entryPoint", offset = u16(offset_of(User_Operation_Receipt, entry_point)), kind = .Address, required = true},
	{key = "sender", offset = u16(offset_of(User_Operation_Receipt, sender)), kind = .Address, required = true},
	{key = "nonce", offset = u16(offset_of(User_Operation_Receipt, nonce)), kind = .U256, required = true},
	{key = "paymaster", offset = u16(offset_of(User_Operation_Receipt, paymaster)), kind = .Opt_Address},
	{key = "actualGasCost", offset = u16(offset_of(User_Operation_Receipt, actual_gas_cost)), kind = .U256, required = true},
	{key = "actualGasUsed", offset = u16(offset_of(User_Operation_Receipt, actual_gas_used)), kind = .U256, required = true},
	{key = "success", offset = u16(offset_of(User_Operation_Receipt, success)), kind = .Bool, required = true},
	{key = "reason", offset = u16(offset_of(User_Operation_Receipt, reason)), kind = .Opt_Bytes},
	{key = "logs", offset = u16(offset_of(User_Operation_Receipt, logs)), kind = .Logs, required = true},
	{key = "receipt", offset = u16(offset_of(User_Operation_Receipt, receipt)), kind = .Receipt, required = true},
}
#assert(len(UOR_FIELDS) <= 64)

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
	p: Decode_Parser
	decode_parser_init(&p, raw, allocator, u32(USER_OPERATION_RECEIPT_MAX_JSON_DEPTH))
	defer delete(p.scratch)
	kind, kerr := decode_peek(&p)
	if kerr != nil {
		return nil, kerr
	}
	if kind == .Null {
		if err := decode_take_null(&p); err != nil {
			return nil, err
		}
		if err := decode_result_trailing(&p); err != nil {
			return nil, err
		}
		return nil, nil
	}
	if kind != .Object {
		return nil, Decode_Error.Wrong_Type
	}
	out: User_Operation_Receipt
	err := decode_object_fields(&p, &out, UOR_FIELDS[:])
	if err == nil {
		err = decode_result_trailing(&p)
	}
	if err != nil {
		user_operation_receipt_destroy(&out, allocator)
		return nil, err
	}
	if out.user_op_hash != expected_user_op_hash || out.entry_point != expected_entry_point {
		user_operation_receipt_destroy(&out, allocator)
		return nil, Decode_Error.Wrong_Type
	}
	if sender, has_sender := expected_sender.?; has_sender && out.sender != sender {
		user_operation_receipt_destroy(&out, allocator)
		return nil, Decode_Error.Wrong_Type
	}
	if nonce, has_nonce := expected_nonce.?; has_nonce && !types.u256_eq(out.nonce, nonce) {
		user_operation_receipt_destroy(&out, allocator)
		return nil, Decode_Error.Wrong_Type
	}
	return out, nil
}
