package client

import "base:runtime"
import "core:strings"
import abi "onaz:chain/evm/abi"
import rpc "onaz:chain/evm/rpc"
import types "onaz:chain/evm/types"

// Typed asynchronous ERC-20/ERC-721/ERC-1155 token metadata reads over
// rpc.Async_Session and browser adapter descriptors. Requests borrow the query
// for the begin call and reuse the allocation-free NFT call helpers. String
// results are owned by the caller (delete non-empty values with allocator);
// numeric results are values with no ownership. Decimals are decoded from the
// contract result and never assumed. Strict string decoding requires the
// canonical single-string ABI offset, bounded length, zero right padding and
// exact total bytes; JSON strings are decoded strictly.

@(private)
ASYNC_METADATA_NAME_SELECTOR :: [4]u8{0x06, 0xfd, 0xde, 0x03}

@(private)
ASYNC_METADATA_SYMBOL_SELECTOR :: [4]u8{0x95, 0xd8, 0x9b, 0x41}

@(private)
ASYNC_METADATA_DECIMALS_SELECTOR :: [4]u8{0x31, 0x3c, 0xe5, 0x67}

@(private)
ASYNC_METADATA_TOTAL_SUPPLY_SELECTOR :: [4]u8{0x18, 0x16, 0x0d, 0xdd}

@(private)
ASYNC_METADATA_TOKEN_URI_SELECTOR :: [4]u8{0xc8, 0x7b, 0x56, 0xdd}

@(private)
ASYNC_METADATA_URI_SELECTOR :: [4]u8{0x0e, 0x89, 0x34, 0x1c}

Async_ERC20_Metadata_Query :: struct {
	token: types.Address,
	block: rpc.Block_Tag,
}

Async_ERC721_Token_URI_Query :: struct {
	token:    types.Address,
	token_id: types.U256,
	block:    rpc.Block_Tag,
}

Async_ERC1155_URI_Query :: struct {
	token: types.Address,
	id:    types.U256,
	block: rpc.Block_Tag,
}

@(private)
async_erc20_name_params :: proc(user: rawptr, b: ^strings.Builder) {
	q := (^Async_ERC20_Metadata_Query)(user)
	calldata: [ERC20_NAME_CALLDATA_BYTES]u8
	data, derr := erc20_name_calldata_buf(calldata[:])
	if derr != nil {
		return
	}
	async_nft_write_call(b, q.token, data, q.block)
}

@(private)
async_erc20_symbol_params :: proc(user: rawptr, b: ^strings.Builder) {
	q := (^Async_ERC20_Metadata_Query)(user)
	calldata: [ERC20_SYMBOL_CALLDATA_BYTES]u8
	data, derr := erc20_symbol_calldata_buf(calldata[:])
	if derr != nil {
		return
	}
	async_nft_write_call(b, q.token, data, q.block)
}

@(private)
async_erc20_decimals_params :: proc(user: rawptr, b: ^strings.Builder) {
	q := (^Async_ERC20_Metadata_Query)(user)
	calldata: [ERC20_DECIMALS_CALLDATA_BYTES]u8
	data, derr := erc20_decimals_calldata_buf(calldata[:])
	if derr != nil {
		return
	}
	async_nft_write_call(b, q.token, data, q.block)
}

@(private)
async_erc20_total_supply_params :: proc(user: rawptr, b: ^strings.Builder) {
	q := (^Async_ERC20_Metadata_Query)(user)
	calldata: [ERC20_TOTAL_SUPPLY_CALLDATA_BYTES]u8
	data, derr := erc20_total_supply_calldata_buf(calldata[:])
	if derr != nil {
		return
	}
	async_nft_write_call(b, q.token, data, q.block)
}

@(private)
async_metadata_uint_params :: proc(
	b: ^strings.Builder,
	selector: [4]u8,
	token: types.Address,
	value: types.U256,
	block: rpc.Block_Tag,
) {
	calldata: [36]u8
	async_nft_write_selector(calldata[:], selector)
	nft_wire_write_u256(calldata[:], 4, value)
	async_nft_write_call(b, token, calldata[:], block)
}

