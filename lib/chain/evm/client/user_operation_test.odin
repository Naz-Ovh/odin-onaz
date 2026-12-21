package client

import "core:mem"
import "core:testing"
import types "onaz:chain/evm/types"

@(private)
uop_deadbeef := [4]u8{0xde, 0xad, 0xbe, 0xef}
@(private)
uop_cafe := [2]u8{0xca, 0xfe}

@(private)
uop_addr :: proc(t: ^testing.T, hex: string) -> types.Address {
	addr, err := types.address_from_hex(hex)
	testing.expect_value(t, err, types.Error.None)
	return addr
}

@(private)
uop_expect_hash :: proc(t: ^testing.T, got: types.Hash, want: string) {
	buf: [66]u8
	testing.expect_value(t, types.hash_to_hex_buf(got, &buf), want)
}

@(private)
uop_expect_hex :: proc(t: ^testing.T, data: []u8, want: string) {
	buf: [256]u8
	n, err := types.hex_encode_buf(data, buf[:])
	testing.expect_value(t, err, types.Error.None)
	testing.expect_value(t, string(buf[:n]), want)
}

@(private)
uop_base_v07 :: proc(t: ^testing.T) -> User_Operation {
	return User_Operation{
		version                  = .V07,
		entry_point              = uop_addr(t, "0x0000000071727de22e5e9d8baf0edac6f37da032"),
		chain_id                 = types.u256_from_u64(1),
		sender                   = uop_addr(t, "0x1111111111111111111111111111111111111111"),
		nonce                    = types.u256_from_u64(42),
		init_code                = nil,
		call_data                = uop_deadbeef[:],
		verification_gas_limit   = types.u256_from_u64(100000),
		call_gas_limit           = types.u256_from_u64(200000),
		pre_verification_gas     = types.u256_from_u64(21000),
		max_priority_fee_per_gas = types.u256_from_u64(1_000_000_000),
		max_fee_per_gas          = types.u256_from_u64(2_000_000_000),
		paymaster                = nil,
	}
}

@(private)
uop_base_v08 :: proc(t: ^testing.T) -> User_Operation {
	return User_Operation{
		version                             = .V08,
		entry_point                         = uop_addr(t, "0x4337084d9e255ff0702461cf8895ce9e3b5ff108"),
		chain_id                            = types.u256_from_u64(31337),
		sender                              = uop_addr(t, "0x1111111111111111111111111111111111111111"),
		nonce                               = types.u256_from_u64(42),
		init_code                           = nil,
		call_data                           = uop_deadbeef[:],
		verification_gas_limit              = types.u256_from_u64(100000),
		call_gas_limit                      = types.u256_from_u64(200000),
		pre_verification_gas                = types.u256_from_u64(21000),
		max_priority_fee_per_gas            = types.u256_from_u64(1_000_000_000),
		max_fee_per_gas                     = types.u256_from_u64(2_000_000_000),
		paymaster                           = uop_addr(t, "0x2222222222222222222222222222222222222222"),
		paymaster_verification_gas_limit    = types.u256_from_u64(30000),
		paymaster_post_op_gas_limit         = types.u256_from_u64(40000),
		paymaster_data                      = uop_cafe[:],
	}
}

@(private)
uop_base_v08_7702 :: proc(t: ^testing.T, init_code: []u8) -> User_Operation {
	op := uop_base_v08(t)
	op.init_code = init_code
	op.paymaster = nil
	op.paymaster_verification_gas_limit = {}
	op.paymaster_post_op_gas_limit = {}
	op.paymaster_data = nil
	op.eip7702 = User_Operation_7702{
		delegate = uop_addr(t, "0x4444444444444444444444444444444444444444"),
		verified = true,
	}
	return op
}

