// Allocation-parity checks across every start length at capacity 160.
package evm_rpc

import "base:runtime"
import "core:mem"
import "core:strings"
import "core:testing"
import types "onaz:chain/evm/types"

@(private)
Compat_EVM_Ctx :: struct {
	addr_zero:        types.Address,
	addr:             types.Address,
	hash_zero:        types.Hash,
	hash:             types.Hash,
	u256_small:       types.U256,
	u256_large:       types.U256,
	bytes_small:      []u8,
	bytes_large:      []u8,
	call_empty:       Call_Request,
	call_small:       Call_Request,
	call_large:       Call_Request,
	filter_empty:     Log_Filter,
	filter_small:     Log_Filter,
	filter_large:     Log_Filter,
	percentiles_small: []f64,
	percentiles_large: []f64,
}

@(private)
Compat_EVM_Case :: enum u8 {
	Quantity_U64_Zero,
	Quantity_U64_Small,
	Quantity_U64_Large,
	Quantity_U256_Zero,
	Quantity_U256_Small,
	Quantity_U256_Large,
	Address_Zero,
	Address_Large,
	Hash_Zero,
	Hash_Large,
	Bytes_Empty,
	Bytes_Small,
	Bytes_Large,
	BlockTag_Latest,
	BlockTag_Earliest,
	BlockTag_Quantity_Zero,
	BlockTag_Quantity_Large,
	Call_Empty,
	Call_Small,
	Call_Large,
	LogFilter_Empty,
	LogFilter_Small,
	LogFilter_Large,
	Percentiles_Empty,
	Percentiles_Small,
	Percentiles_Large,
	Param_Raw,
	Param_Null,
	Param_Bool,
	Param_String,
}

@(private)
compat_apply_legacy_evm :: proc(b: ^strings.Builder, c: Compat_EVM_Case, ctx: ^Compat_EVM_Ctx) {
	switch c {
	case .Quantity_U64_Zero:
		legacy_quantity_u64(b, 0)
	case .Quantity_U64_Small:
		legacy_quantity_u64(b, 7)
	case .Quantity_U64_Large:
		legacy_quantity_u64(b, max(u64))
	case .Quantity_U256_Zero:
		legacy_quantity_u256(b, types.u256_from_u64(0))
	case .Quantity_U256_Small:
		legacy_quantity_u256(b, ctx.u256_small)
	case .Quantity_U256_Large:
		legacy_quantity_u256(b, ctx.u256_large)
	case .Address_Zero:
		legacy_address(b, ctx.addr_zero)
	case .Address_Large:
		legacy_address(b, ctx.addr)
	case .Hash_Zero:
		legacy_hash(b, ctx.hash_zero)
	case .Hash_Large:
		legacy_hash(b, ctx.hash)
	case .Bytes_Empty:
		legacy_bytes(b, nil)
	case .Bytes_Small:
		legacy_bytes(b, ctx.bytes_small)
	case .Bytes_Large:
		legacy_bytes(b, ctx.bytes_large)
	case .BlockTag_Latest:
		legacy_block_tag(b, Block_Tag_Name.Latest)
	case .BlockTag_Earliest:
		legacy_block_tag(b, Block_Tag_Name.Earliest)
	case .BlockTag_Quantity_Zero:
		legacy_block_tag(b, Block_Tag(u64(0)))
	case .BlockTag_Quantity_Large:
		legacy_block_tag(b, Block_Tag(max(u64)))
	case .Call_Empty:
		legacy_call_object(b, ctx.call_empty)
	case .Call_Small:
		legacy_call_object(b, ctx.call_small)
	case .Call_Large:
		legacy_call_object(b, ctx.call_large)
	case .LogFilter_Empty:
		legacy_log_filter(b, ctx.filter_empty)
	case .LogFilter_Small:
		legacy_log_filter(b, ctx.filter_small)
	case .LogFilter_Large:
		legacy_log_filter(b, ctx.filter_large)
	case .Percentiles_Empty:
		legacy_percentiles(b, nil)
	case .Percentiles_Small:
		legacy_percentiles(b, ctx.percentiles_small)
	case .Percentiles_Large:
		legacy_percentiles(b, ctx.percentiles_large)
	case .Param_Raw:
		legacy_raw(b, `{"a":1}`)
	case .Param_Null:
		legacy_null(b)
	case .Param_Bool:
		legacy_bool(b, true)
	case .Param_String:
		legacy_param_string(b, "escaped \"value\"\n")
	}
}

