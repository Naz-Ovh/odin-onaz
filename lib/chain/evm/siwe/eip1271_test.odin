package siwe

import "core:strings"
import "core:testing"
import "core:time"
import client "onaz:chain/evm/client"
import rpc "onaz:chain/evm/rpc"
import signer "onaz:chain/evm/signer"
import types "onaz:chain/evm/types"

CONTRACT_ADDRESS_HEX :: "0x5aAeb6053F3E94C9b9A09f33669435E7Ef1BeAed"
EIP1271_MAGIC_RETURN :: "0x1626ba7e00000000000000000000000000000000000000000000000000000000"
EIP1271_WRONG_RETURN :: "0xdeadbeef00000000000000000000000000000000000000000000000000000000"

@(private, require_results)
contract_message :: proc(t: ^testing.T) -> (Message, types.Address) {
	addr, aerr := types.address_from_hex(CONTRACT_ADDRESS_HEX)
	testing.expect_value(t, aerr, types.Error.None)
	msg := Message{
		scheme          = "https",
		domain          = "example.com",
		address         = addr,
		statement       = "Sign in to the test app.",
		uri             = "https://example.com/login",
		version         = "1",
		chain_id        = 1,
		nonce           = "32891756",
		issued_at       = "2021-09-30T16:25:24Z",
		expiration_time = "2021-09-30T17:25:24Z",
	}
	return msg, addr
}

@(test)
test_eip1271_contract_signature_magic :: proc(t: ^testing.T) {
	msg, addr := contract_message(t)
	text, ferr := format(msg, context.allocator)
	testing.expect_value(t, ferr, Error.None)
	defer delete(text, context.allocator)
	s := make_anvil_signer(t)
	defer signer.signer_destroy(&s)
	sig, serr := sign(&s, msg, context.allocator)
	testing.expect_value(t, serr, Error.None)
	if serr != .None {
		return
	}
	mock := rpc.Mock_Transport{entries = []rpc.Mock_Entry{
		{
			method   = "eth_getCode",
			params   = "",
			response = `{"jsonrpc":"2.0","id":1,"result":"0x6080604052"}`,
		},
		{
			method   = "eth_call",
			params   = "",
			response = "{\"jsonrpc\":\"2.0\",\"id\":1,\"result\":\"" + EIP1271_MAGIC_RETURN + "\"}",
		},
	}}
	c := client.client_init(rpc.client_init(mock))
	defer client.client_destroy(&c)
	sig65 := types.signature_to_bytes65(sig, legacy_v = true)
	now := time.unix(1633019124, 0)
	opts := Verify_Options{domain = "example.com", nonce = "32891756", scheme = "https", chain_id = 1, address = addr}
	testing.expect_value(t, verify_with_client(&c, text, sig65[:], now, opts, context.allocator), Error.None)
	testing.expect_value(t, verify_with_client_signature(&c, text, sig, now, opts, context.allocator), Error.None)
	// Claim checks still run before the contract RPC call.
	wrong_domain := opts
	wrong_domain.domain = "evil.example"
	testing.expect_value(t, verify_with_client(&c, text, sig65[:], now, wrong_domain, context.allocator), .Domain_Mismatch)
}

@(test)
test_eip1271_contract_signature_wrong_return :: proc(t: ^testing.T) {
	msg, _ := contract_message(t)
	text, ferr := format(msg, context.allocator)
	testing.expect_value(t, ferr, Error.None)
	defer delete(text, context.allocator)
	s := make_anvil_signer(t)
	defer signer.signer_destroy(&s)
	sig, serr := sign(&s, msg, context.allocator)
	testing.expect_value(t, serr, Error.None)
	if serr != .None {
		return
	}
	mock := rpc.Mock_Transport{entries = []rpc.Mock_Entry{
		{
			method   = "eth_getCode",
			params   = "",
			response = `{"jsonrpc":"2.0","id":1,"result":"0x6080604052"}`,
		},
		{
			method   = "eth_call",
			params   = "",
			response = "{\"jsonrpc\":\"2.0\",\"id\":1,\"result\":\"" + EIP1271_WRONG_RETURN + "\"}",
		},
	}}
	c := client.client_init(rpc.client_init(mock))
	defer client.client_destroy(&c)
	sig65 := types.signature_to_bytes65(sig, legacy_v = true)
	now := time.unix(1633019124, 0)
	opts := Verify_Options{domain = "example.com", nonce = "32891756"}
	testing.expect_value(t, verify_with_client(&c, text, sig65[:], now, opts, context.allocator), .Invalid_Signature)
}

