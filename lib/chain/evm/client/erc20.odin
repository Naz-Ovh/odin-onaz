package client

import "base:runtime"
import abi "onaz:chain/evm/abi"
import rpc "onaz:chain/evm/rpc"
import types "onaz:chain/evm/types"

// ERC-20 helpers. Low-level calldata builders and log decoders work
// without a Client; high-level reads use eth_call directly and the
// transfer/approve/transferFrom helpers return either a Tx_Request or
// send a transaction through the client's signer.

@(private, require_results)
encode_call_no_args :: proc(signature: string, allocator: runtime.Allocator) -> ([]u8, Error) {
	data, err := abi.encode_call(signature, nil, nil, allocator)
	if err != .None {
		return nil, Error(err)
	}
	return data, nil
}

@(private, require_results)
decode_single_u256 :: proc(data: []u8, allocator: runtime.Allocator) -> (types.U256, Error) {
	param_types := [1]abi.Abi_Type{abi.Type_Uint{bits = 256}}
	vals, err := abi.decode_params(param_types[:], data, allocator)
	if err != .None {
		return {}, Error(err)
	}
	defer abi.values_destroy(vals, allocator)
	v, ok := vals[0].(abi.Val_Uint)
	if !ok {
		return {}, Error(abi.Error.Type_Mismatch)
	}
	return v.value, nil
}

@(private, require_results)
decode_single_address :: proc(data: []u8, allocator: runtime.Allocator) -> (types.Address, Error) {
	param_types := [1]abi.Abi_Type{abi.Type_Address{}}
	vals, err := abi.decode_params(param_types[:], data, allocator)
	if err != .None {
		return {}, Error(err)
	}
	defer abi.values_destroy(vals, allocator)
	v, ok := vals[0].(abi.Val_Address)
	if !ok {
		return {}, Error(abi.Error.Type_Mismatch)
	}
	return v.value, nil
}

@(private, require_results)
decode_single_string :: proc(data: []u8, allocator: runtime.Allocator) -> (string, Error) {
	param_types := [1]abi.Abi_Type{abi.Type_String{}}
	vals, err := abi.decode_params(param_types[:], data, allocator)
	if err != .None {
		return "", Error(err)
	}
	v, ok := vals[0].(abi.Val_String)
	if !ok {
		abi.values_destroy(vals, allocator)
		return "", Error(abi.Error.Type_Mismatch)
	}
	out := v.value
	vals[0] = abi.Val_Uint{}
	abi.values_destroy(vals, allocator)
	return out, nil
}

@(private, require_results)
take_single_string :: proc(vals: []abi.Abi_Value, allocator: runtime.Allocator) -> (string, Error) {
	if len(vals) != 1 {
		abi.values_destroy(vals, allocator)
		return "", Error(abi.Error.Type_Mismatch)
	}
	v, ok := vals[0].(abi.Val_String)
	if !ok {
		abi.values_destroy(vals, allocator)
		return "", Error(abi.Error.Type_Mismatch)
	}
	out := v.value
	vals[0] = abi.Val_Uint{}
	abi.values_destroy(vals, allocator)
	return out, nil
}

@(private, require_results)
call_u256 :: proc(
	c: ^Client,
	token: types.Address,
	calldata: []u8,
	block: rpc.Block_Tag,
	allocator: runtime.Allocator,
) -> (types.U256, Error) {
	defer if len(calldata) > 0 {
		delete(calldata, allocator)
	}
	return_types := [1]abi.Abi_Type{abi.Type_Uint{bits = 256}}
	vals, err := call_contract_calldata(c, token, calldata, return_types[:], block, allocator)
	if err != nil {
		return {}, err
	}
	defer abi.values_destroy(vals, allocator)
	v, ok := vals[0].(abi.Val_Uint)
	if !ok {
		return {}, Error(abi.Error.Type_Mismatch)
	}
	return v.value, nil
}

