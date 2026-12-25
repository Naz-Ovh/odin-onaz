package client

import "base:runtime"
import "core:mem"
import "core:strings"
import "core:testing"
import rpc "onaz:chain/evm/rpc"
import tx "onaz:chain/evm/tx"
import types "onaz:chain/evm/types"
import secp256k1 "onaz:crypto/secp256k1"

// EIP-7702 bundler request fixtures and known-answer tests.
// The signed authorization tuple is copied verbatim from the tagged
// eth-infinitism/account-abstraction v0.8.0 test suite,
// test/entrypoint-7702.test.ts:86-95 (chainId 0x539, delegate
// 0x5fbdb2315678afecb367f032d93f642f64180aa3, nonce 0x2, yParity 0,
// r 0x881296..., s 0x43a2f4...), signed by the Anvil account #0 key.
// B7702_KNOWN_HASH was computed from the v0.8.0 test helper
// test/UserOp.ts getUserOpHashWithEip7702 (updateUserOpForEip7702Hash:
// delegate || initCode[20:], then EIP-712 PackedUserOperation) with
// ethers 6 ABI encoding.

@(private)
B7702_DELEGATE_HEX :: "0x5fbdb2315678afecb367f032d93f642f64180aa3"
@(private)
B7702_SENDER_HEX :: "0xf39fd6e51aad88f6f4ce6ab8827279cfffb92266"
@(private)
B7702_ENTRY_HEX :: "0x4337084d9e255ff0702461cf8895ce9e3b5ff108"
@(private)
B7702_AUTH_R_HEX :: "0x8812962756107260d0c7934e0ea656ede2f953f2250a406d34be2605499134b4"
@(private)
B7702_AUTH_S_HEX :: "0x43a2f470a01de2b68f4e9b31d7bef91188f1ab81fb95c732958398b17c7af8f6"
@(private)
B7702_KNOWN_HASH_HEX :: "0x2e8ed91c9dcb9c2235a13d7cd5d9d983bf8ade245b3902c9feed69a5e52bb69a"
@(private)
B7702_SIGNATURE := [5]u8{0x01, 0x02, 0x03, 0x04, 0x05}
@(private)
B7702_CALL_DATA := [4]u8{0xde, 0xad, 0xbe, 0xef}
@(private)
B7702_INIT_CODE := [23]u8{0x77, 0x02, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0xb1, 0xab, 0x1a}
@(private)
B7702_WITH_AUTH_JSON :: `[{"sender":"0xf39fd6e51aad88f6f4ce6ab8827279cfffb92266","nonce":"0x2a","factory":"0x7702","factoryData":"0xb1ab1a","callData":"0xdeadbeef","callGasLimit":"0x30d40","verificationGasLimit":"0x186a0","preVerificationGas":"0x5208","maxFeePerGas":"0x77359400","maxPriorityFeePerGas":"0x3b9aca00","signature":"0x0102030405","eip7702Auth":{"chainId":"0x539","address":"0x5fbdb2315678afecb367f032d93f642f64180aa3","nonce":"0x2","yParity":"0x0","r":"0x8812962756107260d0c7934e0ea656ede2f953f2250a406d34be2605499134b4","s":"0x43a2f470a01de2b68f4e9b31d7bef91188f1ab81fb95c732958398b17c7af8f6"}},"0x4337084d9e255ff0702461cf8895ce9e3b5ff108"]`
@(private)
B7702_WITHOUT_AUTH_JSON :: `[{"sender":"0xf39fd6e51aad88f6f4ce6ab8827279cfffb92266","nonce":"0x2a","factory":"0x7702","factoryData":"0xb1ab1a","callData":"0xdeadbeef","callGasLimit":"0x30d40","verificationGasLimit":"0x186a0","preVerificationGas":"0x5208","maxFeePerGas":"0x77359400","maxPriorityFeePerGas":"0x3b9aca00","signature":"0x0102030405"},"0x4337084d9e255ff0702461cf8895ce9e3b5ff108"]`

@(private)
b7702_addr :: proc(t: ^testing.T, hex: string) -> types.Address {
	addr, err := types.address_from_hex(hex)
	testing.expect_value(t, err, types.Error.None)
	return addr
}

