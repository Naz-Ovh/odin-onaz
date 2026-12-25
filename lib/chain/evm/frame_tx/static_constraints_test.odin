package evm_frame_tx

import "core:testing"
import types "onaz:chain/evm/types"

@(private)
expect_validate_error :: proc(t: ^testing.T, tx: ^Frame_Tx, want: Error, name: string) {
	got := validate(tx)
	if got != want {
		testing.expectf(t, got == want, "%s: got %v want %v", name, got, want)
	}
}

@(private)
build_base_tx :: proc() -> (Frame_Tx, Error) {
	opts := base_options(addr_fill(0x11))
	opts.calls = []Call{{
		target = addr_fill(0x22),
		value = types.u256_from_u64(1),
		execution_gas = 10_000,
	}}
	return build_secp256k1(opts)
}

@(private)
build_expiry_tx :: proc() -> (Frame_Tx, Error) {
	opts := base_options(addr_fill(0x11))
	opts.expiry = u64(1_900_000_000)
	opts.calls = []Call{{
		target = addr_fill(0x22),
		value = types.u256_from_u64(1),
		execution_gas = 10_000,
	}}
	return build_secp256k1(opts)
}

@(private)
build_batch_tx :: proc() -> (Frame_Tx, Error) {
	opts := base_options(addr_fill(0x11))
	opts.atomic_batch = true
	opts.calls = []Call{
		{target = addr_fill(0x22), execution_gas = 10_000},
		{target = addr_fill(0x33), execution_gas = 10_000},
	}
	return build_secp256k1(opts)
}

@(test)
test_validate_basic_field_constraints :: proc(t: ^testing.T) {
	empty: Frame_Tx
	expect_validate_error(t, &empty, .Empty_Frames, "empty frames")
	many: [MAX_FRAMES + 1]Frame
	toomany := Frame_Tx{frames = many[:]}
	expect_validate_error(t, &toomany, .Too_Many_Frames, "too many frames")
	tx, err := build_base_tx()
	if err != .None {
		testing.expectf(t, false, "base build: %v", err)
		return
	}
	defer builder_destroy(&tx)
	testing.expect_value(t, validate(&tx), Error.None)
	tx.nonce = max(u64)
	expect_validate_error(t, &tx, .Nonce_Out_Of_Range, "nonce max")
	tx.nonce = 1
	tx.max_fee.limbs[2] = 1
	expect_validate_error(t, &tx, .Max_Fee_Out_Of_Range, "max fee range")
	tx.max_fee.limbs[2] = 0
	tx.max_priority_fee_per_gas.limbs[3] = 1
	expect_validate_error(t, &tx, .Priority_Fee_Out_Of_Range, "priority range")
	tx.max_priority_fee_per_gas.limbs[3] = 0
	old_blobs := tx.blob_versioned_hashes
	bad_blob: [1]types.Hash
	tx.blob_versioned_hashes = bad_blob[:]
	expect_validate_error(t, &tx, .Invalid_Blob_Hash_Version, "blob version")
	tx.blob_versioned_hashes = old_blobs
	old_mode := tx.frames[0].mode
	tx.frames[0].mode = Frame_Mode(4)
	expect_validate_error(t, &tx, .Invalid_Frame_Mode, "frame mode")
	tx.frames[0].mode = old_mode
	tx.frames[1].value = types.u256_from_u64(1)
	expect_validate_error(t, &tx, .Value_Not_Allowed, "verify value")
	tx.frames[1].value = types.u256_from_u64(0)
	tx.frames[0].value = types.u256_from_u64(1)
	expect_validate_error(t, &tx, .Value_Not_Allowed, "proof value")
	tx.frames[0].value = types.u256_from_u64(0)
	old_flags := tx.frames[2].flags
	tx.frames[2].flags = flags_from_raw(0x08)
	expect_validate_error(t, &tx, .Invalid_Flags, "reserved flags")
	tx.frames[2].flags = old_flags
	f0 := tx.frames[0]
	f1 := tx.frames[1]
	tx.frames[0] = f1
	tx.frames[1] = f0
	expect_validate_error(t, &tx, .Proof_Frame_Order, "proof order")
	tx.frames[0] = f0
	tx.frames[1] = f1
	tx.frames[2].flags = Frame_Flags{.Approve_Execution}
	expect_validate_error(t, &tx, .Execution_Approval_Target, "execution approval target")
	tx.frames[2].flags = old_flags
}

