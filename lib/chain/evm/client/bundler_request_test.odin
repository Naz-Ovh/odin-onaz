package client

import "core:mem"
import "core:strings"
import "core:testing"
import types "onaz:chain/evm/types"

@(private)
bundler_factory_init := [24]u8{
	0x22, 0x22, 0x22, 0x22, 0x22, 0x22, 0x22, 0x22, 0x22, 0x22,
	0x22, 0x22, 0x22, 0x22, 0x22, 0x22, 0x22, 0x22, 0x22, 0x22,
	0xde, 0xad, 0xbe, 0xef,
}
@(private)
bundler_call_data := [4]u8{0xa9, 0x05, 0x9c, 0xbb}
@(private)
bundler_paymaster_data := [2]u8{0xca, 0xfe}
@(private)
bundler_signature := [5]u8{0x01, 0x02, 0x03, 0x04, 0x05}

@(private)
bundler_full_op :: proc(t: ^testing.T, version: User_Operation_Version) -> User_Operation {
	entry, eerr := types.address_from_hex("0xcd01c8aa8995a59eb7b2627e69b40e0524b5ecf8")
	testing.expect_value(t, eerr, types.Error.None)
	sender, serr := types.address_from_hex("0x1111111111111111111111111111111111111111")
	testing.expect_value(t, serr, types.Error.None)
	paymaster, perr := types.address_from_hex("0x3333333333333333333333333333333333333333")
	testing.expect_value(t, perr, types.Error.None)
	return User_Operation{
		version                          = version,
		entry_point                      = entry,
		chain_id                         = types.u256_from_u64(1),
		sender                           = sender,
		nonce                            = types.u256_from_u64(42),
		init_code                        = bundler_factory_init[:],
		call_data                        = bundler_call_data[:],
		verification_gas_limit           = types.u256_from_u64(100000),
		call_gas_limit                   = types.u256_from_u64(200000),
		pre_verification_gas             = types.u256_from_u64(21000),
		max_priority_fee_per_gas         = types.u256_from_u64(1_000_000_000),
		max_fee_per_gas                  = types.u256_from_u64(2_000_000_000),
		paymaster                        = paymaster,
		paymaster_verification_gas_limit = types.u256_from_u64(30000),
		paymaster_post_op_gas_limit      = types.u256_from_u64(40000),
		paymaster_data                   = bundler_paymaster_data[:],
	}
}

@(private)
BUNDLER_FULL_VECTOR :: `[{"sender":"0x1111111111111111111111111111111111111111","nonce":"0x2a","factory":"0x2222222222222222222222222222222222222222","factoryData":"0xdeadbeef","callData":"0xa9059cbb","callGasLimit":"0x30d40","verificationGasLimit":"0x186a0","preVerificationGas":"0x5208","maxFeePerGas":"0x77359400","maxPriorityFeePerGas":"0x3b9aca00","paymaster":"0x3333333333333333333333333333333333333333","paymasterVerificationGasLimit":"0x7530","paymasterPostOpGasLimit":"0x9c40","paymasterData":"0xcafe","signature":"0x0102030405"},"0xcd01c8aa8995a59eb7b2627e69b40e0524b5ecf8"]`

@(private)
BUNDLER_EMPTY_VECTOR :: `[{"sender":"0x1111111111111111111111111111111111111111","nonce":"0x0","callData":"0x","callGasLimit":"0x0","verificationGasLimit":"0x0","preVerificationGas":"0x0","maxFeePerGas":"0x0","maxPriorityFeePerGas":"0x0","signature":"0x"},"0xcd01c8aa8995a59eb7b2627e69b40e0524b5ecf8"]`

@(private)
bundler_expect_codec_error :: proc(t: ^testing.T, err: Bundler_Request_Error, want: Bundler_Codec_Error) {
	testing.expect(t, err != nil)
	if err == nil {
		return
	}
	got, ok := err.(Bundler_Codec_Error)
	testing.expect(t, ok)
	if ok {
		testing.expect_value(t, got, want)
	}
}

