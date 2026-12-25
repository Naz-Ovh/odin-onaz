package client

import "core:mem"
import "core:testing"
import rpc "onaz:chain/evm/rpc"
import types "onaz:chain/evm/types"

@(private)
BT_OP_HASH_HEX :: "0x1111111111111111111111111111111111111111111111111111111111111111"
@(private)
BT_ENTRY_HEX :: "0x4337084d9e255ff0702461cf8895ce9e3b5ff108"
@(private)
BT_SENDER_HEX :: "0xf39fd6e51aad88f6f4ce6ab8827279cfffb92266"
@(private)
BT_WRONG_SENDER_HEX :: "0x70997970c51812dc3a010c7d01b50e0d17dc79c8"
@(private)
BT_TX_HEX :: "0x5c504ed432cb51138bcf09aa5e8a410dd4a1e204ef84bfed1be16dfba1b22060"

@(private)
BT_RECEIPT_HEAD :: `{"userOpHash":"` + BT_OP_HASH_HEX +
	`","entryPoint":"` + BT_ENTRY_HEX +
	`","sender":"` + BT_SENDER_HEX +
	`","nonce":"0x2a","actualGasCost":"0x1","actualGasUsed":"0x1","success":`

@(private)
BT_RECEIPT_TAIL :: `,"logs":[],"receipt":{"transactionHash":"` + BT_TX_HEX +
	`","transactionIndex":"0x0","from":"` + BT_SENDER_HEX +
	`","cumulativeGasUsed":"0x1","gasUsed":"0x1","status":"`

@(private)
BT_RECEIPT_END :: `","logs":[]}}`

@(private)
BT_SUCCESS_JSON :: BT_RECEIPT_HEAD + `true` + BT_RECEIPT_TAIL + `0x0` + BT_RECEIPT_END
@(private)
BT_REVERTED_JSON :: BT_RECEIPT_HEAD + `false` + BT_RECEIPT_TAIL + `0x1` + BT_RECEIPT_END

@(private)
BT_NULL_1 :: `{"jsonrpc":"2.0","id":1,"result":null}`
@(private)
BT_NULL_2 :: `{"jsonrpc":"2.0","id":2,"result":null}`
@(private)
BT_SUCCESS_1 :: `{"jsonrpc":"2.0","id":1,"result":` + BT_SUCCESS_JSON + `}`
@(private)
BT_REVERTED_1 :: `{"jsonrpc":"2.0","id":1,"result":` + BT_REVERTED_JSON + `}`
@(private)
BT_RPC_ERROR_1 :: `{"jsonrpc":"2.0","id":1,"error":{"code":-32000,"message":"bundler boom","data":"0xdead"}}`

@(private, require_results)
bt_hash :: proc(hex: string) -> types.Hash {
	h, err := rpc.parse_data_hash(hex)
	if err != nil {
		panic("bad test hash")
	}
	return h
}

@(private, require_results)
bt_addr :: proc(hex: string) -> types.Address {
	a, err := rpc.parse_data_address(hex)
	if err != nil {
		panic("bad test address")
	}
	return a
}

@(private, require_results)
bt_config :: proc(max_polls: u64) -> Bundler_Tracker_Config {
	return Bundler_Tracker_Config{
		user_op_hash     = bt_hash(BT_OP_HASH_HEX),
		entry_point      = bt_addr(BT_ENTRY_HEX),
		expected_sender  = bt_addr(BT_SENDER_HEX),
		expected_nonce   = types.u256_from_u64(0x2a),
		poll_interval_ms = 100,
		deadline_ms      = 1000,
		max_polls        = max_polls,
	}
}

@(private)
bt_track_clean :: proc(t: ^testing.T, track: ^mem.Tracking_Allocator) {
	testing.expect_value(t, track.current_memory_allocated, i64(0))
	testing.expect_value(t, len(track.allocation_map), 0)
	testing.expect_value(t, len(track.bad_free_array), 0)
}

