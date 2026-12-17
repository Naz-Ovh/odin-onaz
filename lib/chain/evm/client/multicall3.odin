package client

import "base:runtime"
import abi "onaz:chain/evm/abi"
import rpc "onaz:chain/evm/rpc"
import types "onaz:chain/evm/types"

// Multicall3 aggregate3 helper. The canonical deployment lives at
// 0xcA11bde05977b3631167028862bE2a173976CA11 on most EVM chains.

MULTICALL3_ADDRESS :: types.Address{
	0xca, 0x11, 0xbd, 0xe0, 0x59, 0x77, 0xb3, 0x63, 0x11, 0x67,
	0x02, 0x88, 0x62, 0xbe, 0x2a, 0x17, 0x39, 0x76, 0xca, 0x11,
}

Multicall3_Call :: struct {
	target:        types.Address,
	allow_failure: bool,
	call_data:     []u8,
}

Multicall3_Result :: struct {
	success:     bool,
	return_data: []u8,
}

// multicall3_aggregate3_calldata ABI-encodes aggregate3((address,bool,bytes)[]).
@(require_results)
multicall3_aggregate3_calldata :: proc(
	calls: []Multicall3_Call,
	allocator := context.allocator,
) -> ([]u8, Error) {
	if len(calls) > max(int) / 3 {
		return nil, Error(Client_Error.Invalid_Params)
	}
	components := [3]abi.Abi_Param{
		{name = "target", type = abi.Type_Address{}},
		{name = "allowFailure", type = abi.Type_Bool{}},
		{name = "callData", type = abi.Type_Bytes{}},
	}
	flat, ferr := make([]abi.Abi_Value, len(calls) * 3, allocator)
	if ferr != nil {
		return nil, Error(Client_Error.Alloc_Failed)
	}
	defer delete(flat, allocator)
	items, ierr := make([]abi.Abi_Value, len(calls), allocator)
	if ierr != nil {
		return nil, Error(Client_Error.Alloc_Failed)
	}
	defer delete(items, allocator)
	for call, i in calls {
		base := i * 3
		flat[base + 0] = abi.Abi_Value(abi.Val_Address{value = call.target})
		flat[base + 1] = abi.Abi_Value(abi.Val_Bool{value = call.allow_failure})
		flat[base + 2] = abi.Abi_Value(abi.Val_Bytes{data = call.call_data})
		items[i] = abi.Abi_Value(abi.Val_Tuple{fields = flat[base:base + 3]})
	}
	tuple_type := abi.Abi_Type(abi.Type_Tuple{components = components[:]})
	array_type := abi.Abi_Type(abi.Type_Array{elem = &tuple_type})
	param_types := [1]abi.Abi_Type{array_type}
	values := [1]abi.Abi_Value{abi.Abi_Value(abi.Val_Array{items = items})}
	data, err := abi.encode_call("aggregate3((address,bool,bytes)[])", param_types[:], values[:], allocator)
	if err != .None {
		return nil, Error(err)
	}
	return data, nil
}

@(private)
destroy_multicall_results :: proc(results: []Multicall3_Result, allocator: runtime.Allocator) {
	for result in results {
		if len(result.return_data) > 0 {
			delete(result.return_data, allocator)
		}
	}
}

// multicall3_decode_aggregate3 decodes the aggregate3 return value
// (bool,bytes)[]. The returned slice and each return_data are owned by
// the caller; release them with multicall3_destroy_results.
@(require_results)
multicall3_decode_aggregate3 :: proc(
	data: []u8,
	allocator := context.allocator,
) -> ([]Multicall3_Result, Error) {
	components := [2]abi.Abi_Param{
		{name = "success", type = abi.Type_Bool{}},
		{name = "returnData", type = abi.Type_Bytes{}},
	}
	tuple_type := abi.Abi_Type(abi.Type_Tuple{components = components[:]})
	array_type := abi.Abi_Type(abi.Type_Array{elem = &tuple_type})
	param_types := [1]abi.Abi_Type{array_type}
	vals, derr := abi.decode_params(param_types[:], data, allocator)
	if derr != .None {
		return nil, Error(derr)
	}
	defer abi.values_destroy(vals, allocator)
	outer, ok := vals[0].(abi.Val_Array)
	if !ok {
		return nil, Error(abi.Error.Type_Mismatch)
	}
	out, aerr := make([]Multicall3_Result, len(outer.items), allocator)
	if aerr != nil {
		return nil, Error(Client_Error.Alloc_Failed)
	}
	for item, i in outer.items {
		tup, tok := item.(abi.Val_Tuple)
		if !tok || len(tup.fields) != 2 {
			destroy_multicall_results(out[:i], allocator)
			delete(out, allocator)
			return nil, Error(abi.Error.Type_Mismatch)
		}
		success_v, sok := tup.fields[0].(abi.Val_Bool)
		bytes_v, bok := tup.fields[1].(abi.Val_Bytes)
		if !sok || !bok {
			destroy_multicall_results(out[:i], allocator)
			delete(out, allocator)
			return nil, Error(abi.Error.Type_Mismatch)
		}
		out[i].success = success_v.value
		if len(bytes_v.data) > 0 {
			copied, cerr := make([]u8, len(bytes_v.data), allocator)
			if cerr != nil {
				destroy_multicall_results(out[:i], allocator)
				delete(out, allocator)
				return nil, Error(Client_Error.Alloc_Failed)
			}
			copy(copied, bytes_v.data)
			out[i].return_data = copied
		}
	}
	return out, nil
}

// multicall3_destroy_results releases every result's return_data and the
// result slice itself, then zeroes results.
multicall3_destroy_results :: proc(results: ^[]Multicall3_Result, allocator := context.allocator) {
	if results == nil {
		return
	}
	destroy_multicall_results(results^, allocator)
	if len(results^) > 0 {
		delete(results^, allocator)
	}
	results^ = nil
}

// multicall3_aggregate3 batches calls through Multicall3.aggregate3 at
// the canonical address and returns per-call success/return data.
@(require_results)
multicall3_aggregate3 :: proc(
	c: ^Client,
	calls: []Multicall3_Call,
	block: rpc.Block_Tag = rpc.Block_Tag_Name.Latest,
	allocator := context.allocator,
) -> ([]Multicall3_Result, Error) {
	if c == nil {
		return nil, Error(Client_Error.Null_Client)
	}
	calldata, cerr := multicall3_aggregate3_calldata(calls, allocator)
	if cerr != nil {
		return nil, cerr
	}
	defer delete(calldata, allocator)
	call := rpc.Call_Request{to = MULTICALL3_ADDRESS, data = calldata}
	ret, rerr := rpc.call(&c.rpc, call, block, allocator)
	if rerr != nil {
		return nil, map_call_error(rerr, allocator)
	}
	defer delete(ret, allocator)
	return multicall3_decode_aggregate3(ret, allocator)
}
