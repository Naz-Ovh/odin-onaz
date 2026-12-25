package evm_frame_tx

import types "onaz:chain/evm/types"

// EIP-8141 gas accounting: intrinsic gas, calldata floor, and the aggregate
// fee budget. All sums are checked.

@(private, require_results)
add_u64 :: #force_inline proc(a, b: u64) -> (u64, Error) {
	if a > max(u64) - b {
		return 0, .Overflow
	}
	return a + b, .None
}

@(private, require_results)
mul_u64 :: #force_inline proc(a, b: u64) -> (u64, Error) {
	if a != 0 && b > max(u64) / a {
		return 0, .Overflow
	}
	return a * b, .None
}

@(private, require_results)
tokens_in :: proc(data: []u8) -> (u64, Error) {
	zero_bytes := 0
	for b in data {
		if b == 0 {
			zero_bytes += 1
		}
	}
	nonzero := u64(len(data) - zero_bytes)
	zero := u64(zero_bytes)
	nz_cost, nerr := mul_u64(nonzero, STANDARD_TOKEN_COST)
	if nerr != .None {
		return 0, nerr
	}
	return add_u64(zero, nz_cost)
}

@(private, require_results)
floor_tokens_in_len :: proc(n: int) -> (u64, Error) {
	return mul_u64(u64(n), STANDARD_TOKEN_COST)
}

@(private, require_results)
frame_data_tokens :: proc(frame: ^Frame) -> (u64, Error) {
	if frame.mode != .Proof {
		return tokens_in(frame.data)
	}
	claim_len, cerr := claim_length(frame.data)
	if cerr != .None {
		return 0, cerr
	}
	claim_tokens, cterr := tokens_in(frame.data[:claim_len])
	if cterr != .None {
		return 0, cterr
	}
	proof_floor, perr := floor_tokens_in_len(len(frame.data) - claim_len)
	if perr != .None {
		return 0, perr
	}
	return add_u64(claim_tokens, proof_floor)
}

@(private, require_results)
value_transfer_cost :: proc(tx: ^Frame_Tx, frame: ^Frame) -> (u64, Error) {
	if types.u256_is_zero(frame.value) {
		return 0, .None
	}
	target, has_target := frame.target.?
	if !has_target || target == tx.sender {
		return 0, .None
	}
	return TX_VALUE_COST, .None
}

// intrinsic_gas returns frame_tx_intrinsic_gas: the fixed transaction cost,
// per-frame cost, priced frame data, and value-transfer costs.
@(require_results)
intrinsic_gas :: proc(tx: ^Frame_Tx) -> (u64, Error) {
	if tx == nil {
		return 0, .Invalid_Rlp
	}
	gas := FRAME_TX_INTRINSIC_COST
	per_frame, pferr := mul_u64(FRAME_TX_PER_FRAME_COST, u64(len(tx.frames)))
	if pferr != .None {
		return 0, pferr
	}
	next_gas, gerr := add_u64(gas, per_frame)
	if gerr != .None {
		return 0, gerr
	}
	gas = next_gas
	for i in 0 ..< len(tx.frames) {
		frame := &tx.frames[i]
		tokens, terr := frame_data_tokens(frame)
		if terr != .None {
			return 0, terr
		}
		cost, cerr := mul_u64(STANDARD_TOKEN_COST, tokens)
		if cerr != .None {
			return 0, cerr
		}
		gas, cerr = add_u64(gas, cost)
		if cerr != .None {
			return 0, cerr
		}
		vcost, verr := value_transfer_cost(tx, frame)
		if verr != .None {
			return 0, verr
		}
		gas, cerr = add_u64(gas, vcost)
		if cerr != .None {
			return 0, cerr
		}
	}
	return gas, .None
}

@(private, require_results)
frame_encoded_len :: proc(frame: ^Frame) -> (u64, Error) {
	payload_len := frame_payload_len_full(frame)
	item_len, ierr := checked_list_len(payload_len)
	if ierr != .None {
		return 0, ierr
	}
	return u64(item_len), .None
}

@(private, require_results)
is_protocol_verifier :: proc(addr: types.Address) -> bool {
	return addr == SECP256K1_VERIFIER || addr == LEANSPHINCS_VERIFIER
}

@(private, require_results)
frame_floor_gas :: proc(frame: ^Frame) -> (u64, Error) {
	frame_len, flerr := frame_encoded_len(frame)
	if flerr != .None {
		return 0, flerr
	}
	proof_bytes := u64(0)
	if frame.mode == .Proof {
		if target, ok := frame.target.?; ok && is_protocol_verifier(target) {
			claim_len, cerr := claim_length(frame.data)
			if cerr != .None {
				return 0, cerr
			}
			proof_bytes = u64(len(frame.data) - claim_len)
		}
	}
	if proof_bytes > frame_len {
		return 0, .Overflow
	}
	other_bytes := frame_len - proof_bytes
	other_gas, oerr := mul_u64(FLOOR_GAS_PER_BYTE, other_bytes)
	if oerr != .None {
		return 0, oerr
	}
	proof_gas, perr := mul_u64(PROOF_FLOOR_GAS_PER_BYTE, proof_bytes)
	if perr != .None {
		return 0, perr
	}
	return add_u64(other_gas, proof_gas)
}