@(private)
bundler_expect_user_error :: proc(t: ^testing.T, err: Bundler_Request_Error, want: User_Operation_Error) {
	testing.expect(t, err != nil)
	if err == nil {
		return
	}
	got, ok := err.(User_Operation_Error)
	testing.expect(t, ok)
	if ok {
		testing.expect_value(t, got, want)
	}
}

@(test)
test_bundler_request_official_shape_vectors_and_no_heap :: proc(t: ^testing.T) {
	buf: [2048]u8
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	old := context.allocator
	context.allocator = mem.tracking_allocator(&track)

	estimate_op := bundler_full_op(t, .V07)
	send_op := bundler_full_op(t, .V08)
	est_size, est_sz_err := bundler_request_estimate_params_size(&estimate_op, bundler_signature[:])
	est_out, est_err := bundler_request_estimate_params_buf(
		&estimate_op, bundler_signature[:], buf[:],
	)
	send_size, send_sz_err := bundler_request_send_params_size(&send_op, bundler_signature[:])
	send_out, send_err := bundler_request_send_params_buf(
		&send_op, bundler_signature[:], buf[:],
	)

	context.allocator = old
	testing.expect(t, est_sz_err == nil && send_sz_err == nil)
	testing.expect_value(t, est_size, len(BUNDLER_FULL_VECTOR))
	testing.expect_value(t, send_size, len(BUNDLER_FULL_VECTOR))
	testing.expect(t, est_err == nil && send_err == nil)
	testing.expect_value(t, string(est_out), BUNDLER_FULL_VECTOR)
	testing.expect_value(t, string(send_out), BUNDLER_FULL_VECTOR)
	testing.expect_value(t, track.total_allocation_count, i64(0))
	testing.expect_value(t, len(track.allocation_map), 0)

}

@(test)
test_bundler_request_empty_groups_and_explicit_signature :: proc(t: ^testing.T) {
	empty_op := bundler_full_op(t, .V08)
	empty_op.init_code = nil
	empty_op.call_data = nil
	empty_op.nonce = {}
	empty_op.verification_gas_limit = {}
	empty_op.call_gas_limit = {}
	empty_op.pre_verification_gas = {}
	empty_op.max_priority_fee_per_gas = {}
	empty_op.max_fee_per_gas = {}
	empty_op.paymaster = nil
	empty_op.paymaster_verification_gas_limit = {}
	empty_op.paymaster_post_op_gas_limit = {}
	empty_op.paymaster_data = nil
	buf: [1024]u8
	size, err := bundler_request_send_params_size(&empty_op, nil)
	testing.expect(t, err == nil)
	testing.expect_value(t, size, len(BUNDLER_EMPTY_VECTOR))
	out, berr := bundler_request_send_params_buf(&empty_op, nil, buf[:size])
	testing.expect(t, berr == nil)
	testing.expect_value(t, string(out), BUNDLER_EMPTY_VECTOR)

	// Version is not a JSON field; v0.7 and v0.8 encode identically.
	v07_empty := empty_op
	v07_empty.version = .V07
	out07, err07 := bundler_request_estimate_params_buf(&v07_empty, nil, buf[:size])
	testing.expect(t, err07 == nil)
	testing.expect_value(t, string(out07), BUNDLER_EMPTY_VECTOR)

	// Factory-only initCode has explicit empty factoryData.
	only_factory := empty_op
	only_factory.init_code = bundler_factory_init[:20]
	size2, err2 := bundler_request_send_params_size(&only_factory, nil)
	testing.expect(t, err2 == nil)
	out2, berr2 := bundler_request_send_params_buf(&only_factory, nil, buf[:size2])
	testing.expect(t, berr2 == nil)
	testing.expect(t, strings.contains(string(out2), `"factory":"0x2222222222222222222222222222222222222222","factoryData":"0x"`))

	// Paymaster group is all-or-none in output even with empty data/gases.
	only_pm := empty_op
	pm, _ := types.address_from_hex("0x3333333333333333333333333333333333333333")
	only_pm.paymaster = pm
	size3, err3 := bundler_request_send_params_size(&only_pm, bundler_signature[:])
	testing.expect(t, err3 == nil)
	out3, berr3 := bundler_request_send_params_buf(&only_pm, bundler_signature[:], buf[:size3])
	testing.expect(t, berr3 == nil)
	testing.expect(t, strings.contains(string(out3),
		`"paymaster":"0x3333333333333333333333333333333333333333","paymasterVerificationGasLimit":"0x0","paymasterPostOpGasLimit":"0x0","paymasterData":"0x"`))
	testing.expect(t, strings.contains(string(out3), `"signature":"0x0102030405"`))
}

