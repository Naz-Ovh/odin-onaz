package client

import "core:mem"
import "core:testing"
import types "onaz:chain/evm/types"

@(private)
fee_test_hex :: proc(s: string) -> types.U256 {
	v, err := types.u256_from_hex(s)
	if err != .None {
		panic("malformed fee fixture hex")
	}
	return v
}

@(private)
fee_test_expect_u256 :: proc(t: ^testing.T, got, want: types.U256) {
	testing.expect(t, types.u256_eq(got, want))
}

@(private)
fee_test_expect_err :: proc(t: ^testing.T, err: Error, want: Client_Error) {
	testing.expect(t, err != nil)
	if e, ok := err.(Client_Error); ok {
		testing.expect_value(t, e, want)
	} else {
		testing.expect(t, false)
	}
	e := err
	error_destroy(&e, context.allocator)
}

@(test)
test_fee_eip1559_next_base_fee_known_vectors :: proc(t: ^testing.T) {
	base := types.u256_from_u64(1_000_000_000)
	next, err := eip1559_next_base_fee(base, 15_000_000, 30_000_000)
	testing.expect(t, err == nil)
	fee_test_expect_u256(t, next, base)

	next, err = eip1559_next_base_fee(base, 30_000_000, 30_000_000)
	testing.expect(t, err == nil)
	fee_test_expect_u256(t, next, types.u256_from_u64(1_125_000_000))

	next, err = eip1559_next_base_fee(base, 0, 30_000_000)
	testing.expect(t, err == nil)
	fee_test_expect_u256(t, next, types.u256_from_u64(875_000_000))

	// Odd gas limits use floor(limit/2) target and exact integer rounding.
	next, err = eip1559_next_base_fee(types.u256_from_u64(1_200_000_000), 30_000_001, 30_000_001)
	testing.expect(t, err == nil)
	fee_test_expect_u256(t, next, types.u256_from_u64(1_350_000_010))

	next, err = eip1559_next_base_fee(types.u256_from_u64(100), 3, 3)
	testing.expect(t, err == nil)
	fee_test_expect_u256(t, next, types.u256_from_u64(125))

	next, err = eip1559_next_base_fee(types.u256_from_u64(100), 0, 3)
	testing.expect(t, err == nil)
	fee_test_expect_u256(t, next, types.u256_from_u64(88))

	next, err = eip1559_next_base_fee(types.u256_from_u64(1000), 5, 5)
	testing.expect(t, err == nil)
	fee_test_expect_u256(t, next, types.u256_from_u64(1187))

	// Minimum increase is one wei; decrease may be zero.
	next, err = eip1559_next_base_fee(types.u256_from_u64(1), 2, 2)
	testing.expect(t, err == nil)
	fee_test_expect_u256(t, next, types.u256_from_u64(2))
	next, err = eip1559_next_base_fee(types.u256_from_u64(7), 0, 2)
	testing.expect(t, err == nil)
	fee_test_expect_u256(t, next, types.u256_from_u64(7))

	// Huge base with a product beyond U256 must not false-overflow before /8.
	max := types.U256_MAX
	next, err = eip1559_next_base_fee(max, 1, 20)
	testing.expect(t, err == nil)
	expected := fee_test_hex("0xe333333333333333333333333333333333333333333333333333333333333333")
	fee_test_expect_u256(t, next, expected)

	// Invalid limits/usage and a genuinely overflowing increase are rejected.
	_, err = eip1559_next_base_fee(base, 0, 0)
	fee_test_expect_err(t, err, .Invalid_Params)
	_, err = eip1559_next_base_fee(base, 0, 1)
	fee_test_expect_err(t, err, .Invalid_Params)
	_, err = eip1559_next_base_fee(base, 4, 3)
	fee_test_expect_err(t, err, .Invalid_Params)
	_, err = eip1559_next_base_fee(max, 2, 2)
	fee_test_expect_err(t, err, .Fee_Overflow)
}