@(test)
test_validate_proof_claim_constraints :: proc(t: ^testing.T) {
	tx, err := build_base_tx()
	if err != .None {
		testing.expectf(t, false, "base build: %v", err)
		return
	}
	defer builder_destroy(&tx)
	proof := &tx.frames[0]
	old_flags := proof.flags
	proof.flags = Frame_Flags{.Elided_Proof}
	expect_validate_error(t, &tx, .Proof_Flags_Not_Zero, "proof flags")
	proof.flags = old_flags
	old_state := proof.limits.state
	proof.limits.state = 1
	expect_validate_error(t, &tx, .Proof_State_Limit_Not_Zero, "proof state")
	proof.limits.state = old_state
	old_data := proof.data
	short: [1]u8 = {0x20}
	proof.data = short[:]
	expect_validate_error(t, &tx, .Claim_Too_Short, "claim short")
	bad_k: [2]u8 = {31, 32}
	proof.data = bad_k[:]
	expect_validate_error(t, &tx, .Claim_Key_Length, "claim key len")
	bad_m: [2]u8 = {32, 31}
	proof.data = bad_m[:]
	expect_validate_error(t, &tx, .Claim_Msg_Length, "claim msg len")
	truncated: [3]u8 = {32, 32, 1}
	proof.data = truncated[:]
	expect_validate_error(t, &tx, .Claim_Truncated, "claim truncated")
	zero_key: [66]u8
	zero_key[0] = 32
	zero_key[1] = 32
	proof.data = zero_key[:]
	expect_validate_error(t, &tx, .Claim_Zero_Key, "claim zero key")
	proof.data = old_data
}

@(test)
test_validate_flags_and_batch_constraints :: proc(t: ^testing.T) {
	tx1, err1 := build_base_tx()
	if err1 != .None {
		return
	}
	defer builder_destroy(&tx1)
	tx1.frames[1].flags = Frame_Flags{.Atomic_Batch}
	expect_validate_error(t, &tx1, .Atomic_Batch_On_Verify, "atomic on verify")
	tx2, err2 := build_base_tx()
	if err2 != .None {
		return
	}
	defer builder_destroy(&tx2)
	tx2.frames[2].flags = Frame_Flags{.Atomic_Batch}
	expect_validate_error(t, &tx2, .Atomic_Batch_On_Last_Frame, "atomic on last")
	tx3, err3 := build_base_tx()
	if err3 != .None {
		return
	}
	defer builder_destroy(&tx3)
	vf := tx3.frames[1]
	tx3.frames[1] = tx3.frames[2]
	tx3.frames[2] = vf
	tx3.frames[1].flags = Frame_Flags{.Atomic_Batch}
	expect_validate_error(t, &tx3, .Atomic_Batch_Followed_By_Verify, "atomic followed by verify")
	tx4, err4 := build_batch_tx()
	if err4 != .None {
		return
	}
	defer builder_destroy(&tx4)
	testing.expect_value(t, validate(&tx4), Error.None)
	old_flags := tx4.frames[2].flags
	tx4.frames[2].flags = Frame_Flags{.Atomic_Batch, .Approve_Payment}
	expect_validate_error(t, &tx4, .Batch_Approval_Scope_Not_Zero, "batch scope first")
	tx4.frames[2].flags = old_flags
	tx4.frames[3].flags = Frame_Flags{.Approve_Payment}
	expect_validate_error(t, &tx4, .Batch_Approval_Scope_Not_Zero, "batch scope terminator")
}

@(test)
test_validate_expiry_constraints :: proc(t: ^testing.T) {
	tx, err := build_expiry_tx()
	if err != .None {
		testing.expectf(t, false, "expiry build: %v", err)
		return
	}
	defer builder_destroy(&tx)
	testing.expect_value(t, validate(&tx), Error.None)
	expiry_frame := &tx.frames[1]
	old_flags := expiry_frame.flags
	expiry_frame.flags = Frame_Flags{.Approve_Payment}
	expect_validate_error(t, &tx, .Expiry_Flags_Not_Zero, "expiry flags")
	expiry_frame.flags = old_flags
	expiry_frame.value = types.u256_from_u64(1)
	expect_validate_error(t, &tx, .Expiry_Value_Not_Zero, "expiry value")
	expiry_frame.value = types.u256_from_u64(0)
	expiry_frame.limits.state = 1
	expect_validate_error(t, &tx, .Expiry_State_Limit_Not_Zero, "expiry state")
	expiry_frame.limits.state = 0
	old_data := expiry_frame.data
	expiry_frame.data = old_data[:7]
	expect_validate_error(t, &tx, .Expiry_Data_Length, "expiry data length")
	expiry_frame.data = old_data
	verify_frame := &tx.frames[2]
	old_target := verify_frame.target
	old_vflags := verify_frame.flags
	old_vdata := verify_frame.data
	eight: [8]u8 = {0, 0, 0, 0, 0, 0, 0, 1}
	verify_frame.target = EXPIRY_VERIFIER
	verify_frame.flags = flags_from_raw(0)
	verify_frame.data = eight[:]
	expect_validate_error(t, &tx, .Multiple_Expiry_Frames, "multiple expiry")
	verify_frame.target = old_target
	verify_frame.flags = old_vflags
	verify_frame.data = old_vdata
}

@(test)
test_validate_gas_cap_constraints :: proc(t: ^testing.T) {
	tx1, err1 := build_base_tx()
	if err1 != .None {
		return
	}
	defer builder_destroy(&tx1)
	tx1.frames[2].limits.execution = TX_MAX_GAS_LIMIT
	expect_validate_error(t, &tx1, .Execution_Gas_Limit_Exceeded, "execution cap")
	tx2, err2 := build_base_tx()
	if err2 != .None {
		return
	}
	defer builder_destroy(&tx2)
	tx2.frames[2].limits.state = TX_MAX_TOTAL_GAS_LIMIT
	expect_validate_error(t, &tx2, .Total_Gas_Limit_Exceeded, "total cap")
}