@(test)
test_bundler_request_rejects_aa94_factory_paymaster_and_7702 :: proc(t: ^testing.T) {
	op := bundler_full_op(t, .V08)
	_, m_err := bundler_request_params_size(.Unknown, &op, nil)
	bundler_expect_codec_error(t, m_err, .Invalid_Method)
	_, n_err := bundler_request_params_size(.Send_User_Operation, nil, nil)
	bundler_expect_user_error(t, n_err, .Null_Operation)

	short_factory := op
	short_factory.init_code = bundler_factory_init[:19]
	_, f_err := bundler_request_send_params_size(&short_factory, nil)
	bundler_expect_codec_error(t, f_err, .Invalid_Factory)

	// AA94 uint120 execution limit is enforced by the bundler params codec.
	over120 := types.u256_from_u128(u128(1) << 120)
	aa94 := op
	aa94.pre_verification_gas = over120
	_, a_err := bundler_request_send_params_size(&aa94, nil)
	bundler_expect_user_error(t, a_err, .EntryPoint_AA94_Overflow)
	aa94_gas := op
	aa94_gas.verification_gas_limit = over120
	_, ag_err := bundler_request_send_params_size(&aa94_gas, nil)
	bundler_expect_user_error(t, ag_err, .EntryPoint_AA94_Overflow)

	fee := op
	fee.max_priority_fee_per_gas = types.u256_from_u64(2_000_000_001)
	_, fee_err := bundler_request_send_params_size(&fee, nil)
	bundler_expect_user_error(t, fee_err, .Fee_Ordering)

	no_pm := op
	no_pm.paymaster = nil
	_, pm_err := bundler_request_send_params_size(&no_pm, nil)
	bundler_expect_user_error(t, pm_err, .Invalid_Paymaster)
	zero_pm := op
	zero_pm.paymaster = types.Address{}
	_, zpm_err := bundler_request_send_params_size(&zero_pm, nil)
	bundler_expect_user_error(t, zpm_err, .Invalid_Paymaster)

	// EntryPoint v0.7 has no EIP-7702 support; v0.8 is covered separately.
	marker := [2]u8{0x77, 0x02}
	marker_op := op
	marker_op.version = .V07
	marker_op.init_code = marker[:]
	_, mk_err := bundler_request_send_params_size(&marker_op, nil)
	bundler_expect_codec_error(t, mk_err, .Unsupported_7702_Authorization)

	delegate, _ := types.address_from_hex("0x4444444444444444444444444444444444444444")
	auth_op := op
	auth_op.version = .V07
	auth_op.init_code = marker[:]
	auth_op.eip7702 = User_Operation_7702{delegate = delegate, verified = true}
	_, auth_err := bundler_request_send_params_size(&auth_op, nil)
	bundler_expect_codec_error(t, auth_err, .Unsupported_7702_Authorization)
}

