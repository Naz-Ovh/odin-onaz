#+build js
package main

import client "onaz:chain/evm/client"
import tx "onaz:chain/evm/tx"
import types "onaz:chain/evm/types"

V07_ENTRY_HEX :: "0x0000000071727de22e5e9d8baf0edac6f37da032"
V08_ENTRY_HEX :: "0x4337084d9e255ff0702461cf8895ce9e3b5ff108"
SENDER_HEX :: "0x1111111111111111111111111111111111111111"
PAYMASTER_HEX :: "0x2222222222222222222222222222222222222222"
W7702_SENDER_HEX :: "0xf39fd6e51aad88f6f4ce6ab8827279cfffb92266"
W7702_DELEGATE_HEX :: "0x5fbdb2315678afecb367f032d93f642f64180aa3"
W7702_AUTH_R_HEX :: "0x8812962756107260d0c7934e0ea656ede2f953f2250a406d34be2605499134b4"
W7702_AUTH_S_HEX :: "0x43a2f470a01de2b68f4e9b31d7bef91188f1ab81fb95c732958398b17c7af8f6"

V07_HASH_HEX :: "0xe595fd46b5d04360325cc38a750aa10f32a3a745f04a31c7950c180e478276c5"
V08_HASH_HEX :: "0xc1b7007fc850dfc47be005a72f1f383176cf13a6bba9cfd0f3de73e881d9f317"
W7702_HASH_HEX :: "0x2e8ed91c9dcb9c2235a13d7cd5d9d983bf8ade245b3902c9feed69a5e52bb69a"

@(private, require_results)
bt_addr :: proc(hex: string) -> types.Address {
	addr, err := types.address_from_hex(hex)
	if err != types.Error.None {
		return {}
	}
	return addr
}

@(private, require_results)
bt_hash :: proc(hex: string) -> types.Hash {
	h, err := types.hash_from_hex(hex)
	if err != types.Error.None {
		return {}
	}
	return h
}

// bt_init_operations fills the stable v0.7 and v0.8 fixture operations.
@(private)
bt_init_operations :: proc(s: ^Test_State) {
	s.v07_call_data = {0xde, 0xad, 0xbe, 0xef}
	s.v08_pm_data = {0xca, 0xfe}
	s.sig = {0x01, 0x02, 0x03, 0x04, 0x05}
	s.w7702_call_data = {0xde, 0xad, 0xbe, 0xef}

	entry07 := bt_addr(V07_ENTRY_HEX)
	entry08 := bt_addr(V08_ENTRY_HEX)
	sender := bt_addr(SENDER_HEX)
	paymaster := bt_addr(PAYMASTER_HEX)

	s.target_v07 = client.Bundler_Entry_Point{
		version     = .V07,
		entry_point = entry07,
		chain_id    = types.u256_from_u64(1),
		verified    = true,
	}
	s.target_v08 = client.Bundler_Entry_Point{
		version     = .V08,
		entry_point = entry08,
		chain_id    = types.u256_from_u64(31337),
		verified    = true,
	}
	s.target_7702 = client.Bundler_Entry_Point{
		version     = .V08,
		entry_point = entry08,
		chain_id    = types.u256_from_u64(1337),
		verified    = true,
	}

	s.op_v07 = client.User_Operation{
		version                  = .V07,
		entry_point              = entry07,
		chain_id                 = types.u256_from_u64(1),
		sender                   = sender,
		nonce                    = types.u256_from_u64(42),
		call_data                = s.v07_call_data[:],
		verification_gas_limit   = types.u256_from_u64(100000),
		call_gas_limit           = types.u256_from_u64(200000),
		pre_verification_gas     = types.u256_from_u64(21000),
		max_priority_fee_per_gas = types.u256_from_u64(1_000_000_000),
		max_fee_per_gas          = types.u256_from_u64(2_000_000_000),
	}
	s.op_v08 = client.User_Operation{
		version                  = .V08,
		entry_point              = entry08,
		chain_id                 = types.u256_from_u64(31337),
		sender                   = sender,
		nonce                    = types.u256_from_u64(42),
		call_data                = s.v07_call_data[:],
		verification_gas_limit   = types.u256_from_u64(100000),
		call_gas_limit           = types.u256_from_u64(200000),
		pre_verification_gas     = types.u256_from_u64(21000),
		max_priority_fee_per_gas = types.u256_from_u64(1_000_000_000),
		max_fee_per_gas          = types.u256_from_u64(2_000_000_000),
	}
	s.op_v08.paymaster = paymaster
	s.op_v08.paymaster_verification_gas_limit = types.u256_from_u64(30000)
	s.op_v08.paymaster_post_op_gas_limit = types.u256_from_u64(40000)
	s.op_v08.paymaster_data = s.v08_pm_data[:]
}

