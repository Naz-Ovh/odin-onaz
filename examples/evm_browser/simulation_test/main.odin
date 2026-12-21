#+build js
package main

import "base:runtime"
import "core:strings"
import browser "onaz:chain/evm/rpc/browser"
import rpc "onaz:chain/evm/rpc"
import types "onaz:chain/evm/types"

foreign import sim_test_lib "sim_browser_test"

foreign sim_test_lib {
	report_event :: proc "contextless" (
		channel: i32,
		id: u64,
		result_ptr: rawptr,
		result_len: i32,
		err_present: i32,
		err_kind: i32,
		err_code: i64,
		message_ptr: rawptr,
		message_len: i32,
		data_ptr: rawptr,
		data_len: i32,
	) ---
	report_fail :: proc "contextless" (ptr: rawptr, len: i32) ---
}

SIM_ADDR_A_HEX :: "0xf39fd6e51aad88f6f4ce6ab8827279cfffb92266"
SIM_ADDR_B_HEX :: "0x70997970c51812dc3a010c7d01b50e0d17dc79c8"
SIM_HASH_1_HEX :: "0x1111111111111111111111111111111111111111111111111111111111111111"
SIM_HASH_2_HEX :: "0x2222222222222222222222222222222222222222222222222222222222222222"
SIM_HASH_3_HEX :: "0x3333333333333333333333333333333333333333333333333333333333333333"
SIM_HASH_4_HEX :: "0x4444444444444444444444444444444444444444444444444444444444444444"
SIM_HASH_5_HEX :: "0x5555555555555555555555555555555555555555555555555555555555555555"

Test_State :: struct {
	fetch:        browser.Fetch_Adapter,
	provider:     browser.Provider_Adapter,
	addr_a:       types.Address,
	addr_b:       types.Address,
	h1:           types.Hash,
	h2:           types.Hash,
	h3:           types.Hash,
	h4:           types.Hash,
	h5:           types.Hash,
	initialized:  bool,
}

Params_Scratch :: struct {
	code_two:       [2]u8,
	data_transfer:  [4]u8,
	slots:          [2]rpc.Storage_Override,
	accounts:       [4]rpc.State_Override_Account,
	access_entries: [2]rpc.Access_List_Entry,
	access_keys:    [2]types.Hash,
	empty_keys:     [0]types.Hash,
	oom_slots:      [5]rpc.Storage_Override,
	oom_accounts:   [5]rpc.State_Override_Account,
}

Test_Alloc_State :: struct {
	backing:     runtime.Allocator,
	fail_at:     int,
	alloc_count: int,
}

test_state: Test_State
scratch: Params_Scratch
test_alloc_state: Test_Alloc_State

