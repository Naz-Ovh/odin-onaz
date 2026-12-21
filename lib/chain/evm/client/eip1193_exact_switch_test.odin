package client

import "core:strings"
import "core:testing"
import rpc "onaz:chain/evm/rpc"
import signer "onaz:chain/evm/signer"
import tx "onaz:chain/evm/tx"
import types "onaz:chain/evm/types"

Exact_Approval_State :: struct {
	approve:        bool,
	calls:          int,
	has_tx:         bool,
	has_filled:     bool,
	chain_id:       u64,
	filled_chain:   u64,
	nonce:          u64,
	gas_limit:      u64,
	value:          types.U256,
	max_fee:        types.U256,
	priority:       types.U256,
	to:             types.Address,
	has_to:         bool,
	kind_is_1559:   bool,
	data_len:       int,
}

@(private)
exact_approval_hook :: proc(user: rawptr, req: Approval_Request) -> bool {
	st := cast(^Exact_Approval_State)user
	st.calls += 1
	if v, ok := req.tx.?; ok {
		st.has_tx = true
		if cid, cok := v.chain_id.?; cok {
			st.chain_id = cid
		}
		if n, nok := v.nonce.?; nok {
			st.nonce = n
		}
		if g, gok := v.gas_limit.?; gok {
			st.gas_limit = g
		}
		if val, vok := v.value.?; vok {
			st.value = val
		}
		if mf, mok := v.max_fee_per_gas.?; mok {
			st.max_fee = mf
		}
		if pf, pok := v.max_priority_fee_per_gas.?; pok {
			st.priority = pf
		}
		if to, tok := v.to.?; tok {
			st.to = to
			st.has_to = true
		}
		if k, kok := v.kind.?; kok {
			st.kind_is_1559 = k == tx.Tx_Type.Eip_1559
		}
		if d, dok := v.data.?; dok {
			st.data_len = len(d)
		}
	}
	if filled, fok := req.filled_tx.?; fok {
		st.has_filled = true
		if cid, cok := filled_tx_chain_id(filled); cok {
			st.filled_chain = cid
		}
	}
	return st.approve
}

Race_State :: struct {
	approve:     bool,
	calls:       int,
	perms:       ^Origin_Permissions,
	origin:      string,
	client:      ^Client,
	swap_signer: bool,
	swap_chain:  bool,
}

@(private)
race_approval_hook :: proc(user: rawptr, req: Approval_Request) -> bool {
	st := cast(^Race_State)user
	st.calls += 1
	if st.perms != nil && req.method == "eth_sendTransaction" {
		_ = origin_permissions_revoke(st.perms, st.origin)
	}
	if st.swap_signer && st.client != nil {
		replacement, rerr := signer.from_hex(ANVIL1_KEY)
		if rerr == .None {
			if s, ok := &st.client.signer.?; ok {
				signer.signer_destroy(s)
			}
			st.client.signer = replacement
		}
	}
	if st.swap_chain && st.client != nil {
		old := st.client.rpc
		st.client.rpc = rpc.client_init(SWITCH_MOCK_CHAIN89)
		rpc.client_destroy(&old)
	}
	return st.approve
}

SEND_TX_MOCK_ENTRIES: [6]rpc.Mock_Entry = {
	{method = "eth_chainId", params = "", response = `{"jsonrpc":"2.0","id":1,"result":"0x1"}`},
	{method = "eth_getTransactionCount", params = "", response = `{"jsonrpc":"2.0","id":1,"result":"0x2"}`},
	{method = "eth_feeHistory", params = "", response = `{"jsonrpc":"2.0","id":1,"result":{"oldestBlock":"0x1","baseFeePerGas":["0x64","0x64"],"gasUsedRatio":[0.5]}}`},
	{method = "eth_maxPriorityFeePerGas", params = "", response = `{"jsonrpc":"2.0","id":1,"result":"0x2"}`},
	{method = "eth_estimateGas", params = "", response = `{"jsonrpc":"2.0","id":1,"result":"0x5208"}`},
	{method = "eth_sendRawTransaction", params = "", response = `{"jsonrpc":"2.0","id":1,"result":"` + SEND_TX_HASH + `"}`},
}

@(private, require_results)
send_tx_mock :: proc() -> rpc.Mock_Transport {
	return rpc.Mock_Transport{entries = SEND_TX_MOCK_ENTRIES[:]}
}

