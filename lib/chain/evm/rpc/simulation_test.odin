package evm_rpc

import "base:runtime"
import "core:fmt"
import "core:mem"
import "core:strings"
import "core:testing"
import types "onaz:chain/evm/types"

SIM_ADDR_A_HEX :: "0xf39fd6e51aad88f6f4ce6ab8827279cfffb92266"
SIM_ADDR_B_HEX :: "0x70997970c51812dc3a010c7d01b50e0d17dc79c8"
SIM_HASH_1_HEX :: "0x1111111111111111111111111111111111111111111111111111111111111111"
SIM_HASH_2_HEX :: "0x2222222222222222222222222222222222222222222222222222222222222222"
SIM_HASH_3_HEX :: "0x3333333333333333333333333333333333333333333333333333333333333333"
SIM_HASH_4_HEX :: "0x4444444444444444444444444444444444444444444444444444444444444444"
SIM_HASH_5_HEX :: "0x5555555555555555555555555555555555555555555555555555555555555555"
SIM_PREFIX :: `{"jsonrpc":"2.0","id":1,"method":"eth_call","params":[`

@(private)
sim_test_addr :: proc(hex: string) -> types.Address {
	addr, err := parse_data_address(hex)
	assert(err == nil)
	return addr
}

@(private)
sim_test_hash :: proc(hex: string) -> types.Hash {
	h, err := parse_data_hash(hex)
	assert(err == nil)
	return h
}

@(private)
sim_test_render :: proc(t: ^testing.T, params: Eth_Call_Params) -> (string, bool) {
	b := strings.builder_make()
	defer strings.builder_destroy(&b)
	request_begin(&b, 1, "eth_call")
	err := eth_call_params_write(&b, params)
	if err != .None {
		return "", false
	}
	request_end(&b)
	out, aerr := strings.clone(strings.to_string(b))
	testing.expect(t, aerr == nil)
	return out, aerr == nil
}

@(private)
sim_test_expect_prefix_unchanged :: proc(t: ^testing.T, params: Eth_Call_Params, err_want: Simulation_Error) {
	b := strings.builder_make()
	defer strings.builder_destroy(&b)
	strings.write_string(&b, SIM_PREFIX)
	before := strings.to_string(b)
	err := eth_call_params_write(&b, params)
	testing.expect_value(t, err, err_want)
	testing.expect_value(t, strings.to_string(b), before)
}

@(private)
sim_test_addr_n :: proc(n: u8) -> types.Address {
	addr: types.Address
	addr[len(addr) - 1] = n
	return addr
}

@(private)
sim_test_hash_n :: proc(n: u8) -> types.Hash {
	hash: types.Hash
	hash[len(hash) - 1] = n
	return hash
}

@(private)
sim_test_params_size :: proc(t: ^testing.T, params: Eth_Call_Params) -> int {
	b := strings.builder_make()
	defer strings.builder_destroy(&b)
	strings.write_string(&b, SIM_PREFIX)
	err := eth_call_params_write(&b, params)
	testing.expect_value(t, err, .None)
	return len(b.buf) - len(SIM_PREFIX)
}

@(test)
test_simulation_eth_call_basic_wire :: proc(t: ^testing.T) {
	call := Call_Request{
		from     = sim_test_addr(SIM_ADDR_A_HEX),
		to       = sim_test_addr(SIM_ADDR_B_HEX),
		gas      = 21000,
		value    = types.u256_from_u64(1),
		data     = []u8{0xa9, 0x05, 0x9c, 0xbb},
		nonce    = 42,
		chain_id = 1,
	}
	params := Eth_Call_Params{call = call, block = Block_Tag_Name.Latest}
	got, ok := sim_test_render(t, params)
	testing.expect(t, ok)
	want := `{"jsonrpc":"2.0","id":1,"method":"eth_call","params":[` +
		`{"from":"` + SIM_ADDR_A_HEX + `","to":"` + SIM_ADDR_B_HEX +
		`","gas":"0x5208","value":"0x1","data":"0xa9059cbb","nonce":"0x2a","chainId":"0x1"},"latest"]}`
	testing.expect_value(t, got, want)
	if ok {
		delete(got)
	}

	block_number := Eth_Call_Params{call = Call_Request{to = sim_test_addr(SIM_ADDR_B_HEX)}, block = Block_Tag(u64(123))}
	got_num, num_ok := sim_test_render(t, block_number)
	testing.expect(t, num_ok)
	want_num := `{"jsonrpc":"2.0","id":1,"method":"eth_call","params":[` +
		`{"to":"` + SIM_ADDR_B_HEX + `"},"0x7b"]}`
	testing.expect_value(t, got_num, want_num)
	if num_ok {
		delete(got_num)
	}
}

