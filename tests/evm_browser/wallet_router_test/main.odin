#+build js
package main

import "base:runtime"
import "core:mem"
import "core:strings"
import browser "onaz:chain/evm/rpc/browser"
import client "onaz:chain/evm/client"
import eip5792 "onaz:chain/evm/eip5792"
import rpc "onaz:chain/evm/rpc"
import signer "onaz:chain/evm/signer"
import types "onaz:chain/evm/types"
import wc "onaz:chain/evm/wallet_calls"

foreign import router_test_lib "evm_wallet_router_test"

foreign router_test_lib {
	router_config_url :: proc "contextless" (ptr: rawptr, cap: i32) -> i32 ---
	router_set_chain :: proc "contextless" (chain_id: i32) ---
	router_finish_later :: proc "contextless" () ---
	router_done :: proc "contextless" (ok, assertions, failures, leaks, bad_frees, first_code: i32) ---
}

ANVIL_KEY :: "ac0974bec39a17e36ba4a6b4d238ff944bacb478cbed5efcae784d7bf4f2ff80"
ADDR_A :: "0xf39fd6e51aad88f6f4ce6ab8827279cfffb92266"
ADDR_B :: "0x70997970c51812dc3a010c7d01b50e0d17dc79c8"
ORIGIN_A :: "https://a.example"
ORIGIN_B :: "https://b.example"
RAW_HASH_HEX :: "\"0x" + "abababababababababababababababababababababababababababababababab" + "\""

ST_ACCOUNTS :: 1
ST_TYPED_NOCHAIN :: 2
ST_ETH_SIGN :: 3
ST_TYPED_PRE :: 5
ST_TYPED_POST :: 6
ST_BLOCK :: 7
ST_TX_CHAIN :: 8
ST_TX_FILL :: 9
ST_TX_VERIFY :: 10
ST_TX_RAW :: 11
ST_PEND_PRE :: 12
ST_SWITCH_CAND :: 13
ST_PEND_POST :: 14
ST_CANCEL_SEND_WAIT :: 16
ST_LOCK_SEND_WAIT :: 17
ST_PROVIDER_BLOCK :: 22

Tracker_State :: struct {
	backing: runtime.Allocator,
	track:   mem.Tracking_Allocator,
	old:     runtime.Allocator,
}

Test_State :: struct {
	allocator:         runtime.Allocator,
	c:                 client.Client,
	has_c:             bool,
	h:                 eip5792.Wallet_Calls_Handler,
	has_h:             bool,
	perms:             client.Origin_Permissions,
	has_perms:         bool,
	router:            wc.Router,
	table:             wc.Async_Router_Request_Table,
	has_table:         bool,
	fetch:             browser.Fetch_Adapter,
	has_fetch:         bool,
	provider:          browser.Provider_Adapter,
	has_provider:      bool,
	use_provider:      bool,
	stage:             int,
	wait_req:          wc.Async_Router_Request_Id,
	wait_action:       wc.Async_Router_Action,
	wait_stale_id:     wc.Async_Router_Request_Id,
	p_id:              wc.Async_Router_Request_Id,
	p_action:          wc.Async_Router_Action,
	tx_id:             wc.Async_Router_Request_Id,
	id_a:              wc.Async_Router_Request_Id,
	id_b:              wc.Async_Router_Request_Id,
	act_a:             wc.Async_Router_Action,
	act_b:             wc.Async_Router_Action,
	caller_a:          client.Wallet_Caller,
	caller_b:          client.Wallet_Caller,
	assertions:        int,
	failures:          int,
	first_code:        i32,
	show_status_calls: int,
	finished:          bool,
}

state: Test_State
tracker: Tracker_State

check :: proc(cond: bool, code: i32) -> bool {
	state.assertions += 1
	if !cond {
		state.failures += 1
		if state.first_code == 0 {
			state.first_code = code
		}
	}
	return cond
}

addr_of :: proc(hex: string) -> types.Address {
	a, err := types.address_from_hex(hex)
	if err != types.Error.None {
		return {}
	}
	return a
}

free_client_error :: proc(err: client.Error) {
	if err == nil {
		return
	}
	e := err
	client.error_destroy(&e, state.allocator)
}

free_result :: proc(result: string) {
	if len(result) > 0 {
		delete(result, state.allocator)
	}
}

