#+build js
package main

import client "onaz:chain/evm/client"
import eip5792 "onaz:chain/evm/eip5792"
import wc "onaz:chain/evm/wallet_calls"

test_start_accounts :: proc() {
	s := &state
	id: wc.Async_Router_Request_Id
	act: wc.Async_Router_Action
	err: client.Error
	ok: bool
	// eth_accounts before grants; requestAccounts prompts and grants.
	if !test_immediate(s.caller_a, "eth_accounts", "[]", "[]", 200) { return }
	id, act, ok = test_begin_start(s.caller_a, "eth_requestAccounts", "[]", 0)
	if !ok { return }
	if !check(id != 0 && act.kind == .Approve, 201) { return }
	act, err = wc.async_router_table_approve(&s.router, &s.table, id, act.approval_token, true)
	if err != nil { free_client_error(err); check(false, 202); return }
	if !check(act.kind == .Done, 203) { return }
	testing_expect_result(act.result, "[" + "\"" + ADDR_A + "\"" + "]", 204)
	free_result(act.result)

	id, act, ok = test_begin_start(s.caller_b, "eth_requestAccounts", "[]", 0)
	if !ok { return }
	if !check(id != 0 && act.kind == .Approve, 205) { return }
	act, err = wc.async_router_table_approve(&s.router, &s.table, id, act.approval_token, true)
	if err != nil { free_client_error(err); check(false, 206); return }
	if !check(act.kind == .Done, 207) { return }
	testing_expect_result(act.result, "[" + "\"" + ADDR_A + "\"" + "]", 208)
	free_result(act.result)

	// Two origins pending at once: both wait for approval, then sign.
	params := `["0x68656c6c6f","` + ADDR_A + `"]`
	s.id_a, s.act_a, ok = test_begin_start(s.caller_a, "personal_sign", params, 0)
	if !ok { return }
	s.id_b, s.act_b, ok = test_begin_start(s.caller_b, "personal_sign", params, 0)
	if !ok { return }
	if !check(s.act_a.kind == .Approve && s.act_b.kind == .Approve, 210) { return }
	act, err = wc.async_router_table_approve(&s.router, &s.table, s.id_a, s.act_a.approval_token, true)
	if err != nil { free_client_error(err); check(false, 211); return }
	if !check(act.kind == .Done && len(act.result) == 134, 212) { return }
	free_result(act.result)
	view_b, vok := wc.async_router_table_approval_view(&s.table, s.id_b, s.act_b.approval_token)
	check(vok && view_b.kind == .Request && view_b.request.method == "personal_sign", 213)
	act, err = wc.async_router_table_approve(&s.router, &s.table, s.id_b, s.act_b.approval_token, true)
	if err != nil { free_client_error(err); check(false, 214); return }
	if !check(act.kind == .Done && len(act.result) == 134, 215) { return }
	free_result(act.result)

	// Typed data without chainId needs no RPC.
	no_chain := `{"types":{"EIP712Domain":[{"name":"name","type":"string"}],"Mail":[{"name":"contents","type":"string"}]},"primaryType":"Mail","domain":{"name":"T"},"message":{"contents":"hi"}}`
	typed_no := make_typed_params(no_chain)
	id, act, ok = test_begin_start(s.caller_a, "eth_signTypedData_v4", typed_no, 0)
	delete(typed_no, state.allocator)
	if !ok { return }
	if !check(act.kind == .Approve, 220) { return }
	act, err = wc.async_router_table_approve(&s.router, &s.table, id, act.approval_token, true)
	if err != nil { free_client_error(err); check(false, 221); return }
	if !check(act.kind == .Done && len(act.result) == 134, 222) { return }
	free_result(act.result)

	// eth_sign path.
	eth_sign_params := `["` + ADDR_A + `","0x1111111111111111111111111111111111111111111111111111111111111111"]`
	id, act, ok = test_begin_start(s.caller_a, "eth_sign", eth_sign_params, 0)
	if !ok { return }
	if !check(act.kind == .Approve, 230) { return }
	act, err = wc.async_router_table_approve(&s.router, &s.table, id, act.approval_token, true)
	if err != nil { free_client_error(err); check(false, 231); return }
	if !check(act.kind == .Done && len(act.result) == 134, 232) { return }
	free_result(act.result)

	// Typed data with chainId: pre check via Fetch, approve, post check.
	chain_json := `{"types":{"EIP712Domain":[{"name":"name","type":"string"},{"name":"chainId","type":"uint256"}],"Mail":[{"name":"contents","type":"string"}]},"primaryType":"Mail","domain":{"name":"T","chainId":1},"message":{"contents":"hi"}}`
	typed_chain := make_typed_params(chain_json)
	_, act, ok = test_begin_start(s.caller_a, "eth_signTypedData_v4", typed_chain, ST_TYPED_PRE)
	delete(typed_chain, state.allocator)
	_ = act
}

