package client

import "base:runtime"
import "core:strings"
import "core:testing"
import "core:time"
import rpc "onaz:chain/evm/rpc"
import signer "onaz:chain/evm/signer"

POST_APPROVAL_ANVIL1_KEY :: "59c6995e998f97a5a0044966f0945389dc9e86dae88c7a8412f4603b6b78690d"
POST_APPROVAL_HASH_HEX :: "0x1111111111111111111111111111111111111111111111111111111111111111"
POST_APPROVAL_CHAIN89_ENTRIES: [1]rpc.Mock_Entry = {
	{method = "eth_chainId", params = "", response = `{"jsonrpc":"2.0","id":1,"result":"0x89"}`},
}
POST_APPROVAL_CHAIN89_MOCK: rpc.Mock_Transport = {entries = POST_APPROVAL_CHAIN89_ENTRIES[:]}

Post_Approval_State :: struct {
	client:      ^Client,
	perms:       ^Origin_Permissions,
	origin:      string,
	revoke:      bool,
	swap_signer: bool,
	swap_chain:  bool,
}

@(private)
post_approval_hook :: proc(user: rawptr, req: Approval_Request) -> bool {
	_ = req
	st := cast(^Post_Approval_State)user
	if st.revoke && st.perms != nil {
		_ = origin_permissions_revoke(st.perms, st.origin)
	}
	if st.swap_signer && st.client != nil {
		if s, ok := &st.client.signer.?; ok {
			signer.signer_destroy(s)
		}
		replacement, err := signer.from_hex(POST_APPROVAL_ANVIL1_KEY)
		if err != .None {
			return false
		}
		st.client.signer = replacement
	}
	if st.swap_chain && st.client != nil {
		old := st.client.rpc
		st.client.rpc = rpc.client_init(POST_APPROVAL_CHAIN89_MOCK)
		rpc.client_destroy(&old)
	}
	return true
}

@(private, require_results)
post_approval_client :: proc(t: ^testing.T, mock: rpc.Mock_Transport) -> Client {
	local, lerr := signer.from_hex(ANVIL0_KEY)
	testing.expect_value(t, lerr, signer.Error.None)
	s: signer.Signer = local
	return client_init(rpc.client_init(mock), s)
}

@(private)
expect_post_approval_error :: proc(t: ^testing.T, err: Error, code: i64) {
	testing.expect(t, err != nil)
	if err != nil {
		testing.expect_value(t, error_code(err), code)
		e := err
		error_destroy(&e, context.allocator)
	}
}

@(private, require_results)
typed_data_params :: proc(allocator: runtime.Allocator) -> string {
	b := strings.builder_make(allocator)
	strings.write_byte(&b, '[')
	rpc.write_json_string(&b, ANVIL0_HEX)
	strings.write_byte(&b, ',')
	rpc.write_json_string(&b, MAIL_JSON)
	strings.write_byte(&b, ']')
	return strings.to_string(b)
}

@(private)
drop_result :: proc(result: string) {
	if len(result) > 0 {
		delete(result, context.allocator)
	}
}

@(test)
test_personal_sign_rejects_post_approval_signer_and_grant_changes :: proc(t: ^testing.T) {
	{
		c := post_approval_client(t, rpc.Mock_Transport{})
		defer client_destroy(&c)
		state := Post_Approval_State{client = &c, swap_signer = true}
		client_set_approval_hook(&c, &state, post_approval_hook)
		params := `["0x68656c6c6f","` + ANVIL0_HEX + `"]`
		result, err := wallet_handle_request(&c, "personal_sign", params, context.allocator)
		expect_post_approval_error(t, err, EIP1193_UNAUTHORIZED)
		drop_result(result)
	}
	{
		c := post_approval_client(t, rpc.Mock_Transport{})
		defer client_destroy(&c)
		perms := origin_permissions_init()
		defer origin_permissions_destroy(&perms)
		testing.expect(t, origin_permissions_grant(&perms, ORIGIN_A, must_addr(ANVIL0_HEX)) == nil)
		state := Post_Approval_State{perms = &perms, origin = ORIGIN_A, revoke = true}
		client_set_approval_hook(&c, &state, post_approval_hook)
		params := `["0x68656c6c6f","` + ANVIL0_HEX + `"]`
		caller := Wallet_Caller{origin = ORIGIN_A, permissions = &perms}
		result, err := wallet_handle_request_from(&c, caller, "personal_sign", params, context.allocator)
		expect_post_approval_error(t, err, EIP1193_UNAUTHORIZED)
		drop_result(result)
	}
}

