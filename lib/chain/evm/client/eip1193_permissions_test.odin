package client

import "core:strings"
import "core:testing"
import rpc "onaz:chain/evm/rpc"
import signer "onaz:chain/evm/signer"

ORIGIN_A :: "https://a.example"
ORIGIN_B :: "https://b.example"
ANVIL1_KEY :: "59c6995e998f97a5a0044966f0945389dc9e86dae88c7a8412f4603b6b78690d"

Origin_Approval_State :: struct {
	approve:     bool,
	calls:       int,
	last_method: string,
	last_origin: string,
}

@(private)
origin_approval_hook :: proc(user: rawptr, req: Approval_Request) -> bool {
	st := cast(^Origin_Approval_State)user
	st.calls += 1
	st.last_method = req.method
	st.last_origin = req.origin
	return st.approve
}

@(private, require_results)
make_origin_client :: proc(t: ^testing.T, mock: rpc.Mock_Transport, key: string) -> Client {
	local, lerr := signer.from_hex(key)
	testing.expect_value(t, lerr, signer.Error.None)
	s: signer.Signer = local
	return client_init(rpc.client_init(mock), s)
}

@(private)
expect_origin_error :: proc(t: ^testing.T, err: Error, code: i64) {
	testing.expect(t, err != nil)
	if err != nil {
		testing.expect_value(t, error_code(err), code)
		e := err
		error_destroy(&e, context.allocator)
	}
}

@(private)
delete_origin_result :: proc(result: string) {
	if len(result) > 0 {
		delete(result, context.allocator)
	}
}

@(test)
test_origin_request_grant_and_isolation :: proc(t: ^testing.T) {
	mock := rpc.Mock_Transport{entries = []rpc.Mock_Entry{
		{method = "eth_chainId", params = "", response = `{"jsonrpc":"2.0","id":1,"result":"0x1"}`},
	}}
	c := make_origin_client(t, mock, ANVIL0_KEY)
	defer client_destroy(&c)
	perms := origin_permissions_init()
	defer origin_permissions_destroy(&perms)
	caller_a := Wallet_Caller{origin = ORIGIN_A, permissions = &perms}
	caller_b := Wallet_Caller{origin = ORIGIN_B, permissions = &perms}
	state := Origin_Approval_State{approve = false}
	client_set_approval_hook(&c, &state, origin_approval_hook)
	accounts0 := "[" + "\"" + ANVIL0_HEX + "\"" + "]"
	personal := `["0x68656c6c6f","` + ANVIL0_HEX + `"]`

	// Before any grant: accounts stay empty and signing never prompts.
	accts, aerr := wallet_handle_request_from(&c, caller_a, "eth_accounts", "[]", context.allocator)
	testing.expect(t, aerr == nil)
	testing.expect_value(t, accts, "[]")
	delete_origin_result(accts)
	_, serr := wallet_handle_request_from(&c, caller_a, "personal_sign", personal, context.allocator)
	expect_origin_error(t, serr, EIP1193_UNAUTHORIZED)
	testing.expect_value(t, state.calls, 0)

	// Denied requestAccounts records no grant.
	_, rerr := wallet_handle_request_from(&c, caller_a, "eth_requestAccounts", "[]", context.allocator)
	expect_origin_error(t, rerr, EIP1193_USER_REJECTED)
	testing.expect_value(t, state.calls, 1)
	testing.expect_value(t, state.last_method, "eth_requestAccounts")
	testing.expect_value(t, state.last_origin, ORIGIN_A)
	accts2, aerr2 := wallet_handle_request_from(&c, caller_a, "eth_accounts", "[]", context.allocator)
	testing.expect(t, aerr2 == nil)
	testing.expect_value(t, accts2, "[]")
	delete_origin_result(accts2)

	// Approved requestAccounts grants only this origin.
	state.approve = true
	granted, gerr := wallet_handle_request_from(&c, caller_a, "eth_requestAccounts", "[]", context.allocator)
	testing.expect(t, gerr == nil)
	testing.expect_value(t, granted, accounts0)
	delete_origin_result(granted)
	testing.expect_value(t, state.calls, 2)
	again, gerr2 := wallet_handle_request_from(&c, caller_a, "eth_requestAccounts", "[]", context.allocator)
	testing.expect(t, gerr2 == nil)
	testing.expect_value(t, again, accounts0)
	delete_origin_result(again)
	testing.expect_value(t, state.calls, 2)

	// The other origin is fully isolated: no accounts, no signing.
	b_accts, berr := wallet_handle_request_from(&c, caller_b, "eth_accounts", "[]", context.allocator)
	testing.expect(t, berr == nil)
	testing.expect_value(t, b_accts, "[]")
	delete_origin_result(b_accts)
	_, bserr := wallet_handle_request_from(&c, caller_b, "personal_sign", personal, context.allocator)
	expect_origin_error(t, bserr, EIP1193_UNAUTHORIZED)
	testing.expect_value(t, state.calls, 2)

	// A granted origin still prompts per signing request.
	sig, sig_err := wallet_handle_request_from(&c, caller_a, "personal_sign", personal, context.allocator)
	testing.expect(t, sig_err == nil)
	testing.expect_value(t, state.calls, 3)
	testing.expect_value(t, state.last_origin, ORIGIN_A)
	delete_origin_result(sig)
	tb := strings.builder_make(context.allocator)
	defer strings.builder_destroy(&tb)
	strings.write_byte(&tb, '[')
	rpc.write_json_string(&tb, ANVIL0_HEX)
	strings.write_byte(&tb, ',')
	rpc.write_json_string(&tb, MAIL_JSON)
	strings.write_byte(&tb, ']')
	typed_params := strings.to_string(tb)
	typed, terr := wallet_handle_request_from(&c, caller_a, "eth_signTypedData_v4", typed_params, context.allocator)
	testing.expect(t, terr == nil)
	testing.expect_value(t, state.calls, 4)
	delete_origin_result(typed)
}