@(test)
test_user_operation_packed_fields_and_paymaster_buffer :: proc(t: ^testing.T) {
	v07 := uop_base_v07(t)
	packed07, p07err := user_operation_pack_fields(&v07)
	testing.expect_value(t, p07err, User_Operation_Error.None)
	uop_expect_hex(t, packed07.account_gas_limits[:],
		"000000000000000000000000000186a000000000000000000000000000030d40")
	uop_expect_hex(t, packed07.gas_fees[:],
		"0000000000000000000000003b9aca0000000000000000000000000077359400")

	v08 := uop_base_v08(t)
	packed08, p08err := user_operation_pack_fields(&v08)
	testing.expect_value(t, p08err, User_Operation_Error.None)
	uop_expect_hex(t, packed08.account_gas_limits[:],
		"000000000000000000000000000186a000000000000000000000000000030d40")
	uop_expect_hex(t, packed08.gas_fees[:],
		"0000000000000000000000003b9aca0000000000000000000000000077359400")

	size, sferr := user_operation_paymaster_and_data_size(&v08)
	testing.expect_value(t, sferr, User_Operation_Error.None)
	testing.expect_value(t, size, 54)
	dst: [64]u8
	out, berr := user_operation_paymaster_and_data_buf(&v08, dst[:])
	testing.expect_value(t, berr, User_Operation_Error.None)
	uop_expect_hex(t, out,
		"22222222222222222222222222222222222222220000000000000000000000000000753000000000000000000000000000009c40cafe")

	// Short destination rejects before writing.
	for i in 0 ..< len(dst) {
		dst[i] = 0xa5
	}
	short_out, short_err := user_operation_paymaster_and_data_buf(&v08, dst[:53])
	testing.expect(t, short_out == nil)
	testing.expect_value(t, short_err, User_Operation_Error.Buffer_Too_Small)
	for b in dst {
		testing.expect_value(t, b, u8(0xa5))
	}

	// No-paymaster packing is empty and needs no buffer.
	empty_size, eserr := user_operation_paymaster_and_data_size(&v07)
	testing.expect_value(t, eserr, User_Operation_Error.None)
	testing.expect_value(t, empty_size, 0)
	empty_out, eberr := user_operation_paymaster_and_data_buf(&v07, dst[:0])
	testing.expect_value(t, eberr, User_Operation_Error.None)
	testing.expect_value(t, len(empty_out), 0)
}

@(test)
test_user_operation_hash_reference_vectors_and_no_heap :: proc(t: ^testing.T) {
	v07 := uop_base_v07(t)
	v08 := uop_base_v08(t)
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	old := context.allocator
	context.allocator = mem.tracking_allocator(&track)

	h07, e07 := user_operation_hash(&v07)
	h08, e08 := user_operation_hash(&v08)
	_, pf07 := user_operation_pack_fields(&v07)
	_, pf08 := user_operation_pack_fields(&v08)
	dst: [64]u8
	_, pb08 := user_operation_paymaster_and_data_buf(&v08, dst[:])

	context.allocator = old
	testing.expect_value(t, e07, User_Operation_Error.None)
	testing.expect_value(t, e08, User_Operation_Error.None)
	testing.expect_value(t, pf07, User_Operation_Error.None)
	testing.expect_value(t, pf08, User_Operation_Error.None)
	testing.expect_value(t, pb08, User_Operation_Error.None)
	uop_expect_hash(t, h07, "0xe595fd46b5d04360325cc38a750aa10f32a3a745f04a31c7950c180e478276c5")
	uop_expect_hash(t, h08, "0xc1b7007fc850dfc47be005a72f1f383176cf13a6bba9cfd0f3de73e881d9f317")
	testing.expect(t, h07 != h08, "versions hash differently")
	testing.expect_value(t, track.total_allocation_count, i64(0))
	testing.expect_value(t, len(track.allocation_map), 0)
	testing.expect_value(t, len(track.bad_free_array), 0)
}