@(private)
b7702_u256 :: proc(t: ^testing.T, hex: string) -> types.U256 {
	v, err := types.u256_from_hex(hex)
	testing.expect_value(t, err, types.Error.None)
	return v
}

@(private)
b7702_sample_auth :: proc(t: ^testing.T) -> tx.Signed_Authorization {
	return tx.Signed_Authorization{
		auth = tx.Authorization{
			chain_id = types.u256_from_u64(1337),
			address  = b7702_addr(t, B7702_DELEGATE_HEX),
			nonce    = 2,
		},
		signature = types.Signature{
			r        = b7702_u256(t, B7702_AUTH_R_HEX),
			s        = b7702_u256(t, B7702_AUTH_S_HEX),
			y_parity = 0,
		},
	}
}

@(private)
b7702_op :: proc(t: ^testing.T, auth: ^Bundler_7702_Authorization) -> User_Operation {
	return User_Operation{
		version                         = .V08,
		entry_point                     = b7702_addr(t, B7702_ENTRY_HEX),
		chain_id                        = types.u256_from_u64(1337),
		sender                          = b7702_addr(t, B7702_SENDER_HEX),
		nonce                           = types.u256_from_u64(42),
		init_code                       = B7702_INIT_CODE[:],
		call_data                       = B7702_CALL_DATA[:],
		verification_gas_limit          = types.u256_from_u64(100000),
		call_gas_limit                  = types.u256_from_u64(200000),
		pre_verification_gas            = types.u256_from_u64(21000),
		max_fee_per_gas                 = types.u256_from_u64(2_000_000_000),
		max_priority_fee_per_gas        = types.u256_from_u64(1_000_000_000),
		eip7702                         = User_Operation_7702{
			delegate = b7702_addr(t, B7702_DELEGATE_HEX),
			verified = true,
		},
		eip7702_auth                    = auth,
	}
}

@(private)
b7702_ctx :: proc(t: ^testing.T) -> (secp256k1.Context, bool) {
	if !secp256k1.SECP256K1_SUPPORTED {
		return {}, false
	}
	ctx, err := secp256k1.context_create()
	testing.expect_value(t, err, secp256k1.Error.None)
	return ctx, err == .None
}

@(private)
b7702_verified :: proc(
	t: ^testing.T,
	ctx: ^secp256k1.Context,
	auth: tx.Signed_Authorization,
) -> Bundler_7702_Authorization {
	verified, verr := bundler_7702_verify_authorization(ctx, auth)
	testing.expect_value(t, verr, User_Operation_Error.None)
	return verified
}