@(test)
test_bundler_tracker_zero_and_schedule :: proc(t: ^testing.T) {
	tr: Bundler_Tracker
	testing.expect_value(t, tracker_step(nil, 0).kind, Bundler_Tracker_Action_Kind.None)
	testing.expect_value(t, tracker_step(&tr, 0).kind, Bundler_Tracker_Action_Kind.None)
	act, ok := tracker_complete_poll(nil, nil, 0, "", 0)
	testing.expect(t, !ok && act.kind == .None)
	testing.expect(t, !tracker_cancel(&tr, nil))
	tracker_init(nil, bt_config(3))
	tracker_destroy(nil)

	tracker_init(&tr, bt_config(3))
	testing.expect_value(t, tr.state, Bundler_Tracker_State.Idle)
	act = tracker_step(&tr, 0)
	testing.expect_value(t, act.kind, Bundler_Tracker_Action_Kind.Send_Poll)
	testing.expect_value(t, tr.state, Bundler_Tracker_State.Pending)
	s, serr := rpc.async_session_init(2)
	testing.expect(t, serr == nil)
	defer rpc.async_session_destroy(&s)

	id, body, berr := tracker_begin_poll(&tr, &s)
	testing.expect(t, berr == nil && id == 1 && len(body) > 0)
	delete(body)
	id2, body2, berr2 := tracker_begin_poll(&tr, &s)
	testing.expect(t, id2 == 0 && body2 == nil && berr2 != nil)
	rpc.error_destroy(&berr2)
	testing.expect_value(t, rpc.async_session_len(&s), 1)

	act = tracker_step(&tr, 10)
	testing.expect_value(t, act.kind, Bundler_Tracker_Action_Kind.Wait_Until)
	testing.expect_value(t, act.next_ms, u64(1000))
	act, ok = tracker_complete_poll(&tr, &s, 99, BT_NULL_1, 10)
	testing.expect(t, !ok)
	testing.expect_value(t, tr.state, Bundler_Tracker_State.Pending)
	testing.expect_value(t, rpc.async_session_len(&s), 1)

	act, ok = tracker_complete_poll(&tr, &s, id, BT_NULL_1, 10)
	testing.expect(t, ok)
	testing.expect_value(t, act.kind, Bundler_Tracker_Action_Kind.Wait_Until)
	testing.expect_value(t, act.next_ms, u64(110))
	testing.expect_value(t, tr.outstanding_id, u64(0))
	testing.expect_value(t, tracker_step(&tr, 50).next_ms, u64(110))
	testing.expect_value(t, tracker_step(&tr, 40).next_ms, u64(110))

	act = tracker_step(&tr, 110)
	testing.expect_value(t, act.kind, Bundler_Tracker_Action_Kind.Send_Poll)
	id, body, berr = tracker_begin_poll(&tr, &s)
	testing.expect(t, berr == nil && id == 2)
	delete(body)
	act, ok = tracker_complete_poll(&tr, &s, id, BT_NULL_2, 110)
	testing.expect(t, ok && act.kind == .Wait_Until && act.next_ms == 210)
	tracker_destroy(&tr)
}

@(test)
test_bundler_tracker_bounds_and_timeout :: proc(t: ^testing.T) {
	tr: Bundler_Tracker
	tracker_init(&tr, bt_config(2))
	s, serr := rpc.async_session_init(2)
	testing.expect(t, serr == nil)
	defer rpc.async_session_destroy(&s)
	testing.expect(t, tracker_step(&tr, 0).kind == .Send_Poll)
	id, body, berr := tracker_begin_poll(&tr, &s)
	testing.expect(t, berr == nil && id == 1)
	delete(body)
	act, ok := tracker_complete_poll(&tr, &s, id, BT_NULL_1, 0)
	testing.expect(t, ok && act.kind == .Wait_Until)
	testing.expect(t, tracker_step(&tr, 100).kind == .Send_Poll)
	id, body, berr = tracker_begin_poll(&tr, &s)
	testing.expect(t, berr == nil && id == 2)
	delete(body)
	act, ok = tracker_complete_poll(&tr, &s, id, BT_NULL_2, 100)
	testing.expect(t, ok && act.kind == .None)
	testing.expect_value(t, tr.state, Bundler_Tracker_State.Timed_Out)
	testing.expect_value(t, tracker_step(&tr, 150).kind, Bundler_Tracker_Action_Kind.None)
	tracker_destroy(&tr)

	tr2: Bundler_Tracker
	cfg := bt_config(5)
	cfg.deadline_ms = 300
	tracker_init(&tr2, cfg)
	s2, serr2 := rpc.async_session_init(2)
	testing.expect(t, serr2 == nil)
	defer rpc.async_session_destroy(&s2)
	testing.expect(t, tracker_step(&tr2, 0).kind == .Send_Poll)
	id, body, berr = tracker_begin_poll(&tr2, &s2)
	testing.expect(t, berr == nil && id == 1)
	delete(body)
	testing.expect(t, tracker_step(&tr2, 299).next_ms == 300)
	testing.expect(t, tracker_step(&tr2, 300).kind == .None)
	testing.expect_value(t, tr2.state, Bundler_Tracker_State.Timed_Out)
	act, ok = tracker_complete_poll(&tr2, &s2, id, BT_NULL_1, 300)
	testing.expect(t, !ok && rpc.async_session_len(&s2) == 0)
	tracker_destroy(&tr2)

	tr3: Bundler_Tracker
	tracker_init(&tr3, bt_config(5))
	s3, serr3 := rpc.async_session_init(2)
	testing.expect(t, serr3 == nil)
	defer rpc.async_session_destroy(&s3)
	testing.expect(t, tracker_step(&tr3, 0).kind == .Send_Poll)
	id, body, berr = tracker_begin_poll(&tr3, &s3)
	testing.expect(t, berr == nil && id == 1)
	delete(body)
	act, ok = tracker_complete_poll(&tr3, &s3, id, BT_NULL_1, 1000)
	testing.expect(t, ok && act.kind == .None)
	testing.expect_value(t, tr3.state, Bundler_Tracker_State.Timed_Out)
	tracker_destroy(&tr3)

	tr4: Bundler_Tracker
	tracker_init(&tr4, bt_config(0))
	testing.expect(t, tracker_step(&tr4, 0).kind == .None)
	testing.expect_value(t, tr4.state, Bundler_Tracker_State.Timed_Out)
	tracker_destroy(&tr4)
}

