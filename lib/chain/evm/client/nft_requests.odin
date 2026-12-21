package client

import "base:runtime"
import types "onaz:chain/evm/types"

// Move-only NFT transaction request builders for the existing wallet
// fill/approve/send pipeline. Each builder preserves caller Tx_Request options
// except to/data, rejects explicit to/data conflicts, performs exactly one
// calldata allocation, and never signs or submits. Release with
// nft_request_destroy; option slices stay borrowed by the caller.

Nft_Request :: struct {
	request:   Tx_Request,
	calldata:  []u8,
	allocator: runtime.Allocator,
}

@(private, require_results)
nft_request_check_options :: proc(options: Tx_Request) -> Error {
	if _, has_to := options.to.?; has_to {
		return Error(Client_Error.Invalid_Params)
	}
	if _, has_data := options.data.?; has_data {
		return Error(Client_Error.Invalid_Params)
	}
	return nil
}

@(private, require_results)
nft_request_alloc :: proc(needed: int, allocator: runtime.Allocator) -> ([]u8, Error) {
	if needed <= 0 {
		return nil, Error(Client_Error.Invalid_Params)
	}
	buf, aerr := make([]u8, needed, allocator)
	if aerr != nil {
		return nil, Error(Client_Error.Alloc_Failed)
	}
	return buf, nil
}

@(private, require_results)
nft_request_finish :: proc(
	options: Tx_Request,
	token: types.Address,
	calldata: []u8,
	allocator: runtime.Allocator,
) -> Nft_Request {
	out := options
	out.to = token
	out.data = calldata
	return Nft_Request{request = out, calldata = calldata, allocator = allocator}
}

// nft_request_destroy releases the single owned calldata allocation and
// zeroes the request. Borrowed option slices are not freed. Safe on nil, zero
// and repeated calls.
nft_request_destroy :: proc(req: ^Nft_Request, allocator := context.allocator) {
	if req == nil {
		return
	}
	alloc := req.allocator
	if alloc.procedure == nil {
		alloc = allocator
	}
	if len(req.calldata) > 0 {
		delete(req.calldata, alloc)
	}
	req^ = {}
}

// erc721_approve_request builds approve(address,uint256) for the trusted token
// target, preserving all other options.
@(require_results)
erc721_approve_request :: proc(
	token: types.Address,
	spender: types.Address,
	token_id: types.U256,
	options: Tx_Request = {},
	allocator := context.allocator,
) -> (Nft_Request, Error) {
	if err := nft_request_check_options(options); err != nil {
		return {}, err
	}
	buf, aerr := nft_request_alloc(ERC721_APPROVE_CALLDATA_BYTES, allocator)
	if aerr != nil {
		return {}, aerr
	}
	_, cerr := erc721_approve_calldata_buf(spender, token_id, buf)
	if cerr != nil {
		delete(buf, allocator)
		return {}, cerr
	}
	return nft_request_finish(options, token, buf, allocator), nil
}

// erc721_set_approval_for_all_request builds setApprovalForAll(address,bool)
// for the trusted token target, preserving all other options.
@(require_results)
erc721_set_approval_for_all_request :: proc(
	token: types.Address,
	operator: types.Address,
	approved: bool,
	options: Tx_Request = {},
	allocator := context.allocator,
) -> (Nft_Request, Error) {
	if err := nft_request_check_options(options); err != nil {
		return {}, err
	}
	buf, aerr := nft_request_alloc(ERC721_SET_APPROVAL_FOR_ALL_CALLDATA_BYTES, allocator)
	if aerr != nil {
		return {}, aerr
	}
	_, cerr := erc721_set_approval_for_all_calldata_buf(operator, approved, buf)
	if cerr != nil {
		delete(buf, allocator)
		return {}, cerr
	}
	return nft_request_finish(options, token, buf, allocator), nil
}

// erc721_safe_transfer_from_data_request builds the four-argument
// safeTransferFrom(address,address,uint256,bytes) request, preserving all
// other options.
@(require_results)
erc721_safe_transfer_from_data_request :: proc(
	token: types.Address,
	from: types.Address,
	to: types.Address,
	token_id: types.U256,
	data: []u8,
	options: Tx_Request = {},
	allocator := context.allocator,
) -> (Nft_Request, Error) {
	if err := nft_request_check_options(options); err != nil {
		return {}, err
	}
	needed, rerr := erc721_safe_transfer_from_data_required_bytes(data)
	if rerr != nil {
		return {}, rerr
	}
	buf, aerr := nft_request_alloc(needed, allocator)
	if aerr != nil {
		return {}, aerr
	}
	_, cerr := erc721_safe_transfer_from_data_calldata_buf(from, to, token_id, data, buf)
	if cerr != nil {
		delete(buf, allocator)
		return {}, cerr
	}
	return nft_request_finish(options, token, buf, allocator), nil
}

// erc1155_safe_batch_transfer_from_request builds
// safeBatchTransferFrom(address,address,uint256[],uint256[],bytes) for the
// trusted token target, preserving all other options.
@(require_results)
erc1155_safe_batch_transfer_from_request :: proc(
	token: types.Address,
	from: types.Address,
	to: types.Address,
	ids: []types.U256,
	amounts: []types.U256,
	data: []u8,
	options: Tx_Request = {},
	allocator := context.allocator,
) -> (Nft_Request, Error) {
	if err := nft_request_check_options(options); err != nil {
		return {}, err
	}
	needed, rerr := erc1155_safe_batch_transfer_from_required_bytes(ids, amounts, data)
	if rerr != nil {
		return {}, rerr
	}
	buf, aerr := nft_request_alloc(needed, allocator)
	if aerr != nil {
		return {}, aerr
	}
	_, cerr := erc1155_safe_batch_transfer_from_calldata_buf(
		from, to, ids, amounts, data, buf,
	)
	if cerr != nil {
		delete(buf, allocator)
		return {}, cerr
	}
	return nft_request_finish(options, token, buf, allocator), nil
}

// erc1155_set_approval_for_all_request builds setApprovalForAll(address,bool)
// for an ERC-1155 token target, preserving all other options.
@(require_results)
erc1155_set_approval_for_all_request :: proc(
	token: types.Address,
	operator: types.Address,
	approved: bool,
	options: Tx_Request = {},
	allocator := context.allocator,
) -> (Nft_Request, Error) {
	if err := nft_request_check_options(options); err != nil {
		return {}, err
	}
	buf, aerr := nft_request_alloc(E1155B_FIXED_CALLDATA_BYTES, allocator)
	if aerr != nil {
		return {}, aerr
	}
	_, cerr := erc1155_set_approval_for_all_calldata_buf(operator, approved, buf)
	if cerr != nil {
		delete(buf, allocator)
		return {}, cerr
	}
	return nft_request_finish(options, token, buf, allocator), nil
}
