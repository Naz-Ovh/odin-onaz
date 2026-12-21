package evm_rpc

import "base:runtime"
import "core:fmt"
import "core:mem"
import "core:strings"
import "core:testing"
import types "onaz:chain/evm/types"

SIMCALL_ADDR_A_HEX :: "0xf39fd6e51aad88f6f4ce6ab8827279cfffb92266"
SIMCALL_ADDR_B_HEX :: "0x70997970c51812dc3a010c7d01b50e0d17dc79c8"
SIMCALL_HASH_1_HEX :: "0x1111111111111111111111111111111111111111111111111111111111111111"
SIMCALL_HASH_2_HEX :: "0x2222222222222222222222222222222222222222222222222222222222222222"

@(private)
simcall_test_addr :: proc(hex: string) -> types.Address {
	addr, err := parse_data_address(hex)
	assert(err == nil)
	return addr
}

@(private)
simcall_test_hash :: proc(hex: string) -> types.Hash {
	h, err := parse_data_hash(hex)
	assert(err == nil)
	return h
}

@(private)
simcall_test_addr_n :: proc(n: u8) -> types.Address {
	addr: types.Address
	addr[len(addr) - 1] = n
	return addr
}

@(private)
simcall_test_hash_n :: proc(n: u8) -> types.Hash {
	h: types.Hash
	h[len(h) - 1] = n
	return h
}

@(private)
simcall_test_basic_params :: proc() -> Eth_Call_Params {
	return Eth_Call_Params{
		call  = Call_Request{to = simcall_test_addr(SIMCALL_ADDR_A_HEX)},
		block = Block_Tag_Name.Latest,
	}
}

@(private)
Simulate_Call_Test_Transport_State :: struct {
	response:    string,
	request:     []u8,
	send_count:  int,
	capture:     bool,
}

@(private)
simcall_test_send :: proc(
	user: rawptr,
	request: []u8,
	allocator: runtime.Allocator,
) -> ([]u8, Error) {
	st := (^Simulate_Call_Test_Transport_State)(user)
	st.send_count += 1
	if st.capture {
		if len(st.request) > 0 {
			delete(st.request)
		}
		cloned, cerr := make([]u8, len(request), context.allocator)
		if cerr != nil {
			return nil, Decode_Error.Allocation_Failed
		}
		copy(cloned, request)
		st.request = cloned
	}
	out, aerr := make([]u8, len(st.response), allocator)
	if aerr != nil {
		return nil, Decode_Error.Allocation_Failed
	}
	copy(out, transmute([]u8)st.response)
	return out, nil
}

@(private)
simcall_test_make_client :: proc(st: ^Simulate_Call_Test_Transport_State) -> Client {
	return client_init(Custom_Transport{user = rawptr(st), send = simcall_test_send})
}

@(private)
Simulate_Call_Test_Alloc_State :: struct {
	backing:     runtime.Allocator,
	fail_at:     int,
	alloc_count: int,
}