@(private, require_results)
call_address :: proc(
	c: ^Client,
	token: types.Address,
	calldata: []u8,
	block: rpc.Block_Tag,
	allocator: runtime.Allocator,
) -> (types.Address, Error) {
	defer if len(calldata) > 0 {
		delete(calldata, allocator)
	}
	return_types := [1]abi.Abi_Type{abi.Type_Address{}}
	vals, err := call_contract_calldata(c, token, calldata, return_types[:], block, allocator)
	if err != nil {
		return {}, err
	}
	defer abi.values_destroy(vals, allocator)
	v, ok := vals[0].(abi.Val_Address)
	if !ok {
		return {}, Error(abi.Error.Type_Mismatch)
	}
	return v.value, nil
}

@(private, require_results)
call_string :: proc(
	c: ^Client,
	token: types.Address,
	calldata: []u8,
	block: rpc.Block_Tag,
	allocator: runtime.Allocator,
) -> (string, Error) {
	defer if len(calldata) > 0 {
		delete(calldata, allocator)
	}
	return_types := [1]abi.Abi_Type{abi.Type_String{}}
	vals, err := call_contract_calldata(c, token, calldata, return_types[:], block, allocator)
	if err != nil {
		return "", err
	}
	return take_single_string(vals, allocator)
}

@(private, require_results)
address_to_topic :: proc(addr: types.Address) -> types.Hash {
	h: types.Hash
	a := addr
	copy(h[12:], a[:])
	return h
}

// --- Low-level calldata builders (no Client required) ---

@(require_results)
erc20_name_calldata :: proc(allocator := context.allocator) -> ([]u8, Error) {
	return encode_call_no_args("name()", allocator)
}

@(require_results)
erc20_symbol_calldata :: proc(allocator := context.allocator) -> ([]u8, Error) {
	return encode_call_no_args("symbol()", allocator)
}

@(require_results)
erc20_decimals_calldata :: proc(allocator := context.allocator) -> ([]u8, Error) {
	return encode_call_no_args("decimals()", allocator)
}

@(require_results)
erc20_total_supply_calldata :: proc(allocator := context.allocator) -> ([]u8, Error) {
	return encode_call_no_args("totalSupply()", allocator)
}

@(require_results)
erc20_balance_of_calldata :: proc(owner: types.Address, allocator := context.allocator) -> ([]u8, Error) {
	param_types := [1]abi.Abi_Type{abi.Type_Address{}}
	values := [1]abi.Abi_Value{abi.Abi_Value(abi.Val_Address{value = owner})}
	data, err := abi.encode_call("balanceOf(address)", param_types[:], values[:], allocator)
	if err != .None {
		return nil, Error(err)
	}
	return data, nil
}

@(require_results)
erc20_allowance_calldata :: proc(
	owner: types.Address,
	spender: types.Address,
	allocator := context.allocator,
) -> ([]u8, Error) {
	param_types := [2]abi.Abi_Type{abi.Type_Address{}, abi.Type_Address{}}
	values := [2]abi.Abi_Value{
		abi.Abi_Value(abi.Val_Address{value = owner}),
		abi.Abi_Value(abi.Val_Address{value = spender}),
	}
	data, err := abi.encode_call("allowance(address,address)", param_types[:], values[:], allocator)
	if err != .None {
		return nil, Error(err)
	}
	return data, nil
}

@(require_results)
erc20_transfer_calldata :: proc(
	to: types.Address,
	amount: types.U256,
	allocator := context.allocator,
) -> ([]u8, Error) {
	param_types := [2]abi.Abi_Type{abi.Type_Address{}, abi.Type_Uint{bits = 256}}
	values := [2]abi.Abi_Value{
		abi.Abi_Value(abi.Val_Address{value = to}),
		abi.Abi_Value(abi.Val_Uint{value = amount}),
	}
	data, err := abi.encode_call("transfer(address,uint256)", param_types[:], values[:], allocator)
	if err != .None {
		return nil, Error(err)
	}
	return data, nil
}

