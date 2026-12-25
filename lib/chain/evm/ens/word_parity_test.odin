package ens

import "base:runtime"
import "core:testing"
import abi "onaz:chain/evm/abi"
import types "onaz:chain/evm/types"

// R2 differential tests: every ENS builder matches the Abi_Value encoding, and
// every decoder matches Abi_Value decoding mapped through the historical
// Invalid_Response boundary, on valid and mutated inputs.

@(private)
ew_addr :: proc(b: u8) -> types.Address {
	a: types.Address
	for i in 0 ..< len(a) {
		a[i] = b + u8(i)
	}
	return a
}

@(private)
ew_hash :: proc(b: u8) -> types.Hash {
	h: types.Hash
	for i in 0 ..< len(h) {
		h[i] = b + u8(i)
	}
	return h
}

@(private)
ew_next :: proc(state: ^u64) -> u64 {
	x := state^
	x ~= x << 13
	x ~= x >> 7
	x ~= x << 17
	state^ = x
	return x
}

@(private)
ew_mutate :: proc(src: []u8, rng: ^u64) -> []u8 {
	if len(src) == 0 {
		return make([]u8, 0)
	}
	r := ew_next(rng)
	out := make([]u8, len(src))
	copy(out, src)
	switch r % 4 {
	case 0:
		return out[:int((r >> 8) % u64(len(out) + 1))]
	case 1:
		out[int((r >> 8) % u64(len(out)))] = u8(r >> 32)
	case 2:
		for &b in out {
			b = 0xFF
		}
	case 3:
		out[int((r >> 8) % u64(len(out)))] = 0
	}
	return out
}