@(test)
test_simulation_state_and_block_override_wire :: proc(t: ^testing.T) {
	h1 := sim_test_hash(SIM_HASH_1_HEX)
	h2 := sim_test_hash(SIM_HASH_2_HEX)
	h3 := sim_test_hash(SIM_HASH_3_HEX)
	h4 := sim_test_hash(SIM_HASH_4_HEX)
	h5 := sim_test_hash(SIM_HASH_5_HEX)
	a := sim_test_addr(SIM_ADDR_A_HEX)
	b := sim_test_addr(SIM_ADDR_B_HEX)
	params := Eth_Call_Params{
		call  = Call_Request{to = b},
		block = Block_Tag_Name.Latest,
		state_overrides = Maybe(State_Overrides)(State_Overrides{
			{
				address            = a,
				balance            = types.u256_from_u64(0xde0b6b3a7640000),
				nonce              = 42,
				code               = []u8{0x60, 0x00},
				state              = []Storage_Override{{slot = h1, value = h2}},
				move_precompile_to = b,
			},
			{
				address    = b,
				state_diff = []Storage_Override{{slot = h3, value = h4}},
			},
		}),
		block_overrides = Maybe(Block_Overrides)(Block_Overrides{
			number           = 123456,
			prev_randao      = h5,
			time             = 1700000000,
			gas_limit        = 30000000,
			fee_recipient    = a,
			base_fee_per_gas = types.u256_from_u64(1000000000),
			blob_base_fee    = types.u256_from_u64(1),
		}),
	}
	got, ok := sim_test_render(t, params)
	testing.expect(t, ok)
	want_params := `{"to":"` + SIM_ADDR_B_HEX + `"},"latest",` +
		`{"` + SIM_ADDR_A_HEX + `":{"balance":"0xde0b6b3a7640000","nonce":"0x2a","code":"0x6000"` +
		`,"state":{"` + SIM_HASH_1_HEX + `":"` + SIM_HASH_2_HEX + `"},"movePrecompileToAddress":"` + SIM_ADDR_B_HEX + `"}` +
		`,"` + SIM_ADDR_B_HEX + `":{"stateDiff":{"` + SIM_HASH_3_HEX + `":"` + SIM_HASH_4_HEX + `"}}},` +
		`{"number":"0x1e240","prevRandao":"` + SIM_HASH_5_HEX + `","time":"0x6553f100"` +
		`,"gasLimit":"0x1c9c380","feeRecipient":"` + SIM_ADDR_A_HEX + `","baseFeePerGas":"0x3b9aca00","blobBaseFee":"0x1"}]}`
	want_b := strings.builder_make()
	defer strings.builder_destroy(&want_b)
	strings.write_string(&want_b, SIM_PREFIX)
	strings.write_string(&want_b, want_params)
	testing.expect_value(t, got, strings.to_string(want_b))
	if ok {
		delete(got)
	}
}

