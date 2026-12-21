package client

import "base:runtime"
import "core:mem"
import "core:strings"
import "core:testing"
import abi "onaz:chain/evm/abi"
import rpc "onaz:chain/evm/rpc"
import types "onaz:chain/evm/types"

@(private)
CS_OWNER_HEX :: "0xf39fd6e51aad88f6f4ce6ab8827279cfffb92266"
@(private)
CS_TO_HEX :: "0x70997970c51812dc3a010c7d01b50e0d17dc79c8"
@(private)
CS_HASH_1_HEX :: "0x1111111111111111111111111111111111111111111111111111111111111111"
@(private)
CS_HASH_2_HEX :: "0x2222222222222222222222222222222222222222222222222222222222222222"
@(private)
CS_U256_RESULT_JSON :: `"0x000000000000000000000000000000000000000000000000000000000000002a"`
@(private)
CS_STRING_RESULT_JSON :: `"0x0000000000000000000000000000000000000000000000000000000000000020000000000000000000000000000000000000000000000000000000000000000568656c6c6f000000000000000000000000000000000000000000000000000000"`
@(private)
CS_U256_ENVELOPE_1 :: `{"jsonrpc":"2.0","id":1,"result":"0x000000000000000000000000000000000000000000000000000000000000002a"}`
@(private)
CS_STRING_ENVELOPE_1 :: `{"jsonrpc":"2.0","id":1,"result":"0x0000000000000000000000000000000000000000000000000000000000000020000000000000000000000000000000000000000000000000000000000000000568656c6c6f000000000000000000000000000000000000000000000000000000"}`
@(private)
CS_ERR_ENVELOPE_1 :: `{"jsonrpc":"2.0","id":1,"error":{"code":-32000,"message":"execution failed","data":"0x1234"}}`

@(private)
CS_Balance_Params :: struct {
	owner: types.Address,
}

@(private)
CS_Balance_Spec :: Contract_Function(CS_Balance_Params, types.U256)

@(private)
CS_BAL_INPUTS := [1]abi.Abi_Param{{name = "owner", type = abi.Type_Address{}}}
@(private)
CS_BAL_OUTPUTS := [1]abi.Abi_Param{{name = "", type = abi.Type_Uint{bits = 256}}}

@(private)
CS_String_Params :: struct {}

@(private)
CS_String_Spec :: Contract_Function(CS_String_Params, string)

@(private)
CS_STRING_OUTPUTS := [1]abi.Abi_Param{{type = abi.Type_String{}}}

@(private)
cs_addr :: proc(hex: string) -> types.Address {
	a, err := types.address_from_hex(hex)
	if err != .None {
		panic("bad test address")
	}
	return a
}

@(private)
cs_hash :: proc(hex: string) -> types.Hash {
	h, err := types.hash_from_hex(hex)
	if err != .None {
		panic("bad test hash")
	}
	return h
}

@(private)
cs_balance_function :: proc() -> abi.Abi_Function {
	return abi.Abi_Function{
		name    = "balanceOf",
		inputs  = CS_BAL_INPUTS[:],
		outputs = CS_BAL_OUTPUTS[:],
	}
}

@(private)
cs_balance_encode :: proc(params: ^CS_Balance_Params, selector: [4]u8, allocator: runtime.Allocator) -> ([]u8, Error) {
	param_types := [1]abi.Abi_Type{abi.Type_Address{}}
	values := [1]abi.Abi_Value{abi.Val_Address{value = params.owner}}
	return contract_function_encode_call(selector, param_types[:], values[:], allocator)
}

@(private)
cs_balance_decode :: proc(raw: []u8, allocator: runtime.Allocator) -> (types.U256, Error) {
	types_arr := [1]abi.Abi_Type{abi.Type_Uint{bits = 256}}
	values, err := abi.decode_params(types_arr[:], raw, allocator)
	if err != .None {
		return {}, Error(err)
	}
	defer abi.values_destroy(values, allocator)
	if len(values) != 1 {
		return {}, Error(abi.Error.Type_Mismatch)
	}
	value, ok := values[0].(abi.Val_Uint)
	if !ok {
		return {}, Error(abi.Error.Type_Mismatch)
	}
	return value.value, nil
}

