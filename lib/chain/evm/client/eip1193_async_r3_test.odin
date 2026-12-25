package client

import "base:runtime"
import "core:mem"
import "core:strings"
import "core:testing"
import rpc "onaz:chain/evm/rpc"
import signer "onaz:chain/evm/signer"
import types "onaz:chain/evm/types"
@(private)
r3_make_client :: proc(t: ^testing.T, ta: runtime.Allocator) -> Client {
	local, lerr := signer.from_hex(ANVIL0_KEY)
	testing.expect_value(t, lerr, signer.Error.None)
	sg: signer.Signer = local
	return client_init(rpc.client_init(rpc.Mock_Transport{}), sg, ta)
}

@(private, require_results)
r3_fill_send_tx :: proc(
	t: ^testing.T,
	h: ^Aw_Host,
	state: ^Async_Wallet_State,
	action_in: Async_Wallet_Action,
) -> (Async_Wallet_Action, bool) {
	act, err := aw_reply_raw(t, h, aw_submit(t, h, action_in), `"0x1"`)
	if err != nil { error_destroy(&err, h.allocator); return {}, false }
	for act.kind == .Send {
		res := ``
		switch act.method {
		case "eth_feeHistory": res = `{"oldestBlock":"0x1","baseFeePerGas":["0x64","0x64"],"gasUsedRatio":[0.5]}`
		case "eth_getTransactionCount": res = `"0x2"`
		case "eth_estimateGas": res = `"0x5208"`
		case "eth_maxPriorityFeePerGas": res = `"0x2"`
		}
		act, err = aw_reply_raw(t, h, aw_submit(t, h, act), res)
		if err != nil { error_destroy(&err, h.allocator); return {}, false }
	}
	return act, act.kind == .Approve
}

@(test)
test_r3_cancel_raw_send_and_table_outcomes :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	ta := mem.tracking_allocator(&track)
	defer aw_expect_clean(t, &track)
	c := r3_make_client(t, ta)
	defer client_destroy(&c)
	perms := origin_permissions_init(ta)
	defer origin_permissions_destroy(&perms)
	testing.expect(t, origin_permissions_grant(&perms, ORIGIN_A, must_addr(ANVIL0_HEX)) == nil)
	caller := Wallet_Caller{origin = ORIGIN_A, permissions = &perms}
	params := `[{"to":"` + ANVIL1_HEX + `","value":"0x1"}]`

	// Cancel a raw send after it was begun but before on_sent: Unknown + hash.
	st: Async_Wallet_State
	defer async_wallet_destroy(&st)
	h: Aw_Host
	testing.expect(t, aw_host_init(&h, &c, &st, ta))
	defer aw_host_destroy(&h)
	act, err := async_wallet_start(&c, &st, caller, "eth_sendTransaction", params, ta)
	testing.expect(t, err == nil)
	ok: bool
	act, ok = r3_fill_send_tx(t, &h, &st, act)
	testing.expect(t, ok)
	act, err = async_wallet_approve(&c, &st, act.approval_token, true)
	testing.expect(t, err == nil)
	testing.expect_value(t, act.kind, Async_Wallet_Action_Kind.Send)
	testing.expect_value(t, act.method, "eth_chainId")
	act, err = aw_reply_raw(t, &h, aw_submit(t, &h, act), `"0x1"`)
	testing.expect(t, err == nil)
	testing.expect_value(t, act.kind, Async_Wallet_Action_Kind.Send)
	testing.expect_value(t, act.method, "eth_sendRawTransaction")
	id, raw_body, berr := async_wallet_begin(&c, &st, act, &h.session, ta)
	if len(raw_body) > 0 { delete(raw_body, ta) }
	testing.expect(t, berr == nil)
	cat, cerr := async_wallet_cancel(&st)
	testing.expect(t, cerr == nil)
	testing.expect_value(t, cat.kind, Async_Wallet_Action_Kind.Unknown)
	testing.expect(t, cat.tx_hash != (types.Hash{}))
	testing.expect_value(t, cat.request_id, id)

	// Table fail_all with too-small outcomes leaves the other request active.
	table: Async_Wallet_Request_Table
	outcomes: [2]Async_Wallet_Request_Outcome
	testing.expect(t, async_wallet_table_init(&table, 2, ta) == nil)
	defer _ = async_wallet_table_destroy(&table, outcomes[:])
	params2 := `["0x68656c6c6f","` + ANVIL0_HEX + `"]`
	pid, pact, perr := async_wallet_table_begin(&c, &table, caller, "personal_sign", params2, ta)
	testing.expect(t, perr == nil && pact.kind == .Approve)
	rid, ract, rerr := async_wallet_table_begin(&c, &table, caller, "personal_sign", params2, ta)
	testing.expect(t, rerr == nil && ract.kind == .Approve)
	one := async_wallet_table_fail_all(&table, outcomes[:1])
	testing.expect(t, one == 1)
	testing.expect(t, outcomes[0].id == pid || outcomes[0].id == rid)
	one = async_wallet_table_fail_all(&table, outcomes[:1])
	testing.expect(t, one == 1)
	testing.expect(t, outcomes[0].id == pid || outcomes[0].id == rid)
}

