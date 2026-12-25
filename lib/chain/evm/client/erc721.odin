package client

import abi "onaz:chain/evm/abi"
import rpc "onaz:chain/evm/rpc"
import types "onaz:chain/evm/types"

ERC721_OWNER_OF_CALLDATA_BYTES :: 4 + 32
ERC721_BALANCE_OF_CALLDATA_BYTES :: 4 + 32
ERC721_TOKEN_URI_CALLDATA_BYTES :: 4 + 32
ERC721_SAFE_TRANSFER_FROM_CALLDATA_BYTES :: 4 + 3 * 32

@(private)
ERC721_OWNER_OF_SELECTOR :: [4]u8{0x63, 0x52, 0x21, 0x1e}

@(private)
ERC721_BALANCE_OF_SELECTOR :: [4]u8{0x70, 0xa0, 0x82, 0x31}

@(private)
ERC721_TOKEN_URI_SELECTOR :: [4]u8{0xc8, 0x7b, 0x56, 0xdd}

@(private)
ERC721_SAFE_TRANSFER_FROM_SELECTOR :: [4]u8{0x42, 0x84, 0x2e, 0x0e}

// ERC-721 helpers. Low-level calldata builders and decoders require no
// Client; high-level reads use eth_call and the transfer helpers build a
// Tx_Request or send it through the client's signer.

@(require_results)
erc721_owner_of_calldata_buf :: proc(token_id: types.U256, dst: []u8) -> (out: []u8, err: Error) {
	w := abi.word_writer_init(dst, ERC721_OWNER_OF_CALLDATA_BYTES) or_return
	abi.word_put_selector(&w, ERC721_OWNER_OF_SELECTOR)
	abi.word_put_u256(&w, token_id)
	return e20w_finish(&w)
}

@(require_results)
erc721_balance_of_calldata_buf :: proc(owner: types.Address, dst: []u8) -> (out: []u8, err: Error) {
	w := abi.word_writer_init(dst, ERC721_BALANCE_OF_CALLDATA_BYTES) or_return
	abi.word_put_selector(&w, ERC721_BALANCE_OF_SELECTOR)
	abi.word_put_address(&w, owner)
	return e20w_finish(&w)
}

@(require_results)
erc721_token_uri_calldata_buf :: proc(token_id: types.U256, dst: []u8) -> (out: []u8, err: Error) {
	w := abi.word_writer_init(dst, ERC721_TOKEN_URI_CALLDATA_BYTES) or_return
	abi.word_put_selector(&w, ERC721_TOKEN_URI_SELECTOR)
	abi.word_put_u256(&w, token_id)
	return e20w_finish(&w)
}

@(require_results)
erc721_safe_transfer_from_calldata_buf :: proc(
	from: types.Address,
	to: types.Address,
	token_id: types.U256,
	dst: []u8,
) -> (out: []u8, err: Error) {
	w := abi.word_writer_init(dst, ERC721_SAFE_TRANSFER_FROM_CALLDATA_BYTES) or_return
	abi.word_put_selector(&w, ERC721_SAFE_TRANSFER_FROM_SELECTOR)
	abi.word_put_address(&w, from)
	abi.word_put_address(&w, to)
	abi.word_put_u256(&w, token_id)
	return e20w_finish(&w)
}

@(require_results)
erc721_owner_of_calldata :: proc(token_id: types.U256, allocator := context.allocator) -> ([]u8, Error) {
	data, aerr := alloc_calldata(ERC721_OWNER_OF_CALLDATA_BYTES, allocator)
	if aerr != nil {
		return nil, aerr
	}
	return erc721_owner_of_calldata_buf(token_id, data)
}

@(require_results)
erc721_balance_of_calldata :: proc(owner: types.Address, allocator := context.allocator) -> ([]u8, Error) {
	data, aerr := alloc_calldata(ERC721_BALANCE_OF_CALLDATA_BYTES, allocator)
	if aerr != nil {
		return nil, aerr
	}
	return erc721_balance_of_calldata_buf(owner, data)
}

@(require_results)
erc721_token_uri_calldata :: proc(token_id: types.U256, allocator := context.allocator) -> ([]u8, Error) {
	data, aerr := alloc_calldata(ERC721_TOKEN_URI_CALLDATA_BYTES, allocator)
	if aerr != nil {
		return nil, aerr
	}
	return erc721_token_uri_calldata_buf(token_id, data)
}

@(require_results)
erc721_safe_transfer_from_calldata :: proc(
	from: types.Address,
	to: types.Address,
	token_id: types.U256,
	allocator := context.allocator,
) -> ([]u8, Error) {
	data, aerr := alloc_calldata(ERC721_SAFE_TRANSFER_FROM_CALLDATA_BYTES, allocator)
	if aerr != nil {
		return nil, aerr
	}
	return erc721_safe_transfer_from_calldata_buf(from, to, token_id, data)
}

@(require_results)
erc721_decode_owner_of :: proc(data: []u8, allocator := context.allocator) -> (types.Address, Error) {
	return decode_single_address(data, allocator)
}

@(require_results)
erc721_decode_balance_of :: proc(data: []u8, allocator := context.allocator) -> (types.U256, Error) {
	return decode_single_u256(data, allocator)
}

@(require_results)
erc721_decode_token_uri :: proc(data: []u8, allocator := context.allocator) -> (string, Error) {
	return decode_single_string(data, allocator)
}

@(require_results)
erc721_owner_of :: proc(
	c: ^Client,
	token: types.Address,
	token_id: types.U256,
	block: rpc.Block_Tag = rpc.Block_Tag_Name.Latest,
	allocator := context.allocator,
) -> (types.Address, Error) {
	data, err := erc721_owner_of_calldata(token_id, allocator)
	if err != nil {
		return {}, err
	}
	return call_address(c, token, data, block, allocator)
}

@(require_results)
erc721_balance_of :: proc(
	c: ^Client,
	token: types.Address,
	owner: types.Address,
	block: rpc.Block_Tag = rpc.Block_Tag_Name.Latest,
	allocator := context.allocator,
) -> (types.U256, Error) {
	data, err := erc721_balance_of_calldata(owner, allocator)
	if err != nil {
		return {}, err
	}
	return call_u256(c, token, data, block, allocator)
}

@(require_results)
erc721_token_uri :: proc(
	c: ^Client,
	token: types.Address,
	token_id: types.U256,
	block: rpc.Block_Tag = rpc.Block_Tag_Name.Latest,
	allocator := context.allocator,
) -> (string, Error) {
	data, err := erc721_token_uri_calldata(token_id, allocator)
	if err != nil {
		return "", err
	}
	return call_string(c, token, data, block, allocator)
}

@(require_results)
erc721_safe_transfer_from_request :: proc(
	token: types.Address,
	from: types.Address,
	to: types.Address,
	token_id: types.U256,
	allocator := context.allocator,
) -> (Tx_Request, Error) {
	data, err := erc721_safe_transfer_from_calldata(from, to, token_id, allocator)
	if err != nil {
		return {}, err
	}
	return Tx_Request{to = token, data = data}, nil
}

@(require_results)
erc721_safe_transfer_from :: proc(
	c: ^Client,
	token: types.Address,
	from: types.Address,
	to: types.Address,
	token_id: types.U256,
	allocator := context.allocator,
) -> (types.Hash, Error) {
	req, rerr := erc721_safe_transfer_from_request(token, from, to, token_id, allocator)
	if rerr != nil {
		return {}, rerr
	}
	defer tx_request_destroy(&req, allocator)
	return send_tx(c, req, allocator)
}
