package client

import types "onaz:chain/evm/types"

// Checked fee arithmetic shared by wallet and transaction hosts. All routines
// are allocation-free and return Client_Error values through the package Error
// union: Invalid_Params for invalid bounds, Fee_Overflow for unrepresentable
// results.

FEE_BPS_DENOMINATOR :: u64(10_000)

@(private, require_results)
fee_invalid_params :: proc() -> Error {
	return Error(Client_Error.Invalid_Params)
}

@(private, require_results)
fee_overflow :: proc() -> Error {
	return Error(Client_Error.Fee_Overflow)
}

// For positive m, (2^64-1)*m + (m-1) < 2^64*m, so carry stays below m.
// Each u64(t) keeps the low limb; the shifted high bits feed the next limb.
// The last carry fits u64. A zero multiplier produces five zero limbs.
@(private, require_results)
fee_mul_u64_5limb :: proc(value: types.U256, multiplier: u64) -> [5]u64 {
	out: [5]u64
	carry: u128
	for i in 0 ..< 4 {
		t := u128(value.limbs[i]) * u128(multiplier) + carry
		out[i] = u64(t)
		carry = t >> 64
	}
	out[4] = u64(carry)
	return out
}

// With denominator nonzero, r < denominator gives cur = (r<<64)|limb <
// denominator*2^64 <= (2^64-1)*2^64 < 2^128; each quotient limb and remainder
// therefore fit u64 without truncation.
@(private, require_results)
fee_div_5limb_u64 :: proc(product: [5]u64, denominator: u64) -> (q: [5]u64, rem: u64) {
	r: u64
	for i := 4; i >= 0; i -= 1 {
		cur := (u128(r) << 64) | u128(product[i])
		q[i] = u64(cur / u128(denominator))
		r = u64(cur % u128(denominator))
	}
	return q, r
}

// fee_mul_div_limbs computes floor(value * numerator / denominator) as five
// little-endian limbs plus remainder. numerator and denominator are nonzero.
// It uses a direct u128 product when value fits u64, otherwise one 5-limb
// product followed by division by u64; no 256x256 multiplication is needed.
@(private, require_results)
fee_mul_div_limbs :: proc(
	value: types.U256,
	numerator: u64,
	denominator: u64,
) -> (q: [5]u64, rem: u64) {
	if v64, v_err := types.u256_to_u64(value); v_err == .None {
		if v64 == 0 {
			return {}, 0
		}
		// v64*numerator < 2^128, so quotient fits limbs 0..1 and remainder
		// is < denominator <= 2^64-1. Result q is zero-initialized for limbs 2..4.
		product := u128(v64) * u128(numerator)
		quotient := product / u128(denominator)
		q[0] = u64(quotient)
		q[1] = u64(quotient >> 64)
		return q, u64(product % u128(denominator))
	}
	product := fee_mul_u64_5limb(value, numerator)
	return fee_div_5limb_u64(product, denominator)
}

@(private, require_results)
fee_limbs_div_8_checked :: proc(q: [5]u64) -> (types.U256, bool) {
	if q[4] >> 3 != 0 {
		return {}, false
	}
	out: types.U256
	out.limbs[0] = (q[0] >> 3) | (q[1] << 61)
	out.limbs[1] = (q[1] >> 3) | (q[2] << 61)
	out.limbs[2] = (q[2] >> 3) | (q[3] << 61)
	out.limbs[3] = (q[3] >> 3) | (q[4] << 61)
	return out, true
}

@(private, require_results)
fee_next_base_fee_change :: proc(
	parent_base_fee: types.U256,
	delta: u64,
	target: u64,
) -> (types.U256, Error) {
	q, _ := fee_mul_div_limbs(parent_base_fee, delta, target)
	change, fit := fee_limbs_div_8_checked(q)
	if !fit {
		return {}, fee_overflow()
	}
	return change, nil
}

