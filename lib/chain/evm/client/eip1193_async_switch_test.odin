package client

import "core:mem"
import "core:strings"
import "core:testing"
import rpc "onaz:chain/evm/rpc"
import signer "onaz:chain/evm/signer"
import types "onaz:chain/evm/types"

@(private, require_results)
aw_fill_to_approve :: proc(t: ^testing.T, h: ^Aw_Host, state: ^Async_Wallet_State, start: Async_Wallet_Action) -> (Async_Wallet_Action, bool) {
	act, err := aw_reply_raw(t, h, aw_submit(t, h, start), `"0x1"`)
	if err != nil { error_destroy(&err, h.allocator); return {}, false }
	for act.kind == .Send {
		result := ``
		switch act.method {
		case "eth_feeHistory": result = `{"oldestBlock":"0x1","baseFeePerGas":["0x64","0x64"],"gasUsedRatio":[0.5]}`
		case "eth_getTransactionCount": result = `"0x2"`
		case "eth_estimateGas": result = `"0x5208"`
		case "eth_maxPriorityFeePerGas": result = `"0x2"`
		case: testing.expect(t, false)
		}
		id := aw_submit(t, h, act)
		act, err = aw_reply_raw(t, h, id, result)
		if err != nil { error_destroy(&err, h.allocator); return {}, false }
	}
	return act, act.kind == .Approve
}

@(test)
test_async_wallet_switch_chain_and_passthrough :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	ta := mem.tracking_allocator(&track)
	defer aw_expect_clean(t, &track)
	c := make_switch_client(t, false)
	defer client_destroy(&c)
	c.switch_chain_enabled = true
	perms := origin_permissions_init(ta)
	defer origin_permissions_destroy(&perms)
	caller := Wallet_Caller{origin = ORIGIN_A, permissions = &perms}
	sw := Switch_State{known = true, result89 = true}
	client_set_switch_chain_provider(&c, &sw, switch_candidate_provider)
	st: Async_Wallet_State
	defer async_wallet_destroy(&st)
	h: Aw_Host
	testing.expect(t, aw_host_init(&h, &c, &st, ta))
	defer aw_host_destroy(&h)

	act, err := async_wallet_start(&c, &st, caller, "wallet_switchEthereumChain", `[{"chainId":"0x89"}]`, ta)
	testing.expect(t, err == nil)
	testing.expect_value(t, act.kind, Async_Wallet_Action_Kind.Approve)
	act, err = async_wallet_approve(&c, &st, act.approval_token, true)
	testing.expect(t, err == nil)
	testing.expect_value(t, act.kind, Async_Wallet_Action_Kind.Send)
	testing.expect_value(t, act.method, "eth_chainId")
	testing.expect(t, act.target != &c.rpc)
	id := aw_submit(t, &h, act)
	act, err = aw_reply_raw(t, &h, id, `"0x89"`)
	testing.expect(t, err == nil)
	testing.expect_value(t, act.kind, Async_Wallet_Action_Kind.Done)
	testing.expect_value(t, act.result, "null")
	delete(act.result, ta)
	expect_switch_cache(t, &c, u64(0x89))

	// Passthrough safe read and blocked method.
	act, err = async_wallet_start(&c, &st, caller, "eth_blockNumber", "[]", ta)
	testing.expect(t, err == nil)
	testing.expect_value(t, act.kind, Async_Wallet_Action_Kind.Send)
	id = aw_submit(t, &h, act)
	testing.expect(t, strings.contains(string(h.last_body), `"method":"eth_blockNumber"`))
	act, err = aw_reply_raw(t, &h, id, `"0x10"`)
	testing.expect(t, err == nil)
	testing.expect_value(t, act.kind, Async_Wallet_Action_Kind.Done)
	testing.expect_value(t, act.result, `"0x10"`)
	delete(act.result, ta)

	_, derr := async_wallet_start(&c, &st, caller, "eth_sendRawTransaction", `["0x00"]`, ta)
	aw_expect_code(t, derr, EIP1193_UNSUPPORTED_METHOD)
}

