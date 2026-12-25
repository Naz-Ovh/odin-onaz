package wallet_calls

import "base:runtime"
import "core:mem"
import "core:testing"
import client "onaz:chain/evm/client"
import eip5792 "onaz:chain/evm/eip5792"
import rpc "onaz:chain/evm/rpc"
import types "onaz:chain/evm/types"

@(private)
WC_Alloc_State :: struct {
	backing:     runtime.Allocator,
	fail_at:     int,
	alloc_count: int,
}

@(private)
wc_alloc_proc :: proc(
	allocator_data: rawptr,
	mode: runtime.Allocator_Mode,
	size, alignment: int,
	old_memory: rawptr,
	old_size: int,
	location := #caller_location,
) -> ([]u8, runtime.Allocator_Error) {
	st := (^WC_Alloc_State)(allocator_data)
	switch mode {
	case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
		idx := st.alloc_count
		st.alloc_count += 1
		if st.fail_at >= 0 && idx >= st.fail_at { return nil, .Out_Of_Memory }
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

@(private, require_results)
wc_test_alloc :: proc(st: ^WC_Alloc_State) -> runtime.Allocator {
	return runtime.Allocator{procedure = wc_alloc_proc, data = st}
}

@(test)
test_wallet_calls_status_encoding_and_show :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	ta := mem.tracking_allocator(&track)
	defer wc_track_clean(t, &track)
	c := client.client_init(rpc.client_init(rpc.Mock_Transport{}), nil, ta)
	defer client.client_destroy(&c)
	chains := []eip5792.Wallet_Chain_Config{
		{chain_id = 1, atomic = .Supported, supported_capabilities = []string{"paymaster"}},
		{chain_id = 2, atomic = .Unsupported},
	}
	auths := []eip5792.Wallet_Authorization{
		{origin = WC_ORIGIN_A, account = wc_addr(WC_ADDR_A)},
		{origin = WC_ORIGIN_A, account = wc_addr(WC_ADDR_B)},
		{origin = WC_ORIGIN_B, account = wc_addr(WC_ADDR_B)},
	}
	h: eip5792.Wallet_Calls_Handler
	testing.expect_value(t, eip5792.wallet_handler_init(&h, chains, auths, 8, ta), eip5792.Error.None)
	defer eip5792.wallet_handler_destroy(&h, ta)
	perms := client.origin_permissions_init(ta)
	defer client.origin_permissions_destroy(&perms)
	wc_grant(t, &perms, WC_ORIGIN_A, wc_addr(WC_ADDR_A))
	caller := client.Wallet_Caller{origin = WC_ORIGIN_A, permissions = &perms}
	router := router_init(&c, &h)
	st := WC_Hook_State{
		approve_ok = true, perms = &perms, handler = &h,
		allocator = ta, submit_result = .Submitted,
	}
	router.approve_user = &st
	router.approve = wc_approve_hook
	router.submit_user = &st
	router.submit = wc_submit_hook
	router.show_status_user = &st
	router.show_status = wc_show_hook

	raw1 := wc_make_send("s1", WC_ADDR_A, 1, true, WC_ONE_CALL)
	defer delete(raw1, context.allocator)
	out1, e1 := handle_request_from(&router, caller, eip5792.WALLET_SEND_CALLS_METHOD, raw1, ta)
	testing.expect(t, e1 == nil)
	if e1 != nil { client.error_destroy(&e1) }
	wc_free_result(out1, ta)
	raw2 := wc_make_send("s2", WC_ADDR_A, 2, false, WC_ONE_CALL)
	defer delete(raw2, context.allocator)
	out2, e2 := handle_request_from(&router, caller, eip5792.WALLET_SEND_CALLS_METHOD, raw2, ta)
	testing.expect(t, e2 == nil)
	if e2 != nil { client.error_destroy(&e2) }
	wc_free_result(out2, ta)

	got1, g1err := handle_request_from(
		&router, caller, eip5792.WALLET_GET_CALLS_STATUS_METHOD, `["s1"]`, ta,
	)
	testing.expect(t, g1err == nil)
	if g1err != nil { client.error_destroy(&g1err) }
	testing.expect_value(
		t, got1,
		`{"version":"2.0.0","id":"s1","chainId":"0x1","status":100,"atomic":true}`,
	)
	wc_free_result(got1, ta)
	got2, g2err := handle_request_from(
		&router, caller, eip5792.WALLET_GET_CALLS_STATUS_METHOD, `["s2"]`, ta,
	)
	testing.expect(t, g2err == nil)
	if g2err != nil { client.error_destroy(&g2err) }
	testing.expect_value(
		t, got2,
		`{"version":"2.0.0","id":"s2","chainId":"0x2","status":100,"atomic":false}`,
	)
	wc_free_result(got2, ta)

	// Terminal receipt encoding round-trips through the public status decoder.
	topics: [1]types.Hash
	topics[0][0] = 0x11
	data := [2]u8{0xde, 0xad}
	logs := [1]eip5792.Call_Log{{address = wc_addr(WC_ADDR_B), topics = topics[:], data = data[:]}}
	bh: types.Hash
	bh[0] = 0xaa
	th: types.Hash
	th[0] = 0xbb
	receipts := [1]eip5792.Call_Receipt{{
		logs = logs[:], status = 1, block_number = 7, gas_used = 21000,
		block_hash = bh, transaction_hash = th,
	}}
	testing.expect_value(
		t, eip5792.mark_confirmed(&h, WC_ORIGIN_A, "s1", receipts[:], ta), eip5792.Error.None,
	)
	got3, g3err := handle_request_from(
		&router, caller, eip5792.WALLET_GET_CALLS_STATUS_METHOD, `["s1"]`, ta,
	)
	testing.expect(t, g3err == nil)
	if g3err != nil { client.error_destroy(&g3err) }
	decoded, derr := eip5792.wallet_get_calls_status_result(got3, ta)
	testing.expect_value(t, derr, eip5792.Error.None)
	if derr == eip5792.Error.None {
		testing.expect_value(t, decoded.status, eip5792.Calls_Status_Code.Confirmed)
		testing.expect(t, decoded.atomic && decoded.has_receipts && len(decoded.receipts) == 1)
		if len(decoded.receipts) == 1 {
			rc := decoded.receipts[0]
			testing.expect(t, rc.status == 1 && rc.block_number == 7 && rc.gas_used == 21000)
			testing.expect(t, rc.block_hash[0] == 0xaa && rc.transaction_hash[0] == 0xbb)
			testing.expect(t, len(rc.logs) == 1 && len(rc.logs[0].topics) == 1)
			testing.expect(t, rc.logs[0].data[0] == 0xde && rc.logs[0].data[1] == 0xad)
		}
		eip5792.calls_status_result_destroy(&decoded, ta)
	}
	wc_free_result(got3, ta)

	shown, sherr := handle_request_from(
		&router, caller, eip5792.WALLET_SHOW_CALLS_STATUS_METHOD, `["s1"]`, ta,
	)
	testing.expect(t, sherr == nil)
	if sherr != nil { client.error_destroy(&sherr) }
	testing.expect_value(t, shown, "null")
	wc_free_result(shown, ta)
	testing.expect_value(t, st.show_count, 1)
	testing.expect(t, st.show_origin == WC_ORIGIN_A)
	testing.expect_value(t, string(st.show_id[:st.show_id_len]), "s1")

	_, unknown := handle_request_from(
		&router, caller, eip5792.WALLET_SHOW_CALLS_STATUS_METHOD, `["missing"]`, ta,
	)
	wc_expect_code(t, unknown, 5730)
	testing.expect_value(t, st.show_count, 1)
	_, bad_params := handle_request_from(
		&router, caller, eip5792.WALLET_GET_CALLS_STATUS_METHOD, `[]`, ta,
	)
	wc_expect_code(t, bad_params, client.EIP1193_INVALID_PARAMS)
	router.show_status = nil
	_, nil_show := handle_request_from(
		&router, caller, eip5792.WALLET_SHOW_CALLS_STATUS_METHOD, `["s1"]`, ta,
	)
	wc_expect_code(t, nil_show, client.EIP1193_UNSUPPORTED_METHOD)
	router.show_status = wc_show_hook

	// Other origin cannot see the bundle; same origin with a different granted
	// account cannot either.
	wc_grant(t, &perms, WC_ORIGIN_B, wc_addr(WC_ADDR_B))
	caller_b := client.Wallet_Caller{origin = WC_ORIGIN_B, permissions = &perms}
	_, other_origin := handle_request_from(
		&router, caller_b, eip5792.WALLET_GET_CALLS_STATUS_METHOD, `["s1"]`, ta,
	)
	wc_expect_code(t, other_origin, 5730)
	wc_grant(t, &perms, WC_ORIGIN_A, wc_addr(WC_ADDR_B))
	_, other_account := handle_request_from(
		&router, caller, eip5792.WALLET_GET_CALLS_STATUS_METHOD, `["s1"]`, ta,
	)
	wc_expect_code(t, other_account, 5730)
	_ = client.origin_permissions_revoke(&perms, WC_ORIGIN_A)
	_, revoked := handle_request_from(
		&router, caller, eip5792.WALLET_GET_CALLS_STATUS_METHOD, `["s1"]`, ta,
	)
	wc_expect_code(t, revoked, client.EIP1193_UNAUTHORIZED)
	_, bad_caller := handle_request_from(
		&router, client.Wallet_Caller{origin = WC_ORIGIN_A},
		eip5792.WALLET_GET_CALLS_STATUS_METHOD, `["s1"]`, ta,
	)
	wc_expect_code(t, bad_caller, client.EIP1193_UNAUTHORIZED)
}

@(test)
test_wallet_calls_forwards_non_batch_methods :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	ta := mem.tracking_allocator(&track)
	defer wc_track_clean(t, &track)
	mock := rpc.Mock_Transport{entries = []rpc.Mock_Entry{
		{
			method = "eth_blockNumber", params = "[]",
			response = `{"jsonrpc":"2.0","id":1,"result":"0x10"}`,
		},
	}}
	c := client.client_init(rpc.client_init(mock), nil, ta)
	defer client.client_destroy(&c)
	perms := client.origin_permissions_init(ta)
	defer client.origin_permissions_destroy(&perms)
	caller := client.Wallet_Caller{origin = WC_ORIGIN_A, permissions = &perms}
	router := router_init(&c, nil)
	got, err := handle_request_from(&router, caller, "eth_blockNumber", "[]", ta)
	testing.expect(t, err == nil)
	if err != nil { client.error_destroy(&err) }
	testing.expect_value(t, got, `"0x10"`)
	wc_free_result(got, ta)
	_, unknown := handle_request_from(&router, caller, "eth_unknownThing", "[]", ta)
	wc_expect_code(t, unknown, client.EIP1193_UNSUPPORTED_METHOD)
	accts, accts_err := handle_request_from(&router, caller, "eth_accounts", "[]", ta)
	testing.expect(t, accts_err == nil)
	if accts_err != nil { client.error_destroy(&accts_err) }
	testing.expect_value(t, accts, "[]")
	wc_free_result(accts, ta)
	_, nil_err := handle_request_from(nil, caller, "eth_blockNumber", "[]", ta)
	wc_expect_code(t, nil_err, -32603)
}

