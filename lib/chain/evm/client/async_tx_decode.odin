package client

import "base:runtime"
import rpc "onaz:chain/evm/rpc"
import types "onaz:chain/evm/types"

// async_tx_decode_result_u64 decodes an unsigned 64-bit quantity result.
@(private, require_results)
async_tx_decode_result_u64 :: proc(raw: string, allocator: runtime.Allocator) -> (u64, rpc.Error) {
	return rpc.decode_result_u64(raw, allocator)
}

// async_tx_decode_result_u256 decodes a 256-bit quantity result.
@(private, require_results)
async_tx_decode_result_u256 :: proc(raw: string, allocator: runtime.Allocator) -> (types.U256, rpc.Error) {
	return rpc.decode_result_u256(raw, allocator)
}

// async_tx_decode_result_hash decodes a 32-byte hash result.
@(private, require_results)
async_tx_decode_result_hash :: proc(raw: string, allocator: runtime.Allocator) -> (types.Hash, rpc.Error) {
	return rpc.decode_result_hash(raw, allocator)
}

// async_tx_decode_fee_probe decodes the one-block [50] fee history probe.
@(private, require_results)
async_tx_decode_fee_probe :: proc(raw: string, allocator: runtime.Allocator) -> (Fee_Probe, rpc.Error) {
	probe, err := rpc.decode_result_fee_probe(raw, allocator)
	if err != nil {
		return {}, err
	}
	return Fee_Probe{
		probed     = true,
		has_base   = true,
		base       = probe.base,
		has_reward = probe.has_reward,
		reward     = probe.reward,
	}, nil
}