@(test)
test_async_wallet_table_bound_fail_and_stale_ids :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	ta := mem.tracking_allocator(&track)
	defer aw_expect_clean(t, &track)
	local, _ := signer.from_hex(ANVIL0_KEY)
	sg: signer.Signer = local
	c := client_init(rpc.client_init(rpc.Mock_Transport{}), sg, ta)
	defer client_destroy(&c)
	perms := origin_permissions_init(ta)
	defer origin_permissions_destroy(&perms)
	caller_a := Wallet_Caller{origin = ORIGIN_A, permissions = &perms}
	caller_b := Wallet_Caller{origin = ORIGIN_B, permissions = &perms}
	table: Async_Wallet_Request_Table
	outcomes: [4]Async_Wallet_Request_Outcome
	testing.expect(t, async_wallet_table_init(&table, 2, ta) == nil)
	defer {
		_ = async_wallet_table_destroy(&table, outcomes[:])
	}
	params := aw_personal_params()

	// Pending sign requests need no grant yet? personal_sign needs grant; grant both.
	testing.expect(t, origin_permissions_grant(&perms, ORIGIN_A, must_addr(ANVIL0_HEX)) == nil)
	testing.expect(t, origin_permissions_grant(&perms, ORIGIN_B, must_addr(ANVIL0_HEX)) == nil)
	id_a, act_a, err := async_wallet_table_begin(&c, &table, caller_a, "personal_sign", params, ta)
	testing.expect(t, err == nil)
	testing.expect_value(t, act_a.kind, Async_Wallet_Action_Kind.Approve)
	id_b, act_b, err2 := async_wallet_table_begin(&c, &table, caller_b, "personal_sign", params, ta)
	testing.expect(t, err2 == nil)
	testing.expect_value(t, act_b.kind, Async_Wallet_Action_Kind.Approve)
	_ = act_b
	_, _, full_err := async_wallet_table_begin(&c, &table, caller_a, "personal_sign", params, ta)
	aw_expect_code(t, full_err, EIP1193_INTERNAL_ERROR)

	// Fail one origin in one call.
	count := async_wallet_table_fail_origin(&table, ORIGIN_A, outcomes[:])
	testing.expect_value(t, count, 1)
	testing.expect_value(t, outcomes[0].id, id_a)
	testing.expect_value(t, outcomes[0].kind, Async_Wallet_Request_Outcome_Kind.Cancelled)

	// Slot A can be reused; old id A must not resolve to the new request.
	id_a2, act_a2, err3 := async_wallet_table_begin(&c, &table, caller_a, "personal_sign", params, ta)
	testing.expect(t, err3 == nil)
	testing.expect_value(t, act_a2.kind, Async_Wallet_Action_Kind.Approve)
	testing.expect(t, id_a2 != id_a)
	_, stale_ok := async_wallet_table_approval_view(&table, id_a, 1)
	testing.expect(t, !stale_ok)

	count = async_wallet_table_fail_all(&table, outcomes[:])
	testing.expect(t, count == 2)
	_ = id_b
	_ = act_a
}

@(test)
test_async_wallet_exact_approval_post_approval_and_single_check :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	ta := mem.tracking_allocator(&track)
	defer aw_expect_clean(t, &track)
	c := post_approval_client(t, rpc.Mock_Transport{})
	c.allocator = ta
	defer client_destroy(&c)
	perms := origin_permissions_init(ta)
	defer origin_permissions_destroy(&perms)
	caller := Wallet_Caller{origin = ORIGIN_A, permissions = &perms}
	testing.expect(t, origin_permissions_grant(&perms, ORIGIN_A, must_addr(ANVIL0_HEX)) == nil)
	st: Async_Wallet_State
	defer async_wallet_destroy(&st)
	params := aw_personal_params()
	act, err := async_wallet_start(&c, &st, caller, "personal_sign", params, ta)
	testing.expect(t, err == nil)
	// Swap signer before approval -> verify_approval_account rejects.
	replacement, rerr := signer.from_hex(ANVIL1_KEY)
	testing.expect_value(t, rerr, signer.Error.None)
	if old, ok := &c.signer.?; ok {
		signer.signer_destroy(old)
	}
	c.signer = replacement
	act, err = async_wallet_approve(&c, &st, act.approval_token, true)
	aw_expect_code(t, err, EIP1193_UNAUTHORIZED)
	testing.expect_value(t, act.kind, Async_Wallet_Action_Kind.None)
}

