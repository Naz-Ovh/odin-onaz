package client

import "core:strings"
import "core:testing"
import eip712 "onaz:chain/evm/eip712"
import rpc "onaz:chain/evm/rpc"
import signer "onaz:chain/evm/signer"
import types "onaz:chain/evm/types"

MAIL_JSON :: `{"types":{"EIP712Domain":[{"name":"name","type":"string"},{"name":"version","type":"string"},{"name":"chainId","type":"uint256"},{"name":"verifyingContract","type":"address"}],"Person":[{"name":"name","type":"string"},{"name":"wallet","type":"address"}],"Mail":[{"name":"from","type":"Person"},{"name":"to","type":"Person"},{"name":"contents","type":"string"}]},"primaryType":"Mail","domain":{"name":"Ether Mail","version":"1","chainId":1,"verifyingContract":"0xCcCCccccCCCCcCCCCCCcCcCccCcCCCcCcccccccC"},"message":{"from":{"name":"Cow","wallet":"0xCD2a3d9F938E13CD947Ec05AbC7FE734Df8DD826"},"to":{"name":"Bob","wallet":"0xbBbBBBBbbBBBbbbBbbBbbbbBBbBbbbbBbBbbBBbB"},"contents":"Hello, Bob!"}}`

Approval_State :: struct {
	approve: bool,
	calls:   int,
}

@(private)
approval_hook :: proc(user: rawptr, req: Approval_Request) -> bool {
	st := cast(^Approval_State)user
	st.calls += 1
	return st.approve
}

@(private, require_results)
decode_signature_result :: proc(result: string, allocator := context.allocator) -> ([65]u8, bool) {
	out: [65]u8
	if len(result) < 4 || result[0] != '"' || result[len(result) - 1] != '"' {
		return out, false
	}
	data, err := rpc.parse_data_bytes(result[1:len(result) - 1], allocator)
	if err != nil {
		return out, false
	}
	defer delete(data, allocator)
	if len(data) != 65 {
		return out, false
	}
	copy(out[:], data)
	return out, true
}

@(test)
test_eip1193_personal_sign_approve_and_deny :: proc(t: ^testing.T) {
	local, lerr := signer.from_hex(ANVIL0_KEY)
	testing.expect_value(t, lerr, signer.Error.None)
	s: signer.Signer = local
	mock := rpc.Mock_Transport{}
	c := client_init(rpc.client_init(mock), s)
	defer client_destroy(&c)
	state := Approval_State{approve = false}
	client_set_approval_hook(&c, &state, approval_hook)
	params := `["0x68656c6c6f","` + ANVIL0_HEX + `"]`
	denied, deny_err := wallet_handle_request(&c, "personal_sign", params, context.allocator)
	testing.expect(t, deny_err != nil && len(denied) == 0)
	testing.expect(t, deny_err != nil)
	if deny_err != nil {
		testing.expect_value(t, error_code(deny_err), EIP1193_USER_REJECTED)
		error_destroy(&deny_err, context.allocator)
	}
	if len(denied) > 0 {
		delete(denied, context.allocator)
	}
	testing.expect_value(t, state.calls, 1)

	state.approve = true
	msg := []u8{'h', 'e', 'l', 'l', 'o'}
	want_sig, serr := signer.signer_sign_message(&c.signer.?, msg)
	testing.expect_value(t, serr, signer.Error.None)
	result, err := wallet_handle_request(&c, "personal_sign", params, context.allocator)
	testing.expect(t, err == nil)
	testing.expect_value(t, state.calls, 2)
	if err == nil {
		defer delete(result, context.allocator)
		got, ok := decode_signature_result(result, context.allocator)
		testing.expect(t, ok)
		want := types.signature_to_bytes65(want_sig, legacy_v = true)
		if ok {
			testing.expect(t, got == want)
		}
	} else {
		error_destroy(&err, context.allocator)
	}
}

@(test)
test_eip1193_sign_typed_data_v4_mail :: proc(t: ^testing.T) {
	local, lerr := signer.from_hex(ANVIL0_KEY)
	testing.expect_value(t, lerr, signer.Error.None)
	s: signer.Signer = local
	mock := rpc.Mock_Transport{entries = []rpc.Mock_Entry{
		{method = "eth_chainId", params = "", response = `{"jsonrpc":"2.0","id":1,"result":"0x1"}`},
	}}
	c := client_init(rpc.client_init(mock), s)
	defer client_destroy(&c)
	b := strings.builder_make(context.allocator)
	defer strings.builder_destroy(&b)
	strings.write_byte(&b, '[')
	rpc.write_json_string(&b, ANVIL0_HEX)
	strings.write_byte(&b, ',')
	rpc.write_json_string(&b, MAIL_JSON)
	strings.write_byte(&b, ']')
	params := strings.to_string(b)
	// With no approval hook the router must refuse (secure default).
	_, nerr := wallet_handle_request(&c, "eth_signTypedData_v4", params, context.allocator)
	testing.expect(t, nerr != nil)
	if nerr != nil {
		error_destroy(&nerr)
	}
	state := Approval_State{approve = true}
	client_set_approval_hook(&c, &state, approval_hook)
	result, err := wallet_handle_request(&c, "eth_signTypedData_v4", params, context.allocator)
	testing.expect(t, err == nil)
	testing.expect_value(t, state.calls, 1)
	if err == nil {
		defer delete(result, context.allocator)
		td, terr := eip712.parse_typed_data_json(transmute([]u8)string(MAIL_JSON), context.allocator)
		testing.expect_value(t, terr, eip712.Error.None)
		if terr == .None {
			defer eip712.typed_data_destroy(&td, context.allocator)
			hash, herr := eip712.typed_data_signing_hash(td, context.allocator)
			testing.expect_value(t, herr, eip712.Error.None)
			want_hash := must_hash("0xbe609aee343fb3c4b28e1df9e632fca64fcfaede20f02e86244efddf30957bd2")
			testing.expect(t, hash == want_hash)
			want_sig, serr := signer.signer_sign_typed_data(&c.signer.?, &td, context.allocator)
			testing.expect_value(t, serr, signer.Error.None)
			got, ok := decode_signature_result(result, context.allocator)
			testing.expect(t, ok)
			want := types.signature_to_bytes65(want_sig, legacy_v = true)
			if ok {
				testing.expect(t, got == want)
			}
		}
	} else {
		error_destroy(&err, context.allocator)
	}
}