@(private)
simcall_test_alloc_proc :: proc(
	allocator_data: rawptr,
	mode: runtime.Allocator_Mode,
	size, alignment: int,
	old_memory: rawptr,
	old_size: int,
	location := #caller_location,
) -> ([]u8, runtime.Allocator_Error) {
	state := (^Simulate_Call_Test_Alloc_State)(allocator_data)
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
test_simulate_call_wire_parity_and_lifetime :: proc(t: ^testing.T) {
	a := simcall_test_addr(SIMCALL_ADDR_A_HEX)
	h1 := simcall_test_hash(SIMCALL_HASH_1_HEX)
	h2 := simcall_test_hash(SIMCALL_HASH_2_HEX)
	data := []u8{0xa9, 0x05, 0x9c, 0xbb}
	plain_call := Call_Request{to = a, data = data}
	plain_params := Eth_Call_Params{call = plain_call, block = Block_Tag_Name.Latest}

	plain_builder := strings.builder_make()
	defer strings.builder_destroy(&plain_builder)
	request_begin(&plain_builder, 1, "eth_call")
	param_call_object(&plain_builder, plain_call)
	param_block_tag(&plain_builder, Block_Tag_Name.Latest)
	request_end(&plain_builder)
	plain_want := strings.to_string(plain_builder)

	response := `{"jsonrpc":"2.0","id":1,"result":"0xdeadbeef"}`
	sync_state := Simulate_Call_Test_Transport_State{response = response, capture = true}
	defer if len(sync_state.request) > 0 {
		delete(sync_state.request)
	}
	c := simcall_test_make_client(&sync_state)
	defer client_destroy(&c)
	plain_bytes, plain_err := simulate_call(&c, plain_params)
	testing.expect(t, plain_err == nil)
	testing.expect_value(t, string(sync_state.request), plain_want)
	testing.expect_value(t, len(plain_bytes), 4)
	testing.expect_value(t, plain_bytes[0], u8(0xde))
	delete(plain_bytes)

	slots := [1]Storage_Override{{slot = h1, value = h2}}
	accounts := [1]State_Override_Account{{address = a, state = slots[:]}}
	params := Eth_Call_Params{
		call            = plain_call,
		block           = Block_Tag_Name.Latest,
		state_overrides = Maybe(State_Overrides)(accounts[:]),
	}
	expected_builder := strings.builder_make()
	defer strings.builder_destroy(&expected_builder)
	request_begin(&expected_builder, 1, "eth_call")
	write_err := eth_call_params_write(&expected_builder, params)
	testing.expect_value(t, write_err, .None)
	request_end(&expected_builder)
	want := strings.to_string(expected_builder)
	testing.expect(t, strings.contains(want, `"method":"eth_call"`))

	override_state := Simulate_Call_Test_Transport_State{response = response, capture = true}
	defer if len(override_state.request) > 0 {
		delete(override_state.request)
	}
	c2 := simcall_test_make_client(&override_state)
	defer client_destroy(&c2)
	sync_bytes, sync_err := simulate_call(&c2, params)
	testing.expect(t, sync_err == nil)
	testing.expect_value(t, string(override_state.request), want)
	testing.expect_value(t, len(sync_bytes), 4)
	delete(sync_bytes)

	session, session_err := async_session_init(2)
	testing.expect(t, session_err == nil)
	defer async_session_destroy(&session)
	id, req, begin_err := simulate_call_begin(&session, params)
	testing.expect(t, begin_err == nil)
	testing.expect_value(t, id, u64(1))
	testing.expect_value(t, string(req), want)
	testing.expect_value(t, len(req), len(want))

	// The request owns its payload; mutating borrowed input memory afterwards
	// must not change the already-built request.
	data[0] = 0x00
	slots[0].value = types.Hash{}
	accounts[0].address = types.Address{}
	testing.expect_value(t, string(req), want)

	response_text := `{"jsonrpc":"2.0","id":1,"result":"0xdeadbeef"}`
	response_buf, response_buf_err := make([]u8, len(response_text))
	testing.expect(t, response_buf_err == nil)
	defer delete(response_buf)
	copy(response_buf, transmute([]u8)response_text)
	out, complete_err := simulate_call_complete(&session, id, string(response_buf))
	testing.expect(t, complete_err == nil)
	testing.expect_value(t, len(out), 4)
	testing.expect_value(t, out[0], u8(0xde))
	testing.expect_value(t, out[3], u8(0xef))
	testing.expect_value(t, async_session_len(&session), 0)
	for i in 0 ..< len(response_buf) {
		response_buf[i] = 'x'
	}
	testing.expect_value(t, out[0], u8(0xde))
	testing.expect_value(t, out[3], u8(0xef))
	delete(out)
	delete(req)
}

@(test)
test_simulate_call_validation_and_sync_errors :: proc(t: ^testing.T) {
	a := simcall_test_addr(SIMCALL_ADDR_A_HEX)
	params := simcall_test_basic_params()
	state := Simulate_Call_Test_Transport_State{
		response = `{"jsonrpc":"2.0","id":1,"result":"0x01"}`,
		capture  = true,
	}
	defer if len(state.request) > 0 {
		delete(state.request)
	}
	c := simcall_test_make_client(&state)
	defer client_destroy(&c)

	dup_params := params
	dup_params.state_overrides = Maybe(State_Overrides)(State_Overrides{
		{address = a},
		{address = a},
	})
	bytes, err := simulate_call(&c, dup_params)
	testing.expect_value(t, err, Decode_Error.Wrong_Type)
	testing.expect_value(t, len(bytes), 0)
	testing.expect_value(t, state.send_count, 0)
	testing.expect_value(t, c.next_id, u64(1))

	bad_fee := params
	bad_fee.call.gas_price = types.u256_from_u64(1)
	bad_fee.call.max_fee_per_gas = types.u256_from_u64(2)
	_, fee_err := simulate_call(&c, bad_fee)
	testing.expect_value(t, fee_err, Decode_Error.Invalid_Quantity)
	testing.expect_value(t, state.send_count, 0)
	testing.expect_value(t, c.next_id, u64(1))

	session, session_err := async_session_init(2)
	testing.expect(t, session_err == nil)
	defer async_session_destroy(&session)
	bad_id, bad_req, bad_begin_err := simulate_call_begin(&session, dup_params)
	testing.expect_value(t, bad_begin_err, Decode_Error.Wrong_Type)
	testing.expect_value(t, bad_id, u64(0))
	testing.expect_value(t, len(bad_req), 0)
	testing.expect_value(t, async_session_len(&session), 0)
	testing.expect_value(t, session.next_id, u64(1))

	_, nil_c_err := simulate_call(nil, params)
	testing.expect_value(t, nil_c_err, Transport_Error.Not_Configured)
	nil_b_id, nil_b_req, _ := simulate_call_begin(nil, params)
	testing.expect_value(t, nil_b_id, u64(0))
	testing.expect_value(t, len(nil_b_req), 0)
	_, nil_complete_err := simulate_call_complete(nil, 1, "{}")
	testing.expect_value(t, nil_complete_err, Transport_Error.Not_Configured)

	// RPC errors keep the node's raw data JSON and ownership.
	state.response = `{"jsonrpc":"2.0","id":1,"error":{"code":3,"message":"execution reverted","data":{"reason":"custom","raw":"0xdead"}}}`
	state.send_count = 0
	_, rpc_err := simulate_call(&c, params)
	testing.expect(t, rpc_err != nil)
	rpc_ok := false
	switch e in rpc_err {
	case Rpc_Error:
		rpc_ok = true
		testing.expect_value(t, e.code, i64(3))
		testing.expect_value(t, e.message, "execution reverted")
		testing.expect_value(t, e.data, `{"reason":"custom","raw":"0xdead"}`)
	case Transport_Error, Decode_Error:
		testing.expect(t, false, "expected Rpc_Error")
	}
	testing.expect(t, rpc_ok)
	error_destroy(&rpc_err)
	testing.expect(t, rpc_err == nil)

	state.response = `{"jsonrpc":"2.0","id":2,"result":"0x123"}`
	_, bad_result := simulate_call(&c, params)
	testing.expect_value(t, bad_result, Decode_Error.Invalid_Hex)
}

@(test)
test_simulate_call_complete_semantics_and_error_data :: proc(t: ^testing.T) {
	params := simcall_test_basic_params()
	session, session_err := async_session_init(2)
	testing.expect(t, session_err == nil)
	defer async_session_destroy(&session)

	id1, req1, e1 := simulate_call_begin(&session, params)
	id2, req2, e2 := simulate_call_begin(&session, params)
	testing.expect(t, e1 == nil && e2 == nil)
	testing.expect_value(t, id1, u64(1))
	testing.expect_value(t, id2, u64(2))
	testing.expect(t, strings.contains(string(req2), `"id":2`))
	testing.expect_value(t, async_session_len(&session), 2)

	out2, cerr2 := simulate_call_complete(&session, id2, `{"jsonrpc":"2.0","id":2,"result":"0x01"}`)
	testing.expect_value(t, cerr2, nil)
	testing.expect_value(t, len(out2), 1)
	testing.expect_value(t, out2[0], u8(1))
	delete(out2)
	testing.expect_value(t, async_session_len(&session), 1)
	_, dup_err := simulate_call_complete(&session, id2, `{"jsonrpc":"2.0","id":2,"result":"0x01"}`)
	testing.expect_value(t, dup_err, Transport_Error.Not_Found)

	out1, cerr1 := simulate_call_complete(
		&session,
		id1,
		`{"jsonrpc":"2.0","id":1,"error":{"code":3,"message":"execution reverted","data":{"reason":"custom","raw":"0xdead"}}}`,
	)
	testing.expect_value(t, len(out1), 0)
	rpc_ok := false
	switch e in cerr1 {
	case Rpc_Error:
		rpc_ok = true
		testing.expect_value(t, e.code, i64(3))
		testing.expect_value(t, e.message, "execution reverted")
		testing.expect_value(t, e.data, `{"reason":"custom","raw":"0xdead"}`)
	case Transport_Error, Decode_Error:
		testing.expect(t, false, "expected Rpc_Error")
	}
	testing.expect(t, rpc_ok)
	error_destroy(&cerr1)
	testing.expect_value(t, async_session_len(&session), 0)
	delete(req1)
	delete(req2)
}

@(test)
test_simulate_call_capacity_cancel_and_terminal_errors :: proc(t: ^testing.T) {
	params := simcall_test_basic_params()
	session, serr := async_session_init(1)
	testing.expect(t, serr == nil)
	defer async_session_destroy(&session)
	id1, req1, e1 := simulate_call_begin(&session, params)
	testing.expect(t, e1 == nil)
	full_id, full_req, full_err := simulate_call_begin(&session, params)
	testing.expect_value(t, full_err, Transport_Error.Subscription_Queue_Full)
	testing.expect_value(t, full_id, u64(0))
	testing.expect_value(t, len(full_req), 0)
	testing.expect_value(t, async_session_len(&session), 1)
	testing.expect(t, async_cancel(&session, id1))
	delete(req1)
	id2, req2, e2 := simulate_call_begin(&session, params)
	testing.expect(t, e2 == nil)
	testing.expect_value(t, id2, u64(2))
	testing.expect_value(t, async_session_len(&session), 1)
	_, late_err := simulate_call_complete(&session, id1, `{"jsonrpc":"2.0","id":1,"result":"0x01"}`)
	testing.expect_value(t, late_err, Transport_Error.Not_Found)
	_, id_err := simulate_call_complete(&session, id2, `{"jsonrpc":"2.0","id":2,"result":"0x123"}`)
	testing.expect_value(t, id_err, Decode_Error.Invalid_Hex)
	testing.expect_value(t, async_session_len(&session), 0)
	delete(req2)

	mismatch, merr := async_session_init(2)
	testing.expect(t, merr == nil)
	defer async_session_destroy(&mismatch)
	mid1, mreq1, me1 := simulate_call_begin(&mismatch, params)
	mid2, mreq2, me2 := simulate_call_begin(&mismatch, params)
	testing.expect(t, me1 == nil && me2 == nil)
	_, id_mismatch := simulate_call_complete(&mismatch, mid1, `{"jsonrpc":"2.0","id":2,"result":"0x01"}`)
	testing.expect_value(t, id_mismatch, Decode_Error.Invalid_Id)
	testing.expect_value(t, async_session_len(&mismatch), 1)
	testing.expect(t, async_session_contains(&mismatch, mid2))
	empty_out, empty_err := simulate_call_complete(&mismatch, mid2, `{"jsonrpc":"2.0","id":2,"result":"0x"}`)
	testing.expect(t, empty_err == nil)
	testing.expect_value(t, len(empty_out), 0)
	testing.expect_value(t, async_session_len(&mismatch), 0)
	delete(mreq1)
	delete(mreq2)

	small, small_err := async_session_init(2, context.allocator, 32)
	testing.expect(t, small_err == nil)
	defer async_session_destroy(&small)
	sid, sreq, se := simulate_call_begin(&small, params)
	testing.expect(t, se == nil)
	_, too_big := simulate_call_complete(
		&small,
		sid,
		`{"jsonrpc":"2.0","id":1,"result":"0x111111111111111111111111111111111111111111"}`,
	)
	testing.expect_value(t, too_big, Transport_Error.Response_Too_Large)
	testing.expect_value(t, async_session_len(&small), 0)
	delete(sreq)
}

@(private)
simcall_test_begin_oom_loop :: proc(t: ^testing.T, params: Eth_Call_Params) {
	count_track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&count_track, context.allocator)
	count_state := Simulate_Call_Test_Alloc_State{
		backing = mem.tracking_allocator(&count_track),
		fail_at = -1,
	}
	count_alloc := runtime.Allocator{procedure = simcall_test_alloc_proc, data = &count_state}
	count_s, count_s_err := async_session_init(2)
	testing.expect(t, count_s_err == nil)
	id, req, err := simulate_call_begin(&count_s, params, count_alloc)
	testing.expect(t, err == nil)
	total := count_state.alloc_count
	testing.expect(t, total >= 1)
	delete(req, count_alloc)
	testing.expect(t, async_cancel(&count_s, id))
	async_session_destroy(&count_s)
	testing.expect_value(t, len(count_track.allocation_map), 0)
	mem.tracking_allocator_destroy(&count_track)

	for fail_idx in 0 ..< total {
		track: mem.Tracking_Allocator
		mem.tracking_allocator_init(&track, context.allocator)
		fail_state := Simulate_Call_Test_Alloc_State{
			backing = mem.tracking_allocator(&track),
			fail_at = fail_idx,
		}
		fail_alloc := runtime.Allocator{procedure = simcall_test_alloc_proc, data = &fail_state}
		s, serr := async_session_init(2)
		testing.expect(t, serr == nil)
		bad_id, bad_req, bad_err := simulate_call_begin(&s, params, fail_alloc)
		testing.expect_value(t, bad_err, Decode_Error.Allocation_Failed)
		testing.expect_value(t, bad_id, u64(0))
		testing.expect_value(t, len(bad_req), 0)
		testing.expect_value(t, async_session_len(&s), 0)
		testing.expect_value(t, s.next_id, u64(1))
		testing.expect_value(t, len(track.allocation_map), 0)
		async_session_destroy(&s)
		mem.tracking_allocator_destroy(&track)
	}
}

