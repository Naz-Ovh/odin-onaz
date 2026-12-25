package client

import "base:runtime"
import "core:testing"
import rpc "onaz:chain/evm/rpc"
import signer "onaz:chain/evm/signer"
import tx "onaz:chain/evm/tx"
import types "onaz:chain/evm/types"

@(private)
Async_Tx_Fail_Alloc_State :: struct {
	backing: runtime.Allocator,
}

@(private)
async_tx_fail_alloc_proc :: proc(
	allocator_data: rawptr,
	mode: runtime.Allocator_Mode,
	size, alignment: int,
	old_memory: rawptr,
	old_size: int,
	location := #caller_location,
) -> ([]u8, runtime.Allocator_Error) {
	st := (^Async_Tx_Fail_Alloc_State)(allocator_data)
	switch mode {
	case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
		return nil, .Out_Of_Memory
	case .Free, .Free_All, .Query_Features, .Query_Info:
		return st.backing.procedure(
			st.backing.data, mode, size, alignment, old_memory, old_size, location,
		)
	}
	return nil, .Mode_Not_Implemented
}

@(private, require_results)
async_tx_fail_allocator :: proc(st: ^Async_Tx_Fail_Alloc_State) -> runtime.Allocator {
	st.backing = context.allocator
	return runtime.Allocator{procedure = async_tx_fail_alloc_proc, data = st}
}

@(private)
async_tx_expect_decode_error :: proc(t: ^testing.T, err: Error, want: rpc.Decode_Error) {
	if got, ok := err.(rpc.Decode_Error); ok {
		testing.expect_value(t, got, want)
	} else {
		testing.expect(t, false)
	}
}

@(private)
async_test_from_binding_case :: proc(t: ^testing.T, c: ^Client, s: ^Async_Tx_State, to: types.Address) {
	bad_req := async_test_full_req(to)
	bad_req.from = must_addr(ANVIL1_HEX)
	_, from_err := async_tx_start(c, s, bad_req, context.allocator)
	testing.expect(t, from_err != nil)
	if e, ok := from_err.(Eip1193_Error); ok {
		testing.expect_value(t, e.code, EIP1193_UNAUTHORIZED)
		testing.expect_value(t, e.message, "Unauthorized account")
	} else {
		testing.expect(t, false)
	}
	error_destroy(&from_err, context.allocator)
	testing.expect_value(t, s.phase, Async_Tx_Phase.Idle)

	good_req := async_test_full_req(to)
	good_req.from = must_addr(ANVIL0_HEX)
	good_act, good_err := async_tx_start(c, s, good_req, context.allocator)
	testing.expect(t, good_err == nil)
	testing.expect_value(t, good_act.kind, Async_Tx_Action_Kind.Approve)
	_, good_cancel := async_tx_cancel(s)
	testing.expect(t, good_cancel == nil)
}

@(private)
async_test_teardown_reject_case :: proc(t: ^testing.T, req: Tx_Request) {
	c2 := async_test_client()
	s2: Async_Tx_State
	defer async_tx_destroy(&s2)
	approval, start_err := async_tx_start(&c2, &s2, req, context.allocator)
	testing.expect(t, start_err == nil)
	testing.expect_value(t, approval.kind, Async_Tx_Action_Kind.Approve)
	approval_token := approval.approval_token
	client_destroy(&c2)
	rejected, reject_err := async_tx_approve(nil, &s2, approval_token, false)
	testing.expect(t, reject_err == nil)
	testing.expect_value(t, rejected.kind, Async_Tx_Action_Kind.Cancelled)
	testing.expect_value(t, s2.phase, Async_Tx_Phase.Cancelled)
}

@(private)
async_test_fee_history_decode_error_case :: proc(
	t: ^testing.T,
	h: ^Async_Test_Host,
	c: ^Client,
	s: ^Async_Tx_State,
	req: Tx_Request,
) {
	act, err := async_tx_start(c, s, req, context.allocator)
	testing.expect(t, err == nil)
	async_test_expect_send(t, act, "eth_feeHistory")
	id := async_test_submit(t, h, s, act)
	_, malformed_err := async_test_reply_result(t, h, c, s, id, `{}`)
	testing.expect(t, malformed_err != nil)
	testing.expect_value(t, s.phase, Async_Tx_Phase.Failed)
	async_tx_expect_decode_error(t, malformed_err, .Missing_Field)
	error_destroy(&malformed_err, context.allocator)

	fail_state := Async_Tx_Fail_Alloc_State{}
	fail_alloc := async_tx_fail_allocator(&fail_state)
	s_oom: Async_Tx_State
	defer async_tx_destroy(&s_oom)
	act, err = async_tx_start(c, &s_oom, req, fail_alloc)
	testing.expect(t, err == nil)
	async_test_expect_send(t, act, "eth_feeHistory")
	id = async_test_submit(t, h, &s_oom, act)
	// Only an escaped key still needs memory here.
	_, oom_err := async_test_reply_result(t, h, c, &s_oom, id,
		`{"\u006fldestBlock":"0x1","baseFeePerGas":["0x64","0x64"],"gasUsedRatio":[0.5]}`)
	testing.expect(t, oom_err != nil)
	testing.expect_value(t, s_oom.phase, Async_Tx_Phase.Failed)
	async_tx_expect_decode_error(t, oom_err, .Allocation_Failed)
	error_destroy(&oom_err, context.allocator)
}

