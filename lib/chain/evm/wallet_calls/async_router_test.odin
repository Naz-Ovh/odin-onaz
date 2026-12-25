package wallet_calls

import "base:runtime"
import "core:mem"
import "core:testing"
import client "onaz:chain/evm/client"
import eip5792 "onaz:chain/evm/eip5792"
import rpc "onaz:chain/evm/rpc"
import signer "onaz:chain/evm/signer"

@(private)
ar_expect_clean :: proc(t: ^testing.T, track: ^mem.Tracking_Allocator) {
	testing.expect_value(t, track.current_memory_allocated, i64(0))
	testing.expect_value(t, len(track.allocation_map), 0)
	testing.expect_value(t, len(track.bad_free_array), 0)
}

@(private)
ar_expect_err :: proc(t: ^testing.T, err: client.Error, code: i64) {
	testing.expect(t, err != nil)
	if err != nil {
		testing.expect_value(t, client.error_code(err), code)
		e := err
		client.error_destroy(&e, context.allocator)
	}
}

@(private)
ar_make_env :: proc(
	t: ^testing.T,
	ta: runtime.Allocator,
	c_out: ^client.Client,
	h_out: ^eip5792.Wallet_Calls_Handler,
	perms: ^client.Origin_Permissions,
	router: ^Router,
) {
	mock := rpc.Mock_Transport{}
	c_out^ = client.client_init(rpc.client_init(mock), nil, ta)
	chains := []eip5792.Wallet_Chain_Config{
		{chain_id = 1, atomic = .Supported, supported_capabilities = []string{"paymaster"}},
	}
	auths := []eip5792.Wallet_Authorization{
		{origin = WC_ORIGIN_A, account = wc_addr(WC_ADDR_A)},
		{origin = WC_ORIGIN_B, account = wc_addr(WC_ADDR_B)},
	}
	testing.expect_value(t, eip5792.wallet_handler_init(h_out, chains, auths, 8, ta), eip5792.Error.None)
	perms^ = client.origin_permissions_init(ta)
	wc_grant(t, perms, WC_ORIGIN_A, wc_addr(WC_ADDR_A))
	wc_grant(t, perms, WC_ORIGIN_B, wc_addr(WC_ADDR_B))
	router^ = router_init(c_out, h_out)
}

@(test)
test_async_router_eip5792_methods_and_submit_modes :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	ta := mem.tracking_allocator(&track)
	defer ar_expect_clean(t, &track)
	c: client.Client
	h: eip5792.Wallet_Calls_Handler
	perms: client.Origin_Permissions
	router: Router
	ar_make_env(t, ta, &c, &h, &perms, &router)
	defer client.client_destroy(&c)
	defer eip5792.wallet_handler_destroy(&h, ta)
	defer client.origin_permissions_destroy(&perms)
	caller_a := client.Wallet_Caller{origin = WC_ORIGIN_A, permissions = &perms}
	caller_b := client.Wallet_Caller{origin = WC_ORIGIN_B, permissions = &perms}

	// Immediate EIP-5792 methods and forwarding.
	st: Async_Router_State
	defer async_router_destroy(&st)
	act, err := async_router_start(&router, &st, caller_a, client.WALLET_GET_CAPABILITIES_METHOD, `["` + WC_ADDR_A + `"]`, ta)
	testing.expect(t, err == nil)
	testing.expect_value(t, act.kind, Async_Router_Action_Kind.Done)
	testing.expect_value(t, act.result, `{"0x1":{"atomic":{"status":"supported"},"paymaster":{"supported":true}}}`)
	delete(act.result, ta)

	act, err = async_router_start(&router, &st, caller_b, "eth_accounts", "[]", ta)
	testing.expect(t, err == nil)
	testing.expect_value(t, act.kind, Async_Router_Action_Kind.Done)
	testing.expect_value(t, act.result, "[]")
	delete(act.result, ta)

	// sendCalls: Approve -> Submit -> Done, preserving id and filtering.
	wire := wc_make_send("a1", WC_ADDR_A, 1, true, WC_ONE_CALL)
	defer delete(wire, context.allocator)
	act, err = async_router_start(&router, &st, caller_a, eip5792.WALLET_SEND_CALLS_METHOD, wire, ta)
	testing.expect(t, err == nil)
	testing.expect_value(t, act.kind, Async_Router_Action_Kind.Approve)
	view, vok := async_router_approval_view(&st, act.approval_token)
	testing.expect(t, vok && view.kind == .Batch && view.batch.origin == WC_ORIGIN_A)
	testing.expect_value(t, view.batch.chain_id, u64(1))
	act, err = async_router_approve(&router, &st, act.approval_token, false)
	ar_expect_err(t, err, client.EIP1193_USER_REJECTED)
	testing.expect_value(t, act.kind, Async_Router_Action_Kind.Cancelled)

	act, err = async_router_start(&router, &st, caller_a, eip5792.WALLET_SEND_CALLS_METHOD, wire, ta)
	testing.expect(t, err == nil)
	act, err = async_router_approve(&router, &st, act.approval_token, true)
	testing.expect(t, err == nil)
	testing.expect_value(t, act.kind, Async_Router_Action_Kind.Submit)
	testing.expect_value(t, act.batch_id, "a1")
	act, err = async_router_on_submit(&router, &st, act, .Submitted)
	testing.expect(t, err == nil)
	testing.expect_value(t, act.kind, Async_Router_Action_Kind.Done)
	testing.expect_value(t, act.result, `{"id":"a1"}`)
	delete(act.result, ta)

	status_json, serr := wc_get_calls_status_result(&router, caller_a, `["a1"]`, ta)
	testing.expect(t, serr == nil)
	testing.expect(t, len(status_json) > 0)
	delete(status_json, ta)
}