@(test)
test_eth_sign_rejects_post_approval_signer_swap :: proc(t: ^testing.T) {
	c := post_approval_client(t, rpc.Mock_Transport{})
	defer client_destroy(&c)
	c.allow_eth_sign = true
	state := Post_Approval_State{client = &c, swap_signer = true}
	client_set_approval_hook(&c, &state, post_approval_hook)
	params := `["` + ANVIL0_HEX + `","` + POST_APPROVAL_HASH_HEX + `"]`
	result, err := wallet_handle_request(&c, "eth_sign", params, context.allocator)
	expect_post_approval_error(t, err, EIP1193_UNAUTHORIZED)
	drop_result(result)
}

@(test)
test_typed_data_rejects_post_approval_signer_and_chain_changes :: proc(t: ^testing.T) {
	mock := rpc.Mock_Transport{entries = []rpc.Mock_Entry{
		{method = "eth_chainId", params = "", response = `{"jsonrpc":"2.0","id":1,"result":"0x1"}`},
	}}
	params := typed_data_params(context.allocator)
	defer delete(params)
	{
		c := post_approval_client(t, mock)
		defer client_destroy(&c)
		state := Post_Approval_State{client = &c, swap_signer = true}
		client_set_approval_hook(&c, &state, post_approval_hook)
		result, err := wallet_handle_request(&c, "eth_signTypedData_v4", params, context.allocator)
		expect_post_approval_error(t, err, EIP1193_UNAUTHORIZED)
		drop_result(result)
	}
	{
		c := post_approval_client(t, mock)
		defer client_destroy(&c)
		state := Post_Approval_State{client = &c, swap_chain = true}
		client_set_approval_hook(&c, &state, post_approval_hook)
		result, err := wallet_handle_request(&c, "eth_signTypedData_v4", params, context.allocator)
		expect_post_approval_error(t, err, EIP1193_INVALID_PARAMS)
		drop_result(result)
	}
}

Chain_Swap_Transport_State :: struct {
	client:       ^Client,
	mock:         rpc.Mock_Transport,
	chain_calls:  int,
	swap_on_call: int,
}

@(private)
chain_swap_transport_send :: proc(user: rawptr, request: []u8, allocator: runtime.Allocator) -> ([]u8, rpc.Error) {
	st := cast(^Chain_Swap_Transport_State)user
	st.chain_calls += 1
	if st.chain_calls == st.swap_on_call && st.client != nil {
		if s, ok := &st.client.signer.?; ok {
			signer.signer_destroy(s)
		}
		replacement, err := signer.from_hex(POST_APPROVAL_ANVIL1_KEY)
		if err != .None {
			return nil, rpc.Transport_Error.Custom_Failed
		}
		st.client.signer = replacement
	}
	return rpc.transport_send(st.mock, request, allocator)
}

@(test)
test_verify_approval_rejects_signer_swapped_during_chain_check :: proc(t: ^testing.T) {
	params := typed_data_params(context.allocator)
	defer delete(params)
	state := Chain_Swap_Transport_State{
		mock = rpc.Mock_Transport{entries = []rpc.Mock_Entry{
			{method = "eth_chainId", params = "", response = `{"jsonrpc":"2.0","id":1,"result":"0x1"}`},
		}},
		// Call 1 is the pre-prompt chain check; call 2 is verify_approval_state.
		swap_on_call = 2,
	}
	transport := rpc.Transport(rpc.Custom_Transport{user = &state, send = chain_swap_transport_send})
	local, lerr := signer.from_hex(ANVIL0_KEY)
	testing.expect_value(t, lerr, signer.Error.None)
	s: signer.Signer = local
	c := client_init(rpc.client_init(transport), s)
	defer client_destroy(&c)
	state.client = &c
	approval := Post_Approval_State{}
	client_set_approval_hook(&c, &approval, post_approval_hook)
	result, err := wallet_handle_request(&c, "eth_signTypedData_v4", params, context.allocator)
	expect_post_approval_error(t, err, EIP1193_UNAUTHORIZED)
	drop_result(result)
	testing.expect_value(t, state.chain_calls, 2)
}

