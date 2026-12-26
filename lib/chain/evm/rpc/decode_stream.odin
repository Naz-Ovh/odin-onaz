package evm_rpc

import "base:runtime"
import njson "onaz:encoding/njson"
import types "onaz:chain/evm/types"

// Decode_Ctx carries the fee history parameters used by stream decoders.
@(private)
Decode_Ctx :: struct {
	block_count:  u64,
	reward_width: int,
}

@(private, require_results)
decode_value_u64 :: proc(p: ^Decode_Parser, _: ^Decode_Ctx) -> (u64, Decode_Error) {
	return decode_read_u64(p)
}

@(private, require_results)
decode_value_u256 :: proc(p: ^Decode_Parser, _: ^Decode_Ctx) -> (types.U256, Decode_Error) {
	return decode_read_u256(p)
}

@(private, require_results)
decode_value_hash :: proc(p: ^Decode_Parser, _: ^Decode_Ctx) -> (types.Hash, Decode_Error) {
	return decode_read_hash(p)
}

@(private, require_results)
decode_value_bool :: proc(p: ^Decode_Parser, _: ^Decode_Ctx) -> (bool, Decode_Error) {
	return decode_read_bool(p)
}

@(private, require_results)
decode_value_bytes :: proc(p: ^Decode_Parser, _: ^Decode_Ctx) -> ([]u8, Decode_Error) {
	return decode_read_bytes(p)
}

@(private, require_results)
decode_value_storage :: proc(p: ^Decode_Parser, _: ^Decode_Ctx) -> (types.U256, Decode_Error) {
	kind, kerr := decode_peek(p)
	if kerr != .None {
		return {}, kerr
	}
	if kind != .String {
		return {}, Decode_Error.Wrong_Type
	}
	s, serr := decode_read_string(p)
	if serr != .None {
		return {}, serr
	}
	return decode_storage_from_string(s)
}

@(private, require_results)
decode_value_logs :: proc(p: ^Decode_Parser, _: ^Decode_Ctx) -> ([]Log, Decode_Error) {
	return decode_logs_value(p)
}

@(private, require_results)
decode_value_receipt :: proc(p: ^Decode_Parser, _: ^Decode_Ctx) -> (Maybe(Receipt), Decode_Error) {
	kind, kerr := decode_peek(p)
	if kerr != .None {
		return nil, kerr
	}
	if kind == .Null {
		if err := decode_take_null(p); err != .None {
			return nil, err
		}
		return nil, nil
	}
	receipt, rerr := decode_receipt_value(p)
	if rerr != .None {
		return nil, rerr
	}
	return receipt, nil
}

@(private, require_results)
decode_value_transaction :: proc(p: ^Decode_Parser, _: ^Decode_Ctx) -> (Maybe(Transaction_Info), Decode_Error) {
	kind, kerr := decode_peek(p)
	if kerr != .None {
		return nil, kerr
	}
	if kind == .Null {
		if err := decode_take_null(p); err != .None {
			return nil, err
		}
		return nil, nil
	}
	tx, terr := decode_transaction_value(p)
	if terr != .None {
		return nil, terr
	}
	return tx, nil
}

@(private, require_results)
decode_value_block :: proc(p: ^Decode_Parser, _: ^Decode_Ctx) -> (Maybe(Block_Header), Decode_Error) {
	kind, kerr := decode_peek(p)
	if kerr != .None {
		return nil, kerr
	}
	if kind == .Null {
		if err := decode_take_null(p); err != .None {
			return nil, err
		}
		return nil, nil
	}
	block, berr := decode_block_value(p)
	if berr != .None {
		return nil, berr
	}
	return block, nil
}

@(private, require_results)
decode_value_fee_history :: proc(p: ^Decode_Parser, ctx: ^Decode_Ctx) -> (Fee_History, Decode_Error) {
	if ctx == nil {
		return {}, Decode_Error.Wrong_Type
	}
	return decode_fee_history_value(p, ctx.block_count, ctx.reward_width)
}

// decode_value_json_string_owned reads a JSON string result into new storage.
@(private, require_results)
decode_value_json_string_owned :: proc(p: ^Decode_Parser, _: ^Decode_Ctx) -> (string, Decode_Error) {
	kind, kerr := decode_peek(p)
	if kerr != .None {
		return "", kerr
	}
	if kind != .String {
		return "", Decode_Error.Wrong_Type
	}
	s, serr := njson.cursor_read_string_alloc(&p.cursor, p.allocator, true)
	if serr.code != .None {
		if serr.code == .No_Mem {
			return "", Decode_Error.Allocation_Failed
		}
		return "", Decode_Error.Invalid_Json
	}
	return s, .None
}

// decode_value_call_data decodes a JSON string result then its DATA bytes.
@(private, require_results)
decode_value_call_data :: proc(p: ^Decode_Parser, _: ^Decode_Ctx) -> ([]u8, Decode_Error) {
	kind, kerr := decode_peek(p)
	if kerr != .None {
		return nil, kerr
	}
	if kind != .String {
		return nil, Decode_Error.Wrong_Type
	}
	inner, _, serr := njson.cursor_read_string(&p.cursor, &p.scratch)
	if serr.code != .None {
		return nil, decode_syntax_error(serr)
	}
	return parse_data_bytes_decode(inner, p.allocator)
}

// decode_value_uor_fields decodes the non-null user operation receipt body.
@(private, require_results)
decode_value_uor_fields :: proc(p: ^Decode_Parser, out: ^User_Operation_Receipt) -> Decode_Error {
	return decode_object_fields(p, out, UOR_FIELDS[:])
}