@(test)
test_eip1193_unknown_method_pass_through_and_sign_opt_in :: proc(t: ^testing.T) {
	mock := rpc.Mock_Transport{entries = []rpc.Mock_Entry{
		{
			method   = "eth_blockNumber",
			params   = "[]",
			response = `{"jsonrpc":"2.0","id":1,"result":"0x10"}`,
		},
	}}
	c := client_init(rpc.client_init(mock))
	defer client_destroy(&c)
	_, unknown_err := wallet_handle_request(&c, "unknown_method", "[]", context.allocator)
	testing.expect(t, unknown_err != nil)
	if unknown_err != nil {
		testing.expect_value(t, error_code(unknown_err), EIP1193_UNSUPPORTED_METHOD)
		error_destroy(&unknown_err, context.allocator)
	}
	block, berr := wallet_handle_request(&c, "eth_blockNumber", "[]", context.allocator)
	testing.expect(t, berr == nil)
	if berr == nil {
		testing.expect_value(t, block, `"0x10"`)
		delete(block, context.allocator)
	} else {
		error_destroy(&berr, context.allocator)
	}

	local, lerr := signer.from_hex(ANVIL0_KEY)
	testing.expect_value(t, lerr, signer.Error.None)
	s: signer.Signer = local
	mock2 := rpc.Mock_Transport{}
	c2 := client_init(rpc.client_init(mock2), s)
	defer client_destroy(&c2)
	_, sign_err := wallet_handle_request(&c2, "eth_sign", "[]", context.allocator)
	testing.expect(t, sign_err != nil)
	if sign_err != nil {
		testing.expect_value(t, error_code(sign_err), EIP1193_UNSUPPORTED_METHOD)
		error_destroy(&sign_err, context.allocator)
	}
}

@(test)
test_eip1193_send_transaction :: proc(t: ^testing.T) {
	local, lerr := signer.from_hex(ANVIL0_KEY)
	testing.expect_value(t, lerr, signer.Error.None)
	s: signer.Signer = local
	mock := rpc.Mock_Transport{entries = []rpc.Mock_Entry{
		{method = "eth_chainId", params = "", response = `{"jsonrpc":"2.0","id":1,"result":"0x1"}`},
		{method = "eth_getTransactionCount", params = "", response = `{"jsonrpc":"2.0","id":1,"result":"0x2"}`},
		{method = "eth_feeHistory", params = "", response = `{"jsonrpc":"2.0","id":1,"result":{"oldestBlock":"0x1","baseFeePerGas":["0x64","0x64"],"gasUsedRatio":[0.5]}}`},
		{method = "eth_maxPriorityFeePerGas", params = "", response = `{"jsonrpc":"2.0","id":1,"result":"0x2"}`},
		{method = "eth_estimateGas", params = "", response = `{"jsonrpc":"2.0","id":1,"result":"0x5208"}`},
		{method = "eth_sendRawTransaction", params = "", response = `{"jsonrpc":"2.0","id":1,"result":"` + SEND_TX_HASH + `"}`},
	}}
	c := client_init(rpc.client_init(mock), s)
	defer client_destroy(&c)
	state := Approval_State{approve = true}
	client_set_approval_hook(&c, &state, approval_hook)
	params := `[{"to":"` + ANVIL1_HEX + `","value":"0x1"}]`
	result, err := wallet_handle_request(&c, "eth_sendTransaction", params, context.allocator)
	testing.expect(t, err == nil)
	testing.expect_value(t, state.calls, 1)
	if err == nil {
		testing.expect_value(t, result, `"` + SEND_TX_HASH + `"`)
		delete(result, context.allocator)
	} else {
		error_destroy(&err, context.allocator)
	}
	_, switch_err := wallet_handle_request(&c, "wallet_switchEthereumChain", `[{"chainId":"0x1"}]`, context.allocator)
	testing.expect(t, switch_err != nil)
	if switch_err != nil {
		testing.expect_value(t, error_code(switch_err), EIP1193_UNSUPPORTED_METHOD)
		error_destroy(&switch_err, context.allocator)
	}
}