@(require_results)
erc20_approve_calldata :: proc(
	spender: types.Address,
	amount: types.U256,
	allocator := context.allocator,
) -> ([]u8, Error) {
	param_types := [2]abi.Abi_Type{abi.Type_Address{}, abi.Type_Uint{bits = 256}}
	values := [2]abi.Abi_Value{
		abi.Abi_Value(abi.Val_Address{value = spender}),
		abi.Abi_Value(abi.Val_Uint{value = amount}),
	}
	data, err := abi.encode_call("approve(address,uint256)", param_types[:], values[:], allocator)
	if err != .None {
		return nil, Error(err)
	}
	return data, nil
}

@(require_results)
erc20_transfer_from_calldata :: proc(
	from: types.Address,
	to: types.Address,
	amount: types.U256,
	allocator := context.allocator,
) -> ([]u8, Error) {
	param_types := [3]abi.Abi_Type{abi.Type_Address{}, abi.Type_Address{}, abi.Type_Uint{bits = 256}}
	values := [3]abi.Abi_Value{
		abi.Abi_Value(abi.Val_Address{value = from}),
		abi.Abi_Value(abi.Val_Address{value = to}),
		abi.Abi_Value(abi.Val_Uint{value = amount}),
	}
	data, err := abi.encode_call("transferFrom(address,address,uint256)", param_types[:], values[:], allocator)
	if err != .None {
		return nil, Error(err)
	}
	return data, nil
}

// --- High-level reads ---

@(require_results)
erc20_name :: proc(
	c: ^Client,
	token: types.Address,
	block: rpc.Block_Tag = rpc.Block_Tag_Name.Latest,
	allocator := context.allocator,
) -> (string, Error) {
	data, err := erc20_name_calldata(allocator)
	if err != nil {
		return "", err
	}
	return call_string(c, token, data, block, allocator)
}

@(require_results)
erc20_symbol :: proc(
	c: ^Client,
	token: types.Address,
	block: rpc.Block_Tag = rpc.Block_Tag_Name.Latest,
	allocator := context.allocator,
) -> (string, Error) {
	data, err := erc20_symbol_calldata(allocator)
	if err != nil {
		return "", err
	}
	return call_string(c, token, data, block, allocator)
}

@(require_results)
erc20_decimals :: proc(
	c: ^Client,
	token: types.Address,
	block: rpc.Block_Tag = rpc.Block_Tag_Name.Latest,
	allocator := context.allocator,
) -> (u8, Error) {
	data, err := erc20_decimals_calldata(allocator)
	if err != nil {
		return 0, err
	}
	v, verr := call_u256(c, token, data, block, allocator)
	if verr != nil {
		return 0, verr
	}
	dec, derr := types.u256_to_u64(v)
	if derr != .None || dec > 255 {
		return 0, Error(types.Error.Overflow)
	}
	return u8(dec), nil
}

@(require_results)
erc20_total_supply :: proc(
	c: ^Client,
	token: types.Address,
	block: rpc.Block_Tag = rpc.Block_Tag_Name.Latest,
	allocator := context.allocator,
) -> (types.U256, Error) {
	data, err := erc20_total_supply_calldata(allocator)
	if err != nil {
		return {}, err
	}
	return call_u256(c, token, data, block, allocator)
}

@(require_results)
erc20_balance_of :: proc(
	c: ^Client,
	token: types.Address,
	owner: types.Address,
	block: rpc.Block_Tag = rpc.Block_Tag_Name.Latest,
	allocator := context.allocator,
) -> (types.U256, Error) {
	data, err := erc20_balance_of_calldata(owner, allocator)
	if err != nil {
		return {}, err
	}
	return call_u256(c, token, data, block, allocator)
}

@(require_results)
erc20_allowance :: proc(
	c: ^Client,
	token: types.Address,
	owner: types.Address,
	spender: types.Address,
	block: rpc.Block_Tag = rpc.Block_Tag_Name.Latest,
	allocator := context.allocator,
) -> (types.U256, Error) {
	data, err := erc20_allowance_calldata(owner, spender, allocator)
	if err != nil {
		return {}, err
	}
	return call_u256(c, token, data, block, allocator)
}