@(private)
R3_Fail_Alloc_State :: struct {
	backing:   runtime.Allocator,
	fail_next: bool,
	min_size:  int,
	exact:     int,
	skip:      int,
}

@(private)
r3_fail_alloc_proc :: proc(data: rawptr, mode: runtime.Allocator_Mode, size, alignment: int, old_memory: rawptr, old_size: int, loc := #caller_location) -> ([]u8, runtime.Allocator_Error) {
	st := (^R3_Fail_Alloc_State)(data)
	switch mode {
	case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
		matches := size == st.exact if st.exact > 0 else size >= st.min_size
		if st.fail_next && matches {
			if st.skip > 0 {
				st.skip -= 1
			} else {
				st.fail_next = false
				return nil, .Out_Of_Memory
			}
		}
		return st.backing.procedure(st.backing.data, mode, size, alignment, old_memory, old_size, loc)
	case .Free, .Free_All, .Query_Features, .Query_Info:
		return st.backing.procedure(st.backing.data, mode, size, alignment, old_memory, old_size, loc)
	}
	return nil, .Mode_Not_Implemented
}

@(private)
r3_fail_allocator :: proc(st: ^R3_Fail_Alloc_State) -> runtime.Allocator {
	return runtime.Allocator{procedure = r3_fail_alloc_proc, data = st}
}