@(test)
test_simulate_call_begin_oom_no_slot_leaks :: proc(t: ^testing.T) {
	a := simcall_test_addr(SIMCALL_ADDR_A_HEX)
	h1 := simcall_test_hash(SIMCALL_HASH_1_HEX)
	h2 := simcall_test_hash(SIMCALL_HASH_2_HEX)
	slots := [1]Storage_Override{{slot = h1, value = h2}}
	accounts := [1]State_Override_Account{{address = a, state = slots[:]}}
	basic := Eth_Call_Params{
		call            = Call_Request{to = a},
		block           = Block_Tag_Name.Latest,
		state_overrides = Maybe(State_Overrides)(accounts[:]),
	}
	simcall_test_begin_oom_loop(t, basic)

	large_accounts: [5]State_Override_Account
	large_slots: [5]Storage_Override
	for i in 0 ..< 5 {
		large_slots[i] = Storage_Override{slot = simcall_test_hash_n(u8(i + 1)), value = simcall_test_hash_n(9)}
		large_accounts[i] = State_Override_Account{
			address = simcall_test_addr_n(u8(i + 1)),
			state   = []Storage_Override{{slot = simcall_test_hash_n(u8(i + 1)), value = simcall_test_hash_n(9)}},
		}
	}
	large_accounts[0].state = large_slots[:]
	large := Eth_Call_Params{
		call            = Call_Request{to = a},
		block           = Block_Tag_Name.Latest,
		state_overrides = Maybe(State_Overrides)(large_accounts[:]),
	}
	simcall_test_begin_oom_loop(t, large)

	count_track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&count_track, context.allocator)
	count_state := Simulate_Call_Test_Alloc_State{
		backing = mem.tracking_allocator(&count_track),
		fail_at = -1,
	}
	count_alloc := runtime.Allocator{procedure = simcall_test_alloc_proc, data = &count_state}
	count_session: Async_Session
	id, req, err := simulate_call_begin(&count_session, basic, count_alloc)
	testing.expect(t, err == nil)
	total := count_state.alloc_count
	testing.expect(t, total >= 2)
	delete(req, count_alloc)
	async_session_destroy(&count_session)
	testing.expect_value(t, len(count_track.allocation_map), 0)
	mem.tracking_allocator_destroy(&count_track)

	for fail_idx in 0 ..< total {
		track: mem.Tracking_Allocator
		mem.tracking_allocator_init(&track, context.allocator)
		fail_state := Simulate_Call_Test_Alloc_State{
			backing = mem.tracking_allocator(&track),
			fail_at = fail_idx,
		}
		fail_alloc := runtime.Allocator{procedure = simcall_test_alloc_proc, data = &fail_state}
		zero: Async_Session
		bad_id, bad_req, bad_err := simulate_call_begin(&zero, basic, fail_alloc)
		testing.expect_value(t, bad_err, Decode_Error.Allocation_Failed)
		testing.expect_value(t, bad_id, u64(0))
		testing.expect_value(t, len(bad_req), 0)
		testing.expect_value(t, async_session_len(&zero), 0)
		testing.expect_value(t, async_session_capacity(&zero), 0)
		testing.expect_value(t, zero.next_id, u64(0))
		testing.expect_value(t, len(track.allocation_map), 0)
		async_session_destroy(&zero)
		mem.tracking_allocator_destroy(&track)
	}
	_ = id
}

