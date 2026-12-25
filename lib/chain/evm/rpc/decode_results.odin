package evm_rpc

import "base:runtime"
import "core:strings"
import njson "onaz:encoding/njson"
import types "onaz:chain/evm/types"

// decode_to_error converts an internal decode error to the public union.
@(private, require_results)
decode_to_error :: #force_inline proc(err: Decode_Error) -> Error {
	if err == .None {
		return nil
	}
	return Decode_Error(err)
}

// decode_result_error returns Invalid_Json when raw is malformed anywhere, and err otherwise.
@(private, require_results)
decode_result_error :: proc(raw: string, err: Decode_Error) -> Error {
	if verr := validate_result_json(raw); verr != nil {
		return verr
	}
	return decode_to_error(err)
}

// decode_result_u64 borrows raw and returns a decoded quantity with no owned result storage.
@(require_results)
decode_result_u64 :: proc(raw: string, allocator: runtime.Allocator) -> (u64, Error) {
	if len(raw) > RPC_MAX_JSON_BYTES {
		return 0, Decode_Error.Overflow
	}
	p: Decode_Parser
	decode_parser_init(&p, raw, allocator, u32(RPC_MAX_JSON_DEPTH))
	defer delete(p.scratch)
	v, err := decode_read_u64(&p)
	if err == .None {
		err = decode_result_trailing(&p)
	}
	if err != .None {
		return 0, decode_result_error(raw, err)
	}
	return v, nil
}

@(private, require_results)
decode_result_trailing :: proc(p: ^Decode_Parser) -> Decode_Error {
	if err := njson.cursor_finish_trailing(&p.cursor); err.code != .None {
		return Decode_Error.Invalid_Json
	}
	return .None
}

@(require_results)
decode_result_u256 :: proc(raw: string, allocator: runtime.Allocator) -> (types.U256, Error) {
	if len(raw) > RPC_MAX_JSON_BYTES {
		return {}, Decode_Error.Overflow
	}
	p: Decode_Parser
	decode_parser_init(&p, raw, allocator, u32(RPC_MAX_JSON_DEPTH))
	defer delete(p.scratch)
	v, err := decode_read_u256(&p)
	if err == .None {
		err = decode_result_trailing(&p)
	}
	if err != .None {
		return {}, decode_result_error(raw, err)
	}
	return v, nil
}

@(require_results)
decode_result_hash :: proc(raw: string, allocator: runtime.Allocator) -> (types.Hash, Error) {
	if len(raw) > RPC_MAX_JSON_BYTES {
		return {}, Decode_Error.Overflow
	}
	p: Decode_Parser
	decode_parser_init(&p, raw, allocator, u32(RPC_MAX_JSON_DEPTH))
	defer delete(p.scratch)
	v, err := decode_read_hash(&p)
	if err == .None {
		err = decode_result_trailing(&p)
	}
	if err != .None {
		return {}, decode_result_error(raw, err)
	}
	return v, nil
}

@(private, require_results)
decode_result_bool :: proc(raw: string, allocator: runtime.Allocator) -> (bool, Error) {
	if len(raw) > RPC_MAX_JSON_BYTES {
		return false, Decode_Error.Overflow
	}
	p: Decode_Parser
	decode_parser_init(&p, raw, allocator, u32(RPC_MAX_JSON_DEPTH))
	defer delete(p.scratch)
	v, err := decode_read_bool(&p)
	if err == .None {
		err = decode_result_trailing(&p)
	}
	if err != .None {
		return false, decode_result_error(raw, err)
	}
	return v, nil
}

@(private, require_results)
decode_result_bytes :: proc(raw: string, allocator: runtime.Allocator) -> ([]u8, Error) {
	if len(raw) > RPC_MAX_JSON_BYTES {
		return nil, Decode_Error.Overflow
	}
	p: Decode_Parser
	decode_parser_init(&p, raw, allocator, u32(RPC_MAX_JSON_DEPTH))
	defer delete(p.scratch)
	data, err := decode_read_bytes(&p)
	if err == .None {
		err = decode_result_trailing(&p)
		if err != .None && len(data) > 0 {
			delete(data, allocator)
		}
	}
	if err != .None {
		return nil, decode_result_error(raw, err)
	}
	return data, nil
}

