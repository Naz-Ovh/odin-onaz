package client

import "base:runtime"
import "core:testing"
import abi "onaz:chain/evm/abi"
import types "onaz:chain/evm/types"

// Shared helpers for the R2 word-codec differential tests: every direct
// builder must match Abi_Value encoding byte-for-byte, and every direct
// decoder must match Abi_Value decoding on valid and mutated inputs.

@(private)
wp_addr :: proc(b: u8) -> types.Address {
	a: types.Address
	for i in 0 ..< len(a) {
		a[i] = b + u8(i)
	}
	return a
}

@(private)
wp_next :: proc(state: ^u64) -> u64 {
	x := state^
	x ~= x << 13
	x ~= x >> 7
	x ~= x << 17
	state^ = x
	return x
}

@(private)
wp_put_u64_word :: proc(dst: []u8, pos: int, value: u64) {
	w, _ := abi.word_writer_init(dst[pos:], 32)
	abi.word_put_u64(&w, value)
	_, _ = abi.word_writer_done(&w)
}

@(private)
wp_expect_abi_error :: proc(t: ^testing.T, got: Error, want: abi.Error) {
	testing.expect(t, got != nil)
	if got == nil {
		return
	}
	ae, ok := got.(abi.Error)
	testing.expect(t, ok)
	if ok {
		testing.expect_value(t, ae, want)
	}
}

@(private)
wp_expect_abi_error_raw :: proc(t: ^testing.T, got: abi.Error, want: abi.Error) {
	testing.expect_value(t, got, want)
}

@(private)
wp_expect_same_bytes :: proc(t: ^testing.T, got, want: []u8) {
	testing.expect_value(t, len(got), len(want))
	for i in 0 ..< min(len(got), len(want)) {
		testing.expect_value(t, got[i], want[i])
	}
}

@(private)
wp_destroy_types :: proc(types_arr: []abi.Abi_Type, allocator: runtime.Allocator) {
	for &t in types_arr {
		abi.type_destroy(&t, allocator)
	}
	delete(types_arr, allocator)
}

@(private, require_results)
wp_parse_types :: proc(type_strs: []string, allocator: runtime.Allocator) -> (out: []abi.Abi_Type, err: abi.Error) {
	if len(type_strs) == 0 {
		return nil, .None
	}
	res, oerr := make([]abi.Abi_Type, len(type_strs), allocator)
	if oerr != nil {
		return nil, .Alloc_Failed
	}
	for s, i in type_strs {
		t, terr := abi.parse_type(s, allocator)
		if terr != .None {
			for j in 0 ..< i {
				abi.type_destroy(&res[j], allocator)
			}
			delete(res, allocator)
			return nil, terr
		}
		res[i] = t
	}
	return res, .None
}

@(private, require_results)
wp_ref_encode :: proc(
	selector: [4]u8,
	type_strs: []string,
	values: []abi.Abi_Value,
	allocator := context.allocator,
) -> ([]u8, abi.Error) {
	pt, terr := wp_parse_types(type_strs, allocator)
	if terr != .None {
		return nil, terr
	}
	out, err := abi.encode_call_selector(selector, pt, values, allocator)
	wp_destroy_types(pt, allocator)
	return out, err
}

@(private, require_results)
wp_ref_encode_params :: proc(
	type_strs: []string,
	values: []abi.Abi_Value,
	allocator := context.allocator,
) -> ([]u8, abi.Error) {
	pt, terr := wp_parse_types(type_strs, allocator)
	if terr != .None {
		return nil, terr
	}
	out, err := abi.encode_params(pt, values, allocator)
	wp_destroy_types(pt, allocator)
	return out, err
}

@(private, require_results)
wp_ref_decode :: proc(
	type_strs: []string,
	data: []u8,
	allocator := context.allocator,
) -> ([]abi.Abi_Value, abi.Error) {
	pt, terr := wp_parse_types(type_strs, allocator)
	if terr != .None {
		return nil, terr
	}
	vals, err := abi.decode_params(pt, data, allocator)
	wp_destroy_types(pt, allocator)
	return vals, err
}

@(private, require_results)
wp_mutate :: proc(src: []u8, rng: ^u64) -> []u8 {
	if len(src) == 0 {
		return make([]u8, 0)
	}
	r := wp_next(rng)
	switch r % 5 {
	case 0:
		cut := int((r >> 8) % u64(len(src) + 1))
		out := make([]u8, cut)
		copy(out, src[:cut])
		return out
	case 1:
		out := make([]u8, len(src))
		copy(out, src)
		idx := int((r >> 8) % u64(len(out)))
		out[idx] = u8(r >> 24)
		return out
	case 2:
		out := make([]u8, len(src))
		copy(out, src)
		for &b in out {
			b = 0xFF
		}
		return out
	case 3:
		out := make([]u8, len(src))
		copy(out, src)
		idx := int((r >> 8) % u64(len(out)))
		out[idx] = 0
		return out
	}
	out := make([]u8, len(src) + 1)
	copy(out, src)
	out[len(src)] = 0x01
	return out
}

