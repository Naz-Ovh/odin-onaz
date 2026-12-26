package evm_rpc

import "base:runtime"
import types "onaz:chain/evm/types"
import "onaz:net/jsonrpc"

// --- Strict Ethereum JSON value parsing ---

// parse_quantity_u256 parses an Ethereum JSON-RPC QUANTITY into a U256.
// A bare prefix ("0x"), leading zeros ("0x01") and non-hex are rejected;
// "0x0" is valid.
@(private, require_results)
parse_quantity_u256_decode :: proc(s: string) -> (types.U256, Decode_Error) {
	if len(s) < 3 || s[0] != '0' || (s[1] != 'x' && s[1] != 'X') {
		return {}, Decode_Error.Invalid_Quantity
	}
	t := s[2:]
	if len(t) > 1 && t[0] == '0' {
		return {}, Decode_Error.Invalid_Quantity
	}
	// Only longer input can overflow: report a bad digit before the overflow.
	if len(t) > 64 {
		for i in 0 ..< len(t) {
			if _, ok := types.hex_nibble(t[i]); !ok {
				return {}, Decode_Error.Invalid_Quantity
			}
		}
	}
	v, err := types.u256_from_quantity_hex(s)
	if err == .Overflow {
		return {}, Decode_Error.Overflow
	}
	if err != .None {
		return {}, Decode_Error.Invalid_Quantity
	}
	return v, .None
}

@(require_results)
parse_quantity_u256 :: proc(s: string) -> (types.U256, Error) {
	v, err := parse_quantity_u256_decode(s)
	return v, decode_to_error(err)
}

// parse_quantity_u64 parses an Ethereum QUANTITY into a u64, rejecting
// values above u64 max with Decode_Error.Overflow.
@(private, require_results)
parse_quantity_u64_decode :: proc(s: string) -> (u64, Decode_Error) {
	v, err := parse_quantity_u256_decode(s)
	if err != .None {
		return 0, err
	}
	out, terr := types.u256_to_u64(v)
	if terr != .None {
		return 0, Decode_Error.Overflow
	}
	return out, .None
}

@(require_results)
parse_quantity_u64 :: proc(s: string) -> (u64, Error) {
	v, err := parse_quantity_u64_decode(s)
	return v, decode_to_error(err)
}

// parse_data_bytes parses an Ethereum DATA string (mandatory 0x prefix,
// an even number of hex digits) into a fresh caller-owned byte slice.
@(require_results)
parse_data_bytes_decode :: proc(s: string, allocator: runtime.Allocator) -> ([]u8, Decode_Error) {
	if len(s) < 2 || s[0] != '0' || (s[1] != 'x' && s[1] != 'X') {
		return nil, Decode_Error.Invalid_Hex
	}
	hexpart := s[2:]
	if len(hexpart) % 2 != 0 {
		return nil, Decode_Error.Invalid_Hex
	}
	if len(hexpart) == 0 {
		return nil, nil
	}
	out, aerr := make([]u8, len(hexpart) / 2, allocator)
	if aerr != nil {
		return nil, Decode_Error.Allocation_Failed
	}
	if _, herr := types.hex_decode_buf(hexpart, out); herr != .None {
		delete(out, allocator)
		return nil, Decode_Error.Invalid_Hex
	}
	return out, nil
}

@(require_results)
parse_data_bytes :: proc(s: string, allocator := context.allocator) -> ([]u8, Error) {
	out, err := parse_data_bytes_decode(s, allocator)
	return out, decode_to_error(err)
}

// parse_data_address parses a 20-byte address DATA string.
@(require_results)
parse_data_address :: proc(s: string) -> (types.Address, Error) {
	if len(s) != 42 || s[0] != '0' || (s[1] != 'x' && s[1] != 'X') {
		return {}, Decode_Error.Invalid_Address
	}
	addr: types.Address
	if _, err := types.hex_decode_buf(s[2:], addr[:]); err != .None {
		return {}, Decode_Error.Invalid_Address
	}
	return addr, nil
}

// parse_data_hash parses a 32-byte hash DATA string.
@(require_results)
parse_data_hash :: proc(s: string) -> (types.Hash, Error) {
	if len(s) != 66 || s[0] != '0' || (s[1] != 'x' && s[1] != 'X') {
		return {}, Decode_Error.Invalid_Hash
	}
	h: types.Hash
	if _, err := types.hex_decode_buf(s[2:], h[:]); err != .None {
		return {}, Decode_Error.Invalid_Hash
	}
	return h, nil
}

// The generic scanner and envelope types are implemented by net/jsonrpc.
json_as_string_value :: jsonrpc.json_as_string_value
skip_ws :: jsonrpc.skip_ws
scan_value :: jsonrpc.scan_value
find_field_span :: jsonrpc.find_field_span
validate_whole_json :: jsonrpc.validate_whole_json
parse_u64_raw :: jsonrpc.parse_u64_raw
batch_response_find :: jsonrpc.batch_response_find
batch_responses_destroy :: jsonrpc.batch_responses_destroy

@(private, require_results)
generic_decode_error :: proc(err: jsonrpc.Decode_Error) -> Decode_Error {
	switch err {
	case .None: return .None
	case .Invalid_Json: return .Invalid_Json
	case .Invalid_Envelope: return .Invalid_Envelope
	case .Missing_Result: return .Missing_Result
	case .Missing_Error: return .Missing_Error
	case .Invalid_Id: return .Invalid_Id
	case .Overflow: return .Overflow
	case .Missing_Field: return .Missing_Field
	case .Wrong_Type: return .Wrong_Type
	case .Allocation_Failed: return .Allocation_Failed
	}
	return .Invalid_Json
}

@(private, require_results)
generic_error :: proc(err: jsonrpc.Error) -> Error {
	switch e in err {
	case nil: return nil
	case jsonrpc.Decode_Error: return generic_decode_error(e)
	case Transport_Error: return e
	case Rpc_Error: return e
	case jsonrpc.Opaque_Error:
		if e.code >= int(Decode_Error.Invalid_Quantity) && e.code <= int(Decode_Error.Invalid_Hash) {
			return Decode_Error(e.code)
		}
		return Decode_Error.Wrong_Type
	}
	return nil
}

@(private, require_results)
clone_string_alloc :: proc(s: string, allocator: runtime.Allocator) -> (string, Decode_Error) {
	v, err := jsonrpc.clone_string_alloc(s, allocator)
	return v, generic_decode_error(err)
}

@(private, require_results)
decode_json_string_value :: proc(s: string, allocator: runtime.Allocator) -> (string, Decode_Error) {
	v, err := jsonrpc.decode_json_string_value(s, allocator)
	return v, generic_decode_error(err)
}

@(require_results)
parse_response :: proc(data: string, allocator := context.allocator) -> (Rpc_Response, Error) {
	v, err := jsonrpc.parse_response(data, allocator)
	return v, generic_error(err)
}

@(require_results)
parse_batch_responses :: proc(data: string, allocator := context.allocator) -> ([]Rpc_Response, Error) {
	v, err := jsonrpc.parse_batch_responses(data, allocator)
	return v, generic_error(err)
}