@(test)
test_bundler_7702_known_answer_and_exact_json :: proc(t: ^testing.T) {
	ctx, ok := b7702_ctx(t)
	if !ok {
		return
	}
	defer secp256k1.context_destroy(&ctx)
	// Recovery happens once in the public verifier; the encoder only reads
	// the stored verified value and allocates nothing.
	verified := b7702_verified(t, &ctx, b7702_sample_auth(t))
	testing.expect_value(t, verified.authority, b7702_addr(t, B7702_SENDER_HEX))
	op := b7702_op(t, &verified)
	hash, herr := user_operation_hash(&op)
	testing.expect_value(t, herr, User_Operation_Error.None)
	hex_buf: [66]u8
	testing.expect_value(t, types.hash_to_hex_buf(hash, &hex_buf), B7702_KNOWN_HASH_HEX)

	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	tracked := mem.tracking_allocator(&track)
	old_allocator := context.allocator
	context.allocator = tracked
	defer context.allocator = old_allocator
	buf: [2048]u8
	est_size, est_sz_err := bundler_request_estimate_params_size(&op, B7702_SIGNATURE[:])
	est_out, est_err := bundler_request_estimate_params_buf(&op, B7702_SIGNATURE[:], buf[:])
	send_size, send_sz_err := bundler_request_send_params_size(&op, B7702_SIGNATURE[:])
	send_out, send_err := bundler_request_send_params_buf(&op, B7702_SIGNATURE[:], buf[:])
	testing.expect(t, est_sz_err == nil && est_err == nil && send_sz_err == nil && send_err == nil)
	testing.expect_value(t, est_size, len(B7702_WITH_AUTH_JSON))
	testing.expect_value(t, send_size, len(B7702_WITH_AUTH_JSON))
	testing.expect_value(t, string(est_out), B7702_WITH_AUTH_JSON)
	testing.expect_value(t, string(send_out), B7702_WITH_AUTH_JSON)
	testing.expect_value(t, track.total_allocation_count, i64(0))
	testing.expect_value(t, track.current_memory_allocated, i64(0))

	// A marker and verified delegate without an authorization omit eip7702Auth.
	no_auth := op
	no_auth.eip7702_auth = nil
	no_auth_size, no_auth_sz_err := bundler_request_send_params_size(&no_auth, B7702_SIGNATURE[:])
	no_auth_out, no_auth_err := bundler_request_send_params_buf(
		&no_auth, B7702_SIGNATURE[:], buf[:],
	)
	testing.expect(t, no_auth_sz_err == nil && no_auth_err == nil)
	testing.expect_value(t, no_auth_size, len(B7702_WITHOUT_AUTH_JSON))
	testing.expect_value(t, string(no_auth_out), B7702_WITHOUT_AUTH_JSON)
	no_auth_hash, no_auth_herr := user_operation_hash(&no_auth)
	testing.expect(t, no_auth_herr == .None && no_auth_hash == hash)
	testing.expect_value(t, track.total_allocation_count, i64(0))

	// ERC-7769 allows eip7702Auth without the factory marker; no delegate
	// hash check applies then and no factory fields are emitted.
	plain := op
	plain.init_code = nil
	plain.eip7702 = nil
	plain_size, plain_sz_err := bundler_request_send_params_size(&plain, B7702_SIGNATURE[:])
	plain_out, plain_err := bundler_request_send_params_buf(&plain, B7702_SIGNATURE[:], buf[:])
	testing.expect(t, plain_sz_err == nil && plain_err == nil)
	testing.expect_value(t, len(plain_out), plain_size)
	plain_text := string(plain_out)
	testing.expect(t, !strings.contains(plain_text, `"factory"`))
	testing.expect(t, strings.contains(plain_text, `,"eip7702Auth":{"chainId":"0x539"`))
	testing.expect_value(t, track.total_allocation_count, i64(0))
}

@(test)
test_bundler_7702_verify_chain_zero_and_signed_auth :: proc(t: ^testing.T) {
	ctx, ok := b7702_ctx(t)
	if !ok {
		return
	}
	defer secp256k1.context_destroy(&ctx)
	key: secp256k1.Secret_Key
	_, kerr := types.hex_decode_buf(ANVIL0_KEY, key[:])
	testing.expect_value(t, kerr, types.Error.None)
	signed, serr := tx.authorization_sign(&ctx, tx.Authorization{
		chain_id = {},
		address  = b7702_addr(t, B7702_DELEGATE_HEX),
		nonce    = 5,
	}, key)
	testing.expect_value(t, serr, tx.Error.None)
	verified := b7702_verified(t, &ctx, signed)
	testing.expect_value(t, verified.authority, b7702_addr(t, B7702_SENDER_HEX))
	op := b7702_op(t, &verified)
	buf: [2048]u8
	size, sz_err := bundler_request_send_params_size(&op, B7702_SIGNATURE[:])
	testing.expect(t, sz_err == nil)
	out, err := bundler_request_send_params_buf(&op, B7702_SIGNATURE[:], buf[:])
	testing.expect(t, err == nil)
	testing.expect_value(t, len(out), size)
	text := string(out)
	testing.expect(t, strings.contains(text, `"eip7702Auth":{"chainId":"0x0","address":"0x5fbdb2315678afecb367f032d93f642f64180aa3","nonce":"0x5","yParity":"0x`))
}

