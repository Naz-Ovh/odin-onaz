package evm_frame_tx

import "core:testing"
import secp256k1 "onaz:crypto/secp256k1"
import types "onaz:chain/evm/types"

@(private)
addr_fill :: proc(b: u8) -> types.Address {
	out: types.Address
	for i in 0 ..< 20 {
		out[i] = b + u8(i)
	}
	return out
}

@(private)
base_options :: proc(sender: types.Address) -> Build_Options {
	opts := default_build_options(
		1,
		256,
		sender,
		types.u256_from_u64(10_000_000_000_000_000),
		types.u256_from_u64(5_000_000_000),
	)
	return opts
}

@(private)
size_of_built :: proc(t: ^testing.T, tx: ^Frame_Tx, want: int, label: string) {
	if verr := validate(tx); verr != .None {
		testing.expectf(t, false, "%s: validate %v", label, verr)
	}
	size, serr := encoded_len(tx)
	if serr != .None {
		testing.expectf(t, false, "%s: encoded_len %v", label, serr)
		return
	}
	testing.expectf(t, size == want, "%s: size %d != %d", label, size, want)
}

@(test)
test_builder_data_efficiency_sizes :: proc(t: ^testing.T) {
	sender := addr_fill(0x11)
	target := addr_fill(0x22)
	factory := addr_fill(0x44)
	base_call := Call{
		target = target,
		value = types.u256_from_u64(1_000_000_000_000),
		execution_gas = 10_000,
		state_gas = 0,
	}
	opts := base_options(sender)
	opts.calls = []Call{base_call}
	tx, err := build_secp256k1(opts)
	if err != .None {
		testing.expectf(t, false, "base build: %v", err)
		return
	}
	size_of_built(t, &tx, 258, "258 example")
	builder_destroy(&tx)
	opts2 := opts
	call2 := base_call
	call2.state_gas = 183_600
	opts2.calls = []Call{call2}
	tx2, err2 := build_secp256k1(opts2)
	if err2 != .None {
		testing.expectf(t, false, "262 build: %v", err2)
		return
	}
	size_of_built(t, &tx2, 262, "262 example")
	builder_destroy(&tx2)
	deploy_data: [100]u8
	for i in 0 ..< len(deploy_data) {
		deploy_data[i] = u8(i + 1)
	}
	deploy := Frame{
		mode = .Default,
		target = factory,
		limits = Limits{execution = 100_000, state = 500_000},
		data = deploy_data[:],
	}
	opts3 := opts
	opts3.pre_verify_frames = []Frame{deploy}
	tx3, err3 := build_secp256k1(opts3)
	if err3 != .None {
		testing.expectf(t, false, "397 build: %v", err3)
		return
	}
	size_of_built(t, &tx3, 397, "397 example")
	builder_destroy(&tx3)
	opts3.nonce = 0
	tx4, err4 := build_secp256k1(opts3)
	if err4 != .None {
		testing.expectf(t, false, "395 build: %v", err4)
		return
	}
	size_of_built(t, &tx4, 395, "395 example")
	builder_destroy(&tx4)
}