@(private, require_results)
make_exact_client :: proc(t: ^testing.T, rec: ^Recording_Transport, mock: rpc.Mock_Transport) -> Client {
	rec.mock = mock
	rec.allocator = context.allocator
	local, lerr := signer.from_hex(ANVIL0_KEY)
	testing.expect_value(t, lerr, signer.Error.None)
	s: signer.Signer = local
	transport := rpc.Transport(rpc.Custom_Transport{user = rec, send = recording_send})
	return client_init(rpc.client_init(transport), s)
}

@(private)
expect_no_broadcast :: proc(t: ^testing.T, rec: ^Recording_Transport) {
	testing.expect(t, !strings.contains(string(rec.last_request), "eth_sendRawTransaction"))
}

@(test)
test_exact_filled_approval_and_signed_matches :: proc(t: ^testing.T) {
	rec: Recording_Transport
	defer if len(rec.last_request) > 0 {
		delete(rec.last_request, rec.allocator)
	}
	c := make_exact_client(t, &rec, send_tx_mock())
	defer client_destroy(&c)
	state := Exact_Approval_State{approve = true}
	client_set_approval_hook(&c, &state, exact_approval_hook)
	params := `[{"to":"` + ANVIL1_HEX + `","value":"0x1"}]`
	result, err := wallet_handle_request(&c, "eth_sendTransaction", params, context.allocator)
	testing.expect(t, err == nil)
	testing.expect_value(t, result, "\""+SEND_TX_HASH+"\"")
	delete_origin_result(result)
	testing.expect_value(t, state.calls, 1)
	testing.expect(t, state.has_tx && state.has_filled)
	testing.expect_value(t, state.chain_id, u64(1))
	testing.expect_value(t, state.filled_chain, u64(1))
	testing.expect_value(t, state.nonce, u64(2))
	testing.expect_value(t, state.gas_limit, u64(0x5208))
	testing.expect(t, types.u256_eq(state.value, types.u256_from_u64(1)))
	testing.expect(t, types.u256_eq(state.max_fee, types.u256_from_u64(202)))
	testing.expect(t, types.u256_eq(state.priority, types.u256_from_u64(2)))
	testing.expect(t, state.has_to && state.to == must_addr(ANVIL1_HEX))
	testing.expect(t, state.kind_is_1559)
	testing.expect_value(t, state.data_len, 0)

	raw, rok := extract_raw_tx(rec.last_request, context.allocator)
	testing.expect(t, rok)
	if rok {
		defer delete(raw, context.allocator)
		decoded, derr := tx.signed_tx_decode(raw, context.allocator)
		testing.expect_value(t, derr, tx.Error.None)
		if derr == .None {
			defer tx.signed_tx_destroy(&decoded, context.allocator)
			if e1559, ok := decoded.tx.(tx.Eip1559_Tx); ok {
				testing.expect_value(t, e1559.chain_id, state.chain_id)
				testing.expect_value(t, e1559.nonce, state.nonce)
				testing.expect_value(t, e1559.gas_limit, state.gas_limit)
				testing.expect(t, types.u256_eq(e1559.value, state.value))
				testing.expect(t, types.u256_eq(e1559.max_fee_per_gas, state.max_fee))
				testing.expect(t, types.u256_eq(e1559.max_priority_fee_per_gas, state.priority))
			} else {
				testing.expect(t, false)
			}
		}
	}
}

@(test)
test_exact_approval_deny_and_chain_mismatch :: proc(t: ^testing.T) {
	rec: Recording_Transport
	defer if len(rec.last_request) > 0 {
		delete(rec.last_request, rec.allocator)
	}
	c := make_exact_client(t, &rec, send_tx_mock())
	defer client_destroy(&c)
	state := Exact_Approval_State{approve = false}
	client_set_approval_hook(&c, &state, exact_approval_hook)
	params := `[{"to":"` + ANVIL1_HEX + `","value":"0x1"}]`
	_, err := wallet_handle_request(&c, "eth_sendTransaction", params, context.allocator)
	expect_origin_error(t, err, EIP1193_USER_REJECTED)
	testing.expect_value(t, state.calls, 1)
	testing.expect_value(t, state.nonce, u64(2))
	expect_no_broadcast(t, &rec)

	state.approve = true
	mismatch := `[{"to":"` + ANVIL1_HEX + `","value":"0x1","chainId":"0x89"}]`
	_, merr := wallet_handle_request(&c, "eth_sendTransaction", mismatch, context.allocator)
	expect_origin_error(t, merr, EIP1193_INVALID_PARAMS)
	testing.expect_value(t, state.calls, 1)
	expect_no_broadcast(t, &rec)
}

