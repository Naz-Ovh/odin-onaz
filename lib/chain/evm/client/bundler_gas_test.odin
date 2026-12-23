package client

import "base:runtime"
import "core:mem"
import "core:strings"
import "core:testing"
import types "onaz:chain/evm/types"

@(private)
BG_NO_PAYMASTER :: `{"preVerificationGas":"0x5208","verificationGasLimit":"0x186a0","callGasLimit":"0x30d40"}`

@(private)
BG_PAYMASTER :: `{"preVerificationGas":"0x5208","verificationGasLimit":"0x186a0","callGasLimit":"0x30d40","paymasterVerificationGasLimit":"0x7530"}`

@(private, require_results)
bg_addr :: proc(hex: string) -> types.Address {
	addr, err := types.address_from_hex(hex)
	assert(err == .None)
	return addr
}

@(private, require_results)
bg_base_op :: proc(with_paymaster: bool) -> User_Operation {
	op := User_Operation{
		version                         = .V08,
		entry_point                     = bg_addr("0x4337084d9e255ff0702461cf8895ce9e3b5ff108"),
		chain_id                        = types.u256_from_u64(1),
		sender                          = bg_addr(ANVIL0_HEX),
		nonce                           = types.u256_from_u64(1),
		verification_gas_limit          = types.u256_from_u64(100000),
		call_gas_limit                  = types.u256_from_u64(200000),
		pre_verification_gas            = types.u256_from_u64(21000),
		max_priority_fee_per_gas        = types.u256_from_u64(1),
		max_fee_per_gas                 = types.u256_from_u64(2),
	}
	if with_paymaster {
		op.paymaster = bg_addr(ANVIL1_HEX)
		op.paymaster_verification_gas_limit = types.u256_from_u64(30000)
		op.paymaster_post_op_gas_limit = types.u256_from_u64(40000)
	}
	return op
}

@(private)
BG_Test_Alloc_State :: struct {
	backing:     runtime.Allocator,
	fail_at:     int,
	alloc_count: int,
}

@(private)
bg_test_alloc_proc :: proc(
	allocator_data: rawptr,
	mode: runtime.Allocator_Mode,
	size, alignment: int,
	old_memory: rawptr,
	old_size: int,
	location := #caller_location,
) -> ([]u8, runtime.Allocator_Error) {
	state := (^BG_Test_Alloc_State)(allocator_data)
	switch mode {
	case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
		idx := state.alloc_count
		state.alloc_count += 1
		if state.fail_at >= 0 && idx >= state.fail_at {
			return nil, .Out_Of_Memory
		}
		return state.backing.procedure(
			state.backing.data, mode, size, alignment, old_memory, old_size, location,
		)
	case .Free, .Free_All, .Query_Features, .Query_Info:
		return state.backing.procedure(
			state.backing.data, mode, size, alignment, old_memory, old_size, location,
		)
	}
	return nil, .Mode_Not_Implemented
}

@(private, require_results)
bg_test_allocator :: proc(state: ^BG_Test_Alloc_State) -> runtime.Allocator {
	return runtime.Allocator{procedure = bg_test_alloc_proc, data = state}
}

@(private)
bg_test_track_clean :: proc(t: ^testing.T, track: ^mem.Tracking_Allocator) {
	testing.expect_value(t, track.current_memory_allocated, i64(0))
	testing.expect_value(t, len(track.allocation_map), 0)
	testing.expect_value(t, len(track.bad_free_array), 0)
}

@(private, require_results)
bg_with_pre :: proc(pre_value: string) -> string {
	b := strings.builder_make()
	defer strings.builder_destroy(&b)
	strings.write_string(&b, `{"preVerificationGas":"`)
	strings.write_string(&b, pre_value)
	strings.write_string(&b, `","verificationGasLimit":"0x1","callGasLimit":"0x1"}`)
	out, cerr := strings.clone(strings.to_string(b))
	assert(cerr == nil)
	return out
}