@(private, require_results)
ew_parse_types :: proc(type_strs: []string, allocator: runtime.Allocator) -> (out: []abi.Abi_Type, err: abi.Error) {
	if len(type_strs) == 0 {
		return nil, .None
	}
	res, aerr := make([]abi.Abi_Type, len(type_strs), allocator)
	if aerr != nil {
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

@(private)
ew_destroy_types :: proc(ts: []abi.Abi_Type, allocator: runtime.Allocator) {
	for &t in ts {
		abi.type_destroy(&t, allocator)
	}
	delete(ts, allocator)
}

@(private, require_results)
ew_ref_encode :: proc(
	selector: [4]u8,
	type_strs: []string,
	values: []abi.Abi_Value,
) -> ([]u8, abi.Error) {
	ts, terr := ew_parse_types(type_strs, context.allocator)
	if terr != .None {
		return nil, terr
	}
	out, err := abi.encode_call_selector(selector, ts, values, context.allocator)
	ew_destroy_types(ts, context.allocator)
	return out, err
}

@(private, require_results)
ew_ref_decode :: proc(type_strs: []string, data: []u8) -> ([]abi.Abi_Value, abi.Error) {
	ts, terr := ew_parse_types(type_strs, context.allocator)
	if terr != .None {
		return nil, terr
	}
	vals, err := abi.decode_params(ts, data, context.allocator)
	ew_destroy_types(ts, context.allocator)
	return vals, err
}

@(private)
ew_expect_bytes :: proc(t: ^testing.T, got: []u8, got_err: Error, want: []u8, want_err: abi.Error) {
	if want_err != .None {
		testing.expect_value(t, got_err, .Abi_Error)
		return
	}
	testing.expect_value(t, got_err, Error.None)
	testing.expect_value(t, len(got), len(want))
	for i in 0 ..< min(len(got), len(want)) {
		testing.expect_value(t, got[i], want[i])
	}
}

@(private)
ew_check_address :: proc(t: ^testing.T, data: []u8, decoders: []proc([]u8, runtime.Allocator) -> (types.Address, Error)) {
	old, old_err := ew_ref_decode([]string{"address"}, data)
	for dec in decoders {
		got, gerr := dec(data, context.allocator)
		if old_err != .None {
			testing.expect_value(t, gerr, .Invalid_Response)
			continue
		}
		testing.expect_value(t, gerr, Error.None)
		if gerr == .None {
			testing.expect_value(t, got, old[0].(abi.Val_Address).value)
		}
	}
	if old_err == .None {
		abi.values_destroy(old, context.allocator)
	}
}

@(private)
ew_check_string :: proc(t: ^testing.T, data: []u8, decoders: []proc([]u8, runtime.Allocator) -> (string, Error)) {
	old, old_err := ew_ref_decode([]string{"string"}, data)
	for dec in decoders {
		got, gerr := dec(data, context.allocator)
		if old_err != .None {
			testing.expect_value(t, gerr, .Invalid_Response)
			continue
		}
		testing.expect_value(t, gerr, Error.None)
		if gerr == .None {
			testing.expect_value(t, got, old[0].(abi.Val_String).value)
			if len(got) > 0 {
				delete(got, context.allocator)
			}
		}
	}
	if old_err == .None {
		abi.values_destroy(old, context.allocator)
	}
}

@(private)
ew_check_bytes :: proc(t: ^testing.T, data: []u8, decoders: []proc([]u8, runtime.Allocator) -> ([]u8, Error)) {
	old, old_err := ew_ref_decode([]string{"bytes"}, data)
	for dec in decoders {
		got, gerr := dec(data, context.allocator)
		if old_err != .None {
			testing.expect_value(t, gerr, .Invalid_Response)
			continue
		}
		testing.expect_value(t, gerr, Error.None)
		if gerr == .None {
			want := old[0].(abi.Val_Bytes).data
			testing.expect_value(t, len(got), len(want))
			for i in 0 ..< min(len(got), len(want)) {
				testing.expect_value(t, got[i], want[i])
			}
			if len(got) > 0 {
				delete(got, context.allocator)
			}
		}
	}
	if old_err == .None {
		abi.values_destroy(old, context.allocator)
	}
}

@(test)
test_r2_ens_fixed_builders_differential :: proc(t: ^testing.T) {
	node := ew_hash(0x10)
	buf: [512]u8
	fixed_tests := [?]struct {
		selector: [4]u8,
		buf: proc(types.Hash, []u8) -> ([]u8, Error),
		alloc: proc(types.Hash, runtime.Allocator) -> ([]u8, Error),
	}{
		{[4]u8{0x01, 0x78, 0xb8, 0xbf}, resolver_calldata_buf, resolver_calldata},
		{[4]u8{0x3b, 0x3b, 0x57, 0xde}, addr_calldata_buf, addr_calldata},
		{[4]u8{0xbc, 0x1c, 0x58, 0xd1}, contenthash_calldata_buf, contenthash_calldata},
		{[4]u8{0x69, 0x1f, 0x34, 0x31}, name_calldata_buf, name_calldata},
	}
	hash_vals := [1]abi.Abi_Value{abi.Val_Fixed_Bytes{data = node, len = 32}}
	for c in fixed_tests {
		ref, rerr := ew_ref_encode(c.selector, []string{"bytes32"}, hash_vals[:])
		testing.expect_value(t, rerr, abi.Error.None)
		if rerr == .None {
			got, gerr := c.buf(node, buf[:])
			ew_expect_bytes(t, got, gerr, ref, rerr)
			owned, oerr := c.alloc(node, context.allocator)
			ew_expect_bytes(t, owned, oerr, ref, rerr)
			if oerr == .None {
				delete(owned, context.allocator)
			}
			delete(ref, context.allocator)
		}
	}

	multi_ref, mr := ew_ref_encode(
		[4]u8{0xf1, 0xcb, 0x7e, 0x06},
		[]string{"bytes32", "uint256"},
		[]abi.Abi_Value{abi.Val_Fixed_Bytes{data = node, len = 32}, abi.Val_Uint{value = types.u256_from_u64(60)}},
	)
	testing.expect_value(t, mr, abi.Error.None)
	if mr == .None {
		got, gerr := addr_multichain_calldata_buf(node, 60, buf[:])
		ew_expect_bytes(t, got, gerr, multi_ref, mr)
		owned, oerr := addr_multichain_calldata(node, 60, context.allocator)
		ew_expect_bytes(t, owned, oerr, multi_ref, mr)
		if oerr == .None {
			delete(owned, context.allocator)
		}
		delete(multi_ref, context.allocator)
	}
}

@(test)
test_r2_ens_dynamic_builders_differential :: proc(t: ^testing.T) {
	node := ew_hash(0x10)
	buf: [512]u8
	for key in ([?]string{"", "com.twitter", "a-string-longer-than-thirty-two-bytes-!!"}) {
		text_ref, tr := ew_ref_encode(
			[4]u8{0x59, 0xd1, 0xd4, 0x3c},
			[]string{"bytes32", "string"},
			[]abi.Abi_Value{abi.Val_Fixed_Bytes{data = node, len = 32}, abi.Val_String{value = key}},
		)
		testing.expect_value(t, tr, abi.Error.None)
		if tr == .None {
			got, gerr := text_calldata_buf(node, key, buf[:])
			ew_expect_bytes(t, got, gerr, text_ref, tr)
			owned, oerr := text_calldata(node, key, context.allocator)
			ew_expect_bytes(t, owned, oerr, text_ref, tr)
			if oerr == .None {
				delete(owned, context.allocator)
			}
			delete(text_ref, context.allocator)
		}
	}

	dns := []u8{7, 'v', 'i', 't', 'a', 'l', 'i', 'k', 3, 'e', 't', 'h', 0}
	inner := []u8{1, 2, 3, 4, 5}
	resolve_ref, rr := ew_ref_encode(
		[4]u8{0x90, 0x61, 0xb9, 0x23},
		[]string{"bytes", "bytes"},
		[]abi.Abi_Value{abi.Val_Bytes{data = dns}, abi.Val_Bytes{data = inner}},
	)
	testing.expect_value(t, rr, abi.Error.None)
	if rr == .None {
		got, gerr := resolve_calldata_buf(dns, inner, buf[:])
		ew_expect_bytes(t, got, gerr, resolve_ref, rr)
		owned, oerr := resolve_calldata(dns, inner, context.allocator)
		ew_expect_bytes(t, owned, oerr, resolve_ref, rr)
		if oerr == .None {
			delete(owned, context.allocator)
		}
		delete(resolve_ref, context.allocator)
	}

	legacy_ref, lr := ew_ref_encode(
		[4]u8{0xec, 0x11, 0xc8, 0x23},
		[]string{"bytes"},
		[]abi.Abi_Value{abi.Val_Bytes{data = dns}},
	)
	testing.expect_value(t, lr, abi.Error.None)
	if lr == .None {
		got, gerr := reverse_calldata_buf(dns, buf[:])
		ew_expect_bytes(t, got, gerr, legacy_ref, lr)
		owned, oerr := reverse_calldata(dns, context.allocator)
		ew_expect_bytes(t, owned, oerr, legacy_ref, lr)
		if oerr == .None {
			delete(owned, context.allocator)
		}
		delete(legacy_ref, context.allocator)
	}
	coin_ref, cr := ew_ref_encode(
		[4]u8{0x5d, 0x78, 0xa2, 0x17},
		[]string{"bytes", "uint256"},
		[]abi.Abi_Value{abi.Val_Bytes{data = dns}, abi.Val_Uint{value = types.u256_from_u64(60)}},
	)
	testing.expect_value(t, cr, abi.Error.None)
	if cr == .None {
		got, gerr := reverse_coin_calldata_buf(dns, 60, buf[:])
		ew_expect_bytes(t, got, gerr, coin_ref, cr)
		owned, oerr := reverse_coin_calldata(dns, 60, context.allocator)
		ew_expect_bytes(t, owned, oerr, coin_ref, cr)
		if oerr == .None {
			delete(owned, context.allocator)
		}
		delete(coin_ref, context.allocator)
	}

	// Short _buf fails with Abi_Error and leaves dst untouched.
	short: [16]u8
	for i in 0 ..< len(short) {
		short[i] = 0xA5
	}
	_, serr := resolver_calldata_buf(node, short[:])
	testing.expect_value(t, serr, .Abi_Error)
	for b in short {
		testing.expect_value(t, b, u8(0xA5))
	}
}

@(test)
test_r2_ens_value_decoders_differential :: proc(t: ^testing.T) {
	addr := ew_addr(0x30)
	addr_data, aerr := abi.encode_params(
		[]abi.Abi_Type{abi.Type_Address{}}[:],
		[]abi.Abi_Value{abi.Val_Address{value = addr}}[:],
		context.allocator,
	)
	testing.expect_value(t, aerr, abi.Error.None)
	if aerr == .None {
		ew_check_address(t, addr_data, []proc([]u8, runtime.Allocator) -> (types.Address, Error){
			decode_resolver_result, decode_addr_result,
		})
		rng: u64 = 0x101
		for _ in 0 ..< 24 {
			mut := ew_mutate(addr_data, &rng)
			ew_check_address(t, mut, []proc([]u8, runtime.Allocator) -> (types.Address, Error){
				decode_resolver_result, decode_addr_result,
			})
			delete(mut)
			rng = ew_next(&rng)
		}
		delete(addr_data, context.allocator)
	}

	str_data, serr := abi.encode_params(
		[]abi.Abi_Type{abi.Type_String{}}[:],
		[]abi.Abi_Value{abi.Val_String{value = "hello"}}[:],
		context.allocator,
	)
	testing.expect_value(t, serr, abi.Error.None)
	if serr == .None {
		ew_check_string(t, str_data, []proc([]u8, runtime.Allocator) -> (string, Error){
			decode_text_result, decode_name_result,
		})
		rng: u64 = 0x102
		for _ in 0 ..< 20 {
			mut := ew_mutate(str_data, &rng)
			ew_check_string(t, mut, []proc([]u8, runtime.Allocator) -> (string, Error){
				decode_text_result, decode_name_result,
			})
			delete(mut)
			rng = ew_next(&rng)
		}
		delete(str_data, context.allocator)
	}

	bytes_payload := []u8{0xde, 0xad, 0xbe, 0xef}
	bytes_data, berr := abi.encode_params(
		[]abi.Abi_Type{abi.Type_Bytes{}}[:],
		[]abi.Abi_Value{abi.Val_Bytes{data = bytes_payload}}[:],
		context.allocator,
	)
	testing.expect_value(t, berr, abi.Error.None)
	if berr == .None {
		ew_check_bytes(t, bytes_data, []proc([]u8, runtime.Allocator) -> ([]u8, Error){
			decode_addr_multichain_result, decode_contenthash_result,
		})
		rng: u64 = 0x103
		for _ in 0 ..< 20 {
			mut := ew_mutate(bytes_data, &rng)
			ew_check_bytes(t, mut, []proc([]u8, runtime.Allocator) -> ([]u8, Error){
				decode_addr_multichain_result, decode_contenthash_result,
			})
			delete(mut)
			rng = ew_next(&rng)
		}
		delete(bytes_data, context.allocator)
	}
}

@(test)
test_r2_ens_resolve_decoders_differential :: proc(t: ^testing.T) {
	addr := ew_addr(0x30)
	bytes_payload := []u8{0xde, 0xad, 0xbe, 0xef}
	// resolve(bytes,address) result.
	resolver := ew_addr(0x40)
	res_types, _ := ew_parse_types([]string{"bytes", "address"}, context.allocator)
	res_ref, rerr := abi.encode_params(
		res_types,
		[]abi.Abi_Value{abi.Val_Bytes{data = bytes_payload}, abi.Val_Address{value = resolver}},
		context.allocator,
	)
	ew_destroy_types(res_types, context.allocator)
	testing.expect_value(t, rerr, abi.Error.None)
	if rerr == .None {
		ew_check_resolve(t, res_ref)
		rng: u64 = 0x104
		for _ in 0 ..< 20 {
			mut := ew_mutate(res_ref, &rng)
			ew_check_resolve(t, mut)
			delete(mut)
			rng = ew_next(&rng)
		}
		delete(res_ref, context.allocator)
	}

	rev_types, _ := ew_parse_types([]string{"string", "address", "address", "address"}, context.allocator)
	rev_ref, rerr2 := abi.encode_params(
		rev_types,
		[]abi.Abi_Value{
			abi.Val_String{value = "vitalik.eth"},
			abi.Val_Address{value = addr},
			abi.Val_Address{value = resolver},
			abi.Val_Address{value = ew_addr(0x50)},
		},
		context.allocator,
	)
	ew_destroy_types(rev_types, context.allocator)
	testing.expect_value(t, rerr2, abi.Error.None)
	if rerr2 == .None {
		ew_check_reverse(t, rev_ref)
		delete(rev_ref, context.allocator)
	}
	coin_types, _ := ew_parse_types([]string{"string", "address", "address"}, context.allocator)
	coin_ref, rerr3 := abi.encode_params(
		coin_types,
		[]abi.Abi_Value{
			abi.Val_String{value = "vitalik.eth"},
			abi.Val_Address{value = resolver},
			abi.Val_Address{value = addr},
		},
		context.allocator,
	)
	ew_destroy_types(coin_types, context.allocator)
	testing.expect_value(t, rerr3, abi.Error.None)
	if rerr3 == .None {
		ew_check_reverse_coin(t, coin_ref)
		delete(coin_ref, context.allocator)
	}
}

@(private)
ew_check_resolve :: proc(t: ^testing.T, data: []u8) {
	old, old_err := ew_ref_decode([]string{"bytes", "address"}, data)
	got, gerr := decode_resolve_result(data, context.allocator)
	if old_err != .None {
		testing.expect_value(t, gerr, .Invalid_Response)
		return
	}
	testing.expect_value(t, gerr, Error.None)
	if gerr == .None {
		testing.expect_value(t, got.resolver, old[1].(abi.Val_Address).value)
		want := old[0].(abi.Val_Bytes).data
		testing.expect_value(t, len(got.result), len(want))
		for i in 0 ..< len(want) {
			testing.expect_value(t, got.result[i], want[i])
		}
		if len(got.result) > 0 {
			delete(got.result, context.allocator)
		}
	}
	abi.values_destroy(old, context.allocator)
}

@(private)
ew_check_reverse :: proc(t: ^testing.T, data: []u8) {
	old, old_err := ew_ref_decode([]string{"string", "address", "address", "address"}, data)
	got, gerr := decode_reverse_result(data, context.allocator)
	if old_err != .None {
		testing.expect_value(t, gerr, .Invalid_Response)
		return
	}
	testing.expect_value(t, gerr, Error.None)
	if gerr == .None {
		testing.expect_value(t, got.name, old[0].(abi.Val_String).value)
		if len(got.name) > 0 {
			delete(got.name, context.allocator)
		}
		testing.expect_value(t, got.address, old[1].(abi.Val_Address).value)
		testing.expect_value(t, got.reverse_resolver, old[2].(abi.Val_Address).value)
		testing.expect_value(t, got.resolver, old[3].(abi.Val_Address).value)
	}
	abi.values_destroy(old, context.allocator)
}

@(private)
ew_check_reverse_coin :: proc(t: ^testing.T, data: []u8) {
	old, old_err := ew_ref_decode([]string{"string", "address", "address"}, data)
	got, gerr := decode_reverse_coin_result(data, context.allocator)
	if old_err != .None {
		testing.expect_value(t, gerr, .Invalid_Response)
		return
	}
	testing.expect_value(t, gerr, Error.None)
	if gerr == .None {
		testing.expect_value(t, got.primary, old[0].(abi.Val_String).value)
		if len(got.primary) > 0 {
			delete(got.primary, context.allocator)
		}
		testing.expect_value(t, got.resolver, old[1].(abi.Val_Address).value)
		testing.expect_value(t, got.reverse_resolver, old[2].(abi.Val_Address).value)
	}
	abi.values_destroy(old, context.allocator)
}