test_alloc_proc :: proc(
	allocator_data: rawptr,
	mode: runtime.Allocator_Mode,
	size, alignment: int,
	old_memory: rawptr,
	old_size: int,
	location := #caller_location,
) -> ([]u8, runtime.Allocator_Error) {
	state := (^Test_Alloc_State)(allocator_data)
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

test_fail :: proc(message: string) {
	report_fail(rawptr(raw_data(message)), i32(len(message)))
}

sim_test_report_event :: proc(channel: i32, event: browser.Adapter_Event) {
	result_ptr: rawptr
	if len(event.result) > 0 {
		result_ptr = rawptr(raw_data(event.result))
	}
	err_present: i32
	err_kind: i32
	err_code: i64
	message: string
	data: string
	switch err in event.err {
	case nil:
	case rpc.Rpc_Error:
		err_present = 1
		err_kind = 1
		err_code = err.code
		message = err.message
		data = err.data
	case rpc.Transport_Error:
		err_present = 1
		err_kind = 2
		err_code = i64(err)
	case rpc.Decode_Error:
		err_present = 1
		err_kind = 3
		err_code = i64(err)
	}
	message_ptr: rawptr
	if len(message) > 0 {
		message_ptr = rawptr(raw_data(message))
	}
	data_ptr: rawptr
	if len(data) > 0 {
		data_ptr = rawptr(raw_data(data))
	}
	report_event(
		channel,
		event.id,
		result_ptr,
		i32(len(event.result)),
		err_present,
		err_kind,
		err_code,
		message_ptr,
		i32(len(message)),
		data_ptr,
		i32(len(data)),
	)
}

sim_test_fetch_event :: proc(user: rawptr, event: browser.Adapter_Event) {
	_ = user
	sim_test_report_event(0, event)
}

sim_test_provider_event :: proc(user: rawptr, event: browser.Adapter_Event) {
	_ = user
	sim_test_report_event(1, event)
}

@(export, link_name="sim_test_init")
sim_test_init :: proc() -> i32 {
	addr_a, addr_a_err := rpc.parse_data_address(SIM_ADDR_A_HEX)
	addr_b, addr_b_err := rpc.parse_data_address(SIM_ADDR_B_HEX)
	h1, h1_err := rpc.parse_data_hash(SIM_HASH_1_HEX)
	h2, h2_err := rpc.parse_data_hash(SIM_HASH_2_HEX)
	h3, h3_err := rpc.parse_data_hash(SIM_HASH_3_HEX)
	h4, h4_err := rpc.parse_data_hash(SIM_HASH_4_HEX)
	h5, h5_err := rpc.parse_data_hash(SIM_HASH_5_HEX)
	if addr_a_err != nil || addr_b_err != nil || h1_err != nil || h2_err != nil ||
		h3_err != nil || h4_err != nil || h5_err != nil {
		test_fail("fixed fixture hex parse failed")
		return 1
	}
	test_state.addr_a = addr_a
	test_state.addr_b = addr_b
	test_state.h1 = h1
	test_state.h2 = h2
	test_state.h3 = h3
	test_state.h4 = h4
	test_state.h5 = h5
	scratch.code_two = [2]u8{0x60, 0x00}
	scratch.data_transfer = [4]u8{0xa9, 0x05, 0x9c, 0xbb}
	scratch.access_keys = [2]types.Hash{h1, h2}
	test_alloc_state = Test_Alloc_State{backing = context.allocator, fail_at = -1, alloc_count = 0}
	test_alloc := runtime.Allocator{procedure = test_alloc_proc, data = &test_alloc_state}
	fetch, ferr := browser.fetch_adapter_init(
		"http://simulation.test/rpc",
		browser.Adapter_Options{
			capacity = 4,
			user     = &test_state,
			on_event = sim_test_fetch_event,
		},
		test_alloc,
	)
	if ferr != nil {
		test_fail("fetch adapter init failed")
		return 2
	}
	test_state.fetch = fetch
	provider, perr := browser.provider_adapter_init(browser.Adapter_Options{
		capacity = 4,
		user     = &test_state,
		on_event = sim_test_provider_event,
	}, test_alloc)
	if perr != nil {
		browser.fetch_adapter_destroy(&test_state.fetch)
		test_fail("provider adapter init failed")
		return 3
	}
	test_state.provider = provider
	test_state.initialized = true
	return 0
}

@(export, link_name="sim_test_destroy")
sim_test_destroy :: proc() {
	if !test_state.initialized {
		return
	}
	browser.provider_adapter_destroy(&test_state.provider)
	browser.fetch_adapter_destroy(&test_state.fetch)
	test_state.initialized = false
}

sim_test_send :: proc(case_id: i32, use_provider: i32, params: rpc.Eth_Call_Params) -> i32 {
	build := strings.builder_make()
	defer strings.builder_destroy(&build)
	if case_id == 110 {
		return i32(rpc.eth_call_params_write(nil, params))
	}
	strings.write_byte(&build, '[')
	err := rpc.eth_call_params_write(&build, params)
	if err != .None {
		return i32(err)
	}
	strings.write_byte(&build, ']')
	params_json := strings.to_string(build)
	if use_provider != 0 {
		_, aerr := browser.provider_adapter_begin(&test_state.provider, "eth_call", params_json)
		if aerr != nil {
			test_fail("provider adapter begin failed")
			return -1
		}
		return 0
	}
	_, aerr := browser.fetch_adapter_begin(&test_state.fetch, "eth_call", params_json)
	if aerr != nil {
		test_fail("fetch adapter begin failed")
		return -1
	}
	return 0
}

sim_test_build_valid_0 :: proc(params: ^rpc.Eth_Call_Params) {
	scratch.slots = [2]rpc.Storage_Override{
		{slot = test_state.h1, value = test_state.h2},
		{slot = test_state.h3, value = test_state.h4},
	}
	scratch.accounts[0] = rpc.State_Override_Account{
		address            = test_state.addr_a,
		balance            = types.u256_from_u64(0xde0b6b3a7640000),
		nonce              = 42,
		code               = scratch.code_two[:],
		state              = Maybe([]rpc.Storage_Override)(scratch.slots[:1]),
		move_precompile_to = test_state.addr_b,
	}
	scratch.accounts[1] = rpc.State_Override_Account{
		address    = test_state.addr_b,
		state_diff = Maybe([]rpc.Storage_Override)(scratch.slots[1:2]),
	}
	params^ = rpc.Eth_Call_Params{
		call            = rpc.Call_Request{to = test_state.addr_b},
		block           = rpc.Block_Tag_Name.Latest,
		state_overrides = Maybe(rpc.State_Overrides)(scratch.accounts[:2]),
		block_overrides = Maybe(rpc.Block_Overrides)(rpc.Block_Overrides{
			number           = 123456,
			prev_randao      = test_state.h5,
			time             = 1700000000,
			gas_limit        = 30000000,
			fee_recipient    = test_state.addr_a,
			base_fee_per_gas = types.u256_from_u64(1000000000),
			blob_base_fee    = types.u256_from_u64(1),
		}),
	}
}

sim_test_build_valid_1 :: proc(params: ^rpc.Eth_Call_Params) {
	params^ = rpc.Eth_Call_Params{
		call = rpc.Call_Request{
			from        = test_state.addr_a,
			to          = test_state.addr_b,
			gas         = 0,
			gas_price   = types.u256_from_u64(0),
			value       = types.u256_from_u64(0),
			data        = Maybe([]u8)([]u8{}),
			nonce       = 0,
			chain_id    = 0,
			access_list = Maybe([]rpc.Access_List_Entry)([]rpc.Access_List_Entry{}),
		},
		block           = rpc.Block_Tag(u64(0)),
		state_overrides = Maybe(rpc.State_Overrides)(rpc.State_Overrides{}),
		block_overrides = Maybe(rpc.Block_Overrides)(rpc.Block_Overrides{}),
	}
}

sim_test_build_valid_2 :: proc(params: ^rpc.Eth_Call_Params) {
	scratch.access_entries[0] = rpc.Access_List_Entry{
		address      = test_state.addr_b,
		storage_keys = scratch.access_keys[:],
	}
	scratch.access_entries[1] = rpc.Access_List_Entry{
		address      = test_state.addr_a,
		storage_keys = scratch.empty_keys[:],
	}
	params^ = rpc.Eth_Call_Params{
		call = rpc.Call_Request{
			to                       = test_state.addr_b,
			gas                      = 21000,
			max_fee_per_gas          = types.u256_from_u64(10),
			max_priority_fee_per_gas = types.u256_from_u64(2),
			value                    = types.u256_from_u64(1),
			data                     = scratch.data_transfer[:],
			nonce                    = 42,
			chain_id                 = 1,
			access_list              = Maybe([]rpc.Access_List_Entry)(scratch.access_entries[:]),
		},
		block           = rpc.Block_Tag(u64(123)),
		block_overrides = Maybe(rpc.Block_Overrides)(rpc.Block_Overrides{number = 1}),
	}
}

sim_test_build_valid_3 :: proc(params: ^rpc.Eth_Call_Params) {
	scratch.accounts[0] = rpc.State_Override_Account{
		address = test_state.addr_a,
		code    = Maybe([]u8)([]u8{}),
	}
	scratch.accounts[1] = rpc.State_Override_Account{
		address = test_state.addr_b,
		state   = Maybe([]rpc.Storage_Override)([]rpc.Storage_Override{}),
	}
	params^ = rpc.Eth_Call_Params{
		call            = rpc.Call_Request{to = test_state.addr_a},
		block           = rpc.Block_Tag_Name.Latest,
		state_overrides = Maybe(rpc.State_Overrides)(scratch.accounts[:2]),
	}
}

sim_test_build_valid_4 :: proc(params: ^rpc.Eth_Call_Params) {
	scratch.accounts[0] = rpc.State_Override_Account{
		address    = test_state.addr_a,
		state_diff = Maybe([]rpc.Storage_Override)([]rpc.Storage_Override{}),
	}
	scratch.accounts[1] = rpc.State_Override_Account{address = test_state.addr_b}
	params^ = rpc.Eth_Call_Params{
		call            = rpc.Call_Request{to = test_state.addr_a},
		block           = rpc.Block_Tag_Name.Pending,
		state_overrides = Maybe(rpc.State_Overrides)(scratch.accounts[:2]),
		block_overrides = Maybe(rpc.Block_Overrides)(rpc.Block_Overrides{time = 0}),
	}
}

sim_test_build_valid_5 :: proc(params: ^rpc.Eth_Call_Params) {
	params^ = rpc.Eth_Call_Params{
		call  = rpc.Call_Request{to = test_state.addr_b},
		block = rpc.Block_Tag_Name.Latest,
	}
}

sim_test_build_valid :: proc(case_id: i32, params: ^rpc.Eth_Call_Params) -> bool {
	switch case_id {
	case 0:
		sim_test_build_valid_0(params)
		return true
	case 1:
		sim_test_build_valid_1(params)
		return true
	case 2:
		sim_test_build_valid_2(params)
		return true
	case 3:
		sim_test_build_valid_3(params)
		return true
	case 4:
		sim_test_build_valid_4(params)
		return true
	case 5:
		sim_test_build_valid_5(params)
		return true
	case:
		return false
	}
}

sim_test_build_invalid :: proc(case_id: i32, params: ^rpc.Eth_Call_Params) -> bool {
	switch case_id {
	case 100:
		params^ = rpc.Eth_Call_Params{
			call = rpc.Call_Request{
				to        = test_state.addr_a,
				gas_price = types.u256_from_u64(1),
				max_fee_per_gas = types.u256_from_u64(2),
			},
			block = rpc.Block_Tag_Name.Latest,
		}
	case 101:
		params^ = rpc.Eth_Call_Params{
			call = rpc.Call_Request{
				to                       = test_state.addr_a,
				max_priority_fee_per_gas = types.u256_from_u64(1),
			},
			block = rpc.Block_Tag_Name.Latest,
		}
	case 102:
		params^ = rpc.Eth_Call_Params{
			call = rpc.Call_Request{
				to                       = test_state.addr_a,
				max_fee_per_gas          = types.u256_from_u64(1),
				max_priority_fee_per_gas = types.u256_from_u64(2),
			},
			block = rpc.Block_Tag_Name.Latest,
		}
	case 103:
		params^ = rpc.Eth_Call_Params{call = rpc.Call_Request{to = test_state.addr_a}}
	case 104:
		bad_tag: rpc.Block_Tag = rpc.Block_Tag_Name(99)
		params^ = rpc.Eth_Call_Params{
			call  = rpc.Call_Request{to = test_state.addr_a},
			block = bad_tag,
		}
	case 105:
		params^ = rpc.Eth_Call_Params{
			call            = rpc.Call_Request{to = test_state.addr_a},
			block           = rpc.Block_Tag_Name.Latest,
			block_overrides = Maybe(rpc.Block_Overrides)(rpc.Block_Overrides{gas_limit = 0}),
		}
	case 106:
		scratch.accounts[0] = rpc.State_Override_Account{
			address    = test_state.addr_a,
			state      = Maybe([]rpc.Storage_Override)([]rpc.Storage_Override{}),
			state_diff = Maybe([]rpc.Storage_Override)([]rpc.Storage_Override{}),
		}
		params^ = rpc.Eth_Call_Params{
			call            = rpc.Call_Request{to = test_state.addr_a},
			block           = rpc.Block_Tag_Name.Latest,
			state_overrides = Maybe(rpc.State_Overrides)(scratch.accounts[:1]),
		}
	case 107:
		scratch.accounts[0] = rpc.State_Override_Account{address = test_state.addr_a}
		scratch.accounts[1] = rpc.State_Override_Account{address = test_state.addr_b}
		scratch.accounts[2] = rpc.State_Override_Account{address = test_state.addr_a}
		params^ = rpc.Eth_Call_Params{
			call            = rpc.Call_Request{to = test_state.addr_a},
			block           = rpc.Block_Tag_Name.Latest,
			state_overrides = Maybe(rpc.State_Overrides)(scratch.accounts[:3]),
		}
	case 108:
		scratch.slots = [2]rpc.Storage_Override{
			{slot = test_state.h1, value = test_state.h2},
			{slot = test_state.h1, value = test_state.h2},
		}
		scratch.accounts[0] = rpc.State_Override_Account{
			address = test_state.addr_a,
			state   = Maybe([]rpc.Storage_Override)(scratch.slots[:]),
		}
		params^ = rpc.Eth_Call_Params{
			call            = rpc.Call_Request{to = test_state.addr_a},
			block           = rpc.Block_Tag_Name.Latest,
			state_overrides = Maybe(rpc.State_Overrides)(scratch.accounts[:1]),
		}
	case 109:
		scratch.slots = [2]rpc.Storage_Override{
			{slot = test_state.h1, value = test_state.h2},
			{slot = test_state.h1, value = test_state.h2},
		}
		scratch.accounts[0] = rpc.State_Override_Account{
			address    = test_state.addr_a,
			state_diff = Maybe([]rpc.Storage_Override)(scratch.slots[:]),
		}
		params^ = rpc.Eth_Call_Params{
			call            = rpc.Call_Request{to = test_state.addr_a},
			block           = rpc.Block_Tag_Name.Latest,
			state_overrides = Maybe(rpc.State_Overrides)(scratch.accounts[:1]),
		}
	case 110:
		params^ = rpc.Eth_Call_Params{
			call  = rpc.Call_Request{to = test_state.addr_a},
			block = rpc.Block_Tag_Name.Latest,
		}
	case:
		return false
	}
	return true
}

sim_test_rpc_error_code :: proc(err: rpc.Error) -> i32 {
	switch e in err {
	case nil:
		return 0
	case rpc.Decode_Error:
		switch e {
		case .None:
			return 0
		case .Invalid_Json:
			return 20
		case .Wrong_Type:
			return 21
		case .Overflow:
			return 22
		case .Allocation_Failed:
			return 23
		case .Invalid_Envelope:
			return 24
		case .Missing_Result:
			return 25
		case .Missing_Error:
			return 26
		case .Invalid_Id:
			return 27
		case .Invalid_Quantity:
			return 28
		case .Invalid_Hex:
			return 29
		case .Invalid_Address:
			return 30
		case .Invalid_Hash:
			return 31
		case .Missing_Field:
			return 32
		}
	case rpc.Rpc_Error:
		return 40
	case rpc.Transport_Error:
		switch e {
		case .Not_Configured:
			return 10
		case .Subscription_Queue_Full:
			return 11
		case .Not_Found:
			return 12
		case .Custom_Failed:
			return 13
		case .None, .Http_Failed, .Http_Status, .Response_Too_Large,
			.Unsupported_Transport, .Mock_Response_Invalid, .Ws_Failed,
			.Subscription_Not_Found:
			return 19
		}
	}
	return 99
}

sim_test_build_oom_params :: proc(params: ^rpc.Eth_Call_Params) {
	for i in 0 ..< 5 {
		acc_addr := test_state.addr_a
		acc_addr[len(acc_addr) - 1] = u8(i + 1)
		slot_key := test_state.h1
		slot_key[len(slot_key) - 1] = u8(i + 1)
		slot_val := test_state.h2
		slot_val[len(slot_val) - 1] = u8(i + 1)
		scratch.oom_slots[i] = rpc.Storage_Override{slot = slot_key, value = slot_val}
		scratch.oom_accounts[i] = rpc.State_Override_Account{address = acc_addr}
	}
	scratch.oom_accounts[0].state = Maybe([]rpc.Storage_Override)(scratch.oom_slots[:])
	params^ = rpc.Eth_Call_Params{
		call            = rpc.Call_Request{to = test_state.addr_b},
		block           = rpc.Block_Tag_Name.Latest,
		state_overrides = Maybe(rpc.State_Overrides)(scratch.oom_accounts[:]),
	}
}

@(export, link_name="sim_test_run_simulation")
sim_test_run_simulation :: proc(case_id: i32, use_provider: i32) -> i32 {
	if !test_state.initialized {
		test_fail("simulation test adapters not initialized")
		return -1
	}
	params: rpc.Eth_Call_Params
	built := false
	if case_id >= 0 && case_id <= 5 {
		built = sim_test_build_valid(case_id, &params)
	} else if case_id >= 100 && case_id <= 109 {
		built = sim_test_build_invalid(case_id, &params)
	}
	if !built {
		test_fail("unknown typed simulation fixture case")
		return -1
	}
	id: u64
	err: rpc.Error
	if use_provider != 0 {
		id, err = browser.provider_adapter_begin_simulation(&test_state.provider, params)
	} else {
		id, err = browser.fetch_adapter_begin_simulation(&test_state.fetch, params)
	}
	_ = id
	if err != nil {
		return sim_test_rpc_error_code(err)
	}
	return 0
}

@(export, link_name="sim_test_oom_begin")
sim_test_oom_begin :: proc(use_provider: i32, fail_at: i32) -> i32 {
	if !test_state.initialized {
		test_fail("simulation test adapters not initialized")
		return -1
	}
	params: rpc.Eth_Call_Params
	sim_test_build_oom_params(&params)
	test_alloc_state.fail_at = int(fail_at)
	test_alloc_state.alloc_count = 0
	id: u64
	err: rpc.Error
	if use_provider != 0 {
		id, err = browser.provider_adapter_begin_simulation(&test_state.provider, params)
	} else {
		id, err = browser.fetch_adapter_begin_simulation(&test_state.fetch, params)
	}
	test_alloc_state.fail_at = -1
	_ = id
	if err != nil {
		switch e in err {
		case rpc.Decode_Error:
			if e == .Allocation_Failed {
				return 0
			}
		case rpc.Rpc_Error, rpc.Transport_Error:
		}
		return sim_test_rpc_error_code(err)
	}
	return 1
}

@(export, link_name="sim_test_mutate_scratch")
sim_test_mutate_scratch :: proc() {
	scratch.slots = [2]rpc.Storage_Override{}
	scratch.accounts = [4]rpc.State_Override_Account{}
}

@(export, link_name="sim_test_pending")
sim_test_pending :: proc() -> i32 {
	return i32(browser.fetch_adapter_pending(&test_state.fetch) +
		browser.provider_adapter_pending(&test_state.provider))
}

@(export, link_name="sim_test_run")
sim_test_run :: proc(case_id: i32, use_provider: i32) -> i32 {
	if !test_state.initialized {
		test_fail("simulation test adapters not initialized")
		return -1
	}
	params: rpc.Eth_Call_Params
	built := false
	if case_id >= 0 && case_id <= 5 {
		built = sim_test_build_valid(case_id, &params)
	} else if case_id >= 100 && case_id <= 110 {
		built = sim_test_build_invalid(case_id, &params)
	}
	if !built {
		test_fail("unknown simulation fixture case")
		return -1
	}
	return sim_test_send(case_id, use_provider, params)
}

main :: proc() {}