@(test)
test_user_operation_7702_reference_and_rules :: proc(t: ^testing.T) {
	init_code: [23]u8
	init_code[0] = 0x77
	init_code[1] = 0x02
	init_code[20] = 0xb1
	init_code[21] = 0xab
	init_code[22] = 0x1a
	op := uop_base_v08_7702(t, init_code[:])
	got, err := user_operation_hash(&op)
	testing.expect_value(t, err, User_Operation_Error.None)
	uop_expect_hash(t, got, "0xcbd66ec48a9591a598f0c76570ebd19fd37d51039b5675018baaf2514d6f5605")

	// Short marker with zero padding produces the same delegate-only hash.
	short_marker := [2]u8{0x77, 0x02}
	short_op := uop_base_v08_7702(t, short_marker[:])
	short_hash, short_err := user_operation_hash(&short_op)
	testing.expect_value(t, short_err, User_Operation_Error.None)
	marker_padded: [20]u8
	marker_padded[0] = 0x77
	marker_padded[1] = 0x02
	padded_op := uop_base_v08_7702(t, marker_padded[:])
	padded_hash, padded_err := user_operation_hash(&padded_op)
	testing.expect_value(t, padded_err, User_Operation_Error.None)
	testing.expect_value(t, short_hash, padded_hash)

	// v0.7 rejects EIP-7702 markers as unsupported.
	v07 := uop_base_v07(t)
	v07.init_code = marker_padded[:]
	v07.eip7702 = short_op.eip7702
	_, e_v07 := user_operation_hash(&v07)
	testing.expect_value(t, e_v07, User_Operation_Error.Unsupported_7702)

	missing := uop_base_v08_7702(t, marker_padded[:])
	missing.eip7702 = nil
	_, e_missing := user_operation_hash(&missing)
	testing.expect_value(t, e_missing, User_Operation_Error.Missing_7702_Delegate)

	unverified := uop_base_v08_7702(t, marker_padded[:])
	option, _ := unverified.eip7702.?
	option.verified = false
	unverified.eip7702 = option
	_, e_unverified := user_operation_hash(&unverified)
	testing.expect_value(t, e_unverified, User_Operation_Error.Unverified_7702_Delegate)

	zero_delegate := uop_base_v08_7702(t, marker_padded[:])
	option, _ = zero_delegate.eip7702.?
	option.delegate = {}
	zero_delegate.eip7702 = option
	_, e_zero := user_operation_hash(&zero_delegate)
	testing.expect_value(t, e_zero, User_Operation_Error.Invalid_7702_Delegate)

	unexpected := uop_base_v08(t)
	unexpected.eip7702 = short_op.eip7702
	_, e_unexpected := user_operation_hash(&unexpected)
	testing.expect_value(t, e_unexpected, User_Operation_Error.Invalid_7702_Options)

	// Nonzero padding in the first 20 bytes is an ordinary initCode.
	not_marker: [20]u8
	not_marker[0] = 0x77
	not_marker[1] = 0x02
	not_marker[19] = 1
	ordinary := uop_base_v08(t)
	ordinary.init_code = not_marker[:]
	_, e_ordinary := user_operation_hash(&ordinary)
	testing.expect_value(t, e_ordinary, User_Operation_Error.None)
}

UOP_Alias_Buf :: struct #raw_union {
	bytes: [2048]u8,
	op:    User_Operation,
}

