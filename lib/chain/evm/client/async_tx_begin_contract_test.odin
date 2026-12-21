package client

import "core:strings"
import "core:testing"
import rpc "onaz:chain/evm/rpc"
import tx "onaz:chain/evm/tx"
import types "onaz:chain/evm/types"

@(test)
test_async_tx_exact_id_failed_begin_and_cancel_before_on_sent :: proc(t: ^testing.T) {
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

	// on_sent requires the exact nonzero id returned by begin.
	act, err := async_tx_start(&c, &s, req, context.allocator)
	testing.expect(t, err == nil)
	async_test_expect_send(t, act, "eth_getTransactionCount")
	id, request, begin_err := async_tx_begin(&s, act, &h.session, h.allocator)
	testing.expect(t, begin_err == nil)
	testing.expect(t, id != 0)
	if len(request) > 0 {
		delete(request, h.allocator)
	}
	testing.expect_value(t, rpc.async_session_len(&h.session), 1)
	wrong_id_err := async_tx_on_sent(&s, act, id + 1)
	testing.expect(t, wrong_id_err != nil)
	error_destroy(&wrong_id_err, context.allocator)
	zero_id_err := async_tx_on_sent(&s, act, 0)
	testing.expect(t, zero_id_err != nil)
	error_destroy(&zero_id_err, context.allocator)
	testing.expect_value(t, s.phase, Async_Tx_Phase.Sending)
	testing.expect(t, async_tx_on_sent(&s, act, id) == nil)
	testing.expect_value(t, s.phase, Async_Tx_Phase.Awaiting_Reply)
	cancelled, cancel_err := async_tx_cancel(&s)
	testing.expect(t, cancel_err == nil)
	testing.expect_value(t, cancelled.request_id, id)
	testing.expect(t, rpc.async_cancel(&h.session, id))

	// Cancel from begun Sending (before on_sent) reports the real pending id.
	act, err = async_tx_start(&c, &s, req, context.allocator)
	testing.expect(t, err == nil)
	async_test_expect_send(t, act, "eth_getTransactionCount")
	id, request, begin_err = async_tx_begin(&s, act, &h.session, h.allocator)
	testing.expect(t, begin_err == nil)
	testing.expect(t, id != 0)
	if len(request) > 0 {
		delete(request, h.allocator)
	}
	cancelled, cancel_err = async_tx_cancel(&s)
	testing.expect(t, cancel_err == nil)
	testing.expect_value(t, cancelled.kind, Async_Tx_Action_Kind.Cancelled)
	testing.expect_value(t, cancelled.request_id, id)
	testing.expect(t, rpc.async_cancel(&h.session, id))
	stale_sent := async_tx_on_sent(&s, act, id)
	testing.expect(t, stale_sent != nil)
	error_destroy(&stale_sent, context.allocator)
	testing.expect_value(t, s.phase, Async_Tx_Phase.Cancelled)

	// Host begin stores the real returned id for cancel before on_sent.
	host_ctx := Async_Tx_Host_Begin_Test{host = &h}
	act, err = async_tx_start(&c, &s, req, context.allocator)
	testing.expect(t, err == nil)
	async_test_expect_send(t, act, "eth_getTransactionCount")
	host_id, host_err := async_tx_begin_host(&s, act, async_test_host_begin_proc, &host_ctx)
	testing.expect(t, host_err == nil)
	testing.expect(t, host_id != 0)
	testing.expect_value(t, host_ctx.calls, 1)
	cancelled, cancel_err = async_tx_cancel(&s)
	testing.expect(t, cancel_err == nil)
	testing.expect_value(t, cancelled.request_id, host_id)
	testing.expect(t, rpc.async_cancel(&h.session, host_id))

	// A failed native begin leaves no pending id: on_sent and cancel see none.
	fail_state := Async_Tx_Fail_Alloc_State{}
	fail_alloc := async_tx_fail_allocator(&fail_state)
	act, err = async_tx_start(&c, &s, req, context.allocator)
	testing.expect(t, err == nil)
	async_test_expect_send(t, act, "eth_getTransactionCount")
	bad_id, bad_req, bad_err := async_tx_begin(&s, act, &h.session, fail_alloc)
	testing.expect(t, bad_err != nil)
	async_tx_expect_decode_error(t, bad_err, .Allocation_Failed)
	error_destroy(&bad_err, h.allocator)
	testing.expect_value(t, bad_id, u64(0))
	testing.expect_value(t, len(bad_req), 0)
	testing.expect_value(t, s.phase, Async_Tx_Phase.Sending)
	failed_sent := async_tx_on_sent(&s, act, 1)
	testing.expect(t, failed_sent != nil)
	error_destroy(&failed_sent, context.allocator)
	testing.expect_value(t, s.phase, Async_Tx_Phase.Sending)
	cancelled, cancel_err = async_tx_cancel(&s)
	testing.expect(t, cancel_err == nil)
	testing.expect_value(t, cancelled.kind, Async_Tx_Action_Kind.Cancelled)
	testing.expect_value(t, cancelled.request_id, u64(0))
	testing.expect_value(t, rpc.async_session_len(&h.session), 0)
}

@(private)
Async_Tx_Host_Contract_Context :: struct {
	calls:           int,
	consumed_output: bool,
}

@(private)
async_tx_host_contract_consume_params :: proc(params_user: rawptr, params_build: rpc.Async_Params_Builder, ctx: ^Async_Tx_Host_Contract_Context) {
	b := strings.builder_make(context.allocator)
	defer strings.builder_destroy(&b)
	params_build(params_user, &b)
	ctx.consumed_output = len(strings.to_string(b)) > 0
}

