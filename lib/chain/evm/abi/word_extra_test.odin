package abi

import "core:testing"
import types "onaz:chain/evm/types"

// Differential tests for the extra word-level types: bool, intN and bytesN.

@(test)
test_word_bool_writer_reader_differential :: proc(t: ^testing.T) {
	types_arr := [1]Abi_Type{Type_Bool{}}
	for value in ([2]bool{false, true}) {
		vals := [1]Abi_Value{Val_Bool{value = value}}
		want, werr := encode_params(types_arr[:], vals[:], context.allocator)
		testing.expect_value(t, werr, Error.None)
		if werr != .None {
			continue
		}
		defer delete(want, context.allocator)
		buf: [32]u8
		w, wwerr := word_writer_init(buf[:], 32)
		testing.expect_value(t, wwerr, Error.None)
		word_put_bool(&w, value)
		_, done := word_writer_done(&w)
		testing.expect_value(t, done, Error.None)
		for i in 0 ..< 32 {
			testing.expect_value(t, buf[i], want[i])
		}
		r := word_reader_init(want)
		got, rerr := word_reader_bool(&r)
		testing.expect_value(t, rerr, Error.None)
		testing.expect_value(t, got, value)
	}
	valid, _ := encode_params(types_arr[:], []Abi_Value{Val_Bool{value = true}}[:], context.allocator)
	defer delete(valid, context.allocator)
	rng: u64 = 0x1234
	for _ in 0 ..< 32 {
		mut: [32]u8
		data := wi_mutate(valid, mut[:], &rng)
		old, old_err := decode_params(types_arr[:], data, context.allocator)
		r := word_reader_init(data)
		got, rerr := word_reader_bool(&r)
		testing.expect_value(t, rerr, old_err)
		if old_err == .None {
			ov := old[0].(Val_Bool).value
			testing.expect_value(t, got, ov)
			values_destroy(old, context.allocator)
		}
		rng = wi_next(&rng)
	}
}

@(test)
test_word_int_writer_reader_differential :: proc(t: ^testing.T) {
	buf: [32]u8
	values := [2]types.I256{
		{limbs = {0, 0, 0, 0}},
		{limbs = {~u64(0), ~u64(0), ~u64(0), ~u64(0)}},
	}
	for bits := u16(8); bits <= 256; bits += 8 {
		types_arr := [1]Abi_Type{Type_Int{bits = bits}}
		for v in values {
			vals := [1]Abi_Value{Val_Int{value = v}}
			want, werr := encode_params(types_arr[:], vals[:], context.allocator)
			testing.expect_value(t, werr, Error.None)
			if werr != .None {
				continue
			}
			defer delete(want, context.allocator)
			w, wwerr := word_writer_init(buf[:], 32)
			testing.expect_value(t, wwerr, Error.None)
			word_put_int(&w, v)
			_, done := word_writer_done(&w)
			testing.expect_value(t, done, Error.None)
			for i in 0 ..< 32 {
				testing.expect_value(t, buf[i], want[i])
			}
			r := word_reader_init(want)
			got, rerr := word_reader_int(&r, bits)
			testing.expect_value(t, rerr, Error.None)
			testing.expect_value(t, got.limbs, v.limbs)
			rng: u64 = 0x2000 + u64(bits)
			for _ in 0 ..< 8 {
				mut: [32]u8
				data := wi_mutate(want, mut[:], &rng)
				old, old_err := decode_params(types_arr[:], data, context.allocator)
				rr := word_reader_init(data)
				dv, derr := word_reader_int(&rr, bits)
				testing.expect_value(t, derr, old_err)
				if old_err == .None {
					ov := old[0].(Val_Int).value
					testing.expect_value(t, dv.limbs, ov.limbs)
					values_destroy(old, context.allocator)
				}
				rng = wi_next(&rng)
			}
		}
	}
}

@(private)
we_expect_fixed_bytes :: proc(t: ^testing.T, $N: int) {
	types_arr := [1]Abi_Type{Type_Fixed_Bytes{len = u8(N)}}
	pattern: [32]u8
	for i in 0 ..< 32 {
		pattern[i] = u8(i + 1)
	}
	vals := [1]Abi_Value{Val_Fixed_Bytes{data = pattern, len = u8(N)}}
	want, werr := encode_params(types_arr[:], vals[:], context.allocator)
	testing.expect_value(t, werr, Error.None)
	if werr != .None {
		return
	}
	defer delete(want, context.allocator)
	buf: [32]u8
	w, wwerr := word_writer_init(buf[:], 32)
	testing.expect_value(t, wwerr, Error.None)
	word_put_fixed_bytes(&w, pattern[:N])
	_, done := word_writer_done(&w)
	testing.expect_value(t, done, Error.None)
	for i in 0 ..< 32 {
		testing.expect_value(t, buf[i], want[i])
	}
	r := word_reader_init(want)
	got, rerr := word_reader_fixed_bytes(&r, N)
	testing.expect_value(t, rerr, Error.None)
	for i in 0 ..< N {
		testing.expect_value(t, got[i], pattern[i])
	}
	rng: u64 = 0x3000 + u64(N)
	for _ in 0 ..< 24 {
		mut: [32]u8
		data := wi_mutate(want, mut[:], &rng)
		old, old_err := decode_params(types_arr[:], data, context.allocator)
		rr := word_reader_init(data)
		out, derr := word_reader_fixed_bytes(&rr, N)
		testing.expect_value(t, derr, old_err)
		if old_err == .None {
			ov := old[0].(Val_Fixed_Bytes)
			for i in 0 ..< N {
				testing.expect_value(t, out[i], ov.data[i])
			}
			values_destroy(old, context.allocator)
		}
		rng = wi_next(&rng)
	}
}

@(test)
test_word_fixed_bytes_writer_reader_differential :: proc(t: ^testing.T) {
	we_expect_fixed_bytes(t, 1)
	we_expect_fixed_bytes(t, 4)
	we_expect_fixed_bytes(t, 32)
}
