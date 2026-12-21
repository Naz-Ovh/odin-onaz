package client

import "base:runtime"
import "core:encoding/json"
import rpc "onaz:chain/evm/rpc"
import types "onaz:chain/evm/types"

@(private, require_results)
async_tx_parse_result_json :: proc(raw: string, allocator: runtime.Allocator) -> (json.Value, rpc.Error) {
	root, jerr := json.parse_string(raw, json.DEFAULT_SPECIFICATION, true, allocator)
	if jerr != nil {
		if jerr == .Out_Of_Memory || jerr == .Invalid_Allocator {
			return nil, rpc.Decode_Error.Allocation_Failed
		}
		return nil, rpc.Decode_Error.Invalid_Json
	}
	return root, nil
}

@(private, require_results)
async_tx_json_is_null :: proc(v: json.Value) -> bool {
	switch _ in v {
	case json.Null:
		return true
	case json.Integer, json.Float, json.Boolean, json.String, json.Array, json.Object:
		return false
	}
	return false
}

@(private, require_results)
async_tx_decode_u64_value :: proc(v: json.Value) -> (u64, rpc.Error) {
	switch val in v {
	case json.String:
		return rpc.parse_quantity_u64(string(val))
	case json.Integer:
		if i64(val) < 0 {
			return 0, rpc.Decode_Error.Invalid_Quantity
		}
		return u64(val), nil
	case json.Null, json.Float, json.Boolean, json.Array, json.Object:
		return 0, rpc.Decode_Error.Wrong_Type
	}
	return 0, rpc.Decode_Error.Wrong_Type
}

@(private, require_results)
async_tx_decode_u256_value :: proc(v: json.Value) -> (types.U256, rpc.Error) {
	switch val in v {
	case json.String:
		return rpc.parse_quantity_u256(string(val))
	case json.Integer:
		if i64(val) < 0 {
			return {}, rpc.Decode_Error.Invalid_Quantity
		}
		return types.u256_from_u64(u64(val)), nil
	case json.Null, json.Float, json.Boolean, json.Array, json.Object:
		return {}, rpc.Decode_Error.Wrong_Type
	}
	return {}, rpc.Decode_Error.Wrong_Type
}

@(private, require_results)
async_tx_decode_f64_value :: proc(v: json.Value) -> (f64, rpc.Error) {
	switch val in v {
	case json.Float:
		return f64(val), nil
	case json.Integer:
		return f64(i64(val)), nil
	case json.Null, json.Boolean, json.String, json.Array, json.Object:
		return 0, rpc.Decode_Error.Wrong_Type
	}
	return 0, rpc.Decode_Error.Wrong_Type
}

// async_tx_decode_string_value reuses T1's scalar string fast path: standard
// quoted results borrow raw with no DOM parse; escaped strings allocate only
// in the fallback decoder and are owned by the caller.
@(private, require_results)
async_tx_is_quoted_scalar :: proc(raw: string) -> bool {
	return len(raw) >= 2 && raw[0] == '"' && raw[len(raw) - 1] == '"'
}

@(private, require_results)
async_tx_decode_string_value :: proc(raw: string, allocator: runtime.Allocator) -> (string, bool, rpc.Error) {
	value, owned, err := async_read_json_string(raw, allocator)
	if err != nil {
		if de, ok := err.(rpc.Decode_Error); ok {
			return "", false, de
		}
		return "", false, rpc.Decode_Error.Invalid_Json
	}
	return value, owned, nil
}

@(private, require_results)
async_tx_decode_result_u64 :: proc(raw: string, allocator: runtime.Allocator) -> (u64, rpc.Error) {
	if async_tx_is_quoted_scalar(raw) {
		inner, owned, serr := async_tx_decode_string_value(raw, allocator)
		if serr != nil {
			return 0, serr
		}
		defer if owned {
			delete(inner, allocator)
		}
		return rpc.parse_quantity_u64(inner)
	}
	root, perr := async_tx_parse_result_json(raw, allocator)
	if perr != nil {
		return 0, perr
	}
	defer json.destroy_value(root, allocator)
	return async_tx_decode_u64_value(root)
}

