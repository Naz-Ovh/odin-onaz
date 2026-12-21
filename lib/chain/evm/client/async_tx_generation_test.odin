package client

import "core:strings"
import "core:testing"
import rpc "onaz:chain/evm/rpc"
import tx "onaz:chain/evm/tx"
import types "onaz:chain/evm/types"

@(private)
Async_Tx_Host_Begin_Test :: struct {
	host:  ^Async_Test_Host,
	calls: int,
}

@(private)
async_test_host_begin_proc :: proc(
	user: rawptr,
	method: string,
	params_user: rawptr,
	params_build: rpc.Async_Params_Builder,
) -> (u64, rpc.Error) {
	ctx := (^Async_Tx_Host_Begin_Test)(user)
	ctx.calls += 1
	id, request, err := rpc.async_begin_builder(
		&ctx.host.session, method, params_user, params_build, ctx.host.allocator,
	)
	if err != nil {
		return 0, err
	}
	if len(ctx.host.last_json) > 0 {
		delete(ctx.host.last_json, ctx.host.allocator)
	}
	ctx.host.last_json = request
	return id, nil
}

@(private)
async_test_host_begin_binding_case :: proc(
	t: ^testing.T,
	h: ^Async_Test_Host,
	c: ^Client,
	s: ^Async_Tx_State,
	req: Tx_Request,
	stale_action: Async_Tx_Action,
) {
	host_ctx := Async_Tx_Host_Begin_Test{host = h}
	host_act, host_start_err := async_tx_start(c, s, req, context.allocator)
	testing.expect(t, host_start_err == nil)
	async_test_expect_send(t, host_act, "eth_getTransactionCount")
	host_id, host_begin_err := async_tx_begin_host(s, host_act, async_test_host_begin_proc, &host_ctx)
	testing.expect(t, host_begin_err == nil)
	testing.expect(t, host_id != 0)
	testing.expect_value(t, host_ctx.calls, 1)
	testing.expect_value(t, rpc.async_session_len(&h.session), 1)
	testing.expect(t, async_test_request_has(h, `"method":"eth_getTransactionCount"`))

	dup_host_id, dup_host_err := async_tx_begin_host(s, host_act, async_test_host_begin_proc, &host_ctx)
	testing.expect(t, dup_host_err != nil)
	error_destroy(&dup_host_err, context.allocator)
	testing.expect_value(t, dup_host_id, u64(0))
	testing.expect_value(t, host_ctx.calls, 1)
	testing.expect_value(t, rpc.async_session_len(&h.session), 1)

	stale_host_id, stale_host_err := async_tx_begin_host(s, stale_action, async_test_host_begin_proc, &host_ctx)
	testing.expect(t, stale_host_err != nil)
	error_destroy(&stale_host_err, context.allocator)
	testing.expect_value(t, stale_host_id, u64(0))
	testing.expect_value(t, host_ctx.calls, 1)
	testing.expect_value(t, rpc.async_session_len(&h.session), 1)

	testing.expect(t, async_tx_on_sent(s, host_act, host_id) == nil)
	host_cancelled, host_cancel_err := async_tx_cancel(s)
	testing.expect(t, host_cancel_err == nil)
	testing.expect_value(t, host_cancelled.kind, Async_Tx_Action_Kind.Cancelled)
	testing.expect_value(t, host_cancelled.request_id, host_id)
	testing.expect(t, rpc.async_cancel(&h.session, host_id))
}

