#+build js
package main

import "core:mem"
import client "onaz:chain/evm/client"
import tx "onaz:chain/evm/tx"
import types "onaz:chain/evm/types"

W7702_ENTRY_HEX :: "0x4337084d9e255ff0702461cf8895ce9e3b5ff108"
W7702_SENDER_HEX :: "0xf39fd6e51aad88f6f4ce6ab8827279cfffb92266"
W7702_DELEGATE_HEX :: "0x5fbdb2315678afecb367f032d93f642f64180aa3"
W7702_KNOWN_HASH_HEX :: "0x2e8ed91c9dcb9c2235a13d7cd5d9d983bf8ade245b3902c9feed69a5e52bb69a"
W7702_WIRE :: `[{"sender":"0xf39fd6e51aad88f6f4ce6ab8827279cfffb92266","nonce":"0x2a","factory":"0x7702","factoryData":"0xb1ab1a","callData":"0xdeadbeef","callGasLimit":"0x30d40","verificationGasLimit":"0x186a0","preVerificationGas":"0x5208","maxFeePerGas":"0x77359400","maxPriorityFeePerGas":"0x3b9aca00","signature":"0x0102030405","eip7702Auth":{"chainId":"0x539","address":"0x5fbdb2315678afecb367f032d93f642f64180aa3","nonce":"0x2","yParity":"0x0","r":"0x8812962756107260d0c7934e0ea656ede2f953f2250a406d34be2605499134b4","s":"0x43a2f470a01de2b68f4e9b31d7bef91188f1ab81fb95c732958398b17c7af8f6"}},"0x4337084d9e255ff0702461cf8895ce9e3b5ff108"]`
test_bundler_request_7702 :: proc(track: ^mem.Tracking_Allocator) {
	entry := addr_fixture(W7702_ENTRY_HEX, 2120)
	sender := addr_fixture(W7702_SENDER_HEX, 2121)
	delegate := addr_fixture(W7702_DELEGATE_HEX, 2122)
	// Test vector from account-abstraction v0.8.0 test/entrypoint-7702.test.ts.
	auth_r, rerr := types.u256_from_hex("0x8812962756107260d0c7934e0ea656ede2f953f2250a406d34be2605499134b4")
	check(rerr == types.Error.None, 2123)
	auth_s, serr := types.u256_from_hex("0x43a2f470a01de2b68f4e9b31d7bef91188f1ab81fb95c732958398b17c7af8f6")
	check(serr == types.Error.None, 2124)
	// Pre-verified fixture from the tagged authorization tuple: this keeps
	// the main aa_test build free of secp256k1. Production callers produce
	// this value with client.bundler_7702_verify_authorization, whose wasm
	// crypto case is built and measured separately.
	verified := client.Bundler_7702_Authorization{
		authorization = tx.Signed_Authorization{
			auth = tx.Authorization{chain_id = types.u256_from_u64(1337), address = delegate, nonce = 2},
			signature = types.Signature{r = auth_r, s = auth_s, y_parity = 0},
		},
		authority = sender,
	}
	init_code := [23]u8{
		0x77, 0x02, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
		0xb1, 0xab, 0x1a,
	}
	call_data := []u8{0xde, 0xad, 0xbe, 0xef}
	op := client.User_Operation{
		version                         = .V08,
		entry_point                     = entry,
		chain_id                        = types.u256_from_u64(1337),
		sender                          = sender,
		nonce                           = types.u256_from_u64(42),
		init_code                       = init_code[:],
		call_data                       = call_data,
		verification_gas_limit          = types.u256_from_u64(100000),
		call_gas_limit                  = types.u256_from_u64(200000),
		pre_verification_gas            = types.u256_from_u64(21000),
		max_priority_fee_per_gas        = types.u256_from_u64(1_000_000_000),
		max_fee_per_gas                 = types.u256_from_u64(2_000_000_000),
		eip7702                         = client.User_Operation_7702{delegate = delegate, verified = true},
		eip7702_auth                    = &verified,
	}
	hash, herr := client.user_operation_hash(&op)
	check(herr == .None, 2125)
	hash_buf: [66]u8
	check(types.hash_to_hex_buf(hash, &hash_buf) == W7702_KNOWN_HASH_HEX, 2126)
	sig := []u8{0x01, 0x02, 0x03, 0x04, 0x05}
	buf: [2048]u8
	size, sz_err := client.bundler_request_send_params_size(&op, sig)
	out, out_err := client.bundler_request_send_params_buf(&op, sig, buf[:])
	check(sz_err == nil && out_err == nil, 2127)
	check(size == len(W7702_WIRE) && len(out) == size, 2128)
	check(string(out) == W7702_WIRE, 2129)
	est_size, est_sz_err := client.bundler_request_estimate_params_size(&op, sig)
	check(est_sz_err == nil && est_size == size, 2130)
}