// decode_stream_uor_value decodes a receipt result already positioned on null/object.
@(private, require_results)
decode_stream_uor_value :: proc(p: ^Decode_Parser) -> (Maybe(User_Operation_Receipt), Decode_Error) {
	p.cursor.depth = 0
	p.cursor.max_depth = u32(USER_OPERATION_RECEIPT_MAX_JSON_DEPTH)
	kind, kerr := decode_peek(p)
	if kerr != .None {
		return nil, kerr
	}
	if kind == .Null {
		if err := decode_take_null(p); err != .None {
			return nil, err
		}
		return nil, nil
	}
	if kind != .Object {
		return nil, Decode_Error.Wrong_Type
	}
	out: User_Operation_Receipt
	if err := decode_value_uor_fields(p, &out); err != .None {
		user_operation_receipt_destroy(&out, p.allocator)
		return nil, err
	}
	return out, nil
}

// decode_stream_user_operation_receipt validates and decodes from the stream.
@(private, require_results)
decode_stream_user_operation_receipt :: proc(
	p: ^Decode_Parser,
	_: ^Decode_Ctx,
) -> (Maybe(User_Operation_Receipt), Decode_Error) {
	scan := p.cursor
	scan.depth = 0
	scan.max_depth = u32(USER_OPERATION_RECEIPT_MAX_JSON_DEPTH)
	if verr := user_operation_receipt_validate_cursor(&scan, p.allocator); verr != .None {
		return nil, verr
	}
	return decode_stream_uor_value(p)
}

// decode_value_uobh_fields decodes the non-null user operation lookup body.
@(private, require_results)
decode_value_uobh_fields :: proc(p: ^Decode_Parser, out: ^User_Operation_By_Hash) -> Decode_Error {
	return decode_object_fields(p, out, UOBH_FIELDS[:])
}

// decode_stream_uobh_value decodes a lookup result already positioned on null/object.
@(private, require_results)
decode_stream_uobh_value :: proc(p: ^Decode_Parser, kind: njson.Kind) -> (Maybe(User_Operation_By_Hash), Decode_Error) {
	if kind == .Null {
		if err := decode_take_null(p); err != .None {
			return nil, err
		}
		return nil, nil
	}
	if kind != .Object {
		return nil, Decode_Error.Wrong_Type
	}
	p.cursor.depth = 0
	p.cursor.max_depth = u32(USER_OPERATION_BY_HASH_MAX_JSON_DEPTH)
	out: User_Operation_By_Hash
	if err := decode_value_uobh_fields(p, &out); err != .None {
		user_operation_by_hash_destroy(&out, p.allocator)
		return nil, err
	}
	return out, nil
}

// decode_stream_user_operation_by_hash scans duplicates then decodes the stream result.
@(private, require_results)
decode_stream_user_operation_by_hash :: proc(
	p: ^Decode_Parser,
	_: ^Decode_Ctx,
) -> (Maybe(User_Operation_By_Hash), Decode_Error) {
	scan := p.cursor
	scan.depth = 0
	scan.max_depth = u32(USER_OPERATION_BY_HASH_MAX_JSON_DEPTH)
	kind, kerr := njson.cursor_peek_kind(&scan)
	if kerr.code != .None {
		return nil, decode_syntax_error(kerr)
	}
	if serr := uobh_scan_value(&scan, p.allocator); serr != .None {
		return nil, serr
	}
	return decode_stream_uobh_value(p, kind)
}

// --- destroy callbacks for the one-pass client helper ---

@(private)
decode_destroy_logs :: proc(v: ^[]Log, allocator: runtime.Allocator) {
	logs_destroy(v, allocator)
}

@(private)
decode_destroy_bytes :: proc(v: ^[]u8, allocator: runtime.Allocator) {
	if len(v^) > 0 {
		delete(v^, allocator)
	}
	v^ = nil
}

@(private)
decode_destroy_string :: proc(v: ^string, allocator: runtime.Allocator) {
	if len(v^) > 0 {
		delete(v^, allocator)
	}
	v^ = ""
}

@(private)
decode_destroy_receipt :: proc(v: ^Maybe(Receipt), allocator: runtime.Allocator) {
	if r, ok := v.?; ok {
		rr := r
		receipt_destroy(&rr, allocator)
	}
	v^ = nil
}

@(private)
decode_destroy_transaction :: proc(v: ^Maybe(Transaction_Info), allocator: runtime.Allocator) {
	if tx, ok := v.?; ok {
		tt := tx
		transaction_info_destroy(&tt, allocator)
	}
	v^ = nil
}

@(private)
decode_destroy_block :: proc(v: ^Maybe(Block_Header), allocator: runtime.Allocator) {
	if b, ok := v.?; ok {
		bb := b
		block_header_destroy(&bb, allocator)
	}
	v^ = nil
}

@(private)
decode_destroy_fee_history :: proc(v: ^Fee_History, allocator: runtime.Allocator) {
	fee_history_destroy(v, allocator)
}

@(private)
decode_destroy_uor :: proc(v: ^Maybe(User_Operation_Receipt), allocator: runtime.Allocator) {
	if r, ok := v.?; ok {
		rr := r
		user_operation_receipt_destroy(&rr, allocator)
	}
	v^ = nil
}

@(private)
decode_destroy_uobh :: proc(v: ^Maybe(User_Operation_By_Hash), allocator: runtime.Allocator) {
	if r, ok := v.?; ok {
		rr := r
		user_operation_by_hash_destroy(&rr, allocator)
	}
	v^ = nil
}

@(private)
decode_destroy_u64 :: proc(_: ^u64, _: runtime.Allocator) {}

@(private)
decode_destroy_u256 :: proc(_: ^types.U256, _: runtime.Allocator) {}

@(private)
decode_destroy_hash :: proc(_: ^types.Hash, _: runtime.Allocator) {}

@(private)
decode_destroy_bool :: proc(_: ^bool, _: runtime.Allocator) {}