// calldata_floor_gas returns the EIP-7976 calldata floor plus the fixed
// intrinsic cost, with protocol-verifier proofs priced uniformly.
@(require_results)
calldata_floor_gas :: proc(tx: ^Frame_Tx) -> (u64, Error) {
	if tx == nil {
		return 0, .Invalid_Rlp
	}
	gas := FRAME_TX_INTRINSIC_COST
	for i in 0 ..< len(tx.frames) {
		fg, ferr := frame_floor_gas(&tx.frames[i])
		if ferr != .None {
			return 0, ferr
		}
		gas, ferr = add_u64(gas, fg)
		if ferr != .None {
			return 0, ferr
		}
	}
	return gas, .None
}

@(private, require_results)
max_execution_gas :: proc(tx: ^Frame_Tx) -> (u64, Error) {
	intrinsic, ierr := intrinsic_gas(tx)
	if ierr != .None {
		return 0, ierr
	}
	total_exec := u64(0)
	for i in 0 ..< len(tx.frames) {
		next, terr := add_u64(total_exec, tx.frames[i].limits.execution)
		if terr != .None {
			return 0, terr
		}
		total_exec = next
	}
	standard, serr := add_u64(intrinsic, total_exec)
	if serr != .None {
		return 0, serr
	}
	floor, ferr := calldata_floor_gas(tx)
	if ferr != .None {
		return 0, ferr
	}
	return max(standard, floor), .None
}

@(private, require_results)
max_gas_for_tx :: proc(tx: ^Frame_Tx) -> (u64, Error) {
	max_exec, meerr := max_execution_gas(tx)
	if meerr != .None {
		return 0, meerr
	}
	total_state := u64(0)
	for i in 0 ..< len(tx.frames) {
		next, serr := add_u64(total_state, tx.frames[i].limits.state)
		if serr != .None {
			return 0, serr
		}
		total_state = next
	}
	return add_u64(max_exec, total_state)
}

@(private, require_results)
u256_checked_add_err :: #force_inline proc(a, b: types.U256) -> (types.U256, Error) {
	r, err := types.u256_checked_add(a, b)
	if err != .None {
		return {}, .Overflow
	}
	return r, .None
}

@(private, require_results)
u256_checked_mul_err :: #force_inline proc(a, b: types.U256) -> (types.U256, Error) {
	r, err := types.u256_checked_mul(a, b)
	if err != .None {
		return {}, .Overflow
	}
	return r, .None
}

@(private, require_results)
required_fee_for_gas :: proc(tx: ^Frame_Tx, max_gas: u64, base_fee_per_gas: types.U256, blob_base_fee: types.U256) -> (blob_gas: u64, required: types.U256, err: Error) {
	blob_gas, err = mul_u64(GAS_PER_BLOB, u64(len(tx.blob_versioned_hashes)))
	if err != .None {
		return
	}
	exec_fee, ee := u256_checked_mul_err(types.u256_from_u64(max_gas), base_fee_per_gas)
	if ee != .None {
		err = ee
		return
	}
	blob_fee, be := u256_checked_mul_err(types.u256_from_u64(blob_gas), blob_base_fee)
	if be != .None {
		err = be
		return
	}
	total_required, re := u256_checked_add_err(exec_fee, blob_fee)
	if re != .None {
		err = re
		return
	}
	required = total_required
	return
}

// required_max_fee returns max_gas * base_fee_per_gas + blob_gas * blob_base_fee.
@(require_results)
required_max_fee :: proc(tx: ^Frame_Tx, base_fee_per_gas: types.U256, blob_base_fee: types.U256) -> (types.U256, Error) {
	if tx == nil {
		return {}, .Invalid_Rlp
	}
	max_gas, gerr := max_gas_for_tx(tx)
	if gerr != .None {
		return {}, gerr
	}
	_, required, ferr := required_fee_for_gas(tx, max_gas, base_fee_per_gas, blob_base_fee)
	if ferr != .None {
		return {}, ferr
	}
	return required, .None
}

// fee_budget returns required_max_fee and max_cost for the including block.
// It rejects a transaction whose max_fee is below required_max_fee.
@(require_results)
fee_budget :: proc(tx: ^Frame_Tx, base_fee_per_gas: types.U256, blob_base_fee: types.U256) -> (Fee_Budget, Error) {
	out: Fee_Budget
	if tx == nil {
		return out, .Invalid_Rlp
	}
	max_gas, gerr := max_gas_for_tx(tx)
	if gerr != .None {
		return out, gerr
	}
	blob_gas, required, ferr := required_fee_for_gas(tx, max_gas, base_fee_per_gas, blob_base_fee)
	if ferr != .None {
		return out, ferr
	}
	if types.u256_cmp(tx.max_fee, required) < 0 {
		return out, .Max_Fee_Too_Low
	}
	tip_cap, serr := types.u256_checked_sub(tx.max_fee, required)
	if serr != .None {
		return out, .Overflow
	}
	priority, perr := u256_checked_mul_err(tx.max_priority_fee_per_gas, types.u256_from_u64(max_gas))
	if perr != .None {
		return out, perr
	}
	max_priority := priority
	if types.u256_cmp(tip_cap, priority) < 0 {
		max_priority = tip_cap
	}
	max_cost, cerr := u256_checked_add_err(required, max_priority)
	if cerr != .None {
		return out, cerr
	}
	out.blob_gas = blob_gas
	out.required_max_fee = required
	out.max_cost = max_cost
	return out, .None
}
