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
decode_single_u256 :: proc(data: []u8, allocator: runtime.Allocator) -> (out: types.U256, err: Error) {
	_ = allocator
	r := abi.word_reader_init(data)
	out = abi.word_reader_uint(&r, 256) or_return
	return out, nil
}

@(private, require_results)
decode_single_address :: proc(data: []u8, allocator: runtime.Allocator) -> (out: types.Address, err: Error) {
	_ = allocator
	r := abi.word_reader_init(data)
	out = abi.word_reader_address(&r) or_return
	return out, nil
}

@(private, require_results)
decode_single_string :: proc(data: []u8, allocator: runtime.Allocator) -> (out: string, err: Error) {
	r := abi.word_reader_init(data)
	offset := abi.word_reader_offset(&r, abi.WORD_BYTES) or_return
	tail := abi.word_reader_at(data, offset, offset)
	view := abi.word_reader_string(&tail) or_return
	if len(view) == 0 {
		return "", nil
	}
	buf, aerr := make([]u8, len(view), allocator)
	if aerr != nil {
		return "", Error(abi.Error.Alloc_Failed)
	}
	copy(buf, transmute([]u8)view)
	return string(buf), nil
}

@(private, require_results)
call_raw_result :: proc(
	c: ^Client,
	token: types.Address,
	calldata: []u8,
	block: rpc.Block_Tag,
	allocator: runtime.Allocator,
) -> (ret: []u8, err: Error) {
	if c == nil {
		return nil, Error(Client_Error.Null_Client)
	}
	raw, rerr := rpc.call(
		&c.rpc,
		rpc.Call_Request{to = token, data = calldata},
		block,
		allocator,
	)
	if rerr != nil {
		return nil, map_call_error(rerr, allocator)
	}
	return raw, nil
}

@(private, require_results)
call_u256 :: proc(
	c: ^Client,
	token: types.Address,
	calldata: []u8,
	block: rpc.Block_Tag,
	allocator: runtime.Allocator,
) -> (out: types.U256, err: Error) {
	defer if len(calldata) > 0 {
		delete(calldata, allocator)
	}
	ret, rerr := call_raw_result(c, token, calldata, block, allocator)
	if rerr != nil {
		return {}, rerr
	}
	defer if len(ret) > 0 {
		delete(ret, allocator)
	}
	return decode_single_u256(ret, allocator)
}

@(private, require_results)
call_address :: proc(
	c: ^Client,
	token: types.Address,
	calldata: []u8,
	block: rpc.Block_Tag,
	allocator: runtime.Allocator,
) -> (out: types.Address, err: Error) {
	defer if len(calldata) > 0 {
		delete(calldata, allocator)
	}
	ret, rerr := call_raw_result(c, token, calldata, block, allocator)
	if rerr != nil {
		return {}, rerr
	}
	defer if len(ret) > 0 {
		delete(ret, allocator)
	}
	return decode_single_address(ret, allocator)
}

@(private, require_results)
call_string :: proc(
	c: ^Client,
	token: types.Address,
	calldata: []u8,
	block: rpc.Block_Tag,
	allocator: runtime.Allocator,
) -> (out: string, err: Error) {
	defer if len(calldata) > 0 {
		delete(calldata, allocator)
	}
	ret, rerr := call_raw_result(c, token, calldata, block, allocator)
	if rerr != nil {
		return "", rerr
	}
	defer if len(ret) > 0 {
		delete(ret, allocator)
	}
	return decode_single_string(ret, allocator)
}

@(private, require_results)
address_to_topic :: proc(addr: types.Address) -> types.Hash {
	h: types.Hash
	a := addr
	copy(h[12:], a[:])
	return h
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

@(private, require_results)
erc20_event_value :: proc(data: []u8) -> (types.U256, Error) {
	if len(data) < 32 {
		return {}, Error(abi.Error.Input_Too_Short)
	}
	if len(data) > 32 {
		return {}, Error(abi.Error.Invalid_Length)
	}
	r := abi.word_reader_init(data)
	value, verr := abi.word_reader_uint(&r, 256)
	if verr != .None {
		return {}, Error(verr)
	}
	return value, nil
}

// erc20_decode_transfer_log decodes Transfer logs without heap allocation:
// exact three topics, padded from/to topics and one 32-byte value word.
@(require_results)
erc20_decode_transfer_log :: proc(log: rpc.Log, allocator := context.allocator) -> (ERC20_Transfer, Error) {
	_ = allocator
	if terr := nft_event_check_topic(log, erc20_transfer_topic(), 3); terr != nil {
		return {}, terr
	}
	from, ferr := nft_event_topic_address(log.topics[1])
	if ferr != nil {
		return {}, ferr
	}
	to, terr := nft_event_topic_address(log.topics[2])
	if terr != nil {
		return {}, terr
	}
	value, verr := erc20_event_value(log.data)
	if verr != nil {
		return {}, verr
	}
	return ERC20_Transfer{from = from, to = to, value = value}, nil
}

// erc20_decode_approval_log decodes Approval logs without heap allocation:
// exact three topics, padded owner/spender topics and one 32-byte value word.
@(require_results)
erc20_decode_approval_log :: proc(log: rpc.Log, allocator := context.allocator) -> (ERC20_Approval, Error) {
	_ = allocator
	if terr := nft_event_check_topic(log, erc20_approval_topic(), 3); terr != nil {
		return {}, terr
	}
	owner, oerr := nft_event_topic_address(log.topics[1])
	if oerr != nil {
		return {}, oerr
	}
	spender, serr := nft_event_topic_address(log.topics[2])
	if serr != nil {
		return {}, serr
	}
	value, verr := erc20_event_value(log.data)
	if verr != nil {
		return {}, verr
	}
	return ERC20_Approval{owner = owner, spender = spender, value = value}, nil
}
