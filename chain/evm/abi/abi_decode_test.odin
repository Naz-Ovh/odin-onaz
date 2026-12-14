package abi

import "core:testing"
import types "onaz:chain/evm/types"

// Adversarial decoding: every mutation must be rejected with the
// documented error and with no leaked partial result (the test
// runner's bad-memory check verifies the latter).

copy_bytes_test :: proc(src: []u8) -> []u8 {
	out := make([]u8, len(src))
	copy(out, src)
	return out
}

build_sam_test :: proc(t: ^testing.T) -> ([]Abi_Type, []u8) {
	param_types := parse_types_test(t, "bytes", "bool", "uint256[]")
	values := []Abi_Value{
		Val_Bytes{data = transmute([]u8)string("dave")},
		Val_Bool{value = true},
		Val_Array{items = []Abi_Value{
			Val_Uint{value = types.u256_from_u64(1)},
			Val_Uint{value = types.u256_from_u64(2)},
			Val_Uint{value = types.u256_from_u64(3)},
		}},
	}
	encoded, err := encode_params(param_types, values)
	testing.expect_value(t, err, Error.None)
	return param_types, encoded
}

@(test)
test_decode_bad_offsets :: proc(t: ^testing.T) {
	param_types, encoded := build_sam_test(t)
	defer destroy_types_test(param_types)
	defer delete(encoded)
	{
		// Offset not a multiple of 32.
		mut := copy_bytes_test(encoded)
		defer delete(mut)
		mut[31] = 0x61
		decoded, err := decode_params(param_types, mut)
		testing.expect_value(t, err, Error.Invalid_Offset)
		testing.expect(t, decoded == nil)
	}
	{
		// Offset overflowing any plausible data length.
		mut := copy_bytes_test(encoded)
		defer delete(mut)
		mut[4] = 0x01
		decoded, err := decode_params(param_types, mut)
		testing.expect_value(t, err, Error.Invalid_Offset)
		testing.expect(t, decoded == nil)
	}
	{
		// Offset past end of input (0x1000).
		mut := copy_bytes_test(encoded)
		defer delete(mut)
		mut[30] = 0x10
		mut[31] = 0x00
		decoded, err := decode_params(param_types, mut)
		testing.expect_value(t, err, Error.Invalid_Offset)
		testing.expect(t, decoded == nil)
	}
	{
		// Offset pointing back into the head block.
		mut := copy_bytes_test(encoded)
		defer delete(mut)
		mut[31] = 0x00
		decoded, err := decode_params(param_types, mut)
		testing.expect_value(t, err, Error.Invalid_Offset)
		testing.expect(t, decoded == nil)
	}
	{
		// Truncated tail.
		decoded, err := decode_params(param_types, encoded[:len(encoded) - 10])
		testing.expect_value(t, err, Error.Input_Too_Short)
		testing.expect(t, decoded == nil)
	}
	{
		// Truncated head.
		decoded, err := decode_params(param_types, encoded[:40])
		testing.expect_value(t, err, Error.Input_Too_Short)
		testing.expect(t, decoded == nil)
	}
}

@(test)
test_decode_bad_lengths :: proc(t: ^testing.T) {
	param_types, encoded := build_sam_test(t)
	defer destroy_types_test(param_types)
	defer delete(encoded)
	{
		// bytes length word set to all-ones (overflows u64).
		mut := copy_bytes_test(encoded)
		defer delete(mut)
		for i in 0 ..< 32 {
			mut[96 + i] = 0xFF
		}
		decoded, err := decode_params(param_types, mut)
		testing.expect_value(t, err, Error.Invalid_Length)
		testing.expect(t, decoded == nil)
	}
	{
		// Array length claims 5 elements but only 3 fit.
		mut := copy_bytes_test(encoded)
		defer delete(mut)
		mut[160 + 31] = 5
		decoded, err := decode_params(param_types, mut)
		testing.expect_value(t, err, Error.Input_Too_Short)
		testing.expect(t, decoded == nil)
	}
	{
		// Array length word overflows u64.
		mut := copy_bytes_test(encoded)
		defer delete(mut)
		mut[160] = 0xFF
		decoded, err := decode_params(param_types, mut)
		testing.expect_value(t, err, Error.Invalid_Length)
		testing.expect(t, decoded == nil)
	}
	{
		// Array length 2^40 fits u64 but not the data; it must be
		// rejected before any count-sized allocation.
		mut := copy_bytes_test(encoded)
		defer delete(mut)
		mut[160 + 26] = 0x01
		decoded, err := decode_params(param_types, mut)
		testing.expect_value(t, err, Error.Input_Too_Short)
		testing.expect(t, decoded == nil)
	}
	{
		// bytes length within u64 but beyond the data.
		mut := copy_bytes_test(encoded)
		defer delete(mut)
		mut[96 + 30] = 0x10
		decoded, err := decode_params(param_types, mut)
		testing.expect_value(t, err, Error.Input_Too_Short)
		testing.expect(t, decoded == nil)
	}
}