@(test)
test_bundler_tracker_success_and_reverted :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	ta := mem.tracking_allocator(&track)

	tr: Bundler_Tracker
	tracker_init(&tr, bt_config(3))
	s, serr := rpc.async_session_init(2, ta)
	testing.expect(t, serr == nil)
	testing.expect(t, tracker_step(&tr, 0).kind == .Send_Poll)
	id, body, berr := tracker_begin_poll(&tr, &s, ta)
	testing.expect(t, berr == nil && id == 1)
	delete(body, ta)
	act, ok := tracker_complete_poll(&tr, &s, id, BT_SUCCESS_1, 10, ta)
	testing.expect(t, ok && act.kind == .None)
	testing.expect_value(t, tr.state, Bundler_Tracker_State.Included_Success)
	testing.expect_value(t, rpc.async_session_len(&s), 0)
	rpc.async_session_destroy(&s)
	tracker_destroy(&tr, ta)

	tr2: Bundler_Tracker
	tracker_init(&tr2, bt_config(3))
	s2, serr2 := rpc.async_session_init(2, ta)
	testing.expect(t, serr2 == nil)
	testing.expect(t, tracker_step(&tr2, 0).kind == .Send_Poll)
	id, body, berr = tracker_begin_poll(&tr2, &s2, ta)
	testing.expect(t, berr == nil && id == 1)
	delete(body, ta)
	act, ok = tracker_complete_poll(&tr2, &s2, id, BT_REVERTED_1, 10, ta)
	testing.expect(t, ok && act.kind == .None)
	testing.expect_value(t, tr2.state, Bundler_Tracker_State.Included_Reverted)
	act, ok = tracker_complete_poll(&tr2, &s2, id, BT_REVERTED_1, 20, ta)
	testing.expect(t, !ok && act.kind == .None)
	testing.expect_value(t, tracker_step(&tr2, 30).kind, Bundler_Tracker_Action_Kind.None)
	rpc.async_session_destroy(&s2)
	tracker_destroy(&tr2, ta)
	bt_track_clean(t, &track)
}