@(test)
test_bundler_gas_valid_paymaster_and_postop_rules :: proc(t: ^testing.T) {
	state := BG_Test_Alloc_State{backing = context.allocator, fail_at = -1}
	alloc := bg_test_allocator(&state)
	estimate, err := bundler_estimate_user_operation_gas_result(BG_NO_PAYMASTER, false, alloc)
	testing.expect_value(t, err, Bundler_Gas_Error.None)
	testing.expect(t, types.u256_eq(estimate.pre_verification_gas, types.u256_from_u64(0x5208)))
	testing.expect(t, types.u256_eq(estimate.verification_gas_limit, types.u256_from_u64(0x186a0)))
	testing.expect(t, types.u256_eq(estimate.call_gas_limit, types.u256_from_u64(0x30d40)))
	testing.expect(t, estimate.paymaster_verification_gas_limit == nil)
	testing.expect_value(t, state.alloc_count, 0)

	estimate, err = bundler_estimate_user_operation_gas_result(BG_PAYMASTER, true, alloc)
	testing.expect_value(t, err, Bundler_Gas_Error.None)
	pm_value, has_pm := estimate.paymaster_verification_gas_limit.?
	testing.expect(t, has_pm && types.u256_eq(pm_value, types.u256_from_u64(0x7530)))
	testing.expect_value(t, state.alloc_count, 0)
	base_pm := bg_base_op(true)
	estimate, err = bundler_estimate_user_operation_gas_for_operation(&base_pm, BG_PAYMASTER, alloc)
	testing.expect_value(t, err, Bundler_Gas_Error.None)
	_, nil_op_err := bundler_estimate_user_operation_gas_for_operation(nil, BG_PAYMASTER, alloc)
	testing.expect_value(t, nil_op_err, Bundler_Gas_Error.Null_Operation)

	reordered := "  " + `{"callGasLimit":"0x0","verificationGasLimit":"0x1","preVerificationGas":"0x2"}` + "\n"
	estimate, err = bundler_estimate_user_operation_gas_result(reordered, false, alloc)
	testing.expect_value(t, err, Bundler_Gas_Error.None)
	testing.expect(t, types.u256_is_zero(estimate.call_gas_limit))

	_, err = bundler_estimate_user_operation_gas_result(BG_NO_PAYMASTER, true, alloc)
	testing.expect_value(t, err, Bundler_Gas_Error.Missing_Field)
	_, err = bundler_estimate_user_operation_gas_result(BG_PAYMASTER, false, alloc)
	testing.expect_value(t, err, Bundler_Gas_Error.Unexpected_Field)

	post_op := `{"preVerificationGas":"0x1","verificationGasLimit":"0x2","callGasLimit":"0x3","paymasterVerificationGasLimit":"0x4","paymasterPostOpGasLimit":"0x9c40","verificationGas":"0x5"}`
	with_extras, extras_err := bundler_estimate_user_operation_gas_result(post_op, true, alloc)
	testing.expect_value(t, extras_err, Bundler_Gas_Error.None)
	testing.expect(t, types.u256_eq(with_extras.call_gas_limit, types.u256_from_u64(3)) &&
		with_extras.paymaster_verification_gas_limit != nil)
	_, err = bundler_estimate_user_operation_gas_result(post_op, false, alloc)
	testing.expect_value(t, err, Bundler_Gas_Error.Unexpected_Field)
}

