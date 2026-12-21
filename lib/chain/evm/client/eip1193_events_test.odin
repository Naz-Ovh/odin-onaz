package client

import "core:mem"
import "core:testing"
import rpc "onaz:chain/evm/rpc"

@(private)
EVENT_ORIGIN_A :: "https://events-a.example"

@(private)
EVENT_ORIGIN_B :: "https://events-b.example"

@(private)
Event_Switch_State :: struct {
	known:    bool,
	result89: bool,
}

@(private)
EVENT_SWITCH_CHAIN1_ENTRIES: [1]rpc.Mock_Entry = {
	{method = "eth_chainId", params = "", response = `{"jsonrpc":"2.0","id":1,"result":"0x1"}`},
}

@(private)
EVENT_SWITCH_CHAIN89_ENTRIES: [1]rpc.Mock_Entry = {
	{method = "eth_chainId", params = "", response = `{"jsonrpc":"2.0","id":1,"result":"0x89"}`},
}

EVENT_SWITCH_MOCK_CHAIN1: rpc.Mock_Transport = {entries = EVENT_SWITCH_CHAIN1_ENTRIES[:]}

EVENT_SWITCH_MOCK_CHAIN89: rpc.Mock_Transport = {entries = EVENT_SWITCH_CHAIN89_ENTRIES[:]}

@(private, require_results)
event_switch_provider :: proc(user: rawptr, chain_id: u64) -> (rpc.Client, bool) {
	st := cast(^Event_Switch_State)user
	_ = chain_id
	if !st.known {
		return {}, false
	}
	if st.result89 {
		return rpc.client_init(EVENT_SWITCH_MOCK_CHAIN89), true
	}
	return rpc.client_init(EVENT_SWITCH_MOCK_CHAIN1), true
}