// eip1559_next_base_fee applies the post-London base-fee transition with
// target = parent_gas_limit / 2 (floor for odd limits), exact integer floors,
// the +1 minimum increase, and checked U256 growth.
@(require_results)
eip1559_next_base_fee :: proc(
	parent_base_fee: types.U256,
	parent_gas_used: u64,
	parent_gas_limit: u64,
) -> (types.U256, Error) {
	target := parent_gas_limit / 2
	if target == 0 || parent_gas_used > parent_gas_limit {
		return {}, fee_invalid_params()
	}
	if parent_gas_used == target {
		return parent_base_fee, nil
	}
	if parent_gas_used > target {
		delta := parent_gas_used - target
		change, err := fee_next_base_fee_change(parent_base_fee, delta, target)
		if err != nil {
			return {}, err
		}
		if types.u256_is_zero(change) {
			change = types.u256_from_u64(1)
		}
		next, add_err := types.u256_checked_add(parent_base_fee, change)
		if add_err != .None {
			return {}, fee_overflow()
		}
		return next, nil
	}
	delta := target - parent_gas_used
	change, err := fee_next_base_fee_change(parent_base_fee, delta, target)
	if err != nil {
		return {}, err
	}
	next, sub_err := types.u256_checked_sub(parent_base_fee, change)
	if sub_err != .None {
		return {}, Error(Client_Error.Internal)
	}
	return next, nil
}

// eip1559_validate_fee_caps requires max_priority_fee_per_gas <= max_fee_per_gas.
@(require_results)
eip1559_validate_fee_caps :: proc(
	max_fee_per_gas: types.U256,
	max_priority_fee_per_gas: types.U256,
) -> Error {
	if types.u256_lt(max_fee_per_gas, max_priority_fee_per_gas) {
		return fee_invalid_params()
	}
	return nil
}

// eip1559_effective_gas_price returns min(max_fee, base_fee + min(tip,
// max_fee - base_fee)), requiring caps and base_fee <= max_fee. It avoids a
// false overflow when base_fee + priority_fee_per_gas exceeds U256.
@(require_results)
eip1559_effective_gas_price :: proc(
	base_fee: types.U256,
	max_fee_per_gas: types.U256,
	max_priority_fee_per_gas: types.U256,
) -> (types.U256, Error) {
	if err := eip1559_validate_fee_caps(max_fee_per_gas, max_priority_fee_per_gas);
		err != nil {
		return {}, err
	}
	if types.u256_lt(max_fee_per_gas, base_fee) {
		return {}, fee_invalid_params()
	}
	headroom, sub_err := types.u256_checked_sub(max_fee_per_gas, base_fee)
	if sub_err != .None {
		return {}, Error(Client_Error.Internal)
	}
	if types.u256_le(headroom, max_priority_fee_per_gas) {
		return max_fee_per_gas, nil
	}
	effective, add_err := types.u256_checked_add(base_fee, max_priority_fee_per_gas)
	if add_err != .None {
		return {}, fee_overflow()
	}
	return effective, nil
}

// fee_replacement_bump_ceil returns old_fee + max(ceil(old_fee*bump_bps/10000), 1).
// bump_bps == 0 is rejected; old_fee == 0 yields 1, so accepted results grow.
@(require_results)
fee_replacement_bump_ceil :: proc(
	old_fee: types.U256,
	bump_bps: u32,
) -> (types.U256, Error) {
	if bump_bps == 0 {
		return {}, fee_invalid_params()
	}
	q, rem := fee_mul_div_limbs(old_fee, u64(bump_bps), FEE_BPS_DENOMINATOR)
	if q[4] != 0 {
		return {}, fee_overflow()
	}
	bump := types.U256{limbs = {q[0], q[1], q[2], q[3]}}
	if rem != 0 {
		with_round, add_err := types.u256_checked_add(bump, types.u256_from_u64(1))
		if add_err != .None {
			return {}, fee_overflow()
		}
		bump = with_round
	}
	if types.u256_is_zero(bump) {
		bump = types.u256_from_u64(1)
	}
	next, sum_err := types.u256_checked_add(old_fee, bump)
	if sum_err != .None {
		return {}, fee_overflow()
	}
	return next, nil
}

// gas_limit_with_buffer returns ceil(estimate*(10000+buffer_bps)/10000),
// checked against u64 overflow. A zero estimate remains zero.
@(require_results)
gas_limit_with_buffer :: proc(estimate: u64, buffer_bps: u32) -> (u64, Error) {
	factor := FEE_BPS_DENOMINATOR + u64(buffer_bps)
	product := u128(estimate) * u128(factor)
	rounded := (product + u128(FEE_BPS_DENOMINATOR - 1)) / u128(FEE_BPS_DENOMINATOR)
	if rounded > u128(~u64(0)) {
		return 0, fee_overflow()
	}
	return u64(rounded), nil
}