@(private)
async_erc721_token_uri_params :: proc(user: rawptr, b: ^strings.Builder) {
	q := (^Async_ERC721_Token_URI_Query)(user)
	async_metadata_uint_params(
		b, ASYNC_METADATA_TOKEN_URI_SELECTOR, q.token, q.token_id, q.block,
	)
}

@(private)
async_erc1155_uri_params :: proc(user: rawptr, b: ^strings.Builder) {
	q := (^Async_ERC1155_URI_Query)(user)
	async_metadata_uint_params(
		b, ASYNC_METADATA_URI_SELECTOR, q.token, q.id, q.block,
	)
}

// async_erc20_name_request builds the name() eth_call read descriptor.
@(require_results)
async_erc20_name_request :: proc(q: ^Async_ERC20_Metadata_Query) -> Async_Read_Request {
	if q == nil {
		return {}
	}
	return Async_Read_Request{method = "eth_call", user = q, build = async_erc20_name_params}
}

// async_erc20_symbol_request builds the symbol() eth_call read descriptor.
@(require_results)
async_erc20_symbol_request :: proc(q: ^Async_ERC20_Metadata_Query) -> Async_Read_Request {
	if q == nil {
		return {}
	}
	return Async_Read_Request{method = "eth_call", user = q, build = async_erc20_symbol_params}
}

// async_erc20_decimals_request builds the decimals() eth_call read descriptor.
@(require_results)
async_erc20_decimals_request :: proc(q: ^Async_ERC20_Metadata_Query) -> Async_Read_Request {
	if q == nil {
		return {}
	}
	return Async_Read_Request{method = "eth_call", user = q, build = async_erc20_decimals_params}
}

// async_erc20_total_supply_request builds the totalSupply() eth_call descriptor.
@(require_results)
async_erc20_total_supply_request :: proc(q: ^Async_ERC20_Metadata_Query) -> Async_Read_Request {
	if q == nil {
		return {}
	}
	return Async_Read_Request{
		method = "eth_call",
		user   = q,
		build  = async_erc20_total_supply_params,
	}
}

// async_erc721_token_uri_request builds tokenURI(uint256) eth_call descriptor.
@(require_results)
async_erc721_token_uri_request :: proc(
	q: ^Async_ERC721_Token_URI_Query,
) -> Async_Read_Request {
	if q == nil {
		return {}
	}
	return Async_Read_Request{
		method = "eth_call",
		user   = q,
		build  = async_erc721_token_uri_params,
	}
}

// async_erc1155_uri_request builds the uri(uint256) eth_call read descriptor.
@(require_results)
async_erc1155_uri_request :: proc(q: ^Async_ERC1155_URI_Query) -> Async_Read_Request {
	if q == nil {
		return {}
	}
	return Async_Read_Request{method = "eth_call", user = q, build = async_erc1155_uri_params}
}

