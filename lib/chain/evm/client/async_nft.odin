package client

import "base:runtime"
import "core:strings"
import rpc "onaz:chain/evm/rpc"
import types "onaz:chain/evm/types"

// Typed asynchronous ERC-721 and ERC-1155 reads over rpc.Async_Session and
// browser adapter descriptors. Requests borrow the query for the begin call;
// result decoders accept raw JSON result text and validate exactly one
// canonical 32-byte ABI word. Plain unescaped results allocate nothing.

@(private)
ASYNC_NFT_OWNER_OF_SELECTOR :: [4]u8{0x63, 0x52, 0x21, 0x1e}

@(private)
ASYNC_NFT_BALANCE_OF_SELECTOR :: [4]u8{0x70, 0xa0, 0x82, 0x31}

@(private)
ASYNC_NFT_ERC1155_BALANCE_OF_SELECTOR :: [4]u8{0x00, 0xfd, 0xd5, 0x8e}

Async_ERC721_Owner_Query :: struct {
	token:    types.Address,
	token_id: types.U256,
	block:    rpc.Block_Tag,
}

Async_ERC721_Balance_Query :: struct {
	token: types.Address,
	owner: types.Address,
	block: rpc.Block_Tag,
}

Async_ERC721_Get_Approved_Query :: struct {
	token:    types.Address,
	token_id: types.U256,
	block:    rpc.Block_Tag,
}

Async_ERC721_Is_Approved_For_All_Query :: struct {
	token:    types.Address,
	owner:    types.Address,
	operator: types.Address,
	block:    rpc.Block_Tag,
}

Async_ERC1155_Balance_Query :: struct {
	token: types.Address,
	owner: types.Address,
	id:    types.U256,
	block: rpc.Block_Tag,
}

Async_ERC1155_Is_Approved_For_All_Query :: struct {
	token:    types.Address,
	owner:    types.Address,
	operator: types.Address,
	block:    rpc.Block_Tag,
}

@(private)
async_nft_write_selector :: proc(dst: []u8, selector: [4]u8) {
	dst[0] = selector[0]
	dst[1] = selector[1]
	dst[2] = selector[2]
	dst[3] = selector[3]
}

@(private)
async_nft_write_call :: proc(
	b: ^strings.Builder,
	token: types.Address,
	calldata: []u8,
	block: rpc.Block_Tag,
) {
	rpc.param_call_object(b, rpc.Call_Request{to = token, data = calldata})
	rpc.param_block_tag(b, async_read_block_tag(block, .Latest))
}

@(private)
async_erc721_owner_params :: proc(user: rawptr, b: ^strings.Builder) {
	q := (^Async_ERC721_Owner_Query)(user)
	calldata: [4 + 32]u8
	async_nft_write_selector(calldata[:], ASYNC_NFT_OWNER_OF_SELECTOR)
	nft_wire_write_u256(calldata[:], 4, q.token_id)
	async_nft_write_call(b, q.token, calldata[:], q.block)
}

@(private)
async_erc721_balance_params :: proc(user: rawptr, b: ^strings.Builder) {
	q := (^Async_ERC721_Balance_Query)(user)
	calldata: [4 + 32]u8
	async_nft_write_selector(calldata[:], ASYNC_NFT_BALANCE_OF_SELECTOR)
	nft_wire_write_address(calldata[:], 4, q.owner)
	async_nft_write_call(b, q.token, calldata[:], q.block)
}

@(private)
async_erc721_get_approved_params :: proc(user: rawptr, b: ^strings.Builder) {
	q := (^Async_ERC721_Get_Approved_Query)(user)
	buf: [ERC721_GET_APPROVED_CALLDATA_BYTES]u8
	data, derr := erc721_get_approved_calldata_buf(q.token_id, buf[:])
	if derr != nil {
		return
	}
	async_nft_write_call(b, q.token, data, q.block)
}

@(private)
async_erc721_is_approved_for_all_params :: proc(user: rawptr, b: ^strings.Builder) {
	q := (^Async_ERC721_Is_Approved_For_All_Query)(user)
	buf: [ERC721_IS_APPROVED_FOR_ALL_CALLDATA_BYTES]u8
	data, derr := erc721_is_approved_for_all_calldata_buf(q.owner, q.operator, buf[:])
	if derr != nil {
		return
	}
	async_nft_write_call(b, q.token, data, q.block)
}

@(private)
async_erc1155_balance_params :: proc(user: rawptr, b: ^strings.Builder) {
	q := (^Async_ERC1155_Balance_Query)(user)
	calldata: [4 + 2 * 32]u8
	async_nft_write_selector(calldata[:], ASYNC_NFT_ERC1155_BALANCE_OF_SELECTOR)
	nft_wire_write_address(calldata[:], 4, q.owner)
	nft_wire_write_u256(calldata[:], 36, q.id)
	async_nft_write_call(b, q.token, calldata[:], q.block)
}

@(private)
async_erc1155_is_approved_for_all_params :: proc(user: rawptr, b: ^strings.Builder) {
	q := (^Async_ERC1155_Is_Approved_For_All_Query)(user)
	buf: [E1155B_FIXED_CALLDATA_BYTES]u8
	data, derr := erc1155_is_approved_for_all_calldata_buf(q.owner, q.operator, buf[:])
	if derr != nil {
		return
	}
	async_nft_write_call(b, q.token, data, q.block)
}