testing_expect_result :: proc(result: string, want: string, code: i32) -> bool {
	return check(result == want, code)
}

test_on_action :: proc(action: wc.Async_Router_Action, err: client.Error) {
	s := &state
	if s.stage == ST_PEND_POST {
		if err != nil {
			check(client.error_code(err) == client.EIP1193_INVALID_PARAMS, 600)
			if client.error_code(err) != client.EIP1193_INVALID_PARAMS {
				// leave for failure report
			}
		} else {
			check(false, 601)
		}
		check(action.kind == .None, 602)
		free_client_error(err)
		test_start_cancel_tests()
		return
	}
	if err != nil {
		if s.stage != ST_TYPED_PRE {
			// expected chain mismatch only in ST_PEND_POST handled above
		}
		free_client_error(err)
		check(false, 300 + i32(s.stage))
		return
	}
	switch s.stage {
	case ST_TYPED_PRE:
		if !check(action.kind == .Approve, 310) { return }
		act, aerr := wc.async_router_table_approve(&s.router, &s.table, s.tx_id, action.approval_token, true)
		if aerr != nil { free_client_error(aerr); check(false, 311); return }
		if !check(act.kind == .Send && act.method == "eth_chainId", 312) { return }
		s.stage = ST_TYPED_POST
		test_begin_send(s.tx_id, act)
	case ST_TYPED_POST:
		if !check(action.kind == .Done && len(action.result) == 134, 320) { return }
		free_result(action.result)
		test_start_block()
	case ST_BLOCK:
		if !check(action.kind == .Done && action.result == `"0x5"`, 330) { return }
		free_result(action.result)
		test_start_tx()
	case ST_TX_CHAIN:
		if !check(action.kind == .Send, 340) { return }
		s.stage = ST_TX_FILL
		test_begin_send(s.tx_id, action)
	case ST_TX_FILL:
		if action.kind == .Send {
			test_begin_send(s.tx_id, action)
			return
		}
		if !check(action.kind == .Approve, 350) { return }
		act, aerr := wc.async_router_table_approve(&s.router, &s.table, s.tx_id, action.approval_token, true)
		if aerr != nil { free_client_error(aerr); check(false, 351); return }
		if !check(act.kind == .Send && act.method == "eth_chainId", 352) { return }
		s.stage = ST_TX_VERIFY
		test_begin_send(s.tx_id, act)
	case ST_TX_VERIFY:
		if !check(action.kind == .Send && action.method == "eth_sendRawTransaction", 360) { return }
		s.stage = ST_TX_RAW
		test_begin_send(s.tx_id, action)
	case ST_TX_RAW:
		if !check(action.kind == .Done && action.result == RAW_HASH_HEX, 370) { return }
		free_result(action.result)
		test_start_pending_switch()
	case ST_PEND_PRE:
		if !check(action.kind == .Approve, 380) { return }
		s.p_id = s.tx_id
		s.p_action = action
		// Switch chain while the typed-data request is waiting for approval.
		switch_params := `[{"chainId":"0x89"}]`
		id, sact, ok := test_begin_start(s.caller_a, "wallet_switchEthereumChain", switch_params, 0)
		if !ok { return }
		if !check(id != 0 && sact.kind == .Approve, 381) { return }
		saction, serr := wc.async_router_table_approve(&s.router, &s.table, id, sact.approval_token, true)
		if serr != nil { free_client_error(serr); check(false, 382); return }
		if !check(saction.kind == .Send && saction.target != &s.c.rpc, 383) { return }
		router_set_chain(89)
		s.stage = ST_SWITCH_CAND
		test_begin_send(id, saction)
	case ST_SWITCH_CAND:
		if !check(action.kind == .Done && action.result == "null", 390) { return }
		free_result(action.result)
		// Approve the old typed request; live chain is now 89 -> chain changed.
		act, aerr := wc.async_router_table_approve(&s.router, &s.table, s.p_id, s.p_action.approval_token, true)
		if aerr != nil { free_client_error(aerr); check(false, 391); return }
		if !check(act.kind == .Send && act.method == "eth_chainId", 392) { return }
		s.stage = ST_PEND_POST
		test_begin_send(s.p_id, act)
	case ST_PROVIDER_BLOCK:
		if !check(action.kind == .Done && action.result == `"0x20"`, 900) { return }
		free_result(action.result)
		s.use_provider = false
		router_finish_later()
	}
}