@(private)
compat_apply_new_evm :: proc(b: ^strings.Builder, c: Compat_EVM_Case, ctx: ^Compat_EVM_Ctx) {
	switch c {
	case .Quantity_U64_Zero:
		param_quantity_u64(b, 0)
	case .Quantity_U64_Small:
		param_quantity_u64(b, 7)
	case .Quantity_U64_Large:
		param_quantity_u64(b, max(u64))
	case .Quantity_U256_Zero:
		param_quantity_u256(b, types.u256_from_u64(0))
	case .Quantity_U256_Small:
		param_quantity_u256(b, ctx.u256_small)
	case .Quantity_U256_Large:
		param_quantity_u256(b, ctx.u256_large)
	case .Address_Zero:
		param_address(b, ctx.addr_zero)
	case .Address_Large:
		param_address(b, ctx.addr)
	case .Hash_Zero:
		param_hash(b, ctx.hash_zero)
	case .Hash_Large:
		param_hash(b, ctx.hash)
	case .Bytes_Empty:
		param_bytes(b, nil)
	case .Bytes_Small:
		param_bytes(b, ctx.bytes_small)
	case .Bytes_Large:
		param_bytes(b, ctx.bytes_large)
	case .BlockTag_Latest:
		param_block_tag(b, Block_Tag_Name.Latest)
	case .BlockTag_Earliest:
		param_block_tag(b, Block_Tag_Name.Earliest)
	case .BlockTag_Quantity_Zero:
		param_block_tag(b, Block_Tag(u64(0)))
	case .BlockTag_Quantity_Large:
		param_block_tag(b, Block_Tag(max(u64)))
	case .Call_Empty:
		param_call_object(b, ctx.call_empty)
	case .Call_Small:
		param_call_object(b, ctx.call_small)
	case .Call_Large:
		param_call_object(b, ctx.call_large)
	case .LogFilter_Empty:
		param_log_filter(b, ctx.filter_empty)
	case .LogFilter_Small:
		param_log_filter(b, ctx.filter_small)
	case .LogFilter_Large:
		param_log_filter(b, ctx.filter_large)
	case .Percentiles_Empty:
		param_percentiles(b, nil)
	case .Percentiles_Small:
		param_percentiles(b, ctx.percentiles_small)
	case .Percentiles_Large:
		param_percentiles(b, ctx.percentiles_large)
	case .Param_Raw:
		param_raw(b, `{"a":1}`)
	case .Param_Null:
		param_null(b)
	case .Param_Bool:
		param_bool(b, true)
	case .Param_String:
		param_string(b, "escaped \"value\"\n")
	}
}

@(private)
compat_make_evm_builder :: proc(start: int, alloc: runtime.Allocator) -> strings.Builder {
	b := strings.builder_make_len_cap(start, 160, alloc)
	for i in 0 ..< start {
		// #no_bounds_check proof: len(b.buf) == start before filling.
		b.buf[i] = 'a'
	}
	return b
}

@(private)
compat_init_evm_ctx :: proc(ctx: ^Compat_EVM_Ctx) {
	for i in 0 ..< 20 {
		ctx.addr[i] = u8(i * 13 + 7)
	}
	for i in 0 ..< 32 {
		ctx.hash[i] = u8(i * 17 + 3)
	}
	ctx.u256_small = types.u256_from_u64(7)
	ctx.u256_large = types.U256_MAX
}

@(test)
test_evm_params_do_not_grow_earlier_than_legacy :: proc(t: ^testing.T) {
	ctx: Compat_EVM_Ctx
	compat_init_evm_ctx(&ctx)
	small_buf := [4]u8{0, 1, 0xab, 0xff}
	large_buf: [513]u8
	for i in 0 ..< len(large_buf) {
		large_buf[i] = u8(i * 29 + 11)
	}
	ctx.bytes_small = small_buf[:]
	ctx.bytes_large = large_buf[:]
	access := [2]Access_List_Entry{
		{address = ctx.addr, storage_keys = []types.Hash{ctx.hash}},
		{address = ctx.addr, storage_keys = []types.Hash{}},
	}
	auth := [1]Authorization_List_Entry{{
		chain_id = types.u256_from_u64(1),
		address = ctx.addr,
		nonce = 42,
		y_parity = 1,
		r = types.U256_MAX,
		s = types.u256_from_u64(7),
	}}
	topics := [3]Maybe(types.Hash){ctx.hash, nil, types.Hash{}}
	ctx.call_small = Call_Request{to = ctx.addr}
	ctx.call_large = Call_Request{
		from = ctx.addr,
		to = ctx.addr,
		gas = max(u64),
		gas_price = types.u256_from_u64(100),
		max_fee_per_gas = types.U256_MAX,
		max_priority_fee_per_gas = types.u256_from_u64(2),
		value = types.u256_from_u64(0),
		data = ctx.bytes_large[:68],
		nonce = 9,
		chain_id = 1,
		access_list = access[:],
		authorization_list = auth[:],
	}
	ctx.filter_small = Log_Filter{from_block = Block_Tag_Name.Latest}
	ctx.filter_large = Log_Filter{
		from_block = Block_Tag(u64(100)),
		to_block = Block_Tag_Name.Earliest,
		block_hash = ctx.hash,
		address = ctx.addr,
		topics = topics[:],
	}
	ps_small := [3]f64{25, 50, 75}
	ps_large := [6]f64{0, 25, 50, 75, 99.9, 100}
	ctx.percentiles_small = ps_small[:]
	ctx.percentiles_large = ps_large[:]

	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	state := Rpc_Alloc_State{track = &track, fail_at = -1}
	alloc := rpc_alloc(&state)
	for start in 0 ..= 160 {
		for c in Compat_EVM_Case {
			ob := compat_make_evm_builder(start, alloc)
			state.calls = 0
			compat_apply_legacy_evm(&ob, c, &ctx)
			old_calls := state.calls
			nb := compat_make_evm_builder(start, alloc)
			for i in 0 ..< start {
				// #no_bounds_check proof: len(nb.buf) == start before filling.
				nb.buf[i] = 'a'
			}
			state.calls = 0
			compat_apply_new_evm(&nb, c, &ctx)
			new_calls := state.calls
			testing.expectf(t, strings.to_string(ob) == strings.to_string(nb), "bytes start=%d case=%v", start, c)
			strings.builder_destroy(&ob)
			strings.builder_destroy(&nb)
			if old_calls == 0 {
				testing.expectf(t, new_calls == 0, "start=%d case=%v new_calls=%d", start, c, new_calls)
			}
			testing.expectf(t, new_calls <= old_calls, "start=%d case=%v old=%d new=%d", start, c, old_calls, new_calls)
		}
	}
	testing.expect_value(t, len(track.allocation_map), 0)
	testing.expect_value(t, len(track.bad_free_array), 0)
}