@(private)
async_test_fallback_clone_oom_case :: proc(
	t: ^testing.T,
	h: ^Async_Test_Host,
	c: ^Client,
	to: types.Address,
	fail_alloc: runtime.Allocator,
) {
	s_fallback: Async_Tx_State
	defer async_tx_destroy(&s_fallback)
	req_fee := Tx_Request{
		to              = to,
		value           = types.u256_from_u64(1),
		chain_id        = u64(1),
		nonce           = u64(1),
		gas_limit       = u64(21000),
		max_fee_per_gas = types.u256_from_u64(200),
		kind            = tx.Tx_Type.Eip_1559,
	}
	act3, start3_err := async_tx_start(c, &s_fallback, req_fee, fail_alloc)
	testing.expect(t, start3_err == nil)
	async_test_expect_send(t, act3, "eth_maxPriorityFeePerGas")
	id3 := async_test_submit(t, h, &s_fallback, act3)
	_, fallback_err := async_test_reply_error(t, h, c, &s_fallback, id3, -32000, "clone fail", "detail")
	testing.expect(t, fallback_err != nil)
	testing.expect_value(t, s_fallback.phase, Async_Tx_Phase.Failed)
	async_tx_expect_decode_error(t, fallback_err, .Allocation_Failed)
	error_destroy(&fallback_err, context.allocator)
}

@(test)
test_async_tx_from_binding_chain_drift_and_teardown_reject :: proc(t: ^testing.T) {
	h: Async_Test_Host
	testing.expect(t, async_test_host_init(&h))
	defer async_test_host_destroy(&h)
	c := async_test_client()
	defer client_destroy(&c)
	to := must_addr(ANVIL1_HEX)
	s: Async_Tx_State
	defer async_tx_destroy(&s)

	// Supplied from must equal the client signer at start.
	async_test_from_binding_case(t, &c, &s, to)

	// Cache drift from absent to 2 rejects and preserves the newer selection.
	req := async_test_full_req(to)
	act, err := async_tx_start(&c, &s, req, context.allocator)
	testing.expect(t, err == nil)
	act, err = async_tx_approve(&c, &s, act.approval_token, true)
	testing.expect(t, err == nil)
	async_test_expect_send(t, act, "eth_chainId")
	id := async_test_submit(t, &h, &s, act)
	c.chain_id = u64(2)
	_, drift_err := async_test_reply_result(t, &h, &c, &s, id, `"0x1"`)
	testing.expect(t, drift_err != nil)
	testing.expect_value(t, s.phase, Async_Tx_Phase.Failed)
	if e, ok := drift_err.(Eip1193_Error); ok {
		testing.expect_value(t, e.code, EIP1193_INVALID_PARAMS)
		testing.expect_value(t, e.message, "Chain changed")
	} else {
		testing.expect(t, false)
	}
	error_destroy(&drift_err, context.allocator)
	cached, has_cached := c.chain_id.?
	testing.expect(t, has_cached && cached == 2)

	// Cache drift from 1 to 2 also rejects without clobbering the new cache.
	c.chain_id = u64(1)
	act, err = async_tx_start(&c, &s, req, context.allocator)
	testing.expect(t, err == nil)
	act, err = async_tx_approve(&c, &s, act.approval_token, true)
	testing.expect(t, err == nil)
	id = async_test_submit(t, &h, &s, act)
	c.chain_id = u64(2)
	_, drift_err2 := async_test_reply_result(t, &h, &c, &s, id, `"0x1"`)
	testing.expect(t, drift_err2 != nil)
	error_destroy(&drift_err2, context.allocator)
	cached, has_cached = c.chain_id.?
	testing.expect(t, has_cached && cached == 2)
	testing.expect_value(t, s.phase, Async_Tx_Phase.Failed)

	// Actual chain mismatch is still rejected when the cache itself is stable.
	c.chain_id = u64(1)
	act, err = async_tx_start(&c, &s, req, context.allocator)
	testing.expect(t, err == nil)
	act, err = async_tx_approve(&c, &s, act.approval_token, true)
	testing.expect(t, err == nil)
	id = async_test_submit(t, &h, &s, act)
	_, actual_err := async_test_reply_result(t, &h, &c, &s, id, `"0x2"`)
	testing.expect(t, actual_err != nil)
	if e, ok := actual_err.(Eip1193_Error); ok {
		testing.expect_value(t, e.code, EIP1193_INVALID_PARAMS)
		testing.expect_value(t, e.message, "Chain changed")
	} else {
		testing.expect(t, false)
	}
	error_destroy(&actual_err, context.allocator)
	cached, has_cached = c.chain_id.?
	testing.expect(t, has_cached && cached == 1)

	// A newer cached selection before approve is rejected, never overwritten.
	c.chain_id = u64(2)
	act, err = async_tx_start(&c, &s, req, context.allocator)
	testing.expect(t, err == nil)
	_, approve_err := async_tx_approve(&c, &s, act.approval_token, true)
	testing.expect(t, approve_err != nil)
	if e, ok := approve_err.(Eip1193_Error); ok {
		testing.expect_value(t, e.code, EIP1193_INVALID_PARAMS)
		testing.expect_value(t, e.message, "Chain changed")
	} else {
		testing.expect(t, false)
	}
	error_destroy(&approve_err, context.allocator)
	cached, has_cached = c.chain_id.?
	testing.expect(t, has_cached && cached == 2)
	testing.expect_value(t, s.phase, Async_Tx_Phase.Failed)

	// Rejection works with nil client after the original client is destroyed.
	async_test_teardown_reject_case(t, req)
}