@(test)
test_builder_sponsor_data_efficiency_sizes :: proc(t: ^testing.T) {
	sender := addr_fill(0x11)
	target := addr_fill(0x22)
	token := addr_fill(0x33)
	sponsor := addr_fill(0x55)
	base_call := Call{
		target = target,
		value = types.u256_from_u64(1_000_000_000_000),
		execution_gas = 10_000,
		state_gas = 0,
	}
	erc_data: [68]u8
	for i in 0 ..< len(erc_data) {
		erc_data[i] = u8(0x80 + (i % 64))
	}
	erc_call := Call{
		target = token,
		value = types.u256_from_u64(0),
		data = erc_data[:],
		execution_gas = 100_000,
		state_gas = 0,
	}
	pay_frame := Frame{
		mode = .Verify,
		flags = Frame_Flags{.Approve_Payment},
		target = sponsor,
		limits = Limits{execution = 100_000, state = 0},
	}
	post_frame := Frame{
		mode = .Default,
		target = sponsor,
		limits = Limits{execution = 100_000, state = 0},
	}
	opts5 := base_options(sender)
	opts5.approval_scope = Frame_Flags{.Approve_Execution}
	opts5.calls = []Call{erc_call, base_call}
	opts5.pre_verify_frames = []Frame{pay_frame}
	opts5.post_frames = []Frame{post_frame}
	tx5, err5 := build_secp256k1(opts5)
	if err5 != .None {
		testing.expectf(t, false, "426 build: %v", err5)
		return
	}
	size_of_built(t, &tx5, 426, "426 example")
	builder_destroy(&tx5)
	erc_call.state_gas = 97_920
	opts5.calls = []Call{erc_call, base_call}
	tx6, err6 := build_secp256k1(opts5)
	if err6 != .None {
		testing.expectf(t, false, "429 build: %v", err6)
		return
	}
	size_of_built(t, &tx6, 429, "429 example")
	builder_destroy(&tx6)
}

@(test)
test_secp256k1_sign_verify_flow :: proc(t: ^testing.T) {
	if !secp256k1_supported_for_test() {
		return
	}
	ctx, cerr := test_secp_context()
	if cerr != secp256k1.Error.None {
		testing.expectf(t, false, "context_create: %v", cerr)
		return
	}
	defer test_secp_destroy(&ctx)
	secret: secp256k1.Secret_Key
	secret[31] = 1
	pub, perr := secp256k1.public_key_create_xy(&ctx, secret)
	if perr != secp256k1.Error.None {
		testing.expectf(t, false, "pubkey: %v", perr)
		return
	}
	sender := types.address_from_uncompressed_pubkey(pub)
	expected_sender, aerr := types.address_from_hex("0x7E5F4552091A69125d5DfCb7b8C2659029395Bdf")
	if aerr == .None {
		testing.expect_value(t, sender, expected_sender)
	}
	opts := base_options(sender)
	opts.calls = []Call{{
		target = addr_fill(0x22),
		value = types.u256_from_u64(0),
		execution_gas = 10_000,
		state_gas = 0,
	}}
	tx, err := build_secp256k1(opts)
	if err != .None {
		testing.expectf(t, false, "build: %v", err)
		return
	}
	defer builder_destroy(&tx)
	before, herr := sig_hashes(&tx)
	testing.expect_value(t, herr, Error.None)
	ph_before, pherr := payload_hash(&tx)
	testing.expect_value(t, pherr, Error.None)
	testing.expect_value(t, sign_secp256k1(&ctx, &tx, 0, secret), Error.None)
	after, herr2 := sig_hashes(&tx)
	testing.expect_value(t, herr2, Error.None)
	testing.expect_value(t, before, after)
	ph_after, pherr2 := payload_hash(&tx)
	testing.expect_value(t, pherr2, Error.None)
	testing.expect(t, ph_before != ph_after)
	verified, vferr := verify_secp256k1_frame(&ctx, tx.frames[0].data, after.wide_sig_hash)
	testing.expect_value(t, vferr, Error.None)
	testing.expect_value(t, verified, true)
	bad_proof := 65
	tx.frames[0].data[66 + bad_proof - 1] ~= 1
	verified_bad, vberr := verify_secp256k1_frame(&ctx, tx.frames[0].data, after.wide_sig_hash)
	testing.expect_value(t, vberr, Error.None)
	testing.expect_value(t, verified_bad, false)
	proof_len_err := set_proof(&tx, 0, []u8{1, 2, 3})
	testing.expect_value(t, proof_len_err, Error.Proof_Length_Mismatch)
	testing.expect_value(t, set_proof(&tx, 1, nil), Error.Not_Proof_Frame)
	testing.expect_value(t, set_proof(&tx, 9, nil), Error.Frame_Index_Out_Of_Range)
	wrong_key := secret
	wrong_key[31] = 2
	testing.expect_value(t, sign_secp256k1(&ctx, &tx, 0, wrong_key), Error.Secp_Key_Mismatch)
}

