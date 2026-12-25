package client

import abi "onaz:chain/evm/abi"
import rpc "onaz:chain/evm/rpc"
import types "onaz:chain/evm/types"

ERC1155_BALANCE_OF_CALLDATA_BYTES :: 4 + 2 * 32
ERC1155_BALANCE_OF_BATCH_BASE_BYTES :: 4 + 2 * 32 + 2 * 32
ERC1155_BALANCE_OF_BATCH_ELEMENT_BYTES :: 2 * 32
ERC1155_URI_CALLDATA_BYTES :: 4 + 32
ERC1155_SAFE_TRANSFER_FROM_BASE_BYTES :: 4 + 5 * 32 + 32

@(private)
ERC1155_BALANCE_OF_SELECTOR :: [4]u8{0x00, 0xfd, 0xd5, 0x8e}

@(private)
ERC1155_BALANCE_OF_BATCH_SELECTOR :: [4]u8{0x4e, 0x12, 0x73, 0xf4}

@(private)
ERC1155_URI_SELECTOR :: [4]u8{0x0e, 0x89, 0x34, 0x1c}

@(private)
ERC1155_SAFE_TRANSFER_FROM_SELECTOR :: [4]u8{0xf2, 0x42, 0x43, 0x2a}

// ERC-1155 helpers. Low-level calldata builders and decoders require no
// Client; high-level reads use eth_call and the transfer helpers build a
// Tx_Request or send it through the client's signer.

@(private, require_results)
e1155_batch_total_bytes :: proc(count: int) -> (int, Error) {
	if count < 0 ||
		count > (max(int) - ERC1155_BALANCE_OF_BATCH_BASE_BYTES) /
			ERC1155_BALANCE_OF_BATCH_ELEMENT_BYTES {
		return 0, Error(abi.Error.Out_Of_Range)
	}
	return ERC1155_BALANCE_OF_BATCH_BASE_BYTES + count * ERC1155_BALANCE_OF_BATCH_ELEMENT_BYTES, nil
}

@(private, require_results)
e1155_safe_transfer_total :: proc(data_len: int) -> (int, Error) {
	span, serr := abi.word_bytes_span(data_len)
	if serr != .None {
		return 0, Error(serr)
	}
	total, terr := abi.word_add_len(4 + 5 * 32, span)
	if terr != .None {
		return 0, Error(terr)
	}
	return total, nil
}

@(require_results)
erc1155_balance_of_calldata_buf :: proc(
	account: types.Address,
	id: types.U256,
	dst: []u8,
) -> (out: []u8, err: Error) {
	w := abi.word_writer_init(dst, ERC1155_BALANCE_OF_CALLDATA_BYTES) or_return
	abi.word_put_selector(&w, ERC1155_BALANCE_OF_SELECTOR)
	abi.word_put_address(&w, account)
	abi.word_put_u256(&w, id)
	return e20w_finish(&w)
}

@(require_results)
erc1155_balance_of_batch_calldata_buf :: proc(
	accounts: []types.Address,
	ids: []types.U256,
	dst: []u8,
) -> (out: []u8, err: Error) {
	if len(accounts) != len(ids) {
		return nil, Error(Client_Error.Invalid_Params)
	}
	total, terr := e1155_batch_total_bytes(len(accounts))
	if terr != nil {
		return nil, terr
	}
	write_bytes := len(accounts) * size_of(types.U256)
	if nft_wire_ranges_overlap(
		raw_data(accounts), write_bytes, raw_data(dst), len(dst),
	) || nft_wire_ranges_overlap(
		raw_data(ids), write_bytes, raw_data(dst), len(dst),
	) {
		return nil, Error(Client_Error.Invalid_Params)
	}
	w := abi.word_writer_init(dst, total) or_return
	abi.word_put_selector(&w, ERC1155_BALANCE_OF_BATCH_SELECTOR)
	abi.word_put_u64(&w, 64)
	abi.word_put_u64(&w, 96 + u64(len(accounts)) * 32)
	abi.word_put_u64(&w, u64(len(accounts)))
	for account in accounts {
		abi.word_put_address(&w, account)
	}
	abi.word_put_u64(&w, u64(len(ids)))
	for id in ids {
		abi.word_put_u256(&w, id)
	}
	return e20w_finish(&w)
}