@(private)
Async_Tx_Reentrant_Signer_Ctx :: struct {
	state:                ^Async_Tx_State,
	local:                signer.Signer,
	called:               bool,
	cancel_rejected:      bool,
	destroy_called:       bool,
	phase_after_destroy:  Async_Tx_Phase,
}

@(private)
async_tx_reentrant_sign_hash :: proc(user: rawptr, hash: types.Hash) -> (types.Signature, signer.Error) {
	ctx := (^Async_Tx_Reentrant_Signer_Ctx)(user)
	ctx.called = true
	_, cancel_err := async_tx_cancel(ctx.state)
	ctx.cancel_rejected = cancel_err != nil
	error_destroy(&cancel_err, context.allocator)
	async_tx_destroy(ctx.state)
	ctx.destroy_called = true
	ctx.phase_after_destroy = ctx.state.phase
	return signer.signer_sign_hash(&ctx.local, hash)
}

@(test)
test_async_tx_reentrant_signer_cannot_cancel_or_destroy :: proc(t: ^testing.T) {
	h: Async_Test_Host
	testing.expect(t, async_test_host_init(&h))
	defer async_test_host_destroy(&h)
	ctx := Async_Tx_Reentrant_Signer_Ctx{}
	local, local_err := signer.from_hex(ANVIL0_KEY)
	testing.expect_value(t, local_err, signer.Error.None)
	ctx.local = signer.Signer(local)
	defer signer.signer_destroy(&ctx.local)

	s: Async_Tx_State
	defer async_tx_destroy(&s)
	ctx.state = &s
	ext: signer.Signer = signer.External_Signer{
		user      = &ctx,
		address   = must_addr(ANVIL0_HEX),
		sign_hash = async_tx_reentrant_sign_hash,
	}
	c := client_init(rpc.client_init(rpc.Mock_Transport{}), ext)
	defer client_destroy(&c)
	to := must_addr(ANVIL1_HEX)

	req := async_test_full_req(to)
	act, err := async_tx_start(&c, &s, req, context.allocator)
	testing.expect(t, err == nil)
	act, err = async_tx_approve(&c, &s, act.approval_token, true)
	testing.expect(t, err == nil)
	async_test_expect_send(t, act, "eth_chainId")
	id := async_test_submit(t, &h, &s, act)
	act, err = async_test_reply_result(t, &h, &c, &s, id, `"0x1"`)
	testing.expect(t, err == nil)
	testing.expect(t, ctx.called)
	testing.expect(t, ctx.cancel_rejected)
	testing.expect(t, ctx.destroy_called)
	testing.expect_value(t, ctx.phase_after_destroy, Async_Tx_Phase.Signing)
	testing.expect_value(t, s.phase, Async_Tx_Phase.Sending)
	async_test_expect_send(t, act, "eth_sendRawTransaction")
	id = async_test_submit(t, &h, &s, act)
	act, err = async_test_reply_result(t, &h, &c, &s, id, `"` + SEND_TX_HASH + `"`)
	testing.expect(t, err == nil)
	testing.expect_value(t, act.kind, Async_Tx_Action_Kind.Submitted)
	testing.expect_value(t, s.phase, Async_Tx_Phase.Done)
}