@(test)
test_origin_revocation_and_rotation :: proc(t: ^testing.T) {
	c := make_origin_client(t, rpc.Mock_Transport{}, ANVIL0_KEY)
	defer client_destroy(&c)
	perms := origin_permissions_init()
	defer origin_permissions_destroy(&perms)
	caller_a := Wallet_Caller{origin = ORIGIN_A, permissions = &perms}
	state := Origin_Approval_State{approve = true}
	client_set_approval_hook(&c, &state, origin_approval_hook)
	personal := `["0x68656c6c6f","` + ANVIL0_HEX + `"]`

	// A grant for a different account does not authorize this signer.
	testing.expect(t, origin_permissions_grant(&perms, ORIGIN_A, must_addr(ANVIL1_HEX)) == nil)
	accts, aerr := wallet_handle_request_from(&c, caller_a, "eth_accounts", "[]", context.allocator)
	testing.expect(t, aerr == nil)
	testing.expect_value(t, accts, "[]")
	delete_origin_result(accts)
	_, serr := wallet_handle_request_from(&c, caller_a, "personal_sign", personal, context.allocator)
	expect_origin_error(t, serr, EIP1193_UNAUTHORIZED)
	testing.expect_value(t, state.calls, 0)

	// Re-requesting replaces the grant with the current signer account.
	granted, gerr := wallet_handle_request_from(&c, caller_a, "eth_requestAccounts", "[]", context.allocator)
	testing.expect(t, gerr == nil)
	testing.expect_value(t, granted, "[" + "\"" + ANVIL0_HEX + "\"" + "]")
	delete_origin_result(granted)
	testing.expect_value(t, state.calls, 1)

	// Rotating the signer invalidates the old grant on the same store.
	c2 := make_origin_client(t, rpc.Mock_Transport{}, ANVIL1_KEY)
	defer client_destroy(&c2)
	state2 := Origin_Approval_State{approve = true}
	client_set_approval_hook(&c2, &state2, origin_approval_hook)
	rot_accts, rerr := wallet_handle_request_from(&c2, caller_a, "eth_accounts", "[]", context.allocator)
	testing.expect(t, rerr == nil)
	testing.expect_value(t, rot_accts, "[]")
	delete_origin_result(rot_accts)
	rot_granted, rgerr := wallet_handle_request_from(&c2, caller_a, "eth_requestAccounts", "[]", context.allocator)
	testing.expect(t, rgerr == nil)
	testing.expect_value(t, rot_granted, "[" + "\"" + ANVIL1_HEX + "\"" + "]")
	delete_origin_result(rot_granted)
	testing.expect_value(t, state2.calls, 1)
	old_accts, oerr := wallet_handle_request_from(&c, caller_a, "eth_accounts", "[]", context.allocator)
	testing.expect(t, oerr == nil)
	testing.expect_value(t, old_accts, "[]")
	delete_origin_result(old_accts)

	// Revocation takes effect immediately and is idempotent-safe.
	testing.expect(t, origin_permissions_revoke(&perms, ORIGIN_A))
	testing.expect(t, !origin_permissions_revoke(&perms, ORIGIN_A))
	rev_accts, verr := wallet_handle_request_from(&c2, caller_a, "eth_accounts", "[]", context.allocator)
	testing.expect(t, verr == nil)
	testing.expect_value(t, rev_accts, "[]")
	delete_origin_result(rev_accts)
	testing.expect(t, origin_permissions_grant(&perms, "", must_addr(ANVIL0_HEX)) != nil)
}