@(test)
test_wallet_calls_allocation_failure_sweep :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	ta := mem.tracking_allocator(&track)
	defer wc_track_clean(t, &track)
	c := client.client_init(rpc.client_init(rpc.Mock_Transport{}), nil, ta)
	defer client.client_destroy(&c)
	chains := []eip5792.Wallet_Chain_Config{
		{chain_id = 1, atomic = .Supported, supported_capabilities = []string{"paymaster"}},
	}
	auths := []eip5792.Wallet_Authorization{
		{origin = WC_ORIGIN_A, account = wc_addr(WC_ADDR_A)},
	}
	h: eip5792.Wallet_Calls_Handler
	testing.expect_value(t, eip5792.wallet_handler_init(&h, chains, auths, 8, ta), eip5792.Error.None)
	defer eip5792.wallet_handler_destroy(&h, ta)
	perms := client.origin_permissions_init(ta)
	defer client.origin_permissions_destroy(&perms)
	wc_grant(t, &perms, WC_ORIGIN_A, wc_addr(WC_ADDR_A))
	caller := client.Wallet_Caller{origin = WC_ORIGIN_A, permissions = &perms}
	router := router_init(&c, &h)
	st := WC_Hook_State{
		approve_ok = true, perms = &perms, handler = &h,
		allocator = ta, submit_result = .Submitted,
	}
	router.approve_user = &st
	router.approve = wc_approve_hook
	router.submit_user = &st
	router.submit = wc_submit_hook
	router.show_status_user = &st
	router.show_status = wc_show_hook

	raw := wc_make_send("a1", WC_ADDR_A, 1, true, WC_ONE_CALL, `{"paymaster":{}}`)
	defer delete(raw, context.allocator)
	baseline := track.current_memory_allocated
	for fail_at := 0; ; fail_at += 1 {
		st.approve_count = 0
		st.submit_count = 0
		state := WC_Alloc_State{backing = ta, fail_at = fail_at}
		call_alloc := wc_test_alloc(&state)
		out, err := handle_request_from(
			&router, caller, eip5792.WALLET_SEND_CALLS_METHOD, raw, call_alloc,
		)
		if err == nil {
			testing.expect_value(t, out, `{"id":"a1"}`)
			testing.expect_value(t, st.submit_count, 1)
			testing.expect_value(t, h.batch_count, 1)
			delete(out, call_alloc)
			break
		}
		testing.expect_value(t, client.error_code(err), client.EIP1193_INTERNAL_ERROR)
		e := err
		client.error_destroy(&e)
		testing.expect_value(t, len(out), 0)
		testing.expect_value(t, st.submit_count, 0)
		testing.expect(t, h.batch_count == 0 && h.registry.length == 0)
		testing.expect_value(t, track.current_memory_allocated, baseline)
	}

	// Capabilities sweep around a fixed handler configuration.
	baseline_caps := track.current_memory_allocated
	cap_raw := `["` + WC_ADDR_A + `"]`
	for fail_at := 0; ; fail_at += 1 {
		state := WC_Alloc_State{backing = ta, fail_at = fail_at}
		call_alloc := wc_test_alloc(&state)
		out, err := handle_request_from(
			&router, caller, client.WALLET_GET_CAPABILITIES_METHOD, cap_raw, call_alloc,
		)
		if err == nil {
			testing.expect(t, len(out) > 2)
			delete(out, call_alloc)
			break
		}
		testing.expect_value(t, client.error_code(err), client.EIP1193_INTERNAL_ERROR)
		e := err
		client.error_destroy(&e)
		testing.expect_value(t, len(out), 0)
		testing.expect_value(t, track.current_memory_allocated, baseline_caps)
	}

	// Status gets a pending batch from the successful send.
	baseline_status := track.current_memory_allocated
	for fail_at := 0; ; fail_at += 1 {
		state := WC_Alloc_State{backing = ta, fail_at = fail_at}
		call_alloc := wc_test_alloc(&state)
		out, err := handle_request_from(
			&router, caller, eip5792.WALLET_GET_CALLS_STATUS_METHOD, `["a1"]`, call_alloc,
		)
		if err == nil {
			testing.expect(t, len(out) > 2)
			delete(out, call_alloc)
			break
		}
		testing.expect_value(t, client.error_code(err), client.EIP1193_INTERNAL_ERROR)
		e := err
		client.error_destroy(&e)
		testing.expect_value(t, len(out), 0)
		testing.expect_value(t, track.current_memory_allocated, baseline_status)
	}

	baseline_show := track.current_memory_allocated
	for fail_at := 0; ; fail_at += 1 {
		st.show_count = 0
		state := WC_Alloc_State{backing = ta, fail_at = fail_at}
		call_alloc := wc_test_alloc(&state)
		out, err := handle_request_from(
			&router, caller, eip5792.WALLET_SHOW_CALLS_STATUS_METHOD, `["a1"]`, call_alloc,
		)
		if err == nil {
			testing.expect_value(t, out, "null")
			testing.expect_value(t, st.show_count, 1)
			delete(out, call_alloc)
			break
		}
		testing.expect_value(t, client.error_code(err), client.EIP1193_INTERNAL_ERROR)
		e := err
		client.error_destroy(&e)
		testing.expect_value(t, len(out), 0)
		testing.expect_value(t, st.show_count, 0)
		testing.expect_value(t, track.current_memory_allocated, baseline_show)
	}
}