@(test)
test_bundler_7702_verify_rejects_bad_authorization :: proc(t: ^testing.T) {
	ctx, ok := b7702_ctx(t)
	if !ok {
		return
	}
	defer secp256k1.context_destroy(&ctx)
	base := b7702_sample_auth(t)
	_, nil_err := bundler_7702_verify_authorization(nil, base)
	testing.expect_value(t, nil_err, User_Operation_Error.Invalid_7702_Context)

	bad_parity := base
	bad_parity.signature.y_parity = 2
	_, parity_err := bundler_7702_verify_authorization(&ctx, bad_parity)
	testing.expect_value(t, parity_err, User_Operation_Error.Invalid_7702_Signature)

	bad_r := base
	bad_r.signature.r = {}
	_, r_err := bundler_7702_verify_authorization(&ctx, bad_r)
	testing.expect_value(t, r_err, User_Operation_Error.Invalid_7702_Signature)

	high_s := base
	ns, nserr := types.u256_checked_sub(types.SECP256K1_N, base.signature.s)
	testing.expect_value(t, nserr, types.Error.None)
	high_s.signature.s = ns
	high_s.signature.y_parity ~= 1
	_, high_err := bundler_7702_verify_authorization(&ctx, high_s)
	testing.expect_value(t, high_err, User_Operation_Error.High_7702_S)
}

@(test)
test_bundler_7702_rejections_are_specific_and_atomic :: proc(t: ^testing.T) {
	ctx, ok := b7702_ctx(t)
	if !ok {
		return
	}
	defer secp256k1.context_destroy(&ctx)
	verified := b7702_verified(t, &ctx, b7702_sample_auth(t))
	base_op := b7702_op(t, &verified)
	buf: [2048]u8
	for i in 0 ..< len(buf) {
		buf[i] = 0x5a
	}

	// v0.7 rejects marker, op.eip7702 and a supplied authorization.
	v07 := base_op
	v07.version = .V07
	_, e_v07 := bundler_request_send_params_size(&v07, B7702_SIGNATURE[:])
	bundler_expect_codec_error(t, e_v07, .Unsupported_7702_Authorization)
	v07_no_auth := base_op
	v07_no_auth.version = .V07
	v07_no_auth.eip7702_auth = nil
	_, e_v07_marker := bundler_request_estimate_params_size(&v07_no_auth, B7702_SIGNATURE[:])
	bundler_expect_codec_error(t, e_v07_marker, .Unsupported_7702_Authorization)
	v07_auth_only := base_op
	v07_auth_only.version = .V07
	v07_auth_only.init_code = nil
	v07_auth_only.eip7702 = nil
	_, e_v07_auth := bundler_request_send_params_size(&v07_auth_only, B7702_SIGNATURE[:])
	bundler_expect_codec_error(t, e_v07_auth, .Unsupported_7702_Authorization)

	// The zero-value verified struct is never accepted.
	zero: Bundler_7702_Authorization
	zero_op := b7702_op(t, &zero)
	_, e_zero := bundler_request_send_params_size(&zero_op, B7702_SIGNATURE[:])
	bundler_expect_user_error(t, e_zero, .Unverified_7702_Authorization)

	// Stored authority must be nonzero and equal to the operation sender.
	bad_authority := verified
	bad_authority.authority = b7702_addr(t, "0x4444444444444444444444444444444444444444")
	bad_authority_op := b7702_op(t, &bad_authority)
	_, e_authority := bundler_request_send_params_size(&bad_authority_op, B7702_SIGNATURE[:])
	bundler_expect_user_error(t, e_authority, .Invalid_7702_Authority)
	zero_authority := verified
	zero_authority.authority = {}
	zero_authority_op := b7702_op(t, &zero_authority)
	_, e_zero_authority := bundler_request_send_params_size(&zero_authority_op, B7702_SIGNATURE[:])
	bundler_expect_user_error(t, e_zero_authority, .Invalid_7702_Authority)

	// Authorization chain id must equal the operation chain or be 0.
	bad_chain := verified
	bad_chain.authorization.auth.chain_id = types.u256_from_u64(1)
	bad_chain_op := b7702_op(t, &bad_chain)
	_, e_chain := bundler_request_send_params_size(&bad_chain_op, B7702_SIGNATURE[:])
	bundler_expect_user_error(t, e_chain, .Invalid_7702_Chain_Id)

	// EIP-7702 nonce must be less than 2**64 - 1.
	bad_nonce := verified
	bad_nonce.authorization.auth.nonce = max(u64)
	bad_nonce_op := b7702_op(t, &bad_nonce)
	_, e_nonce := bundler_request_send_params_size(&bad_nonce_op, B7702_SIGNATURE[:])
	bundler_expect_user_error(t, e_nonce, .Invalid_7702_Nonce)

	// Delegate in the authorization must equal the delegate hashed for v0.8.
	bad_delegate := verified
	bad_delegate.authorization.auth.address = b7702_addr(t, "0x4444444444444444444444444444444444444444")
	bad_delegate_op := b7702_op(t, &bad_delegate)
	_, e_delegate := bundler_request_send_params_size(&bad_delegate_op, B7702_SIGNATURE[:])
	bundler_expect_user_error(t, e_delegate, .Mismatched_7702_Delegate)

	// Stored signature must have valid ranges and low-S.
	bad_parity := verified
	bad_parity.authorization.signature.y_parity = 2
	bad_parity_op := b7702_op(t, &bad_parity)
	_, e_parity := bundler_request_send_params_size(&bad_parity_op, B7702_SIGNATURE[:])
	bundler_expect_user_error(t, e_parity, .Invalid_7702_Signature)
	bad_r := verified
	bad_r.authorization.signature.r = {}
	bad_r_op := b7702_op(t, &bad_r)
	_, e_r := bundler_request_send_params_size(&bad_r_op, B7702_SIGNATURE[:])
	bundler_expect_user_error(t, e_r, .Invalid_7702_Signature)
	high_s := verified
	ns, nserr := types.u256_checked_sub(types.SECP256K1_N, verified.authorization.signature.s)
	testing.expect_value(t, nserr, types.Error.None)
	high_s.authorization.signature.s = ns
	high_s.authorization.signature.y_parity ~= 1
	high_s_op := b7702_op(t, &high_s)
	_, e_high_s := bundler_request_send_params_size(&high_s_op, B7702_SIGNATURE[:])
	bundler_expect_user_error(t, e_high_s, .High_7702_S)

	// Every error rejects atomically without touching the destination.
	_, atomic_err := bundler_request_send_params_buf(
		&bad_chain_op, B7702_SIGNATURE[:], buf[:],
	)
	bundler_expect_user_error(t, atomic_err, .Invalid_7702_Chain_Id)
	for b in buf {
		testing.expect_value(t, b, u8(0x5a))
	}
}

