package client

import "core:fmt"
import "core:mem"
import "core:strings"
import "core:testing"
import rpc "onaz:chain/evm/rpc"
import tx "onaz:chain/evm/tx"
import types "onaz:chain/evm/types"

@(private)
async_test_fallback_probe_error_case :: proc(
	t: ^testing.T,
	h: ^Async_Test_Host,
	c: ^Client,
	s: ^Async_Tx_State,
	base_req: Tx_Request,
) {
	act, err := async_tx_start(c, s, base_req, context.allocator)
	testing.expect(t, err == nil)
	async_test_expect_send(t, act, "eth_maxPriorityFeePerGas")
	id := async_test_submit(t, h, s, act)
	act, err = async_test_reply_error(t, h, c, s, id, -32010, "priority original", "orig-data")
	testing.expect(t, err == nil)
	async_test_expect_send(t, act, "eth_feeHistory")
	id = async_test_submit(t, h, s, act)
	probe_action, probe_err := async_test_reply_error(t, h, c, s, id, -32011, "probe failed", "probe-data")
	testing.expect(t, probe_err != nil)
	testing.expect_value(t, probe_action.kind, Async_Tx_Action_Kind.None)
	testing.expect_value(t, s.phase, Async_Tx_Phase.Failed)
	if rerr, ok := probe_err.(rpc.Rpc_Error); ok {
		testing.expect_value(t, rerr.code, i64(-32010))
		testing.expect_value(t, rerr.message, "priority original")
		testing.expect_value(t, rerr.data, "orig-data")
	} else {
		testing.expect(t, false)
	}
	error_destroy(&probe_err, context.allocator)
}

@(private)
async_test_expect_raw_7702 :: proc(
	t: ^testing.T,
	raw: []u8,
	to: types.Address,
	key: types.Hash,
) {
	decoded, derr := tx.signed_tx_decode(raw, context.allocator)
	testing.expect_value(t, derr, tx.Error.None)
	if derr == .None {
		defer tx.signed_tx_destroy(&decoded, context.allocator)
		if e7702, ok := decoded.tx.(tx.Eip7702_Tx); ok {
			testing.expect_value(t, e7702.chain_id, u64(1))
			testing.expect_value(t, e7702.nonce, u64(9))
			testing.expect_value(t, e7702.gas_limit, u64(0x5208))
			testing.expect_value(t, len(e7702.input), 2)
			testing.expect_value(t, e7702.input[0], u8(0xde))
			testing.expect_value(t, len(e7702.access_list), 1)
			testing.expect_value(t, e7702.access_list[0].address, to)
			testing.expect_value(t, len(e7702.access_list[0].storage_keys), 1)
			testing.expect_value(t, e7702.access_list[0].storage_keys[0], key)
			testing.expect_value(t, len(e7702.authorization_list), 1)
			testing.expect_value(t, e7702.authorization_list[0].auth.nonce, u64(3))
		} else {
			testing.expect(t, false)
		}
	}
	sender, sok := async_test_sender_of_raw(raw)
	testing.expect(t, sok && sender == must_addr(ANVIL0_HEX))
}