@(test)
test_simulate_call_sync_and_complete_oom_cleanup :: proc(t: ^testing.T) {
	params := simcall_test_basic_params()
	response := `{"jsonrpc":"2.0","id":1,"result":"0x01020304"}`

	count_track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&count_track, context.allocator)
	count_state := Simulate_Call_Test_Alloc_State{
		backing = mem.tracking_allocator(&count_track),
		fail_at = -1,
	}
	count_alloc := runtime.Allocator{procedure = simcall_test_alloc_proc, data = &count_state}
	transport := Simulate_Call_Test_Transport_State{response = response}
	c := simcall_test_make_client(&transport)
	defer client_destroy(&c)
	out, out_err := simulate_call(&c, params, count_alloc)
	testing.expect(t, out_err == nil)
	testing.expect_value(t, len(out), 4)
	delete(out, count_alloc)
	total_sync := count_state.alloc_count
	testing.expect(t, total_sync >= 4)
	testing.expect_value(t, len(count_track.allocation_map), 0)
	mem.tracking_allocator_destroy(&count_track)

	for fail_idx in 0 ..< total_sync {
		track: mem.Tracking_Allocator
		mem.tracking_allocator_init(&track, context.allocator)
		fail_state := Simulate_Call_Test_Alloc_State{
			backing = mem.tracking_allocator(&track),
			fail_at = fail_idx,
		}
		fail_alloc := runtime.Allocator{procedure = simcall_test_alloc_proc, data = &fail_state}
		transport_loop := Simulate_Call_Test_Transport_State{response = response}
		client_loop := simcall_test_make_client(&transport_loop)
		bad_out, bad_err := simulate_call(&client_loop, params, fail_alloc)
		testing.expect(t, bad_err != nil)
		testing.expect_value(t, len(bad_out), 0)
		if transport_loop.send_count == 0 {
			testing.expect_value(t, client_loop.next_id, u64(1))
		}
		testing.expect_value(t, len(track.allocation_map), 0)
		client_destroy(&client_loop)
		mem.tracking_allocator_destroy(&track)
	}

	count_track2: mem.Tracking_Allocator
	mem.tracking_allocator_init(&count_track2, context.allocator)
	count_state2 := Simulate_Call_Test_Alloc_State{
		backing = mem.tracking_allocator(&count_track2),
		fail_at = -1,
	}
	count_alloc2 := runtime.Allocator{procedure = simcall_test_alloc_proc, data = &count_state2}
	session, serr := async_session_init(2)
	testing.expect(t, serr == nil)
	defer async_session_destroy(&session)
	id, req, berr := simulate_call_begin(&session, params)
	testing.expect(t, berr == nil)
	delete(req)
	complete_out, complete_err := simulate_call_complete(&session, id, response, count_alloc2)
	testing.expect(t, complete_err == nil)
	testing.expect_value(t, len(complete_out), 4)
	delete(complete_out, count_alloc2)
	total_complete := count_state2.alloc_count
	testing.expect(t, total_complete >= 2)
	testing.expect_value(t, len(count_track2.allocation_map), 0)
	mem.tracking_allocator_destroy(&count_track2)

	for fail_idx in 0 ..< total_complete {
		track: mem.Tracking_Allocator
		mem.tracking_allocator_init(&track, context.allocator)
		fail_state := Simulate_Call_Test_Alloc_State{
			backing = mem.tracking_allocator(&track),
			fail_at = fail_idx,
		}
		fail_alloc := runtime.Allocator{procedure = simcall_test_alloc_proc, data = &fail_state}
		s, se := async_session_init(2)
		testing.expect(t, se == nil)
		bid, breq, be := simulate_call_begin(&s, params)
		testing.expect(t, be == nil)
		delete(breq)
		bad_out, bad_err := simulate_call_complete(&s, bid, response, fail_alloc)
		testing.expect(t, bad_err != nil)
		testing.expect_value(t, len(bad_out), 0)
		testing.expect_value(t, async_session_len(&s), 0)
		testing.expect_value(t, len(track.allocation_map), 0)
		async_session_destroy(&s)
		mem.tracking_allocator_destroy(&track)
	}
}