@(private)
B7702_Auth_Alias :: struct #raw_union {
	bytes: [2048]u8,
	auth:  Bundler_7702_Authorization,
}

@(test)
test_bundler_7702_aliasing_is_rejected :: proc(t: ^testing.T) {
	ctx, ok := b7702_ctx(t)
	if !ok {
		return
	}
	defer secp256k1.context_destroy(&ctx)
	verified := b7702_verified(t, &ctx, b7702_sample_auth(t))
	shared: B7702_Auth_Alias
	shared.auth = verified
	op := b7702_op(t, &shared.auth)
	out, err := bundler_request_send_params_buf(&op, B7702_SIGNATURE[:], shared.bytes[:])
	testing.expect(t, out == nil)
	bundler_expect_codec_error(t, err, .Aliasing)
	testing.expect_value(t, shared.auth, verified)
}

@(private)
B7702_Fail_Alloc_State :: struct {
	backing:   runtime.Allocator,
	remaining: int,
}

@(private)
b7702_fail_alloc_proc :: proc(
	allocator_data: rawptr,
	mode: runtime.Allocator_Mode,
	size, alignment: int,
	old_memory: rawptr,
	old_size: int,
	location := #caller_location,
) -> ([]u8, runtime.Allocator_Error) {
	state := (^B7702_Fail_Alloc_State)(allocator_data)
	switch mode {
	case .Alloc, .Alloc_Non_Zeroed:
		if state.remaining <= 0 {
			return nil, .Out_Of_Memory
		}
		state.remaining -= 1
	case .Resize, .Resize_Non_Zeroed:
	case .Free, .Free_All, .Query_Features, .Query_Info:
	}
	return state.backing.procedure(
		state.backing.data, mode, size, alignment, old_memory, old_size, location,
	)
}

