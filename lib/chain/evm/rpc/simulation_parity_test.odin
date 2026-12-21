package evm_rpc

import "core:strings"
import "core:testing"
import types "onaz:chain/evm/types"

@(test)
test_simulation_call_object_matches_existing_writer :: proc(t: ^testing.T) {
	from := sim_test_addr(SIM_ADDR_A_HEX)
	to := sim_test_addr(SIM_ADDR_B_HEX)
	key1 := sim_test_hash(SIM_HASH_1_HEX)
	key2 := sim_test_hash(SIM_HASH_2_HEX)
	call := Call_Request{
		from                     = from,
		to                       = to,
		gas                      = 21000,
		max_fee_per_gas          = types.u256_from_u64(9),
		max_priority_fee_per_gas = types.u256_from_u64(2),
		value                    = types.u256_from_u64(1),
		data                     = []u8{0xa9, 0x05, 0x9c, 0xbb},
		nonce                    = 42,
		chain_id                 = 1,
		access_list              = []Access_List_Entry{
			{address = to, storage_keys = []types.Hash{key1, key2}},
			{address = from, storage_keys = []types.Hash{}},
		},
		authorization_list       = []Authorization_List_Entry{
			{
				chain_id = types.u256_from_u64(1),
				address  = to,
				nonce    = 3,
				y_parity = 1,
				r        = types.u256_from_u64(0xaa),
				s        = types.u256_from_u64(0xbb),
			},
		},
	}
	block := Block_Tag(u64(123))
	sim_parity_check(t, call, block)
	legacy := call
	legacy.gas_price = types.u256_from_u64(7)
	legacy.max_fee_per_gas = nil
	legacy.max_priority_fee_per_gas = nil
	sim_parity_check(t, legacy, block)
}

@(private)
sim_parity_check :: proc(t: ^testing.T, call: Call_Request, block: Block_Tag) {
	expected_builder := strings.builder_make()
	defer strings.builder_destroy(&expected_builder)
	request_begin(&expected_builder, 1, "eth_call")
	param_call_object(&expected_builder, call)
	param_block_tag(&expected_builder, block)
	request_end(&expected_builder)
	params := Eth_Call_Params{call = call, block = block}
	got, ok := sim_test_render(t, params)
	testing.expect(t, ok)
	if ok {
		testing.expect_value(t, got, strings.to_string(expected_builder))
		delete(got)
	}
}