@(test)
test_decode_bad_padding_scalars :: proc(t: ^testing.T) {
	{
		param_types := parse_types_test(t, "address")
		defer destroy_types_test(param_types)
		values := []Abi_Value{Val_Address{value = address_fill_test(0x11)}}
		encoded, err := encode_params(param_types, values)
		testing.expect_value(t, err, Error.None)
		defer delete(encoded)
		mut := copy_bytes_test(encoded)
		defer delete(mut)
		mut[0] = 1
		decoded, derr := decode_params(param_types, mut)
		testing.expect_value(t, derr, Error.Invalid_Padding)
		testing.expect(t, decoded == nil)
	}
	{
		param_types := parse_types_test(t, "bool")
		defer destroy_types_test(param_types)
		values := []Abi_Value{Val_Bool{value = true}}
		encoded, err := encode_params(param_types, values)
		testing.expect_value(t, err, Error.None)
		defer delete(encoded)
		mut := copy_bytes_test(encoded)
		defer delete(mut)
		mut[31] = 2
		decoded, derr := decode_params(param_types, mut)
		testing.expect_value(t, derr, Error.Invalid_Bool)
		testing.expect(t, decoded == nil)
		mut2 := copy_bytes_test(encoded)
		defer delete(mut2)
		mut2[0] = 1
		decoded2, derr2 := decode_params(param_types, mut2)
		testing.expect_value(t, derr2, Error.Invalid_Padding)
		testing.expect(t, decoded2 == nil)
	}
	{
		param_types := parse_types_test(t, "uint8")
		defer destroy_types_test(param_types)
		values := []Abi_Value{Val_Uint{value = types.u256_from_u64(1)}}
		encoded, err := encode_params(param_types, values)
		testing.expect_value(t, err, Error.None)
		defer delete(encoded)
		mut := copy_bytes_test(encoded)
		defer delete(mut)
		mut[0] = 1
		decoded, derr := decode_params(param_types, mut)
		testing.expect_value(t, derr, Error.Invalid_Padding)
		testing.expect(t, decoded == nil)
	}
	{
		param_types := parse_types_test(t, "int8")
		defer destroy_types_test(param_types)
		neg := []Abi_Value{Val_Int{value = types.I256_NEG_ONE}}
		encoded, err := encode_params(param_types, neg)
		testing.expect_value(t, err, Error.None)
		defer delete(encoded)
		mut := copy_bytes_test(encoded)
		defer delete(mut)
		mut[0] = 0
		decoded, derr := decode_params(param_types, mut)
		testing.expect_value(t, derr, Error.Invalid_Padding)
		testing.expect(t, decoded == nil)
		pos := []Abi_Value{Val_Int{value = types.i256_from_i64(127)}}
		enc2, err2 := encode_params(param_types, pos)
		testing.expect_value(t, err2, Error.None)
		defer delete(enc2)
		mut2 := copy_bytes_test(enc2)
		defer delete(mut2)
		mut2[0] = 0xFF
		decoded2, derr2 := decode_params(param_types, mut2)
		testing.expect_value(t, derr2, Error.Invalid_Padding)
		testing.expect(t, decoded2 == nil)
	}
}

@(test)
test_decode_bad_padding_bytes_string :: proc(t: ^testing.T) {
	{
		param_types := parse_types_test(t, "bytes4")
		defer destroy_types_test(param_types)
		values := []Abi_Value{Val_Fixed_Bytes{data = fixed_bytes_test("abcd").data, len = 4}}
		encoded, err := encode_params(param_types, values)
		testing.expect_value(t, err, Error.None)
		defer delete(encoded)
		mut := copy_bytes_test(encoded)
		defer delete(mut)
		mut[5] = 1
		decoded, derr := decode_params(param_types, mut)
		testing.expect_value(t, derr, Error.Invalid_Padding)
		testing.expect(t, decoded == nil)
	}
	{
		param_types := parse_types_test(t, "string")
		defer destroy_types_test(param_types)
		values := []Abi_Value{Val_String{value = "dave"}}
		encoded, err := encode_params(param_types, values)
		testing.expect_value(t, err, Error.None)
		defer delete(encoded)
		// Data starts at 64; byte 68 is the first padding byte.
		mut := copy_bytes_test(encoded)
		defer delete(mut)
		mut[68] = 1
		decoded, derr := decode_params(param_types, mut)
		testing.expect_value(t, derr, Error.Invalid_Padding)
		testing.expect(t, decoded == nil)
		// Missing final padding bytes are a truncation.
		decoded2, derr2 := decode_params(param_types, encoded[:92])
		testing.expect_value(t, derr2, Error.Input_Too_Short)
		testing.expect(t, decoded2 == nil)
	}
}
