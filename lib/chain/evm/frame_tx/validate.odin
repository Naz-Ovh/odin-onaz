package evm_frame_tx

import types "onaz:chain/evm/types"

// Static EIP-8141 validation: every constraint of the Constraints section,
// the expiry verifier rules, and the gas-cap checks that need gas sums. Each
// failure has its own named Error.

@(private, require_results)
valid_mode :: proc(mode: Frame_Mode) -> bool {
	return u8(mode) <= u8(Frame_Mode.Proof)
}

@(private, require_results)
is_expiry_frame :: proc(frame: ^Frame) -> bool {
	if frame.mode != .Verify {
		return false
	}
	target, ok := frame.target.?
	return ok && target == EXPIRY_VERIFIER
}

@(private, require_results)
validate_proof_frame :: proc(frame: ^Frame, index: int, frames: []Frame) -> Error {
	if index > 0 && frames[index - 1].mode != .Proof {
		return .Proof_Frame_Order
	}
	if flags_raw(frame.flags) != 0 {
		return .Proof_Flags_Not_Zero
	}
	if !types.u256_is_zero(frame.value) {
		return .Value_Not_Allowed
	}
	claim_len, cerr := claim_length(frame.data)
	if cerr != .None {
		return cerr
	}
	if u64(len(frame.data) - claim_len) > MAX_PROOF_LEN {
		return .Proof_Too_Large
	}
	if frame.limits.state != 0 {
		return .Proof_State_Limit_Not_Zero
	}
	return .None
}

@(private, require_results)
validate_expiry_frame :: proc(frame: ^Frame, count: ^int) -> Error {
	raw := flags_raw(frame.flags)
	if raw != 0 {
		return .Expiry_Flags_Not_Zero
	}
	if !types.u256_is_zero(frame.value) {
		return .Expiry_Value_Not_Zero
	}
	if frame.limits.state != 0 {
		return .Expiry_State_Limit_Not_Zero
	}
	if len(frame.data) != EXPIRY_DATA_LENGTH {
		return .Expiry_Data_Length
	}
	count^ += 1
	if count^ > 1 {
		return .Multiple_Expiry_Frames
	}
	return .None
}

@(private, require_results)
validate_non_proof_frame :: proc(tx: ^Frame_Tx, frame: ^Frame, index: int, expiry_count: ^int) -> Error {
	if is_expiry_frame(frame) {
		if eerr := validate_expiry_frame(frame, expiry_count); eerr != .None {
			return eerr
		}
	}
	raw := flags_raw(frame.flags)
	if raw & ~(APPROVE_SCOPE_MASK | ATOMIC_BATCH_FLAG) != 0 {
		return .Invalid_Flags
	}
	if frame.mode != .Sender && !types.u256_is_zero(frame.value) {
		return .Value_Not_Allowed
	}
	if raw & APPROVE_EXECUTION != 0 {
		target, ok := frame.target.?
		if ok && target != tx.sender {
			return .Execution_Approval_Target
		}
	}
	if raw & ATOMIC_BATCH_FLAG != 0 {
		if frame.mode == .Verify {
			return .Atomic_Batch_On_Verify
		}
		if index + 1 >= len(tx.frames) {
			return .Atomic_Batch_On_Last_Frame
		}
		if tx.frames[index + 1].mode == .Verify {
			return .Atomic_Batch_Followed_By_Verify
		}
	}
	prev_atomic := index > 0 && (flags_raw(tx.frames[index - 1].flags) & ATOMIC_BATCH_FLAG) != 0
	if (raw & ATOMIC_BATCH_FLAG) != 0 || prev_atomic {
		if raw & APPROVE_SCOPE_MASK != 0 {
			return .Batch_Approval_Scope_Not_Zero
		}
	}
	return .None
}

// validate checks every static constraint of EIP-8141, including the gas
// limits and caps, and returns the first named error.
@(require_results)
validate :: proc(tx: ^Frame_Tx) -> Error {
	if tx == nil {
		return .Invalid_Rlp
	}
	if len(tx.frames) == 0 {
		return .Empty_Frames
	}
	if len(tx.frames) > MAX_FRAMES {
		return .Too_Many_Frames
	}
	if tx.nonce == max(u64) {
		return .Nonce_Out_Of_Range
	}
	if tx.max_fee.limbs[2] != 0 || tx.max_fee.limbs[3] != 0 {
		return .Max_Fee_Out_Of_Range
	}
	if tx.max_priority_fee_per_gas.limbs[2] != 0 || tx.max_priority_fee_per_gas.limbs[3] != 0 {
		return .Priority_Fee_Out_Of_Range
	}
	for h in tx.blob_versioned_hashes {
		if h[0] != VERSIONED_HASH_VERSION_KZG {
			return .Invalid_Blob_Hash_Version
		}
	}
	total_exec := u64(0)
	total_state := u64(0)
	expiry_count := 0
	for i in 0 ..< len(tx.frames) {
		frame := &tx.frames[i]
		if !valid_mode(frame.mode) {
			return .Invalid_Frame_Mode
		}
		frame_exec, feerr := add_u64(total_exec, frame.limits.execution)
		if feerr != .None {
			return .Overflow
		}
		total_exec = frame_exec
		frame_state, fserr := add_u64(total_state, frame.limits.state)
		if fserr != .None {
			return .Overflow
		}
		total_state = frame_state
		if frame.mode == .Proof {
			if perr := validate_proof_frame(frame, i, tx.frames); perr != .None {
				return perr
			}
			continue
		}
		if nerr := validate_non_proof_frame(tx, frame, i, &expiry_count); nerr != .None {
			return nerr
		}
	}
	intrinsic, ierr := intrinsic_gas(tx)
	if ierr != .None {
		return ierr
	}
	floor, ferr := calldata_floor_gas(tx)
	if ferr != .None {
		return ferr
	}
	standard_exec, serr := add_u64(intrinsic, total_exec)
	if serr != .None {
		return serr
	}
	max_exec := max(standard_exec, floor)
	if max_exec > TX_MAX_GAS_LIMIT {
		return .Execution_Gas_Limit_Exceeded
	}
	if total_state > max(u64) - max_exec {
		return .Total_Gas_Limit_Exceeded
	}
	if max_exec + total_state > TX_MAX_TOTAL_GAS_LIMIT {
		return .Total_Gas_Limit_Exceeded
	}
	return .None
}
