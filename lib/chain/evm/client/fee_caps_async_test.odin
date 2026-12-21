package client

import "core:testing"
import rpc "onaz:chain/evm/rpc"
import tx "onaz:chain/evm/tx"
import types "onaz:chain/evm/types"

@(private)
fee_caps_async_caller_reject :: proc(
	t: ^testing.T,
	kind: tx.Tx_Type,
	to: types.Address,
	auth: []tx.Signed_Authorization,
) {
	c := async_test_client()
	defer client_destroy(&c)
	s: Async_Tx_State
	defer async_tx_destroy(&s)
	req := fee_caps_req(kind, to)
	if kind == .Eip_7702 {
		req.authorization_list = auth
	}
	req.nonce = nil
	req.gas_limit = nil
	req.max_fee_per_gas = types.u256_from_u64(100)
	req.max_priority_fee_per_gas = types.u256_from_u64(101)
	act, err := async_tx_start(&c, &s, req, context.allocator)
	testing.expect_value(t, act.kind, Async_Tx_Action_Kind.None)
	testing.expect_value(t, s.phase, Async_Tx_Phase.Failed)
	_, vok := async_tx_approval_view(&s, s.generation)
	testing.expect(t, !vok)
	fee_caps_expect_invalid(t, &err)
}

@(private, require_results)
fee_caps_async_host_start :: proc(
	t: ^testing.T,
	h: ^Async_Test_Host,
	c: ^Client,
	s: ^Async_Tx_State,
	req: Tx_Request,
	want_method: string,
) -> u64 {
	act, err := async_tx_start(c, s, req, context.allocator)
	testing.expect(t, err == nil)
	if err != nil {
		error_destroy(&err, context.allocator)
		return 0
	}
	async_test_expect_send(t, act, want_method)
	id := async_test_submit(t, h, s, act)
	return id
}

@(private)
fee_caps_async_fetched_reject :: proc(
	t: ^testing.T,
	kind: tx.Tx_Type,
	to: types.Address,
	auth: []tx.Signed_Authorization,
) {
	h: Async_Test_Host
	testing.expect(t, async_test_host_init(&h))
	defer async_test_host_destroy(&h)
	c := async_test_client()
	defer client_destroy(&c)
	s: Async_Tx_State
	defer async_tx_destroy(&s)
	req := fee_caps_req(kind, to)
	if kind == .Eip_7702 {
		req.authorization_list = auth
	}
	req.max_fee_per_gas = types.u256_from_u64(100)
	id := fee_caps_async_host_start(t, &h, &c, &s, req, "eth_maxPriorityFeePerGas")
	act, err := async_test_reply_result(t, &h, &c, &s, id, `"0x65"`)
	testing.expect_value(t, act.kind, Async_Tx_Action_Kind.None)
	testing.expect_value(t, s.phase, Async_Tx_Phase.Failed)
	testing.expect_value(t, rpc.async_session_len(&h.session), 0)
	_, vok := async_tx_approval_view(&s, s.generation)
	testing.expect(t, !vok)
	fee_caps_expect_invalid(t, &err)
}

@(private)
fee_caps_async_reward_reject :: proc(
	t: ^testing.T,
	kind: tx.Tx_Type,
	to: types.Address,
	auth: []tx.Signed_Authorization,
) {
	h: Async_Test_Host
	testing.expect(t, async_test_host_init(&h))
	defer async_test_host_destroy(&h)
	c := async_test_client()
	defer client_destroy(&c)
	s: Async_Tx_State
	defer async_tx_destroy(&s)
	req := fee_caps_req(kind, to)
	if kind == .Eip_7702 {
		req.authorization_list = auth
	}
	req.max_fee_per_gas = types.u256_from_u64(100)
	id := fee_caps_async_host_start(t, &h, &c, &s, req, "eth_maxPriorityFeePerGas")
	act, err := async_test_reply_error(t, &h, &c, &s, id, -32000, "priority unavailable", "0xdead")
	testing.expect(t, err == nil)
	if err != nil {
		error_destroy(&err, context.allocator)
	}
	async_test_expect_send(t, act, "eth_feeHistory")
	id = async_test_submit(t, &h, &s, act)
	act, err = async_test_reply_result(t, &h, &c, &s, id,
		`{"oldestBlock":"0x1","baseFeePerGas":["0x64","0x64"],"gasUsedRatio":[0.5],"reward":[["0x65"]]}`)
	testing.expect_value(t, act.kind, Async_Tx_Action_Kind.None)
	testing.expect_value(t, s.phase, Async_Tx_Phase.Failed)
	_, vok := async_tx_approval_view(&s, s.generation)
	testing.expect(t, !vok)
	fee_caps_expect_invalid(t, &err)
}