@(test)
test_bundler_gas_canonical_quantities :: proc(t: ^testing.T) {
	bad_values := [8]string{"0x", "0x01", "0x00", "1", "0x1g", "0x-1", " 0x1", "0x1 "}
	for value in bad_values {
		raw := bg_with_pre(value)
		defer delete(raw)
		_, err := bundler_estimate_user_operation_gas_result(raw, false)
		testing.expect_value(t, err, Bundler_Gas_Error.Invalid_Quantity)
	}
	over_raw := bg_with_pre(
		"0x10000000000000000000000000000000000000000000000000000000000000000",
	)
	defer delete(over_raw)
	_, over_err := bundler_estimate_user_operation_gas_result(over_raw, false)
	testing.expect_value(t, over_err, Bundler_Gas_Error.Overflow)

	wrong_types := [5]string{
		`{"preVerificationGas":1,"verificationGasLimit":"0x1","callGasLimit":"0x1"}`,
		`{"preVerificationGas":null,"verificationGasLimit":"0x1","callGasLimit":"0x1"}`,
		`{"preVerificationGas":true,"verificationGasLimit":"0x1","callGasLimit":"0x1"}`,
		`{"preVerificationGas":[],"verificationGasLimit":"0x1","callGasLimit":"0x1"}`,
		`{"preVerificationGas":{},"verificationGasLimit":"0x1","callGasLimit":"0x1"}`,
	}
	for raw in wrong_types {
		_, err := bundler_estimate_user_operation_gas_result(raw, false)
		testing.expect_value(t, err, Bundler_Gas_Error.Wrong_Type)
	}
}

@(test)
test_bundler_gas_malformed_json_and_bounds :: proc(t: ^testing.T) {
	bad_json := [8]string{
		`{`,
		`{"preVerificationGas":"0x1","verificationGasLimit":"0x1","callGasLimit":"0x1"}x`,
		`{"preVerificationGas":"0x1","verificationGasLimit":"0x1","callGasLimit":"0x1",}`,
		`{"preVerificationGas" "0x1"}`,
		`{"preVerificationGas":"0x1",}`,
		`{"preVerificationGas":"\q","verificationGasLimit":"0x1","callGasLimit":"0x1"}`,
		`{"preVerificationGas":"0x1"`,
		`{"preVerificationGas":"0x1","verificationGasLimit":"0x1"`,
	}
	for raw in bad_json {
		_, err := bundler_estimate_user_operation_gas_result(raw, false)
		testing.expect_value(t, err, Bundler_Gas_Error.Invalid_Json)
	}
	_, wrong_root := bundler_estimate_user_operation_gas_result(`[]`, false)
	testing.expect_value(t, wrong_root, Bundler_Gas_Error.Wrong_Type)
	_, null_root := bundler_estimate_user_operation_gas_result(`null`, false)
	testing.expect_value(t, null_root, Bundler_Gas_Error.Wrong_Type)
	deep := `{"preVerificationGas":[[[[[[[[[]]]]]]]]],"verificationGasLimit":"0x1","callGasLimit":"0x1"}`
	_, deep_err := bundler_estimate_user_operation_gas_result(deep, false)
	testing.expect_value(t, deep_err, Bundler_Gas_Error.Invalid_Json)

	_, empty_err := bundler_estimate_user_operation_gas_result("", false)
	testing.expect_value(t, empty_err, Bundler_Gas_Error.Invalid_Size)
	padded := make([]u8, BUNDLER_GAS_MAX_RESULT_BYTES, context.allocator)
	defer delete(padded)
	for &b in padded {
		b = ' '
	}
	copy(padded[(len(padded) - len(BG_NO_PAYMASTER)) / 2:], BG_NO_PAYMASTER)
	_, max_err := bundler_estimate_user_operation_gas_result(
		string(padded[:BUNDLER_GAS_MAX_RESULT_BYTES]), false,
	)
	testing.expect_value(t, max_err, Bundler_Gas_Error.None)
	over := make([]u8, BUNDLER_GAS_MAX_RESULT_BYTES + 1, context.allocator)
	defer delete(over)
	copy(over, padded)
	over[BUNDLER_GAS_MAX_RESULT_BYTES] = ' '
	_, over_err := bundler_estimate_user_operation_gas_result(string(over), false)
	testing.expect_value(t, over_err, Bundler_Gas_Error.Invalid_Size)
}