@(private)
wp_expect_u256_decoder :: proc(
	t: ^testing.T,
	decoder: proc(data: []u8, allocator: runtime.Allocator) -> (types.U256, Error),
	data: []u8,
) {
	old, old_err := wp_ref_decode([]string{"uint256"}, data, context.allocator)
	v, verr := decoder(data, context.allocator)
	if old_err != .None {
		wp_expect_abi_error(t, verr, old_err)
		return
	}
	defer abi.values_destroy(old, context.allocator)
	testing.expect(t, verr == nil)
	if verr != nil {
		return
	}
	ov, ok := old[0].(abi.Val_Uint)
	testing.expect(t, ok)
	if ok {
		testing.expect(t, types.u256_eq(v, ov.value))
	}
}

@(private)
wp_expect_address_decoder :: proc(
	t: ^testing.T,
	decoder: proc(data: []u8, allocator: runtime.Allocator) -> (types.Address, Error),
	data: []u8,
) {
	old, old_err := wp_ref_decode([]string{"address"}, data, context.allocator)
	v, verr := decoder(data, context.allocator)
	if old_err != .None {
		wp_expect_abi_error(t, verr, old_err)
		return
	}
	defer abi.values_destroy(old, context.allocator)
	testing.expect(t, verr == nil)
	if verr != nil {
		return
	}
	ov, ok := old[0].(abi.Val_Address)
	testing.expect(t, ok)
	if ok {
		testing.expect_value(t, v, ov.value)
	}
}

@(private)
wp_expect_string_decoder :: proc(
	t: ^testing.T,
	decoder: proc(data: []u8, allocator: runtime.Allocator) -> (string, Error),
	data: []u8,
) {
	old, old_err := wp_ref_decode([]string{"string"}, data, context.allocator)
	v, verr := decoder(data, context.allocator)
	if old_err != .None {
		wp_expect_abi_error(t, verr, old_err)
		return
	}
	ov, ok := old[0].(abi.Val_String)
	testing.expect(t, verr == nil && ok)
	if verr == nil && ok {
		testing.expect_value(t, v, ov.value)
	}
	if len(v) > 0 {
		delete(v, context.allocator)
	}
	abi.values_destroy(old, context.allocator)
}

@(private)
wp_expect_u256_array_decoder :: proc(
	t: ^testing.T,
	decoder: proc(data: []u8, allocator: runtime.Allocator) -> ([]types.U256, Error),
	data: []u8,
) {
	old, old_err := wp_ref_decode([]string{"uint256[]"}, data, context.allocator)
	got, gerr := decoder(data, context.allocator)
	if old_err != .None {
		wp_expect_abi_error(t, gerr, old_err)
		return
	}
	defer abi.values_destroy(old, context.allocator)
	testing.expect(t, gerr == nil)
	if gerr != nil {
		return
	}
	arr, ok := old[0].(abi.Val_Array)
	testing.expect(t, ok)
	if !ok {
		delete(got, context.allocator)
		return
	}
	testing.expect_value(t, len(got), len(arr.items))
	for i in 0 ..< min(len(got), len(arr.items)) {
		ov, vok := arr.items[i].(abi.Val_Uint)
		testing.expect(t, vok)
		if vok {
			testing.expect(t, types.u256_eq(got[i], ov.value))
		}
	}
	delete(got, context.allocator)
}

@(private)
wp_seed_mutations :: proc(
	t: ^testing.T,
	src: []u8,
	check: proc(t: ^testing.T, data: []u8),
	seed: u64,
	count := 20,
) {
	check(t, src)
	rng := seed
	for _ in 0 ..< count {
		mut := wp_mutate(src, &rng)
		check(t, mut)
		delete(mut)
		rng = wp_next(&rng)
	}
}

@(private)
wp_check_u256_decoder_proc :: proc(t: ^testing.T, data: []u8) {
	wp_expect_u256_decoder(t, erc721_decode_balance_of, data)
}

@(private)
wp_check_address_decoder_proc :: proc(t: ^testing.T, data: []u8) {
	wp_expect_address_decoder(t, erc721_decode_owner_of, data)
}

@(private)
wp_check_string_decoder_proc :: proc(t: ^testing.T, data: []u8) {
	wp_expect_string_decoder(t, erc721_decode_token_uri, data)
}

