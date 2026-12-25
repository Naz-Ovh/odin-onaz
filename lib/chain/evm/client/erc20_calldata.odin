package client

import "base:runtime"
import abi "onaz:chain/evm/abi"
import types "onaz:chain/evm/types"

// ERC-20 calldata builders (no Client required): checked caller-buffer
// forms write through the word writer and allocating forms copy their result.

ERC20_NAME_CALLDATA_BYTES :: 4

ERC20_SYMBOL_CALLDATA_BYTES :: 4

ERC20_DECIMALS_CALLDATA_BYTES :: 4

ERC20_TOTAL_SUPPLY_CALLDATA_BYTES :: 4

ERC20_BALANCE_OF_CALLDATA_BYTES :: 4 + 32

ERC20_ALLOWANCE_CALLDATA_BYTES :: 4 + 2 * 32

ERC20_TRANSFER_CALLDATA_BYTES :: 4 + 2 * 32

ERC20_APPROVE_CALLDATA_BYTES :: 4 + 2 * 32

ERC20_TRANSFER_FROM_CALLDATA_BYTES :: 4 + 3 * 32

@(private)
E20_NAME_SELECTOR :: [4]u8{0x06, 0xfd, 0xde, 0x03}

@(private)
E20_SYMBOL_SELECTOR :: [4]u8{0x95, 0xd8, 0x9b, 0x41}

@(private)
E20_DECIMALS_SELECTOR :: [4]u8{0x31, 0x3c, 0xe5, 0x67}

@(private)
E20_TOTAL_SUPPLY_SELECTOR :: [4]u8{0x18, 0x16, 0x0d, 0xdd}

@(private)
E20_BALANCE_OF_SELECTOR :: [4]u8{0x70, 0xa0, 0x82, 0x31}

@(private)
E20_ALLOWANCE_SELECTOR :: [4]u8{0xdd, 0x62, 0xed, 0x3e}

@(private)
E20_TRANSFER_SELECTOR :: [4]u8{0xa9, 0x05, 0x9c, 0xbb}

@(private)
E20_APPROVE_SELECTOR :: [4]u8{0x09, 0x5e, 0xa7, 0xb3}

@(private)
E20_TRANSFER_FROM_SELECTOR :: [4]u8{0x23, 0xb8, 0x72, 0xdd}

// --- Low-level calldata builders (no Client required) ---

@(require_results)
erc20_name_calldata_buf :: proc(dst: []u8) -> (out: []u8, err: Error) {
	w := abi.word_writer_init(dst, ERC20_NAME_CALLDATA_BYTES) or_return
	abi.word_put_selector(&w, E20_NAME_SELECTOR)
	return e20w_finish(&w)
}

@(require_results)
erc20_symbol_calldata_buf :: proc(dst: []u8) -> (out: []u8, err: Error) {
	w := abi.word_writer_init(dst, ERC20_SYMBOL_CALLDATA_BYTES) or_return
	abi.word_put_selector(&w, E20_SYMBOL_SELECTOR)
	return e20w_finish(&w)
}

@(require_results)
erc20_decimals_calldata_buf :: proc(dst: []u8) -> (out: []u8, err: Error) {
	w := abi.word_writer_init(dst, ERC20_DECIMALS_CALLDATA_BYTES) or_return
	abi.word_put_selector(&w, E20_DECIMALS_SELECTOR)
	return e20w_finish(&w)
}

@(require_results)
erc20_total_supply_calldata_buf :: proc(dst: []u8) -> (out: []u8, err: Error) {
	w := abi.word_writer_init(dst, ERC20_TOTAL_SUPPLY_CALLDATA_BYTES) or_return
	abi.word_put_selector(&w, E20_TOTAL_SUPPLY_SELECTOR)
	return e20w_finish(&w)
}

@(require_results)
erc20_balance_of_calldata_buf :: proc(owner: types.Address, dst: []u8) -> (out: []u8, err: Error) {
	w := abi.word_writer_init(dst, ERC20_BALANCE_OF_CALLDATA_BYTES) or_return
	abi.word_put_selector(&w, E20_BALANCE_OF_SELECTOR)
	abi.word_put_address(&w, owner)
	return e20w_finish(&w)
}

@(require_results)
erc20_allowance_calldata_buf :: proc(
	owner: types.Address,
	spender: types.Address,
	dst: []u8,
) -> (out: []u8, err: Error) {
	w := abi.word_writer_init(dst, ERC20_ALLOWANCE_CALLDATA_BYTES) or_return
	abi.word_put_selector(&w, E20_ALLOWANCE_SELECTOR)
	abi.word_put_address(&w, owner)
	abi.word_put_address(&w, spender)
	return e20w_finish(&w)
}

@(require_results)
erc20_transfer_calldata_buf :: proc(
	to: types.Address,
	amount: types.U256,
	dst: []u8,
) -> (out: []u8, err: Error) {
	w := abi.word_writer_init(dst, ERC20_TRANSFER_CALLDATA_BYTES) or_return
	abi.word_put_selector(&w, E20_TRANSFER_SELECTOR)
	abi.word_put_address(&w, to)
	abi.word_put_u256(&w, amount)
	return e20w_finish(&w)
}