@(test)
test_simulation_nil_vs_empty_overrides :: proc(t: ^testing.T) {
	a := sim_test_addr(SIM_ADDR_A_HEX)
	b := sim_test_addr(SIM_ADDR_B_HEX)
	inputs := Eth_Call_Params{
		call  = Call_Request{to = a},
		block = Block_Tag_Name.Latest,
		state_overrides = Maybe(State_Overrides)(State_Overrides{
			{address = a},
			{address = b, code = []u8{}},
		}),
	}
	got, ok := sim_test_render(t, inputs)
	testing.expect(t, ok)
	want := SIM_PREFIX + `{"to":"` + SIM_ADDR_A_HEX + `"},"latest",{"` + SIM_ADDR_A_HEX + `":{},"` +
		SIM_ADDR_B_HEX + `":{"code":"0x"}}]}`
	testing.expect_value(t, got, want)
	if ok {
		delete(got)
	}

	empty_state := Eth_Call_Params{
		call            = Call_Request{to = a},
		block           = Block_Tag_Name.Latest,
		state_overrides = Maybe(State_Overrides)(State_Overrides{{address = a, state = []Storage_Override{}}}),
	}
	got_state, state_ok := sim_test_render(t, empty_state)
	testing.expect(t, state_ok)
	testing.expect_value(t, got_state, SIM_PREFIX+`{"to":"`+SIM_ADDR_A_HEX+`"},"latest",{"`+SIM_ADDR_A_HEX+`":{"state":{}}}]}`)
	if state_ok {
		delete(got_state)
	}

	empty_diff := Eth_Call_Params{
		call            = Call_Request{to = a},
		block           = Block_Tag_Name.Latest,
		state_overrides = Maybe(State_Overrides)(State_Overrides{{address = a, state_diff = []Storage_Override{}}}),
	}
	got_diff, diff_ok := sim_test_render(t, empty_diff)
	testing.expect(t, diff_ok)
	testing.expect_value(t, got_diff, SIM_PREFIX+`{"to":"`+SIM_ADDR_A_HEX+`"},"latest",{"`+SIM_ADDR_A_HEX+`":{"stateDiff":{}}}]}`)
	if diff_ok {
		delete(got_diff)
	}

	empty_set := Eth_Call_Params{
		call            = Call_Request{to = a},
		block           = Block_Tag_Name.Latest,
		state_overrides = Maybe(State_Overrides)(State_Overrides{}),
	}
	got_set, set_ok := sim_test_render(t, empty_set)
	testing.expect(t, set_ok)
	testing.expect_value(t, got_set, SIM_PREFIX+`{"to":"`+SIM_ADDR_A_HEX+`"},"latest",{}]}`)
	if set_ok {
		delete(got_set)
	}

	block_only := Eth_Call_Params{
		call            = Call_Request{to = a},
		block           = Block_Tag_Name.Latest,
		block_overrides = Maybe(Block_Overrides)(Block_Overrides{number = 1}),
	}
	got_block, block_ok := sim_test_render(t, block_only)
	testing.expect(t, block_ok)
	testing.expect_value(t, got_block, SIM_PREFIX+`{"to":"`+SIM_ADDR_A_HEX+`"},"latest",null,{"number":"0x1"}]}`)
	if block_ok {
		delete(got_block)
	}

	empty_block := Eth_Call_Params{
		call            = Call_Request{to = a},
		block           = Block_Tag_Name.Latest,
		block_overrides = Maybe(Block_Overrides)(Block_Overrides{}),
	}
	got_empty_block, empty_block_ok := sim_test_render(t, empty_block)
	testing.expect(t, empty_block_ok)
	testing.expect_value(t, got_empty_block, SIM_PREFIX+`{"to":"`+SIM_ADDR_A_HEX+`"},"latest",null,{}]}`)
	if empty_block_ok {
		delete(got_empty_block)
	}
}

@(test)
test_simulation_rejects_invalid_state_overrides :: proc(t: ^testing.T) {
	a := sim_test_addr(SIM_ADDR_A_HEX)
	b := sim_test_addr(SIM_ADDR_B_HEX)
	h1 := sim_test_hash(SIM_HASH_1_HEX)
	h2 := sim_test_hash(SIM_HASH_2_HEX)
	base := Eth_Call_Params{call = Call_Request{to = a}, block = Block_Tag_Name.Latest}

	both := base
	both.state_overrides = Maybe(State_Overrides)(State_Overrides{{
		address    = a,
		state      = []Storage_Override{},
		state_diff = []Storage_Override{},
	}})
	sim_test_expect_prefix_unchanged(t, both, .State_And_State_Diff)

	dup_account := base
	dup_account.state_overrides = Maybe(State_Overrides)(State_Overrides{{address = a}, {address = b}, {address = a}})
	sim_test_expect_prefix_unchanged(t, dup_account, .Duplicate_Account)

	dup_state_slot := base
	dup_state_slot.state_overrides = Maybe(State_Overrides)(State_Overrides{{
		address = a,
		state   = []Storage_Override{{slot = h1, value = h2}, {slot = h1, value = h2}},
	}})
	sim_test_expect_prefix_unchanged(t, dup_state_slot, .Duplicate_Slot)

	dup_diff_slot := base
	dup_diff_slot.state_overrides = Maybe(State_Overrides)(State_Overrides{{
		address    = a,
		state_diff = []Storage_Override{{slot = h1, value = h2}, {slot = h1, value = h2}},
	}})
	sim_test_expect_prefix_unchanged(t, dup_diff_slot, .Duplicate_Slot)
}