@(test)
test_async_tx_borrowed_error_fallback_and_final_error :: proc(t: ^testing.T) {
	h: Async_Test_Host
	testing.expect(t, async_test_host_init(&h))
	defer async_test_host_destroy(&h)
	c := async_test_client()
	defer client_destroy(&c)
	to := must_addr(ANVIL1_HEX)

	base_req := Tx_Request{
		to                       = to,
		value                    = types.u256_from_u64(1),
		nonce                    = u64(1),
		gas_limit                = u64(21000),
		chain_id                 = u64(1),
		max_fee_per_gas          = types.u256_from_u64(200),
		kind                     = tx.Tx_Type.Eip_1559,
	}
	s: Async_Tx_State
	defer async_tx_destroy(&s)
	act, err := async_tx_start(&c, &s, base_req, context.allocator)
	testing.expect(t, err == nil)
	async_test_expect_send(t, act, "eth_maxPriorityFeePerGas")
	id := async_test_submit(t, &h, &s, act)

	act, err = async_test_reply_error(t, &h, &c, &s, id, -32000, "priority gone", "raw")
	testing.expect(t, err == nil)
	testing.expect_value(t, act.kind, Async_Tx_Action_Kind.Send)
	testing.expect_value(t, act.method, "eth_feeHistory")
	id = async_test_submit(t, &h, &s, act)

	act, err = async_test_reply_result(t, &h, &c, &s, id,
		`{"oldestBlock":"0x1","baseFeePerGas":["0x60","0x64"],"gasUsedRatio":[0.67],"reward":[["0x7"]]}`)
	testing.expect(t, err == nil)
	testing.expect_value(t, act.kind, Async_Tx_Action_Kind.Approve)
	view, vok := async_tx_approval_view(&s, act.approval_token)
	testing.expect(t, vok)
	if vok {
		pf, pok := view.max_priority_fee_per_gas.?
		testing.expect(t, pok && types.u256_eq(pf, types.u256_from_u64(7)))
	}

	_, cancel_err := async_tx_cancel(&s)
	testing.expect(t, cancel_err == nil)

	// No reward in the fallback probe: return the borrowed RPC error safely.
	req2 := base_req
	act, err = async_tx_start(&c, &s, req2, context.allocator)
	testing.expect(t, err == nil)
	async_test_expect_send(t, act, "eth_maxPriorityFeePerGas")
	id = async_test_submit(t, &h, &s, act)
	act, err = async_test_reply_error(t, &h, &c, &s, id, -32001, "still gone", "detail")
	testing.expect(t, err == nil)
	async_test_expect_send(t, act, "eth_feeHistory")
	id = async_test_submit(t, &h, &s, act)

	_, fail_err := async_test_reply_result(t, &h, &c, &s, id,
		`{"oldestBlock":"0x1","baseFeePerGas":["0x64","0x64"],"gasUsedRatio":[0.5]}`)
	testing.expect(t, fail_err != nil)
	testing.expect_value(t, s.phase, Async_Tx_Phase.Failed)
	if rerr, ok := fail_err.(rpc.Rpc_Error); ok {
		testing.expect_value(t, rerr.code, i64(-32001))
		testing.expect_value(t, rerr.message, "still gone")
		testing.expect_value(t, rerr.data, "detail")
	} else {
		testing.expect(t, false)
	}
	error_destroy(&fail_err, context.allocator)

	// A fallback probe RPC error keeps the original priority error.
	async_test_fallback_probe_error_case(t, &h, &c, &s, base_req)

	// An earlier fee probe reward avoids the extra probe request.
	req3 := Tx_Request{
		to        = to,
		value     = types.u256_from_u64(1),
		nonce     = u64(1),
		gas_limit = u64(21000),
		chain_id  = u64(1),
	}
	act, err = async_tx_start(&c, &s, req3, context.allocator)
	testing.expect(t, err == nil)
	async_test_expect_send(t, act, "eth_feeHistory")
	id = async_test_submit(t, &h, &s, act)
	act, err = async_test_reply_result(t, &h, &c, &s, id,
		`{"oldestBlock":"0x1","baseFeePerGas":["0x64","0x64"],"gasUsedRatio":[0.5],"reward":[["0x7"]]}`)
	testing.expect(t, err == nil)
	async_test_expect_send(t, act, "eth_maxPriorityFeePerGas")
	id = async_test_submit(t, &h, &s, act)
	act, err = async_test_reply_error(t, &h, &c, &s, id, -32002, "use reward", "")
	testing.expect(t, err == nil)
	testing.expect_value(t, act.kind, Async_Tx_Action_Kind.Approve)
	view, vok = async_tx_approval_view(&s, act.approval_token)
	testing.expect(t, vok)
	if vok {
		mf, mok := view.max_fee_per_gas.?
		pf, pok := view.max_priority_fee_per_gas.?
		testing.expect(t, mok && types.u256_eq(mf, types.u256_from_u64(207)))
		testing.expect(t, pok && types.u256_eq(pf, types.u256_from_u64(7)))
	}
}