// decode_storage_from_string validates DATA hex and folds it into a U256
// without an intermediate byte allocation.
@(private, require_results)
decode_storage_from_string :: proc(s: string) -> (types.U256, Decode_Error) {
	if len(s) < 2 || s[0] != '0' || (s[1] != 'x' && s[1] != 'X') {
		return {}, Decode_Error.Invalid_Hex
	}
	hexpart := s[2:]
	if len(hexpart) % 2 != 0 {
		return {}, Decode_Error.Invalid_Hex
	}
	n := len(hexpart) / 2
	if n > 32 {
		for i in 0 ..< len(hexpart) {
			if _, ok := types.hex_nibble(hexpart[i]); !ok {
				return {}, Decode_Error.Invalid_Hex
			}
		}
		return {}, Decode_Error.Invalid_Quantity
	}
	if n == 0 {
		return {}, .None
	}
	buf: [32]u8
	off := 32 - n
	if _, herr := types.hex_decode_buf(hexpart, buf[off:]); herr != .None {
		return {}, Decode_Error.Invalid_Hex
	}
	u, uerr := types.u256_from_be_slice(buf[off:])
	if uerr != .None {
		return {}, Decode_Error.Invalid_Quantity
	}
	return u, .None
}

@(private, require_results)
decode_result_storage :: proc(raw: string, allocator: runtime.Allocator) -> (types.U256, Error) {
	if len(raw) > RPC_MAX_JSON_BYTES {
		return {}, Decode_Error.Overflow
	}
	p: Decode_Parser
	decode_parser_init(&p, raw, allocator, u32(RPC_MAX_JSON_DEPTH))
	defer delete(p.scratch)
	kind, kerr := decode_peek(&p)
	if kerr != .None {
		return {}, decode_result_error(raw, kerr)
	}
	if kind != .String {
		return {}, decode_result_error(raw, Decode_Error.Wrong_Type)
	}
	s, serr := decode_read_string(&p)
	if serr != .None {
		return {}, decode_result_error(raw, serr)
	}
	u, uerr := decode_storage_from_string(s)
	if uerr == .None {
		uerr = decode_result_trailing(&p)
	}
	if uerr != .None {
		return {}, decode_result_error(raw, uerr)
	}
	return u, nil
}

@(private, require_results)
decode_result_logs :: proc(raw: string, allocator: runtime.Allocator) -> ([]Log, Error) {
	if len(raw) > RPC_MAX_JSON_BYTES {
		return nil, Decode_Error.Overflow
	}
	p: Decode_Parser
	decode_parser_init(&p, raw, allocator, u32(RPC_MAX_JSON_DEPTH))
	defer delete(p.scratch)
	logs, err := decode_logs_value(&p)
	if err == .None {
		err = decode_result_trailing(&p)
	}
	if err != .None {
		if len(logs) > 0 {
			logs_destroy(&logs, allocator)
		}
		return nil, decode_result_error(raw, err)
	}
	return logs, nil
}

// decode_result_receipt borrows raw; a present Receipt owns logs released with receipt_destroy.
@(require_results)
decode_result_receipt :: proc(raw: string, allocator: runtime.Allocator) -> (Maybe(Receipt), Error) {
	if len(raw) > RPC_MAX_JSON_BYTES {
		return nil, Decode_Error.Overflow
	}
	p: Decode_Parser
	decode_parser_init(&p, raw, allocator, u32(RPC_MAX_JSON_DEPTH))
	defer delete(p.scratch)
	kind, kerr := decode_peek(&p)
	if kerr != .None {
		return nil, decode_result_error(raw, kerr)
	}
	if kind == .Null {
		err := decode_take_null(&p)
		if err == .None {
			err = decode_result_trailing(&p)
		}
		if err != .None {
			return nil, decode_result_error(raw, err)
		}
		return nil, nil
	}
	receipt, rerr := decode_receipt_value(&p)
	if rerr == .None {
		rerr = decode_result_trailing(&p)
	}
	if rerr != .None {
		receipt_destroy(&receipt, allocator)
		return nil, decode_result_error(raw, rerr)
	}
	return receipt, nil
}