@(test)
test_simulation_rejects_invalid_fees_and_blocks :: proc(t: ^testing.T) {
	a := sim_test_addr(SIM_ADDR_A_HEX)
	block := Block_Tag_Name.Latest
	sim_test_expect_prefix_unchanged(t, Eth_Call_Params{
		call  = Call_Request{to = a, gas_price = types.u256_from_u64(1), max_fee_per_gas = types.u256_from_u64(2)},
		block = block,
	}, .Invalid_Fee_Fields)
	sim_test_expect_prefix_unchanged(t, Eth_Call_Params{
		call  = Call_Request{to = a, gas_price = types.u256_from_u64(1), max_priority_fee_per_gas = types.u256_from_u64(1)},
		block = block,
	}, .Invalid_Fee_Fields)
	sim_test_expect_prefix_unchanged(t, Eth_Call_Params{
		call  = Call_Request{to = a, max_fee_per_gas = types.u256_from_u64(1), max_priority_fee_per_gas = types.u256_from_u64(2)},
		block = block,
	}, .Invalid_Fee_Fields)
	sim_test_expect_prefix_unchanged(t, Eth_Call_Params{
		call  = Call_Request{to = a, max_priority_fee_per_gas = types.u256_from_u64(1)},
		block = block,
	}, .Invalid_Fee_Fields)
	sim_test_expect_prefix_unchanged(t, Eth_Call_Params{
		call  = Call_Request{to = a},
		block = nil,
	}, .Invalid_Block)
	bad_tag: Block_Tag = Block_Tag_Name(99)
	sim_test_expect_prefix_unchanged(t, Eth_Call_Params{call = Call_Request{to = a}, block = bad_tag}, .Invalid_Block)
	sim_test_expect_prefix_unchanged(t, Eth_Call_Params{
		call            = Call_Request{to = a},
		block           = block,
		block_overrides = Maybe(Block_Overrides)(Block_Overrides{gas_limit = 0}),
	}, .Invalid_Block)
	sim_test_expect_prefix_unchanged(t, Eth_Call_Params{
		call  = Call_Request{to = a},
		block = block,
		state_overrides = Maybe(State_Overrides)(State_Overrides{
			{address = a},
			{address = a},
		}),
	}, .Duplicate_Account)
	valid_gas := Eth_Call_Params{call = Call_Request{to = a, gas_price = types.u256_from_u64(7)}, block = block}
	valid_1559 := Eth_Call_Params{
		call = Call_Request{
			to = a,
			max_fee_per_gas = types.u256_from_u64(9),
			max_priority_fee_per_gas = types.u256_from_u64(2),
		},
		block = block,
	}
	testing.expect_value(t, eth_call_params_validate(valid_gas), .None)
	testing.expect_value(t, eth_call_params_validate(valid_1559), .None)
	testing.expect_value(t, eth_call_params_write(nil, valid_gas), .Invalid_Builder)
}

@(private)
Simulation_Test_Alloc_State :: struct {
	backing:     runtime.Allocator,
	fail_at:     int,
	alloc_count: int,
}

@(private)
simulation_test_alloc_proc :: proc(
	allocator_data: rawptr,
	mode: runtime.Allocator_Mode,
	size, alignment: int,
	old_memory: rawptr,
	old_size: int,
	location := #caller_location,
) -> ([]u8, runtime.Allocator_Error) {
	state := (^Simulation_Test_Alloc_State)(allocator_data)
	switch mode {
	case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
		index := state.alloc_count
		state.alloc_count += 1
		if state.fail_at >= 0 && index >= state.fail_at {
			return nil, .Out_Of_Memory
		}
		return state.backing.procedure(
			state.backing.data, mode, size, alignment, old_memory, old_size, location,
		)
	case .Free, .Free_All, .Query_Features, .Query_Info:
		return state.backing.procedure(
			state.backing.data, mode, size, alignment, old_memory, old_size, location,
		)
	}
	return nil, .Mode_Not_Implemented
}

