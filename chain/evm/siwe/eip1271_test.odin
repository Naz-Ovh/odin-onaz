package siwe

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
