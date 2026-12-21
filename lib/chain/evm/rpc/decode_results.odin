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
decode_block_value :: proc(v: json.Value, allocator: runtime.Allocator) -> (Block_Header, Error) {
	obj, ok := json_as_object(v)
	if !ok {
		return {}, Decode_Error.Wrong_Type
	}
	out: Block_Header
	err: Error
	out.parent_hash, err = decode_required_hash(obj, "parentHash")
	if err != nil {
		return {}, err
	}
	out.timestamp, err = decode_required_u64(obj, "timestamp")
	if err != nil {
		return {}, err
	}
	out.gas_limit, err = decode_required_u64(obj, "gasLimit")
	if err != nil {
		return {}, err
	}
	out.gas_used, err = decode_required_u64(obj, "gasUsed")
	if err != nil {
		return {}, err
	}
	out.miner, err = decode_required_address(obj, "miner")
	if err != nil {
		return {}, err
	}
	out.number, err = decode_opt_u64_field(obj, "number")
	if err != nil {
		return {}, err
	}
	out.hash, err = decode_opt_hash_field(obj, "hash")
	if err != nil {
		return {}, err
	}
	out.base_fee_per_gas, err = decode_opt_u256_field(obj, "baseFeePerGas")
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
			tx, terr := decode_transaction_value(elem, allocator)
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

@(private, require_results)
decode_u256_array :: proc(v: json.Value, allocator: runtime.Allocator) -> ([]types.U256, Error) {
	arr, ok := json_as_array(v)
	if !ok {
		return nil, Decode_Error.Wrong_Type
	}
	if len(arr) == 0 {
		return nil, nil
	}
	out, aerr := make([]types.U256, len(arr), allocator)
	if aerr != nil {
		return nil, Decode_Error.Allocation_Failed
	}
	for i in 0 ..< len(arr) {
		u, uerr := decode_u256_json(arr[i])
		if uerr != nil {
			delete(out, allocator)
			return nil, uerr
		}
		out[i] = u
	}
	return out, nil
}

@(private, require_results)
decode_f64_array :: proc(v: json.Value, allocator: runtime.Allocator) -> ([]f64, Error) {
	arr, ok := json_as_array(v)
	if !ok {
		return nil, Decode_Error.Wrong_Type
	}
	if len(arr) == 0 {
		return nil, nil
	}
	out, aerr := make([]f64, len(arr), allocator)
	if aerr != nil {
		return nil, Decode_Error.Allocation_Failed
	}
	for i in 0 ..< len(arr) {
		f, ferr := decode_f64_json(arr[i])
		if ferr != nil {
			delete(out, allocator)
			return nil, ferr
		}
		out[i] = f
	}
	return out, nil
}

@(private, require_results)
decode_fee_history_value :: proc(v: json.Value, allocator: runtime.Allocator) -> (Fee_History, Error) {
	obj, ok := json_as_object(v)
	if !ok {
		return {}, Decode_Error.Wrong_Type
	}
	out: Fee_History
	err: Error
	out.oldest_block, err = decode_required_u64(obj, "oldestBlock")
	if err != nil {
		return {}, err
	}
	base_v, has_base := obj["baseFeePerGas"]
	if !has_base {
		return {}, Decode_Error.Missing_Field
	}
	out.base_fee_per_gas, err = decode_u256_array(base_v, allocator)
	if err != nil {
		return {}, err
	}
	ratio_v, has_ratio := obj["gasUsedRatio"]
	if !has_ratio {
		delete(out.base_fee_per_gas, allocator)
		return {}, Decode_Error.Missing_Field
	}
	out.gas_used_ratio, err = decode_f64_array(ratio_v, allocator)
	if err != nil {
		delete(out.base_fee_per_gas, allocator)
		return {}, err
	}
	if reward_v, has_reward := obj["reward"]; has_reward && !json_is_null(reward_v) {
		outer, oerr := json_as_array(reward_v)
		if !oerr {
			fee_history_destroy(&out, allocator)
			return {}, Decode_Error.Wrong_Type
		}
		if len(outer) > 0 {
			reward, aerr := make([][]types.U256, len(outer), allocator)
			if aerr != nil {
				fee_history_destroy(&out, allocator)
				return {}, Decode_Error.Allocation_Failed
			}
			for i in 0 ..< len(outer) {
				inner, ierr := decode_u256_array(outer[i], allocator)
				if ierr != nil {
					for j in 0 ..< i {
						if len(reward[j]) > 0 {
							delete(reward[j], allocator)
						}
					}
					delete(reward, allocator)
					fee_history_destroy(&out, allocator)
					return {}, ierr
				}
				reward[i] = inner
			}
			out.reward = reward
		}
	}
	return out, nil
}

// decode_result_u64 borrows raw and returns a decoded quantity with no owned result storage.
@(require_results)
decode_result_u64 :: proc(raw: string, allocator: runtime.Allocator) -> (u64, Error) {
	root, perr := parse_result_json(raw, allocator)
	if perr != nil {
		return 0, perr
	}
	defer json.destroy_value(root, allocator)
	return decode_u64_json(root)
}

@(private, require_results)
decode_result_u256 :: proc(raw: string, allocator: runtime.Allocator) -> (types.U256, Error) {
	root, perr := parse_result_json(raw, allocator)
	if perr != nil {
		return {}, perr
	}
	defer json.destroy_value(root, allocator)
	return decode_u256_json(root)
}

@(private, require_results)
decode_result_hash :: proc(raw: string, allocator: runtime.Allocator) -> (types.Hash, Error) {
	root, perr := parse_result_json(raw, allocator)
	if perr != nil {
		return {}, perr
	}
	defer json.destroy_value(root, allocator)
	return decode_hash_json(root)
}

@(private, require_results)
decode_result_bytes :: proc(raw: string, allocator: runtime.Allocator) -> ([]u8, Error) {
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
decode_result_storage :: proc(raw: string, allocator: runtime.Allocator) -> (types.U256, Error) {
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
decode_result_logs :: proc(raw: string, allocator: runtime.Allocator) -> ([]Log, Error) {
	root, perr := parse_result_json(raw, allocator)
	if perr != nil {
		return nil, perr
	}
	defer json.destroy_value(root, allocator)
	return decode_logs_array(root, allocator)
}

// decode_result_receipt borrows raw; a present Receipt owns logs released with receipt_destroy.
@(require_results)
decode_result_receipt :: proc(raw: string, allocator: runtime.Allocator) -> (Maybe(Receipt), Error) {
	root, perr := parse_result_json(raw, allocator)
	if perr != nil {
		return nil, perr
	}
	defer json.destroy_value(root, allocator)
	if json_is_null(root) {
		return nil, nil
	}
	receipt, rerr := decode_receipt_value(root, allocator)
	if rerr != nil {
		return nil, rerr
	}
	return receipt, nil
}

@(private, require_results)
decode_result_transaction :: proc(raw: string, allocator: runtime.Allocator) -> (Maybe(Transaction_Info), Error) {
	root, perr := parse_result_json(raw, allocator)
	if perr != nil {
		return nil, perr
	}
	defer json.destroy_value(root, allocator)
	if json_is_null(root) {
		return nil, nil
	}
	tx, terr := decode_transaction_value(root, allocator)
	if terr != nil {
		return nil, terr
	}
	return tx, nil
}

@(private, require_results)
decode_result_block :: proc(raw: string, allocator: runtime.Allocator) -> (Maybe(Block_Header), Error) {
	root, perr := parse_result_json(raw, allocator)
	if perr != nil {
		return nil, perr
	}
	defer json.destroy_value(root, allocator)
	if json_is_null(root) {
		return nil, nil
	}
	block, berr := decode_block_value(root, allocator)
	if berr != nil {
		return nil, berr
	}
	return block, nil
}

@(private, require_results)
decode_result_fee_history :: proc(raw: string, allocator: runtime.Allocator) -> (Fee_History, Error) {
	root, perr := parse_result_json(raw, allocator)
	if perr != nil {
		return {}, perr
	}
	defer json.destroy_value(root, allocator)
	return decode_fee_history_value(root, allocator)
}