@(private, require_results)
async_metadata_string_result :: proc(
	result: string,
	allocator: runtime.Allocator,
) -> (string, Error) {
	inner, json_owned, jerr := async_read_json_string(result, allocator)
	if jerr != nil {
		return "", jerr
	}
	defer if json_owned {
		delete(inner, allocator)
	}
	if len(inner) < 2 || inner[0] != '0' || (inner[1] != 'x' && inner[1] != 'X') {
		return "", Error(rpc.Decode_Error.Invalid_Hex)
	}
	hexpart := inner[2:]
	if len(hexpart) % 2 != 0 {
		return "", Error(rpc.Decode_Error.Invalid_Hex)
	}
	for i in 0 ..< len(hexpart) {
		if nibble, nibble_ok := types.hex_nibble(hexpart[i]); !nibble_ok || nibble > 0x0f {
			return "", Error(rpc.Decode_Error.Invalid_Hex)
		}
	}
	byte_len := len(hexpart) / 2
	if byte_len < 32 {
		return "", Error(abi.Error.Input_Too_Short)
	}
	offset_word: [32]u8
	offset_n, offset_herror := types.hex_decode_buf(hexpart[:64], offset_word[:])
	if offset_herror != .None {
		return "", Error(offset_herror)
	}
	if offset_n != len(offset_word) {
		return "", Error(abi.Error.Invalid_Length)
	}
	offset, oerr := abi.word_to_u64(offset_word[:], 0)
	if oerr != .None {
		return "", Error(oerr)
	}
	if offset != 32 {
		return "", Error(abi.Error.Invalid_Offset)
	}
	if byte_len < 64 {
		return "", Error(abi.Error.Input_Too_Short)
	}
	length_word: [32]u8
	length_n, length_herror := types.hex_decode_buf(hexpart[64:128], length_word[:])
	if length_herror != .None {
		return "", Error(length_herror)
	}
	if length_n != len(length_word) {
		return "", Error(abi.Error.Invalid_Length)
	}
	n64, lerr := abi.word_to_u64(length_word[:], 0)
	if lerr != .None {
		return "", Error(lerr)
	}
	remaining := byte_len - 64
	if n64 > u64(remaining) {
		return "", Error(abi.Error.Input_Too_Short)
	}
	n := int(n64)
	padded64 := ((n64 + u64(abi.WORD_BYTES) - 1) / u64(abi.WORD_BYTES)) * u64(abi.WORD_BYTES)
	if padded64 > u64(remaining) {
		return "", Error(abi.Error.Input_Too_Short)
	}
	if padded64 != u64(remaining) {
		return "", Error(abi.Error.Invalid_Length)
	}
	for i in 128 + 2 * n ..< len(hexpart) {
		if hexpart[i] != '0' {
			return "", Error(abi.Error.Invalid_Padding)
		}
	}
	if n == 0 {
		return "", nil
	}
	out, aerr := make([]u8, n, allocator)
	if aerr != nil {
		return "", Error(abi.Error.Alloc_Failed)
	}
	data_n, herr := types.hex_decode_buf(hexpart[128:128 + 2 * n], out)
	if herr != .None {
		delete(out, allocator)
		return "", Error(herr)
	}
	if data_n != n {
		delete(out, allocator)
		return "", Error(abi.Error.Invalid_Length)
	}
	return string(out), nil
}

// async_erc20_name_result strictly decodes a name() string result. Plain
// unescaped JSON allocates only the returned caller-owned string.
@(require_results)
async_erc20_name_result :: proc(
	result: string,
	allocator := context.allocator,
) -> (string, Error) {
	return async_metadata_string_result(result, allocator)
}

// async_erc20_symbol_result strictly decodes a symbol() string result.
@(require_results)
async_erc20_symbol_result :: proc(
	result: string,
	allocator := context.allocator,
) -> (string, Error) {
	return async_metadata_string_result(result, allocator)
}

// async_erc20_decimals_result decodes decimals() as a strict uint256 word and
// requires a u8 value (overflow otherwise). No default decimals are assumed.
@(require_results)
async_erc20_decimals_result :: proc(
	result: string,
	allocator := context.allocator,
) -> (u8, Error) {
	v, uerr := async_erc20_u256_result(result, allocator)
	if uerr != nil {
		return 0, uerr
	}
	dec, derr := types.u256_to_u64(v)
	if derr != .None || dec > 255 {
		return 0, Error(types.Error.Overflow)
	}
	return u8(dec), nil
}

// async_erc20_total_supply_result strictly decodes a totalSupply() uint256.
@(require_results)
async_erc20_total_supply_result :: proc(
	result: string,
	allocator := context.allocator,
) -> (types.U256, Error) {
	return async_erc20_u256_result(result, allocator)
}

// async_erc721_token_uri_result strictly decodes a tokenURI(uint256) string.
@(require_results)
async_erc721_token_uri_result :: proc(
	result: string,
	allocator := context.allocator,
) -> (string, Error) {
	return async_metadata_string_result(result, allocator)
}

// async_erc1155_uri_result strictly decodes a uri(uint256) string result.
@(require_results)
async_erc1155_uri_result :: proc(
	result: string,
	allocator := context.allocator,
) -> (string, Error) {
	return async_metadata_string_result(result, allocator)
}