@(private, require_results)
async_tx_decode_result_u256 :: proc(raw: string, allocator: runtime.Allocator) -> (types.U256, rpc.Error) {
	if async_tx_is_quoted_scalar(raw) {
		inner, owned, serr := async_tx_decode_string_value(raw, allocator)
		if serr != nil {
			return {}, serr
		}
		defer if owned {
			delete(inner, allocator)
		}
		return rpc.parse_quantity_u256(inner)
	}
	root, perr := async_tx_parse_result_json(raw, allocator)
	if perr != nil {
		return {}, perr
	}
	defer json.destroy_value(root, allocator)
	return async_tx_decode_u256_value(root)
}

@(private, require_results)
async_tx_decode_result_hash :: proc(raw: string, allocator: runtime.Allocator) -> (types.Hash, rpc.Error) {
	if async_tx_is_quoted_scalar(raw) {
		inner, owned, serr := async_tx_decode_string_value(raw, allocator)
		if serr != nil {
			return {}, serr
		}
		defer if owned {
			delete(inner, allocator)
		}
		return rpc.parse_data_hash(inner)
	}
	root, perr := async_tx_parse_result_json(raw, allocator)
	if perr != nil {
		return {}, perr
	}
	defer json.destroy_value(root, allocator)
	switch val in root {
	case json.String:
		return rpc.parse_data_hash(string(val))
	case json.Null, json.Integer, json.Float, json.Boolean, json.Array, json.Object:
		return {}, rpc.Decode_Error.Wrong_Type
	}
	return {}, rpc.Decode_Error.Wrong_Type
}

// async_tx_decode_fee_probe validates an eth_feeHistory result with the same
// field rules as rpc and extracts only the base fee and reward needed for fill.
@(private, require_results)
async_tx_decode_fee_probe :: proc(raw: string, allocator: runtime.Allocator) -> (Fee_Probe, rpc.Error) {
	root, perr := async_tx_parse_result_json(raw, allocator)
	if perr != nil {
		return {}, perr
	}
	defer json.destroy_value(root, allocator)
	obj, ok := root.(json.Object)
	if !ok {
		return {}, rpc.Decode_Error.Wrong_Type
	}
	oldest_v, has_oldest := obj["oldestBlock"]
	if !has_oldest {
		return {}, rpc.Decode_Error.Missing_Field
	}
	if _, oerr := async_tx_decode_u64_value(oldest_v); oerr != nil {
		return {}, oerr
	}
	base_v, has_base := obj["baseFeePerGas"]
	if !has_base {
		return {}, rpc.Decode_Error.Missing_Field
	}
	base_arr, base_ok := base_v.(json.Array)
	if !base_ok {
		return {}, rpc.Decode_Error.Wrong_Type
	}
	out := Fee_Probe{probed = true}
	for elem in base_arr {
		base, berr := async_tx_decode_u256_value(elem)
		if berr != nil {
			return {}, berr
		}
		out.base = base
		out.has_base = true
	}
	ratio_v, has_ratio := obj["gasUsedRatio"]
	if !has_ratio {
		return {}, rpc.Decode_Error.Missing_Field
	}
	ratio_arr, ratio_ok := ratio_v.(json.Array)
	if !ratio_ok {
		return {}, rpc.Decode_Error.Wrong_Type
	}
	for elem in ratio_arr {
		if _, rerr := async_tx_decode_f64_value(elem); rerr != nil {
			return {}, rerr
		}
	}
	if reward_v, has_reward := obj["reward"]; has_reward && !async_tx_json_is_null(reward_v) {
		outer, outer_ok := reward_v.(json.Array)
		if !outer_ok {
			return {}, rpc.Decode_Error.Wrong_Type
		}
		for i in 0 ..< len(outer) {
			inner, inner_ok := outer[i].(json.Array)
			if !inner_ok {
				return {}, rpc.Decode_Error.Wrong_Type
			}
			for j in 0 ..< len(inner) {
				reward, rferr := async_tx_decode_u256_value(inner[j])
				if rferr != nil {
					return {}, rferr
				}
				if i == len(outer) - 1 && j == 0 {
					out.reward = reward
					out.has_reward = true
				}
			}
		}
	}
	return out, nil
}