@(test)
test_async_router_table_origins_and_fail_calls :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	ta := mem.tracking_allocator(&track)
	defer ar_expect_clean(t, &track)
	c: client.Client
	h: eip5792.Wallet_Calls_Handler
	perms: client.Origin_Permissions
	router: Router
	ar_make_env(t, ta, &c, &h, &perms, &router)
	defer client.client_destroy(&c)
	defer eip5792.wallet_handler_destroy(&h, ta)
	defer client.origin_permissions_destroy(&perms)
	caller_a := client.Wallet_Caller{origin = WC_ORIGIN_A, permissions = &perms}
	caller_b := client.Wallet_Caller{origin = WC_ORIGIN_B, permissions = &perms}
	table: Async_Router_Request_Table
	outcomes: [4]Async_Router_Outcome
	testing.expect(t, async_router_table_init(&table, 3, ta) == nil)
	defer {
		_ = async_router_table_destroy(&table, outcomes[:])
	}
	wire_a := wc_make_send("a1", WC_ADDR_A, 1, true, WC_ONE_CALL)
	defer delete(wire_a, context.allocator)
	wire_b := wc_make_send("b1", WC_ADDR_B, 1, true, WC_ONE_CALL)
	defer delete(wire_b, context.allocator)
	id_a, act_a, err := async_router_table_begin(&router, &table, caller_a, eip5792.WALLET_SEND_CALLS_METHOD, wire_a, ta)
	testing.expect(t, err == nil)
	testing.expect_value(t, act_a.kind, Async_Router_Action_Kind.Approve)
	id_b, act_b, err2 := async_router_table_begin(&router, &table, caller_b, eip5792.WALLET_SEND_CALLS_METHOD, wire_b, ta)
	testing.expect(t, err2 == nil)
	testing.expect_value(t, act_b.kind, Async_Router_Action_Kind.Approve)
	id_c, act_c, err3 := async_router_table_begin(&router, &table, caller_a, "eth_accounts", "[]", ta)
	testing.expect(t, err3 == nil)
	testing.expect_value(t, act_c.kind, Async_Router_Action_Kind.Done)
	testing.expect_value(t, id_c, Async_Router_Request_Id(0))
	delete(act_c.result, ta)
	// Capacity 3 but immediate done does not keep a slot; fill third with pending.
	wire_a2 := wc_make_send("a2", WC_ADDR_A, 1, true, WC_ONE_CALL)
	defer delete(wire_a2, context.allocator)
	id_d, act_d, err4 := async_router_table_begin(&router, &table, caller_a, eip5792.WALLET_SEND_CALLS_METHOD, wire_a2, ta)
	testing.expect(t, err4 == nil)
	testing.expect_value(t, act_d.kind, Async_Router_Action_Kind.Approve)
	_, _, full := async_router_table_begin(&router, &table, caller_a, eip5792.WALLET_SEND_CALLS_METHOD, wire_a2, ta)
	ar_expect_err(t, full, client.EIP1193_INTERNAL_ERROR)

	n := async_router_table_fail_origin(&table, WC_ORIGIN_A, outcomes[:])
	testing.expect_value(t, n, 2)
	testing.expect(t, outcomes[0].id == id_a && outcomes[1].id == id_d)
	n = async_router_table_fail_all(&table, outcomes[:])
	testing.expect_value(t, n, 1)
	testing.expect_value(t, outcomes[0].id, id_b)
}