@(test)
test_simulation_presized_fixed_exact_fit_zero_alloc :: proc(t: ^testing.T) {
	a := sim_test_addr(SIM_ADDR_A_HEX)
	h1 := sim_test_hash(SIM_HASH_1_HEX)
	h2 := sim_test_hash(SIM_HASH_2_HEX)
	slots := [1]Storage_Override{{slot = h1, value = h2}}
	accounts := [1]State_Override_Account{{address = a, state = slots[:]}}
	params := Eth_Call_Params{
		call            = Call_Request{to = a, data = []u8{0xde, 0xad, 0xbe, 0xef}},
		block           = Block_Tag_Name.Latest,
		state_overrides = Maybe(State_Overrides)(accounts[:]),
	}
	needed := sim_test_params_size(t, params)
	total := len(SIM_PREFIX) + needed
	expected_full, expected_ok := sim_test_render(t, params)
	testing.expect(t, expected_ok)
	defer if expected_ok {
		delete(expected_full)
	}
	expected := expected_full[:len(expected_full) - 2]

	builder_state := Simulation_Test_Alloc_State{backing = context.allocator, fail_at = -1}
	builder_alloc := runtime.Allocator{procedure = simulation_test_alloc_proc, data = &builder_state}
	scratch_state := Simulation_Test_Alloc_State{backing = context.allocator, fail_at = -1}
	scratch_alloc := runtime.Allocator{procedure = simulation_test_alloc_proc, data = &scratch_state}
	b, b_err := strings.builder_make_len_cap(0, total, builder_alloc)
	testing.expect(t, b_err == nil)
	strings.write_string(&b, SIM_PREFIX)
	before_builder := builder_state.alloc_count
	before_scratch := scratch_state.alloc_count
	err := eth_call_params_write(&b, params, scratch_alloc)
	testing.expect_value(t, err, .None)
	testing.expect_value(t, len(b.buf), total)
	testing.expect_value(t, cap(b.buf), total)
	testing.expect_value(t, builder_state.alloc_count, before_builder)
	testing.expect_value(t, scratch_state.alloc_count, before_scratch)
	testing.expect_value(t, strings.to_string(b), expected)
	strings.builder_destroy(&b)

	more_cap := total + 32
	b2 := strings.builder_make_len_cap(0, more_cap)
	defer strings.builder_destroy(&b2)
	strings.write_string(&b2, SIM_PREFIX)
	cap_before := cap(b2.buf)
	err2 := eth_call_params_write(&b2, params)
	testing.expect_value(t, err2, .None)
	testing.expect_value(t, cap(b2.buf), cap_before)
	testing.expect_value(t, len(b2.buf), total)
	testing.expect_value(t, strings.to_string(b2), expected)

	backing: [1024]u8
	testing.expect(t, total < len(backing))
	for i in 0 ..< len(backing) {
		backing[i] = 0xa5
	}
	fixed := strings.builder_from_bytes(backing[:total])
	old_proc := fixed.buf.allocator.procedure
	old_data := fixed.buf.allocator.data
	strings.write_string(&fixed, SIM_PREFIX)
	fixed_err := eth_call_params_write(&fixed, params, scratch_alloc)
	testing.expect_value(t, fixed_err, .None)
	testing.expect_value(t, len(fixed.buf), total)
	testing.expect_value(t, strings.to_string(fixed), expected)
	testing.expect_value(t, backing[total], u8(0xa5))
	testing.expect(t, fixed.buf.allocator.procedure == old_proc && fixed.buf.allocator.data == old_data)

	for i in 0 ..< len(backing) {
		backing[i] = 0xa5
	}
	tiny := strings.builder_from_bytes(backing[:total - 1])
	tiny_proc := tiny.buf.allocator.procedure
	tiny_data := tiny.buf.allocator.data
	strings.write_string(&tiny, SIM_PREFIX)
	tiny_len := len(tiny.buf)
	tiny_cap := cap(tiny.buf)
	tiny_raw := raw_data(tiny.buf)
	tiny_err := eth_call_params_write(&tiny, params, scratch_alloc)
	testing.expect_value(t, tiny_err, .Allocation_Failed)
	testing.expect_value(t, len(tiny.buf), tiny_len)
	testing.expect_value(t, cap(tiny.buf), tiny_cap)
	testing.expect_value(t, strings.to_string(tiny), SIM_PREFIX)
	testing.expect(t, raw_data(tiny.buf) == tiny_raw)
	testing.expect(t, tiny.buf.allocator.procedure == tiny_proc && tiny.buf.allocator.data == tiny_data)
	for i in len(SIM_PREFIX) ..< total - 1 {
		testing.expect_value(t, backing[i], u8(0xa5))
	}
}

@(test)
test_simulation_builder_growth_oom_and_restore :: proc(t: ^testing.T) {
	a := sim_test_addr(SIM_ADDR_A_HEX)
	params := Eth_Call_Params{call = Call_Request{to = a}, block = Block_Tag_Name.Latest}
	needed := sim_test_params_size(t, params)
	expected_full, expected_ok := sim_test_render(t, params)
	testing.expect(t, expected_ok)
	defer if expected_ok {
		delete(expected_full)
	}
	expected := expected_full[:len(expected_full) - 2]

	grow_state := Simulation_Test_Alloc_State{backing = context.allocator, fail_at = -1}
	grow_alloc := runtime.Allocator{procedure = simulation_test_alloc_proc, data = &grow_state}
	gb, gerr := strings.builder_make_len_cap(0, len(SIM_PREFIX), grow_alloc)
	testing.expect(t, gerr == nil)
	defer strings.builder_destroy(&gb)
	strings.write_string(&gb, SIM_PREFIX)
	start_len := len(gb.buf)
	start_cap := cap(gb.buf)
	start_raw := raw_data(gb.buf)
	start_proc := gb.buf.allocator.procedure
	start_data := gb.buf.allocator.data
	start_allocs := grow_state.alloc_count
	grow_state.fail_at = start_allocs
	err := eth_call_params_write(&gb, params, context.allocator)
	testing.expect_value(t, err, .Allocation_Failed)
	testing.expect_value(t, len(gb.buf), start_len)
	testing.expect_value(t, cap(gb.buf), start_cap)
	testing.expect(t, raw_data(gb.buf) == start_raw)
	testing.expect(t, gb.buf.allocator.procedure == start_proc && gb.buf.allocator.data == start_data)
	testing.expect_value(t, strings.to_string(gb), SIM_PREFIX)
	testing.expect_value(t, grow_state.alloc_count, start_allocs + 1)

	grow_state.fail_at = -1
	err_ok := eth_call_params_write(&gb, params, context.allocator)
	testing.expect_value(t, err_ok, .None)
	testing.expect_value(t, len(gb.buf), start_len + needed)
	testing.expect_value(t, cap(gb.buf), start_len + needed)
	testing.expect_value(t, strings.to_string(gb), expected)

	fail_state := Simulation_Test_Alloc_State{backing = context.allocator, fail_at = 0}
	fail_alloc := runtime.Allocator{procedure = simulation_test_alloc_proc, data = &fail_state}
	old_context := context.allocator
	context.allocator = fail_alloc
	zero_builder: strings.Builder
	zero_err := eth_call_params_write(&zero_builder, params)
	context.allocator = old_context
	testing.expect_value(t, zero_err, .Allocation_Failed)
	testing.expect_value(t, len(zero_builder.buf), 0)
	testing.expect_value(t, cap(zero_builder.buf), 0)
	testing.expect(t, raw_data(zero_builder.buf) == nil)
	testing.expect(t, zero_builder.buf.allocator.procedure == nil && zero_builder.buf.allocator.data == nil)
	testing.expect_value(t, fail_state.alloc_count, 1)
}