make_typed_params :: proc(typed_json: string) -> string {
	b := strings.builder_make(state.allocator)
	strings.write_byte(&b, '[')
	rpc.write_json_string(&b, ADDR_A)
	strings.write_byte(&b, ',')
	rpc.write_json_string(&b, typed_json)
	strings.write_byte(&b, ']')
	return strings.to_string(b)
}

test_show_status :: proc(user: rawptr, origin: string, id: string) {
	s := (^Test_State)(user)
	s.show_status_calls += 1
}

test_switch_provider :: proc(user: rawptr, chain_id: u64) -> (rpc.Client, bool) {
	_ = user
	if chain_id == 0x89 {
		return rpc.Client{}, true
	}
	return {}, false
}

test_host_begin :: proc(
	user: rawptr,
	target: ^rpc.Client,
	method: string,
	params_user: rawptr,
	params_build: rpc.Async_Params_Builder,
) -> (u64, rpc.Error) {
	s := (^Test_State)(user)
	if target == &s.c.rpc {
		if s.use_provider {
			return browser.provider_adapter_begin_builder(&s.provider, method, params_user, params_build)
		}
		return browser.fetch_adapter_begin_builder(&s.fetch, method, params_user, params_build)
	}
	return browser.provider_adapter_begin_builder(&s.provider, method, params_user, params_build)
}

test_begin_send :: proc(req_id: wc.Async_Router_Request_Id, action: wc.Async_Router_Action) -> bool {
	if !check(action.kind == .Send, 100) {
		return false
	}
	adapter_id, berr := wc.async_router_table_begin_host(
		&state.router, &state.table, req_id, action, test_host_begin, &state,
	)
	if berr != nil {
		free_client_error(berr)
		return check(false, 101)
	}
	if serr := wc.async_router_table_on_sent(&state.table, req_id, action, adapter_id); serr != nil {
		free_client_error(serr)
		return check(false, 102)
	}
	state.wait_req = req_id
	state.wait_action = action
	return true
}

test_begin_start :: proc(
	caller: client.Wallet_Caller,
	method: string,
	params: string,
	stage: int,
) -> (wc.Async_Router_Request_Id, wc.Async_Router_Action, bool) {
	id, action, err := wc.async_router_table_begin(&state.router, &state.table, caller, method, params, state.allocator)
	if err != nil {
		free_client_error(err)
		return 0, {}, check(false, 110)
	}
	state.stage = stage
	state.tx_id = id
	if action.kind == .Send {
		if !test_begin_send(id, action) {
			return 0, {}, false
		}
	}
	return id, action, true
}

test_immediate :: proc(
	caller: client.Wallet_Caller,
	method: string,
	params: string,
	want: string,
	code: i32,
) -> bool {
	st: wc.Async_Router_State
	defer wc.async_router_destroy(&st)
	act, err := wc.async_router_start(&state.router, &st, caller, method, params, state.allocator)
	if err != nil {
		free_client_error(err)
		return check(false, code)
	}
	ok := act.kind == .Done && act.result == want
	if !ok {
		check(false, code)
	}
	free_result(act.result)
	return ok
}

test_status :: proc(id: string, want_substr: string, code: i32) -> bool {
	b := strings.builder_make(state.allocator)
	defer strings.builder_destroy(&b)
	strings.write_string(&b, `["`)
	strings.write_string(&b, id)
	strings.write_string(&b, `"]`)
	params := strings.to_string(b)
	st: wc.Async_Router_State
	defer wc.async_router_destroy(&st)
	act, err := wc.async_router_start(
		&state.router, &st, state.caller_a, eip5792.WALLET_GET_CALLS_STATUS_METHOD, params, state.allocator,
	)
	if err != nil {
		free_client_error(err)
		return check(false, code)
	}
	ok := act.kind == .Done && strings.contains(act.result, want_substr)
	if !ok {
		check(false, code)
	}
	free_result(act.result)
	return ok
}

test_adapter_event :: proc(user: rawptr, event: browser.Adapter_Event) {
	s := (^Test_State)(user)
	reply := wc.Async_Router_Reply{request_id = event.id, result = event.result, err = event.err}
	if s.stage == ST_CANCEL_SEND_WAIT || s.stage == ST_LOCK_SEND_WAIT {
		act, err := wc.async_router_table_on_reply(&s.router, &s.table, s.wait_stale_id, reply)
		check(act.kind == .None && err == nil, 490)
		free_client_error(err)
		if s.stage == ST_CANCEL_SEND_WAIT {
			test_start_lock_send()
		} else {
			test_after_cancel(s)
		}
		return
	}
	req_id := s.wait_req
	s.wait_req = 0
	act, err := wc.async_router_table_on_reply(&s.router, &s.table, req_id, reply)
	test_on_action(act, err)
}