@(require_results)
erc20_approve_calldata_buf :: proc(
	spender: types.Address,
	amount: types.U256,
	dst: []u8,
) -> (out: []u8, err: Error) {
	w := abi.word_writer_init(dst, ERC20_APPROVE_CALLDATA_BYTES) or_return
	abi.word_put_selector(&w, E20_APPROVE_SELECTOR)
	abi.word_put_address(&w, spender)
	abi.word_put_u256(&w, amount)
	return e20w_finish(&w)
}

@(require_results)
erc20_transfer_from_calldata_buf :: proc(
	from: types.Address,
	to: types.Address,
	amount: types.U256,
	dst: []u8,
) -> (out: []u8, err: Error) {
	w := abi.word_writer_init(dst, ERC20_TRANSFER_FROM_CALLDATA_BYTES) or_return
	abi.word_put_selector(&w, E20_TRANSFER_FROM_SELECTOR)
	abi.word_put_address(&w, from)
	abi.word_put_address(&w, to)
	abi.word_put_u256(&w, amount)
	return e20w_finish(&w)
}

@(private, require_results)
e20w_finish :: proc(w: ^abi.Word_Writer) -> (out: []u8, err: Error) {
	res, derr := abi.word_writer_done(w)
	if derr != .None {
		return nil, Error(derr)
	}
	return res, nil
}

@(private, require_results)
alloc_calldata :: proc(size: int, allocator: runtime.Allocator) -> (buf: []u8, err: Error) {
	data, aerr := make([]u8, size, allocator)
	if aerr != nil {
		return nil, Error(abi.Error.Alloc_Failed)
	}
	return data, nil
}

// The _buf builders below take the constant-sized buffer allocated here, so
// word_writer_init cannot see a short dst and its error path is unreachable;
// their result (always the full constant-sized prefix) is returned directly.
@(require_results)
erc20_name_calldata :: proc(allocator := context.allocator) -> ([]u8, Error) {
	data, aerr := alloc_calldata(ERC20_NAME_CALLDATA_BYTES, allocator)
	if aerr != nil {
		return nil, aerr
	}
	return erc20_name_calldata_buf(data)
}

@(require_results)
erc20_symbol_calldata :: proc(allocator := context.allocator) -> ([]u8, Error) {
	data, aerr := alloc_calldata(ERC20_SYMBOL_CALLDATA_BYTES, allocator)
	if aerr != nil {
		return nil, aerr
	}
	return erc20_symbol_calldata_buf(data)
}

@(require_results)
erc20_decimals_calldata :: proc(allocator := context.allocator) -> ([]u8, Error) {
	data, aerr := alloc_calldata(ERC20_DECIMALS_CALLDATA_BYTES, allocator)
	if aerr != nil {
		return nil, aerr
	}
	return erc20_decimals_calldata_buf(data)
}

@(require_results)
erc20_total_supply_calldata :: proc(allocator := context.allocator) -> ([]u8, Error) {
	data, aerr := alloc_calldata(ERC20_TOTAL_SUPPLY_CALLDATA_BYTES, allocator)
	if aerr != nil {
		return nil, aerr
	}
	return erc20_total_supply_calldata_buf(data)
}

@(require_results)
erc20_balance_of_calldata :: proc(owner: types.Address, allocator := context.allocator) -> ([]u8, Error) {
	data, aerr := alloc_calldata(ERC20_BALANCE_OF_CALLDATA_BYTES, allocator)
	if aerr != nil {
		return nil, aerr
	}
	return erc20_balance_of_calldata_buf(owner, data)
}

@(require_results)
erc20_allowance_calldata :: proc(
	owner: types.Address,
	spender: types.Address,
	allocator := context.allocator,
) -> ([]u8, Error) {
	data, aerr := alloc_calldata(ERC20_ALLOWANCE_CALLDATA_BYTES, allocator)
	if aerr != nil {
		return nil, aerr
	}
	return erc20_allowance_calldata_buf(owner, spender, data)
}

@(require_results)
erc20_transfer_calldata :: proc(
	to: types.Address,
	amount: types.U256,
	allocator := context.allocator,
) -> ([]u8, Error) {
	data, aerr := alloc_calldata(ERC20_TRANSFER_CALLDATA_BYTES, allocator)
	if aerr != nil {
		return nil, aerr
	}
	return erc20_transfer_calldata_buf(to, amount, data)
}

@(require_results)
erc20_approve_calldata :: proc(
	spender: types.Address,
	amount: types.U256,
	allocator := context.allocator,
) -> ([]u8, Error) {
	data, aerr := alloc_calldata(ERC20_APPROVE_CALLDATA_BYTES, allocator)
	if aerr != nil {
		return nil, aerr
	}
	return erc20_approve_calldata_buf(spender, amount, data)
}

@(require_results)
erc20_transfer_from_calldata :: proc(
	from: types.Address,
	to: types.Address,
	amount: types.U256,
	allocator := context.allocator,
) -> ([]u8, Error) {
	data, aerr := alloc_calldata(ERC20_TRANSFER_FROM_CALLDATA_BYTES, allocator)
	if aerr != nil {
		return nil, aerr
	}
	return erc20_transfer_from_calldata_buf(from, to, amount, data)
}
