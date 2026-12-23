package siwe

import "core:strings"
import abi "onaz:chain/evm/abi"
import client "onaz:chain/evm/client"
import rpc "onaz:chain/evm/rpc"
import types "onaz:chain/evm/types"
import jsonrpc "onaz:net/jsonrpc"

// Asynchronous EIP-1271 verification over rpc.Async_Session and browser
// adapters. A query pins an explicit contract, block, digest and borrowed
// signature; requests are eth_call-only with no code lookup, 6492 fallback
// or EOA recovery. Results require the exact canonical 32-byte padded magic.

// Async_EIP1271_Query holds one isValidSignature(bytes32,bytes) call.
// signature is borrowed for the begin call only; block must be explicit.
Async_EIP1271_Query :: struct {
	contract:  types.Address,
	block:     rpc.Block_Tag,
	digest:    types.Hash,
	signature: []u8,
}

@(private, require_results)
async_eip1271_query_valid :: proc(q: ^Async_EIP1271_Query) -> bool {
	if q == nil || q.block == nil || types.address_is_zero(q.contract) {
		return false
	}
	return true
}

@(private)
async_eip1271_write_hex :: proc(b: ^strings.Builder, data: []u8) {
	digits := types.HEX_DIGITS_LOWER
	for i in 0 ..< len(data) {
		c := data[i]
		strings.write_byte(b, digits[c >> 4])
		strings.write_byte(b, digits[c & 0x0f])
	}
}

@(private)
async_eip1271_write_word :: proc(b: ^strings.Builder, value: u64) {
	word: [64]u8
	for i in 0 ..< len(word) {
		word[i] = '0'
	}
	digits := types.HEX_DIGITS_LOWER
	v := value
	i := len(word)
	for v > 0 && i > 0 {
		i -= 1
		word[i] = digits[v & 0x0f]
		v >>= 4
	}
	strings.write_string(b, string(word[:]))
}

// async_eip1271_params writes the eth_call params with the canonical ABI
// encoding of isValidSignature(digest, signature) and explicit block.
@(private)
async_eip1271_params :: proc(user: rawptr, b: ^strings.Builder) {
	q := (^Async_EIP1271_Query)(user)
	rpc.write_param_sep(b)
	strings.write_byte(b, '{')
	rpc.write_object_key(b, "to")
	rpc.param_address(b, q.contract)
	rpc.write_object_key(b, "data")
	rpc.write_param_sep(b)
	strings.write_string(b, "\"0x1626ba7e")
	digest := q.digest
	async_eip1271_write_hex(b, digest[:])
	async_eip1271_write_word(b, 64)
	async_eip1271_write_word(b, u64(len(q.signature)))
	async_eip1271_write_hex(b, q.signature)
	pad := (32 - (len(q.signature) % 32)) % 32
	for _ in 0 ..< pad {
		strings.write_string(b, "00")
	}
	strings.write_byte(b, '"')
	strings.write_byte(b, '}')
	rpc.param_block_tag(b, q.block)
}

// async_eip1271_request builds the borrowed eth_call descriptor. q and
// q.signature must outlive and stay unchanged until begin returns. Invalid
// or incomplete queries return a zero descriptor.
@(require_results)
async_eip1271_request :: proc(q: ^Async_EIP1271_Query) -> client.Async_Read_Request {
	if !async_eip1271_query_valid(q) {
		return {}
	}
	return client.Async_Read_Request{
		method = "eth_call",
		user   = q,
		build  = async_eip1271_params,
	}
}

// async_eip1271_begin starts one eth_call request and returns its id plus
// owned request bytes for the host to send and delete.
@(require_results)
async_eip1271_begin :: proc(
	s: ^rpc.Async_Session,
	q: ^Async_EIP1271_Query,
	allocator := context.allocator,
) -> (u64, []u8, client.Error) {
	return client.async_read_begin(s, async_eip1271_request(q), allocator)
}

@(private, require_results)
async_eip1271_jsonrpc_error :: proc(err: jsonrpc.Decode_Error) -> client.Error {
	switch err {
	case .None:
		return nil
	case .Wrong_Type:
		return client.Error(rpc.Decode_Error.Wrong_Type)
	case .Overflow:
		return client.Error(rpc.Decode_Error.Overflow)
	case .Allocation_Failed:
		return client.Error(rpc.Decode_Error.Allocation_Failed)
	case .Invalid_Json, .Invalid_Envelope, .Missing_Result, .Missing_Error,
		.Invalid_Id, .Missing_Field:
		return client.Error(rpc.Decode_Error.Invalid_Json)
	}
	return client.Error(rpc.Decode_Error.Invalid_Json)
}

@(private, require_results)
async_eip1271_json_string :: proc(
	raw: string,
	allocator := context.allocator,
) -> (value: string, owned: bool, err: client.Error) {
	if len(raw) < 2 || raw[0] != '"' || raw[len(raw) - 1] != '"' {
		return "", false, client.Error(rpc.Decode_Error.Wrong_Type)
	}
	inner := raw[1:len(raw) - 1]
	for i in 0 ..< len(inner) {
		c := inner[i]
		if c == '\\' {
			decoded, jerr := jsonrpc.decode_json_string_value(raw, allocator)
			if jerr != .None {
				return "", false, async_eip1271_jsonrpc_error(jerr)
			}
			return decoded, true, nil
		}
		if c == '"' || c < 0x20 {
			return "", false, client.Error(rpc.Decode_Error.Invalid_Json)
		}
	}
	return inner, false, nil
}

// async_eip1271_decode validates one raw JSON result string. It returns
// (true, nil) only for the exact 32-byte padded magic word, (false, nil)
// for a different canonical 32-byte value, and a decode error for malformed
// responses. Plain unescaped results allocate nothing.
@(require_results)
async_eip1271_decode :: proc(
	result: string,
	allocator := context.allocator,
) -> (valid: bool, err: client.Error) {
	inner, owned, serr := async_eip1271_json_string(result, allocator)
	if serr != nil {
		return false, serr
	}
	defer if owned {
		delete(inner, allocator)
	}
	if len(inner) < 2 || inner[0] != '0' || (inner[1] != 'x' && inner[1] != 'X') {
		return false, client.Error(rpc.Decode_Error.Invalid_Hex)
	}
	word: [32]u8
	if _, herr := types.hex_decode_buf(inner[2:], word[:]); herr != .None {
		return false, client.Error(herr)
	}
	switch eip1271_decode_result_bytes(word[:]) {
	case .Valid:
		return true, nil
	case .Invalid_Signature:
		return false, nil
	case .Invalid_Length:
		return false, client.Error(types.Error.Invalid_Length)
	case .Invalid_Padding:
		return false, client.Error(abi.Error.Invalid_Padding)
	}
	return false, client.Error(types.Error.Invalid_Length)
}

// async_eip1271_complete consumes id, frees the raw response, and decodes
// the EIP-1271 result. RPC and decode errors are terminal for id.
@(require_results)
async_eip1271_complete :: proc(
	s: ^rpc.Async_Session,
	id: u64,
	response: string,
	allocator := context.allocator,
) -> (bool, client.Error) {
	raw, cerr := client.async_read_complete(s, id, response, allocator)
	if cerr != nil {
		return false, cerr
	}
	defer if len(raw) > 0 {
		delete(raw, allocator)
	}
	return async_eip1271_decode(raw, allocator)
}