@(test)
test_secp256k1_high_s_and_v_rejected :: proc(t: ^testing.T) {
	if !secp256k1_supported_for_test() {
		return
	}
	ctx, cerr := test_secp_context()
	if cerr != secp256k1.Error.None {
		return
	}
	defer test_secp_destroy(&ctx)
	secret: secp256k1.Secret_Key
	secret[31] = 1
	pub, _ := secp256k1.public_key_create_xy(&ctx, secret)
	sender := types.address_from_uncompressed_pubkey(pub)
	opts := base_options(sender)
	opts.calls = []Call{{target = addr_fill(0x22), execution_gas = 10_000}}
	tx, err := build_secp256k1(opts)
	if err != .None {
		return
	}
	defer builder_destroy(&tx)
	testing.expect_value(t, sign_secp256k1(&ctx, &tx, 0, secret), Error.None)
	hashes, _ := sig_hashes(&tx)
	data := tx.frames[0].data
	// Build resolved verifier input: claim(66) with zero msg replaced + 65 proof.
	input: [131]u8
	_, rerr := claim_resolve_buf(data, hashes.wide_sig_hash, input[:66])
	testing.expect_value(t, rerr, Error.None)
	copy(input[66:], data[66:131])
	testing.expect_value(t, verify_secp256k1(&ctx, input[:]), true)
	bad_v := input
	bad_v[66] = 2
	testing.expect_value(t, verify_secp256k1(&ctx, bad_v[:]), false)
	// High-s: replace s with N - s and flip v; must be rejected.
	rbuf: [32]u8
	sbuf: [32]u8
	copy(rbuf[:], input[67:99])
	copy(sbuf[:], input[99:131])
	sig := types.Signature{
		r = types.u256_from_be_bytes(rbuf),
		s = types.u256_from_be_bytes(sbuf),
		y_parity = input[66],
	}
	n_minus_s, sub_err := types.u256_checked_sub(types.SECP256K1_N, sig.s)
	testing.expect_value(t, sub_err, types.Error.None)
	high := input
	hsb := types.u256_to_be_bytes(n_minus_s)
	copy(high[99:131], hsb[:])
	high[66] ~= 1
	testing.expect_value(t, verify_secp256k1(&ctx, high[:]), false)
	short := input
	testing.expect_value(t, verify_secp256k1(&ctx, short[:130]), false)
}

@(test)
test_account_op_data_builders :: proc(t: ^testing.T) {
	delegate := addr_fill(0x77)
	data, derr := set_delegate_data(delegate)
	testing.expect_value(t, derr, Error.None)
	testing.expect_value(t, len(data), SET_DELEGATE_DATA_LENGTH)
	if len(data) == 21 {
		testing.expect_value(t, data[0], SET_DELEGATE_SELECTOR)
		expect_bytes(t, data[1:], delegate[:], "delegate data")
	}
	delete(data)
	_, zerr := set_delegate_data(types.Address{})
	testing.expect_value(t, zerr, Error.Invalid_Delegate)
	_, derr2 := set_delegate_data(DEFAULT_ACCOUNT)
	testing.expect_value(t, derr2, Error.Invalid_Delegate)
	verifier := addr_fill(0x33)
	key := make([]u8, 40)
	defer delete(key)
	for i in 0 ..< len(key) {
		key[i] = u8(i + 1)
	}
	kd, kerr := set_key_data(verifier, key)
	testing.expect_value(t, kerr, Error.None)
	testing.expect_value(t, len(kd), 1 + 20 + 40)
	if len(kd) == 61 {
		testing.expect_value(t, kd[0], SET_KEY_SELECTOR)
		expect_bytes(t, kd[1:21], verifier[:], "key verifier")
		expect_bytes(t, kd[21:], key[:], "key bytes")
	}
	delete(kd)
	_, kerr2 := set_key_data(verifier, key[:31])
	testing.expect_value(t, kerr2, Error.Invalid_Key)
	zero_key: [32]u8
	_, kerr3 := set_key_data(verifier, zero_key[:])
	testing.expect_value(t, kerr3, Error.Invalid_Key)
	vkey: [32]u8
	vval: [32]u8
	vkey[0] = 9
	vval[0] = 7
	vd, verr := vouch_data(vkey, vval)
	testing.expect_value(t, verr, Error.None)
	testing.expect_value(t, len(vd), VOUCH_DATA_LENGTH)
	if len(vd) == 65 {
		testing.expect_value(t, vd[0], VOUCH_SELECTOR)
		expect_bytes(t, vd[1:33], vkey[:], "vouch key")
		expect_bytes(t, vd[33:65], vval[:], "vouch value")
	}
	delete(vd)
}