@(test)
test_r3_raw_error_ownership_and_never_begun_failure :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	ta := mem.tracking_allocator(&track)
	defer aw_expect_clean(t, &track)
	c := r3_make_client(t, ta)
	defer client_destroy(&c)
	perms := origin_permissions_init(ta)
	defer origin_permissions_destroy(&perms)
	testing.expect(t, origin_permissions_grant(&perms, ORIGIN_A, must_addr(ANVIL0_HEX)) == nil)
	caller := Wallet_Caller{origin = ORIGIN_A, permissions = &perms}
	params := `[{"to":"` + ANVIL1_HEX + `","value":"0x1"}]`

	// on_send_failed before begin: normal failure, not Unknown.
	st: Async_Wallet_State
	defer async_wallet_destroy(&st)
	h: Aw_Host
	testing.expect(t, aw_host_init(&h, &c, &st, ta))
	defer aw_host_destroy(&h)
	act, err := async_wallet_start(&c, &st, caller, "eth_sendTransaction", params, ta)
	testing.expect(t, err == nil)
	ok: bool
	act, ok = r3_fill_send_tx(t, &h, &st, act)
	testing.expect(t, ok)
	act, err = async_wallet_approve(&c, &st, act.approval_token, true)
	testing.expect(t, err == nil)
	act, err = aw_reply_raw(t, &h, aw_submit(t, &h, act), `"0x1"`)
	testing.expect(t, err == nil)
	testing.expect_value(t, act.method, "eth_sendRawTransaction")
	act, err = async_wallet_on_send_failed(&c, &st, act, rpc.Rpc_Error{code = -32000, message = "begin failed"})
	testing.expect(t, err != nil && act.kind == .None)
	{
		e := err
		error_destroy(&e, ta)
	}
	// Fresh state: raw send begun, then on_send_failed -> Unknown + owned error.
	st2: Async_Wallet_State
	defer async_wallet_destroy(&st2)
	h2: Aw_Host
	testing.expect(t, aw_host_init(&h2, &c, &st2, ta))
	defer aw_host_destroy(&h2)
	act, err = async_wallet_start(&c, &st2, caller, "eth_sendTransaction", params, ta)
	testing.expect(t, err == nil)
	act, ok = r3_fill_send_tx(t, &h2, &st2, act)
	testing.expect(t, ok)
	act, err = async_wallet_approve(&c, &st2, act.approval_token, true)
	testing.expect(t, err == nil)
	act, err = aw_reply_raw(t, &h2, aw_submit(t, &h2, act), `"0x1"`)
	testing.expect(t, err == nil)
	raw_act := act
	r3_id, raw_body2, berr := async_wallet_begin(&c, &st2, raw_act, &h2.session, ta)
	if len(raw_body2) > 0 { delete(raw_body2, ta) }
	testing.expect(t, berr == nil)
	uact, uerr := async_wallet_on_send_failed(&c, &st2, raw_act, rpc.Rpc_Error{code = -32000, message = "send failed"})
	testing.expect(t, uerr != nil && uact.kind == .Unknown && uact.tx_hash != (types.Hash{}))
	testing.expect_value(t, uact.request_id, r3_id)
	{
		e := uerr
		error_destroy(&e, ta)
	}
}

@(test)
test_r3_passthrough_no_leak_and_precedence :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	ta := mem.tracking_allocator(&track)
	defer aw_expect_clean(t, &track)
	c := r3_make_client(t, ta)
	defer client_destroy(&c)
	perms := origin_permissions_init(ta)
	defer origin_permissions_destroy(&perms)
	caller := Wallet_Caller{origin = ORIGIN_A, permissions = &perms}
	// No grant: invalid message/tx/typed payloads must still fail 4100 before parse.
	c.allow_eth_sign = true
	_, e1 := wallet_handle_request_from(&c, caller, "personal_sign", `["0xzz","` + ANVIL0_HEX + `"]`, ta)
	aw_expect_code(t, e1, EIP1193_UNAUTHORIZED)
	_, e2 := wallet_handle_request_from(&c, caller, "eth_sign", `["` + ANVIL0_HEX + `","0xzz"]`, ta)
	aw_expect_code(t, e2, EIP1193_UNAUTHORIZED)
	_, e3 := wallet_handle_request_from(&c, caller, "eth_signTypedData_v4", `["` + ANVIL0_HEX + `","not-json"]`, ta)
	aw_expect_code(t, e3, EIP1193_UNAUTHORIZED)
	_, e4 := wallet_handle_request_from(&c, caller, "eth_sendTransaction", `[{"to":123}]`, ta)
	aw_expect_code(t, e4, EIP1193_UNAUTHORIZED)
	// Malformed params shape fails -32602 before account authorization.
	_, e5 := wallet_handle_request_from(&c, caller, "personal_sign", `not-json`, ta)
	aw_expect_code(t, e5, EIP1193_INVALID_PARAMS)
	_, e6 := wallet_handle_request_from(&c, caller, "eth_sendTransaction", `[]`, ta)
	aw_expect_code(t, e6, EIP1193_INVALID_PARAMS)
	// Async passthrough with params frees the parsed tree.
	st: Async_Wallet_State
	defer async_wallet_destroy(&st)
	h: Aw_Host
	testing.expect(t, aw_host_init(&h, &c, &st, ta))
	defer aw_host_destroy(&h)
	testing.expect(t, origin_permissions_grant(&perms, ORIGIN_A, must_addr(ANVIL0_HEX)) == nil)
	act, err := async_wallet_start(&c, &st, caller, "eth_getBalance", `["` + ANVIL0_HEX + `","latest"]`, ta)
	testing.expect(t, err == nil)
	testing.expect_value(t, act.kind, .Send)
	id := aw_submit(t, &h, act)
	act, err = aw_reply_raw(t, &h, id, `"0x1"`)
	testing.expect(t, err == nil && act.kind == .Done)
	delete(act.result, ta)
}