@(test)
test_async_tx_fee_history_unsupported_fallback_and_errors :: proc(t: ^testing.T) {
	h: Async_Test_Host
	testing.expect(t, async_test_host_init(&h))
	defer async_test_host_destroy(&h)
	c := async_test_client()
	defer client_destroy(&c)
	to := must_addr(ANVIL1_HEX)
	req := Tx_Request{
		to        = to,
		value     = types.u256_from_u64(1),
		chain_id  = u64(1),
		nonce     = u64(1),
		gas_limit = u64(21000),
	}
	s: Async_Tx_State
	defer async_tx_destroy(&s)

	// Auto kind: explicit -32601 feeHistory falls back to legacy and gasPrice.
	act, err := async_tx_start(&c, &s, req, context.allocator)
	testing.expect(t, err == nil)
	async_test_expect_send(t, act, "eth_feeHistory")
	id := async_test_submit(t, &h, &s, act)
	act, err = async_test_reply_error(t, &h, &c, &s, id, -32601, "Method not found", "")
	testing.expect(t, err == nil)
	async_test_expect_send(t, act, "eth_gasPrice")
	id = async_test_submit(t, &h, &s, act)
	act, err = async_test_reply_result(t, &h, &c, &s, id, `"0x5"`)
	testing.expect(t, err == nil)
	testing.expect_value(t, act.kind, Async_Tx_Action_Kind.Approve)
	view, vok := async_tx_approval_view(&s, act.approval_token)
	testing.expect(t, vok)
	if vok {
		kind, kok := view.kind.?
		testing.expect(t, kok && kind == tx.Tx_Type.Legacy)
		gp, gok := view.gas_price.?
		testing.expect(t, gok && types.u256_eq(gp, types.u256_from_u64(5)))
	}
	_, cancel_err := async_tx_cancel(&s)
	testing.expect(t, cancel_err == nil)

	// Explicit kind: -32601 is retained, not converted to legacy selection.
	explicit_req := Tx_Request{
		to        = to,
		value     = types.u256_from_u64(1),
		chain_id  = u64(1),
		nonce     = u64(1),
		gas_limit = u64(21000),
		kind      = tx.Tx_Type.Eip_1559,
	}
	act, err = async_tx_start(&c, &s, explicit_req, context.allocator)
	testing.expect(t, err == nil)
	async_test_expect_send(t, act, "eth_feeHistory")
	id = async_test_submit(t, &h, &s, act)
	_, explicit_err := async_test_reply_error(t, &h, &c, &s, id, -32601, "Method not found", "detail")
	testing.expect(t, explicit_err != nil)
	testing.expect_value(t, s.phase, Async_Tx_Phase.Failed)
	if rerr, ok := explicit_err.(rpc.Rpc_Error); ok {
		testing.expect_value(t, rerr.code, i64(-32601))
		testing.expect_value(t, rerr.message, "Method not found")
		testing.expect_value(t, rerr.data, "detail")
	} else {
		testing.expect(t, false)
	}
	error_destroy(&explicit_err, context.allocator)

	// Auto kind: transport errors are retained.
	act, err = async_tx_start(&c, &s, req, context.allocator)
	testing.expect(t, err == nil)
	async_test_expect_send(t, act, "eth_feeHistory")
	id = async_test_submit(t, &h, &s, act)
	testing.expect(t, rpc.async_cancel(&h.session, id))
	trans_reply := Async_Tx_Reply{
		request_id = id,
		err        = rpc.Error(rpc.Transport_Error.Http_Failed),
	}
	trans_act, trans_err := async_tx_on_reply(&c, &s, trans_reply)
	testing.expect(t, trans_err != nil)
	testing.expect_value(t, trans_act.kind, Async_Tx_Action_Kind.None)
	testing.expect_value(t, s.phase, Async_Tx_Phase.Failed)
	if te, ok := trans_err.(rpc.Transport_Error); ok {
		testing.expect_value(t, te, rpc.Transport_Error.Http_Failed)
	} else {
		testing.expect(t, false)
	}
	error_destroy(&trans_err, context.allocator)

	// Auto kind: malformed and allocation-failing feeHistory payloads are retained.
	async_test_fee_history_decode_error_case(t, &h, &c, &s, req)
}