test_finish :: proc() {
	s := &state
	if s.finished {
		return
	}
	s.finished = true
	if s.has_table {
		outcomes: [4]wc.Async_Router_Outcome
		n := wc.async_router_table_destroy(&s.table, outcomes[:])
		for i in 0 ..< n {
			if len(outcomes[i].batch_id) > 0 { delete(outcomes[i].batch_id, s.allocator) }
		}
	}
	if s.has_fetch {
		browser.fetch_adapter_destroy(&s.fetch)
	}
	if s.has_provider {
		browser.provider_adapter_destroy(&s.provider)
	}
	if s.has_h {
		eip5792.wallet_handler_destroy(&s.h, s.allocator)
	}
	if s.has_perms {
		client.origin_permissions_destroy(&s.perms)
	}
	if s.has_c {
		client.client_destroy(&s.c)
	}
	leaks := len(tracker.track.allocation_map)
	bad_frees := len(tracker.track.bad_free_array)
	live := tracker.track.current_memory_allocated
	context.allocator = tracker.old
	mem.tracking_allocator_destroy(&tracker.track)
	ok := s.failures == 0 && leaks == 0 && bad_frees == 0 && live == 0
	router_done(1 if ok else 0, i32(s.assertions), i32(s.failures), i32(leaks), i32(bad_frees), s.first_code)
}

test_init :: proc() {
	s := &state
	url_buf: [512]u8
	n := router_config_url(raw_data(url_buf[:]), i32(len(url_buf)))
	if !check(n > 0 && int(n) <= len(url_buf), 10) { test_finish(); return }
	url := string(url_buf[:int(n)])
	ta := s.allocator
	local, lerr := signer.from_hex(ANVIL_KEY)
	if lerr != signer.Error.None {
		check(false, 11)
		test_finish(); return
	}
	sg: signer.Signer = local
	s.c = client.client_init(rpc.client_init(rpc.Mock_Transport{}), sg, ta)
	s.has_c = true
	s.perms = client.origin_permissions_init(ta)
	s.has_perms = true
	s.caller_a = client.Wallet_Caller{origin = ORIGIN_A, permissions = &s.perms}
	s.caller_b = client.Wallet_Caller{origin = ORIGIN_B, permissions = &s.perms}
	chains := []eip5792.Wallet_Chain_Config{
		{chain_id = 1, atomic = .Supported, supported_capabilities = []string{"paymaster"}},
	}
	auths := []eip5792.Wallet_Authorization{
		{origin = ORIGIN_A, account = addr_of(ADDR_A)},
		{origin = ORIGIN_B, account = addr_of(ADDR_A)},
	}
	if eip5792.wallet_handler_init(&s.h, chains, auths, 8, ta) != .None {
		check(false, 12)
		test_finish(); return
	}
	s.has_h = true
	s.router = wc.router_init(&s.c, &s.h)
	s.router.show_status_user = s
	s.router.show_status = test_show_status
	s.c.switch_chain_enabled = true
	s.c.allow_eth_sign = true
	client.client_set_switch_chain_provider(&s.c, s, test_switch_provider)

	opts := browser.Adapter_Options{capacity = 8, user = s, on_event = test_adapter_event}
	fetch, ferr := browser.fetch_adapter_init(url, opts, ta)
	if ferr != nil {
		check(false, 13)
		test_finish(); return
	}
	s.fetch = fetch
	s.has_fetch = true
	provider, perr := browser.provider_adapter_init(opts, ta)
	if perr != nil {
		check(false, 14)
		test_finish(); return
	}
	s.provider = provider
	s.has_provider = true
	if wc.async_router_table_init(&s.table, 4, ta) != nil {
		check(false, 15)
		test_finish(); return
	}
	s.has_table = true
	test_start_accounts()
}

@(export, link_name="wallet_router_test_first")
wallet_router_test_first :: proc() -> i32 {
	return state.first_code
}

@(export, link_name="wallet_router_test_finish")
wallet_router_test_finish :: proc() {
	test_finish()
}

main :: proc() {
	state.allocator = context.allocator
	mem.tracking_allocator_init(&tracker.track, context.allocator)
	tracker.old = context.allocator
	context.allocator = mem.tracking_allocator(&tracker.track)
	state.allocator = context.allocator
	test_init()
}
