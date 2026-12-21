package client

import "core:strings"
import rpc "onaz:chain/evm/rpc"
import types "onaz:chain/evm/types"

// Typed asynchronous EIP-2612 read descriptors over rpc.Async_Session and
// browser adapter descriptors. Queries pin an explicit contract, owner and
// block tag; requests reuse the allocation-free permit calldata codecs and
// result decoders reuse the strict permit scalar codecs. No signing occurs.

Async_ERC20_Permit_Nonces_Query :: struct {
	contract: types.Address,
	owner:    types.Address,
	block:    rpc.Block_Tag,
}

Async_ERC20_Permit_Domain_Separator_Query :: struct {
	contract: types.Address,
	block:    rpc.Block_Tag,
}

@(private, require_results)
async_erc20_permit_nonces_query_valid :: proc(
	q: ^Async_ERC20_Permit_Nonces_Query,
) -> bool {
	if q == nil || q.block == nil {
		return false
	}
	return !types.address_is_zero(q.contract) && !types.address_is_zero(q.owner)
}

@(private, require_results)
async_erc20_permit_domain_query_valid :: proc(
	q: ^Async_ERC20_Permit_Domain_Separator_Query,
) -> bool {
	if q == nil || q.block == nil {
		return false
	}
	return !types.address_is_zero(q.contract)
}

@(private)
async_erc20_permit_nonces_params :: proc(user: rawptr, b: ^strings.Builder) {
	q := (^Async_ERC20_Permit_Nonces_Query)(user)
	buf: [ERC20_NONCES_CALLDATA_BYTES]u8
	data, derr := erc20_nonces_calldata_buf(q.owner, buf[:])
	if derr != nil {
		return
	}
	rpc.param_call_object(b, rpc.Call_Request{to = q.contract, data = data})
	rpc.param_block_tag(b, async_read_block_tag(q.block, .Latest))
}

@(private)
async_erc20_permit_domain_params :: proc(user: rawptr, b: ^strings.Builder) {
	q := (^Async_ERC20_Permit_Domain_Separator_Query)(user)
	buf: [ERC20_DOMAIN_SEPARATOR_CALLDATA_BYTES]u8
	data, derr := erc20_domain_separator_calldata_buf(buf[:])
	if derr != nil {
		return
	}
	rpc.param_call_object(b, rpc.Call_Request{to = q.contract, data = data})
	rpc.param_block_tag(b, async_read_block_tag(q.block, .Latest))
}

// async_erc20_permit_nonces_request builds the nonces(address) eth_call read
// descriptor. q must outlive and stay unchanged until the begin call returns.
@(require_results)
async_erc20_permit_nonces_request :: proc(
	q: ^Async_ERC20_Permit_Nonces_Query,
) -> Async_Read_Request {
	if !async_erc20_permit_nonces_query_valid(q) {
		return {}
	}
	return Async_Read_Request{
		method = "eth_call",
		user   = q,
		build  = async_erc20_permit_nonces_params,
	}
}

// async_erc20_permit_domain_separator_request builds the DOMAIN_SEPARATOR()
// eth_call read descriptor. q must outlive and stay unchanged until the begin
// call returns.
@(require_results)
async_erc20_permit_domain_separator_request :: proc(
	q: ^Async_ERC20_Permit_Domain_Separator_Query,
) -> Async_Read_Request {
	if !async_erc20_permit_domain_query_valid(q) {
		return {}
	}
	return Async_Read_Request{
		method = "eth_call",
		user   = q,
		build  = async_erc20_permit_domain_params,
	}
}

// async_erc20_permit_nonces_result strictly decodes a nonces(address) result.
// Plain unescaped JSON results allocate nothing; escaped strings use a
// temporary allocation that is released before return.
@(require_results)
async_erc20_permit_nonces_result :: proc(
	result: string,
	allocator := context.allocator,
) -> (types.U256, Error) {
	word, werr := async_read_word_result(result, allocator)
	if werr != nil {
		return {}, werr
	}
	return erc20_decode_nonces(word[:])
}

// async_erc20_permit_domain_separator_result strictly decodes a
// DOMAIN_SEPARATOR() bytes32 result with the same zero-allocation fast path.
@(require_results)
async_erc20_permit_domain_separator_result :: proc(
	result: string,
	allocator := context.allocator,
) -> (types.Hash, Error) {
	word, werr := async_read_word_result(result, allocator)
	if werr != nil {
		return {}, werr
	}
	return erc20_decode_domain_separator(word[:])
}
