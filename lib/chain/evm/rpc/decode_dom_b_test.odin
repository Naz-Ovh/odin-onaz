// Test-only snapshot of the old DOM result decoder used by differential
// tests. Production decoding lives in decode*.odin and uses only njson.
package evm_rpc

import "base:runtime"
import json "core:encoding/json"
import types "onaz:chain/evm/types"

@(private)
cleanup_block_lists :: proc(txs: ^[dynamic]Transaction_Info, hashes: ^[dynamic]types.Hash, allocator: runtime.Allocator) {
	for i in 0 ..< len(txs^) {
		transaction_info_destroy(&txs^[i], allocator)
	}
	delete(txs^)
	delete(hashes^)
}

@(private, require_results)
dom_decode_block_value :: proc(v: json.Value, allocator: runtime.Allocator) -> (Block_Header, Error) {
	obj, ok := json_as_object(v)
	if !ok {
		return {}, Decode_Error.Wrong_Type
	}
	out: Block_Header
	err: Error
	out.parent_hash, err = dom_decode_required_hash(obj, "parentHash")
	if err != nil {
		return {}, err
	}
	out.timestamp, err = dom_decode_required_u64(obj, "timestamp")
	if err != nil {
		return {}, err
	}
	out.gas_limit, err = dom_decode_required_u64(obj, "gasLimit")
	if err != nil {
		return {}, err
	}
	out.gas_used, err = dom_decode_required_u64(obj, "gasUsed")
	if err != nil {
		return {}, err
	}
	out.miner, err = dom_decode_required_address(obj, "miner")
	if err != nil {
		return {}, err
	}
	out.number, err = dom_decode_opt_u64_field(obj, "number")
	if err != nil {
		return {}, err
	}
	out.hash, err = dom_decode_opt_hash_field(obj, "hash")
	if err != nil {
		return {}, err
	}
	out.base_fee_per_gas, err = dom_decode_opt_u256_field(obj, "baseFeePerGas")
	if err != nil {
		return {}, err
	}
	tx_v, has_tx := obj["transactions"]
	if !has_tx {
		return {}, Decode_Error.Missing_Field
	}
	arr, aok := json_as_array(tx_v)
	if !aok {
		return {}, Decode_Error.Wrong_Type
	}
	txs := make([dynamic]Transaction_Info, 0, 0, allocator)
	hashes := make([dynamic]types.Hash, 0, 0, allocator)
	for elem in arr {
		if s, sok := json_as_string_value(elem); sok {
			h, herr := parse_data_hash(s)
			if herr != nil {
				cleanup_block_lists(&txs, &hashes, allocator)
				return {}, herr
			}
			if _, aerr := append(&hashes, h); aerr != nil {
				cleanup_block_lists(&txs, &hashes, allocator)
				return {}, Decode_Error.Allocation_Failed
			}
		} else {
			tx, terr := dom_decode_transaction_value(elem, allocator)
			if terr != nil {
				cleanup_block_lists(&txs, &hashes, allocator)
				return {}, terr
			}
			if _, aerr := append(&txs, tx); aerr != nil {
				transaction_info_destroy(&tx, allocator)
				cleanup_block_lists(&txs, &hashes, allocator)
				return {}, Decode_Error.Allocation_Failed
			}
		}
	}
	out.transactions = txs[:]
	out.transaction_hashes = hashes[:]
	return out, nil
}

@(private)
Fee_History_Shape :: struct {
	oldest_block: u64,
	base_arr:     []json.Value,
	ratio_arr:    []json.Value,
	reward_outer: []json.Value,
}