@(test)
test_async_tx_signer_and_chain_binding :: proc(t: ^testing.T) {
	h: Async_Test_Host
	testing.expect(t, async_test_host_init(&h))
	defer async_test_host_destroy(&h)
	c := async_test_client()
	defer client_destroy(&c)
	to := must_addr(ANVIL1_HEX)
	s: Async_Tx_State
	defer async_tx_destroy(&s)

	// Signer swapped after approval is rejected before signing/raw send.
	req := async_test_full_req(to)
	act, err := async_tx_start(&c, &s, req, context.allocator)
	testing.expect(t, err == nil)
	act, err = async_tx_approve(&c, &s, act.approval_token, true)
	testing.expect(t, err == nil)
	async_test_expect_send(t, act, "eth_chainId")
	id := async_test_submit(t, &h, &s, act)
	async_test_replace_signer(t, &c, ASYNC_TX_ANVIL1_KEY)

	_, signer_err := async_test_reply_result(t, &h, &c, &s, id, `"0x1"`)
	testing.expect(t, signer_err != nil)
	if e, ok := signer_err.(Eip1193_Error); ok {
		testing.expect_value(t, e.code, EIP1193_UNAUTHORIZED)
	} else {
		testing.expect(t, false)
	}
	error_destroy(&signer_err, context.allocator)
	testing.expect_value(t, s.phase, Async_Tx_Phase.Failed)

	// Signer swapped between fill and approve is rejected at approve.
	req2 := async_test_full_req(to)
	act, err = async_tx_start(&c, &s, req2, context.allocator)
	testing.expect(t, err == nil)
	testing.expect_value(t, act.kind, Async_Tx_Action_Kind.Approve)
	async_test_replace_signer(t, &c, ANVIL0_KEY)
	_, approve_err := async_tx_approve(&c, &s, act.approval_token, true)
	testing.expect(t, approve_err != nil)
	if e, ok := approve_err.(Eip1193_Error); ok {
		testing.expect_value(t, e.code, EIP1193_UNAUTHORIZED)
	} else {
		testing.expect(t, false)
	}
	error_destroy(&approve_err, context.allocator)
	testing.expect_value(t, s.phase, Async_Tx_Phase.Failed)

	// Live chain mismatch after approval fails without sending raw bytes.
	req3 := async_test_full_req(to)
	act, err = async_tx_start(&c, &s, req3, context.allocator)
	testing.expect(t, err == nil)
	act, err = async_tx_approve(&c, &s, act.approval_token, true)
	testing.expect(t, err == nil)
	id = async_test_submit(t, &h, &s, act)
	_, chain_err := async_test_reply_result(t, &h, &c, &s, id, `"0x2"`)
	testing.expect(t, chain_err != nil)
	if e, ok := chain_err.(Eip1193_Error); ok {
		testing.expect_value(t, e.code, EIP1193_INVALID_PARAMS)
		testing.expect_value(t, e.message, "Chain changed")
	} else {
		testing.expect(t, false)
	}
	error_destroy(&chain_err, context.allocator)
	testing.expect_value(t, s.phase, Async_Tx_Phase.Failed)
}

@(test)
test_async_tx_sizes_and_allocation_bounds :: proc(t: ^testing.T) {
	to := must_addr(ANVIL1_HEX)
	fmt.printfln("async_tx sizes: state=%d action=%d reply=%d",
		size_of(Async_Tx_State), size_of(Async_Tx_Action), size_of(Async_Tx_Reply))
	testing.expect(t, size_of(Async_Tx_State) <= 1024)
	testing.expect(t, size_of(Async_Tx_Action) <= 96)

	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	alloc := mem.tracking_allocator(&track)

	c := async_test_client()
	defer client_destroy(&c)
	req := async_test_full_req(to)
	s: Async_Tx_State
	defer async_tx_destroy(&s)
	act, err := async_tx_start(&c, &s, req, alloc)
	testing.expect(t, err == nil)
	testing.expect_value(t, act.kind, Async_Tx_Action_Kind.Approve)
	after_start_live := len(track.allocation_map)
	after_start_total := track.total_allocation_count
	testing.expect_value(t, after_start_live, 1)

	act, err = async_tx_approve(&c, &s, act.approval_token, true)
	testing.expect(t, err == nil)
	async_test_expect_send(t, act, "eth_chainId")
	testing.expect_value(t, len(track.allocation_map), 1)

	// Begin with a scratch host session (not tracked), then report its id.
	// Replies are borrowed result text; state-owned allocations are tracked.
	scratch, scratch_err := rpc.async_session_init(2, context.allocator)
	testing.expect(t, scratch_err == nil)
	defer rpc.async_session_destroy(&scratch)
	id1, req1, berr1 := async_tx_begin(&s, act, &scratch, context.allocator)
	testing.expect(t, berr1 == nil)
	if len(req1) > 0 {
		delete(req1, context.allocator)
	}
	serr := async_tx_on_sent(&s, act, id1)
	testing.expect(t, serr == nil)
	act, err = async_tx_on_reply(&c, &s, Async_Tx_Reply{request_id = id1, result = `"0x1"`})
	testing.expect(t, err == nil)
	async_test_expect_send(t, act, "eth_sendRawTransaction")
	id2, req2, berr2 := async_tx_begin(&s, act, &scratch, context.allocator)
	testing.expect(t, berr2 == nil)
	if len(req2) > 0 {
		delete(req2, context.allocator)
	}
	serr = async_tx_on_sent(&s, act, id2)
	testing.expect(t, serr == nil)
	testing.expect_value(t, len(track.allocation_map), 0)
	live_after_encode := len(track.allocation_map)
	act, err = async_tx_on_reply(&c, &s, Async_Tx_Reply{
		request_id = id2,
		result     = `"` + SEND_TX_HASH + `"`,
	})
	testing.expect(t, err == nil)
	testing.expect_value(t, act.kind, Async_Tx_Action_Kind.Submitted)
	testing.expect_value(t, live_after_encode, 0)
	testing.expect_value(t, len(track.allocation_map), 0)

	// Compare with hand-driven fill_tx for the same fully supplied request.
	track2: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track2, context.allocator)
	defer mem.tracking_allocator_destroy(&track2)
	alloc2 := mem.tracking_allocator(&track2)
	fill_req := async_test_full_req(to)
	filled, ferr := fill_tx(&c, fill_req, alloc2)
	testing.expect(t, ferr == nil)
	if ferr == nil {
		hand_live := len(track2.allocation_map)
		hand_total := track2.total_allocation_count
		fmt.printfln("async_tx allocs: async_start live=%d total=%d hand_fill live=%d total=%d",
			after_start_live, after_start_total, hand_live, hand_total)
		testing.expect_value(t, hand_live, after_start_live)
		testing.expect_value(t, hand_total, after_start_total)
		tx.tx_destroy(&filled, alloc2)
	} else {
		error_destroy(&ferr, context.allocator)
	}
	testing.expect_value(t, len(track2.allocation_map), 0)
}

