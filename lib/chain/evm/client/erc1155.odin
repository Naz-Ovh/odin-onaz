package client

import abi "onaz:chain/evm/abi"
import rpc "onaz:chain/evm/rpc"
import types "onaz:chain/evm/types"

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

@(require_results)
erc1155_balance_of_calldata :: proc(
	account: types.Address,
	id: types.U256,
	allocator := context.allocator,
) -> ([]u8, Error) {
	param_types := [2]abi.Abi_Type{abi.Type_Address{}, abi.Type_Uint{bits = 256}}
	values := [2]abi.Abi_Value{
		abi.Abi_Value(abi.Val_Address{value = account}),
		abi.Abi_Value(abi.Val_Uint{value = id}),
	}
	data, err := abi.encode_call_selector(ERC1155_BALANCE_OF_SELECTOR, param_types[:], values[:], allocator)
	if err != .None {
		return nil, Error(err)
	}
	return data, nil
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
	account_items, aerr := make([]abi.Abi_Value, len(accounts), allocator)
	if aerr != nil {
		return nil, Error(Client_Error.Alloc_Failed)
	}
	defer delete(account_items, allocator)
	for account, i in accounts {
		account_items[i] = abi.Abi_Value(abi.Val_Address{value = account})
	}
	id_items, ierr := make([]abi.Abi_Value, len(ids), allocator)
	if ierr != nil {
		return nil, Error(Client_Error.Alloc_Failed)
	}
	defer delete(id_items, allocator)
	for id, i in ids {
		id_items[i] = abi.Abi_Value(abi.Val_Uint{value = id})
	}
	addr_elem := abi.Abi_Type(abi.Type_Address{})
	uint_elem := abi.Abi_Type(abi.Type_Uint{bits = 256})
	param_types := [2]abi.Abi_Type{
		abi.Abi_Type(abi.Type_Array{elem = &addr_elem}),
		abi.Abi_Type(abi.Type_Array{elem = &uint_elem}),
	}
	values := [2]abi.Abi_Value{
		abi.Abi_Value(abi.Val_Array{items = account_items}),
		abi.Abi_Value(abi.Val_Array{items = id_items}),
	}
	data, err := abi.encode_call_selector(ERC1155_BALANCE_OF_BATCH_SELECTOR, param_types[:], values[:], allocator)
	if err != .None {
		return nil, Error(err)
	}
	return data, nil
}

@(require_results)
erc1155_uri_calldata :: proc(id: types.U256, allocator := context.allocator) -> ([]u8, Error) {
	param_types := [1]abi.Abi_Type{abi.Type_Uint{bits = 256}}
	values := [1]abi.Abi_Value{abi.Abi_Value(abi.Val_Uint{value = id})}
	data, err := abi.encode_call_selector(ERC1155_URI_SELECTOR, param_types[:], values[:], allocator)
	if err != .None {
		return nil, Error(err)
	}
	return data, nil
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
	param_types := [5]abi.Abi_Type{
		abi.Type_Address{},
		abi.Type_Address{},
		abi.Type_Uint{bits = 256},
		abi.Type_Uint{bits = 256},
		abi.Type_Bytes{},
	}
	values := [5]abi.Abi_Value{
		abi.Abi_Value(abi.Val_Address{value = from}),
		abi.Abi_Value(abi.Val_Address{value = to}),
		abi.Abi_Value(abi.Val_Uint{value = id}),
		abi.Abi_Value(abi.Val_Uint{value = amount}),
		abi.Abi_Value(abi.Val_Bytes{data = data}),
	}
	encoded, err := abi.encode_call_selector(
		ERC1155_SAFE_TRANSFER_FROM_SELECTOR,
		param_types[:],
		values[:],
		allocator,
	)
	if err != .None {
		return nil, Error(err)
	}
	return encoded, nil
}

@(require_results)
erc1155_decode_balance_of :: proc(data: []u8, allocator := context.allocator) -> (types.U256, Error) {
	return decode_single_u256(data, allocator)
}

@(require_results)
erc1155_decode_balance_of_batch :: proc(
	data: []u8,
	allocator := context.allocator,
) -> ([]types.U256, Error) {
	uint_elem := abi.Abi_Type(abi.Type_Uint{bits = 256})
	param_types := [1]abi.Abi_Type{abi.Abi_Type(abi.Type_Array{elem = &uint_elem})}
	vals, err := abi.decode_params(param_types[:], data, allocator)
	if err != .None {
		return nil, Error(err)
	}
	defer abi.values_destroy(vals, allocator)
	arr, ok := vals[0].(abi.Val_Array)
	if !ok {
		return nil, Error(abi.Error.Type_Mismatch)
	}
	out, aerr := make([]types.U256, len(arr.items), allocator)
	if aerr != nil {
		return nil, Error(Client_Error.Alloc_Failed)
	}
	for item, i in arr.items {
		v, vok := item.(abi.Val_Uint)
		if !vok {
			delete(out, allocator)
			return nil, Error(abi.Error.Type_Mismatch)
		}
		out[i] = v.value
	}
	return out, nil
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
	defer delete(data, allocator)
	uint_elem := abi.Abi_Type(abi.Type_Uint{bits = 256})
	return_types := [1]abi.Abi_Type{abi.Abi_Type(abi.Type_Array{elem = &uint_elem})}
	vals, vserr := call_contract_calldata(c, token, data, return_types[:], block, allocator)
	if vserr != nil {
		return nil, vserr
	}
	defer abi.values_destroy(vals, allocator)
	arr, ok := vals[0].(abi.Val_Array)
	if !ok {
		return nil, Error(abi.Error.Type_Mismatch)
	}
	out, aerr := make([]types.U256, len(arr.items), allocator)
	if aerr != nil {
		return nil, Error(Client_Error.Alloc_Failed)
	}
	for item, i in arr.items {
		v, vok := item.(abi.Val_Uint)
		if !vok {
			delete(out, allocator)
			return nil, Error(abi.Error.Type_Mismatch)
		}
		out[i] = v.value
	}
	return out, nil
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
	calldata, err := erc1155_safe_transfer_from_calldata(from, to, id, amount, data, allocator)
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
	req, rerr := erc1155_safe_transfer_from_request(token, from, to, id, amount, data, allocator)
	if rerr != nil {
		return {}, rerr
	}
	defer tx_request_destroy(&req, allocator)
	return send_tx(c, req, allocator)
}