@(test)
test_simulate_call_measured_costs :: proc(t: ^testing.T) {
	a := simcall_test_addr(SIMCALL_ADDR_A_HEX)
	h1 := simcall_test_hash(SIMCALL_HASH_1_HEX)
	h2 := simcall_test_hash(SIMCALL_HASH_2_HEX)
	slots := [1]Storage_Override{{slot = h1, value = h2}}
	accounts := [1]State_Override_Account{{address = a, state = slots[:]}}
	params := Eth_Call_Params{
		call            = Call_Request{to = a, data = []u8{0xa9, 0x05, 0x9c, 0xbb}},
		block           = Block_Tag_Name.Latest,
		state_overrides = Maybe(State_Overrides)(accounts[:]),
	}
	response := `{"jsonrpc":"2.0","id":1,"result":"0xdeadbeef"}`

	begin_track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&begin_track, context.allocator)
	begin_alloc := mem.tracking_allocator(&begin_track)
	session, serr := async_session_init(2)
	testing.expect(t, serr == nil)
	id, req, berr := simulate_call_begin(&session, params, begin_alloc)
	testing.expect(t, berr == nil)
	request_bytes := len(req)
	begin_allocs := begin_track.total_allocation_count
	begin_bytes := begin_track.total_memory_allocated
	begin_peak := begin_track.peak_memory_allocated
	testing.expect_value(t, begin_allocs, i64(1))
	testing.expect_value(t, begin_bytes, i64(request_bytes))
	testing.expect_value(t, begin_peak, i64(request_bytes))
	delete(req, begin_alloc)
	testing.expect_value(t, len(begin_track.allocation_map), 0)
	complete_track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&complete_track, context.allocator)
	complete_alloc := mem.tracking_allocator(&complete_track)
	out, cerr := simulate_call_complete(&session, id, response, complete_alloc)
	testing.expect(t, cerr == nil)
	complete_allocs := complete_track.total_allocation_count
	complete_bytes := complete_track.total_memory_allocated
	complete_peak := complete_track.peak_memory_allocated
	testing.expect_value(t, len(out), 4)
	delete(out, complete_alloc)
	testing.expect_value(t, len(complete_track.allocation_map), 0)
	mem.tracking_allocator_destroy(&complete_track)

	sync_track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&sync_track, context.allocator)
	sync_alloc := mem.tracking_allocator(&sync_track)
	transport := Simulate_Call_Test_Transport_State{response = response}
	c := simcall_test_make_client(&transport)
	defer client_destroy(&c)
	sync_out, sync_err := simulate_call(&c, params, sync_alloc)
	testing.expect(t, sync_err == nil)
	sync_allocs := sync_track.total_allocation_count
	sync_bytes := sync_track.total_memory_allocated
	sync_peak := sync_track.peak_memory_allocated
	testing.expect_value(t, len(sync_out), 4)
	delete(sync_out, sync_alloc)
	testing.expect_value(t, len(sync_track.allocation_map), 0)
	mem.tracking_allocator_destroy(&begin_track)
	mem.tracking_allocator_destroy(&sync_track)
	async_session_destroy(&session)

	fmt.printfln(
		"simulate_call costs: request_bytes=%d begin_allocs=%d begin_requested_bytes=%d begin_peak_bytes=%d " +
		"complete_allocs=%d complete_requested_bytes=%d complete_peak_bytes=%d " +
		"sync_allocs=%d sync_requested_bytes=%d sync_peak_bytes=%d",
		request_bytes, begin_allocs, begin_bytes, begin_peak,
		complete_allocs, complete_bytes, complete_peak,
		sync_allocs, sync_bytes, sync_peak,
	)
}

