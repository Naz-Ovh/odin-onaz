package client

import njson "onaz:encoding/njson"
import rpc "onaz:chain/evm/rpc"
import types "onaz:chain/evm/types"

// Strict ERC-7769 eth_estimateUserOperationGas result decoding and explicit
// AA94 verification. Known result fields are canonical QUANTITY strings; raw
// size, JSON depth and total field count are bounded. Duplicate known fields
// are rejected, while unknown extension fields (such as real bundler postOp
// gas or legacy verificationGas values) are skipped after syntax/depth checks.
// ERC-7769 notes paymasterPostOpGasLimit cannot be reliably estimated, so the
// decoder never requires it and AA94 application never invents or overwrites
// the base operation's existing paymasterPostOpGasLimit. AA94 execution limits
// are checked explicitly through user_operation_check_aa94.

BUNDLER_ESTIMATE_USER_OPERATION_GAS_METHOD :: "eth_estimateUserOperationGas"
BUNDLER_GAS_MAX_RESULT_BYTES :: 16 * 1024
BUNDLER_GAS_MAX_JSON_DEPTH :: 8
BUNDLER_GAS_MAX_FIELDS :: 64

Bundler_Gas_Error :: enum {
	None,
	Null_Operation,
	Invalid_Size,
	Invalid_Json,
	Wrong_Type,
	Duplicate_Field,
	Missing_Field,
	Unexpected_Field,
	Invalid_Quantity,
	Overflow,
	Alloc_Failed,
}

Bundler_Gas_Estimate :: struct {
	pre_verification_gas:             types.U256,
	verification_gas_limit:           types.U256,
	call_gas_limit:                   types.U256,
	paymaster_verification_gas_limit: Maybe(types.U256),
}

@(private)
BUNDLER_GAS_FIELD_PRE :: u8(1 << 0)
@(private)
BUNDLER_GAS_FIELD_VERIFICATION :: u8(1 << 1)
@(private)
BUNDLER_GAS_FIELD_CALL :: u8(1 << 2)
@(private)
BUNDLER_GAS_FIELD_PAYMASTER_VERIFICATION :: u8(1 << 3)

@(private, require_results)
bundler_gas_depth_ok :: proc(raw: string, limit: int) -> bool {
	depth := 0
	in_string := false
	escaped := false
	for i in 0 ..< len(raw) {
		c := raw[i]
		if in_string {
			if escaped {
				escaped = false
			} else if c == '\\' {
				escaped = true
			} else if c == '"' {
				in_string = false
			}
			continue
		}
		switch c {
		case '"':
			in_string = true
		case '{', '[':
			depth += 1
			if depth > limit {
				return false
			}
		case '}', ']':
			if depth > 0 {
				depth -= 1
			}
		}
	}
	return true
}

@(private, require_results)
bundler_gas_read_quantity :: proc(
	cursor: ^njson.Cursor,
	scratch: ^[dynamic]u8,
) -> (types.U256, Bundler_Gas_Error) {
	kind, kerr := njson.cursor_peek_kind(cursor)
	if kerr.code != .None {
		return {}, .Invalid_Json
	}
	if kind != .String {
		return {}, .Wrong_Type
	}
	value, _, serr := njson.cursor_read_string(cursor, scratch)
	if serr.code != .None {
		if serr.code == .No_Mem {
			return {}, .Alloc_Failed
		}
		return {}, .Invalid_Json
	}
	v, qerr := rpc.parse_quantity_u256(value)
	if qerr != nil {
		if de, ok := qerr.(rpc.Decode_Error); ok && de == .Overflow {
			return {}, .Overflow
		}
		return {}, .Invalid_Quantity
	}
	return v, .None
}

@(private, require_results)
bundler_gas_skip_unknown :: proc(cursor: ^njson.Cursor) -> Bundler_Gas_Error {
	if skip_err := njson.cursor_skip(cursor); skip_err.code != .None {
		if skip_err.code == .No_Mem {
			return .Alloc_Failed
		}
		return .Invalid_Json
	}
	return .None
}