// --- Transaction request builders and send helpers ---

@(require_results)
erc20_transfer_request :: proc(
	token: types.Address,
	to: types.Address,
	amount: types.U256,
	allocator := context.allocator,
) -> (Tx_Request, Error) {
	data, err := erc20_transfer_calldata(to, amount, allocator)
	if err != nil {
		return {}, err
	}
	return Tx_Request{to = token, data = data}, nil
}

@(require_results)
erc20_approve_request :: proc(
	token: types.Address,
	spender: types.Address,
	amount: types.U256,
	allocator := context.allocator,
) -> (Tx_Request, Error) {
	data, err := erc20_approve_calldata(spender, amount, allocator)
	if err != nil {
		return {}, err
	}
	return Tx_Request{to = token, data = data}, nil
}

@(require_results)
erc20_transfer_from_request :: proc(
	token: types.Address,
	from: types.Address,
	to: types.Address,
	amount: types.U256,
	allocator := context.allocator,
) -> (Tx_Request, Error) {
	data, err := erc20_transfer_from_calldata(from, to, amount, allocator)
	if err != nil {
		return {}, err
	}
	return Tx_Request{to = token, data = data}, nil
}

@(require_results)
erc20_transfer :: proc(
	c: ^Client,
	token: types.Address,
	to: types.Address,
	amount: types.U256,
	allocator := context.allocator,
) -> (types.Hash, Error) {
	req, rerr := erc20_transfer_request(token, to, amount, allocator)
	if rerr != nil {
		return {}, rerr
	}
	defer tx_request_destroy(&req, allocator)
	return send_tx(c, req, allocator)
}

@(require_results)
erc20_approve :: proc(
	c: ^Client,
	token: types.Address,
	spender: types.Address,
	amount: types.U256,
	allocator := context.allocator,
) -> (types.Hash, Error) {
	req, rerr := erc20_approve_request(token, spender, amount, allocator)
	if rerr != nil {
		return {}, rerr
	}
	defer tx_request_destroy(&req, allocator)
	return send_tx(c, req, allocator)
}

@(require_results)
erc20_transfer_from :: proc(
	c: ^Client,
	token: types.Address,
	from: types.Address,
	to: types.Address,
	amount: types.U256,
	allocator := context.allocator,
) -> (types.Hash, Error) {
	req, rerr := erc20_transfer_from_request(token, from, to, amount, allocator)
	if rerr != nil {
		return {}, rerr
	}
	defer tx_request_destroy(&req, allocator)
	return send_tx(c, req, allocator)
}

// --- Logs ---

ERC20_Transfer :: struct {
	from:  types.Address,
	to:    types.Address,
	value: types.U256,
}

ERC20_Approval :: struct {
	owner:   types.Address,
	spender: types.Address,
	value:   types.U256,
}

erc20_transfer_topic :: proc() -> types.Hash {
	return abi.event_topic("Transfer(address,address,uint256)")
}

erc20_approval_topic :: proc() -> types.Hash {
	return abi.event_topic("Approval(address,address,uint256)")
}

// erc20_transfer_filter builds a Log_Filter for Transfer events, optionally
// constrained by token address, indexed from and indexed to. Release
// filter.topics with log_filter_destroy.
@(require_results)
erc20_transfer_filter :: proc(
	token: Maybe(types.Address) = nil,
	from: Maybe(types.Address) = nil,
	to: Maybe(types.Address) = nil,
	allocator := context.allocator,
) -> (rpc.Log_Filter, Error) {
	count := 1
	if _, ok := from.?; ok {
		count = 2
	}
	if _, ok := to.?; ok {
		count = 3
	}
	topics, aerr := make([]Maybe(types.Hash), count, allocator)
	if aerr != nil {
		return {}, Error(Client_Error.Alloc_Failed)
	}
	topics[0] = erc20_transfer_topic()
	if addr, ok := from.?; ok {
		topics[1] = address_to_topic(addr)
	}
	if addr, ok := to.?; ok {
		topics[2] = address_to_topic(addr)
	}
	filter := rpc.Log_Filter{address = token, topics = topics}
	return filter, nil
}

