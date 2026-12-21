package client

import "base:runtime"
import abi "onaz:chain/evm/abi"
import rpc "onaz:chain/evm/rpc"

// Synchronous Multicall3 paths share the checked caller-buffer codec and the
// async result-count / allowFailure policy. The legacy API keeps per-result
// owned copies; multicall3_aggregate3_owned_view is the opt-in single-owner
// result view reusing Async_Multicall3_Owned_Result.

@(private, require_results)
multicall3_sync_encode_calldata :: proc(
	calls: []Multicall3_Call,
	allocator: runtime.Allocator,
) -> ([]u8, Error) {
	required, rerr := multicall3_aggregate3_required_bytes(calls)
	if rerr != nil {
		return nil, rerr
	}
	calldata, aerr := make([]u8, required, allocator)
	if aerr != nil {
		return nil, Error(Client_Error.Alloc_Failed)
	}
	encoded, cerr := multicall3_aggregate3_calldata_buf(calls, calldata)
	if cerr != nil {
		if len(calldata) > 0 {
			delete(calldata, allocator)
		}
		return nil, cerr
	}
	return encoded, nil
}

@(private, require_results)
multicall3_sync_validate_results :: proc(
	calls: []Multicall3_Call,
	results: []Multicall3_Result_View,
) -> Error {
	q := Async_Multicall3_Query{
		contract = MULTICALL3_ADDRESS,
		calls    = calls,
		block    = rpc.Block_Tag_Name.Latest,
	}
	return async_multicall3_validate_results(&q, results)
}

@(private, require_results)
multicall3_sync_views_to_results :: proc(
	views: []Multicall3_Result_View,
	allocator: runtime.Allocator,
) -> ([]Multicall3_Result, Error) {
	if len(views) == 0 {
		return nil, nil
	}
	out, aerr := make([]Multicall3_Result, len(views), allocator)
	if aerr != nil {
		return nil, Error(Client_Error.Alloc_Failed)
	}
	for view, i in views {
		out[i].success = view.success
		if len(view.return_data) > 0 {
			copied, cerr := make([]u8, len(view.return_data), allocator)
			if cerr != nil {
				destroy_multicall_results(out[:i], allocator)
				delete(out, allocator)
				return nil, Error(Client_Error.Alloc_Failed)
			}
			copy(copied, view.return_data)
			out[i].return_data = copied
		}
	}
	return out, nil
}

@(private, require_results)
multicall3_sync_decode_count :: proc(data: []u8) -> (int, Error) {
	if len(data) < MCBUF_WORD_BYTES + MCBUF_WORD_BYTES {
		return 0, Error(abi.Error.Input_Too_Short)
	}
	top_word, top_ok := mcbuf_read_word(data, 0)
	if !top_ok {
		return 0, Error(abi.Error.Input_Too_Short)
	}
	top_offset, top_num_ok := mcbuf_word_u64(top_word)
	if !top_num_ok || top_offset != u64(MCBUF_WORD_BYTES) {
		return 0, Error(abi.Error.Invalid_Offset)
	}
	count_word, count_ok := mcbuf_read_word(data, MCBUF_WORD_BYTES)
	if !count_ok {
		return 0, Error(abi.Error.Input_Too_Short)
	}
	count64, count_num_ok := mcbuf_word_u64(count_word)
	if !count_num_ok || count64 > u64(max(int)) {
		return 0, Error(abi.Error.Invalid_Length)
	}
	elems_base := MCBUF_WORD_BYTES + MCBUF_WORD_BYTES
	head_remaining := u64(len(data) - elems_base)
	if count64 > head_remaining / u64(MCBUF_WORD_BYTES) {
		return 0, Error(abi.Error.Input_Too_Short)
	}
	return int(count64), nil
}

@(private, require_results)
multicall3_sync_decode_results :: proc(
	data: []u8,
	allocator: runtime.Allocator,
) -> ([]Multicall3_Result, Error) {
	count, cerr := multicall3_sync_decode_count(data)
	if cerr != nil {
		return nil, cerr
	}
	if count == 0 {
		if _, verr := multicall3_decode_aggregate3_view(data, 0, nil); verr != nil {
			return nil, verr
		}
		return nil, nil
	}
	views, aerr := make([]Multicall3_Result_View, count, allocator)
	if aerr != nil {
		return nil, Error(Client_Error.Alloc_Failed)
	}
	decoded, derr := multicall3_decode_aggregate3_view(data, count, views)
	if derr != nil {
		delete(views, allocator)
		return nil, derr
	}
	out, oerr := multicall3_sync_views_to_results(decoded, allocator)
	delete(views, allocator)
	if oerr != nil {
		return nil, oerr
	}
	return out, nil
}

@(private, require_results)
multicall3_sync_owned_from_ret :: proc(
	ret: []u8,
	calls: []Multicall3_Call,
	allocator: runtime.Allocator,
) -> (Async_Multicall3_Owned_Result, Error) {
	views: []Multicall3_Result_View
	if len(calls) > 0 {
		allocated, aerr := make([]Multicall3_Result_View, len(calls), allocator)
		if aerr != nil {
			return {}, Error(Client_Error.Alloc_Failed)
		}
		views = allocated
	}
	decoded, derr := multicall3_decode_aggregate3_view(ret, len(calls), views)
	if derr != nil {
		if len(views) > 0 {
			delete(views, allocator)
		}
		return {}, derr
	}
	if verr := multicall3_sync_validate_results(calls, decoded); verr != nil {
		if len(views) > 0 {
			delete(views, allocator)
		}
		return {}, verr
	}
	return Async_Multicall3_Owned_Result{bytes = ret, results = decoded}, nil
}

// multicall3_aggregate3_owned_view batches calls through canonical Multicall3
// with checked single-allocation calldata and returns a single-owner result
// view reusing Async_Multicall3_Owned_Result. Every results[i].return_data
// points into bytes; there are no per-result copies. Release with
// async_multicall3_result_destroy using allocator. Count mismatches and
// allow_failure=false failures are rejected with the async policy errors.
@(require_results)
multicall3_aggregate3_owned_view :: proc(
	c: ^Client,
	calls: []Multicall3_Call,
	block: rpc.Block_Tag = rpc.Block_Tag_Name.Latest,
	allocator := context.allocator,
) -> (Async_Multicall3_Owned_Result, Error) {
	if c == nil {
		return {}, Error(Client_Error.Null_Client)
	}
	calldata, cerr := multicall3_sync_encode_calldata(calls, allocator)
	if cerr != nil {
		return {}, cerr
	}
	defer if len(calldata) > 0 {
		delete(calldata, allocator)
	}
	ret, rerr := rpc.call(
		&c.rpc,
		rpc.Call_Request{to = MULTICALL3_ADDRESS, data = calldata},
		block,
		allocator,
	)
	if rerr != nil {
		return {}, map_call_error(rerr, allocator)
	}
	owned, oerr := multicall3_sync_owned_from_ret(ret, calls, allocator)
	if oerr != nil {
		if len(ret) > 0 {
			delete(ret, allocator)
		}
		return {}, oerr
	}
	return owned, nil
}

@(private, require_results)
multicall3_sync_owned_to_results :: proc(
	owned: Async_Multicall3_Owned_Result,
	allocator: runtime.Allocator,
) -> ([]Multicall3_Result, Error) {
	return multicall3_sync_views_to_results(owned.results, allocator)
}
