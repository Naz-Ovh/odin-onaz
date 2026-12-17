package sol_rpc

import "base:runtime"
import "core:encoding/base64"
import "core:io"
import "core:strconv"
import core "onaz:chain/solana/core"
import "onaz:net/jsonrpc"

// parse_base64_bytes decodes standard padded RFC 4648 Base64 into owned bytes.
@(require_results)
parse_base64_bytes :: proc(s: string, allocator := context.allocator) -> ([]u8, Error) {
	decoded, err := base64.decode(s, base64.DEC_TABLE, allocator, {.Strict})
	if err != nil {
		switch e in err {
		case nil:
			return decoded, nil
		case runtime.Allocator_Error:
			_ = e
			return nil, Decode_Error.Allocation_Failed
		case io.Error:
			_ = e
			return nil, Decode_Error.Invalid_Base64
		case base64.Decode_Error:
			_ = e
			return nil, Decode_Error.Invalid_Base64
		}
	}
	return decoded, nil
}

// parse_pubkey parses a Base58 Solana public key.
@(require_results)
parse_pubkey :: proc(s: string) -> (core.Pubkey, Error) {
	p, err := core.pubkey_from_base58(s)
	if err != .None {
		return {}, Decode_Error.Invalid_Pubkey
	}
	return p, nil
}

// parse_signature parses a Base58 Solana signature.
@(require_results)
parse_signature :: proc(s: string) -> (core.Signature, Error) {
	sig, err := core.signature_from_base58(s)
	if err != .None {
		return {}, Decode_Error.Invalid_Signature
	}
	return sig, nil
}

// parse_hash parses a Base58 32-byte Solana hash (for example a blockhash).
@(require_results)
parse_hash :: proc(s: string) -> (core.Hash, Error) {
	h, err := core.hash_from_base58(s)
	if err != .None {
		return {}, Decode_Error.Invalid_Hash
	}
	return h, nil
}

// parse_commitment parses a Solana commitment string.
@(require_results)
parse_commitment :: proc(s: string) -> (Commitment, Error) {
	switch s {
	case "processed":
		return .Processed, nil
	case "confirmed":
		return .Confirmed, nil
	case "finalized":
		return .Finalized, nil
	}
	return .Processed, Decode_Error.Invalid_Commitment
}

@(private, require_results)
parse_decimal_u64 :: proc(s: string) -> (u64, Error) {
	if len(s) == 0 {
		return 0, Decode_Error.Wrong_Type
	}
	for i in 0 ..< len(s) {
		if s[i] < '0' || s[i] > '9' {
			return 0, Decode_Error.Wrong_Type
		}
	}
	v, ok := strconv.parse_u64(s, 10)
	if !ok {
		return 0, Decode_Error.Overflow
	}
	return v, nil
}

// The generic scanner and envelope helpers are implemented by net/jsonrpc.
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
	case .None:
		return .None
	case .Invalid_Json:
		return .Invalid_Json
	case .Invalid_Envelope:
		return .Invalid_Envelope
	case .Missing_Result:
		return .Missing_Result
	case .Missing_Error:
		return .Missing_Error
	case .Invalid_Id:
		return .Invalid_Id
	case .Overflow:
		return .Overflow
	case .Missing_Field:
		return .Missing_Field
	case .Wrong_Type:
		return .Wrong_Type
	case .Allocation_Failed:
		return .Allocation_Failed
	}
	return .Invalid_Json
}

@(private, require_results)
generic_error :: proc(err: jsonrpc.Error) -> Error {
	switch e in err {
	case nil:
		return nil
	case jsonrpc.Decode_Error:
		return generic_decode_error(e)
	case jsonrpc.Transport_Error:
		return Transport_Error(e)
	case jsonrpc.Rpc_Error:
		return Rpc_Error(e)
	case jsonrpc.Opaque_Error:
		if e.code >= int(Decode_Error.Invalid_Json) && e.code <= int(Decode_Error.Allocation_Failed) {
			return Decode_Error(e.code)
		}
		return Decode_Error.Wrong_Type
	}
	return nil
}

@(private, require_results)
to_generic_error :: proc(err: Error) -> jsonrpc.Error {
	switch e in err {
	case nil:
		return nil
	case Transport_Error:
		return e
	case Rpc_Error:
		return e
	case Confirm_Error:
		return jsonrpc.Opaque_Error{code = int(Decode_Error.Wrong_Type)}
	case Decode_Error:
		switch e {
		case .None:
			return jsonrpc.Decode_Error.None
		case .Invalid_Json:
			return jsonrpc.Decode_Error.Invalid_Json
		case .Invalid_Envelope:
			return jsonrpc.Decode_Error.Invalid_Envelope
		case .Missing_Result:
			return jsonrpc.Decode_Error.Missing_Result
		case .Invalid_Id:
			return jsonrpc.Decode_Error.Invalid_Id
		case .Overflow:
			return jsonrpc.Decode_Error.Overflow
		case .Missing_Field:
			return jsonrpc.Decode_Error.Missing_Field
		case .Wrong_Type:
			return jsonrpc.Decode_Error.Wrong_Type
		case .Allocation_Failed:
			return jsonrpc.Decode_Error.Allocation_Failed
		case .Missing_Error, .Invalid_Base58, .Invalid_Base64, .Invalid_Pubkey,
		     .Invalid_Signature, .Invalid_Hash, .Invalid_Encoding,
		     .Invalid_Commitment, .Invalid_Filter, .Invalid_Message,
		     .Invalid_Transaction:
			return jsonrpc.Opaque_Error{code = int(e)}
		}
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

// parse_response parses one JSON-RPC 2.0 response envelope.
@(require_results)
parse_response :: proc(data: string, allocator := context.allocator) -> (Rpc_Response, Error) {
	v, err := jsonrpc.parse_response(data, allocator)
	return v, generic_error(err)
}

// parse_batch_responses parses a JSON-RPC batch response array.
@(require_results)
parse_batch_responses :: proc(data: string, allocator := context.allocator) -> ([]Rpc_Response, Error) {
	v, err := jsonrpc.parse_batch_responses(data, allocator)
	return v, generic_error(err)
}
