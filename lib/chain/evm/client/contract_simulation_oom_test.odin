package client

import "core:mem"
import "core:testing"
import rpc "onaz:chain/evm/rpc"
import types "onaz:chain/evm/types"

@(test)
test_contract_simulation_prepare_oom_cleanup :: proc(t: ^testing.T) {
	owner := cs_addr(CS_OWNER_HEX)
	to := cs_addr(CS_TO_HEX)
	h1 := cs_hash(CS_HASH_1_HEX)
	h2 := cs_hash(CS_HASH_2_HEX)
	int_spec := cs_balance_spec(t)
	int_params := CS_Balance_Params{owner = owner}
	slots := [1]rpc.Storage_Override{{slot = h1, value = h2}}
	accounts := [1]rpc.State_Override_Account{{address = owner, state = slots[:]}}
	base := cs_base_params(owner, accounts[:])

	// Prepare allocates only calldata; every failure leaves no leak.
	track_prep: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track_prep, context.allocator)
	prep_state := CS_Alloc_State{backing = mem.tracking_allocator(&track_prep), fail_at = -1}
	prepared, perr := contract_simulation_prepare(int_spec, to, &int_params, base, cs_alloc(&prep_state))
	testing.expect(t, perr == nil)
	prep_total := prep_state.alloc_count
	if perr == nil {
		contract_simulation_destroy(&prepared)
	} else {
		error_destroy(&perr)
	}
	cs_track_clean(t, &track_prep)
	mem.tracking_allocator_destroy(&track_prep)
	testing.expect(t, prep_total >= 1)

	for fail_idx in 0 ..< prep_total {
		track: mem.Tracking_Allocator
		mem.tracking_allocator_init(&track, context.allocator)
		fail_state := CS_Alloc_State{backing = mem.tracking_allocator(&track), fail_at = fail_idx}
		bad_prep, bad_err := contract_simulation_prepare(
			int_spec, to, &int_params, base, cs_alloc(&fail_state),
		)
		testing.expect(t, bad_err != nil && len(bad_prep.calldata) == 0)
		if bad_err != nil {
			error_destroy(&bad_err)
		}
		cs_track_clean(t, &track)
		mem.tracking_allocator_destroy(&track)
	}
}

@(test)
test_contract_simulation_begin_oom_cleanup :: proc(t: ^testing.T) {
	owner := cs_addr(CS_OWNER_HEX)
	to := cs_addr(CS_TO_HEX)
	h1 := cs_hash(CS_HASH_1_HEX)
	h2 := cs_hash(CS_HASH_2_HEX)
	int_spec := cs_balance_spec(t)
	int_params := CS_Balance_Params{owner = owner}
	slots := [1]rpc.Storage_Override{{slot = h1, value = h2}}
	accounts := [1]rpc.State_Override_Account{{address = owner, state = slots[:]}}
	base := cs_base_params(owner, accounts[:])

	// Count and fail every allocation of async begin.
	track_count_s: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track_count_s, context.allocator)
	count_s_state := CS_Alloc_State{backing = mem.tracking_allocator(&track_count_s), fail_at = -1}
	count_session, cs_err := rpc.async_session_init(2)
	testing.expect(t, cs_err == nil)
	cid, cbody, cbegin := contract_simulation_begin(
		&count_session, to, int_spec, &int_params, base, cs_alloc(&count_s_state),
	)
	testing.expect(t, cbegin == nil && cid == 1)
	begin_total := count_s_state.alloc_count
	if len(cbody) > 0 {
		delete(cbody, cs_alloc(&count_s_state))
	}
	_ = rpc.async_cancel(&count_session, cid)
	rpc.async_session_destroy(&count_session)
	cs_track_clean(t, &track_count_s)
	mem.tracking_allocator_destroy(&track_count_s)
	testing.expect(t, begin_total >= 2)

	for fail_idx in 0 ..< begin_total {
		track: mem.Tracking_Allocator
		mem.tracking_allocator_init(&track, context.allocator)
		fail_state := CS_Alloc_State{backing = mem.tracking_allocator(&track), fail_at = fail_idx}
		s, se := rpc.async_session_init(2)
		testing.expect(t, se == nil)
		bid, bbody, berr := contract_simulation_begin(
			&s, to, int_spec, &int_params, base, cs_alloc(&fail_state),
		)
		testing.expect(t, berr != nil && bid == 0 && len(bbody) == 0)
		testing.expect_value(t, rpc.async_session_len(&s), 0)
		testing.expect_value(t, s.next_id, u64(1))
		if berr != nil {
			error_destroy(&berr)
		}
		cs_track_clean(t, &track)
		rpc.async_session_destroy(&s)
		mem.tracking_allocator_destroy(&track)
	}
}