@(test)
test_bundler_tracker_failed_identity_and_rpc_error :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	ta := mem.tracking_allocator(&track)

	tr: Bundler_Tracker
	cfg := bt_config(3)
	cfg.expected_sender = bt_addr(BT_WRONG_SENDER_HEX)
	tracker_init(&tr, cfg)
	s, serr := rpc.async_session_init(2, ta)
	testing.expect(t, serr == nil)
	testing.expect(t, tracker_step(&tr, 0).kind == .Send_Poll)
	id, body, berr := tracker_begin_poll(&tr, &s, ta)
	testing.expect(t, berr == nil && id == 1)
	delete(body, ta)
	act, ok := tracker_complete_poll(&tr, &s, id, BT_SUCCESS_1, 10, ta)
	testing.expect(t, ok && act.kind == .None)
	testing.expect_value(t, tr.state, Bundler_Tracker_State.Failed)
	de, is_decode := tr.err.(rpc.Decode_Error)
	testing.expect(t, is_decode && de == .Wrong_Type)
	testing.expect_value(t, rpc.async_session_len(&s), 0)
	rpc.async_session_destroy(&s)
	tracker_destroy(&tr, ta)

	tr2: Bundler_Tracker
	tracker_init(&tr2, bt_config(3))
	s2, serr2 := rpc.async_session_init(2, ta)
	testing.expect(t, serr2 == nil)
	testing.expect(t, tracker_step(&tr2, 0).kind == .Send_Poll)
	id, body, berr = tracker_begin_poll(&tr2, &s2, ta)
	testing.expect(t, berr == nil && id == 1)
	delete(body, ta)
	act, ok = tracker_complete_poll(&tr2, &s2, id, BT_RPC_ERROR_1, 10, ta)
	testing.expect(t, ok && act.kind == .None)
	testing.expect_value(t, tr2.state, Bundler_Tracker_State.Failed)
	rerr, is_rpc := tr2.err.(rpc.Rpc_Error)
	testing.expect(t, is_rpc && rerr.code == -32000)
	testing.expect(t, rerr.message == "bundler boom" && rerr.data == "0xdead")
	rpc.async_session_destroy(&s2)
	tracker_destroy(&tr2, ta)
	bt_track_clean(t, &track)
}

@(test)
test_bundler_tracker_browser_decode_and_fail :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	ta := mem.tracking_allocator(&track)

	tr: Bundler_Tracker
	tracker_init(&tr, bt_config(3))
	s, serr := rpc.async_session_init(2, ta)
	testing.expect(t, serr == nil)
	testing.expect(t, tracker_step(&tr, 0).kind == .Send_Poll)
	id, body, berr := tracker_begin_poll(&tr, &s, ta)
	testing.expect(t, berr == nil && id == 1)
	delete(body, ta)

	act, ok := tracker_decode_poll(&tr, 99, BT_SUCCESS_JSON, 5, ta)
	testing.expect(t, !ok && act.kind == .None)
	act, ok = tracker_decode_poll(&tr, id, `null`, 5, ta)
	testing.expect(t, ok && act.kind == .Wait_Until && act.next_ms == 105)
	testing.expect_value(t, tr.outstanding_id, u64(0))
	testing.expect(t, rpc.async_cancel(&s, id))
	testing.expect(t, tracker_step(&tr, 105).kind == .Send_Poll)
	id, body, berr = tracker_begin_poll(&tr, &s, ta)
	testing.expect(t, berr == nil && id == 2)
	delete(body, ta)
	act, ok = tracker_decode_poll(&tr, id, BT_REVERTED_JSON, 105, ta)
	testing.expect(t, ok && act.kind == .None)
	testing.expect_value(t, tr.state, Bundler_Tracker_State.Included_Reverted)
	rpc.async_session_destroy(&s)
	tracker_destroy(&tr, ta)

	tr2: Bundler_Tracker
	tracker_init(&tr2, bt_config(3))
	s2, serr2 := rpc.async_session_init(2, ta)
	testing.expect(t, serr2 == nil)
	testing.expect(t, tracker_step(&tr2, 0).kind == .Send_Poll)
	id, body, berr = tracker_begin_poll(&tr2, &s2, ta)
	testing.expect(t, berr == nil && id == 1)
	delete(body, ta)
	borrowed := rpc.Rpc_Error{code = -32001, message = "borrowed", data = "0xbeef"}
	testing.expect(t, tracker_fail_poll(&tr2, id, borrowed, 5, ta))
	testing.expect_value(t, tr2.state, Bundler_Tracker_State.Failed)
	cloned, is_rpc := tr2.err.(rpc.Rpc_Error)
	testing.expect(t, is_rpc && cloned.code == -32001)
	testing.expect(t, cloned.message == "borrowed" && cloned.data == "0xbeef")
	rpc.async_session_destroy(&s2)
	tracker_destroy(&tr2, ta)
	bt_track_clean(t, &track)
}