@(test)
test_user_operation_paymaster_buf_rejects_aliases_atomically :: proc(t: ^testing.T) {
	// Borrowed paymasterData inside the written region must be rejected before
	// any prefix byte can overwrite it.
	op := uop_base_v08(t)
	shared: [128]u8
	for i in 0 ..< len(shared) {
		shared[i] = 0xa5
	}
	op.paymaster_data = shared[:2]
	before_ptr := raw_data(op.paymaster_data)
	before_len := len(op.paymaster_data)
	out, err := user_operation_paymaster_and_data_buf(&op, shared[:])
	testing.expect(t, out == nil)
	testing.expect_value(t, err, User_Operation_Error.Aliasing)
	for b in shared {
		testing.expect_value(t, b, u8(0xa5))
	}
	testing.expect(t, raw_data(op.paymaster_data) == before_ptr && len(op.paymaster_data) == before_len)

	// The destination backing the operation descriptor must also be rejected
	// without mutating the descriptor or paymasterData.
	alias: UOP_Alias_Buf
	alias.op = uop_base_v08(t)
	snapshot := alias.op
	data_ptr := raw_data(alias.op.paymaster_data)
	data_len := len(alias.op.paymaster_data)
	out2, err2 := user_operation_paymaster_and_data_buf(&alias.op, alias.bytes[:])
	testing.expect(t, out2 == nil)
	testing.expect_value(t, err2, User_Operation_Error.Aliasing)
	testing.expect_value(t, alias.op.version, snapshot.version)
	testing.expect_value(t, alias.op.entry_point, snapshot.entry_point)
	testing.expect_value(t, alias.op.sender, snapshot.sender)
	testing.expect_value(t, alias.op.nonce, snapshot.nonce)
	testing.expect(t, raw_data(alias.op.paymaster_data) == raw_data(snapshot.paymaster_data) && len(alias.op.paymaster_data) == len(snapshot.paymaster_data))
	testing.expect(t, raw_data(alias.op.paymaster_data) == data_ptr && len(alias.op.paymaster_data) == data_len)
	testing.expect_value(t, string(alias.op.paymaster_data), string(snapshot.paymaster_data))
}

@(test)
test_user_operation_malformed_bounds_and_fee_ordering :: proc(t: ^testing.T) {
	// Standalone pack helpers enforce uint128 bounds and fee ordering.
	big := types.U256{limbs = {0, 0, 1, 0}}
	max128 := types.u256_from_u128(~u128(0))
	_, aerr := user_operation_pack_account_gas_limits(big, types.u256_from_u64(1))
	testing.expect_value(t, aerr, User_Operation_Error.Out_Of_Range)
	_, aerr2 := user_operation_pack_account_gas_limits(types.u256_from_u64(1), big)
	testing.expect_value(t, aerr2, User_Operation_Error.Out_Of_Range)
	_, ferr := user_operation_pack_gas_fees(types.u256_from_u64(2), types.u256_from_u64(1))
	testing.expect_value(t, ferr, User_Operation_Error.Fee_Ordering)
	packed_max, maxerr := user_operation_pack_account_gas_limits(max128, max128)
	testing.expect_value(t, maxerr, User_Operation_Error.None)
	for b in packed_max {
		testing.expect_value(t, b, u8(0xff))
	}

	op := uop_base_v07(t)
	_, nil_err := user_operation_hash(nil)
	testing.expect_value(t, nil_err, User_Operation_Error.Null_Operation)

	invalid_ver := op
	invalid_ver.version = .Unknown
	_, ever := user_operation_hash(&invalid_ver)
	testing.expect_value(t, ever, User_Operation_Error.Invalid_Version)

	no_entry := op
	no_entry.entry_point = {}
	_, eentry := user_operation_hash(&no_entry)
	testing.expect_value(t, eentry, User_Operation_Error.Invalid_EntryPoint)

	no_chain := op
	no_chain.chain_id = {}
	_, echain := user_operation_hash(&no_chain)
	testing.expect_value(t, echain, User_Operation_Error.Invalid_Chain_Id)

	for field in 0 ..< 4 {
		bad := op
		switch field {
		case 0: bad.verification_gas_limit = big
		case 1: bad.call_gas_limit = big
		case 2: bad.max_priority_fee_per_gas = big
		case 3: bad.max_fee_per_gas = big
		}
		_, berr := user_operation_hash(&bad)
		testing.expect_value(t, berr, User_Operation_Error.Out_Of_Range)
	}
	// uint256 preVerificationGas is wire-legal in hashing; AA94 handles its
	// execution bound separately.
	pre_big := op
	pre_big.pre_verification_gas = big
	_, pre_big_err := user_operation_hash(&pre_big)
	testing.expect_value(t, pre_big_err, User_Operation_Error.None)
	testing.expect_value(t, user_operation_check_aa94(&pre_big), User_Operation_Error.EntryPoint_AA94_Overflow)

	fee_bad := op
	fee_bad.max_priority_fee_per_gas = types.u256_from_u64(3)
	fee_bad.max_fee_per_gas = types.u256_from_u64(2)
	_, efee := user_operation_hash(&fee_bad)
	testing.expect_value(t, efee, User_Operation_Error.Fee_Ordering)
	fee_bad.max_priority_fee_per_gas = fee_bad.max_fee_per_gas
	_, efee_ok := user_operation_hash(&fee_bad)
	testing.expect_value(t, efee_ok, User_Operation_Error.None)

	bad_pm_data := op
	bad_pm_data.paymaster_data = uop_cafe[:]
	_, epm := user_operation_hash(&bad_pm_data)
	testing.expect_value(t, epm, User_Operation_Error.Invalid_Paymaster)
	bad_pm_gas := op
	bad_pm_gas.paymaster_post_op_gas_limit = types.u256_from_u64(1)
	_, epmg := user_operation_hash(&bad_pm_gas)
	testing.expect_value(t, epmg, User_Operation_Error.Invalid_Paymaster)

	zero_pm := uop_base_v08(t)
	zero_pm.paymaster = types.Address{}
	_, ezpm := user_operation_hash(&zero_pm)
	testing.expect_value(t, ezpm, User_Operation_Error.Invalid_Paymaster)

	bad_pm_limit := uop_base_v08(t)
	bad_pm_limit.paymaster_verification_gas_limit = big
	_, ebpl := user_operation_hash(&bad_pm_limit)
	testing.expect_value(t, ebpl, User_Operation_Error.Out_Of_Range)
}