@(test)
test_simulate_call_result_decoder_fallback_parity :: proc(t: ^testing.T) {
	params := simcall_test_basic_params()
	session, serr := async_session_init(2)
	testing.expect(t, serr == nil)
	defer async_session_destroy(&session)
	id, req, berr := simulate_call_begin(&session, params)
	testing.expect(t, berr == nil)
	out, err := simulate_call_complete(&session, id, `{"jsonrpc":"2.0","id":1,"result":"\u0030x21"}`)
	testing.expect_value(t, err, nil)
	testing.expect_value(t, len(out), 1)
	testing.expect_value(t, out[0], u8(0x21))
	delete(out)
	delete(req)

	id2, req2, berr2 := simulate_call_begin(&session, params)
	testing.expect(t, berr2 == nil)
	_, wrong_type := simulate_call_complete(&session, id2, `{"jsonrpc":"2.0","id":2,"result":123}`)
	testing.expect_value(t, wrong_type, Decode_Error.Wrong_Type)
	testing.expect_value(t, async_session_len(&session), 0)
	delete(req2)
}


@(test)
test_simulate_call_single_validation_and_exact_allocation :: proc(t: ^testing.T) {
	a := simcall_test_addr(SIMCALL_ADDR_A_HEX)
	large_accounts: [5]State_Override_Account
	large_slots: [5]Storage_Override
	for i in 0 ..< 5 {
		large_slots[i] = Storage_Override{slot = simcall_test_hash_n(u8(i + 1)), value = simcall_test_hash_n(9)}
		large_accounts[i] = State_Override_Account{
			address = simcall_test_addr_n(u8(i + 1)),
			state   = []Storage_Override{{slot = simcall_test_hash_n(u8(i + 1)), value = simcall_test_hash_n(9)}},
		}
	}
	large_accounts[0].state = large_slots[:]
	params := Eth_Call_Params{
		call            = Call_Request{to = a},
		block           = Block_Tag_Name.Latest,
		state_overrides = Maybe(State_Overrides)(large_accounts[:]),
	}
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	alloc := mem.tracking_allocator(&track)
	session, serr := async_session_init(2)
	testing.expect(t, serr == nil)
	defer async_session_destroy(&session)
	id, req, err := simulate_call_begin(&session, params, alloc)
	testing.expect(t, err == nil)
	testing.expect_value(t, id, u64(1))
	request_bytes := len(req)
	// Two validation-scratch allocations (5 account keys + 5 slot keys), then
	// exactly one request allocation. A repeated validation would add two more.
	testing.expect_value(t, track.total_allocation_count, i64(3))
	testing.expect_value(t, track.total_memory_allocated, i64(100 + 160 + request_bytes))
	testing.expect_value(t, track.peak_memory_allocated, i64(request_bytes))
	delete(req, alloc)
	testing.expect_value(t, len(track.allocation_map), 0)
	mem.tracking_allocator_destroy(&track)
}