@(test)
test_async_tx_7702_estimate_isolation_and_submission :: proc(t: ^testing.T) {
	h: Async_Test_Host
	testing.expect(t, async_test_host_init(&h))
	defer async_test_host_destroy(&h)
	c := async_test_client()
	defer client_destroy(&c)
	to := must_addr(ANVIL1_HEX)
	key := must_hash("0x1111111111111111111111111111111111111111111111111111111111111111")
	keys := [1]types.Hash{key}
	access_items := [1]tx.Access_List_Item{{address = to, storage_keys = keys[:]}}
	auth_items := [1]tx.Signed_Authorization{
		{
			auth = tx.Authorization{chain_id = types.u256_from_u64(1), address = to, nonce = 3},
			signature = types.Signature{r = types.u256_from_u64(0xaa), s = types.u256_from_u64(0xbb), y_parity = 1},
		},
	}
	data := [2]u8{0xde, 0xad}
	req := Tx_Request{
		to                       = to,
		value                    = types.u256_from_u64(1),
		data                     = data[:],
		nonce                    = u64(9),
		chain_id                 = u64(1),
		max_fee_per_gas          = types.u256_from_u64(200),
		max_priority_fee_per_gas = types.u256_from_u64(5),
		access_list              = access_items[:],
		authorization_list       = auth_items[:],
	}
	s: Async_Tx_State
	defer async_tx_destroy(&s)
	act, err := async_tx_start(&c, &s, req, context.allocator)
	testing.expect(t, err == nil)
	async_test_expect_send(t, act, "eth_estimateGas")

	// Mutate every caller-owned input after start: the state clone is intact.
	data[0] = 0x00
	keys[0][0] = 0xff
	access_items[0].address = must_addr(ANVIL0_HEX)
	auth_items[0].auth.nonce = 99
	id := async_test_submit(t, &h, &s, act)
	got := string(h.last_json)
	testing.expect(t, strings.contains(got, `"from":"0xf39fd6e51aad88f6f4ce6ab8827279cfffb92266"`))
	testing.expect(t, strings.contains(got, `"to":"0x70997970c51812dc3a010c7d01b50e0d17dc79c8"`))
	testing.expect(t, strings.contains(got, `"data":"0xdead"`))
	testing.expect(t, strings.contains(got, `"nonce":"0x9"`))
	testing.expect(t, strings.contains(got, `"chainId":"0x1"`))
	testing.expect(t, strings.contains(got, `"maxFeePerGas":"0xc8"`))
	testing.expect(t, strings.contains(got, `"maxPriorityFeePerGas":"0x5"`))
	testing.expect(t, strings.contains(got,
		`"accessList":[{"address":"0x70997970c51812dc3a010c7d01b50e0d17dc79c8","storageKeys":["0x1111111111111111111111111111111111111111111111111111111111111111"]}]`))
	testing.expect(t, strings.contains(got,
		`"authorizationList":[{"chainId":"0x1","address":"0x70997970c51812dc3a010c7d01b50e0d17dc79c8","nonce":"0x3","yParity":"0x1","r":"0xaa","s":"0xbb"}]`))

	act, err = async_test_reply_result(t, &h, &c, &s, id, `"0x5208"`)
	testing.expect(t, err == nil)
	testing.expect_value(t, act.kind, Async_Tx_Action_Kind.Approve)
	view, vok := async_tx_approval_view(&s, act.approval_token)
	testing.expect(t, vok)
	if vok {
		kind, kok := view.kind.?
		testing.expect(t, kok && kind == tx.Tx_Type.Eip_7702)
		got_data, dok := view.data.?
		testing.expect(t, dok && len(got_data) == 2 && got_data[0] == 0xde)
		al, aok := view.access_list.?
		testing.expect(t, aok && len(al) == 1 && al[0].address == to)
		testing.expect(t, aok && len(al) == 1 && len(al[0].storage_keys) == 1 && al[0].storage_keys[0] == key)
		au, uok := view.authorization_list.?
		testing.expect(t, uok && len(au) == 1 && au[0].auth.nonce == 3)
	}

	act, err = async_tx_approve(&c, &s, act.approval_token, true)
	testing.expect(t, err == nil)
	async_test_expect_send(t, act, "eth_chainId")
	id = async_test_submit(t, &h, &s, act)
	act, err = async_test_reply_result(t, &h, &c, &s, id, `"0x1"`)
	testing.expect(t, err == nil)
	async_test_expect_send(t, act, "eth_sendRawTransaction")
	id = async_test_submit(t, &h, &s, act)
	raw, rok := extract_raw_tx(h.last_json, context.allocator)
	testing.expect(t, rok)
	if rok {
		defer delete(raw, context.allocator)
		async_test_expect_raw_7702(t, raw, to, key)
	}
	act, err = async_test_reply_result(t, &h, &c, &s, id, `"` + SEND_TX_HASH + `"`)
	testing.expect(t, err == nil)
	testing.expect_value(t, act.kind, Async_Tx_Action_Kind.Submitted)
	testing.expect_value(t, s.phase, Async_Tx_Phase.Done)
}