@(test)
test_r3_table_size_and_fail_outcomes_stay_active :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	ta := mem.tracking_allocator(&track)
	defer aw_expect_clean(t, &track)
	c := r3_make_client(t, ta)
	defer client_destroy(&c)
	perms := origin_permissions_init(ta)
	defer origin_permissions_destroy(&perms)
	testing.expect(t, origin_permissions_grant(&perms, ORIGIN_A, must_addr(ANVIL0_HEX)) == nil)
	caller := Wallet_Caller{origin = ORIGIN_A, permissions = &perms}
	table: Async_Wallet_Request_Table
	outcomes: [4]Async_Wallet_Request_Outcome
	base_live := track.current_memory_allocated
	testing.expect(t, async_wallet_table_init(&table, 16, ta) == nil)
	testing.expect(t, track.current_memory_allocated - base_live <= i64(512))
	defer _ = async_wallet_table_destroy(&table, outcomes[:])
	params := `["0x68656c6c6f","` + ANVIL0_HEX + `"]`
	id1, a1, e1 := async_wallet_table_begin(&c, &table, caller, "personal_sign", params, ta)
	testing.expect(t, e1 == nil && a1.kind == .Approve)
	id2, a2, e2 := async_wallet_table_begin(&c, &table, caller, "personal_sign", params, ta)
	testing.expect(t, e2 == nil && a2.kind == .Approve)
	offset := len(track.bad_free_array)
	_ = offset
	// Wrong token must not release slots.
	_, werr := async_wallet_table_approve(&c, &table, id1, a1.approval_token + 100, true)
	testing.expect(t, werr != nil)
	{
		e := werr
		error_destroy(&e, ta)
	}
	_, ok1 := async_wallet_table_approval_view(&table, id1, a1.approval_token)
	testing.expect(t, ok1)
	// Too-small outcomes abort one and leave the other active.
	n := async_wallet_table_fail_all(&table, outcomes[:1])
	testing.expect(t, n == 1)
	n = async_wallet_table_fail_all(&table, outcomes[:1])
	testing.expect(t, n == 1)
	_ = id2
	// Approve wrong token in table then correct still works (separate fresh).
	id3, a3, e3 := async_wallet_table_begin(&c, &table, caller, "personal_sign", params, ta)
	testing.expect(t, e3 == nil && a3.kind == .Approve)
	_, werr2 := async_wallet_table_approve(&c, &table, id3, a3.approval_token + 7, true)
	testing.expect(t, werr2 != nil)
	{
		e := werr2
		error_destroy(&e, ta)
	}
	done, derr := async_wallet_table_approve(&c, &table, id3, a3.approval_token, true)
	testing.expect(t, derr == nil && done.kind == .Done)
	if done.kind == .Done { delete(done.result, ta) }
}