@(test)
test_async_tx_begin_generation_native_and_host :: proc(t: ^testing.T) {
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
		gas_limit = u64(21000),
		kind      = tx.Tx_Type.Legacy,
	}
	s: Async_Tx_State
	defer async_tx_destroy(&s)

	act, err := async_tx_start(&c, &s, req, context.allocator)
	testing.expect(t, err == nil)
	async_test_expect_send(t, act, "eth_getTransactionCount")
	testing.expect(t, act.generation != 0)

	id, first_req, berr := async_tx_begin(&s, act, &h.session, h.allocator)
	testing.expect(t, berr == nil)
	testing.expect(t, id != 0)
	testing.expect(t, len(first_req) > 0)
	h.last_json = first_req
	testing.expect(t, async_test_request_has(&h, `"method":"eth_getTransactionCount"`))
	testing.expect(t, async_test_request_has(&h,
		`["0xf39fd6e51aad88f6f4ce6ab8827279cfffb92266","pending"]`))

	// Immediate duplicate and wrong-generation calls fail before transport.
	dup_id, dup_req, dup_err := async_tx_begin(&s, act, &h.session, h.allocator)
	testing.expect(t, dup_err != nil)
	error_destroy(&dup_err, h.allocator)
	testing.expect_value(t, dup_id, u64(0))
	testing.expect_value(t, len(dup_req), 0)
	testing.expect_value(t, rpc.async_session_len(&h.session), 1)

	wrong := act
	wrong.generation += 1
	wrong_sent := async_tx_on_sent(&s, wrong, id)
	testing.expect(t, wrong_sent != nil)
	error_destroy(&wrong_sent, context.allocator)
	wrong_fail := async_tx_on_send_failed(&s, wrong, nil)
	testing.expect(t, wrong_fail != nil)
	error_destroy(&wrong_fail, context.allocator)
	testing.expect_value(t, s.phase, Async_Tx_Phase.Sending)

	testing.expect(t, async_tx_on_sent(&s, act, id) == nil)
	testing.expect_value(t, s.phase, Async_Tx_Phase.Awaiting_Reply)

	next, rerr := async_test_reply_result(t, &h, &c, &s, id, `"0x2"`)
	testing.expect(t, rerr == nil)
	async_test_expect_send(t, next, "eth_gasPrice")
	testing.expect(t, next.generation != act.generation)
	testing.expect_value(t, rpc.async_session_len(&h.session), 0)

	// Old step actions fail before transport while the new step is pending.
	stale_id, stale_req, stale_begin_err := async_tx_begin(&s, act, &h.session, h.allocator)
	testing.expect(t, stale_begin_err != nil)
	error_destroy(&stale_begin_err, h.allocator)
	testing.expect_value(t, stale_id, u64(0))
	testing.expect_value(t, len(stale_req), 0)
	testing.expect_value(t, rpc.async_session_len(&h.session), 0)
	stale_sent := async_tx_on_sent(&s, act, id + 1)
	testing.expect(t, stale_sent != nil)
	error_destroy(&stale_sent, context.allocator)
	stale_failed := async_tx_on_send_failed(&s, act, nil)
	testing.expect(t, stale_failed != nil)
	error_destroy(&stale_failed, context.allocator)
	testing.expect_value(t, s.phase, Async_Tx_Phase.Sending)
	testing.expect_value(t, s.generation, next.generation)

	id2 := async_test_submit(t, &h, &s, next)
	approved, aerr := async_test_reply_result(t, &h, &c, &s, id2, `"0x5"`)
	testing.expect(t, aerr == nil)
	testing.expect_value(t, approved.kind, Async_Tx_Action_Kind.Approve)
	_, cancel_approval_err := async_tx_cancel(&s)
	testing.expect(t, cancel_approval_err == nil)

	// Host begin wrapper validates generation before the callback runs.
	async_test_host_begin_binding_case(t, &h, &c, &s, req, act)
}

@(test)
test_async_tx_tokens_survive_destroy_and_restart :: proc(t: ^testing.T) {
	c := async_test_client()
	defer client_destroy(&c)
	to := must_addr(ANVIL1_HEX)
	req := Tx_Request{
		to        = to,
		value     = types.u256_from_u64(1),
		chain_id  = u64(1),
		gas_limit = u64(21000),
		kind      = tx.Tx_Type.Legacy,
	}
	s: Async_Tx_State
	defer async_tx_destroy(&s)

	first, err := async_tx_start(&c, &s, req, context.allocator)
	testing.expect(t, err == nil)
	async_test_expect_send(t, first, "eth_getTransactionCount")
	old_generation := first.generation
	async_tx_destroy(&s)

	restarted, rerr := async_tx_start(&c, &s, req, context.allocator)
	testing.expect(t, rerr == nil)
	async_test_expect_send(t, restarted, "eth_getTransactionCount")
	testing.expect(t, restarted.generation > old_generation)

	scratch, serr := rpc.async_session_init(2, context.allocator)
	testing.expect(t, serr == nil)
	defer rpc.async_session_destroy(&scratch)
	stale_id, stale_req, stale_err := async_tx_begin(&s, first, &scratch, context.allocator)
	testing.expect(t, stale_err != nil)
	error_destroy(&stale_err, context.allocator)
	testing.expect_value(t, stale_id, u64(0))
	testing.expect_value(t, len(stale_req), 0)
	testing.expect_value(t, rpc.async_session_len(&scratch), 0)
	stale_sent := async_tx_on_sent(&s, first, 1)
	testing.expect(t, stale_sent != nil)
	error_destroy(&stale_sent, context.allocator)
	testing.expect_value(t, s.phase, Async_Tx_Phase.Sending)

	id, request, berr := async_tx_begin(&s, restarted, &scratch, context.allocator)
	testing.expect(t, berr == nil)
	testing.expect(t, len(request) > 0)
	if len(request) > 0 {
		delete(request, context.allocator)
	}
	testing.expect(t, async_tx_on_sent(&s, restarted, id) == nil)
	testing.expect(t, rpc.async_cancel(&scratch, id))
	async_tx_destroy(&s)

	full := async_test_full_req(to)
	first_approve, first_err := async_tx_start(&c, &s, full, context.allocator)
	testing.expect(t, first_err == nil)
	testing.expect_value(t, first_approve.kind, Async_Tx_Action_Kind.Approve)
	first_token := first_approve.approval_token
	async_tx_destroy(&s)

	second_approve, second_err := async_tx_start(&c, &s, full, context.allocator)
	testing.expect(t, second_err == nil)
	testing.expect_value(t, second_approve.kind, Async_Tx_Action_Kind.Approve)
	testing.expect(t, second_approve.approval_token != first_token)
	_, stale_view := async_tx_approval_view(&s, first_token)
	testing.expect(t, !stale_view)
	_, stale_approve := async_tx_approve(&c, &s, first_token, true)
	testing.expect(t, stale_approve != nil)
	error_destroy(&stale_approve, context.allocator)
	testing.expect_value(t, s.phase, Async_Tx_Phase.Awaiting_Approval)
	rejected, reject_err := async_tx_approve(&c, &s, second_approve.approval_token, false)
	testing.expect(t, reject_err == nil)
	testing.expect_value(t, rejected.kind, Async_Tx_Action_Kind.Cancelled)
}

