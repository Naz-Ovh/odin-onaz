package wallet_calls

import "base:runtime"
import "core:mem"
import "core:strings"
import "core:testing"
import client "onaz:chain/evm/client"
import eip5792 "onaz:chain/evm/eip5792"
import rpc "onaz:chain/evm/rpc"
import signer "onaz:chain/evm/signer"

@(private)
r3_env_destroy :: proc(c: ^client.Client, h: ^eip5792.Wallet_Calls_Handler, p: ^client.Origin_Permissions, ta: runtime.Allocator) {
	client.client_destroy(c)
	eip5792.wallet_handler_destroy(h, ta)
	client.origin_permissions_destroy(p)
}

@(test)
test_r3_router_stale_reply_and_invalid_approval_keep_state :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	ta := mem.tracking_allocator(&track)
	defer ar_expect_clean(t, &track)
	local, lerr := signer.from_hex("ac0974bec39a17e36ba4a6b4d238ff944bacb478cbed5efcae784d7bf4f2ff80")
	testing.expect_value(t, lerr, signer.Error.None)
	sg: signer.Signer = local
	c := client.client_init(rpc.client_init(rpc.Mock_Transport{}), sg, ta)
	chains := []eip5792.Wallet_Chain_Config{{chain_id = 1, atomic = .Supported}}
	auths := []eip5792.Wallet_Authorization{{origin = WC_ORIGIN_A, account = wc_addr(WC_ADDR_A)}}
	h: eip5792.Wallet_Calls_Handler
	testing.expect_value(t, eip5792.wallet_handler_init(&h, chains, auths, 4, ta), eip5792.Error.None)
	perms := client.origin_permissions_init(ta)
	wc_grant(t, &perms, WC_ORIGIN_A, wc_addr(WC_ADDR_A))
	defer r3_env_destroy(&c, &h, &perms, ta)
	router := router_init(&c, &h)
	caller := client.Wallet_Caller{origin = WC_ORIGIN_A, permissions = &perms}
	params := `["0x68656c6c6f","` + WC_ADDR_A + `"]`

	st: Async_Router_State
	defer async_router_destroy(&st)
	act, err := async_router_start(&router, &st, caller, "personal_sign", params, ta)
	testing.expect(t, err == nil && act.kind == .Approve)
	gen_before := st.generation
	token_before := st.approval_token
	// Stale/duplicate reply must not clobber approval state.
	got, gerr := async_router_on_reply(&router, &st, Async_Router_Reply{request_id = 999})
	testing.expect(t, gerr == nil && got.kind == .None)
	testing.expect(t, st.generation == gen_before && st.approval_token == token_before)
	testing.expect(t, st.phase == .Awaiting_Approval)
	_, vok := async_router_approval_view(&st, act.approval_token)
	testing.expect(t, vok)
	// Wrong token returns error but keeps the request alive.
	_, werr := async_router_approve(&router, &st, act.approval_token + 5, true)
	testing.expect(t, werr != nil)
	{
		e := werr
		client.error_destroy(&e, ta)
	}
	testing.expect(t, st.phase == .Awaiting_Approval)
	act, err = async_router_approve(&router, &st, act.approval_token, true)
	testing.expect(t, err == nil && act.kind == .Done)
	if act.kind == .Done { delete(act.result, ta) }

	// Table wrong token must not release slot; correct approval still works.
	table: Async_Router_Request_Table
	outcomes: [2]Async_Router_Outcome
	testing.expect(t, async_router_table_init(&table, 2, ta) == nil)
	defer _ = async_router_table_destroy(&table, outcomes[:])
	id, a, e := async_router_table_begin(&router, &table, caller, "personal_sign", params, ta)
	testing.expect(t, e == nil && a.kind == .Approve)
	_, werr2 := async_router_table_approve(&router, &table, id, a.approval_token + 1, true)
	testing.expect(t, werr2 != nil)
	{
		e2 := werr2
		client.error_destroy(&e2, ta)
	}
	_, ok := async_router_table_approval_view(&table, id, a.approval_token)
	testing.expect(t, ok)
	done, derr := async_router_table_approve(&router, &table, id, a.approval_token, true)
	testing.expect(t, derr == nil && done.kind == .Done)
	if done.kind == .Done { delete(done.result, ta) }
	testing.expect(t, table.handles[0].slot == nil)
}