@(test)
test_bundler_request_exact_sizing_and_atomic_rejection :: proc(t: ^testing.T) {
	op := bundler_full_op(t, .V08)
	size, serr := bundler_request_send_params_size(&op, bundler_signature[:])
	testing.expect(t, serr == nil)
	if serr != nil {
		return
	}
	dst: [2048]u8
	for i in 0 ..< len(dst) {
		dst[i] = 0x5a
	}
	out, berr := bundler_request_send_params_buf(&op, bundler_signature[:], dst[:size - 1])
	testing.expect(t, out == nil)
	bundler_expect_codec_error(t, berr, .Buffer_Too_Small)
	for b in dst {
		testing.expect_value(t, b, u8(0x5a))
	}

	// Validation failures, including AA94, never write partial JSON.
	bad := op
	bad.pre_verification_gas = types.u256_from_u128(u128(1) << 120)
	out2, bad_err := bundler_request_send_params_buf(&bad, bundler_signature[:], dst[:size])
	testing.expect(t, out2 == nil)
	bundler_expect_user_error(t, bad_err, .EntryPoint_AA94_Overflow)
	for b in dst {
		testing.expect_value(t, b, u8(0x5a))
	}

	// Exact buffer returns exactly size bytes and leaves trailing capacity.
	exact: [2048]u8
	full_out, full_err := bundler_request_send_params_buf(&op, bundler_signature[:], exact[:size + 8])
	testing.expect(t, full_err == nil)
	testing.expect_value(t, len(full_out), size)
	testing.expect_value(t, string(full_out), BUNDLER_FULL_VECTOR)
	for i in size ..< size + 8 {
		testing.expect_value(t, exact[i], u8(0))
	}
}

Bundler_Alias_Buf :: struct #raw_union {
	bytes: [2048]u8,
	op:    User_Operation,
}

@(test)
test_bundler_request_alias_rejections_are_atomic :: proc(t: ^testing.T) {
	shared: [2048]u8
	fill_shared :: proc(buf: ^[2048]u8) {
		for i in 0 ..< len(buf) {
			buf[i] = 0xa5
		}
	}

	// Destination aliases explicit signature bytes.
	fill_shared(&shared)
	sig := shared[:5]
	op := bundler_full_op(t, .V08)
	out, err := bundler_request_send_params_buf(&op, sig, shared[:])
	testing.expect(t, out == nil)
	bundler_expect_codec_error(t, err, .Aliasing)
	for b in shared {
		testing.expect_value(t, b, u8(0xa5))
	}

	// Destination aliases borrowed callData.
	fill_shared(&shared)
	cd_op := bundler_full_op(t, .V08)
	cd_op.call_data = shared[:4]
	out2, err2 := bundler_request_send_params_buf(&cd_op, bundler_signature[:], shared[:])
	testing.expect(t, out2 == nil)
	bundler_expect_codec_error(t, err2, .Aliasing)
	for b in shared {
		testing.expect_value(t, b, u8(0xa5))
	}

	// Destination aliases borrowed paymasterData and initCode/factoryData.
	fill_shared(&shared)
	pm_op := bundler_full_op(t, .V08)
	pm_op.paymaster_data = shared[:2]
	out3, err3 := bundler_request_send_params_buf(&pm_op, bundler_signature[:], shared[:])
	testing.expect(t, out3 == nil)
	bundler_expect_codec_error(t, err3, .Aliasing)
	for b in shared {
		testing.expect_value(t, b, u8(0xa5))
	}
	fill_shared(&shared)
	init_op := bundler_full_op(t, .V08)
	init_op.init_code = shared[:24]
	out4, err4 := bundler_request_send_params_buf(&init_op, bundler_signature[:], shared[:])
	testing.expect(t, out4 == nil)
	bundler_expect_codec_error(t, err4, .Aliasing)
	for b in shared {
		testing.expect_value(t, b, u8(0xa5))
	}

	// Destination aliases the User_Operation descriptor itself.
	alias: Bundler_Alias_Buf
	alias.op = bundler_full_op(t, .V08)
	snapshot := alias.op
	desc_ptr := raw_data(alias.op.call_data)
	desc_len := len(alias.op.call_data)
	out5, err5 := bundler_request_send_params_buf(
		&alias.op, bundler_signature[:], alias.bytes[:],
	)
	testing.expect(t, out5 == nil)
	bundler_expect_codec_error(t, err5, .Aliasing)
	testing.expect_value(t, alias.op.version, snapshot.version)
	testing.expect_value(t, alias.op.entry_point, snapshot.entry_point)
	testing.expect_value(t, alias.op.sender, snapshot.sender)
	testing.expect_value(t, alias.op.nonce, snapshot.nonce)
	testing.expect(t, raw_data(alias.op.call_data) == desc_ptr && len(alias.op.call_data) == desc_len)
	testing.expect_value(t, string(alias.op.call_data), string(snapshot.call_data))
}