@(test)
test_async_router_send_calls_post_approve_recheck_and_cancel :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	ta := mem.tracking_allocator(&track)
	defer ar_expect_clean(t, &track)
	c := client.client_init(rpc.client_init(rpc.Mock_Transport{}), nil, ta)
	defer client.client_destroy(&c)
	chains := []eip5792.Wallet_Chain_Config{
		{chain_id = 1, atomic = .Supported},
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
	st: Async_Router_State
	defer async_router_destroy(&st)
	wire := wc_make_send("r1", WC_ADDR_A, 1, true, WC_ONE_CALL)
	defer delete(wire, context.allocator)
	act, err := async_router_start(&router, &st, caller, eip5792.WALLET_SEND_CALLS_METHOD, wire, ta)
	testing.expect(t, err == nil)
	testing.expect_value(t, act.kind, Async_Router_Action_Kind.Approve)
	// Revoking the grant while waiting for approval fails post-approval.
	testing.expect(t, client.origin_permissions_revoke(&perms, WC_ORIGIN_A))
	_, post_err := async_router_approve(&router, &st, act.approval_token, true)
	ar_expect_err(t, post_err, client.EIP1193_UNAUTHORIZED)
	testing.expect_value(t, h.batch_count, 0)
}

@(test)
test_async_router_forwarded_sign_and_prepare_table_ids :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	ta := mem.tracking_allocator(&track)
	defer ar_expect_clean(t, &track)
	local, lerr := signer.from_hex("ac0974bec39a17e36ba4a6b4d238ff944bacb478cbed5efcae784d7bf4f2ff80")
	testing.expect_value(t, lerr, signer.Error.None)
	sg: signer.Signer = local
	c := client.client_init(rpc.client_init(rpc.Mock_Transport{}), sg, ta)
	defer client.client_destroy(&c)
	perms := client.origin_permissions_init(ta)
	defer client.origin_permissions_destroy(&perms)
	wc_grant(t, &perms, WC_ORIGIN_A, wc_addr(WC_ADDR_A))
	caller := client.Wallet_Caller{origin = WC_ORIGIN_A, permissions = &perms}
	router := router_init(&c, nil)
	st: Async_Router_State
	defer async_router_destroy(&st)
	params := `["0x68656c6c6f","` + WC_ADDR_A + `"]`
	act, err := async_router_start(&router, &st, caller, "personal_sign", params, ta)
	testing.expect(t, err == nil)
	testing.expect_value(t, act.kind, Async_Router_Action_Kind.Approve)
	view, vok := async_router_approval_view(&st, act.approval_token)
	testing.expect(t, vok && view.kind == .Request && view.request.method == "personal_sign")
	act, err = async_router_approve(&router, &st, act.approval_token, true)
	testing.expect(t, err == nil)
	testing.expect_value(t, act.kind, Async_Router_Action_Kind.Done)
	testing.expect(t, len(act.result) == 134)
	delete(act.result, ta)
}