@(test)
test_exact_post_prompt_revoke_race :: proc(t: ^testing.T) {
	rec: Recording_Transport
	defer if len(rec.last_request) > 0 {
		delete(rec.last_request, rec.allocator)
	}
	c := make_exact_client(t, &rec, send_tx_mock())
	defer client_destroy(&c)
	perms := origin_permissions_init()
	defer origin_permissions_destroy(&perms)
	testing.expect(t, origin_permissions_grant(&perms, ORIGIN_A, must_addr(ANVIL0_HEX)) == nil)
	caller := Wallet_Caller{origin = ORIGIN_A, permissions = &perms}
	state := Race_State{approve = true, perms = &perms, origin = ORIGIN_A}
	client_set_approval_hook(&c, &state, race_approval_hook)
	params := `[{"to":"` + ANVIL1_HEX + `","value":"0x1"}]`
	_, err := wallet_handle_request_from(&c, caller, "eth_sendTransaction", params, context.allocator)
	expect_origin_error(t, err, EIP1193_UNAUTHORIZED)
	testing.expect_value(t, state.calls, 1)
	expect_no_broadcast(t, &rec)
}

@(test)
test_exact_post_prompt_signer_and_chain_races :: proc(t: ^testing.T) {
	params := `[{"to":"` + ANVIL1_HEX + `","value":"0x1"}]`
	{
		rec1: Recording_Transport
		defer if len(rec1.last_request) > 0 {
			delete(rec1.last_request, rec1.allocator)
		}
		c1 := make_exact_client(t, &rec1, send_tx_mock())
		defer client_destroy(&c1)
		sstate := Race_State{approve = true, client = &c1, swap_signer = true}
		client_set_approval_hook(&c1, &sstate, race_approval_hook)
		_, serr := wallet_handle_request(&c1, "eth_sendTransaction", params, context.allocator)
		expect_origin_error(t, serr, EIP1193_UNAUTHORIZED)
		testing.expect_value(t, sstate.calls, 1)
		expect_no_broadcast(t, &rec1)
	}
	{
		rec2: Recording_Transport
		defer if len(rec2.last_request) > 0 {
			delete(rec2.last_request, rec2.allocator)
		}
		c2 := make_exact_client(t, &rec2, send_tx_mock())
		defer client_destroy(&c2)
		cstate := Race_State{approve = true, client = &c2, swap_chain = true}
		client_set_approval_hook(&c2, &cstate, race_approval_hook)
		_, cerr := wallet_handle_request(&c2, "eth_sendTransaction", params, context.allocator)
		expect_origin_error(t, cerr, EIP1193_INVALID_PARAMS)
		testing.expect_value(t, cstate.calls, 1)
		expect_no_broadcast(t, &rec2)
		if cached, ok := c2.chain_id.?; ok {
			testing.expect_value(t, cached, u64(0x89))
		} else {
			testing.expect(t, false)
		}
	}
}

Switch_State :: struct {
	known:          bool,
	result89:       bool,
	provider_calls: int,
	requested:      u64,
}

SWITCH_CHAIN1_ENTRIES: [1]rpc.Mock_Entry = {
	{method = "eth_chainId", params = "", response = `{"jsonrpc":"2.0","id":1,"result":"0x1"}`},
}
SWITCH_CHAIN89_ENTRIES: [1]rpc.Mock_Entry = {
	{method = "eth_chainId", params = "", response = `{"jsonrpc":"2.0","id":1,"result":"0x89"}`},
}
SWITCH_MOCK_CHAIN1: rpc.Mock_Transport = {entries = SWITCH_CHAIN1_ENTRIES[:]}
SWITCH_MOCK_CHAIN89: rpc.Mock_Transport = {entries = SWITCH_CHAIN89_ENTRIES[:]}

@(private, require_results)
switch_candidate_provider :: proc(user: rawptr, chain_id: u64) -> (rpc.Client, bool) {
	st := cast(^Switch_State)user
	st.provider_calls += 1
	st.requested = chain_id
	if !st.known {
		return {}, false
	}
	if st.result89 {
		return rpc.client_init(SWITCH_MOCK_CHAIN89), true
	}
	return rpc.client_init(SWITCH_MOCK_CHAIN1), true
}