@(test)
test_async_wallet_tx_recovery_gate_prepare_arm_and_submitted :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	ta := mem.tracking_allocator(&track)
	defer aw_expect_clean(t, &track)
	local, _ := signer.from_hex(ANVIL0_KEY)
	sg: signer.Signer = local
	c := client_init(rpc.client_init(rpc.Mock_Transport{}), sg, ta)
	defer client_destroy(&c)
	perms := origin_permissions_init(ta)
	defer origin_permissions_destroy(&perms)
	caller := Wallet_Caller{origin = ORIGIN_A, permissions = &perms}
	testing.expect(t, origin_permissions_grant(&perms, ORIGIN_A, must_addr(ANVIL0_HEX)) == nil)
	origin_buf: [ASYNC_TX_ATTEMPT_MAX_ORIGIN]u8
	record_buf: [ASYNC_TX_ATTEMPT_MAX_BYTES]u8
	scratch := Async_Tx_Recovery_Scratch{origin = origin_buf[:], record = record_buf[:]}
	rec: Async_Tx_Recovery_State
	defer async_tx_recovery_destroy(&rec)
	state: Async_Wallet_State
	defer async_wallet_destroy(&state)
	h: Aw_Host
	testing.expect(t, aw_host_init(&h, &c, &state, ta))
	defer aw_host_destroy(&h)

	params := `[{"to":"` + ANVIL1_HEX + `","value":"0x1"}]`
	act, err := async_wallet_start_recovery(&c, &state, caller, "eth_sendTransaction", params, &rec, scratch, ta)
	testing.expect(t, err == nil)
	id := aw_submit(t, &h, act)
	act, err = aw_reply_raw(t, &h, id, `"0x1"`)
	testing.expect(t, err == nil)
	for act.kind == .Send {
		id = aw_submit(t, &h, act)
		result := ``
		switch act.method {
		case "eth_feeHistory": result = `{"oldestBlock":"0x1","baseFeePerGas":["0x64","0x64"],"gasUsedRatio":[0.5]}`
		case "eth_getTransactionCount": result = `"0x2"`
		case "eth_estimateGas": result = `"0x5208"`
		case "eth_maxPriorityFeePerGas": result = `"0x2"`
		}
		act, err = aw_reply_raw(t, &h, id, result)
		testing.expect(t, err == nil)
	}
	testing.expect_value(t, act.kind, Async_Wallet_Action_Kind.Approve)
	act, err = async_wallet_approve(&c, &state, act.approval_token, true)
	testing.expect(t, err == nil)
	testing.expect_value(t, act.kind, Async_Wallet_Action_Kind.Send)
	testing.expect_value(t, act.method, "eth_chainId")
	id = aw_submit(t, &h, act)
	act, err = aw_reply_raw(t, &h, id, `"0x1"`)
	testing.expect(t, err == nil)
	testing.expect_value(t, act.kind, Async_Wallet_Action_Kind.Prepare)
	testing.expect(t, act.prepare_generation != 0)
	prepared_hash := act.attempt.hash
	testing.expect(t, prepared_hash != (types.Hash{}))
	rec_len := ASYNC_TX_ATTEMPT_FIXED_BYTES + len(ORIGIN_A)
	testing.expect(t, rec_len <= len(scratch.record))
	record := scratch.record[:rec_len]
	save := Async_Tx_Recovery_Save{
		prepare_generation = act.prepare_generation,
		storage_session    = 9,
		op_id              = 1,
		next_revision      = 1,
	}
	testing.expect(t, async_wallet_recovery_register_save(&c, &state, save) == nil)
	commit := Async_Tx_Recovery_Commit{
		prepare_generation = act.prepare_generation,
		storage_session    = 9,
		op_id              = 1,
		revision           = 1,
		record             = record,
	}
	act, err = async_wallet_recovery_arm(&c, &state, commit)
	testing.expect(t, err == nil)
	testing.expect_value(t, act.kind, Async_Wallet_Action_Kind.Send)
	testing.expect_value(t, act.method, "eth_sendRawTransaction")
	id = aw_submit(t, &h, act)
	// Reply matching the prepared hash returns Done with that hash.
	hash_json, hf_err := format_hash_json(prepared_hash, ta)
	testing.expect(t, hf_err == nil)
	act, err = aw_reply_raw(t, &h, id, hash_json)
	testing.expect(t, err == nil)
	testing.expect_value(t, act.kind, Async_Wallet_Action_Kind.Done)
	testing.expect_value(t, act.result, hash_json)
	delete(act.result, ta)
	delete(hash_json, ta)
}