// erc20_approval_filter builds a Log_Filter for Approval events. Release
// filter.topics with log_filter_destroy.
@(require_results)
erc20_approval_filter :: proc(
	token: Maybe(types.Address) = nil,
	owner: Maybe(types.Address) = nil,
	spender: Maybe(types.Address) = nil,
	allocator := context.allocator,
) -> (rpc.Log_Filter, Error) {
	count := 1
	if _, ok := owner.?; ok {
		count = 2
	}
	if _, ok := spender.?; ok {
		count = 3
	}
	topics, aerr := make([]Maybe(types.Hash), count, allocator)
	if aerr != nil {
		return {}, Error(Client_Error.Alloc_Failed)
	}
	topics[0] = erc20_approval_topic()
	if addr, ok := owner.?; ok {
		topics[1] = address_to_topic(addr)
	}
	if addr, ok := spender.?; ok {
		topics[2] = address_to_topic(addr)
	}
	filter := rpc.Log_Filter{address = token, topics = topics}
	return filter, nil
}

// log_filter_destroy releases the topics slice owned by a filter built
// with the token filter helpers.
log_filter_destroy :: proc(filter: ^rpc.Log_Filter, allocator := context.allocator) {
	if filter == nil {
		return
	}
	if len(filter.topics) > 0 {
		delete(filter.topics, allocator)
	}
	filter.topics = nil
}

@(require_results)
erc20_decode_transfer_log :: proc(log: rpc.Log, allocator := context.allocator) -> (ERC20_Transfer, Error) {
	event := abi.Abi_Event{
		name = "Transfer",
		inputs = []abi.Abi_Param{
			{name = "from", type = abi.Type_Address{}, indexed = true},
			{name = "to", type = abi.Type_Address{}, indexed = true},
			{name = "value", type = abi.Type_Uint{bits = 256}},
		},
	}
	vals, err := abi.decode_event_log(event, log.topics, log.data, allocator)
	if err != .None {
		return {}, Error(err)
	}
	defer abi.values_destroy(vals, allocator)
	if len(vals) != 3 {
		return {}, Error(abi.Error.Type_Mismatch)
	}
	from_v, ok_from := vals[0].(abi.Val_Address)
	to_v, ok_to := vals[1].(abi.Val_Address)
	value_v, ok_value := vals[2].(abi.Val_Uint)
	if !ok_from || !ok_to || !ok_value {
		return {}, Error(abi.Error.Type_Mismatch)
	}
	return ERC20_Transfer{from = from_v.value, to = to_v.value, value = value_v.value}, nil
}

@(require_results)
erc20_decode_approval_log :: proc(log: rpc.Log, allocator := context.allocator) -> (ERC20_Approval, Error) {
	event := abi.Abi_Event{
		name = "Approval",
		inputs = []abi.Abi_Param{
			{name = "owner", type = abi.Type_Address{}, indexed = true},
			{name = "spender", type = abi.Type_Address{}, indexed = true},
			{name = "value", type = abi.Type_Uint{bits = 256}},
		},
	}
	vals, err := abi.decode_event_log(event, log.topics, log.data, allocator)
	if err != .None {
		return {}, Error(err)
	}
	defer abi.values_destroy(vals, allocator)
	if len(vals) != 3 {
		return {}, Error(abi.Error.Type_Mismatch)
	}
	owner_v, ok_owner := vals[0].(abi.Val_Address)
	spender_v, ok_spender := vals[1].(abi.Val_Address)
	value_v, ok_value := vals[2].(abi.Val_Uint)
	if !ok_owner || !ok_spender || !ok_value {
		return {}, Error(abi.Error.Type_Mismatch)
	}
	return ERC20_Approval{owner = owner_v.value, spender = spender_v.value, value = value_v.value}, nil
}