@(private, require_results)
make_switch_client :: proc(t: ^testing.T, use89: bool) -> Client {
	if use89 {
		return make_origin_client(t, SWITCH_MOCK_CHAIN89, ANVIL0_KEY)
	}
	return make_origin_client(t, SWITCH_MOCK_CHAIN1, ANVIL0_KEY)
}

@(private)
expect_switch_cache :: proc(t: ^testing.T, c: ^Client, want: u64) {
	cached, ok := c.chain_id.?
	testing.expect(t, ok)
	if ok {
		testing.expect_value(t, cached, want)
	}
}

@(test)
test_switch_atomic_success_both_modes :: proc(t: ^testing.T) {
	{
		c := make_switch_client(t, false)
		defer client_destroy(&c)
		c.switch_chain_enabled = true
		approval := Origin_Approval_State{approve = true}
		client_set_approval_hook(&c, &approval, origin_approval_hook)
		sw := Switch_State{known = true, result89 = true}
		client_set_switch_chain_provider(&c, &sw, switch_candidate_provider)
		result, err := wallet_handle_request(&c, "wallet_switchEthereumChain", `[{"chainId":"0x89"}]`, context.allocator)
		testing.expect(t, err == nil)
		testing.expect_value(t, result, "null")
		delete_origin_result(result)
		testing.expect_value(t, approval.calls, 1)
		testing.expect_value(t, approval.last_method, "wallet_switchEthereumChain")
		testing.expect_value(t, sw.provider_calls, 1)
		testing.expect_value(t, sw.requested, u64(0x89))
		expect_switch_cache(t, &c, u64(0x89))
		chain, cerr := wallet_handle_request(&c, "eth_chainId", "[]", context.allocator)
		testing.expect(t, cerr == nil)
		testing.expect_value(t, chain, `"0x89"`)
		delete_origin_result(chain)
	}
	{
		c := make_switch_client(t, false)
		defer client_destroy(&c)
		c.switch_chain_enabled = true
		approval := Origin_Approval_State{approve = true}
		client_set_approval_hook(&c, &approval, origin_approval_hook)
		sw := Switch_State{known = true, result89 = true}
		client_set_switch_chain_provider(&c, &sw, switch_candidate_provider)
		perms := origin_permissions_init()
		defer origin_permissions_destroy(&perms)
		caller := Wallet_Caller{origin = ORIGIN_A, permissions = &perms}
		result, err := wallet_handle_request_from(&c, caller, "wallet_switchEthereumChain", `[{"chainId":"0x89"}]`, context.allocator)
		testing.expect(t, err == nil)
		testing.expect_value(t, result, "null")
		delete_origin_result(result)
		testing.expect_value(t, approval.last_origin, ORIGIN_A)
		expect_switch_cache(t, &c, u64(0x89))
	}
}

@(private, require_results)
make_ready_switch_client :: proc(t: ^testing.T, approval: ^Origin_Approval_State, sw: ^Switch_State) -> Client {
	c := make_switch_client(t, false)
	c.chain_id = u64(1)
	c.switch_chain_enabled = true
	client_set_approval_hook(&c, approval, origin_approval_hook)
	client_set_switch_chain_provider(&c, sw, switch_candidate_provider)
	return c
}

