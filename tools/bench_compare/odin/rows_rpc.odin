package bench_compare

import "base:runtime"
import "core:strings"

import client "onaz:chain/evm/client"
import rpc "onaz:chain/evm/rpc"
import types "onaz:chain/evm/types"

Rpc_State :: struct {
	response: string,
}

@(private)
rpc_copy_send :: proc(
	user: rawptr,
	request: []u8,
	allocator: runtime.Allocator,
) -> ([]u8, rpc.Error) {
	_ = request
	state := cast(^Rpc_State)user
	out := make([]u8, len(state.response), allocator)
	if out == nil && len(state.response) > 0 {
		return nil, rpc.Decode_Error.Allocation_Failed
	}
	copy(out, transmute([]u8)state.response)
	return out, nil
}

@(private)
feed_opt_u64 :: proc(h_in: u64, v: Maybe(u64)) -> u64 {
	h := h_in
	if x, ok := v.?; ok {
		h = fnv_u8(h, 1)
		return fnv_u64(h, x)
	}
	return fnv_u8(h, 0)
}

@(private)
feed_opt_hash :: proc(h_in: u64, v: Maybe(types.Hash)) -> u64 {
	h := h_in
	if x, ok := v.?; ok {
		h = fnv_u8(h, 1)
		return fnv_hash(h, x)
	}
	return fnv_u8(h, 0)
}

@(private)
feed_opt_addr :: proc(h_in: u64, v: Maybe(types.Address)) -> u64 {
	h := h_in
	if x, ok := v.?; ok {
		h = fnv_u8(h, 1)
		return fnv_addr(h, x)
	}
	return fnv_u8(h, 0)
}

@(private)
feed_opt_u256_low :: proc(h_in: u64, v: Maybe(types.U256)) -> u64 {
	h := h_in
	if x, ok := v.?; ok {
		h = fnv_u8(h, 1)
		return fnv_u64(h, x.limbs[0])
	}
	return fnv_u8(h, 0)
}

@(private)
feed_log :: proc(h_in: u64, l: rpc.Log) -> u64 {
	h := h_in
	h = fnv_addr(h, l.address)
	h = fnv_u64(h, u64(len(l.topics)))
	for t in l.topics {
		h = fnv_hash(h, t)
	}
	h = fnv_u64(h, u64(len(l.data)))
	h = fnv_bytes(h, l.data)
	h = feed_opt_u64(h, l.block_number)
	h = feed_opt_hash(h, l.block_hash)
	h = feed_opt_hash(h, l.transaction_hash)
	h = feed_opt_u64(h, l.transaction_index)
	h = feed_opt_u64(h, l.log_index)
	h = fnv_u8(h, 1 if l.removed else 0)
	return h
}

@(private)
feed_receipt :: proc(h_in: u64, r: rpc.Receipt) -> u64 {
	h := h_in
	h = fnv_hash(h, r.transaction_hash)
	h = fnv_u64(h, r.transaction_index)
	h = feed_opt_hash(h, r.block_hash)
	h = feed_opt_u64(h, r.block_number)
	h = fnv_addr(h, r.from)
	h = feed_opt_addr(h, r.to)
	h = feed_opt_addr(h, r.contract_address)
	h = fnv_u64(h, r.cumulative_gas_used)
	h = fnv_u64(h, r.gas_used)
	h = feed_opt_u256_low(h, r.effective_gas_price)
	h = feed_opt_u64(h, r.status)
	h = feed_opt_u64(h, r.tx_type)
	h = fnv_u64(h, u64(len(r.logs)))
	for l in r.logs {
		h = feed_log(h, l)
	}
	return h
}