@(test)
test_r3_epoch_rejects_stale_reply_without_cache_update :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	ta := mem.tracking_allocator(&track)
	defer aw_expect_clean(t, &track)
	c := r3_make_client(t, ta)
	defer client_destroy(&c)
	perms := origin_permissions_init(ta)
	defer origin_permissions_destroy(&perms)
	testing.expect(t, origin_permissions_grant(&perms, ORIGIN_A, must_addr(ANVIL0_HEX)) == nil)
	caller := Wallet_Caller{origin = ORIGIN_A, permissions = &perms}
	st: Async_Wallet_State
	defer async_wallet_destroy(&st)
	h: Aw_Host
	testing.expect(t, aw_host_init(&h, &c, &st, ta))
	defer aw_host_destroy(&h)
	act, err := async_wallet_start(&c, &st, caller, "eth_blockNumber", "[]", ta)
	testing.expect(t, err == nil && act.kind == .Send)
	id := aw_submit(t, &h, act)
	c.chain_id = u64(0x89)
	c.chain_epoch += 1
	act, err = aw_reply_raw(t, &h, id, `"0x10"`)
	testing.expect(t, err != nil && error_code(err) == EIP1193_INVALID_PARAMS && act.kind == .None)
	{
		e := err
		error_destroy(&e, ta)
	}
	cached, has := c.chain_id.?
	testing.expect(t, has && cached == 0x89)
}
@(test)
test_r3_table_raw_send_outcomes_and_destroy :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	ta := mem.tracking_allocator(&track)
	defer aw_expect_clean(t, &track)
	c := r3_make_client(t, ta)
	defer client_destroy(&c)
	perms := origin_permissions_init(ta)
	defer origin_permissions_destroy(&perms)
	testing.expect(t, origin_permissions_grant(&perms, ORIGIN_A, must_addr(ANVIL0_HEX)) == nil)
	caller := Wallet_Caller{origin = ORIGIN_A, permissions = &perms}
	params := `[{"to":"` + ANVIL1_HEX + `","value":"0x1"}]`

	table: Async_Wallet_Request_Table
	outcomes: [2]Async_Wallet_Request_Outcome
	testing.expect(t, async_wallet_table_init(&table, 2, ta) == nil)
	defer _ = async_wallet_table_destroy(&table, outcomes[:])
	id, act, err := async_wallet_table_begin(&c, &table, caller, "eth_sendTransaction", params, ta)
	testing.expect(t, err == nil)
	slot := table.handles[0].slot
	h: Aw_Host
	testing.expect(t, aw_host_init(&h, &c, &slot.state, ta))
	defer aw_host_destroy(&h)
	ok: bool
	act, ok = r3_fill_send_tx(t, &h, &slot.state, act)
	testing.expect(t, ok)
	act, err = async_wallet_table_approve(&c, &table, id, act.approval_token, true)
	testing.expect(t, err == nil)
	act, err = aw_reply_raw(t, &h, aw_submit(t, &h, act), `"0x1"`)
	testing.expect(t, err == nil)
	rid, body, berr := async_wallet_table_begin_rpc(&c, &table, id, act, &h.session, ta)
	if len(body) > 0 { delete(body, ta) }
	testing.expect(t, berr == nil)
	testing.expect(t, async_wallet_table_on_sent(&table, id, act, rid) == nil)
	pid, pact, perr := async_wallet_table_begin(&c, &table, caller, "personal_sign", `["0x68656c6c6f","` + ANVIL0_HEX + `"]`, ta)
	testing.expect(t, perr == nil && pact.kind == .Approve)
	// Too-small outcomes still reports one request per call.
	n := async_wallet_table_fail_all(&table, outcomes[:1])
	testing.expect(t, n == 1)
	testing.expect_value(t, outcomes[0].id, id)
	testing.expect_value(t, outcomes[0].kind, Async_Wallet_Request_Outcome_Kind.Unknown)
	testing.expect(t, outcomes[0].tx_hash != (types.Hash{}))
	testing.expect_value(t, outcomes[0].request_id, rid)
	n = async_wallet_table_fail_all(&table, outcomes[:1])
	testing.expect(t, n == 1)
	testing.expect_value(t, outcomes[0].id, pid)
	testing.expect_value(t, outcomes[0].kind, Async_Wallet_Request_Outcome_Kind.Cancelled)

	// Table destroy with an active raw send reports Unknown with hash.
	id2, act2, err2 := async_wallet_table_begin(&c, &table, caller, "eth_sendTransaction", params, ta)
	testing.expect(t, err2 == nil)
	slot2 := table.handles[0].slot
	h2: Aw_Host
	testing.expect(t, aw_host_init(&h2, &c, &slot2.state, ta))
	defer aw_host_destroy(&h2)
	act2, ok = r3_fill_send_tx(t, &h2, &slot2.state, act2)
	testing.expect(t, ok)
	act2, err2 = async_wallet_table_approve(&c, &table, id2, act2.approval_token, true)
	testing.expect(t, err2 == nil)
	act2, err2 = aw_reply_raw(t, &h2, aw_submit(t, &h2, act2), `"0x1"`)
	testing.expect(t, err2 == nil)
	rid2, body2, berr2 := async_wallet_table_begin_rpc(&c, &table, id2, act2, &h2.session, ta)
	if len(body2) > 0 { delete(body2, ta) }
	testing.expect(t, berr2 == nil)
	testing.expect(t, async_wallet_table_on_sent(&table, id2, act2, rid2) == nil)
	n = async_wallet_table_destroy(&table, outcomes[:2])
	testing.expect(t, n == 1)
	testing.expect_value(t, outcomes[0].id, id2)
	testing.expect_value(t, outcomes[0].kind, Async_Wallet_Request_Outcome_Kind.Unknown)
	testing.expect(t, outcomes[0].tx_hash != (types.Hash{}))
	testing.expect_value(t, outcomes[0].request_id, rid2)
	testing.expect_value(t, len(table.handles), 0)
}