@(test)
test_switch_failures_preserve_live_client :: proc(t: ^testing.T) {
	params := `[{"chainId":"0x89"}]`
	// Disabled: 4200 before approval or provider.
	{
		approval := Origin_Approval_State{approve = true}
		sw := Switch_State{known = true, result89 = true}
		c := make_ready_switch_client(t, &approval, &sw)
		defer client_destroy(&c)
		c.switch_chain_enabled = false
		_, err := wallet_handle_request(&c, "wallet_switchEthereumChain", params, context.allocator)
		expect_origin_error(t, err, EIP1193_UNSUPPORTED_METHOD)
		testing.expect_value(t, approval.calls, 0)
		testing.expect_value(t, sw.provider_calls, 0)
		expect_switch_cache(t, &c, u64(1))
	}
	// Enabled but no provider: 4200 in both modes, cache untouched.
	{
		c := make_switch_client(t, false)
		defer client_destroy(&c)
		c.chain_id = u64(1)
		c.switch_chain_enabled = true
		_, err := wallet_handle_request(&c, "wallet_switchEthereumChain", params, context.allocator)
		expect_origin_error(t, err, EIP1193_UNSUPPORTED_METHOD)
		perms := origin_permissions_init()
		defer origin_permissions_destroy(&perms)
		caller := Wallet_Caller{origin = ORIGIN_A, permissions = &perms}
		_, oerr := wallet_handle_request_from(&c, caller, "wallet_switchEthereumChain", params, context.allocator)
		expect_origin_error(t, oerr, EIP1193_UNSUPPORTED_METHOD)
		expect_switch_cache(t, &c, u64(1))
	}
	// User denial: candidate is never built.
	{
		approval := Origin_Approval_State{approve = false}
		sw := Switch_State{known = true, result89 = true}
		c := make_ready_switch_client(t, &approval, &sw)
		defer client_destroy(&c)
		_, err := wallet_handle_request(&c, "wallet_switchEthereumChain", params, context.allocator)
		expect_origin_error(t, err, EIP1193_USER_REJECTED)
		testing.expect_value(t, sw.provider_calls, 0)
		expect_switch_cache(t, &c, u64(1))
	}
	// Unknown chain: provider declines, live client still serves chain 1.
	{
		approval := Origin_Approval_State{approve = true}
		sw := Switch_State{known = false, result89 = true}
		c := make_ready_switch_client(t, &approval, &sw)
		defer client_destroy(&c)
		_, err := wallet_handle_request(&c, "wallet_switchEthereumChain", params, context.allocator)
		expect_origin_error(t, err, EIP1193_UNRECOGNIZED_CHAIN)
		testing.expect_value(t, sw.provider_calls, 1)
		expect_switch_cache(t, &c, u64(1))
		chain, cerr := wallet_handle_request(&c, "eth_chainId", "[]", context.allocator)
		testing.expect(t, cerr == nil)
		testing.expect_value(t, chain, `"0x1"`)
		delete_origin_result(chain)
	}
	// Lying candidate (actual chain 1 for requested 0x89): 4902, no swap.
	{
		approval := Origin_Approval_State{approve = true}
		sw := Switch_State{known = true, result89 = false}
		c := make_ready_switch_client(t, &approval, &sw)
		defer client_destroy(&c)
		_, err := wallet_handle_request(&c, "wallet_switchEthereumChain", params, context.allocator)
		expect_origin_error(t, err, EIP1193_UNRECOGNIZED_CHAIN)
		expect_switch_cache(t, &c, u64(1))
		chain, cerr := wallet_handle_request(&c, "eth_chainId", "[]", context.allocator)
		testing.expect(t, cerr == nil)
		testing.expect_value(t, chain, `"0x1"`)
		delete_origin_result(chain)
	}
	// Target restriction still wins before approval and provider.
	{
		approval := Origin_Approval_State{approve = true}
		sw := Switch_State{known = true, result89 = true}
		c := make_ready_switch_client(t, &approval, &sw)
		defer client_destroy(&c)
		c.switch_chain_target = u64(1)
		_, err := wallet_handle_request(&c, "wallet_switchEthereumChain", params, context.allocator)
		expect_origin_error(t, err, EIP1193_INVALID_PARAMS)
		testing.expect_value(t, approval.calls, 0)
		testing.expect_value(t, sw.provider_calls, 0)
		expect_switch_cache(t, &c, u64(1))
	}
}

@(test)
test_no_approval_defaults_deny_send_and_switch :: proc(t: ^testing.T) {
	rec: Recording_Transport
	defer if len(rec.last_request) > 0 {
		delete(rec.last_request, rec.allocator)
	}
	c := make_exact_client(t, &rec, send_tx_mock())
	defer client_destroy(&c)
	params := `[{"to":"` + ANVIL1_HEX + `","value":"0x1"}]`
	_, serr := wallet_handle_request(&c, "eth_sendTransaction", params, context.allocator)
	expect_origin_error(t, serr, EIP1193_USER_REJECTED)
	expect_no_broadcast(t, &rec)

	sw_client := make_switch_client(t, false)
	defer client_destroy(&sw_client)
	sw_client.chain_id = u64(1)
	sw_client.switch_chain_enabled = true
	sw := Switch_State{known = true, result89 = true}
	client_set_switch_chain_provider(&sw_client, &sw, switch_candidate_provider)
	_, werr := wallet_handle_request(&sw_client, "wallet_switchEthereumChain", `[{"chainId":"0x89"}]`, context.allocator)
	expect_origin_error(t, werr, EIP1193_USER_REJECTED)
	testing.expect_value(t, sw.provider_calls, 0)
	expect_switch_cache(t, &sw_client, u64(1))
}