@(test)
test_r3_submit_cancel_and_table_outcomes_are_unknown_with_batch_id :: proc(t: ^testing.T) {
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
	defer r3_env_destroy(&c, &h, &perms, ta)
	caller := client.Wallet_Caller{origin = WC_ORIGIN_A, permissions = &perms}

	valid_wire := wc_make_send("u1", WC_ADDR_A, 1, true, WC_ONE_CALL)
	defer delete(valid_wire, context.allocator)
	// Direct cancel while Awaiting_Submit -> Unknown with owned batch_id.
	st: Async_Router_State
	defer async_router_destroy(&st)
	act, err := async_router_start(&router, &st, caller, eip5792.WALLET_SEND_CALLS_METHOD, valid_wire, ta)
	testing.expect(t, err == nil && act.kind == .Approve)
	act, err = async_router_approve(&router, &st, act.approval_token, true)
	testing.expect(t, err == nil && act.kind == .Submit && act.batch_id == "u1")
	cancel_act, cerr := async_router_cancel(&st)
	testing.expect(t, cerr == nil && cancel_act.kind == .Unknown)
	testing.expect_value(t, cancel_act.batch_id, "u1")
	delete(cancel_act.batch_id, ta)
	status_st: Async_Router_State
	defer async_router_destroy(&status_st)
	sact, serr := async_router_start(&router, &status_st, caller, eip5792.WALLET_GET_CALLS_STATUS_METHOD, `["u1"]`, ta)
	testing.expect(t, serr == nil && sact.kind == .Done && strings.contains(sact.result, `"status":100`))
	if sact.kind == .Done { delete(sact.result, ta) }

	// Table cancel while Awaiting_Submit -> Unknown batch_id; table release.
	table: Async_Router_Request_Table
	outcomes: [4]Async_Router_Outcome
	testing.expect(t, async_router_table_init(&table, 2, ta) == nil)
	defer _ = async_router_table_destroy(&table, outcomes[:])
	w_tbl := wc_make_send("u2", WC_ADDR_A, 1, true, WC_ONE_CALL)
	defer delete(w_tbl, context.allocator)
	id, a, e := async_router_table_begin(&router, &table, caller, eip5792.WALLET_SEND_CALLS_METHOD, w_tbl, ta)
	testing.expect(t, e == nil && a.kind == .Approve)
	sa, se := async_router_table_approve(&router, &table, id, a.approval_token, true)
	testing.expect(t, se == nil && sa.kind == .Submit)
	ua, ue := async_router_table_cancel(&table, id)
	testing.expect(t, ue == nil && ua.kind == .Unknown && ua.batch_id == "u2")
	delete(ua.batch_id, ta)

	// Fail_all with two Submit requests and too-small outcomes.
	w_f0 := wc_make_send("u3", WC_ADDR_A, 1, true, WC_ONE_CALL)
	defer delete(w_f0, context.allocator)
	w_f1 := wc_make_send("u4", WC_ADDR_A, 1, true, WC_ONE_CALL)
	defer delete(w_f1, context.allocator)
	ids: [2]Async_Router_Request_Id
	acts: [2]Async_Router_Action
	ids[0], acts[0], e = async_router_table_begin(&router, &table, caller, eip5792.WALLET_SEND_CALLS_METHOD, w_f0, ta)
	testing.expect(t, e == nil && acts[0].kind == .Approve)
	ids[1], acts[1], e = async_router_table_begin(&router, &table, caller, eip5792.WALLET_SEND_CALLS_METHOD, w_f1, ta)
	testing.expect(t, e == nil && acts[1].kind == .Approve)
	a0, e0 := async_router_table_approve(&router, &table, ids[0], acts[0].approval_token, true)
	testing.expect(t, e0 == nil && a0.kind == .Submit)
	a1, e1 := async_router_table_approve(&router, &table, ids[1], acts[1].approval_token, true)
	testing.expect(t, e1 == nil && a1.kind == .Submit)
	n := async_router_table_fail_all(&table, outcomes[:1])
	testing.expect(t, n == 1)
	testing.expect_value(t, outcomes[0].kind, Async_Router_Outcome_Kind.Unknown)
	b1 := outcomes[0].batch_id
	testing.expect(t, b1 == "u3" || b1 == "u4")
	delete(b1, ta)
	n = async_router_table_fail_all(&table, outcomes[:1])
	testing.expect(t, n == 1)
	testing.expect_value(t, outcomes[0].kind, Async_Router_Outcome_Kind.Unknown)
	delete(outcomes[0].batch_id, ta)

	// Table destroy while Awaiting_Submit reports Unknown + batch_id.
	w_d := wc_make_send("u5", WC_ADDR_A, 1, true, WC_ONE_CALL)
	defer delete(w_d, context.allocator)
	id3, a3, e3 := async_router_table_begin(&router, &table, caller, eip5792.WALLET_SEND_CALLS_METHOD, w_d, ta)
	testing.expect(t, e3 == nil && a3.kind == .Approve)
	s3, se3 := async_router_table_approve(&router, &table, id3, a3.approval_token, true)
	testing.expect(t, se3 == nil && s3.kind == .Submit)
	n = async_router_table_destroy(&table, outcomes[:2])
	testing.expect(t, n == 1)
	testing.expect_value(t, outcomes[0].kind, Async_Router_Outcome_Kind.Unknown)
	testing.expect_value(t, outcomes[0].batch_id, "u5")
	delete(outcomes[0].batch_id, ta)
	testing.expect_value(t, len(table.handles), 0)
}