@(test)
test_bundler_tracker_cancel_and_destroy :: proc(t: ^testing.T) {
	tr: Bundler_Tracker
	tracker_init(&tr, bt_config(3))
	s, serr := rpc.async_session_init(2)
	testing.expect(t, serr == nil)
	testing.expect(t, tracker_step(&tr, 0).kind == .Send_Poll)
	id, body, berr := tracker_begin_poll(&tr, &s)
	testing.expect(t, berr == nil && id == 1)
	delete(body)
	testing.expect(t, tracker_cancel(&tr, &s))
	testing.expect_value(t, tr.state, Bundler_Tracker_State.Cancelled)
	testing.expect_value(t, rpc.async_session_len(&s), 0)
	act, ok := tracker_complete_poll(&tr, &s, id, BT_NULL_1, 10)
	testing.expect(t, !ok && act.kind == .None)
	testing.expect(t, !tracker_cancel(&tr, &s))
	rpc.async_session_destroy(&s)
	tracker_destroy(&tr)
	testing.expect_value(t, tr.state, Bundler_Tracker_State.Idle)
	testing.expect(t, !tr.configured)

	tr2: Bundler_Tracker
	tracker_init(&tr2, bt_config(3))
	testing.expect(t, tracker_cancel(&tr2, nil))
	testing.expect_value(t, tr2.state, Bundler_Tracker_State.Cancelled)
	tracker_destroy(&tr2)
}

@(test)
test_bundler_tracker_prepare_and_on_sent_steps :: proc(t: ^testing.T) {
	tr: Bundler_Tracker
	tracker_init(&tr, bt_config(2))
	req, perr := tracker_prepare_poll(&tr)
	testing.expect(t, perr != nil && req.method == "" && req.user == nil)
	testing.expect_value(t, tr.poll_prepared, false)
	testing.expect(t, tracker_step(&tr, 0).kind == .Send_Poll)

	req, perr = tracker_prepare_poll(&tr)
	testing.expect(t, perr == nil)
	testing.expect_value(t, req.method, rpc.USER_OPERATION_RECEIPT_METHOD)
	testing.expect(t, req.user == rawptr(&tr) && req.build != nil)
	testing.expect_value(t, tr.poll_prepared, true)
	testing.expect_value(t, tr.polls_started, u64(0))
	testing.expect_value(t, tr.outstanding_id, u64(0))

	_, again := tracker_prepare_poll(&tr)
	testing.expect(t, again != nil)
	act := tracker_step(&tr, 10)
	testing.expect(t, act.kind == .Wait_Until && act.next_ms == 1000)
	ok: bool
	act, ok = tracker_decode_poll(&tr, 1, "null", 10)
	testing.expect(t, !ok && act.kind == .None)
	testing.expect(t, !tracker_fail_poll(&tr, 1, rpc.Transport_Error.Custom_Failed, 10))
	testing.expect_value(t, tr.poll_prepared, true)
	testing.expect(t, !tracker_on_sent(&tr, 0))
	testing.expect_value(t, tr.poll_prepared, true)
	testing.expect_value(t, tr.polls_started, u64(0))

	testing.expect(t, tracker_on_sent(&tr, 7))
	testing.expect_value(t, tr.poll_prepared, false)
	testing.expect_value(t, tr.outstanding_id, u64(7))
	testing.expect_value(t, tr.polls_started, u64(1))
	testing.expect_value(t, tr.next_poll_ms, u64(0))
	testing.expect(t, !tracker_on_sent(&tr, 7))
	testing.expect_value(t, tr.polls_started, u64(1))
	_, ready := tracker_prepare_poll(&tr)
	testing.expect(t, ready != nil)
	act, ok = tracker_decode_poll(&tr, 8, "null", 10)
	testing.expect(t, !ok && act.kind == .None)
	testing.expect_value(t, tr.outstanding_id, u64(7))

	act, ok = tracker_decode_poll(&tr, 7, "null", 10)
	testing.expect(t, ok && act.kind == .Wait_Until && act.next_ms == 110)
	testing.expect_value(t, tr.outstanding_id, u64(0))
	_, early := tracker_prepare_poll(&tr)
	testing.expect(t, early != nil)
	testing.expect(t, tracker_step(&tr, 110).kind == .Send_Poll)
	_, ready = tracker_prepare_poll(&tr)
	testing.expect(t, ready == nil && tr.poll_prepared)
	testing.expect(t, tracker_on_send_failed(&tr))
	testing.expect_value(t, tr.poll_prepared, false)
	testing.expect_value(t, tr.polls_started, u64(1))
	testing.expect_value(t, tr.outstanding_id, u64(0))
	testing.expect(t, !tracker_on_send_failed(&tr))

	req, perr = tracker_prepare_poll(&tr)
	testing.expect(t, perr == nil && req.build != nil)
	testing.expect(t, tracker_on_sent(&tr, 9))
	testing.expect_value(t, tr.polls_started, u64(2))
	act, ok = tracker_decode_poll(&tr, 9, "null", 110)
	testing.expect(t, ok && act.kind == .None)
	testing.expect_value(t, tr.state, Bundler_Tracker_State.Timed_Out)
	tracker_destroy(&tr)
}