@(test)
test_origin_invalid_callers_and_passthrough :: proc(t: ^testing.T) {
	mock := rpc.Mock_Transport{entries = []rpc.Mock_Entry{
		{method = "eth_chainId", params = "", response = `{"jsonrpc":"2.0","id":1,"result":"0x1"}`},
		{method = "eth_blockNumber", params = "[]", response = `{"jsonrpc":"2.0","id":1,"result":"0x10"}`},
		{method = "eth_sendRawTransaction", params = "", response = `{"jsonrpc":"2.0","id":1,"result":"` + SEND_TX_HASH + `"}`},
	}}
	c := make_origin_client(t, mock, ANVIL0_KEY)
	defer client_destroy(&c)
	c.switch_chain_enabled = true
	perms := origin_permissions_init()
	defer origin_permissions_destroy(&perms)
	valid := Wallet_Caller{origin = ORIGIN_A, permissions = &perms}
	invalids := []Wallet_Caller{
		{},
		{origin = ORIGIN_A},
		{permissions = &perms},
		{origin = "null", permissions = &perms},
		{origin = " " + ORIGIN_A, permissions = &perms},
		{origin = ORIGIN_A + " ", permissions = &perms},
	}
	for caller in invalids {
		_, err := wallet_handle_request_from(&c, caller, "eth_chainId", "[]", context.allocator)
		expect_origin_error(t, err, EIP1193_UNAUTHORIZED)
		_, err2 := wallet_handle_request_from(&c, caller, "eth_accounts", "[]", context.allocator)
		expect_origin_error(t, err2, EIP1193_UNAUTHORIZED)
	}

	// Safe public reads work with a valid caller and no grant.
	chain, cerr := wallet_handle_request_from(&c, valid, "eth_chainId", "[]", context.allocator)
	testing.expect(t, cerr == nil)
	testing.expect_value(t, chain, `"0x1"`)
	delete_origin_result(chain)
	block, berr := wallet_handle_request_from(&c, valid, "eth_blockNumber", "[]", context.allocator)
	testing.expect(t, berr == nil)
	testing.expect_value(t, block, `"0x10"`)
	delete_origin_result(block)

	// Everything non-read is refused in origin mode, never passed on.
	blocked := []string{"eth_sendRawTransaction", "eth_signTypedData", "eth_signTypedData_v3", "eth_signTransaction", "eth_subscribe", "eth_newFilter"}
	for method in blocked {
		_, err := wallet_handle_request_from(&c, valid, method, `["0x00"]`, context.allocator)
		expect_origin_error(t, err, EIP1193_UNSUPPORTED_METHOD)
	}
	_, werr := wallet_handle_request_from(&c, valid, "wallet_requestPermissions", "[]", context.allocator)
	expect_origin_error(t, werr, EIP1193_UNSUPPORTED_METHOD)
	_, serr := wallet_handle_request_from(&c, valid, "wallet_switchEthereumChain", `[{"chainId":"0x89"}]`, context.allocator)
	expect_origin_error(t, serr, EIP1193_UNSUPPORTED_METHOD)

	// Legacy trusted-local mode keeps the unrestricted passthrough.
	raw, rerr := wallet_handle_request(&c, "eth_sendRawTransaction", `["0x00"]`, context.allocator)
	testing.expect(t, rerr == nil)
	testing.expect_value(t, raw, "\""+SEND_TX_HASH+"\"")
	delete_origin_result(raw)
}