@(test)
test_bundler_7702_verify_allocation_failure_sweep :: proc(t: ^testing.T) {
	ctx, ok := b7702_ctx(t)
	if !ok {
		return
	}
	defer secp256k1.context_destroy(&ctx)
	auth := b7702_sample_auth(t)
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	state := B7702_Fail_Alloc_State{backing = mem.tracking_allocator(&track)}
	fail := runtime.Allocator{procedure = b7702_fail_alloc_proc, data = &state}
	saw_ok := false
	for limit in 0 ..< 16 {
		mem.tracking_allocator_reset(&track)
		state.remaining = limit
		verified, verr := bundler_7702_verify_authorization(&ctx, auth, fail)
		if verr == .None {
			saw_ok = true
			testing.expect_value(t, verified.authority, b7702_addr(t, B7702_SENDER_HEX))
		} else {
			testing.expect_value(t, verr, User_Operation_Error.Allocation_Failed)
		}
		testing.expect_value(t, track.current_memory_allocated, i64(0))
		testing.expect_value(t, len(track.allocation_map), 0)
		testing.expect_value(t, len(track.bad_free_array), 0)
	}
	testing.expect(t, saw_ok)
}

@(test)
test_bundler_7702_sync_async_and_browser_share_encoder :: proc(t: ^testing.T) {
	ctx, ok := b7702_ctx(t)
	if !ok {
		return
	}
	defer secp256k1.context_destroy(&ctx)
	verified := b7702_verified(t, &ctx, b7702_sample_auth(t))
	op := b7702_op(t, &verified)
	target := Bundler_Entry_Point{
		version     = .V08,
		entry_point = b7702_addr(t, B7702_ENTRY_HEX),
		chain_id    = types.u256_from_u64(1337),
		verified    = true,
	}
	hash, herr := user_operation_hash(&op)
	testing.expect_value(t, herr, User_Operation_Error.None)
	hex_buf: [66]u8
	hex_str := types.hash_to_hex_buf(hash, &hex_buf)
	result_buf: [68]u8
	result_buf[0] = '"'
	copy(result_buf[1:67], hex_str)
	result_buf[67] = '"'
	ok_resp := bc_result_response(string(result_buf[:]), 1)
	defer delete(ok_resp, context.allocator)
	state := BC_Transport_State{response = ok_resp}
	c := client_init(rpc.client_init(rpc.Transport(rpc.Custom_Transport{
		user = &state, send = bc_send,
	})))
	defer client_destroy(&c)

	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	ta := mem.tracking_allocator(&track)
	q := Bundler_Send_Query{target = target, op = &op, signature = B7702_SIGNATURE[:]}
	res, serr := bundler_send_user_operation(&c, &q, ta)
	testing.expect(t, serr == nil)
	testing.expect_value(t, res.outcome, Bundler_Send_Outcome.Submitted)
	testing.expect(t, res.user_op_hash == hash)
	testing.expect(t, strings.contains(
		bc_captured(&state), `"params":` + B7702_WITH_AUTH_JSON,
	))
	bc_track_clean(t, &track)

	// Async estimate begin carries the same exact JSON params.
	est_q := Bundler_Estimate_Query{target = target, op = &op, signature = B7702_SIGNATURE[:]}
	s, aerr := rpc.async_session_init(4)
	testing.expect(t, aerr == nil)
	defer rpc.async_session_destroy(&s)
	id, body, berr := async_bundler_estimate_user_operation_gas_begin(&s, &est_q)
	testing.expect(t, berr == nil && id == 1)
	testing.expect(t, strings.contains(string(body), `"params":` + B7702_WITH_AUTH_JSON))
	delete(body, context.allocator)
	bc_track_clean(t, &track)

	// Browser adapter request owns the identical encoded params payload.
	req, rerr := async_bundler_estimate_user_operation_gas_request(&est_q, ta)
	testing.expect(t, rerr == nil)
	if rerr == nil {
		testing.expect(t, req.state != nil)
		if req.state != nil {
			testing.expect_value(t, string(req.state.payload), B7702_WITH_AUTH_JSON)
		}
		async_bundler_request_destroy(&req)
	}
	bc_track_clean(t, &track)
}