@(test)
test_user_operation_aa94_execution_limit_vs_wire_packing :: proc(t: ^testing.T) {
	max120 := types.u256_from_u128((u128(1) << 120) - 1)
	over120 := types.u256_from_u128(u128(1) << 120)
	max128 := types.u256_from_u128(~u128(0))

	// Full uint128 wire values pack and hash; AA94 rejects them at execution.
	wire := uop_base_v08(t)
	wire.verification_gas_limit = max128
	wire.call_gas_limit = max128
	wire.max_priority_fee_per_gas = max128
	wire.max_fee_per_gas = max128
	packed, perr := user_operation_pack_fields(&wire)
	testing.expect_value(t, perr, User_Operation_Error.None)
	uop_expect_hex(t, packed.account_gas_limits[:], "ffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff")
	_, herr := user_operation_hash(&wire)
	testing.expect_value(t, herr, User_Operation_Error.None)
	testing.expect_value(t, user_operation_check_aa94(&wire), User_Operation_Error.EntryPoint_AA94_Overflow)

	// Exactly max uint120 passes AA94 for every gas field.
	at_limit := uop_base_v07(t)
	at_limit.verification_gas_limit = max120
	at_limit.call_gas_limit = max120
	at_limit.pre_verification_gas = max120
	at_limit.max_priority_fee_per_gas = max120
	at_limit.max_fee_per_gas = max120
	testing.expect_value(t, user_operation_check_aa94(&at_limit), User_Operation_Error.None)

	// One above uint120 is wire-valid and AA94-invalid, including paymaster gas.
	over := at_limit
	over.pre_verification_gas = over120
	_, over_hash := user_operation_hash(&over)
	testing.expect_value(t, over_hash, User_Operation_Error.None)
	testing.expect_value(t, user_operation_check_aa94(&over), User_Operation_Error.EntryPoint_AA94_Overflow)

	with_pm := uop_base_v08(t)
	with_pm.max_priority_fee_per_gas = over120
	with_pm.max_fee_per_gas = over120
	with_pm.paymaster_verification_gas_limit = over120
	with_pm.paymaster_post_op_gas_limit = max120
	_, pm_hash := user_operation_hash(&with_pm)
	testing.expect_value(t, pm_hash, User_Operation_Error.None)
	testing.expect_value(t, user_operation_check_aa94(&with_pm), User_Operation_Error.EntryPoint_AA94_Overflow)
}