@(test)
test_wallet_events_subscribe_and_connection :: proc(t: ^testing.T) {
	_, e_empty := wallet_events_subscribe("")
	testing.expect(t, is_client_error(e_empty, .Invalid_Params))
	error_destroy(&e_empty, context.allocator)
	_, e_null := wallet_events_subscribe("null")
	testing.expect(t, is_client_error(e_null, .Invalid_Params))
	error_destroy(&e_null, context.allocator)
	_, e_space := wallet_events_subscribe(" " + EVENT_ORIGIN_A)
	testing.expect(t, is_client_error(e_space, .Invalid_Params))
	error_destroy(&e_space, context.allocator)

	sub, serr := wallet_events_subscribe(EVENT_ORIGIN_A)
	testing.expect(t, serr == nil)
	c := make_origin_client(t, rpc.Mock_Transport{}, ANVIL0_KEY)
	defer client_destroy(&c)

	// No committed or matching verified chain: connection is rejected with
	// no event and no state mutation.
	ev, sent, err := wallet_events_connect(&sub, &c, 0x1)
	testing.expect(t, !sent && ev.origin == "" && is_client_error(err, .Invalid_Params))
	error_destroy(&err, context.allocator)
	c.chain_id = u64(1)
	ev, sent, err = wallet_events_connect(&sub, &c, 0x2)
	testing.expect(t, !sent && ev.origin == "" && is_client_error(err, .Invalid_Params))
	error_destroy(&err, context.allocator)
	ev, sent, err = wallet_events_connect(&sub, &c, 0)
	testing.expect(t, !sent && ev.origin == "" && is_client_error(err, .Invalid_Params))
	error_destroy(&err, context.allocator)
	ev, sent, err = wallet_events_connect(nil, &c, 1)
	testing.expect(t, !sent && ev.origin == "" && is_client_error(err, .Invalid_Params))
	error_destroy(&err, context.allocator)
	ev, sent, err = wallet_events_connect(&sub, nil, 1)
	testing.expect(t, !sent && ev.origin == "" && is_client_error(err, .Null_Client))
	error_destroy(&err, context.allocator)

	// Disconnected subscription rejects account/chain sync.
	_, asent, aerr := wallet_events_sync_accounts(&sub, &c, nil)
	testing.expect(t, !asent && is_client_error(aerr, .Invalid_Params))
	error_destroy(&aerr, context.allocator)
	_, csent, cerr := wallet_events_sync_chain(&sub, &c, 1)
	testing.expect(t, !csent && is_client_error(cerr, .Invalid_Params))
	error_destroy(&cerr, context.allocator)

	ev, sent, err = wallet_events_connect(&sub, &c, 1)
	testing.expect(t, err == nil && sent)
	testing.expect_value(t, ev.kind, Wallet_Event_Kind.Connect)
	testing.expect_value(t, ev.origin, EVENT_ORIGIN_A)
	got_chain, has_chain := ev.chain_id.?
	testing.expect(t, has_chain && got_chain == 1)
	_, has_account := ev.account.?
	testing.expect(t, !has_account)

	// Duplicate connect is deduplicated; mismatch still rejects after connect.
	ev, sent, err = wallet_events_connect(&sub, &c, 1)
	testing.expect(t, err == nil && !sent && ev.origin == "")
	ev, sent, err = wallet_events_connect(&sub, &c, 2)
	testing.expect(t, !sent && is_client_error(err, .Invalid_Params))
	error_destroy(&err, context.allocator)

	// Disconnect is emitted once and clears cached state; operations require
	// a fresh connection and reconnect emits a fresh Connect.
	ev, sent, err = wallet_events_disconnect(&sub)
	testing.expect(t, err == nil && sent)
	testing.expect_value(t, ev.kind, Wallet_Event_Kind.Disconnect)
	testing.expect_value(t, ev.origin, EVENT_ORIGIN_A)
	_, has_chain = ev.chain_id.?
	testing.expect(t, !has_chain)
	ev, sent, err = wallet_events_disconnect(&sub)
	testing.expect(t, err == nil && !sent && ev.origin == "")
	_, sent, err = wallet_events_sync_accounts(&sub, &c, nil)
	testing.expect(t, !sent && is_client_error(err, .Invalid_Params))
	error_destroy(&err, context.allocator)
	ev, sent, err = wallet_events_connect(&sub, &c, 1)
	testing.expect(t, err == nil && sent && ev.kind == .Connect)
	_, sent, err = wallet_events_disconnect(nil)
	testing.expect(t, !sent && is_client_error(err, .Invalid_Params))
	error_destroy(&err, context.allocator)
}