@(test)
test_request_accounts_rejects_post_approval_signer_swap :: proc(t: ^testing.T) {
	c := post_approval_client(t, rpc.Mock_Transport{})
	defer client_destroy(&c)
	perms := origin_permissions_init()
	defer origin_permissions_destroy(&perms)
	caller := Wallet_Caller{origin = ORIGIN_A, permissions = &perms}
	state := Post_Approval_State{client = &c, swap_signer = true}
	client_set_approval_hook(&c, &state, post_approval_hook)
	result, err := wallet_handle_request_from(&c, caller, "eth_requestAccounts", "[]", context.allocator)
	expect_post_approval_error(t, err, EIP1193_UNAUTHORIZED)
	drop_result(result)
	_, has_grant := origin_permissions_lookup(&perms, ORIGIN_A)
	testing.expect(t, !has_grant)
}

PROOF_RECEIPT_WITHOUT_BLOCK_NUMBER :: `{"blockHash":"0x88e96d4537bea4d9c05d12549907b32561d3bf31f45aae734cdc119f13406cb6","contractAddress":null,"cumulativeGasUsed":"0x5208","effectiveGasPrice":"0x3b9aca00","from":"0xf39fd6e51aad88f6f4ce6ab8827279cfffb92266","gasUsed":"0x5208","logs":[],"status":"0x1","to":"0x70997970c51812dc3a010c7d01b50e0d17dc79c8","transactionHash":"0x5c504ed432cb51138bcf09aa5e8a410dd4a1e204ef84bfed1be16dfba1b22060","transactionIndex":"0x0","type":"0x2"}`

@(test)
test_wait_for_receipt_does_not_confirm_without_block_number :: proc(t: ^testing.T) {
	mock := rpc.Mock_Transport{entries = []rpc.Mock_Entry{
		{
			method   = "eth_getTransactionReceipt",
			params   = "",
			response = `{"jsonrpc":"2.0","id":1,"result":` + PROOF_RECEIPT_WITHOUT_BLOCK_NUMBER + `}`,
		},
		{
			method   = "eth_blockNumber",
			params   = "",
			response = `{"jsonrpc":"2.0","id":1,"result":"0x103a8b7"}`,
		},
	}}
	c := client_init(rpc.client_init(mock))
	defer client_destroy(&c)
	tx_hash := must_hash(SEND_TX_HASH)
	rec, err := wait_for_receipt(&c, tx_hash, 2, 30 * time.Millisecond, 2 * time.Millisecond, context.allocator)
	testing.expect(t, err != nil)
	if err != nil {
		testing.expect_value(t, error_code(err), EIP1193_INTERNAL_ERROR)
		e := err
		error_destroy(&e, context.allocator)
	} else {
		rpc.receipt_destroy(&rec, context.allocator)
	}
}

Nonpositive_Interval_State :: struct {
	mock:  rpc.Mock_Transport,
	calls: int,
}

@(private)
nonpositive_interval_send :: proc(user: rawptr, request: []u8, allocator: runtime.Allocator) -> ([]u8, rpc.Error) {
	st := cast(^Nonpositive_Interval_State)user
	st.calls += 1
	return rpc.transport_send(st.mock, request, allocator)
}

@(test)
test_wait_for_receipt_nonpositive_poll_interval_uses_default :: proc(t: ^testing.T) {
	null_receipt := rpc.Mock_Transport{entries = []rpc.Mock_Entry{
		{
			method   = "eth_getTransactionReceipt",
			params   = "",
			response = `{"jsonrpc":"2.0","id":1,"result":null}`,
		},
	}}
	state := Nonpositive_Interval_State{mock = null_receipt}
	transport := rpc.Transport(rpc.Custom_Transport{user = &state, send = nonpositive_interval_send})
	c := client_init(rpc.client_init(transport))
	defer client_destroy(&c)
	start := time.tick_now()
	_, err := wait_for_receipt(&c, must_hash(SEND_TX_HASH), 1, 30 * time.Millisecond, 0, context.allocator)
	elapsed := time.tick_since(start)
	testing.expect(t, err != nil)
	if err != nil {
		e := err
		error_destroy(&e, context.allocator)
	}
	testing.expect(t, elapsed >= 15 * time.Millisecond)
	testing.expect(t, state.calls >= 1 && state.calls <= 3)
}