@(private)
cs_wrong_selector_encode :: proc(params: ^CS_Balance_Params, selector: [4]u8, allocator: runtime.Allocator) -> ([]u8, Error) {
	_ = params
	_ = selector
	wrong := [4]u8{0x06, 0xfd, 0xde, 0x03}
	return contract_function_encode_call(wrong, nil, nil, allocator)
}

@(private)
cs_string_function :: proc() -> abi.Abi_Function {
	return abi.Abi_Function{name = "note", outputs = CS_STRING_OUTPUTS[:]}
}

@(private)
cs_string_encode :: proc(params: ^CS_String_Params, selector: [4]u8, allocator: runtime.Allocator) -> ([]u8, Error) {
	_ = params
	return contract_function_encode_call(selector, nil, nil, allocator)
}

@(private)
cs_string_decode :: proc(raw: []u8, allocator: runtime.Allocator) -> (string, Error) {
	types_arr := [1]abi.Abi_Type{abi.Type_String{}}
	values, err := abi.decode_params(types_arr[:], raw, allocator)
	if err != .None {
		return "", Error(err)
	}
	defer abi.values_destroy(values, allocator)
	if len(values) != 1 {
		return "", Error(abi.Error.Type_Mismatch)
	}
	value, ok := values[0].(abi.Val_String)
	if !ok {
		return "", Error(abi.Error.Type_Mismatch)
	}
	owned, aerr := strings.clone(value.value, allocator)
	if aerr != nil {
		return "", Error(abi.Error.Alloc_Failed)
	}
	return owned, nil
}

@(private)
cs_balance_spec :: proc(t: ^testing.T, allocator := context.allocator) -> CS_Balance_Spec {
	spec, err := contract_function_make(
		CS_Balance_Params,
		types.U256,
		cs_balance_function(),
		cs_balance_encode,
		cs_balance_decode,
		allocator,
	)
	testing.expect(t, err == nil)
	if err != nil {
		error_destroy(&err, allocator)
	}
	return spec
}

@(private)
cs_string_spec :: proc(t: ^testing.T, allocator := context.allocator) -> CS_String_Spec {
	spec, err := contract_function_make(
		CS_String_Params,
		string,
		cs_string_function(),
		cs_string_encode,
		cs_string_decode,
		allocator,
	)
	testing.expect(t, err == nil)
	if err != nil {
		error_destroy(&err, allocator)
	}
	return spec
}

@(private)
cs_base_params :: proc(owner: types.Address, accounts: []rpc.State_Override_Account) -> rpc.Eth_Call_Params {
	return rpc.Eth_Call_Params{
		call = rpc.Call_Request{
			from     = owner,
			gas      = u64(21000),
			value    = types.u256_from_u64(7),
			nonce    = u64(3),
			chain_id = u64(1),
		},
		block = rpc.Block_Tag(u64(123)),
		state_overrides = Maybe(rpc.State_Overrides)(accounts),
		block_overrides = Maybe(rpc.Block_Overrides)(rpc.Block_Overrides{
			number    = u64(123),
			gas_limit = u64(30000000),
		}),
	}
}

@(private)
cs_expected_calldata :: proc(t: ^testing.T, owner: types.Address) -> []u8 {
	param_types := [1]abi.Abi_Type{abi.Type_Address{}}
	values := [1]abi.Abi_Value{abi.Val_Address{value = owner}}
	data, err := abi.encode_call("balanceOf(address)", param_types[:], values[:], context.allocator)
	testing.expect_value(t, err, abi.Error.None)
	return data
}

@(private)
cs_expected_request :: proc(t: ^testing.T, params: rpc.Eth_Call_Params, allocator := context.allocator) -> []u8 {
	b := strings.builder_make()
	defer strings.builder_destroy(&b)
	rpc.request_begin(&b, 1, "eth_call")
	werr := rpc.eth_call_params_write(&b, params)
	testing.expect_value(t, werr, rpc.Simulation_Error.None)
	rpc.request_end(&b)
	text := strings.to_string(b)
	out, cerr := make([]u8, len(text), allocator)
	testing.expect(t, cerr == nil)
	if cerr == nil {
		copy(out, transmute([]u8)text)
	}
	return out
}