@(test)
test_bundler_gas_duplicates_missing_and_extra_fields :: proc(t: ^testing.T) {
	dup := `{"preVerificationGas":"0x1","preVerificationGas":"0x2","verificationGasLimit":"0x1","callGasLimit":"0x1"}`
	_, dup_err := bundler_estimate_user_operation_gas_result(dup, false)
	testing.expect_value(t, dup_err, Bundler_Gas_Error.Duplicate_Field)
	escaped_dup := `{"preVerification\u0047as":"0x1","preVerificationGas":"0x2","verificationGasLimit":"0x1","callGasLimit":"0x1"}`
	_, escaped_dup_err := bundler_estimate_user_operation_gas_result(escaped_dup, false)
	testing.expect_value(t, escaped_dup_err, Bundler_Gas_Error.Duplicate_Field)

	extras := `{"preVerificationGas":"0x1","verificationGasLimit":"0x2","callGasLimit":"0x3","paymasterPostOpGasLimit":"0x9c40","verificationGas":{"legacy":[1,true,null,"x"]},"extra":[]}`
	est, extras_err := bundler_estimate_user_operation_gas_result(extras, false)
	testing.expect_value(t, extras_err, Bundler_Gas_Error.None)
	testing.expect(t, types.u256_eq(est.pre_verification_gas, types.u256_from_u64(1)) &&
		types.u256_eq(est.verification_gas_limit, types.u256_from_u64(2)) &&
		types.u256_eq(est.call_gas_limit, types.u256_from_u64(3)) &&
		est.paymaster_verification_gas_limit == nil)
	for raw in ([2]string{
		`{"preVerificationGas":"0x1","verificationGasLimit":"0x2","callGasLimit":"0x3","extra":[1,]}`,
		`{"preVerificationGas":"0x1","verificationGasLimit":"0x2","callGasLimit":"0x3","deep":[[[[[[[[]]]]]]]]}`,
	}) {
		_, err := bundler_estimate_user_operation_gas_result(raw, false)
		testing.expect_value(t, err, Bundler_Gas_Error.Invalid_Json)
	}
	for raw in ([3]string{
		`{"verificationGasLimit":"0x1","callGasLimit":"0x1"}`,
		`{"preVerificationGas":"0x1","callGasLimit":"0x1"}`,
		`{"preVerificationGas":"0x1","verificationGasLimit":"0x1"}`,
	}) {
		_, err := bundler_estimate_user_operation_gas_result(raw, false)
		testing.expect_value(t, err, Bundler_Gas_Error.Missing_Field)
	}

	limit_b := strings.builder_make()
	defer strings.builder_destroy(&limit_b)
	strings.write_string(&limit_b, `{"preVerificationGas":"0x1","verificationGasLimit":"0x2","callGasLimit":"0x3"`)
	for _ in 0 ..< BUNDLER_GAS_MAX_FIELDS - 3 {
		strings.write_string(&limit_b, `,"x":1`)
	}
	strings.write_byte(&limit_b, '}')
	_, limit_err := bundler_estimate_user_operation_gas_result(strings.to_string(limit_b), false)
	testing.expect_value(t, limit_err, Bundler_Gas_Error.None)

	strings.builder_reset(&limit_b)
	strings.write_string(&limit_b, `{"preVerificationGas":"0x1","verificationGasLimit":"0x2","callGasLimit":"0x3"`)
	for _ in 0 ..< BUNDLER_GAS_MAX_FIELDS - 2 {
		strings.write_string(&limit_b, `,"x":1`)
	}
	strings.write_byte(&limit_b, '}')
	_, over_fields_err := bundler_estimate_user_operation_gas_result(strings.to_string(limit_b), false)
	testing.expect_value(t, over_fields_err, Bundler_Gas_Error.Invalid_Size)
}

