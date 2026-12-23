package siwe

import "core:strings"
import abi "onaz:chain/evm/abi"
import client "onaz:chain/evm/client"
import rpc "onaz:chain/evm/rpc"
import types "onaz:chain/evm/types"

// Asynchronous ERC-6492 deployless signature verification over
// rpc.Async_Session and browser adapters. A query pins an explicit signer,
// block, digest and borrowed wrapped signature; the request is one
// deployless eth_call with no `to`, no contract deployment, no transaction
// broadcast and no EOA fallback. Results require an exact single-byte
// canonical 0x00 or 0x01 return.

// Async_ERC6492_Query holds one universal signature validator call.
// signature is borrowed for the begin call only; block must be explicit.
Async_ERC6492_Query :: struct {
	signer:    types.Address,
	block:     rpc.Block_Tag,
	digest:    types.Hash,
	signature: []u8,
}

// async_erc6492_query_valid checks the explicit fields and validates the
// ERC-6492 wrapper with a zero-allocation structural check matching the
// strict ABI decoder before any RPC.
@(private, require_results)
async_erc6492_query_valid :: proc(q: ^Async_ERC6492_Query) -> bool {
	if q == nil || q.block == nil || types.address_is_zero(q.signer) {
		return false
	}
	if !is_erc6492_signature(q.signature) {
		return false
	}
	return async_erc6492_payload_valid(
		q.signature[:len(q.signature) - len(ERC6492_MAGIC_SUFFIX)],
	)
}

// async_erc6492_payload_valid validates abi.encode(address, bytes, bytes)
// head offsets, address padding and length-prefixed bytes tails with zero
// allocations, matching unwrap_erc6492's strict decoder acceptance.
@(private, require_results)
async_erc6492_payload_valid :: proc(data: []u8) -> bool {
	head_bytes := 3 * abi.WORD_BYTES
	if len(data) < head_bytes {
		return false
	}
	addr_word, aerr := abi.read_word_bytes(data, 0)
	if aerr != .None {
		return false
	}
	for i in 0 ..< 12 {
		if addr_word[i] != 0 {
			return false
		}
	}
	return async_erc6492_bytes_head_valid(data, abi.WORD_BYTES) &&
		async_erc6492_bytes_head_valid(data, 2 * abi.WORD_BYTES)
}

// async_erc6492_bytes_head_valid validates one dynamic bytes head offset
// and its length-prefixed, zero-padded tail.
@(private, require_results)
async_erc6492_bytes_head_valid :: proc(data: []u8, cursor: int) -> bool {
	off64, oerr := abi.word_to_u64(data, cursor)
	if oerr != .None {
		return false
	}
	if off64 % abi.WORD_BYTES != 0 || off64 > u64(len(data)) {
		return false
	}
	target := int(off64)
	if target < 3 * abi.WORD_BYTES {
		return false
	}
	n64, lerr := abi.word_to_u64(data, target)
	if lerr != .None {
		return false
	}
	body_start := target + abi.WORD_BYTES
	if body_start > len(data) {
		return false
	}
	remaining := len(data) - body_start
	if n64 > u64(remaining) {
		return false
	}
	n := int(n64)
	pad := (abi.WORD_BYTES - (n % abi.WORD_BYTES)) % abi.WORD_BYTES
	if pad > remaining - n {
		return false
	}
	for i in body_start + n ..< body_start + n + pad {
		if data[i] != 0 {
			return false
		}
	}
	return true
}

// async_erc6492_params writes the eth_call params with no `to`: data is
// the universal validator bytecode followed by abi.encode(address signer,
// bytes32 digest, bytes signature), plus the explicit block. It writes the
// canonical encoding directly into b with no intermediate allocation.
@(private)
async_erc6492_params :: proc(user: rawptr, b: ^strings.Builder) {
	q := (^Async_ERC6492_Query)(user)
	rpc.write_param_sep(b)
	strings.write_byte(b, '{')
	rpc.write_object_key(b, "data")
	rpc.write_param_sep(b)
	strings.write_string(b, "\"0x")
	strings.write_string(b, ERC6492_VALIDATOR_BYTECODE_HEX[2:])
	for _ in 0 ..< 12 {
		strings.write_string(b, "00")
	}
	async_eip1271_write_hex(b, q.signer[:])
	async_eip1271_write_hex(b, q.digest[:])
	async_eip1271_write_word(b, 96)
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

// async_erc6492_request builds the borrowed deployless eth_call
// descriptor. q and q.signature must outlive and stay unchanged until the
// begin returns. Invalid or incomplete queries return a zero descriptor.
@(require_results)
async_erc6492_request :: proc(q: ^Async_ERC6492_Query) -> client.Async_Read_Request {
	if !async_erc6492_query_valid(q) {
		return {}
	}
	return client.Async_Read_Request{
		method = "eth_call",
		user   = q,
		build  = async_erc6492_params,
	}
}

// async_erc6492_begin starts one deployless eth_call request and returns
// its id plus owned request bytes for the host to send and delete.
@(require_results)
async_erc6492_begin :: proc(
	s: ^rpc.Async_Session,
	q: ^Async_ERC6492_Query,
	allocator := context.allocator,
) -> (u64, []u8, client.Error) {
	return client.async_read_begin(s, async_erc6492_request(q), allocator)
}

// async_erc6492_decode validates one raw JSON result string. It returns
// (true, nil) only for the exact single-byte 0x01 return, (false, nil)
// for canonical 0x00 (invalid signature), and a decode error for malformed
// empty, overlong, non-hex or non-0x00/0x01 returns. Plain unescaped
// results allocate nothing.
@(require_results)
async_erc6492_decode :: proc(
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
	hexpart := inner[2:]
	if len(hexpart) != 2 {
		return false, client.Error(types.Error.Invalid_Length)
	}
	word: [1]u8
	if _, herr := types.hex_decode_buf(hexpart, word[:]); herr != .None {
		return false, client.Error(herr)
	}
	if word[0] > 1 {
		return false, client.Error(abi.Error.Invalid_Bool)
	}
	return word[0] == 1, nil
}

// async_erc6492_complete consumes id, frees the raw response, and decodes
// the ERC-6492 result. RPC and decode errors are terminal for id.
@(require_results)
async_erc6492_complete :: proc(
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
	return async_erc6492_decode(raw, allocator)
}
