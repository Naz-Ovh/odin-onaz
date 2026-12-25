package wallet_calls

import "base:runtime"
import "core:mem"
import "core:testing"
import client "onaz:chain/evm/client"
import eip5792 "onaz:chain/evm/eip5792"
import rpc "onaz:chain/evm/rpc"

@(private)
wc_expect_id_json :: proc(t: ^testing.T, out: string, id: string) {
	testing.expect(t, len(out) == len(id) + 9)
	if len(out) == len(id) + 9 {
		testing.expect(t, out[:7] == `{"id":"` && out[len(out) - 2:] == `"}`)
		testing.expect(t, out[7:7 + len(id)] == id)
	}
}

@(private)
wc_send_call :: proc(
	t: ^testing.T,
	router: ^Router,
	caller: client.Wallet_Caller,
	st: ^WC_Hook_State,
	raw: string,
	ta: runtime.Allocator,
) -> (string, client.Error) {
	if st != nil {
		st.approve_count = 0
		st.submit_count = 0
	}
	return handle_request_from(router, caller, eip5792.WALLET_SEND_CALLS_METHOD, raw, ta)
}

@(test)
test_wallet_calls_send_authorization_and_policy_order :: proc(t: ^testing.T) {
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
		{chain_id = 3, atomic = .Ready},
		{chain_id = 4, atomic = .Ready, atomic_upgrade_approved = true},
	}
	auths := []eip5792.Wallet_Authorization{
		{origin = WC_ORIGIN_A, account = wc_addr(WC_ADDR_A)},
		{origin = WC_ORIGIN_A, account = wc_addr(WC_ADDR_B)},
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

	wire := wc_make_send("p1", WC_ADDR_A, 1, true, WC_ONE_CALL)
	defer delete(wire, context.allocator)

	// Nil submit is refused with 4200 before approval is asked.
	router.submit = nil
	_, nil_submit := wc_send_call(t, &router, caller, &st, wire, ta)
	wc_expect_code(t, nil_submit, client.EIP1193_UNSUPPORTED_METHOD)
	testing.expect_value(t, st.approve_count, 0)
	router.submit = wc_submit_hook

	// Nil approve is refused with 4001 and leaves no trace.
	router.approve = nil
	_, nil_approve := wc_send_call(t, &router, caller, &st, wire, ta)
	wc_expect_code(t, nil_approve, client.EIP1193_USER_REJECTED)
	testing.expect_value(t, h.batch_count, 0)
	router.approve = wc_approve_hook

	// Account/authorization mismatches are unauthorized before approval.
	bad_from := wc_make_send("m1", WC_ADDR_B, 1, true, WC_ONE_CALL)
	defer delete(bad_from, context.allocator)
	_, err_b := wc_send_call(t, &router, caller, &st, bad_from, ta)
	wc_expect_code(t, err_b, client.EIP1193_UNAUTHORIZED)
	testing.expect_value(t, st.approve_count, 0)
	bad_from2 := wc_make_send("m2", WC_ADDR_C, 1, true, WC_ONE_CALL)
	defer delete(bad_from2, context.allocator)
	_, err_c := wc_send_call(t, &router, caller, &st, bad_from2, ta)
	wc_expect_code(t, err_c, client.EIP1193_UNAUTHORIZED)
	evil_caller := client.Wallet_Caller{origin = WC_ORIGIN_EVIL, permissions = &perms}
	_, err_e := wc_send_call(t, &router, evil_caller, &st, wire, ta)
	wc_expect_code(t, err_e, client.EIP1193_UNAUTHORIZED)

	// Chain/capability/atomicity policy denials all happen before approval.
	bad_chain := wc_make_send("p2", WC_ADDR_A, 99, true, WC_ONE_CALL)
	defer delete(bad_chain, context.allocator)
	_, err_chain := wc_send_call(t, &router, caller, &st, bad_chain, ta)
	wc_expect_code(t, err_chain, 5710)
	testing.expect_value(t, st.approve_count, 0)
	cap_raw := wc_make_send("p3", WC_ADDR_A, 1, true, WC_ONE_CALL, `{"unknown":{}}`)
	defer delete(cap_raw, context.allocator)
	_, err_cap := wc_send_call(t, &router, caller, &st, cap_raw, ta)
	wc_expect_code(t, err_cap, 5700)
	atomic_raw := wc_make_send("p4", WC_ADDR_A, 2, true, WC_ONE_CALL)
	defer delete(atomic_raw, context.allocator)
	_, err_atomic := wc_send_call(t, &router, caller, &st, atomic_raw, ta)
	wc_expect_code(t, err_atomic, 5760)
	upgrade_raw := wc_make_send("p5", WC_ADDR_A, 3, true, WC_ONE_CALL)
	defer delete(upgrade_raw, context.allocator)
	_, err_upgrade := wc_send_call(t, &router, caller, &st, upgrade_raw, ta)
	wc_expect_code(t, err_upgrade, 5750)
	malformed := `[]`
	_, err_mal := wc_send_call(t, &router, caller, &st, malformed, ta)
	wc_expect_code(t, err_mal, client.EIP1193_INVALID_PARAMS)
	testing.expect(t, st.approve_count == 0 && h.batch_count == 0 && h.registry.length == 0)

	// An explicitly approved upgrade chain succeeds and keeps exact origin.
	approved_raw := wc_make_send("p6", WC_ADDR_A, 4, true, WC_ONE_CALL)
	defer delete(approved_raw, context.allocator)
	out, ok_err := wc_send_call(t, &router, caller, &st, approved_raw, ta)
	testing.expect(t, ok_err == nil)
	if ok_err != nil { client.error_destroy(&ok_err) }
	testing.expect_value(t, out, `{"id":"p6"}`)
	testing.expect_value(t, st.approve_count, 1)
	testing.expect_value(t, st.submit_count, 1)
	testing.expect(t, st.seen_origin == WC_ORIGIN_A && st.seen_account == wc_addr(WC_ADDR_A))
	testing.expect_value(t, st.seen_chain, u64(4))
	testing.expect(t, st.seen_chain == 4 && st.submit_matches_approve)
	wc_free_result(out, ta)
}