@(test)
test_contract_simulation_call_oom_cleanup :: proc(t: ^testing.T) {
	owner := cs_addr(CS_OWNER_HEX)
	to := cs_addr(CS_TO_HEX)
	h1 := cs_hash(CS_HASH_1_HEX)
	h2 := cs_hash(CS_HASH_2_HEX)
	int_spec := cs_balance_spec(t)
	int_params := CS_Balance_Params{owner = owner}
	slots := [1]rpc.Storage_Override{{slot = h1, value = h2}}
	accounts := [1]rpc.State_Override_Account{{address = owner, state = slots[:]}}
	base := cs_base_params(owner, accounts[:])

	// Sync call OOM loop covers calldata, request, transport response and decode.
	track_sync: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track_sync, context.allocator)
	sync_state := CS_Alloc_State{backing = mem.tracking_allocator(&track_sync), fail_at = -1}
	sync_transport := CS_Transport_State{response = CS_U256_ENVELOPE_1}
	sync_client := client_init(rpc.client_init(rpc.Custom_Transport{user = &sync_transport, send = cs_transport_send}))
	ok_out, ok_err := contract_simulation_call(
		&sync_client, to, int_spec, &int_params, base, cs_alloc(&sync_state),
	)
	testing.expect(t, ok_err == nil && types.u256_eq(ok_out, types.u256_from_u64(42)))
	sync_total := sync_state.alloc_count
	client_destroy(&sync_client)
	cs_track_clean(t, &track_sync)
	mem.tracking_allocator_destroy(&track_sync)
	testing.expect(t, sync_total >= 4)

	for fail_idx in 0 ..< sync_total {
		track: mem.Tracking_Allocator
		mem.tracking_allocator_init(&track, context.allocator)
		fail_state := CS_Alloc_State{backing = mem.tracking_allocator(&track), fail_at = fail_idx}
		transport := CS_Transport_State{response = CS_U256_ENVELOPE_1}
		c := client_init(rpc.client_init(rpc.Custom_Transport{user = &transport, send = cs_transport_send}))
		fail_out, fail_err := contract_simulation_call(
			&c, to, int_spec, &int_params, base, cs_alloc(&fail_state),
		)
		testing.expect(t, fail_err != nil && types.u256_is_zero(fail_out))
		if fail_err != nil {
			error_destroy(&fail_err)
		}
		cs_track_clean(t, &track)
		client_destroy(&c)
		mem.tracking_allocator_destroy(&track)
	}
}