@(private)
cs_is_client_error :: proc(err: Error, want: Client_Error) -> bool {
	e, ok := err.(Client_Error)
	return ok && e == want
}

@(private)
cs_is_abi_error :: proc(err: Error, want: abi.Error) -> bool {
	e, ok := err.(abi.Error)
	return ok && e == want
}

@(private)
cs_is_decode_error :: proc(err: Error, want: rpc.Decode_Error) -> bool {
	e, ok := err.(rpc.Decode_Error)
	return ok && e == want
}

@(private)
cs_track_clean :: proc(t: ^testing.T, track: ^mem.Tracking_Allocator) {
	testing.expect_value(t, track.current_memory_allocated, i64(0))
	testing.expect_value(t, len(track.allocation_map), 0)
	testing.expect_value(t, len(track.bad_free_array), 0)
}

@(private)
CS_Transport_State :: struct {
	response:          string,
	send_count:        int,
	capture:           []u8,
	capture_allocator: runtime.Allocator,
}

@(private)
cs_transport_send :: proc(
	user: rawptr,
	request: []u8,
	allocator: runtime.Allocator,
) -> ([]u8, rpc.Error) {
	st := (^CS_Transport_State)(user)
	st.send_count += 1
	if len(st.capture) > 0 {
		delete(st.capture, st.capture_allocator)
		st.capture = nil
	}
	if st.capture_allocator.procedure != nil {
		captured, cerr := make([]u8, len(request), st.capture_allocator)
		if cerr != nil {
			return nil, rpc.Decode_Error.Allocation_Failed
		}
		copy(captured, request)
		st.capture = captured
	}
	out, aerr := make([]u8, len(st.response), allocator)
	if aerr != nil {
		return nil, rpc.Decode_Error.Allocation_Failed
	}
	copy(out, transmute([]u8)st.response)
	return out, nil
}

@(private)
cs_transport_cleanup :: proc(st: ^CS_Transport_State) {
	if len(st.capture) > 0 {
		delete(st.capture, st.capture_allocator)
		st.capture = nil
	}
}

@(private)
CS_Alloc_State :: struct {
	backing:     runtime.Allocator,
	fail_at:     int,
	alloc_count: int,
}

@(private)
cs_alloc_proc :: proc(
	allocator_data: rawptr,
	mode: runtime.Allocator_Mode,
	size, alignment: int,
	old_memory: rawptr,
	old_size: int,
	location := #caller_location,
) -> ([]u8, runtime.Allocator_Error) {
	st := (^CS_Alloc_State)(allocator_data)
	switch mode {
	case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
		idx := st.alloc_count
		st.alloc_count += 1
		if st.fail_at >= 0 && idx >= st.fail_at {
			return nil, .Out_Of_Memory
		}
		return st.backing.procedure(
			st.backing.data, mode, size, alignment, old_memory, old_size, location,
		)
	case .Free, .Free_All, .Query_Features, .Query_Info:
		return st.backing.procedure(
			st.backing.data, mode, size, alignment, old_memory, old_size, location,
		)
	}
	return nil, .Mode_Not_Implemented
}

@(private)
cs_alloc :: proc(st: ^CS_Alloc_State) -> runtime.Allocator {
	return runtime.Allocator{procedure = cs_alloc_proc, data = st}
}