@(test)
test_wallet_events_accounts_grant_revoke_and_origins :: proc(t: ^testing.T) {
	c := make_origin_client(t, rpc.Mock_Transport{}, ANVIL0_KEY)
	defer client_destroy(&c)
	c.chain_id = u64(1)
	perms := origin_permissions_init()
	defer origin_permissions_destroy(&perms)
	addr0 := must_addr(ANVIL0_HEX)
	addr1 := must_addr(ANVIL1_HEX)

	sub_a, aerr := wallet_events_subscribe(EVENT_ORIGIN_A)
	testing.expect(t, aerr == nil)
	sub_b, berr := wallet_events_subscribe(EVENT_ORIGIN_B)
	testing.expect(t, berr == nil)
	_, _, e1 := wallet_events_connect(&sub_a, &c, 1)
	testing.expect(t, e1 == nil)
	_, _, e2 := wallet_events_connect(&sub_b, &c, 1)
	testing.expect(t, e2 == nil)

	// No grant: no account event, and no provider input can create one.
	ev, sent, err := wallet_events_sync_accounts(&sub_a, &c, &perms)
	testing.expect(t, err == nil && !sent && ev.origin == "")
	_, granted := origin_permissions_lookup(&perms, EVENT_ORIGIN_A)
	testing.expect(t, !granted)

	// Initial visible account for the granted exact origin.
	testing.expect(t, origin_permissions_grant(&perms, EVENT_ORIGIN_A, addr0) == nil)
	ev, sent, err = wallet_events_sync_accounts(&sub_a, &c, &perms)
	testing.expect(t, err == nil && sent)
	testing.expect_value(t, ev.kind, Wallet_Event_Kind.Accounts_Changed)
	testing.expect_value(t, ev.origin, EVENT_ORIGIN_A)
	got_account, has_account := ev.account.?
	testing.expect(t, has_account && got_account == addr0)
	_, has_chain := ev.chain_id.?
	testing.expect(t, !has_chain)
	_, sent, err = wallet_events_sync_accounts(&sub_a, &c, &perms)
	testing.expect(t, err == nil && !sent)
	ev, sent, err = wallet_events_sync_accounts(&sub_b, &c, &perms)
	testing.expect(t, err == nil && !sent && ev.origin == "")
	_, granted = origin_permissions_lookup(&perms, EVENT_ORIGIN_B)
	testing.expect(t, !granted)

	// Revocation emits the empty account list once and clears the cache.
	testing.expect(t, origin_permissions_revoke(&perms, EVENT_ORIGIN_A))
	ev, sent, err = wallet_events_sync_accounts(&sub_a, &c, &perms)
	testing.expect(t, err == nil && sent)
	testing.expect_value(t, ev.kind, Wallet_Event_Kind.Accounts_Changed)
	_, has_account = ev.account.?
	testing.expect(t, !has_account)
	ev, sent, err = wallet_events_sync_accounts(&sub_a, &c, &perms)
	testing.expect(t, err == nil && !sent && ev.origin == "")

	// A grant for another origin or a mismatched account is never exposed;
	// a previously visible origin gets one empty event when its grant drifts.
	testing.expect(t, origin_permissions_grant(&perms, EVENT_ORIGIN_A, addr0) == nil)
	ev, sent, err = wallet_events_sync_accounts(&sub_a, &c, &perms)
	testing.expect(t, err == nil && sent)
	got_account, has_account = ev.account.?
	testing.expect(t, has_account && got_account == addr0)
	testing.expect(t, origin_permissions_grant(&perms, EVENT_ORIGIN_B, addr1) == nil)
	ev, sent, err = wallet_events_sync_accounts(&sub_b, &c, &perms)
	testing.expect(t, err == nil && !sent)
	ev, sent, err = wallet_events_sync_accounts(&sub_a, &c, &perms)
	testing.expect(t, err == nil && !sent)
	testing.expect(t, origin_permissions_grant(&perms, EVENT_ORIGIN_A, addr1) == nil)
	ev, sent, err = wallet_events_sync_accounts(&sub_a, &c, &perms)
	testing.expect(t, err == nil && sent)
	_, has_account = ev.account.?
	testing.expect(t, !has_account)
	testing.expect(t, origin_permissions_grant(&perms, EVENT_ORIGIN_B, addr0) == nil)
	ev, sent, err = wallet_events_sync_accounts(&sub_b, &c, &perms)
	testing.expect(t, err == nil && sent)
	got_account, has_account = ev.account.?
	testing.expect(t, has_account && got_account == addr0)
	ev, sent, err = wallet_events_sync_accounts(&sub_a, &c, &perms)
	testing.expect(t, err == nil && !sent)

	_, sent, err = wallet_events_sync_accounts(&sub_a, nil, &perms)
	testing.expect(t, !sent && is_client_error(err, .Null_Client))
	error_destroy(&err, context.allocator)
	_, sent, err = wallet_events_sync_accounts(&sub_a, &c, nil)
	testing.expect(t, !sent && is_client_error(err, .Invalid_Params))
	error_destroy(&err, context.allocator)
}