// async_erc721_owner_request builds the ownerOf read descriptor.
@(require_results)
async_erc721_owner_request :: proc(q: ^Async_ERC721_Owner_Query) -> Async_Read_Request {
	if q == nil {
		return {}
	}
	return Async_Read_Request{method = "eth_call", user = q, build = async_erc721_owner_params}
}

// async_erc721_balance_request builds the ERC-721 balanceOf read descriptor.
@(require_results)
async_erc721_balance_request :: proc(q: ^Async_ERC721_Balance_Query) -> Async_Read_Request {
	if q == nil {
		return {}
	}
	return Async_Read_Request{method = "eth_call", user = q, build = async_erc721_balance_params}
}

// async_erc721_get_approved_request builds the getApproved read descriptor.
@(require_results)
async_erc721_get_approved_request :: proc(
	q: ^Async_ERC721_Get_Approved_Query,
) -> Async_Read_Request {
	if q == nil {
		return {}
	}
	return Async_Read_Request{
		method = "eth_call",
		user   = q,
		build  = async_erc721_get_approved_params,
	}
}

// async_erc721_is_approved_for_all_request builds the ERC-721 approval query.
@(require_results)
async_erc721_is_approved_for_all_request :: proc(
	q: ^Async_ERC721_Is_Approved_For_All_Query,
) -> Async_Read_Request {
	if q == nil {
		return {}
	}
	return Async_Read_Request{
		method = "eth_call",
		user   = q,
		build  = async_erc721_is_approved_for_all_params,
	}
}

// async_erc1155_balance_request builds the ERC-1155 balanceOf read descriptor.
@(require_results)
async_erc1155_balance_request :: proc(
	q: ^Async_ERC1155_Balance_Query,
) -> Async_Read_Request {
	if q == nil {
		return {}
	}
	return Async_Read_Request{
		method = "eth_call",
		user   = q,
		build  = async_erc1155_balance_params,
	}
}

// async_erc1155_is_approved_for_all_request builds the ERC-1155 approval query.
@(require_results)
async_erc1155_is_approved_for_all_request :: proc(
	q: ^Async_ERC1155_Is_Approved_For_All_Query,
) -> Async_Read_Request {
	if q == nil {
		return {}
	}
	return Async_Read_Request{
		method = "eth_call",
		user   = q,
		build  = async_erc1155_is_approved_for_all_params,
	}
}

@(private, require_results)
async_nft_word_result :: proc(
	result: string,
	allocator: runtime.Allocator,
) -> ([32]u8, Error) {
	word: [32]u8
	inner, owned, serr := async_read_json_string(result, allocator)
	if serr != nil {
		return word, serr
	}
	defer if owned {
		delete(inner, allocator)
	}
	if len(inner) < 2 || inner[0] != '0' || (inner[1] != 'x' && inner[1] != 'X') {
		return word, Error(rpc.Decode_Error.Invalid_Hex)
	}
	if _, herr := types.hex_decode_buf(inner[2:], word[:]); herr != .None {
		return word, Error(herr)
	}
	return word, nil
}

// async_erc721_owner_result strictly decodes an ownerOf address result.
@(require_results)
async_erc721_owner_result :: proc(
	result: string,
	allocator := context.allocator,
) -> (types.Address, Error) {
	word, werr := async_nft_word_result(result, allocator)
	if werr != nil {
		return {}, werr
	}
	// ownerOf and getApproved share the same canonical address word codec.
	return erc721_decode_get_approved(word[:])
}

// async_erc721_balance_result strictly decodes an ERC-721 balanceOf result.
@(require_results)
async_erc721_balance_result :: proc(
	result: string,
	allocator := context.allocator,
) -> (types.U256, Error) {
	word, werr := async_nft_word_result(result, allocator)
	if werr != nil {
		return {}, werr
	}
	return types.u256_from_be_bytes(word), nil
}

// async_erc721_get_approved_result strictly decodes a getApproved address result.
@(require_results)
async_erc721_get_approved_result :: proc(
	result: string,
	allocator := context.allocator,
) -> (types.Address, Error) {
	word, werr := async_nft_word_result(result, allocator)
	if werr != nil {
		return {}, werr
	}
	return erc721_decode_get_approved(word[:])
}

// async_erc721_is_approved_for_all_result strictly decodes an ERC-721 approval bool.
@(require_results)
async_erc721_is_approved_for_all_result :: proc(
	result: string,
	allocator := context.allocator,
) -> (bool, Error) {
	word, werr := async_nft_word_result(result, allocator)
	if werr != nil {
		return false, werr
	}
	return erc721_decode_is_approved_for_all(word[:])
}

// async_erc1155_balance_result strictly decodes an ERC-1155 balanceOf result.
@(require_results)
async_erc1155_balance_result :: proc(
	result: string,
	allocator := context.allocator,
) -> (types.U256, Error) {
	word, werr := async_nft_word_result(result, allocator)
	if werr != nil {
		return {}, werr
	}
	return types.u256_from_be_bytes(word), nil
}

// async_erc1155_is_approved_for_all_result strictly decodes an ERC-1155 approval bool.
@(require_results)
async_erc1155_is_approved_for_all_result :: proc(
	result: string,
	allocator := context.allocator,
) -> (bool, Error) {
	word, werr := async_nft_word_result(result, allocator)
	if werr != nil {
		return false, werr
	}
	return erc1155_decode_is_approved_for_all(word[:])
}