@(test)
test_wallet_calls_send_duplicate_capacity_generated_id :: proc(t: ^testing.T) {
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
	testing.expect_value(t, eip5792.wallet_handler_init(&h, chains, auths, 2, ta), eip5792.Error.None)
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

	r1 := wc_make_send("dup", WC_ADDR_A, 1, true, WC_ONE_CALL)
	defer delete(r1, context.allocator)
	out, e1 := wc_send_call(t, &router, caller, &st, r1, ta)
	testing.expect(t, e1 == nil)
	if e1 != nil { client.error_destroy(&e1) }
	wc_free_result(out, ta)
	_, e2 := wc_send_call(t, &router, caller, &st, r1, ta)
	wc_expect_code(t, e2, 5720)
	testing.expect_value(t, st.approve_count, 0)
	testing.expect_value(t, h.registry.length, 1)

	r2 := wc_make_send("two", WC_ADDR_A, 1, true, WC_ONE_CALL)
	defer delete(r2, context.allocator)
	out2, e3 := wc_send_call(t, &router, caller, &st, r2, ta)
	testing.expect(t, e3 == nil)
	if e3 != nil { client.error_destroy(&e3) }
	wc_free_result(out2, ta)
	testing.expect_value(t, h.registry.length, 2)
	r3 := wc_make_send("three", WC_ADDR_A, 1, true, WC_ONE_CALL)
	defer delete(r3, context.allocator)
	_, e4 := wc_send_call(t, &router, caller, &st, r3, ta)
	wc_expect_code(t, e4, 5740)
	testing.expect_value(t, st.approve_count, 0)
	testing.expect_value(t, h.registry.length, 2)
	testing.expect_value(t, h.batch_count, 2)

	// A generated id is unique, returned verbatim and registered Pending.
	h2: eip5792.Wallet_Calls_Handler
	testing.expect_value(t, eip5792.wallet_handler_init(&h2, chains, auths, 4, ta), eip5792.Error.None)
	defer eip5792.wallet_handler_destroy(&h2, ta)
	st.handler = &h2
	router.handler = &h2
	gen_raw := wc_make_send("", WC_ADDR_A, 1, true, WC_ONE_CALL)
	defer delete(gen_raw, context.allocator)
	gen_out, ge := wc_send_call(t, &router, caller, &st, gen_raw, ta)
	testing.expect(t, ge == nil)
	if ge != nil { client.error_destroy(&ge) }
	gen1_buf: [128]u8
	gen1_len := wc_copy_id(&gen1_buf, wc_state_submit_id(&st))
	gen_id := string(gen1_buf[:gen1_len])
	testing.expect(t, len(gen_id) > 0 && len(gen_id) < 16)
	wc_expect_id_json(t, gen_out, gen_id)
	wc_free_result(gen_out, ta)
	status, serr := eip5792.handle_get_calls_status(&h2, WC_ORIGIN_A, gen_id, ta)
	testing.expect_value(t, serr, eip5792.Error.None)
	if serr == eip5792.Error.None {
		testing.expect_value(t, status.status, eip5792.Calls_Status_Code.Pending)
		eip5792.calls_status_result_destroy(&status, ta)
	}
	gen_out2, ge2 := wc_send_call(t, &router, caller, &st, gen_raw, ta)
	testing.expect(t, ge2 == nil)
	if ge2 != nil { client.error_destroy(&ge2) }
	gen_id2 := wc_state_submit_id(&st)
	testing.expect(t, gen_id2 != gen_id)
	wc_expect_id_json(t, gen_out2, gen_id2)
	wc_free_result(gen_out2, ta)
}