@(test)
test_wallet_events_signer_rotation :: proc(t: ^testing.T) {
	perms := origin_permissions_init()
	defer origin_permissions_destroy(&perms)
	addr0 := must_addr(ANVIL0_HEX)
	addr1 := must_addr(ANVIL1_HEX)
	c := make_origin_client(t, rpc.Mock_Transport{}, ANVIL0_KEY)
	defer client_destroy(&c)
	c.chain_id = u64(1)
	c2 := make_origin_client(t, rpc.Mock_Transport{}, ANVIL1_KEY)
	defer client_destroy(&c2)
	c2.chain_id = u64(1)
	sub_rot, rerr := wallet_events_subscribe(EVENT_ORIGIN_A)
	testing.expect(t, rerr == nil)
	_, _, cerr := wallet_events_connect(&sub_rot, &c2, 1)
	testing.expect(t, cerr == nil)
	testing.expect(t, origin_permissions_grant(&perms, EVENT_ORIGIN_A, addr0) == nil)
	ev, sent, err := wallet_events_sync_accounts(&sub_rot, &c2, &perms)
	testing.expect(t, err == nil && !sent)
	ev, sent, err = wallet_events_sync_accounts(&sub_rot, &c, &perms)
	testing.expect(t, err == nil && sent && ev.account == addr0)
	ev, sent, err = wallet_events_sync_accounts(&sub_rot, &c2, &perms)
	testing.expect(t, err == nil && sent && ev.kind == .Accounts_Changed && ev.account == nil)
	ev, sent, err = wallet_events_sync_accounts(&sub_rot, &c2, &perms)
	testing.expect(t, err == nil && !sent)
	testing.expect(t, origin_permissions_grant(&perms, EVENT_ORIGIN_A, addr1) == nil)
	ev, sent, err = wallet_events_sync_accounts(&sub_rot, &c2, &perms)
	testing.expect(t, err == nil && sent)
	got_account, has_account := ev.account.?
	testing.expect(t, has_account && got_account == addr1)
}

@(test)
test_wallet_events_verified_switch_and_chain_dedup :: proc(t: ^testing.T) {
	c := make_origin_client(t, EVENT_SWITCH_MOCK_CHAIN1, ANVIL0_KEY)
	defer client_destroy(&c)
	c.chain_id = u64(1)
	c.switch_chain_enabled = true
	approval := Origin_Approval_State{approve = true}
	client_set_approval_hook(&c, &approval, origin_approval_hook)
	sw := Event_Switch_State{known = true, result89 = true}
	client_set_switch_chain_provider(&c, &sw, event_switch_provider)

	sub, serr := wallet_events_subscribe(EVENT_ORIGIN_A)
	testing.expect(t, serr == nil)
	ev, sent, err := wallet_events_connect(&sub, &c, 1)
	testing.expect(t, err == nil && sent && ev.kind == .Connect)
	ev, sent, err = wallet_events_sync_chain(&sub, &c, 1)
	testing.expect(t, err == nil && !sent && ev.origin == "")
	ev, sent, err = wallet_events_sync_chain(&sub, &c, 0x89)
	testing.expect(t, !sent && ev.origin == "" && is_client_error(err, .Invalid_Params))
	error_destroy(&err, context.allocator)

	// Only after the verified switch commits is the new observation equal to
	// the committed chain and eligible for one Chain_Changed event.
	result, herr := wallet_handle_request(&c, "wallet_switchEthereumChain", `[{"chainId":"0x89"}]`, context.allocator)
	testing.expect(t, herr == nil && result == "null")
	if len(result) > 0 {
		delete(result)
	}
	ev, sent, err = wallet_events_sync_chain(&sub, &c, 0x89)
	testing.expect(t, err == nil && sent)
	testing.expect_value(t, ev.kind, Wallet_Event_Kind.Chain_Changed)
	testing.expect_value(t, ev.origin, EVENT_ORIGIN_A)
	got_chain, has_chain := ev.chain_id.?
	testing.expect(t, has_chain && got_chain == 0x89)
	ev, sent, err = wallet_events_sync_chain(&sub, &c, 0x89)
	testing.expect(t, err == nil && !sent && ev.origin == "")
	ev, sent, err = wallet_events_sync_chain(&sub, &c, 1)
	testing.expect(t, !sent && ev.origin == "" && is_client_error(err, .Invalid_Params))
	error_destroy(&err, context.allocator)

	// A lying candidate switch fails and emits no chain change; observation
	// of the rejected chain still mismatches the committed client chain.
	c_fail := make_origin_client(t, EVENT_SWITCH_MOCK_CHAIN1, ANVIL0_KEY)
	defer client_destroy(&c_fail)
	c_fail.chain_id = u64(1)
	c_fail.switch_chain_enabled = true
	approval_fail := Origin_Approval_State{approve = true}
	client_set_approval_hook(&c_fail, &approval_fail, origin_approval_hook)
	sw_fail := Event_Switch_State{known = true, result89 = false}
	client_set_switch_chain_provider(&c_fail, &sw_fail, event_switch_provider)
	sub_fail, ferr := wallet_events_subscribe(EVENT_ORIGIN_B)
	testing.expect(t, ferr == nil)
	ev, sent, err = wallet_events_connect(&sub_fail, &c_fail, 1)
	testing.expect(t, err == nil && sent)
	_, bef := wallet_handle_request(&c_fail, "wallet_switchEthereumChain", `[{"chainId":"0x89"}]`, context.allocator)
	testing.expect(t, bef != nil)
	if bef != nil {
		testing.expect_value(t, error_code(bef), EIP1193_UNRECOGNIZED_CHAIN)
		error_destroy(&bef, context.allocator)
	}
	ev, sent, err = wallet_events_sync_chain(&sub_fail, &c_fail, 0x89)
	testing.expect(t, !sent && ev.origin == "" && is_client_error(err, .Invalid_Params))
	error_destroy(&err, context.allocator)
	ev, sent, err = wallet_events_sync_chain(&sub_fail, &c_fail, 1)
	testing.expect(t, err == nil && !sent && ev.origin == "")

	_, sent, err = wallet_events_sync_chain(&sub, nil, 0x89)
	testing.expect(t, !sent && is_client_error(err, .Null_Client))
	error_destroy(&err, context.allocator)
}