@(private)
feed_block :: proc(h_in: u64, b: rpc.Block_Header) -> u64 {
	h := h_in
	h = feed_opt_u64(h, b.number)
	h = feed_opt_hash(h, b.hash)
	h = fnv_hash(h, b.parent_hash)
	h = fnv_u64(h, b.timestamp)
	h = fnv_u64(h, b.gas_limit)
	h = fnv_u64(h, b.gas_used)
	h = feed_opt_u256_low(h, b.base_fee_per_gas)
	h = fnv_addr(h, b.miner)
	h = fnv_u64(h, u64(len(b.transaction_hashes)))
	for t in b.transaction_hashes {
		h = fnv_hash(h, t)
	}
	return h
}

@(private)
consume_log :: proc(sink: ^u64, l: rpc.Log) {
	sink^ ~= u64(l.address[0]) | (u64(l.address[19]) << 8)
	if idx, ok := l.log_index.?; ok {
		sink^ ~= idx
	}
	sink^ ~= u64(len(l.data))
}

@(private)
decode_logs_client :: proc(response: string, allocator: runtime.Allocator) -> ([]rpc.Log, rpc.Error) {
	state := Rpc_State{response = response}
	c := rpc.client_init(rpc.Custom_Transport{user = &state, send = rpc_copy_send}, allocator)
	defer rpc.client_destroy(&c)
	c.next_id = 0
	return rpc.get_logs(&c, rpc.Log_Filter{}, allocator)
}

@(private)
decode_block_client :: proc(
	response: string,
	allocator: runtime.Allocator,
) -> (Maybe(rpc.Block_Header), rpc.Error) {
	state := Rpc_State{response = response}
	c := rpc.client_init(rpc.Custom_Transport{user = &state, send = rpc_copy_send}, allocator)
	defer rpc.client_destroy(&c)
	c.next_id = 0
	return rpc.get_block_by_number(&c, rpc.Block_Tag_Name.Latest, false, allocator)
}

@(private)
decode_receipt_envelope :: proc(
	response: string,
	allocator: runtime.Allocator,
) -> (Maybe(rpc.Receipt), rpc.Error) {
	resp, perr := rpc.parse_response(response, allocator)
	if perr != nil {
		return nil, perr
	}
	defer rpc.rpc_response_destroy(&resp, allocator)
	return rpc.decode_result_receipt(resp.result, allocator)
}

@(private)
row_rpc_logs :: proc(response: string, mode: Row_Mode, iters: int) -> u64 {
	if mode == .Verify {
		logs, err := decode_logs_client(response, context.allocator)
		assert(err == nil, "logs decode failed")
		h := FNV_OFFSET
		for l in logs {
			h = feed_log(h, l)
		}
		rpc.logs_destroy(&logs, context.allocator)
		return h
	}
	sink: u64 = 0
	for i in 0 ..< iters {
		logs, err := decode_logs_client(response, context.allocator)
		if err == nil {
			sink ~= u64(len(logs))
			if len(logs) > 0 {
				consume_log(&sink, logs[0])
				consume_log(&sink, logs[len(logs) - 1])
			}
			rpc.logs_destroy(&logs, context.allocator)
		}
		sink = (sink ~ u64(i)) * FNV_PRIME
	}
	return sink
}

row_rpc_logs_1 :: proc(ctx: ^Ctx, mode: Row_Mode, iters: int) -> u64 {
	return row_rpc_logs(ctx.rpc_logs_1, mode, iters)
}

row_rpc_logs_1000 :: proc(ctx: ^Ctx, mode: Row_Mode, iters: int) -> u64 {
	return row_rpc_logs(ctx.rpc_logs_1000, mode, iters)
}

row_rpc_logs_4000 :: proc(ctx: ^Ctx, mode: Row_Mode, iters: int) -> u64 {
	return row_rpc_logs(ctx.rpc_logs_4000, mode, iters)
}