@(private)
async_tx_contract_zero_id_begin :: proc(
	user: rawptr,
	method: string,
	params_user: rawptr,
	params_build: rpc.Async_Params_Builder,
) -> (u64, rpc.Error) {
	_ = method
	ctx := (^Async_Tx_Host_Contract_Context)(user)
	ctx.calls += 1
	async_tx_host_contract_consume_params(params_user, params_build, ctx)
	return 0, nil
}

@(private)
async_tx_contract_no_builder_begin :: proc(
	user: rawptr,
	method: string,
	params_user: rawptr,
	params_build: rpc.Async_Params_Builder,
) -> (u64, rpc.Error) {
	_ = method
	_ = params_user
	_ = params_build
	ctx := (^Async_Tx_Host_Contract_Context)(user)
	ctx.calls += 1
	return 77, nil
}

@(private)
async_tx_contract_error_begin :: proc(
	user: rawptr,
	method: string,
	params_user: rawptr,
	params_build: rpc.Async_Params_Builder,
) -> (u64, rpc.Error) {
	_ = method
	ctx := (^Async_Tx_Host_Contract_Context)(user)
	ctx.calls += 1
	async_tx_host_contract_consume_params(params_user, params_build, ctx)
	return 0, rpc.Transport_Error.Http_Failed
}

@(test)
test_async_tx_host_begin_contract_violations :: proc(t: ^testing.T) {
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

	// Zero host id is rejected even after synchronous builder consumption.
	ctx := Async_Tx_Host_Contract_Context{}
	act, err := async_tx_start(&c, &s, req, context.allocator)
	testing.expect(t, err == nil)
	async_test_expect_send(t, act, "eth_getTransactionCount")
	zero_id, zero_err := async_tx_begin_host(&s, act, async_tx_contract_zero_id_begin, &ctx)
	testing.expect(t, zero_err != nil)
	error_destroy(&zero_err, context.allocator)
	testing.expect_value(t, zero_id, u64(0))
	testing.expect_value(t, ctx.calls, 1)
	testing.expect(t, ctx.consumed_output)
	testing.expect_value(t, s.phase, Async_Tx_Phase.Sending)
	zero_sent := async_tx_on_sent(&s, act, 1)
	testing.expect(t, zero_sent != nil)
	error_destroy(&zero_sent, context.allocator)
	dup_id, dup_err := async_tx_begin_host(&s, act, async_tx_contract_zero_id_begin, &ctx)
	testing.expect(t, dup_err != nil)
	error_destroy(&dup_err, context.allocator)
	testing.expect_value(t, dup_id, u64(0))
	testing.expect_value(t, ctx.calls, 1)
	cancelled, cancel_err := async_tx_cancel(&s)
	testing.expect(t, cancel_err == nil)
	testing.expect_value(t, cancelled.request_id, u64(0))

	// Host success without synchronous builder consumption is rejected.
	ctx = {}
	act, err = async_tx_start(&c, &s, req, context.allocator)
	testing.expect(t, err == nil)
	async_test_expect_send(t, act, "eth_getTransactionCount")
	fake_id, no_builder_err := async_tx_begin_host(&s, act, async_tx_contract_no_builder_begin, &ctx)
	testing.expect(t, no_builder_err != nil)
	error_destroy(&no_builder_err, context.allocator)
	testing.expect_value(t, fake_id, u64(0))
	testing.expect_value(t, ctx.calls, 1)
	testing.expect(t, !ctx.consumed_output)
	testing.expect_value(t, s.phase, Async_Tx_Phase.Sending)
	fake_sent := async_tx_on_sent(&s, act, 77)
	testing.expect(t, fake_sent != nil)
	error_destroy(&fake_sent, context.allocator)
	dup_id, dup_err = async_tx_begin_host(&s, act, async_tx_contract_no_builder_begin, &ctx)
	testing.expect(t, dup_err != nil)
	error_destroy(&dup_err, context.allocator)
	testing.expect_value(t, dup_id, u64(0))
	testing.expect_value(t, ctx.calls, 1)
	cancelled, cancel_err = async_tx_cancel(&s)
	testing.expect(t, cancel_err == nil)
	testing.expect_value(t, cancelled.request_id, u64(0))

	// Host begin error after builder consumption leaves failed-begin Sending;
	// send-failure cleanup still works and host owns any registration cleanup.
	ctx = {}
	act, err = async_tx_start(&c, &s, req, context.allocator)
	testing.expect(t, err == nil)
	async_test_expect_send(t, act, "eth_getTransactionCount")
	fail_id, fail_err := async_tx_begin_host(&s, act, async_tx_contract_error_begin, &ctx)
	testing.expect(t, fail_err != nil)
	testing.expect_value(t, fail_id, u64(0))
	testing.expect_value(t, ctx.calls, 1)
	testing.expect(t, ctx.consumed_output)
	if te, ok := fail_err.(rpc.Transport_Error); ok {
		testing.expect_value(t, te, rpc.Transport_Error.Http_Failed)
	} else {
		testing.expect(t, false)
	}
	error_destroy(&fail_err, context.allocator)
	testing.expect_value(t, s.phase, Async_Tx_Phase.Sending)
	send_failed := async_tx_on_send_failed(&s, act, rpc.Error(rpc.Transport_Error.Http_Failed))
	testing.expect(t, send_failed != nil)
	error_destroy(&send_failed, context.allocator)
	testing.expect_value(t, s.phase, Async_Tx_Phase.Failed)
}