@(test)
test_origin_send_transaction_requires_grant :: proc(t: ^testing.T) {
	mock := rpc.Mock_Transport{entries = []rpc.Mock_Entry{
		{method = "eth_chainId", params = "", response = `{"jsonrpc":"2.0","id":1,"result":"0x1"}`},
		{method = "eth_getTransactionCount", params = "", response = `{"jsonrpc":"2.0","id":1,"result":"0x2"}`},
		{method = "eth_feeHistory", params = "", response = `{"jsonrpc":"2.0","id":1,"result":{"oldestBlock":"0x1","baseFeePerGas":["0x64","0x64"],"gasUsedRatio":[0.5]}}`},
		{method = "eth_maxPriorityFeePerGas", params = "", response = `{"jsonrpc":"2.0","id":1,"result":"0x2"}`},
		{method = "eth_estimateGas", params = "", response = `{"jsonrpc":"2.0","id":1,"result":"0x5208"}`},
		{method = "eth_sendRawTransaction", params = "", response = `{"jsonrpc":"2.0","id":1,"result":"` + SEND_TX_HASH + `"}`},
	}}
	c := make_origin_client(t, mock, ANVIL0_KEY)
	defer client_destroy(&c)
	perms := origin_permissions_init()
	defer origin_permissions_destroy(&perms)
	caller_a := Wallet_Caller{origin = ORIGIN_A, permissions = &perms}
	state := Origin_Approval_State{approve = true}
	client_set_approval_hook(&c, &state, origin_approval_hook)
	params := `[{"to":"` + ANVIL1_HEX + `","value":"0x1"}]`

	// Without a grant the request is unauthorized and never prompts.
	_, err := wallet_handle_request_from(&c, caller_a, "eth_sendTransaction", params, context.allocator)
	expect_origin_error(t, err, EIP1193_UNAUTHORIZED)
	testing.expect_value(t, state.calls, 0)

	// After granting, the transaction prompts with the caller origin.
	granted, gerr := wallet_handle_request_from(&c, caller_a, "eth_requestAccounts", "[]", context.allocator)
	testing.expect(t, gerr == nil)
	delete_origin_result(granted)
	result, terr := wallet_handle_request_from(&c, caller_a, "eth_sendTransaction", params, context.allocator)
	testing.expect(t, terr == nil)
	testing.expect_value(t, result, "\""+SEND_TX_HASH+"\"")
	delete_origin_result(result)
	testing.expect_value(t, state.calls, 2)
	testing.expect_value(t, state.last_method, "eth_sendTransaction")
	testing.expect_value(t, state.last_origin, ORIGIN_A)

	// Revoking blocks submission again without a prompt.
	testing.expect(t, origin_permissions_revoke(&perms, ORIGIN_A))
	_, rerr := wallet_handle_request_from(&c, caller_a, "eth_sendTransaction", params, context.allocator)
	expect_origin_error(t, rerr, EIP1193_UNAUTHORIZED)
	testing.expect_value(t, state.calls, 2)
}