row_rpc_receipt :: proc(ctx: ^Ctx, mode: Row_Mode, iters: int) -> u64 {
	if mode == .Verify {
		maybe, err := decode_receipt_envelope(ctx.rpc_receipt, context.allocator)
		assert(err == nil, "receipt decode failed")
		r, ok := maybe.?
		assert(ok, "receipt missing")
		h := feed_receipt(FNV_OFFSET, r)
		rpc.receipt_destroy(&r, context.allocator)
		return h
	}
	sink: u64 = 0
	for i in 0 ..< iters {
		maybe, err := decode_receipt_envelope(ctx.rpc_receipt, context.allocator)
		if err == nil {
			if r, ok := maybe.?; ok {
				sink ~= u64(r.transaction_hash[0]) | (r.gas_used << 8) | u64(len(r.logs))
				if len(r.logs) > 0 {
					consume_log(&sink, r.logs[0])
				}
				rpc.receipt_destroy(&r, context.allocator)
			}
		}
		sink = (sink ~ u64(i)) * FNV_PRIME
	}
	return sink
}

row_rpc_block :: proc(ctx: ^Ctx, mode: Row_Mode, iters: int) -> u64 {
	if mode == .Verify {
		maybe, err := decode_block_client(ctx.rpc_block, context.allocator)
		assert(err == nil, "block decode failed")
		b, ok := maybe.?
		assert(ok, "block missing")
		h := feed_block(FNV_OFFSET, b)
		rpc.block_header_destroy(&b, context.allocator)
		return h
	}
	sink: u64 = 0
	for i in 0 ..< iters {
		maybe, err := decode_block_client(ctx.rpc_block, context.allocator)
		if err == nil {
			if b, ok := maybe.?; ok {
				sink ~= b.timestamp | (b.gas_used << 8) | u64(len(b.transaction_hashes))
				if len(b.transaction_hashes) > 0 {
					sink ~= u64(b.transaction_hashes[0][0])
				}
				rpc.block_header_destroy(&b, context.allocator)
			}
		}
		sink = (sink ~ u64(i)) * FNV_PRIME
	}
	return sink
}

@(private)
build_balance_request :: proc(ctx: ^Ctx, id: u64, allocator: runtime.Allocator) -> (string, strings.Builder) {
	b := strings.builder_make(allocator)
	rpc.request_begin(&b, id, "eth_getBalance")
	rpc.param_address(&b, ctx.balance_addr)
	rpc.param_block_tag(&b, rpc.Block_Tag_Name.Latest)
	rpc.request_end(&b)
	return strings.to_string(b), b
}

row_rpc_get_balance_request :: proc(ctx: ^Ctx, mode: Row_Mode, iters: int) -> u64 {
	if mode == .Verify {
		s, b := build_balance_request(ctx, ctx.balance_id, context.allocator)
		defer strings.builder_destroy(&b)
		canon, ok := canonical_json(transmute([]u8)s)
		assert(ok, "balance request canonicalization failed")
		assert(canon == ctx.balance_canonical, "balance request fixture mismatch")
		h := fnv_str(FNV_OFFSET, canon)
		delete(canon, context.allocator)
		return h
	}
	sink: u64 = 0
	for i in 0 ..< iters {
		s, b := build_balance_request(ctx, ctx.balance_id + u64(i & 7), context.allocator)
		consume_str(&sink, s)
		strings.builder_destroy(&b)
		sink = (sink ~ u64(i)) * FNV_PRIME
	}
	return sink
}

row_userop_v08_hash :: proc(ctx: ^Ctx, mode: Row_Mode, iters: int) -> u64 {
	if mode == .Verify {
		h, err := client.user_operation_hash(&ctx.userop)
		assert(err == .None, "userop hash failed")
		assert(h == ctx.userop_expected_hash, "userop hash fixture mismatch")
		return fnv_hash(FNV_OFFSET, h)
	}
	sink: u64 = 0
	for i in 0 ..< iters {
		ctx.userop.nonce = types.u256_from_u64(42 + u64(i & 7))
		h, err := client.user_operation_hash(&ctx.userop)
		if err == .None {
			consume_hash(&sink, h)
		}
		sink = (sink ~ u64(i)) * FNV_PRIME
	}
	return sink
}