@(test)
test_r3_submitted_format_oom_reports_unknown_hash :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	ta := mem.tracking_allocator(&track)
	defer aw_expect_clean(t, &track)
	fa_state := R3_Fail_Alloc_State{backing = ta}
	fa := r3_fail_allocator(&fa_state)
	c := r3_make_client(t, ta)
	defer client_destroy(&c)
	perms := origin_permissions_init(ta)
	defer origin_permissions_destroy(&perms)
	testing.expect(t, origin_permissions_grant(&perms, ORIGIN_A, must_addr(ANVIL0_HEX)) == nil)
	caller := Wallet_Caller{origin = ORIGIN_A, permissions = &perms}
	params := `[{"to":"` + ANVIL1_HEX + `","value":"0x1"}]`
	st: Async_Wallet_State
	defer async_wallet_destroy(&st)
	h: Aw_Host
	testing.expect(t, aw_host_init(&h, &c, &st, ta))
	defer aw_host_destroy(&h)
	act, err := async_wallet_start(&c, &st, caller, "eth_sendTransaction", params, fa)
	testing.expect(t, err == nil)
	ok: bool
	act, ok = r3_fill_send_tx(t, &h, &st, act)
	testing.expect(t, ok)
	act, err = async_wallet_approve(&c, &st, act.approval_token, true)
	testing.expect(t, err == nil)
	act, err = aw_reply_raw(t, &h, aw_submit(t, &h, act), `"0x1"`)
	testing.expect(t, err == nil)
	rid, rbody, berr := async_wallet_begin(&c, &st, act, &h.session, ta)
	if len(rbody) > 0 { delete(rbody, ta) }
	testing.expect(t, berr == nil)
	testing.expect(t, async_wallet_on_sent(&st, act, rid) == nil)
	hash_json := `"0x` + `abababababababababababababababababababababababababababababababab` + `"`
	// Fail the clone allocation (second allocation) in format_hash_json.
	fa_state.exact = 68
	fa_state.skip = 1
	fa_state.fail_next = true
	resp_act, resp_err := aw_reply_raw(t, &h, rid, hash_json)
	if resp_err != nil {
		e := resp_err
		error_destroy(&e, ta)
	}
	testing.expect(t, resp_err == nil)
	testing.expect_value(t, resp_act.kind, Async_Wallet_Action_Kind.Unknown)
	testing.expect(t, resp_act.tx_hash != (types.Hash{}))
}

