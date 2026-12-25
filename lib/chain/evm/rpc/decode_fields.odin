package evm_rpc

import njson "onaz:encoding/njson"
import types "onaz:chain/evm/types"

// Decode_Field_Kind selects the reader used by the shared object field loop.
@(private)
Decode_Field_Kind :: enum u8 {
	Address,
	Hash,
	U64,
	U256,
	Bool,
	Bytes,
	F64,
	Opt_Address,
	Opt_Hash,
	Opt_U64,
	Opt_U256,
	Opt_Bytes,
	Topics,
	Logs,
	Block_Transactions,
	Receipt,
	Raw_Object,
}

// Decode_Field maps one decoded JSON key to a struct field and requirement.
@(private)
Decode_Field :: struct {
	key:      string,
	offset:   u16,
	kind:     Decode_Field_Kind,
	required: bool,
}

// decode_field_optional reads one nullable Maybe field, consuming null.
@(private, require_results)
decode_field_optional :: #force_inline proc(p: ^Decode_Parser, dst: rawptr, kind: Decode_Field_Kind) -> Decode_Error {
	json_kind, kerr := decode_peek(p)
	if kerr != .None {
		return kerr
	}
	if json_kind == .Null {
		return decode_take_null(p)
	}
	switch kind {
	case .Opt_Address:
		v, err := decode_read_address_kind(p, json_kind)
		if err != .None {
			return err
		}
		(^Maybe(types.Address))(dst)^ = v
	case .Opt_Hash:
		v, err := decode_read_hash_kind(p, json_kind)
		if err != .None {
			return err
		}
		(^Maybe(types.Hash))(dst)^ = v
	case .Opt_U64:
		v, err := decode_read_u64_kind(p, json_kind)
		if err != .None {
			return err
		}
		(^Maybe(u64))(dst)^ = v
	case .Opt_U256:
		v, err := decode_read_u256_kind(p, json_kind)
		if err != .None {
			return err
		}
		(^Maybe(types.U256))(dst)^ = v
	case .Opt_Bytes:
		v, err := decode_read_bytes_kind(p, json_kind)
		if err != .None {
			return err
		}
		(^Maybe([]u8))(dst)^ = v
	case .Address, .Hash, .U64, .U256, .Bool, .Bytes, .F64, .Topics,
		.Logs, .Block_Transactions, .Receipt, .Raw_Object:
		return Decode_Error.Wrong_Type
	}
	return nil
}

// decode_field_nested reads the containers that own nested decoded values.
@(private, require_results)
decode_field_nested :: #force_inline proc(
	p: ^Decode_Parser,
	out: rawptr,
	dst: rawptr,
	kind: Decode_Field_Kind,
) -> Decode_Error {
	switch kind {
	case .Topics:
		topics, err := decode_topics_value(p)
		if err != .None {
			return err
		}
		(^[]types.Hash)(dst)^ = topics
	case .Logs:
		logs, err := decode_logs_value(p)
		if err != .None {
			return err
		}
		(^[]Log)(dst)^ = logs
	case .Block_Transactions:
		err := decode_block_transactions_field(p, (^Block_Header)(out))
		if err != .None {
			return err
		}
	case .Receipt:
		receipt, err := decode_receipt_value(p)
		if err != .None {
			return err
		}
		(^Receipt)(dst)^ = receipt
	case .Raw_Object:
		kind_json, kerr := decode_peek(p)
		if kerr != .None {
			return kerr
		}
		if kind_json != .Object {
			return Decode_Error.Wrong_Type
		}
		raw, rerr := njson.cursor_read_raw(&p.cursor)
		if rerr.code != .None {
			return decode_syntax_error(rerr)
		}
		buf, aerr := make([]u8, len(raw), p.allocator)
		if aerr != nil {
			return Decode_Error.Allocation_Failed
		}
		copy(buf, raw)
		(^string)(dst)^ = string(buf)
	case .Address, .Hash, .U64, .U256, .Bool, .Bytes, .F64,
		.Opt_Address, .Opt_Hash, .Opt_U64, .Opt_U256, .Opt_Bytes:
		return Decode_Error.Wrong_Type
	}
	return nil
}

// decode_field_scalar reads one required typed scalar into its target field.
@(private, require_results)
decode_field_scalar :: #force_inline proc(p: ^Decode_Parser, dst: rawptr, kind: Decode_Field_Kind) -> Decode_Error {
	switch kind {
	case .Address:
		v, err := decode_read_address(p)
		if err != .None {
			return err
		}
		(^types.Address)(dst)^ = v
	case .Hash:
		v, err := decode_read_hash(p)
		if err != .None {
			return err
		}
		(^types.Hash)(dst)^ = v
	case .U64:
		v, err := decode_read_u64(p)
		if err != .None {
			return err
		}
		(^u64)(dst)^ = v
	case .U256:
		v, err := decode_read_u256(p)
		if err != .None {
			return err
		}
		(^types.U256)(dst)^ = v
	case .Bool:
		v, err := decode_read_bool(p)
		if err != .None {
			return err
		}
		(^bool)(dst)^ = v
	case .Bytes:
		v, err := decode_read_bytes(p)
		if err != .None {
			return err
		}
		(^[]u8)(dst)^ = v
	case .F64:
		v, err := decode_read_f64(p)
		if err != .None {
			return err
		}
		(^f64)(dst)^ = v
	case .Opt_Address, .Opt_Hash, .Opt_U64, .Opt_U256, .Opt_Bytes:
		return decode_field_optional(p, dst, kind)
	case .Topics, .Logs, .Block_Transactions, .Receipt, .Raw_Object:
		return Decode_Error.Wrong_Type
	}
	return nil
}