@(test)
test_bundler_gas_escaped_oom_cleanup :: proc(t: ^testing.T) {
	escaped_key := `{"preVerification\u0047as":"0x1","verificationGasLimit":"0x2","callGasLimit":"0x3"}`
	escaped_value := `{"preVerificationGas":"\u0030x1","verificationGasLimit":"0x2","callGasLimit":"0x3"}`
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	tracked := mem.tracking_allocator(&track)
	for raw in ([2]string{escaped_key, escaped_value}) {
		saw_oom, saw_ok := false, false
		for limit in 0 ..< 16 {
			mem.tracking_allocator_reset(&track)
			state := BG_Test_Alloc_State{backing = tracked, fail_at = limit}
			estimate, err := bundler_estimate_user_operation_gas_result(
				raw, false, bg_test_allocator(&state),
			)
			testing.expect(t, types.u256_eq(estimate.pre_verification_gas, types.u256_from_u64(1)) ||
				err != .None)
			if err == .None {
				saw_ok = true
				bg_test_track_clean(t, &track)
				break
			}
			saw_oom = true
			testing.expect_value(t, err, Bundler_Gas_Error.Alloc_Failed)
			bg_test_track_clean(t, &track)
		}
		testing.expect(t, saw_oom && saw_ok)
	}
}

@(test)
test_bundler_gas_aa94_verification_and_postop_preservation :: proc(t: ^testing.T) {
	max120 := types.u256_from_u128((u128(1) << 120) - 1)
	over120 := types.u256_from_u128(u128(1) << 120)
	base_no_pm := bg_base_op(false)
	base_pm := bg_base_op(true)

	estimate := Bundler_Gas_Estimate{
		pre_verification_gas = max120,
		verification_gas_limit = max120,
		call_gas_limit = max120,
	}
	updated, uerr := bundler_gas_apply_aa94(&base_no_pm, estimate)
	testing.expect_value(t, uerr, User_Operation_Error.None)
	testing.expect(t, types.u256_eq(updated.pre_verification_gas, max120) &&
		types.u256_eq(updated.verification_gas_limit, max120) &&
		types.u256_eq(updated.call_gas_limit, max120))
	testing.expect(t, types.u256_is_zero(updated.paymaster_post_op_gas_limit))

	pm_estimate := estimate
	pm_estimate.paymaster_verification_gas_limit = max120
	updated_pm, pm_err := bundler_gas_apply_aa94(&base_pm, pm_estimate)
	testing.expect_value(t, pm_err, User_Operation_Error.None)
	testing.expect(t, types.u256_eq(updated_pm.paymaster_verification_gas_limit, max120))
	testing.expect(t, types.u256_eq(updated_pm.paymaster_post_op_gas_limit, types.u256_from_u64(40000)))

	over_estimate := Bundler_Gas_Estimate{pre_verification_gas = over120}
	testing.expect_value(
		t, bundler_gas_check_aa94(&base_no_pm, over_estimate),
		User_Operation_Error.EntryPoint_AA94_Overflow,
	)
	over_estimate = Bundler_Gas_Estimate{verification_gas_limit = over120}
	testing.expect_value(
		t, bundler_gas_check_aa94(&base_no_pm, over_estimate),
		User_Operation_Error.EntryPoint_AA94_Overflow,
	)
	over_estimate = Bundler_Gas_Estimate{call_gas_limit = over120}
	testing.expect_value(
		t, bundler_gas_check_aa94(&base_no_pm, over_estimate),
		User_Operation_Error.EntryPoint_AA94_Overflow,
	)
	over_pm := Bundler_Gas_Estimate{paymaster_verification_gas_limit = over120}
	testing.expect_value(
		t, bundler_gas_check_aa94(&base_pm, over_pm),
		User_Operation_Error.EntryPoint_AA94_Overflow,
	)

	over_post_base := base_pm
	over_post_base.paymaster_post_op_gas_limit = over120
	testing.expect_value(
		t, bundler_gas_check_aa94(&over_post_base, pm_estimate),
		User_Operation_Error.EntryPoint_AA94_Overflow,
	)
	_, mismatch_a := bundler_gas_apply_aa94(&base_no_pm, pm_estimate)
	testing.expect_value(t, mismatch_a, User_Operation_Error.Invalid_Paymaster)
	_, mismatch_b := bundler_gas_apply_aa94(&base_pm, estimate)
	testing.expect_value(t, mismatch_b, User_Operation_Error.Invalid_Paymaster)
	_, nil_err := bundler_gas_apply_aa94(nil, estimate)
	testing.expect_value(t, nil_err, User_Operation_Error.Null_Operation)
}