// bundler_estimate_user_operation_gas_result strictly decodes an ERC-7769
// eth_estimateUserOperationGas result object. has_paymaster selects whether
// paymasterVerificationGasLimit is required or forbidden. Unknown extension
// fields are skipped via njson.cursor_skip; known fields stay canonical and
// duplicate-free. paymasterPostOpGasLimit is ignored as an extension and is
// never decoded, required, defaulted or invented.
@(require_results)
bundler_estimate_user_operation_gas_result :: proc(
	raw: string,
	has_paymaster: bool,
	allocator := context.allocator,
) -> (Bundler_Gas_Estimate, Bundler_Gas_Error) {
	if len(raw) == 0 || len(raw) > BUNDLER_GAS_MAX_RESULT_BYTES {
		return {}, .Invalid_Size
	}
	if !bundler_gas_depth_ok(raw, BUNDLER_GAS_MAX_JSON_DEPTH) {
		return {}, .Invalid_Json
	}
	cursor := njson.cursor_init_string(raw, u32(BUNDLER_GAS_MAX_JSON_DEPTH))
	kind, kerr := njson.cursor_peek_kind(&cursor)
	if kerr.code != .None {
		return {}, .Invalid_Json
	}
	if kind != .Object {
		return {}, .Wrong_Type
	}
	if oerr := njson.cursor_enter_object(&cursor); oerr.code != .None {
		return {}, .Invalid_Json
	}
	scratch := [dynamic]u8{}
	scratch.allocator = allocator
	defer delete(scratch)
	estimate: Bundler_Gas_Estimate
	seen: u8
	field_count := 0
	first := true
	for {
		key, has_more, ferr := njson.cursor_next_field(&cursor, &first, &scratch)
		if ferr.code != .None {
			if ferr.code == .No_Mem {
				return {}, .Alloc_Failed
			}
			return {}, .Invalid_Json
		}
		if !has_more {
			break
		}
		field_count += 1
		if field_count > BUNDLER_GAS_MAX_FIELDS {
			return {}, .Invalid_Size
		}
		field: u8
		switch key {
		case "preVerificationGas":
			field = BUNDLER_GAS_FIELD_PRE
		case "verificationGasLimit":
			field = BUNDLER_GAS_FIELD_VERIFICATION
		case "callGasLimit":
			field = BUNDLER_GAS_FIELD_CALL
		case "paymasterVerificationGasLimit":
			field = BUNDLER_GAS_FIELD_PAYMASTER_VERIFICATION
		case:
			if skip_err := bundler_gas_skip_unknown(&cursor); skip_err != .None {
				return {}, skip_err
			}
			continue
		}
		if seen & field != 0 {
			return {}, .Duplicate_Field
		}
		seen |= field
		value, verr := bundler_gas_read_quantity(&cursor, &scratch)
		if verr != .None {
			return {}, verr
		}
		switch field {
		case BUNDLER_GAS_FIELD_PRE:
			estimate.pre_verification_gas = value
		case BUNDLER_GAS_FIELD_VERIFICATION:
			estimate.verification_gas_limit = value
		case BUNDLER_GAS_FIELD_CALL:
			estimate.call_gas_limit = value
		case BUNDLER_GAS_FIELD_PAYMASTER_VERIFICATION:
			estimate.paymaster_verification_gas_limit = value
		}
	}
	if terr := njson.cursor_finish_trailing(&cursor); terr.code != .None {
		return {}, .Invalid_Json
	}
	required := BUNDLER_GAS_FIELD_PRE | BUNDLER_GAS_FIELD_VERIFICATION | BUNDLER_GAS_FIELD_CALL
	if seen & required != required {
		return {}, .Missing_Field
	}
	if has_paymaster {
		if seen & BUNDLER_GAS_FIELD_PAYMASTER_VERIFICATION == 0 {
			return {}, .Missing_Field
		}
	} else if seen & BUNDLER_GAS_FIELD_PAYMASTER_VERIFICATION != 0 {
		return {}, .Unexpected_Field
	}
	return estimate, .None
}

// bundler_estimate_user_operation_gas_for_operation derives paymaster
// requirements from op.paymaster; nil op returns Null_Operation.
@(require_results)
bundler_estimate_user_operation_gas_for_operation :: proc(
	op: ^User_Operation,
	raw: string,
	allocator := context.allocator,
) -> (Bundler_Gas_Estimate, Bundler_Gas_Error) {
	if op == nil {
		return {}, .Null_Operation
	}
	_, has_paymaster := op.paymaster.?
	return bundler_estimate_user_operation_gas_result(raw, has_paymaster, allocator)
}

// bundler_gas_apply_aa94 applies a decoded estimate to a copy of op, then
// verifies the result through committed user_operation_check_aa94. It never
// invents paymasterPostOpGasLimit: op's existing postOp value is preserved.
// A missing or unexpected paymaster verification field returns Invalid_Paymaster.
@(require_results)
bundler_gas_apply_aa94 :: proc(
	op: ^User_Operation,
	estimate: Bundler_Gas_Estimate,
) -> (User_Operation, User_Operation_Error) {
	if op == nil {
		return {}, .Null_Operation
	}
	candidate := op^
	candidate.pre_verification_gas = estimate.pre_verification_gas
	candidate.verification_gas_limit = estimate.verification_gas_limit
	candidate.call_gas_limit = estimate.call_gas_limit
	pm_verification, has_pm_verification := estimate.paymaster_verification_gas_limit.?
	_, has_paymaster := candidate.paymaster.?
	if has_paymaster {
		if !has_pm_verification {
			return {}, .Invalid_Paymaster
		}
		candidate.paymaster_verification_gas_limit = pm_verification
	} else if has_pm_verification {
		return {}, .Invalid_Paymaster
	}
	if err := user_operation_check_aa94(&candidate); err != .None {
		return {}, err
	}
	return candidate, .None
}

// bundler_gas_check_aa94 explicitly verifies an estimate against committed
// EntryPoint AA94 rules and the base operation without mutating the caller's op.
@(require_results)
bundler_gas_check_aa94 :: proc(
	op: ^User_Operation,
	estimate: Bundler_Gas_Estimate,
) -> User_Operation_Error {
	_, err := bundler_gas_apply_aa94(op, estimate)
	return err
}