@(private, require_results)
decode_result_transaction :: proc(raw: string, allocator: runtime.Allocator) -> (Maybe(Transaction_Info), Error) {
	if len(raw) > RPC_MAX_JSON_BYTES {
		return nil, Decode_Error.Overflow
	}
	p: Decode_Parser
	decode_parser_init(&p, raw, allocator, u32(RPC_MAX_JSON_DEPTH))
	defer delete(p.scratch)
	kind, kerr := decode_peek(&p)
	if kerr != .None {
		return nil, decode_result_error(raw, kerr)
	}
	if kind == .Null {
		err := decode_take_null(&p)
		if err == .None {
			err = decode_result_trailing(&p)
		}
		if err != .None {
			return nil, decode_result_error(raw, err)
		}
		return nil, nil
	}
	tx, terr := decode_transaction_value(&p)
	if terr == .None {
		terr = decode_result_trailing(&p)
	}
	if terr != .None {
		transaction_info_destroy(&tx, allocator)
		return nil, decode_result_error(raw, terr)
	}
	return tx, nil
}

@(private, require_results)
decode_result_block :: proc(raw: string, allocator: runtime.Allocator) -> (Maybe(Block_Header), Error) {
	if len(raw) > RPC_MAX_JSON_BYTES {
		return nil, Decode_Error.Overflow
	}
	p: Decode_Parser
	decode_parser_init(&p, raw, allocator, u32(RPC_MAX_JSON_DEPTH))
	defer delete(p.scratch)
	kind, kerr := decode_peek(&p)
	if kerr != .None {
		return nil, decode_result_error(raw, kerr)
	}
	if kind == .Null {
		err := decode_take_null(&p)
		if err == .None {
			err = decode_result_trailing(&p)
		}
		if err != .None {
			return nil, decode_result_error(raw, err)
		}
		return nil, nil
	}
	block, berr := decode_block_value(&p)
	if berr == .None {
		berr = decode_result_trailing(&p)
	}
	if berr != .None {
		block_header_destroy(&block, allocator)
		return nil, decode_result_error(raw, berr)
	}
	return block, nil
}

@(private, require_results)
decode_result_fee_history :: proc(
	raw: string,
	expected_block_count: u64,
	expected_reward_width: int,
	allocator: runtime.Allocator,
) -> (Fee_History, Error) {
	if len(raw) > RPC_MAX_JSON_BYTES {
		return {}, Decode_Error.Overflow
	}
	p: Decode_Parser
	decode_parser_init(&p, raw, allocator, u32(RPC_MAX_JSON_DEPTH))
	defer delete(p.scratch)
	result, err := decode_fee_history_value(
		&p, raw, expected_block_count, expected_reward_width,
	)
	if err == .None {
		err = decode_result_trailing(&p)
		if err != .None {
			fee_history_destroy(&result, allocator)
		}
	}
	if err != .None {
		return {}, decode_result_error(raw, err)
	}
	return result, nil
}

// decode_json_result_string decodes one JSON string result. Unescaped strings
// borrow raw; escaped strings return an owned value freed with allocator.
@(require_results)
decode_json_result_string :: proc(
	raw: string,
	allocator := context.allocator,
) -> (value: string, owned: bool, err: Decode_Error) {
	if len(raw) == 0 {
		return "", false, .Invalid_Json
	}
	text := raw
	if raw[0] != '"' {
		text = strings.trim_left(raw, " \t\r\n")
		if len(text) == 0 || text[0] != '"' {
			if validate_json_syntax(raw, njson.DEFAULT_MAX_DEPTH) != nil {
				return "", false, .Invalid_Json
			}
			return "", false, .Wrong_Type
		}
	}
	c := njson.cursor_init_string(text)
	scratch := [dynamic]u8{}
	scratch.allocator = allocator
	defer delete(scratch)
	s, escaped, serr := njson.cursor_read_string(&c, &scratch)
	if serr.code != .None {
		return "", false, decode_syntax_error(serr)
	}
	if terr := njson.cursor_finish_trailing(&c); terr.code != .None {
		return "", false, .Invalid_Json
	}
	if !escaped {
		return s, false, nil
	}
	cloned, aerr := strings.clone(s, allocator)
	if aerr != nil {
		return "", false, .Allocation_Failed
	}
	return cloned, true, nil
}