@(test)
test_r2_erc721_calldata_differential :: proc(t: ^testing.T) {
	from := wp_addr(0x11)
	to := wp_addr(0x22)
	ids := [3]types.U256{types.u256_from_u64(0), types.u256_from_u64(42), types.U256_MAX}
	buf: [128]u8
	for id in ids {
		ref, rerr := wp_ref_encode(
			[4]u8{0x63, 0x52, 0x21, 0x1e},
			[]string{"uint256"},
			[]abi.Abi_Value{abi.Val_Uint{value = id}},
		)
		testing.expect_value(t, rerr, abi.Error.None)
		if rerr == .None {
			got, gerr := erc721_owner_of_calldata_buf(id, buf[:])
			testing.expect(t, gerr == nil)
			wp_expect_same_bytes(t, got, ref)
			allocated, aerr := erc721_owner_of_calldata(id, context.allocator)
			testing.expect(t, aerr == nil)
			if aerr == nil {
				wp_expect_same_bytes(t, allocated, ref)
				delete(allocated, context.allocator)
			}
			delete(ref, context.allocator)
		}
		uri_ref, uref_err := wp_ref_encode(
			[4]u8{0xc8, 0x7b, 0x56, 0xdd},
			[]string{"uint256"},
			[]abi.Abi_Value{abi.Val_Uint{value = id}},
		)
		testing.expect_value(t, uref_err, abi.Error.None)
		if uref_err == .None {
			got, gerr := erc721_token_uri_calldata_buf(id, buf[:])
			testing.expect(t, gerr == nil)
			wp_expect_same_bytes(t, got, uri_ref)
			allocated, aerr := erc721_token_uri_calldata(id, context.allocator)
			testing.expect(t, aerr == nil)
			if aerr == nil {
				wp_expect_same_bytes(t, allocated, uri_ref)
				delete(allocated, context.allocator)
			}
			delete(uri_ref, context.allocator)
		}
	}

	bal_ref, berr := wp_ref_encode(
		[4]u8{0x70, 0xa0, 0x82, 0x31},
		[]string{"address"},
		[]abi.Abi_Value{abi.Val_Address{value = from}},
	)
	testing.expect_value(t, berr, abi.Error.None)
	if berr == .None {
		got, gerr := erc721_balance_of_calldata_buf(from, buf[:])
		testing.expect(t, gerr == nil)
		wp_expect_same_bytes(t, got, bal_ref)
		allocated, aerr := erc721_balance_of_calldata(from, context.allocator)
		testing.expect(t, aerr == nil)
		if aerr == nil {
			wp_expect_same_bytes(t, allocated, bal_ref)
			delete(allocated, context.allocator)
		}
		delete(bal_ref, context.allocator)
	}

	id := types.u256_from_u64(7)
	stf_ref, serr := wp_ref_encode(
		[4]u8{0x42, 0x84, 0x2e, 0x0e},
		[]string{"address", "address", "uint256"},
		[]abi.Abi_Value{
			abi.Val_Address{value = from},
			abi.Val_Address{value = to},
			abi.Val_Uint{value = id},
		},
	)
	testing.expect_value(t, serr, abi.Error.None)
	if serr == .None {
		got, gerr := erc721_safe_transfer_from_calldata_buf(from, to, id, buf[:])
		testing.expect(t, gerr == nil)
		wp_expect_same_bytes(t, got, stf_ref)
		allocated, aerr := erc721_safe_transfer_from_calldata(from, to, id, context.allocator)
		testing.expect(t, aerr == nil)
		if aerr == nil {
			wp_expect_same_bytes(t, allocated, stf_ref)
			delete(allocated, context.allocator)
		}
		delete(stf_ref, context.allocator)
	}
}

@(test)
test_r2_erc721_decoder_differential :: proc(t: ^testing.T) {
	word := types.u256_to_be_bytes(types.u256_from_u64(0x1234))
	wp_seed_mutations(t, word[:], wp_check_u256_decoder_proc, 0x11, 20)
	addr_buf: [32]u8
	a := wp_addr(0x33)
	copy(addr_buf[12:], a[:])
	wp_seed_mutations(t, addr_buf[:], wp_check_address_decoder_proc, 0x22, 20)
	sdata, serr := wp_ref_encode_params(
		[]string{"string"},
		[]abi.Abi_Value{abi.Val_String{value = "token/{id}.json"}},
	)
	testing.expect_value(t, serr, abi.Error.None)
	if serr == .None {
		wp_seed_mutations(t, sdata, wp_check_string_decoder_proc, 0x33, 20)
		delete(sdata, context.allocator)
	}
}