test_start_block :: proc() {
	params := `["` + ADDR_A + `","latest"]`
	_, act, ok := test_begin_start(state.caller_a, "eth_getBalance", params, ST_BLOCK)
	_ = act
	if !ok { return }
}

test_start_tx :: proc() {
	params := `[{"to":"` + ADDR_B + `","value":"0x1"}]`
	_, _, ok := test_begin_start(state.caller_a, "eth_sendTransaction", params, ST_TX_CHAIN)
	if !ok { return }
}

test_start_pending_switch :: proc() {
	chain_json := `{"types":{"EIP712Domain":[{"name":"name","type":"string"},{"name":"chainId","type":"uint256"}],"Mail":[{"name":"contents","type":"string"}]},"primaryType":"Mail","domain":{"name":"T","chainId":1},"message":{"contents":"hi"}}`
	typed_chain := make_typed_params(chain_json)
	_, _, ok := test_begin_start(state.caller_a, "eth_signTypedData_v4", typed_chain, ST_PEND_PRE)
	delete(typed_chain, state.allocator)
	if !ok { return }
}

test_start_cancel_tests :: proc() {
	s := &state
	params := `["0x68656c6c6f","` + ADDR_A + `"]`
	// Popup close / cancel at Approve.
	id, act, ok := test_begin_start(s.caller_a, "personal_sign", params, 0)
	if !ok { return }
	if !check(id != 0 && act.kind == .Approve, 400) { return }
	cact, cerr := wc.async_router_table_approve(&s.router, &s.table, id, act.approval_token, false)
	if !check(cerr != nil && client.error_code(cerr) == client.EIP1193_USER_REJECTED, 401) { return }
	check(cact.kind == .Cancelled, 402)
	free_client_error(cerr)

	// Wallet lock at Approve.
	id, act, ok = test_begin_start(s.caller_a, "personal_sign", params, 0)
	if !ok { return }
	outcomes: [4]wc.Async_Router_Outcome
	n := wc.async_router_table_fail_all(&s.table, outcomes[:])
	check(n == 1 && outcomes[0].id == id && outcomes[0].kind == .Cancelled, 410)

	// Cancel at Send while the Fetch request is in flight.
	id, act, ok = test_begin_start(s.caller_a, "eth_blockNumber", "[]", 0)
	if !ok { return }
	cancel_act, cancel_err := wc.async_router_table_cancel(&s.table, id)
	check(cancel_err == nil && cancel_act.kind == .Cancelled, 415)
	free_client_error(cancel_err)
	s.wait_stale_id = id
	s.stage = ST_CANCEL_SEND_WAIT
}

test_start_lock_send :: proc() {
	s := &state
	outcomes: [4]wc.Async_Router_Outcome
	id, act, ok := test_begin_start(s.caller_a, "eth_blockNumber", "[]", 0)
	_ = act
	if !ok { return }
	n := wc.async_router_table_fail_all(&s.table, outcomes[:])
	check(n == 1 && outcomes[0].id == id && outcomes[0].kind == .Cancelled, 420)
	s.wait_stale_id = id
	s.stage = ST_LOCK_SEND_WAIT
}