@(private, require_results)
fee_history_shape_validate :: proc(
	obj: json.Object,
	expected_block_count: u64,
	expected_reward_width: int,
) -> (Fee_History_Shape, Error) {
	if expected_block_count == 0 || expected_reward_width < 0 {
		return {}, Decode_Error.Invalid_Quantity
	}
	oldest_block, err := dom_decode_required_u64(obj, "oldestBlock")
	if err != nil {
		return {}, err
	}
	base_v, has_base := obj["baseFeePerGas"]
	if !has_base {
		return {}, Decode_Error.Missing_Field
	}
	base_arr, base_ok := json_as_array(base_v)
	if !base_ok {
		return {}, Decode_Error.Wrong_Type
	}
	ratio_v, has_ratio := obj["gasUsedRatio"]
	if !has_ratio {
		return {}, Decode_Error.Missing_Field
	}
	ratio_arr, ratio_ok := json_as_array(ratio_v)
	if !ratio_ok {
		return {}, Decode_Error.Wrong_Type
	}
	block_count := len(ratio_arr)
	if block_count == 0 || u64(block_count) > expected_block_count {
		return {}, Decode_Error.Invalid_Quantity
	}
	if u64(len(base_arr)) != u64(block_count) + 1 {
		return {}, Decode_Error.Invalid_Quantity
	}
	if oldest_block > max(u64) - u64(block_count) {
		return {}, Decode_Error.Overflow
	}
	shape := Fee_History_Shape{
		oldest_block = oldest_block,
		base_arr     = base_arr[:],
		ratio_arr    = ratio_arr[:],
	}
	if reward_v, has_reward := obj["reward"]; has_reward && !json_is_null(reward_v) {
		outer, outer_ok := json_as_array(reward_v)
		if !outer_ok {
			return {}, Decode_Error.Wrong_Type
		}
		if len(outer) == 0 && expected_reward_width == 0 {
			// Empty optional reward when no percentiles were requested.
		} else {
			if len(outer) != block_count {
				return {}, Decode_Error.Invalid_Quantity
			}
			for row_v in outer {
				row, row_ok := json_as_array(row_v)
				if !row_ok {
					return {}, Decode_Error.Wrong_Type
				}
				if len(row) != expected_reward_width {
					return {}, Decode_Error.Invalid_Quantity
				}
			}
			shape.reward_outer = outer[:]
		}
	}
	return shape, nil
}

@(private, require_results)
dom_decode_u256_array_known :: proc(arr: []json.Value, allocator: runtime.Allocator) -> ([]types.U256, Error) {
	if len(arr) == 0 {
		return nil, nil
	}
	out, aerr := make([]types.U256, len(arr), allocator)
	if aerr != nil {
		return nil, Decode_Error.Allocation_Failed
	}
	for value, i in arr {
		u, uerr := dom_decode_u256_json(value)
		if uerr != nil {
			delete(out, allocator)
			return nil, uerr
		}
		out[i] = u
	}
	return out, nil
}

@(private, require_results)
dom_decode_gas_used_ratio_array :: proc(arr: []json.Value, allocator: runtime.Allocator) -> ([]f64, Error) {
	out, aerr := make([]f64, len(arr), allocator)
	if aerr != nil {
		return nil, Decode_Error.Allocation_Failed
	}
	for value, i in arr {
		ratio, ferr := dom_decode_f64_json(value)
		if ferr != nil {
			delete(out, allocator)
			return nil, ferr
		}
		if !(ratio >= 0 && ratio <= 1) {
			delete(out, allocator)
			return nil, Decode_Error.Invalid_Quantity
		}
		out[i] = ratio
	}
	return out, nil
}

@(private, require_results)
dom_decode_fee_history_value :: proc(
	v: json.Value,
	expected_block_count: u64,
	expected_reward_width: int,
	allocator: runtime.Allocator,
) -> (Fee_History, Error) {
	obj, ok := json_as_object(v)
	if !ok {
		return {}, Decode_Error.Wrong_Type
	}
	shape, shape_err := fee_history_shape_validate(
		obj,
		expected_block_count,
		expected_reward_width,
	)
	if shape_err != nil {
		return {}, shape_err
	}
	out: Fee_History
	err: Error
	out.oldest_block = shape.oldest_block
	out.base_fee_per_gas, err = dom_decode_u256_array_known(shape.base_arr, allocator)
	if err != nil {
		return {}, err
	}
	out.gas_used_ratio, err = dom_decode_gas_used_ratio_array(shape.ratio_arr, allocator)
	if err != nil {
		fee_history_destroy(&out, allocator)
		return {}, err
	}
	if len(shape.reward_outer) > 0 {
		reward, aerr := make([][]types.U256, len(shape.reward_outer), allocator)
		if aerr != nil {
			fee_history_destroy(&out, allocator)
			return {}, Decode_Error.Allocation_Failed
		}
		out.reward = reward
		for row_v, i in shape.reward_outer {
			row := row_v.(json.Array)
			inner, ierr := dom_decode_u256_array_known(row[:], allocator)
			if ierr != nil {
				fee_history_destroy(&out, allocator)
				return {}, ierr
			}
			out.reward[i] = inner
		}
	}
	return out, nil
}

// dom_decode_result_u64 borrows raw and returns a decoded quantity with no owned result storage.
@(require_results)
dom_decode_result_u64 :: proc(raw: string, allocator: runtime.Allocator) -> (u64, Error) {
	root, perr := parse_result_json(raw, allocator)
	if perr != nil {
		return 0, perr
	}
	defer json.destroy_value(root, allocator)
	return dom_decode_u64_json(root)
}