@(require_results)
erc1155_uri_calldata_buf :: proc(id: types.U256, dst: []u8) -> (out: []u8, err: Error) {
	w := abi.word_writer_init(dst, ERC1155_URI_CALLDATA_BYTES) or_return
	abi.word_put_selector(&w, ERC1155_URI_SELECTOR)
	abi.word_put_u256(&w, id)
	return e20w_finish(&w)
}

@(require_results)
erc1155_safe_transfer_from_calldata_buf :: proc(
	from: types.Address,
	to: types.Address,
	id: types.U256,
	amount: types.U256,
	data: []u8,
	dst: []u8,
) -> (out: []u8, err: Error) {
	total, terr := e1155_safe_transfer_total(len(data))
	if terr != nil {
		return nil, terr
	}
	if nft_wire_ranges_overlap(raw_data(data), len(data), raw_data(dst), len(dst)) {
		return nil, Error(Client_Error.Invalid_Params)
	}
	w := abi.word_writer_init(dst, total) or_return
	abi.word_put_selector(&w, ERC1155_SAFE_TRANSFER_FROM_SELECTOR)
	abi.word_put_address(&w, from)
	abi.word_put_address(&w, to)
	abi.word_put_u256(&w, id)
	abi.word_put_u256(&w, amount)
	abi.word_put_u64(&w, 160)
	abi.word_put_bytes(&w, data)
	return e20w_finish(&w)
}

@(require_results)
erc1155_balance_of_calldata :: proc(
	account: types.Address,
	id: types.U256,
	allocator := context.allocator,
) -> ([]u8, Error) {
	data, aerr := alloc_calldata(ERC1155_BALANCE_OF_CALLDATA_BYTES, allocator)
	if aerr != nil {
		return nil, aerr
	}
	return erc1155_balance_of_calldata_buf(account, id, data)
}

@(require_results)
erc1155_balance_of_batch_calldata :: proc(
	accounts: []types.Address,
	ids: []types.U256,
	allocator := context.allocator,
) -> ([]u8, Error) {
	if len(accounts) != len(ids) {
		return nil, Error(Client_Error.Invalid_Params)
	}
	total, terr := e1155_batch_total_bytes(len(accounts))
	if terr != nil {
		return nil, terr
	}
	data, aerr := make([]u8, total, allocator)
	if aerr != nil {
		return nil, Error(Client_Error.Alloc_Failed)
	}
	return erc1155_balance_of_batch_calldata_buf(accounts, ids, data)
}

@(require_results)
erc1155_uri_calldata :: proc(id: types.U256, allocator := context.allocator) -> ([]u8, Error) {
	data, aerr := alloc_calldata(ERC1155_URI_CALLDATA_BYTES, allocator)
	if aerr != nil {
		return nil, aerr
	}
	return erc1155_uri_calldata_buf(id, data)
}

@(require_results)
erc1155_safe_transfer_from_calldata :: proc(
	from: types.Address,
	to: types.Address,
	id: types.U256,
	amount: types.U256,
	data: []u8,
	allocator := context.allocator,
) -> ([]u8, Error) {
	total, terr := e1155_safe_transfer_total(len(data))
	if terr != nil {
		return nil, terr
	}
	buf, aerr := alloc_calldata(total, allocator)
	if aerr != nil {
		return nil, aerr
	}
	return erc1155_safe_transfer_from_calldata_buf(from, to, id, amount, data, buf)
}

@(require_results)
erc1155_decode_balance_of :: proc(data: []u8, allocator := context.allocator) -> (types.U256, Error) {
	return decode_single_u256(data, allocator)
}