@(test)
test_async_tx_allocation_failure_paths :: proc(t: ^testing.T) {
	h: Async_Test_Host
	testing.expect(t, async_test_host_init(&h))
	defer async_test_host_destroy(&h)
	c := async_test_client()
	defer client_destroy(&c)
	to := must_addr(ANVIL1_HEX)
	fail_state := Async_Tx_Fail_Alloc_State{}
	fail_alloc := async_tx_fail_allocator(&fail_state)

	// Request clone allocation failure leaves a fresh state idle.
	req_data := Tx_Request{
		to        = to,
		value     = types.u256_from_u64(1),
		data      = []u8{1, 2},
		chain_id  = u64(1),
		nonce     = u64(1),
		gas_limit = u64(21000),
		gas_price = types.u256_from_u64(1),
		kind      = tx.Tx_Type.Legacy,
	}
	s_start: Async_Tx_State
	_, start_err := async_tx_start(&c, &s_start, req_data, fail_alloc)
	testing.expect(t, start_err != nil)
	if ce, ok := start_err.(Client_Error); ok {
		testing.expect_value(t, ce, Client_Error.Alloc_Failed)
	} else {
		testing.expect(t, false)
	}
	error_destroy(&start_err, context.allocator)
	testing.expect_value(t, s_start.phase, Async_Tx_Phase.Idle)
	async_tx_destroy(&s_start)

	// Begin builder allocation failure registers no id and consumes action.
	req_send := Tx_Request{
		to        = to,
		value     = types.u256_from_u64(1),
		chain_id  = u64(1),
		gas_limit = u64(21000),
		gas_price = types.u256_from_u64(5),
		kind      = tx.Tx_Type.Legacy,
	}
	s: Async_Tx_State
	defer async_tx_destroy(&s)
	act, err := async_tx_start(&c, &s, req_send, context.allocator)
	testing.expect(t, err == nil)
	async_test_expect_send(t, act, "eth_getTransactionCount")
	bad_id, bad_req, begin_err := async_tx_begin(&s, act, &h.session, fail_alloc)
	testing.expect(t, begin_err != nil)
	async_tx_expect_decode_error(t, begin_err, .Allocation_Failed)
	error_destroy(&begin_err, h.allocator)
	testing.expect_value(t, bad_id, u64(0))
	testing.expect_value(t, len(bad_req), 0)
	testing.expect_value(t, rpc.async_session_len(&h.session), 0)
	early_sent := async_tx_on_sent(&s, act, 1)
	testing.expect(t, early_sent != nil)
	error_destroy(&early_sent, h.allocator)
	testing.expect_value(t, s.phase, Async_Tx_Phase.Sending)
	dup_id, dup_req, dup_err := async_tx_begin(&s, act, &h.session, h.allocator)
	testing.expect(t, dup_err != nil)
	error_destroy(&dup_err, h.allocator)
	testing.expect_value(t, dup_id, u64(0))
	testing.expect_value(t, len(dup_req), 0)
	testing.expect_value(t, rpc.async_session_len(&h.session), 0)
	send_failed_err := async_tx_on_send_failed(
		&s, act, rpc.Error(rpc.Transport_Error.Custom_Failed),
	)
	testing.expect(t, send_failed_err != nil)
	error_destroy(&send_failed_err, context.allocator)
	testing.expect_value(t, s.phase, Async_Tx_Phase.Failed)

	// Send-failure error clone allocation failure is reported without leaks.
	s_fail: Async_Tx_State
	defer async_tx_destroy(&s_fail)
	act2, start2_err := async_tx_start(&c, &s_fail, req_send, fail_alloc)
	testing.expect(t, start2_err == nil)
	async_test_expect_send(t, act2, "eth_getTransactionCount")
	id2, req2, begin2_err := async_tx_begin(&s_fail, act2, &h.session, h.allocator)
	testing.expect(t, begin2_err == nil)
	testing.expect(t, id2 != 0)
	if len(req2) > 0 {
		delete(req2, h.allocator)
	}
	borrowed: rpc.Error = rpc.Rpc_Error{code = -32000, message = "failure", data = "detail"}
	fail_clone_err := async_tx_on_send_failed(&s_fail, act2, borrowed)
	testing.expect(t, fail_clone_err != nil)
	async_tx_expect_decode_error(t, fail_clone_err, .Allocation_Failed)
	error_destroy(&fail_clone_err, h.allocator)
	testing.expect_value(t, s_fail.phase, Async_Tx_Phase.Failed)
	testing.expect(t, rpc.async_cancel(&h.session, id2))

	// Priority fallback saved-error clone allocation failure is reported.
	async_test_fallback_clone_oom_case(t, &h, &c, to, fail_alloc)
}