@(private, require_results)
dom_decode_result_u256 :: proc(raw: string, allocator: runtime.Allocator) -> (types.U256, Error) {
	root, perr := parse_result_json(raw, allocator)
	if perr != nil {
		return {}, perr
	}
	defer json.destroy_value(root, allocator)
	return dom_decode_u256_json(root)
}

@(private, require_results)
dom_decode_result_hash :: proc(raw: string, allocator: runtime.Allocator) -> (types.Hash, Error) {
	root, perr := parse_result_json(raw, allocator)
	if perr != nil {
		return {}, perr
	}
	defer json.destroy_value(root, allocator)
	return dom_decode_hash_json(root)
}

@(private, require_results)
dom_decode_result_bytes :: proc(raw: string, allocator: runtime.Allocator) -> ([]u8, Error) {
	root, perr := parse_result_json(raw, allocator)
	if perr != nil {
		return nil, perr
	}
	defer json.destroy_value(root, allocator)
	s, sok := json_as_string_value(root)
	if !sok {
		return nil, Decode_Error.Wrong_Type
	}
	return parse_data_bytes(s, allocator)
}

@(private, require_results)
dom_decode_result_storage :: proc(raw: string, allocator: runtime.Allocator) -> (types.U256, Error) {
	root, perr := parse_result_json(raw, allocator)
	if perr != nil {
		return {}, perr
	}
	defer json.destroy_value(root, allocator)
	s, sok := json_as_string_value(root)
	if !sok {
		return {}, Decode_Error.Wrong_Type
	}
	data, derr := parse_data_bytes(s, allocator)
	if derr != nil {
		return {}, derr
	}
	defer if len(data) > 0 {
		delete(data, allocator)
	}
	u, uerr := types.u256_from_be_slice(data)
	if uerr != .None {
		return {}, Decode_Error.Invalid_Quantity
	}
	return u, nil
}

@(private, require_results)
dom_decode_result_logs :: proc(raw: string, allocator: runtime.Allocator) -> ([]Log, Error) {
	root, perr := parse_result_json(raw, allocator)
	if perr != nil {
		return nil, perr
	}
	defer json.destroy_value(root, allocator)
	return dom_decode_logs_array(root, allocator)
}

// dom_decode_result_receipt borrows raw; a present Receipt owns logs released with receipt_destroy.
@(require_results)
dom_decode_result_receipt :: proc(raw: string, allocator: runtime.Allocator) -> (Maybe(Receipt), Error) {
	root, perr := parse_result_json(raw, allocator)
	if perr != nil {
		return nil, perr
	}
	defer json.destroy_value(root, allocator)
	if json_is_null(root) {
		return nil, nil
	}
	receipt, rerr := dom_decode_receipt_value(root, allocator)
	if rerr != nil {
		return nil, rerr
	}
	return receipt, nil
}

@(private, require_results)
dom_decode_result_transaction :: proc(raw: string, allocator: runtime.Allocator) -> (Maybe(Transaction_Info), Error) {
	root, perr := parse_result_json(raw, allocator)
	if perr != nil {
		return nil, perr
	}
	defer json.destroy_value(root, allocator)
	if json_is_null(root) {
		return nil, nil
	}
	tx, terr := dom_decode_transaction_value(root, allocator)
	if terr != nil {
		return nil, terr
	}
	return tx, nil
}

@(private, require_results)
dom_decode_result_block :: proc(raw: string, allocator: runtime.Allocator) -> (Maybe(Block_Header), Error) {
	root, perr := parse_result_json(raw, allocator)
	if perr != nil {
		return nil, perr
	}
	defer json.destroy_value(root, allocator)
	if json_is_null(root) {
		return nil, nil
	}
	block, berr := dom_decode_block_value(root, allocator)
	if berr != nil {
		return nil, berr
	}
	return block, nil
}

@(private, require_results)
dom_decode_result_fee_history :: proc(
	raw: string,
	expected_block_count: u64,
	expected_reward_width: int,
	allocator: runtime.Allocator,
) -> (Fee_History, Error) {
	root, perr := parse_result_json(raw, allocator)
	if perr != nil {
		return {}, perr
	}
	defer json.destroy_value(root, allocator)
	return dom_decode_fee_history_value(
		root,
		expected_block_count,
		expected_reward_width,
		allocator,
	)
}