@(test)
test_async_wallet_send_transaction_and_raw_lost_unknown :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	ta := mem.tracking_allocator(&track)
	defer aw_expect_clean(t, &track)
	local, _ := signer.from_hex(ANVIL0_KEY)
	sg: signer.Signer = local
	c := client_init(rpc.client_init(rpc.Mock_Transport{}), sg, ta)
	defer client_destroy(&c)
	perms := origin_permissions_init(ta)
	defer origin_permissions_destroy(&perms)
	caller := Wallet_Caller{origin = ORIGIN_A, permissions = &perms}
	testing.expect(t, origin_permissions_grant(&perms, ORIGIN_A, must_addr(ANVIL0_HEX)) == nil)
	st: Async_Wallet_State
	defer async_wallet_destroy(&st)
	h: Aw_Host
	testing.expect(t, aw_host_init(&h, &c, &st, ta))
	defer aw_host_destroy(&h)
	params := `[{"to":"` + ANVIL1_HEX + `","value":"0x1"}]`

	// Fill and cancel at approval.
	act, err := async_wallet_start(&c, &st, caller, "eth_sendTransaction", params, ta)
	testing.expect(t, err == nil)
	ok: bool
	act, ok = aw_fill_to_approve(t, &h, &st, act)
	testing.expect(t, ok)
	view, vok := async_wallet_approval_view(&st, act.approval_token)
	testing.expect(t, vok && view.method == "eth_sendTransaction" && view.filled_tx != nil)
	if f, fok := view.filled_tx.?; fok {
		fc, fcok := filled_tx_chain_id(f)
		testing.expect(t, fcok && fc == u64(1))
	}
	act, err = async_wallet_cancel(&st)
	testing.expect(t, err == nil && act.kind == .Cancelled)

	// Full flow then lose the raw send reply -> Unknown with hash.
	act, err = async_wallet_start(&c, &st, caller, "eth_sendTransaction", params, ta)
	testing.expect(t, err == nil)
	act, ok = aw_fill_to_approve(t, &h, &st, act)
	testing.expect(t, ok)
	act, err = async_wallet_approve(&c, &st, act.approval_token, true)
	testing.expect(t, err == nil && act.kind == .Send && act.method == "eth_chainId")
	act, err = aw_reply_raw(t, &h, aw_submit(t, &h, act), `"0x1"`)
	testing.expect(t, err == nil && act.kind == .Send && act.method == "eth_sendRawTransaction")
	id := aw_submit(t, &h, act)
	act, err = aw_reply_err(t, &h, id, -32000, "lost")
	testing.expect(t, err != nil && error_code(err) == -32000)
	{
		e := err
		error_destroy(&e, ta)
	}
	testing.expect(t, act.kind == .Unknown && act.tx_hash != (types.Hash{}))
}