@(test)
test_contract_simulation_prepare_parity_and_lifetime :: proc(t: ^testing.T) {
	owner := cs_addr(CS_OWNER_HEX)
	to := cs_addr(CS_TO_HEX)
	h1 := cs_hash(CS_HASH_1_HEX)
	h2 := cs_hash(CS_HASH_2_HEX)
	spec := cs_balance_spec(t)
	params := CS_Balance_Params{owner = owner}
	slots := [1]rpc.Storage_Override{{slot = h1, value = h2}}
	accounts := [1]rpc.State_Override_Account{{address = owner, state = slots[:]}}
	base := cs_base_params(owner, accounts[:])

	expected_call := cs_expected_calldata(t, owner)
	expected_params := base
	expected_params.call.to = to
	expected_params.call.data = expected_call
	expected_req := cs_expected_request(t, expected_params)
	defer delete(expected_call)
	defer delete(expected_req)

	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	ta := mem.tracking_allocator(&track)
	prepared, perr := contract_simulation_prepare(spec, to, &params, base, ta)
	testing.expect(t, perr == nil)
	if perr != nil {
		error_destroy(&perr, ta)
		return
	}
	testing.expect(t, len(prepared.calldata) == len(expected_call))
	testing.expect(t, len(prepared.calldata) == len(expected_call) &&
		raw_data(prepared.calldata) != nil && raw_data(prepared.calldata) != raw_data(expected_call))
	data, has_data := prepared.params.call.data.?
	testing.expect(t, has_data && raw_data(data) == raw_data(prepared.calldata) &&
		len(data) == len(prepared.calldata))
	target, has_to := prepared.params.call.to.?
	testing.expect(t, has_to && target == to)
	from, has_from := prepared.params.call.from.?
	testing.expect(t, has_from && from == owner)
	testing.expect(t, prepared.params.call.gas.? == base.call.gas.?)
	testing.expect(t, prepared.params.call.value.? == base.call.value.?)
	testing.expect(t, prepared.params.call.nonce.? == base.call.nonce.?)
	testing.expect(t, prepared.params.block == base.block)
	state_over, has_state := prepared.params.state_overrides.?
	testing.expect(t, has_state && len(state_over) == 1 && state_over[0].address == owner)
	block_over, has_block := prepared.params.block_overrides.?
	testing.expect(t, has_block && block_over.gas_limit.? == base.block_overrides.?.gas_limit.?)
	for i in 0 ..< len(expected_call) {
		testing.expect_value(t, prepared.calldata[i], expected_call[i])
	}

	// Async begin uses the same composed params and binary request as rpc directly.
	typed_session, s1err := rpc.async_session_init(2)
	testing.expect(t, s1err == nil)
	defer rpc.async_session_destroy(&typed_session)
	ref_session, s2err := rpc.async_session_init(2)
	testing.expect(t, s2err == nil)
	defer rpc.async_session_destroy(&ref_session)
	tid, tbody, tbegin := contract_simulation_begin(&typed_session, to, spec, &params, base, ta)
	testing.expect(t, tbegin == nil && tid == 1)
	rid, rbody, rbegin := rpc.simulate_call_begin(&ref_session, expected_params)
	testing.expect(t, rbegin == nil && rid == 1)
	if len(tbody) > 0 && len(rbody) > 0 {
		testing.expect_value(t, string(tbody), string(rbody))
	}
	testing.expect_value(t, len(tbody), len(expected_req))
	for i in 0 ..< min(len(tbody), len(expected_req)) {
		testing.expect_value(t, tbody[i], expected_req[i])
	}
	if len(rbody) > 0 {
		delete(rbody)
	}
	if len(tbody) > 0 {
		delete(tbody, ta)
	}
	contract_simulation_destroy(&prepared, ta)
	testing.expect(t, prepared.calldata == nil)
	testing.expect(t, prepared.params.call.to == nil && prepared.params.call.data == nil)
	contract_simulation_destroy(&prepared, ta)
	contract_simulation_destroy(nil)
	cs_track_clean(t, &track)
}