@(test)
test_async_tx_cancel_duplicate_approve_and_send_failure :: proc(t: ^testing.T) {
	h: Async_Test_Host
	testing.expect(t, async_test_host_init(&h))
	defer async_test_host_destroy(&h)
	c := async_test_client()
	defer client_destroy(&c)
	to := must_addr(ANVIL1_HEX)
	s: Async_Tx_State
	defer async_tx_destroy(&s)
	req := async_test_full_req(to)

	act, err := async_tx_start(&c, &s, req, context.allocator)
	testing.expect(t, err == nil)
	testing.expect_value(t, act.kind, Async_Tx_Action_Kind.Approve)
	first_token := act.approval_token
	_, vok := async_tx_approval_view(&s, first_token)
	testing.expect(t, vok)
	cancelled, cerr := async_tx_cancel(&s)
	testing.expect(t, cerr == nil)
	testing.expect_value(t, cancelled.kind, Async_Tx_Action_Kind.Cancelled)
	testing.expect_value(t, cancelled.request_id, u64(0))
	testing.expect_value(t, s.phase, Async_Tx_Phase.Cancelled)
	_, stale := async_tx_approval_view(&s, first_token)
	testing.expect(t, !stale)
	_, stale_err := async_tx_approve(&c, &s, first_token, true)
	testing.expect(t, stale_err != nil)
	error_destroy(&stale_err, context.allocator)
	repeat, rerr := async_tx_cancel(&s)
	testing.expect(t, rerr == nil)
	testing.expect_value(t, repeat.kind, Async_Tx_Action_Kind.None)

	// Approving twice is rejected; the Sending action cannot be rebuilt after cancel.
	act, err = async_tx_start(&c, &s, req, context.allocator)
	testing.expect(t, err == nil)
	testing.expect_value(t, act.kind, Async_Tx_Action_Kind.Approve)
	testing.expect(t, act.approval_token != first_token)
	act, err = async_tx_approve(&c, &s, act.approval_token, true)
	testing.expect(t, err == nil)
	async_test_expect_send(t, act, "eth_chainId")
	_, dup_err := async_tx_approve(&c, &s, act.approval_token, true)
	testing.expect(t, dup_err != nil)
	error_destroy(&dup_err, context.allocator)
	testing.expect_value(t, s.phase, Async_Tx_Phase.Sending)
	cancelled, cerr = async_tx_cancel(&s)
	testing.expect(t, cerr == nil)
	testing.expect_value(t, cancelled.kind, Async_Tx_Action_Kind.Cancelled)
	testing.expect_value(t, cancelled.request_id, u64(0))
	stale_id, stale_req, stale_begin_err := async_tx_begin(&s, act, &h.session, h.allocator)
	testing.expect(t, stale_begin_err != nil)
	error_destroy(&stale_begin_err, h.allocator)
	testing.expect_value(t, stale_id, u64(0))
	testing.expect_value(t, len(stale_req), 0)
	testing.expect_value(t, rpc.async_session_len(&h.session), 0)

	// A transport failure before any reply is cloned into the returned error.
	act, err = async_tx_start(&c, &s, req, context.allocator)
	testing.expect(t, err == nil)
	act, err = async_tx_approve(&c, &s, act.approval_token, true)
	testing.expect(t, err == nil)
	async_test_expect_send(t, act, "eth_chainId")
	fail_id, fail_req, fail_begin_err := async_tx_begin(&s, act, &h.session, h.allocator)
	testing.expect(t, fail_begin_err == nil)
	if len(fail_req) > 0 {
		delete(fail_req, h.allocator)
	}
	borrowed: rpc.Error = rpc.Rpc_Error{code = -32000, message = "submit failed", data = "transport"}
	send_err := async_tx_on_send_failed(&s, act, borrowed)
	testing.expect(t, rpc.async_cancel(&h.session, fail_id))
	testing.expect(t, send_err != nil)
	testing.expect_value(t, s.phase, Async_Tx_Phase.Failed)
	if rerr2, ok := send_err.(rpc.Rpc_Error); ok {
		testing.expect_value(t, rerr2.code, i64(-32000))
		testing.expect_value(t, rerr2.message, "submit failed")
		testing.expect_value(t, rerr2.data, "transport")
	} else {
		testing.expect(t, false)
	}
	error_destroy(&send_err, context.allocator)
	remainder, rem_err := async_tx_cancel(&s)
	testing.expect(t, rem_err == nil)
	testing.expect_value(t, remainder.kind, Async_Tx_Action_Kind.None)
}