@(test)
test_claims_and_proof_reservation :: proc(t: ^testing.T) {
	if _, err := claim_length(nil); err != .Claim_Too_Short {
		testing.expectf(t, false, "short claim: %v", err)
	}
	if _, err := claim_length([]u8{31, 32}); err != .Claim_Key_Length {
		testing.expectf(t, false, "key len: %v", err)
	}
	if _, err := claim_length([]u8{32, 31}); err != .Claim_Msg_Length {
		testing.expectf(t, false, "msg len: %v", err)
	}
	if _, err := claim_length([]u8{32, 32}); err != .Claim_Truncated {
		testing.expectf(t, false, "truncated: %v", err)
	}
	zero_key: [66]u8
	zero_key[0] = 32
	zero_key[1] = 32
	if _, err := claim_length(zero_key[:]); err != .Claim_Zero_Key {
		testing.expectf(t, false, "zero key: %v", err)
	}
	key := make([]u8, 40)
	defer delete(key)
	for i in 0 ..< len(key) {
		key[i] = u8(i + 1)
	}
	zero_msg: [40]u8
	data, err := proof_data_reserve(key, zero_msg[:32], 65)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, len(data), 2 + 40 + 32 + 65)
	wide: [40]u8
	for i in 0 ..< 40 {
		wide[i] = u8(0xA0 + i)
	}
	buf: [CLAIM_MAX]u8
	n32, rerr := claim_resolve_buf(data, wide, buf[:])
	testing.expect_value(t, rerr, Error.None)
	testing.expect_value(t, n32, 74)
	if n32 == 74 {
		expect_bytes(t, buf[42:74], wide[:32], "resolved 32 msg")
	}
	// 40 zero message substitutes 40 bytes.
	data40, err40 := proof_data_reserve(key, zero_msg[:40], 0)
	testing.expect_value(t, err40, Error.None)
	n40, rerr40 := claim_resolve_buf(data40, wide, buf[:])
	testing.expect_value(t, rerr40, Error.None)
	testing.expect_value(t, n40, 82)
	if n40 == 82 {
		expect_bytes(t, buf[42:82], wide[:40], "resolved 40 msg")
	}
	delete(data40)
	literal: [40]u8
	literal[39] = 1
	datalit, errlit := proof_data_reserve(key, literal[:], 0)
	testing.expect_value(t, errlit, Error.None)
	nlit, rlit := claim_resolve_buf(datalit, wide, buf[:])
	testing.expect_value(t, rlit, Error.None)
	if nlit == 82 {
		expect_bytes(t, buf[42:82], literal[:], "literal msg")
	}
	delete(datalit)
	// A zero message of length 41 is literal.
	zeros41: [41]u8
	data41, err41 := proof_data_reserve(key, zeros41[:], 0)
	testing.expect_value(t, err41, Error.None)
	n41, r41 := claim_resolve_buf(data41, wide, buf[:])
	testing.expect_value(t, r41, Error.None)
	testing.expect_value(t, n41, 2 + 40 + 41)
	if n41 == 83 {
		all_zero := true
		for b in buf[42:83] {
			if b != 0 {
				all_zero = false
			}
		}
		testing.expect(t, all_zero)
	}
	delete(data41)
	if _, e := proof_data_reserve(key[:31], zero_msg[:32], 0); e != .Claim_Key_Length {
		testing.expectf(t, false, "reserve key: %v", e)
	}
	if _, e := proof_data_reserve(key, zero_msg[:32], -1); e != .Proof_Too_Large {
		testing.expectf(t, false, "reserve proof len: %v", e)
	}
	delete(data)
	ka := claim_address_key(addr_fill(0x11))
	all_zero_prefix := true
	for i in 0 ..< 12 {
		if ka[i] != 0 {
			all_zero_prefix = false
		}
	}
	testing.expect(t, all_zero_prefix)
}