@(test)
test_simulation_duplicate_validation_small :: proc(t: ^testing.T) {
	small_accounts: [4]State_Override_Account
	small_slots: [4]Storage_Override
	for i in 0 ..< 4 {
		small_accounts[i] = State_Override_Account{
			address = sim_test_addr_n(u8(i + 1)),
			state   = small_slots[i:i + 1],
		}
		small_slots[i] = Storage_Override{slot = sim_test_hash_n(u8(i + 1)), value = sim_test_hash_n(9)}
	}
	small_params := Eth_Call_Params{
		call            = Call_Request{to = sim_test_addr(SIM_ADDR_A_HEX)},
		block           = Block_Tag_Name.Latest,
		state_overrides = Maybe(State_Overrides)(small_accounts[:]),
	}
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	ta := mem.tracking_allocator(&track)
	before := track.total_allocation_count
	testing.expect_value(t, eth_call_params_validate(small_params, ta), .None)
	testing.expect_value(t, track.total_allocation_count - before, i64(0))

	dup_small_accounts := small_accounts
	dup_small_accounts[3].address = dup_small_accounts[0].address
	dup_small_params := small_params
	dup_small_params.state_overrides = Maybe(State_Overrides)(dup_small_accounts[:])
	before = track.total_allocation_count
	testing.expect_value(t, eth_call_params_validate(dup_small_params, ta), .Duplicate_Account)
	testing.expect_value(t, track.total_allocation_count - before, i64(0))

	dup_small_slot_account := State_Override_Account{
		address = sim_test_addr_n(1),
		state   = small_slots[:],
	}
	dup_small_slot_account.state = Maybe([]Storage_Override)([]Storage_Override{
		small_slots[0],
		small_slots[1],
		small_slots[2],
		small_slots[0],
	})
	dup_small_slot_params := small_params
	dup_small_slot_params.state_overrides = Maybe(State_Overrides)(State_Overrides{dup_small_slot_account})
	before = track.total_allocation_count
	testing.expect_value(t, eth_call_params_validate(dup_small_slot_params, ta), .Duplicate_Slot)
	testing.expect_value(t, track.total_allocation_count - before, i64(0))
}

