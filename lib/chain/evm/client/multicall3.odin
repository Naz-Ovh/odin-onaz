package client

import "base:runtime"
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

// multicall3_aggregate3_calldata encodes aggregate3((address,bool,bytes)[])
// through the checked caller-buffer codec using one exact allocation.
@(require_results)
multicall3_aggregate3_calldata :: proc(
	calls: []Multicall3_Call,
	allocator := context.allocator,
) -> ([]u8, Error) {
	return multicall3_sync_encode_calldata(calls, allocator)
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
// (bool,bytes)[] through the checked borrowed-view codec and returns per-result
// owned copies. Release the slice and each return_data with
// multicall3_destroy_results; use multicall3_aggregate3_owned_view for a
// no-per-result-copy single-owner result.
@(require_results)
multicall3_decode_aggregate3 :: proc(
	data: []u8,
	allocator := context.allocator,
) -> ([]Multicall3_Result, Error) {
	return multicall3_sync_decode_results(data, allocator)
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

// multicall3_aggregate3 batches calls through Multicall3.aggregate3 at the
// canonical address using the checked single-allocation codec. It preserves
// per-result owned copies and rejects count mismatches and disallowed
// allowFailure=false failures. For a single-owner view with no per-result
// copies use multicall3_aggregate3_owned_view.
@(require_results)
multicall3_aggregate3 :: proc(
	c: ^Client,
	calls: []Multicall3_Call,
	block: rpc.Block_Tag = rpc.Block_Tag_Name.Latest,
	allocator := context.allocator,
) -> ([]Multicall3_Result, Error) {
	owned, oerr := multicall3_aggregate3_owned_view(c, calls, block, allocator)
	if oerr != nil {
		return nil, oerr
	}
	defer async_multicall3_result_destroy(&owned, allocator)
	return multicall3_sync_owned_to_results(owned, allocator)
}