@(test)
test_fee_caps_async_reject_paths :: proc(t: ^testing.T) {
	to := must_addr(ANVIL1_HEX)
	auth := [1]tx.Signed_Authorization{fee_caps_auth_item(to)}
	for kind in ([2]tx.Tx_Type{tx.Tx_Type.Eip_1559, tx.Tx_Type.Eip_7702}) {
		fee_caps_async_caller_reject(t, kind, to, auth[:])
		fee_caps_async_fetched_reject(t, kind, to, auth[:])
		fee_caps_async_reward_reject(t, kind, to, auth[:])
	}
}

@(private)
fee_caps_async_caller_ok :: proc(
	t: ^testing.T,
	kind: tx.Tx_Type,
	to: types.Address,
	auth: []tx.Signed_Authorization,
	cap: u64,
) {
	c := async_test_client()
	defer client_destroy(&c)
	s: Async_Tx_State
	defer async_tx_destroy(&s)
	req := fee_caps_req(kind, to)
	if kind == .Eip_7702 {
		req.authorization_list = auth
	}
	req.max_fee_per_gas = types.u256_from_u64(cap)
	req.max_priority_fee_per_gas = types.u256_from_u64(cap)
	act, err := async_tx_start(&c, &s, req, context.allocator)
	testing.expect(t, err == nil)
	testing.expect_value(t, act.kind, Async_Tx_Action_Kind.Approve)
	view, vok := async_tx_approval_view(&s, act.approval_token)
	testing.expect(t, vok)
	if vok {
		mf, mok := view.max_fee_per_gas.?
		pf, pok := view.max_priority_fee_per_gas.?
		testing.expect(t, mok && pok)
		if mok && pok {
			testing.expect(t, types.u256_eq(mf, types.u256_from_u64(cap)))
			testing.expect(t, types.u256_eq(pf, types.u256_from_u64(cap)))
		}
	}
	_, cancel_err := async_tx_cancel(&s)
	testing.expect(t, cancel_err == nil)
}

@(private)
fee_caps_async_derived_ok :: proc(
	t: ^testing.T,
	kind: tx.Tx_Type,
	to: types.Address,
	auth: []tx.Signed_Authorization,
) {
	h: Async_Test_Host
	testing.expect(t, async_test_host_init(&h))
	defer async_test_host_destroy(&h)
	c := async_test_client()
	defer client_destroy(&c)
	s: Async_Tx_State
	defer async_tx_destroy(&s)
	req := fee_caps_req(kind, to)
	if kind == .Eip_7702 {
		req.authorization_list = auth
	}
	req.max_priority_fee_per_gas = types.u256_from_u64(500)
	id := fee_caps_async_host_start(t, &h, &c, &s, req, "eth_feeHistory")
	act, err := async_test_reply_result(t, &h, &c, &s, id,
		`{"oldestBlock":"0x1","baseFeePerGas":["0x1","0x1"],"gasUsedRatio":[0.5]}`)
	testing.expect(t, err == nil)
	if err != nil {
		error_destroy(&err, context.allocator)
	}
	testing.expect_value(t, act.kind, Async_Tx_Action_Kind.Approve)
	view, vok := async_tx_approval_view(&s, act.approval_token)
	testing.expect(t, vok)
	if vok {
		mf, mok := view.max_fee_per_gas.?
		pf, pok := view.max_priority_fee_per_gas.?
		testing.expect(t, mok && pok)
		if mok && pok {
			testing.expect(t, types.u256_eq(mf, types.u256_from_u64(502)))
			testing.expect(t, types.u256_eq(pf, types.u256_from_u64(500)))
		}
	}
	_, cancel_err := async_tx_cancel(&s)
	testing.expect(t, cancel_err == nil)
}