@(test)
test_r3_switch_old_epoch_loses :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	ta := mem.tracking_allocator(&track)
	defer aw_expect_clean(t, &track)
	c := r3_make_client(t, ta)
	defer client_destroy(&c)
	c.switch_chain_enabled = true
	client_set_switch_chain_provider(&c, nil, r3_any_chain_provider)
	perms := origin_permissions_init(ta)
	defer origin_permissions_destroy(&perms)
	testing.expect(t, origin_permissions_grant(&perms, ORIGIN_A, must_addr(ANVIL0_HEX)) == nil)
	caller := Wallet_Caller{origin = ORIGIN_A, permissions = &perms}
	st1: Async_Wallet_State
	st2: Async_Wallet_State
	defer async_wallet_destroy(&st1)
	defer async_wallet_destroy(&st2)
	h1: Aw_Host
	h2: Aw_Host
	testing.expect(t, aw_host_init(&h1, &c, &st1, ta))
	testing.expect(t, aw_host_init(&h2, &c, &st2, ta))
	defer aw_host_destroy(&h1)
	defer aw_host_destroy(&h2)
	a1, e1 := async_wallet_start(&c, &st1, caller, "wallet_switchEthereumChain", `[{"chainId":"0x89"}]`, ta)
	testing.expect(t, e1 == nil && a1.kind == .Approve)
	a1, e1 = async_wallet_approve(&c, &st1, a1.approval_token, true)
	testing.expect(t, e1 == nil && a1.kind == .Send)
	id1 := aw_submit(t, &h1, a1)
	// Newer switch starts while older is in flight.
	a2, e2 := async_wallet_start(&c, &st2, caller, "wallet_switchEthereumChain", `[{"chainId":"0x1"}]`, ta)
	testing.expect(t, e2 == nil && a2.kind == .Approve)
	a2, e2 = async_wallet_approve(&c, &st2, a2.approval_token, true)
	testing.expect(t, e2 == nil && a2.kind == .Send)
	id2 := aw_submit(t, &h2, a2)
	// Newer completes first: epoch raised; older reply is stale and loses.
	a2, e2 = aw_reply_raw(t, &h2, id2, `"0x1"`)
	testing.expect(t, e2 == nil && a2.kind == .Done)
	if a2.kind == .Done { delete(a2.result, ta) }
	expect_switch_cache(t, &c, u64(1))
	epoch_before := c.chain_epoch
	a1, e1 = aw_reply_raw(t, &h1, id1, `"0x89"`)
	testing.expect(t, e1 != nil && error_code(e1) == EIP1193_INVALID_PARAMS)
	{
		e := e1
		error_destroy(&e, ta)
	}
	testing.expect(t, a1.kind == .None)
	expect_switch_cache(t, &c, u64(1))
	testing.expect_value(t, c.chain_epoch, epoch_before)
}

@(private)
r3_any_chain_provider :: proc(user: rawptr, chain_id: u64) -> (rpc.Client, bool) {
	_ = user
	if chain_id == 1 || chain_id == 0x89 {
		return rpc.Client{}, true
	}
	return {}, false
}

@(private)
fuzz_provider :: proc(user: rawptr, chain_id: u64) -> (rpc.Client, bool) {
	e := (^Fuzz_Env)(user)
	e.switch_calls += 1
	if chain_id == 1 || chain_id == 0x89 {
		return rpc.Client{}, true
	}
	return {}, false
}
@(private)
fuzz_noop_approval :: proc(user: rawptr, req: Approval_Request) -> bool { return false }

@(private)
fuzz_expect :: proc(e: ^Fuzz_Env, cond: bool, loc := #caller_location) {
	if !cond {
		if e.fail_line == 0 {
			e.fail_line = int(loc.line)
			e.fail_step = e.steps
		}
		e.steps = -1
	}
}
@(private)
fuzz_typed_params :: proc(allocator: runtime.Allocator) -> string {
	no_chain := `{"types":{"EIP712Domain":[{"name":"name","type":"string"}],"Mail":[{"name":"contents","type":"string"}]},"primaryType":"Mail","domain":{"name":"T"},"message":{"contents":"hi"}}`
	b := strings.builder_make(allocator)
	strings.write_byte(&b, '[')
	rpc.write_json_string(&b, ANVIL0_HEX)
	strings.write_byte(&b, ',')
	rpc.write_json_string(&b, no_chain)
	strings.write_byte(&b, ']')
	return strings.to_string(b)
}