@(test)
test_contract_simulation_complete_oom_cleanup :: proc(t: ^testing.T) {
	owner := cs_addr(CS_OWNER_HEX)
	to := cs_addr(CS_TO_HEX)
	h1 := cs_hash(CS_HASH_1_HEX)
	h2 := cs_hash(CS_HASH_2_HEX)
	str_spec := cs_string_spec(t)
	str_params: CS_String_Params
	slots := [1]rpc.Storage_Override{{slot = h1, value = h2}}
	accounts := [1]rpc.State_Override_Account{{address = owner, state = slots[:]}}
	base := cs_base_params(owner, accounts[:])

	// Complete OOM loop uses a dynamic string result to cover owned result cleanup.
	track_complete: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track_complete, context.allocator)
	complete_state := CS_Alloc_State{backing = mem.tracking_allocator(&track_complete), fail_at = -1}
	complete_session, cse := rpc.async_session_init(2)
	testing.expect(t, cse == nil)
	complete_id, complete_body, complete_begin := contract_simulation_begin(
		&complete_session, to, str_spec, &str_params, base,
	)
	testing.expect(t, complete_begin == nil)
	if len(complete_body) > 0 {
		delete(complete_body)
	}
	complete_out, complete_err := contract_simulation_complete(
		&complete_session, str_spec, complete_id, CS_STRING_ENVELOPE_1, cs_alloc(&complete_state),
	)
	testing.expect(t, complete_err == nil && complete_out == "hello")
	complete_total := complete_state.alloc_count
	if complete_err == nil {
		delete(complete_out, cs_alloc(&complete_state))
	} else {
		error_destroy(&complete_err)
	}
	rpc.async_session_destroy(&complete_session)
	cs_track_clean(t, &track_complete)
	mem.tracking_allocator_destroy(&track_complete)
	testing.expect(t, complete_total >= 2)

	for fail_idx in 0 ..< complete_total {
		track: mem.Tracking_Allocator
		mem.tracking_allocator_init(&track, context.allocator)
		fail_state := CS_Alloc_State{backing = mem.tracking_allocator(&track), fail_at = fail_idx}
		loop_session, lse := rpc.async_session_init(2)
		testing.expect(t, lse == nil)
		lid, lbody, lberr := contract_simulation_begin(&loop_session, to, str_spec, &str_params, base)
		testing.expect(t, lberr == nil)
		if len(lbody) > 0 {
			delete(lbody)
		}
		fout, ferr := contract_simulation_complete(
			&loop_session, str_spec, lid, CS_STRING_ENVELOPE_1, cs_alloc(&fail_state),
		)
		testing.expect(t, ferr != nil && len(fout) == 0)
		if ferr != nil {
			error_destroy(&ferr)
		}
		testing.expect_value(t, rpc.async_session_len(&loop_session), 0)
		cs_track_clean(t, &track)
		rpc.async_session_destroy(&loop_session)
		mem.tracking_allocator_destroy(&track)
	}
}

@(test)
test_contract_simulation_browser_oom_cleanup :: proc(t: ^testing.T) {
	owner := cs_addr(CS_OWNER_HEX)
	to := cs_addr(CS_TO_HEX)
	h1 := cs_hash(CS_HASH_1_HEX)
	h2 := cs_hash(CS_HASH_2_HEX)
	int_spec := cs_balance_spec(t)
	int_params := CS_Balance_Params{owner = owner}
	slots := [1]rpc.Storage_Override{{slot = h1, value = h2}}
	accounts := [1]rpc.State_Override_Account{{address = owner, state = slots[:]}}
	base := cs_base_params(owner, accounts[:])

	// Browser compose OOM frees nothing early and never invokes the callback.
	track_browser: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track_browser, context.allocator)
	browser_fail_state := CS_Alloc_State{backing = mem.tracking_allocator(&track_browser), fail_at = 0}
	browser_session, bserr := rpc.async_session_init(2)
	testing.expect(t, bserr == nil)
	browser_state := CS_Browser_State{session = &browser_session, allocator = context.allocator}
	_, browser_oom := contract_simulation_begin_browser(
		to, int_spec, &int_params, base, cs_browser_begin, &browser_state, cs_alloc(&browser_fail_state),
	)
	testing.expect(t, browser_oom != nil && browser_state.calls == 0)
	if browser_oom != nil {
		error_destroy(&browser_oom)
	}
	cs_track_clean(t, &track_browser)
	mem.tracking_allocator_destroy(&track_browser)
	rpc.async_session_destroy(&browser_session)
}