@(test)
test_gas_and_fee_budget :: proc(t: ^testing.T) {
	sender := addr_fill(0x11)
	opts := base_options(sender)
	opts.calls = []Call{{
		target = addr_fill(0x22),
		value = types.u256_from_u64(5),
		execution_gas = 10_000,
		state_gas = 0,
	}}
	tx, err := build_secp256k1(opts)
	if err != .None {
		testing.expectf(t, false, "build: %v", err)
		return
	}
	defer builder_destroy(&tx)
	ig, ierr := intrinsic_gas(&tx)
	testing.expect_value(t, ierr, Error.None)
	fg, ferr := calldata_floor_gas(&tx)
	testing.expect_value(t, ferr, Error.None)
	testing.expect(t, ig > FRAME_TX_INTRINSIC_COST)
	testing.expect(t, fg >= FRAME_TX_INTRINSIC_COST)
	max_gas, merr := max_gas_for_tx(&tx)
	testing.expect_value(t, merr, Error.None)
	base_fee := types.u256_from_u64(1_000_000_000)
	blob_fee := types.u256_from_u64(3)
	required, rerr := required_max_fee(&tx, base_fee, blob_fee)
	testing.expect_value(t, rerr, Error.None)
	expected_required, mul_err := types.u256_checked_mul(types.u256_from_u64(max_gas), base_fee)
	testing.expect_value(t, mul_err, types.Error.None)
	testing.expect_value(t, required, expected_required)
	budget, berr := fee_budget(&tx, base_fee, blob_fee)
	testing.expect_value(t, berr, Error.None)
	testing.expect_value(t, budget.required_max_fee, expected_required)
	testing.expect_value(t, budget.blob_gas, 0)
	testing.expect(t, types.u256_cmp(budget.max_cost, required) >= 0)
	// Insufficient max_fee is rejected.
	opts_low := opts
	opts_low.max_fee = types.u256_from_u64(1)
	opts_low.calls[0].value = types.u256_from_u64(0)
	txlow, lerr := build_secp256k1(opts_low)
	if lerr == .None {
		_, lerr2 := fee_budget(&txlow, base_fee, blob_fee)
		testing.expect_value(t, lerr2, Error.Max_Fee_Too_Low)
		builder_destroy(&txlow)
	}
	// Value transfer adds TX_VALUE_COST only to a non-sender target.
	opts_novalue := opts
	opts_novalue.calls[0].value = types.u256_from_u64(0)
	txnov, nerr := build_secp256k1(opts_novalue)
	if nerr == .None {
		ig2, ig2err := intrinsic_gas(&txnov)
		testing.expect_value(t, ig2err, Error.None)
		testing.expect_value(t, ig - ig2, TX_VALUE_COST)
		builder_destroy(&txnov)
	}
	// Protocol-verifier proof bytes get the lower floor rate.
	opts_contract := base_options(sender)
	opts_contract.calls = []Call{{target = addr_fill(0x22), execution_gas = 10_000}}
	tx_contract, cterr := build_secp256k1(opts_contract)
	if cterr != .None {
		return
	}
	defer builder_destroy(&tx_contract)
	floor_protocol, _ := calldata_floor_gas(&tx_contract)
	tx_contract.frames[0].target = addr_fill(0x99)
	floor_contract, _ := calldata_floor_gas(&tx_contract)
	testing.expect_value(t, floor_contract - floor_protocol, u64(SECP256K1_PROOF_LEN) * (FLOOR_GAS_PER_BYTE - PROOF_FLOOR_GAS_PER_BYTE))
}