@(test)
test_fee_caps_effective_price_and_replacement_vectors :: proc(t: ^testing.T) {
	max := types.u256_from_u64(100)
	tip := types.u256_from_u64(3)
	price, err := eip1559_effective_gas_price(types.u256_from_u64(10), max, tip)
	testing.expect(t, err == nil)
	fee_test_expect_u256(t, price, types.u256_from_u64(13))
	price, err = eip1559_effective_gas_price(types.u256_from_u64(99), max, tip)
	testing.expect(t, err == nil)
	fee_test_expect_u256(t, price, max)
	price, err = eip1559_effective_gas_price(max, max, tip)
	testing.expect(t, err == nil)
	fee_test_expect_u256(t, price, max)

	err = eip1559_validate_fee_caps(max, types.u256_from_u64(101))
	fee_test_expect_err(t, err, .Invalid_Params)
	_, err = eip1559_effective_gas_price(types.u256_from_u64(101), max, tip)
	fee_test_expect_err(t, err, .Invalid_Params)
	price, err = eip1559_effective_gas_price(types.U256_MAX, types.U256_MAX, types.U256_MAX)
	testing.expect(t, err == nil)
	fee_test_expect_u256(t, price, types.U256_MAX)
	price, err = eip1559_effective_gas_price(
		types.u256_from_u64(0),
		types.U256_MAX,
		types.u256_from_u64(0xFFFF_FFFF_FFFF_FFFF),
	)
	testing.expect(t, err == nil)
	fee_test_expect_u256(t, price, types.u256_from_u64(0xFFFF_FFFF_FFFF_FFFF))

	// Replacement bump uses ceil bps and always grows, including zero.
	bump: types.U256
	bump, err = fee_replacement_bump_ceil(types.U256{}, 1000)
	testing.expect(t, err == nil)
	fee_test_expect_u256(t, bump, types.u256_from_u64(1))
	bump, err = fee_replacement_bump_ceil(types.u256_from_u64(1), 1)
	testing.expect(t, err == nil)
	fee_test_expect_u256(t, bump, types.u256_from_u64(2))
	bump, err = fee_replacement_bump_ceil(types.u256_from_u64(1000), 1000)
	testing.expect(t, err == nil)
	fee_test_expect_u256(t, bump, types.u256_from_u64(1100))
	bump, err = fee_replacement_bump_ceil(types.u256_from_u64(1001), 1000)
	testing.expect(t, err == nil)
	fee_test_expect_u256(t, bump, types.u256_from_u64(1102))
	_, err = fee_replacement_bump_ceil(types.u256_from_u64(1000), 0)
	fee_test_expect_err(t, err, .Invalid_Params)
	_, err = fee_replacement_bump_ceil(types.U256_MAX, 1)
	fee_test_expect_err(t, err, .Fee_Overflow)
}

@(test)
test_fee_gas_limit_buffer_vectors_and_no_heap :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	old_alloc := context.allocator
	defer context.allocator = old_alloc
	context.allocator = mem.tracking_allocator(&track)

	g, err := gas_limit_with_buffer(21000, 1000)
	testing.expect(t, err == nil && g == 23100)
	g, err = gas_limit_with_buffer(100, 1234)
	testing.expect(t, err == nil && g == 113)
	g, err = gas_limit_with_buffer(1, 1)
	testing.expect(t, err == nil && g == 2)
	g, err = gas_limit_with_buffer(0, 5000)
	testing.expect(t, err == nil && g == 0)
	g, err = gas_limit_with_buffer(~u64(0), 0)
	testing.expect(t, err == nil && g == ~u64(0))
	_, err = gas_limit_with_buffer(~u64(0), 1)
	fee_test_expect_err(t, err, .Fee_Overflow)

	// Marker/fee math must not allocate.
	base := types.u256_from_u64(1_000_000_000)
	next, nerr := eip1559_next_base_fee(base, 30_000_000, 30_000_000)
	testing.expect(t, nerr == nil && !types.u256_is_zero(next))
	price, perr := eip1559_effective_gas_price(base, types.u256_from_u64(2_000_000_000), types.u256_from_u64(3))
	testing.expect(t, perr == nil && !types.u256_is_zero(price))
	bumped, berr := fee_replacement_bump_ceil(base, 1000)
	testing.expect(t, berr == nil && !types.u256_is_zero(bumped))
	testing.expect_value(t, track.total_allocation_count, 0)
}