@(test)
test_wallet_calls_send_rechecks_after_approve :: proc(t: ^testing.T) {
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
	testing.expect_value(t, eip5792.wallet_handler_init(&h, chains, auths, 4, ta), eip5792.Error.None)
	defer eip5792.wallet_handler_destroy(&h, ta)
	perms := client.origin_permissions_init(ta)
	defer client.origin_permissions_destroy(&perms)
	wc_grant(t, &perms, WC_ORIGIN_A, wc_addr(WC_ADDR_A))
	caller := client.Wallet_Caller{origin = WC_ORIGIN_A, permissions = &perms}
	router := router_init(&c, &h)
	st := WC_Hook_State{
		approve_ok = true, perms = &perms, handler = &h,
		allocator = ta, submit_result = .Submitted,
		dup_from = wc_addr(WC_ADDR_A), dup_chain_id = 1,
	}
	st.dup_calls[0] = eip5792.Call{to = wc_addr(WC_ADDR_B)}
	router.approve_user = &st
	router.approve = wc_approve_hook
	router.submit_user = &st
	router.submit = wc_submit_hook

	// Permission revoked during approve.
	st.action = .Revoke_Permission
	raw1 := wc_make_send("r1", WC_ADDR_A, 1, true, WC_ONE_CALL)
	defer delete(raw1, context.allocator)
	_, err1 := wc_send_call(t, &router, caller, &st, raw1, ta)
	wc_expect_code(t, err1, client.EIP1193_UNAUTHORIZED)
	testing.expect(t, st.approve_count == 1 && st.submit_count == 0)
	testing.expect(t, h.batch_count == 0 && h.registry.length == 0)
	wc_grant(t, &perms, WC_ORIGIN_A, wc_addr(WC_ADDR_A))

	// Duplicate id registered re-entrantly during approve.
	st.action = .Insert_Duplicate
	st.dup_id = "r2"
	raw2 := wc_make_send("r2", WC_ADDR_A, 1, true, WC_ONE_CALL)
	defer delete(raw2, context.allocator)
	_, err2 := wc_send_call(t, &router, caller, &st, raw2, ta)
	wc_expect_code(t, err2, 5720)
	testing.expect_value(t, st.dup_err, eip5792.Error.None)
	testing.expect(t, st.approve_count == 1 && st.submit_count == 0)
	testing.expect(t, h.batch_count == 1 && h.registry.length == 1)

	// Chain policy changed during approve.
	st.action = .Change_Chain
	raw3 := wc_make_send("r3", WC_ADDR_A, 1, true, WC_ONE_CALL)
	defer delete(raw3, context.allocator)
	_, err3 := wc_send_call(t, &router, caller, &st, raw3, ta)
	wc_expect_code(t, err3, 5710)
	testing.expect(t, st.approve_count == 1 && st.submit_count == 0)
	testing.expect(t, h.batch_count == 1 && h.registry.length == 1)
}

@(private)
wc_tampering_approve_hook :: proc(user: rawptr, batch: Batch_View) -> bool {
	batch.calls[0].to = wc_addr(WC_ADDR_C)
	return true
}

@(test)
test_wallet_calls_send_rejects_batch_changed_during_approval :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	ta := mem.tracking_allocator(&track)
	defer wc_track_clean(t, &track)
	c := client.client_init(rpc.client_init(rpc.Mock_Transport{}), nil, ta)
	defer client.client_destroy(&c)
	chains := []eip5792.Wallet_Chain_Config{{chain_id = 1, atomic = .Supported}}
	auths := []eip5792.Wallet_Authorization{{origin = WC_ORIGIN_A, account = wc_addr(WC_ADDR_A)}}
	h: eip5792.Wallet_Calls_Handler
	testing.expect_value(t, eip5792.wallet_handler_init(&h, chains, auths, 8, ta), eip5792.Error.None)
	defer eip5792.wallet_handler_destroy(&h, ta)
	perms := client.origin_permissions_init(ta)
	defer client.origin_permissions_destroy(&perms)
	wc_grant(t, &perms, WC_ORIGIN_A, wc_addr(WC_ADDR_A))
	st := WC_Hook_State{approve_ok = true, perms = &perms, handler = &h, allocator = ta, submit_result = .Submitted}
	router := router_init(&c, &h)
	router.approve = wc_tampering_approve_hook
	router.submit = wc_submit_hook
	router.submit_user = &st
	wire := wc_make_send("t1", WC_ADDR_A, 1, true, WC_ONE_CALL)
	defer delete(wire, context.allocator)
	_, err := wc_send_call(t, &router, {origin = WC_ORIGIN_A, permissions = &perms}, &st, wire, ta)
	wc_expect_code(t, err, -32602)
	testing.expect_value(t, st.submit_count, 0)
	testing.expect_value(t, h.batch_count, 0)
}