@(require_results)
erc1155_decode_balance_of_batch :: proc(
	data: []u8,
	allocator := context.allocator,
) -> (out: []types.U256, err: Error) {
	r := abi.word_reader_init(data)
	if nerr := abi.word_reader_need(&r, abi.WORD_BYTES); nerr != .None {
		return nil, Error(nerr)
	}
	target := abi.word_reader_offset(&r, abi.WORD_BYTES) or_return
	arr := abi.word_reader_at(data, 0, target)
	count := abi.word_reader_array_len(&arr, 1, false) or_return
	result, aerr := make([]types.U256, count, allocator)
	if aerr != nil {
		return nil, Error(abi.Error.Alloc_Failed)
	}
	for i in 0 ..< count {
		value, verr := abi.word_reader_uint(&arr, 256)
		if verr != .None {
			delete(result, allocator)
			return nil, Error(verr)
		}
		result[i] = value
	}
	return result, nil
}

@(require_results)
erc1155_decode_uri :: proc(data: []u8, allocator := context.allocator) -> (string, Error) {
	return decode_single_string(data, allocator)
}

@(require_results)
erc1155_balance_of :: proc(
	c: ^Client,
	token: types.Address,
	account: types.Address,
	id: types.U256,
	block: rpc.Block_Tag = rpc.Block_Tag_Name.Latest,
	allocator := context.allocator,
) -> (types.U256, Error) {
	data, err := erc1155_balance_of_calldata(account, id, allocator)
	if err != nil {
		return {}, err
	}
	return call_u256(c, token, data, block, allocator)
}

@(require_results)
erc1155_balance_of_batch :: proc(
	c: ^Client,
	token: types.Address,
	accounts: []types.Address,
	ids: []types.U256,
	block: rpc.Block_Tag = rpc.Block_Tag_Name.Latest,
	allocator := context.allocator,
) -> ([]types.U256, Error) {
	data, err := erc1155_balance_of_batch_calldata(accounts, ids, allocator)
	if err != nil {
		return nil, err
	}
	defer if len(data) > 0 {
		delete(data, allocator)
	}
	ret, rerr := call_raw_result(c, token, data, block, allocator)
	if rerr != nil {
		return nil, rerr
	}
	defer if len(ret) > 0 {
		delete(ret, allocator)
	}
	return erc1155_decode_balance_of_batch(ret, allocator)
}

@(require_results)
erc1155_uri :: proc(
	c: ^Client,
	token: types.Address,
	id: types.U256,
	block: rpc.Block_Tag = rpc.Block_Tag_Name.Latest,
	allocator := context.allocator,
) -> (string, Error) {
	data, err := erc1155_uri_calldata(id, allocator)
	if err != nil {
		return "", err
	}
	return call_string(c, token, data, block, allocator)
}

@(require_results)
erc1155_safe_transfer_from_request :: proc(
	token: types.Address,
	from: types.Address,
	to: types.Address,
	id: types.U256,
	amount: types.U256,
	data: []u8,
	allocator := context.allocator,
) -> (Tx_Request, Error) {
	calldata, err := erc1155_safe_transfer_from_calldata(
		from, to, id, amount, data, allocator,
	)
	if err != nil {
		return {}, err
	}
	return Tx_Request{to = token, data = calldata}, nil
}

@(require_results)
erc1155_safe_transfer_from :: proc(
	c: ^Client,
	token: types.Address,
	from: types.Address,
	to: types.Address,
	id: types.U256,
	amount: types.U256,
	data: []u8,
	allocator := context.allocator,
) -> (types.Hash, Error) {
	req, rerr := erc1155_safe_transfer_from_request(
		token, from, to, id, amount, data, allocator,
	)
	if rerr != nil {
		return {}, rerr
	}
	defer tx_request_destroy(&req, allocator)
	return send_tx(c, req, allocator)
}