// bt_init_7702_op fills the pre-verified EIP-7702 fixture operation.
@(private)
bt_init_7702_op :: proc(s: ^Test_State) {
	s.w7702_init_code = {
		0x77, 0x02, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
		0xb1, 0xab, 0x1a,
	}
	entry08 := bt_addr(V08_ENTRY_HEX)
	w7702_sender := bt_addr(W7702_SENDER_HEX)
	delegate := bt_addr(W7702_DELEGATE_HEX)
	auth_r, rerr := types.u256_from_hex(W7702_AUTH_R_HEX)
	if rerr != types.Error.None {
		return
	}
	auth_s, serr := types.u256_from_hex(W7702_AUTH_S_HEX)
	if serr != types.Error.None {
		return
	}
	s.auth_7702 = client.Bundler_7702_Authorization{
		authorization = tx.Signed_Authorization{
			auth = tx.Authorization{
				chain_id = types.u256_from_u64(1337),
				address  = delegate,
				nonce    = 2,
			},
			signature = types.Signature{r = auth_r, s = auth_s, y_parity = 0},
		},
		authority = w7702_sender,
	}
	s.op_7702 = client.User_Operation{
		version                  = .V08,
		entry_point              = entry08,
		chain_id                 = types.u256_from_u64(1337),
		sender                   = w7702_sender,
		nonce                    = types.u256_from_u64(42),
		init_code                = s.w7702_init_code[:],
		call_data                = s.w7702_call_data[:],
		verification_gas_limit   = types.u256_from_u64(100000),
		call_gas_limit           = types.u256_from_u64(200000),
		pre_verification_gas     = types.u256_from_u64(21000),
		max_priority_fee_per_gas = types.u256_from_u64(1_000_000_000),
		max_fee_per_gas          = types.u256_from_u64(2_000_000_000),
		eip7702                  = client.User_Operation_7702{delegate = delegate, verified = true},
		eip7702_auth             = &s.auth_7702,
	}
}

// bt_init_queries binds the stable operations to estimate and send queries.
@(private)
bt_init_queries :: proc(s: ^Test_State) {
	s.q_est_v07 = client.Bundler_Estimate_Query{
		target    = s.target_v07,
		op        = &s.op_v07,
		signature = s.sig[:],
	}
	s.q_est_v08 = client.Bundler_Estimate_Query{
		target    = s.target_v08,
		op        = &s.op_v08,
		signature = s.sig[:],
	}
	s.q_est_7702 = client.Bundler_Estimate_Query{
		target    = s.target_7702,
		op        = &s.op_7702,
		signature = s.sig[:],
	}
	s.q_send_v07 = client.Bundler_Send_Query{
		target    = s.target_v07,
		op        = &s.op_v07,
		signature = s.sig[:],
	}
	s.q_send_v08 = client.Bundler_Send_Query{
		target    = s.target_v08,
		op        = &s.op_v08,
		signature = s.sig[:],
	}
	s.q_send_7702 = client.Bundler_Send_Query{
		target    = s.target_7702,
		op        = &s.op_7702,
		signature = s.sig[:],
	}
}

@(private)
bt_init_data :: proc(s: ^Test_State) {
	bt_init_operations(s)
	bt_init_7702_op(s)
	bt_init_queries(s)
}

@(private, require_results)
bt_tracker_identity :: proc(sel: i32) -> (types.Hash, types.Address, types.Address, bool) {
	switch sel {
	case 0:
		return bt_hash(V07_HASH_HEX), bt_addr(V07_ENTRY_HEX), bt_addr(SENDER_HEX), true
	case 1:
		return bt_hash(V08_HASH_HEX), bt_addr(V08_ENTRY_HEX), bt_addr(SENDER_HEX), true
	case 2:
		return bt_hash(W7702_HASH_HEX), bt_addr(V08_ENTRY_HEX), bt_addr(W7702_SENDER_HEX), true
	}
	return {}, {}, {}, false
}