test_after_cancel :: proc(s: ^Test_State) {
	// Cancel at Submit.
	wire_c2 := `[{"version":"2.0.0","id":"c2","from":"` + ADDR_A + `","chainId":"0x1","atomicRequired":true,"calls":[{"to":"` + ADDR_B + `","value":"0x1"}]}]`
	id_c2, act_c2, ok_c2 := test_begin_start(s.caller_a, eip5792.WALLET_SEND_CALLS_METHOD, wire_c2, 0)
	if !ok_c2 { return }
	if !check(id_c2 != 0 && act_c2.kind == .Approve, 425) { return }
	sact_c2, serr_c2 := wc.async_router_table_approve(&s.router, &s.table, id_c2, act_c2.approval_token, true)
	if serr_c2 != nil { free_client_error(serr_c2); check(false, 426); return }
	if !check(sact_c2.kind == .Submit, 427) { return }
	cancel_sub, cerr_sub := wc.async_router_table_cancel(&s.table, id_c2)
	check(cerr_sub == nil && cancel_sub.kind == .Unknown && cancel_sub.batch_id == "c2", 428)
	if len(cancel_sub.batch_id) > 0 { delete(cancel_sub.batch_id, s.allocator) }
	free_client_error(cerr_sub)
	test_status("c2", `"status":100`, 429)

	// Wallet lock at Submit.
	wire := `[{"version":"2.0.0","id":"lock1","from":"` + ADDR_A + `","chainId":"0x1","atomicRequired":true,"calls":[{"to":"` + ADDR_B + `","value":"0x1"}]}]`
	id, act, ok := test_begin_start(s.caller_a, eip5792.WALLET_SEND_CALLS_METHOD, wire, 0)
	if !ok { return }
	if !check(id != 0 && act.kind == .Approve, 430) { return }
	sact, serr := wc.async_router_table_approve(&s.router, &s.table, id, act.approval_token, true)
	if serr != nil { free_client_error(serr); check(false, 431); return }
	if !check(sact.kind == .Submit && sact.batch_id == "lock1", 432) { return }
	outcomes: [4]wc.Async_Router_Outcome
	n := wc.async_router_table_fail_all(&s.table, outcomes[:])
	check(n == 1 && outcomes[0].id == id && outcomes[0].kind == .Unknown && outcomes[0].batch_id == "lock1", 433)
	if len(outcomes[0].batch_id) > 0 { delete(outcomes[0].batch_id, s.allocator) }
	test_status("lock1", `"status":100`, 434)

	// Four EIP-5792 methods.
	test_immediate(
		s.caller_a, client.WALLET_GET_CAPABILITIES_METHOD, `["` + ADDR_A + `"]`,
		`{"0x1":{"atomic":{"status":"supported"},"paymaster":{"supported":true}}}`, 440,
	)
	wire_b1 := `[{"version":"2.0.0","id":"b1","from":"` + ADDR_A + `","chainId":"0x1","atomicRequired":true,"calls":[{"to":"` + ADDR_B + `","value":"0x1"}]}]`
	id, act, ok = test_begin_start(s.caller_a, eip5792.WALLET_SEND_CALLS_METHOD, wire_b1, 0)
	if !ok { return }
	if !check(id != 0 && act.kind == .Approve, 441) { return }
	sact, serr = wc.async_router_table_approve(&s.router, &s.table, id, act.approval_token, true)
	if serr != nil { free_client_error(serr); check(false, 442); return }
	if !check(sact.kind == .Submit && sact.batch_id == "b1", 443) { return }
	dact, derr := wc.async_router_table_on_submit(&s.router, &s.table, id, sact, .Submitted)
	if derr != nil { free_client_error(derr); check(false, 444); return }
	if !check(dact.kind == .Done && dact.result == `{"id":"b1"}`, 445) { return }
	free_result(dact.result)
	test_status("b1", `"status":100`, 446)
	test_immediate(s.caller_a, eip5792.WALLET_SHOW_CALLS_STATUS_METHOD, `["b1"]`, "null", 447)
	check(s.show_status_calls == 1, 448)

	wire_n1 := `[{"version":"2.0.0","id":"n1","from":"` + ADDR_A + `","chainId":"0x1","atomicRequired":true,"calls":[{"to":"` + ADDR_B + `","value":"0x1"}]}]`
	id, act, ok = test_begin_start(s.caller_a, eip5792.WALLET_SEND_CALLS_METHOD, wire_n1, 0)
	if !ok { return }
	if !check(id != 0 && act.kind == .Approve, 450) { return }
	sact, serr = wc.async_router_table_approve(&s.router, &s.table, id, act.approval_token, true)
	if serr != nil { free_client_error(serr); check(false, 451); return }
	nact, nerr := wc.async_router_table_on_submit(&s.router, &s.table, id, sact, .Not_Sent)
	check(nerr != nil && client.error_code(nerr) == client.EIP1193_INTERNAL_ERROR && nact.kind == .None, 452)
	free_client_error(nerr)
	test_status("n1", `"status":400`, 453)

	// Provider adapter path for one live method.
	s.use_provider = true
	_, _, ok = test_begin_start(s.caller_a, "eth_blockNumber", "[]", ST_PROVIDER_BLOCK)
	if !ok { return }
}