@(test)
test_eip1271_eoa_path_unchanged :: proc(t: ^testing.T) {
	msg, addr := anvil_message(t)
	text, ferr := format(msg, context.allocator)
	testing.expect_value(t, ferr, Error.None)
	defer delete(text, context.allocator)
	s := make_anvil_signer(t)
	defer signer.signer_destroy(&s)
	sig, serr := sign(&s, msg, context.allocator)
	testing.expect_value(t, serr, Error.None)
	if serr != .None {
		return
	}
	// No code: eth_call is deliberately absent, so verify_with_client
	// must take the EOA recovery path without calling the contract.
	mock := rpc.Mock_Transport{entries = []rpc.Mock_Entry{
		{
			method   = "eth_getCode",
			params   = "",
			response = `{"jsonrpc":"2.0","id":1,"result":"0x"}`,
		},
	}}
	c := client.client_init(rpc.client_init(mock))
	defer client.client_destroy(&c)
	sig65 := types.signature_to_bytes65(sig, legacy_v = true)
	now := time.unix(1633019124, 0)
	opts := Verify_Options{domain = "example.com", nonce = "32891756", scheme = "https", chain_id = 1, address = addr}
	testing.expect_value(t, verify_with_client(&c, text, sig65[:], now, opts, context.allocator), Error.None)
	// Wrong signature length is rejected before recovery.
	short_sig := sig65[:64]
	testing.expect_value(t, verify_with_client(&c, text, short_sig, now, opts, context.allocator), .Invalid_Signature)
	// Tampered signature still reports the EOA mismatch.
	tampered := sig
	tampered.r.limbs[0] ~= 1
	err := verify_with_client_signature(&c, text, tampered, now, opts, context.allocator)
	testing.expect(t, err == .Invalid_Signature || err == .Signature_Mismatch)
}

@(test)
test_eip1271_result_decoder_strict :: proc(t: ^testing.T) {
	valid_buf: [32]u8
	_, verr := types.hex_decode_buf(EIP1271_MAGIC_RETURN[2:], valid_buf[:])
	testing.expect_value(t, verr, types.Error.None)
	testing.expect_value(t, eip1271_decode_result_bytes(valid_buf[:]), EIP1271_Result_Status.Valid)

	wrong_buf: [32]u8
	_, werr := types.hex_decode_buf(EIP1271_WRONG_RETURN[2:], wrong_buf[:])
	testing.expect_value(t, werr, types.Error.None)
	testing.expect_value(t, eip1271_decode_result_bytes(wrong_buf[:]), .Invalid_Signature)

	bad_lengths := [?]int{0, 4, 31, 33, 64}
	for n in bad_lengths {
		if n <= len(valid_buf) {
			testing.expect_value(t, eip1271_decode_result_bytes(valid_buf[:n]), .Invalid_Length)
		}
	}
	over_buf: [64]u8
	copy(over_buf[:], valid_buf[:])
	testing.expect_value(t, eip1271_decode_result_bytes(over_buf[:]), .Invalid_Length)

	bad_pad := valid_buf
	bad_pad[4] = 1
	testing.expect_value(t, eip1271_decode_result_bytes(bad_pad[:]), .Invalid_Padding)
	bad_pad = valid_buf
	bad_pad[31] = 1
	testing.expect_value(t, eip1271_decode_result_bytes(bad_pad[:]), .Invalid_Padding)
}

@(test)
test_eip1271_malformed_response_and_rpc_error :: proc(t: ^testing.T) {
	sig := []u8{1, 2, 3}
	hash: types.Hash
	addr: types.Address
	cases := [?]struct {
		result: string,
		want:   Error,
	}{
		{`"0x"`, .Malformed_Response},
		{`"0x1626ba7e"`, .Malformed_Response},
		{`"0x1626ba7e000000000000000000000000000000000000000000000000000000"`, .Malformed_Response},
		{`"0x1626ba7e0000000000000000000000000000000000000000000000000000000000"`, .Malformed_Response},
		{`"0x1626ba7e000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000"`, .Malformed_Response},
		{`"0x1626ba7e00000000000000000000000000000000000000000000000000000001"`, .Malformed_Response},
		{`"` + EIP1271_WRONG_RETURN + `"`, .Invalid_Signature},
		{`"` + EIP1271_MAGIC_RETURN + `"`, .None},
	}
	b := strings.builder_make(context.allocator)
	defer strings.builder_destroy(&b)
	for c in cases {
		strings.builder_reset(&b)
		strings.write_string(&b, `{"jsonrpc":"2.0","id":1,"result":`)
		strings.write_string(&b, c.result)
		strings.write_byte(&b, '}')
		response := strings.to_string(b)
		mock := rpc.Mock_Transport{entries = []rpc.Mock_Entry{
			{method = "eth_call", params = "", response = response},
		}}
		cl := client.client_init(rpc.client_init(mock))
		got := verify_eip1271(&cl, addr, hash, sig, context.allocator)
		client.client_destroy(&cl)
		testing.expect_value(t, got, c.want)
	}
	rpc_err_resp := `{"jsonrpc":"2.0","id":1,"error":{"code":-32000,"message":"boom"}}`
	mock_err := rpc.Mock_Transport{entries = []rpc.Mock_Entry{
		{method = "eth_call", params = "", response = rpc_err_resp},
	}}
	c_err := client.client_init(rpc.client_init(mock_err))
	defer client.client_destroy(&c_err)
	testing.expect_value(t, verify_eip1271(&c_err, addr, hash, sig, context.allocator), .Rpc_Error)
}