@(test)
test_simulation_duplicate_validation_large_and_oom :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	ta := mem.tracking_allocator(&track)

	large_accounts: [5]State_Override_Account
	large_slots: [5]Storage_Override
	for i in 0 ..< 5 {
		large_accounts[i] = State_Override_Account{
			address = sim_test_addr_n(u8(i + 1)),
			state   = large_slots[i:i + 1],
		}
		large_slots[i] = Storage_Override{slot = sim_test_hash_n(u8(i + 1)), value = sim_test_hash_n(9)}
	}
	large_params := Eth_Call_Params{
		call            = Call_Request{to = sim_test_addr(SIM_ADDR_A_HEX)},
		block           = Block_Tag_Name.Latest,
		state_overrides = Maybe(State_Overrides)(large_accounts[:]),
	}
	before := track.total_allocation_count
	testing.expect_value(t, eth_call_params_validate(large_params, ta), .None)
	large_allocs := track.total_allocation_count - before
	testing.expect(t, large_allocs >= 1)
	testing.expect_value(t, len(track.allocation_map), 0)

	dup_large_accounts := large_accounts
	dup_large_accounts[4].address = dup_large_accounts[0].address
	dup_large_params := large_params
	dup_large_params.state_overrides = Maybe(State_Overrides)(dup_large_accounts[:])
	before = track.total_allocation_count
	testing.expect_value(t, eth_call_params_validate(dup_large_params, ta), .Duplicate_Account)
	testing.expect(t, track.total_allocation_count - before >= 1)
	testing.expect_value(t, len(track.allocation_map), 0)

	large_slot_account := State_Override_Account{
		address = sim_test_addr_n(1),
		state   = Maybe([]Storage_Override)([]Storage_Override{
			large_slots[0],
			large_slots[1],
			large_slots[2],
			large_slots[3],
			large_slots[0],
		}),
	}
	large_slot_params := large_params
	large_slot_params.state_overrides = Maybe(State_Overrides)(State_Overrides{large_slot_account})
	before = track.total_allocation_count
	testing.expect_value(t, eth_call_params_validate(large_slot_params, ta), .Duplicate_Slot)
	testing.expect(t, track.total_allocation_count - before >= 1)
	testing.expect_value(t, len(track.allocation_map), 0)

	// OOM at every validation-scratch allocation leaves the builder untouched.
	count_state := Simulation_Test_Alloc_State{backing = context.allocator, fail_at = -1}
	count_alloc := runtime.Allocator{procedure = simulation_test_alloc_proc, data = &count_state}
	small_slot_accounts: [5]State_Override_Account
	small_slot_accounts[0] = State_Override_Account{address = sim_test_addr_n(1), state = large_slots[:]}
	for i in 1 ..< 5 {
		small_slot_accounts[i] = State_Override_Account{address = sim_test_addr_n(u8(i + 1))}
	}
	combined_params := Eth_Call_Params{
		call            = Call_Request{to = sim_test_addr(SIM_ADDR_A_HEX)},
		block           = Block_Tag_Name.Latest,
		state_overrides = Maybe(State_Overrides)(small_slot_accounts[:]),
	}
	testing.expect_value(t, eth_call_params_validate(combined_params, count_alloc), .None)
	total_scratch_allocs := count_state.alloc_count
	testing.expect(t, total_scratch_allocs >= 2)
	for fail_at in 0 ..< total_scratch_allocs {
		fail_state := Simulation_Test_Alloc_State{backing = context.allocator, fail_at = fail_at}
		fail_alloc := runtime.Allocator{procedure = simulation_test_alloc_proc, data = &fail_state}
		fb := strings.builder_make()
		strings.write_string(&fb, SIM_PREFIX)
		ferr := eth_call_params_write(&fb, combined_params, fail_alloc)
		testing.expect_value(t, ferr, .Allocation_Failed)
		testing.expect_value(t, strings.to_string(fb), SIM_PREFIX)
		strings.builder_destroy(&fb)
	}
}

@(test)
test_simulation_borrowed_inputs_alias_lifetime :: proc(t: ^testing.T) {
	a := sim_test_addr(SIM_ADDR_A_HEX)
	h1 := sim_test_hash(SIM_HASH_1_HEX)
	h2 := sim_test_hash(SIM_HASH_2_HEX)
	data := []u8{0xde, 0xad, 0xbe, 0xef}
	code := []u8{0x60, 0x00}
	slots := [1]Storage_Override{{slot = h1, value = h2}}
	accounts := [1]State_Override_Account{{address = a, code = code, state = slots[:]}}
	params := Eth_Call_Params{
		call            = Call_Request{to = a, data = data},
		block           = Block_Tag_Name.Latest,
		state_overrides = Maybe(State_Overrides)(accounts[:]),
	}
	needed := sim_test_params_size(t, params)
	total := len(SIM_PREFIX) + needed
	expected_full, expected_ok := sim_test_render(t, params)
	testing.expect(t, expected_ok)
	defer if expected_ok {
		delete(expected_full)
	}
	expected := expected_full[:len(expected_full) - 2]
	backing: [1024]u8
	fixed := strings.builder_from_bytes(backing[:total])
	strings.write_string(&fixed, SIM_PREFIX)
	err := eth_call_params_write(&fixed, params)
	testing.expect_value(t, err, .None)
	testing.expect_value(t, strings.to_string(fixed), expected)
	output_copy, copy_err := strings.clone(strings.to_string(fixed))
	testing.expect(t, copy_err == nil)
	defer if copy_err == nil {
		delete(output_copy)
	}
	testing.expect(t, data[0] == 0xde && code[0] == 0x60 && slots[0].slot == h1 && slots[0].value == h2)
	testing.expect(t, rawptr(raw_data(fixed.buf)) != rawptr(raw_data(data)))
	testing.expect(t, rawptr(raw_data(fixed.buf)) != rawptr(raw_data(code)))
	data[0] = 0x00
	code[0] = 0xff
	slots[0].value = types.Hash{}
	accounts[0].address = types.Address{}
	testing.expect_value(t, strings.to_string(fixed), output_copy)
}