@(test)
test_wallet_events_zero_alloc_cost :: proc(t: ^testing.T) {
	c := make_origin_client(t, rpc.Mock_Transport{}, ANVIL0_KEY)
	defer client_destroy(&c)
	c.chain_id = u64(1)
	perms := origin_permissions_init()
	defer origin_permissions_destroy(&perms)
	testing.expect(t, origin_permissions_grant(&perms, EVENT_ORIGIN_A, must_addr(ANVIL0_HEX)) == nil)

	base := context.allocator
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, base, base)
	defer mem.tracking_allocator_destroy(&track)
	ta := mem.tracking_allocator(&track)
	context.allocator = ta

	sub, serr := wallet_events_subscribe(EVENT_ORIGIN_A)
	ev1, sent1, err1 := wallet_events_connect(&sub, &c, 1)
	ev2, sent2, err2 := wallet_events_sync_accounts(&sub, &c, &perms)
	ev3, sent3, err3 := wallet_events_sync_chain(&sub, &c, 1)
	ev4, sent4, err4 := wallet_events_disconnect(&sub)

	context.allocator = base
	testing.expect_value(t, track.total_allocation_count, i64(0))
	testing.expect_value(t, track.current_memory_allocated, i64(0))
	testing.expect_value(t, len(track.allocation_map), 0)
	testing.expect_value(t, len(track.bad_free_array), 0)
	testing.expect(t, serr == nil && err1 == nil && err2 == nil && err3 == nil && err4 == nil)
	testing.expect(t, sent1 && ev1.kind == .Connect)
	testing.expect(t, sent2 && ev2.kind == .Accounts_Changed)
	_, has_account := ev2.account.?
	testing.expect(t, has_account)
	testing.expect(t, !sent3 && ev3.origin == "")
	testing.expect(t, sent4 && ev4.kind == .Disconnect)
}