@(test)
test_async_tx_2930_access_list_approval_cancel :: proc(t: ^testing.T) {
	c := async_test_client()
	defer client_destroy(&c)
	to := must_addr(ANVIL1_HEX)
	key := must_hash("0x2222222222222222222222222222222222222222222222222222222222222222")
	keys := [1]types.Hash{key}
	items := [1]tx.Access_List_Item{{address = to, storage_keys = keys[:]}}
	req := Tx_Request{
		to          = to,
		value       = types.u256_from_u64(1),
		nonce       = u64(2),
		gas_limit   = u64(21000),
		chain_id    = u64(1),
		gas_price   = types.u256_from_u64(5),
		access_list = items[:],
		kind        = tx.Tx_Type.Eip_2930,
	}
	s: Async_Tx_State
	defer async_tx_destroy(&s)
	act, err := async_tx_start(&c, &s, req, context.allocator)
	testing.expect(t, err == nil)
	testing.expect_value(t, act.kind, Async_Tx_Action_Kind.Approve)
	view, vok := async_tx_approval_view(&s, act.approval_token)
	testing.expect(t, vok)
	if vok {
		kind, kok := view.kind.?
		testing.expect(t, kok && kind == tx.Tx_Type.Eip_2930)
		gp, gok := view.gas_price.?
		testing.expect(t, gok && types.u256_eq(gp, types.u256_from_u64(5)))
		al, aok := view.access_list.?
		testing.expect(t, aok && len(al) == 1 && al[0].address == to)
		testing.expect(t, aok && len(al) == 1 && len(al[0].storage_keys) == 1 && al[0].storage_keys[0] == key)
	}
	cancelled, cerr := async_tx_cancel(&s)
	testing.expect(t, cerr == nil)
	testing.expect_value(t, cancelled.kind, Async_Tx_Action_Kind.Cancelled)
}