@(test)
test_bundler_tracker_prepared_cancel_expiry_and_session_retry :: proc(t: ^testing.T) {
	tr: Bundler_Tracker
	cfg := bt_config(3)
	cfg.deadline_ms = 300
	tracker_init(&tr, cfg)
	testing.expect(t, tracker_step(&tr, 0).kind == .Send_Poll)
	_, perr := tracker_prepare_poll(&tr)
	testing.expect(t, perr == nil && tr.poll_prepared)
	testing.expect_value(t, tracker_step(&tr, 299).kind, Bundler_Tracker_Action_Kind.Wait_Until)
	testing.expect_value(t, tracker_step(&tr, 300).kind, Bundler_Tracker_Action_Kind.None)
	testing.expect_value(t, tr.state, Bundler_Tracker_State.Timed_Out)
	testing.expect_value(t, tr.poll_prepared, false)
	testing.expect(t, !tracker_on_sent(&tr, 1))
	testing.expect(t, !tracker_on_send_failed(&tr))
	tracker_destroy(&tr)

	tr2: Bundler_Tracker
	cfg2 := bt_config(3)
	cfg2.deadline_ms = 500
	tracker_init(&tr2, cfg2)
	testing.expect(t, tracker_step(&tr2, 0).kind == .Send_Poll)
	_, perr = tracker_prepare_poll(&tr2)
	testing.expect(t, perr == nil)
	testing.expect(t, tracker_cancel(&tr2, nil))
	testing.expect_value(t, tr2.state, Bundler_Tracker_State.Cancelled)
	testing.expect_value(t, tr2.poll_prepared, false)
	testing.expect(t, !tracker_on_sent(&tr2, 1))
	testing.expect(t, !tracker_on_send_failed(&tr2))
	testing.expect(t, !tracker_cancel(&tr2, nil))
	tracker_destroy(&tr2)

	tr3: Bundler_Tracker
	tracker_init(&tr3, bt_config(3))
	testing.expect(t, tracker_step(&tr3, 0).kind == .Send_Poll)
	_, body, nil_s := tracker_begin_poll(&tr3, nil)
	testing.expect(t, body == nil && nil_s != nil)
	testing.expect_value(t, tr3.poll_prepared, false)
	testing.expect_value(t, tr3.outstanding_id, u64(0))
	testing.expect_value(t, tr3.polls_started, u64(0))
	testing.expect_value(t, tr3.state, Bundler_Tracker_State.Pending)
	testing.expect(t, tracker_step(&tr3, 0).kind == .Send_Poll)
	s, serr := rpc.async_session_init(2)
	testing.expect(t, serr == nil)
	id, req_body, berr := tracker_begin_poll(&tr3, &s)
	testing.expect(t, berr == nil && id == 1)
	want := `{"jsonrpc":"2.0","id":1,"method":"eth_getUserOperationReceipt","params":[` +
		`"` + BT_OP_HASH_HEX + `"]}`
	testing.expect_value(t, string(req_body), want)
	testing.expect_value(t, tr3.polls_started, u64(1))
	testing.expect_value(t, tr3.outstanding_id, u64(1))
	delete(req_body)
	rpc.async_session_destroy(&s)
	tracker_destroy(&tr3)
}

@(test)
test_bundler_tracker_prepare_builder_wire_shape :: proc(t: ^testing.T) {
	tr: Bundler_Tracker
	tracker_init(&tr, bt_config(2))
	testing.expect(t, tracker_step(&tr, 0).kind == .Send_Poll)
	req, perr := tracker_prepare_poll(&tr)
	testing.expect(t, perr == nil && req.build != nil)
	s, serr := rpc.async_session_init(2)
	testing.expect(t, serr == nil)
	id, body, berr := rpc.async_begin_builder(&s, req.method, req.user, req.build)
	testing.expect(t, berr == nil && id == 1)
	want := `{"jsonrpc":"2.0","id":1,"method":"eth_getUserOperationReceipt","params":[` +
		`"` + BT_OP_HASH_HEX + `"]}`
	testing.expect_value(t, string(body), want)
	testing.expect(t, tracker_on_sent(&tr, id))
	testing.expect_value(t, rpc.async_session_len(&s), 1)
	delete(body)
	rpc.async_session_destroy(&s)
	tracker_destroy(&tr)
}