@(test)
test_contract_simulation_rejects_prepare_conflicts :: proc(t: ^testing.T) {
	owner := cs_addr(CS_OWNER_HEX)
	to := cs_addr(CS_TO_HEX)
	h1 := cs_hash(CS_HASH_1_HEX)
	h2 := cs_hash(CS_HASH_2_HEX)
	spec := cs_balance_spec(t)
	params := CS_Balance_Params{owner = owner}
	slots := [1]rpc.Storage_Override{{slot = h1, value = h2}}
	accounts := [1]rpc.State_Override_Account{{address = owner, state = slots[:]}}
	base := cs_base_params(owner, accounts[:])

	conflict_cases := [3]rpc.Call_Request{}
	conflict_cases[0].to = Maybe(types.Address)(to)
	conflict_cases[1].data = Maybe([]u8)([]u8{})
	conflict_cases[2].data = Maybe([]u8)([]u8{1, 2, 3})
	for call in conflict_cases {
		bad := base
		bad.call = call
		state := CS_Alloc_State{backing = context.allocator, fail_at = -1}
		prepared, err := contract_simulation_prepare(spec, to, &params, bad, cs_alloc(&state))
		testing.expect(t, cs_is_client_error(err, .Invalid_Params))
		testing.expect_value(t, len(prepared.calldata), 0)
		testing.expect_value(t, state.alloc_count, 0)
		if err != nil {
			error_destroy(&err)
		}
	}

	zero_spec: CS_Balance_Spec
	state_zero := CS_Alloc_State{backing = context.allocator, fail_at = -1}
	_, zerr := contract_simulation_prepare(zero_spec, to, &params, base, cs_alloc(&state_zero))
	testing.expect(t, zerr != nil)
	testing.expect_value(t, state_zero.alloc_count, 0)
	error_destroy(&zerr)

	_, nerr := contract_simulation_prepare(spec, to, nil, base, context.allocator)
	testing.expect(t, nerr != nil)
	error_destroy(&nerr)

	wrong_spec, wm_err := contract_function_make(
		CS_Balance_Params,
		types.U256,
		cs_balance_function(),
		cs_wrong_selector_encode,
		cs_balance_decode,
		context.allocator,
	)
	testing.expect(t, wm_err == nil)
	track_wrong: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track_wrong, context.allocator)
	defer mem.tracking_allocator_destroy(&track_wrong)
	_, werr := contract_simulation_prepare(wrong_spec, to, &params, base, mem.tracking_allocator(&track_wrong))
	testing.expect(t, cs_is_abi_error(werr, .Selector_Mismatch))
	if werr != nil {
		error_destroy(&werr)
	}
	cs_track_clean(t, &track_wrong)
}

@(test)
test_contract_simulation_invalid_call_and_begin_paths :: proc(t: ^testing.T) {
	owner := cs_addr(CS_OWNER_HEX)
	to := cs_addr(CS_TO_HEX)
	h1 := cs_hash(CS_HASH_1_HEX)
	h2 := cs_hash(CS_HASH_2_HEX)
	spec := cs_balance_spec(t)
	params := CS_Balance_Params{owner = owner}
	slots := [1]rpc.Storage_Override{{slot = h1, value = h2}}
	accounts := [1]rpc.State_Override_Account{{address = owner, state = slots[:]}}
	base := cs_base_params(owner, accounts[:])

	// Invalid rpc params fail before transport dispatch or session id allocation.
	bad_fee := base
	bad_fee.call.gas_price = types.u256_from_u64(1)
	bad_fee.call.max_fee_per_gas = types.u256_from_u64(2)
	transport_state := CS_Transport_State{response = CS_U256_ENVELOPE_1}
	c := client_init(rpc.client_init(rpc.Custom_Transport{user = &transport_state, send = cs_transport_send}))
	defer client_destroy(&c)
	_, call_err := contract_simulation_call(&c, to, spec, &params, bad_fee, context.allocator)
	testing.expect(t, cs_is_decode_error(call_err, .Invalid_Quantity))
	testing.expect_value(t, transport_state.send_count, 0)
	testing.expect_value(t, c.rpc.next_id, u64(1))
	error_destroy(&call_err)

	nil_client: ^Client = nil
	_, nil_err := contract_simulation_call(nil_client, to, spec, &params, base, context.allocator)
	testing.expect(t, cs_is_client_error(nil_err, .Null_Client))
	error_destroy(&nil_err)

	session, serr := rpc.async_session_init(2)
	testing.expect(t, serr == nil)
	defer rpc.async_session_destroy(&session)
	bad_id, bad_body, bad_begin := contract_simulation_begin(&session, to, spec, &params, bad_fee, context.allocator)
	testing.expect(t, cs_is_decode_error(bad_begin, .Invalid_Quantity))
	testing.expect_value(t, bad_id, u64(0))
	testing.expect_value(t, len(bad_body), 0)
	testing.expect_value(t, rpc.async_session_len(&session), 0)
	testing.expect_value(t, session.next_id, u64(1))
	error_destroy(&bad_begin)

	nil_id, nil_body, nil_session_err := contract_simulation_begin(nil, to, spec, &params, base, context.allocator)
	testing.expect(t, nil_id == 0 && len(nil_body) == 0 && nil_session_err != nil)
	error_destroy(&nil_session_err)
}