@(test)
test_async_tx_estimate_wire_respects_supplied_flags :: proc(t: ^testing.T) {
	h: Async_Test_Host
	testing.expect(t, async_test_host_init(&h))
	defer async_test_host_destroy(&h)
	c := async_test_client()
	defer client_destroy(&c)
	to := must_addr(ANVIL1_HEX)
	s: Async_Tx_State
	defer async_tx_destroy(&s)

	// Explicit chain id, derived nonce: estimate includes chainId, omits nonce.
	chain_req := Tx_Request{
		to       = to,
		value    = types.u256_from_u64(1),
		chain_id = u64(1),
		gas_price = types.u256_from_u64(5),
		kind     = tx.Tx_Type.Legacy,
	}
	act, err := async_tx_start(&c, &s, chain_req, context.allocator)
	testing.expect(t, err == nil)
	async_test_expect_send(t, act, "eth_getTransactionCount")
	id := async_test_submit(t, &h, &s, act)
	act, err = async_test_reply_result(t, &h, &c, &s, id, `"0x3"`)
	testing.expect(t, err == nil)
	async_test_expect_send(t, act, "eth_estimateGas")
	id = async_test_submit(t, &h, &s, act)
	got := string(h.last_json)
	testing.expect(t, strings.contains(got, `"chainId":"0x1"`))
	testing.expect(t, !strings.contains(got, `"nonce":`))
	act, err = async_test_reply_result(t, &h, &c, &s, id, `"0x5208"`)
	testing.expect(t, err == nil)
	testing.expect_value(t, act.kind, Async_Tx_Action_Kind.Approve)
	_, cancel_err := async_tx_cancel(&s)
	testing.expect(t, cancel_err == nil)

	// Explicit nonce, derived chain id: estimate includes nonce, omits chainId.
	nonce_req := Tx_Request{
		to        = to,
		value     = types.u256_from_u64(1),
		nonce     = u64(4),
		gas_price = types.u256_from_u64(5),
		kind      = tx.Tx_Type.Legacy,
	}
	act, err = async_tx_start(&c, &s, nonce_req, context.allocator)
	testing.expect(t, err == nil)
	async_test_expect_send(t, act, "eth_chainId")
	id = async_test_submit(t, &h, &s, act)
	act, err = async_test_reply_result(t, &h, &c, &s, id, `"0x1"`)
	testing.expect(t, err == nil)
	async_test_expect_send(t, act, "eth_estimateGas")
	id = async_test_submit(t, &h, &s, act)
	got = string(h.last_json)
	testing.expect(t, strings.contains(got, `"nonce":"0x4"`))
	testing.expect(t, !strings.contains(got, `"chainId":`))
	act, err = async_test_reply_result(t, &h, &c, &s, id, `"0x5208"`)
	testing.expect(t, err == nil)
	testing.expect_value(t, act.kind, Async_Tx_Action_Kind.Approve)
}