@(test)
test_simulation_measured_allocations :: proc(t: ^testing.T) {
	a := sim_test_addr(SIM_ADDR_A_HEX)
	h1 := sim_test_hash(SIM_HASH_1_HEX)
	h2 := sim_test_hash(SIM_HASH_2_HEX)
	slots := [1]Storage_Override{{slot = h1, value = h2}}
	accounts := [1]State_Override_Account{{address = a, state = slots[:]}}
	one_params := Eth_Call_Params{
		call            = Call_Request{to = a},
		block           = Block_Tag_Name.Latest,
		state_overrides = Maybe(State_Overrides)(accounts[:]),
	}
	needed := sim_test_params_size(t, one_params)
	total := len(SIM_PREFIX) + needed

	builder_state := Simulation_Test_Alloc_State{backing = context.allocator, fail_at = -1}
	builder_alloc := runtime.Allocator{procedure = simulation_test_alloc_proc, data = &builder_state}
	scratch_state := Simulation_Test_Alloc_State{backing = context.allocator, fail_at = -1}
	scratch_alloc := runtime.Allocator{procedure = simulation_test_alloc_proc, data = &scratch_state}
	b, b_err := strings.builder_make_len_cap(0, total, builder_alloc)
	testing.expect(t, b_err == nil)
	strings.write_string(&b, SIM_PREFIX)
	before_builder := builder_state.alloc_count
	before_scratch := scratch_state.alloc_count
	err_one := eth_call_params_write(&b, one_params, scratch_alloc)
	presized_builder_allocs := builder_state.alloc_count - before_builder
	presized_scratch_allocs := scratch_state.alloc_count - before_scratch
	testing.expect_value(t, err_one, .None)
	testing.expect_value(t, len(b.buf), total)
	testing.expect_value(t, presized_builder_allocs, 0)
	testing.expect_value(t, presized_scratch_allocs, 0)
	strings.builder_destroy(&b)

	grow_track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&grow_track, context.allocator)
	grow_ta := mem.tracking_allocator(&grow_track)
	grow_b, grow_err := strings.builder_make_len_cap(0, len(SIM_PREFIX), grow_ta)
	testing.expect(t, grow_err == nil)
	strings.write_string(&grow_b, SIM_PREFIX)
	before_grow_count := grow_track.total_allocation_count
	before_grow_bytes := grow_track.total_memory_allocated
	err_grow := eth_call_params_write(&grow_b, one_params, grow_ta)
	grow_allocs := grow_track.total_allocation_count - before_grow_count
	grow_bytes := grow_track.total_memory_allocated - before_grow_bytes
	testing.expect_value(t, err_grow, .None)
	testing.expect_value(t, len(grow_b.buf), total)
	testing.expect_value(t, cap(grow_b.buf), total)
	testing.expect_value(t, grow_allocs, i64(1))
	strings.builder_destroy(&grow_b)
	testing.expect_value(t, len(grow_track.allocation_map), 0)
	mem.tracking_allocator_destroy(&grow_track)

	large_slots: [5]Storage_Override
	large_accounts: [5]State_Override_Account
	for i in 0 ..< 5 {
		large_slots[i] = Storage_Override{slot = sim_test_hash_n(u8(i + 1)), value = sim_test_hash_n(9)}
		large_accounts[i] = State_Override_Account{
			address = sim_test_addr_n(u8(i + 1)),
			state   = large_slots[i:i + 1],
		}
	}
	large_accounts[0].state = large_slots[:]
	large_params := Eth_Call_Params{
		call            = Call_Request{to = a},
		block           = Block_Tag_Name.Latest,
		state_overrides = Maybe(State_Overrides)(large_accounts[:]),
	}
	large_track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&large_track, context.allocator)
	large_ta := mem.tracking_allocator(&large_track)
	before_large_count := large_track.total_allocation_count
	before_large_bytes := large_track.total_memory_allocated
	err_large := eth_call_params_validate(large_params, large_ta)
	large_allocs := large_track.total_allocation_count - before_large_count
	large_bytes := large_track.total_memory_allocated - before_large_bytes
	testing.expect_value(t, err_large, .None)
	testing.expect(t, large_allocs >= 2)
	testing.expect_value(t, len(large_track.allocation_map), 0)
	mem.tracking_allocator_destroy(&large_track)

	fmt.printfln(
		"simulation params costs: presized_builder_allocs=%d presized_scratch_allocs=%d " +
		"grow_allocs=%d grow_bytes=%d large_duplicate_scratch_allocs=%d large_duplicate_scratch_bytes=%d",
		presized_builder_allocs, presized_scratch_allocs, grow_allocs, grow_bytes,
		large_allocs, large_bytes,
	)
}