@(test)
test_contract_simulation_invalid_complete_and_browser_paths :: proc(t: ^testing.T) {
	owner := cs_addr(CS_OWNER_HEX)
	to := cs_addr(CS_TO_HEX)
	h1 := cs_hash(CS_HASH_1_HEX)
	h2 := cs_hash(CS_HASH_2_HEX)
	spec := cs_balance_spec(t)
	params := CS_Balance_Params{owner = owner}
	slots := [1]rpc.Storage_Override{{slot = h1, value = h2}}
	accounts := [1]rpc.State_Override_Account{{address = owner, state = slots[:]}}
	base := cs_base_params(owner, accounts[:])
	zero_spec: CS_Balance_Spec

	// Invalid descriptor fails complete before touching a pending session slot.
	session, serr := rpc.async_session_init(2)
	testing.expect(t, serr == nil)
	defer rpc.async_session_destroy(&session)
	id, body, berr := contract_simulation_begin(&session, to, spec, &params, base, context.allocator)
	testing.expect(t, berr == nil && id == 1)
	if len(body) > 0 {
		delete(body)
	}
	_, inv_complete := contract_simulation_complete(&session, zero_spec, id, CS_U256_ENVELOPE_1, context.allocator)
	testing.expect(t, cs_is_client_error(inv_complete, .Invalid_Params))
	error_destroy(&inv_complete)
	testing.expect_value(t, rpc.async_session_len(&session), 1)
	_ = rpc.async_cancel(&session, id)

	// Browser begin rejects a missing host callback before composing.
	_, b_err := contract_simulation_begin_browser(to, spec, &params, base, nil, nil, context.allocator)
	testing.expect(t, cs_is_client_error(b_err, .Invalid_Params))
	error_destroy(&b_err)

	// Malformed and RPC error completions are terminal and preserve raw data.
	complete_session, complete_err_init := rpc.async_session_init(2)
	testing.expect(t, complete_err_init == nil)
	defer rpc.async_session_destroy(&complete_session)
	sid, sbody, sb := contract_simulation_begin(&complete_session, to, spec, &params, base, context.allocator)
	testing.expect(t, sb == nil && sid == 1)
	if len(sbody) > 0 {
		delete(sbody)
	}
	_, rpc_err := contract_simulation_complete(&complete_session, spec, sid, CS_ERR_ENVELOPE_1, context.allocator)
	re, is_rpc := rpc_err.(rpc.Rpc_Error)
	testing.expect(t, is_rpc && re.code == -32000 && re.message == "execution failed" && re.data == "0x1234")
	error_destroy(&rpc_err)
	testing.expect_value(t, rpc.async_session_len(&complete_session), 0)

	sid, sbody, sb = contract_simulation_begin(&complete_session, to, spec, &params, base, context.allocator)
	testing.expect(t, sb == nil && sid == 2)
	if len(sbody) > 0 {
		delete(sbody)
	}
	_, bad_malformed := contract_simulation_complete(
		&complete_session, spec, sid, `{"jsonrpc":"2.0","id":2,"result":"0x12"}`, context.allocator,
	)
	testing.expect(t, bad_malformed != nil)
	error_destroy(&bad_malformed)
	testing.expect_value(t, rpc.async_session_len(&complete_session), 0)
}