@(private)
fee_caps_async_transient_base_ok :: proc(
	t: ^testing.T,
	kind: tx.Tx_Type,
	to: types.Address,
	auth: []tx.Signed_Authorization,
) {
	h: Async_Test_Host
	testing.expect(t, async_test_host_init(&h))
	defer async_test_host_destroy(&h)
	c := async_test_client()
	defer client_destroy(&c)
	s: Async_Tx_State
	defer async_tx_destroy(&s)
	req := fee_caps_req(kind, to)
	if kind == .Eip_7702 {
		req.authorization_list = auth
	}
	req.max_fee_per_gas = types.u256_from_u64(50)
	id := fee_caps_async_host_start(t, &h, &c, &s, req, "eth_maxPriorityFeePerGas")
	act, err := async_test_reply_error(t, &h, &c, &s, id, -32000, "priority unavailable", "0xdead")
	testing.expect(t, err == nil)
	if err != nil {
		error_destroy(&err, context.allocator)
	}
	async_test_expect_send(t, act, "eth_feeHistory")
	id = async_test_submit(t, &h, &s, act)
	act, err = async_test_reply_result(t, &h, &c, &s, id,
		`{"oldestBlock":"0x1","baseFeePerGas":["0x64","0x64"],"gasUsedRatio":[0.5],"reward":[["0x5"]]}`)
	testing.expect(t, err == nil)
	if err != nil {
		error_destroy(&err, context.allocator)
	}
	testing.expect_value(t, act.kind, Async_Tx_Action_Kind.Approve)
	view, vok := async_tx_approval_view(&s, act.approval_token)
	testing.expect(t, vok)
	if vok {
		mf, mok := view.max_fee_per_gas.?
		pf, pok := view.max_priority_fee_per_gas.?
		testing.expect(t, mok && pok)
		if mok && pok {
			testing.expect(t, types.u256_eq(mf, types.u256_from_u64(50)))
			testing.expect(t, types.u256_eq(pf, types.u256_from_u64(5)))
		}
	}
	_, cancel_err := async_tx_cancel(&s)
	testing.expect(t, cancel_err == nil)
}

@(test)
test_fee_caps_async_equal_zero_derived_and_transient_base :: proc(t: ^testing.T) {
	to := must_addr(ANVIL1_HEX)
	auth := [1]tx.Signed_Authorization{fee_caps_auth_item(to)}
	for kind in ([2]tx.Tx_Type{tx.Tx_Type.Eip_1559, tx.Tx_Type.Eip_7702}) {
		fee_caps_async_caller_ok(t, kind, to, auth[:], 100)
		fee_caps_async_caller_ok(t, kind, to, auth[:], 0)
		fee_caps_async_derived_ok(t, kind, to, auth[:])
		fee_caps_async_transient_base_ok(t, kind, to, auth[:])
	}
}

@(test)
test_fee_caps_async_kind_auth_precedence :: proc(t: ^testing.T) {
	to := must_addr(ANVIL1_HEX)
	auth := [1]tx.Signed_Authorization{fee_caps_auth_item(to)}
	c := async_test_client()
	defer client_destroy(&c)
	s: Async_Tx_State
	defer async_tx_destroy(&s)

	no_auth := fee_caps_req(tx.Tx_Type.Eip_7702, to)
	no_auth.max_fee_per_gas = types.u256_from_u64(1)
	no_auth.max_priority_fee_per_gas = types.u256_from_u64(2)
	_, err := async_tx_start(&c, &s, no_auth, context.allocator)
	testing.expect(t, is_client_error(err, .Missing_Authorization_List))
	error_destroy(&err, context.allocator)

	bad_auth := fee_caps_req(tx.Tx_Type.Eip_1559, to)
	bad_auth.authorization_list = auth[:]
	bad_auth.max_fee_per_gas = types.u256_from_u64(1)
	bad_auth.max_priority_fee_per_gas = types.u256_from_u64(2)
	_, err = async_tx_start(&c, &s, bad_auth, context.allocator)
	testing.expect(t, is_client_error(err, .Unsupported_Field))
	error_destroy(&err, context.allocator)
}
