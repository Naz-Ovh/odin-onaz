package client

import "base:runtime"
import "core:mem"
import "core:testing"
import abi "onaz:chain/evm/abi"
import types "onaz:chain/evm/types"

// ERC-20 word codec tests: every calldata builder and every single-result
// decoder must match the Abi_Value path byte-for-byte and error-for-error.

@(private)
e20w_addr :: proc(b: u8) -> types.Address {
	a: types.Address
	for i in 0 ..< len(a) {
		a[i] = b + u8(i)
	}
	return a
}

@(private)
e20w_expect_abi_error :: proc(t: ^testing.T, err: Error, want: abi.Error) {
	ae, ok := err.(abi.Error)
	testing.expect(t, ok)
	if ok {
		testing.expect_value(t, ae, want)
	}
}

@(private)
e20w_expect_same :: proc(t: ^testing.T, got, want: []u8) {
	testing.expect_value(t, len(got), len(want))
	for i in 0 ..< min(len(got), len(want)) {
		testing.expect_value(t, got[i], want[i])
	}
}

@(private)
e20w_expect_buf :: proc(
	t: ^testing.T,
	got: []u8,
	got_err: Error,
	want: []u8,
	dst: []u8,
) {
	testing.expect(t, got_err == nil)
	if got_err != nil {
		return
	}
	e20w_expect_same(t, got, want)
	for i in len(got) ..< len(dst) {
		testing.expect_value(t, dst[i], u8(0xA5))
	}
}

@(private)
e20w_fill_sentinel :: proc(dst: []u8) {
	for &b in dst {
		b = 0xA5
	}
}

@(private)
e20w_next :: proc(rng: ^u64) -> u64 {
	x := rng^
	x ~= x << 13
	x ~= x >> 7
	x ~= x << 17
	rng^ = x
	return x
}

@(private)
e20w_mutate_copy :: proc(src: []u8, rng: ^u64) -> []u8 {
	if len(src) == 0 {
		return make([]u8, 0)
	}
	r := rng^
	switch r % 4 {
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
	}
	out := make([]u8, len(src) + 1)
	copy(out, src)
	out[len(src)] = 0x01
	return out
}

@(test)
test_erc20_noarg_calldata_buf_differential :: proc(t: ^testing.T) {
	noarg_cases := [?]struct {
		sel:   [4]u8,
		buf:   proc(dst: []u8) -> ([]u8, Error),
		alloc: proc(allocator: runtime.Allocator) -> ([]u8, Error),
	}{
		{[4]u8{0x06, 0xfd, 0xde, 0x03}, erc20_name_calldata_buf, erc20_name_calldata},
		{[4]u8{0x95, 0xd8, 0x9b, 0x41}, erc20_symbol_calldata_buf, erc20_symbol_calldata},
		{[4]u8{0x31, 0x3c, 0xe5, 0x67}, erc20_decimals_calldata_buf, erc20_decimals_calldata},
		{[4]u8{0x18, 0x16, 0x0d, 0xdd}, erc20_total_supply_calldata_buf, erc20_total_supply_calldata},
	}
	for c in noarg_cases {
		want, werr := abi.encode_call_selector(c.sel, nil, nil, context.allocator)
		testing.expect_value(t, werr, abi.Error.None)
		if werr != .None {
			continue
		}
		dst: [16]u8
		e20w_fill_sentinel(dst[:])
		got, gerr := c.buf(dst[:])
		e20w_expect_buf(t, got, gerr, want, dst[:])
		allocated, aerr := c.alloc(context.allocator)
		testing.expect(t, aerr == nil)
		if aerr == nil {
			e20w_expect_same(t, allocated, want)
			delete(allocated, context.allocator)
		}
		delete(want, context.allocator)
	}
}

@(test)
test_erc20_balance_allowance_calldata_buf_differential :: proc(t: ^testing.T) {
	owner := e20w_addr(0x10)
	spender := e20w_addr(0x20)

	balance_types := [1]abi.Abi_Type{abi.Type_Address{}}
	balance_vals := [1]abi.Abi_Value{abi.Val_Address{value = owner}}
	balance_ref, berr := abi.encode_call_selector(
		[4]u8{0x70, 0xa0, 0x82, 0x31},
		balance_types[:],
		balance_vals[:],
		context.allocator,
	)
	testing.expect_value(t, berr, abi.Error.None)
	if berr == .None {
		dst: [64]u8
		e20w_fill_sentinel(dst[:])
		got, gerr := erc20_balance_of_calldata_buf(owner, dst[:])
		e20w_expect_buf(t, got, gerr, balance_ref, dst[:])
		allocated, aerr := erc20_balance_of_calldata(owner, context.allocator)
		testing.expect(t, aerr == nil)
		if aerr == nil {
			e20w_expect_same(t, allocated, balance_ref)
			delete(allocated, context.allocator)
		}
		delete(balance_ref, context.allocator)
	}

	allow_types := [2]abi.Abi_Type{abi.Type_Address{}, abi.Type_Address{}}
	allow_vals := [2]abi.Abi_Value{abi.Val_Address{value = owner}, abi.Val_Address{value = spender}}
	allow_ref, aerr := abi.encode_call_selector(
		[4]u8{0xdd, 0x62, 0xed, 0x3e},
		allow_types[:],
		allow_vals[:],
		context.allocator,
	)
	testing.expect_value(t, aerr, abi.Error.None)
	if aerr == .None {
		dst: [80]u8
		e20w_fill_sentinel(dst[:])
		got, gerr := erc20_allowance_calldata_buf(owner, spender, dst[:])
		e20w_expect_buf(t, got, gerr, allow_ref, dst[:])
		allocated, oerr := erc20_allowance_calldata(owner, spender, context.allocator)
		testing.expect(t, oerr == nil)
		if oerr == nil {
			e20w_expect_same(t, allocated, allow_ref)
			delete(allocated, context.allocator)
		}
		delete(allow_ref, context.allocator)
	}
}

@(test)
test_erc20_transfer_approve_calldata_buf_differential :: proc(t: ^testing.T) {
	spender := e20w_addr(0x20)
	to := e20w_addr(0x30)
	amount := types.u256_from_u64(0x1234_5678)
	types_arr := [2]abi.Abi_Type{abi.Type_Address{}, abi.Type_Uint{bits = 256}}

	transfer_ref, terr := abi.encode_call_selector(
		[4]u8{0xa9, 0x05, 0x9c, 0xbb},
		types_arr[:],
		[]abi.Abi_Value{abi.Val_Address{value = to}, abi.Val_Uint{value = amount}}[:],
		context.allocator,
	)
	testing.expect_value(t, terr, abi.Error.None)
	if terr == .None {
		dst: [80]u8
		e20w_fill_sentinel(dst[:])
		got, gerr := erc20_transfer_calldata_buf(to, amount, dst[:])
		e20w_expect_buf(t, got, gerr, transfer_ref, dst[:])
		allocated, oerr := erc20_transfer_calldata(to, amount, context.allocator)
		testing.expect(t, oerr == nil)
		if oerr == nil {
			e20w_expect_same(t, allocated, transfer_ref)
			delete(allocated, context.allocator)
		}
		short_dst: [ERC20_TRANSFER_CALLDATA_BYTES - 1]u8
		e20w_fill_sentinel(short_dst[:])
		_, serr := erc20_transfer_calldata_buf(to, amount, short_dst[:])
		e20w_expect_abi_error(t, serr, .Buffer_Too_Small)
		for b in short_dst {
			testing.expect_value(t, b, u8(0xA5))
		}
		delete(transfer_ref, context.allocator)
	}

	approve_vals := [2]abi.Abi_Value{abi.Val_Address{value = spender}, abi.Val_Uint{value = amount}}
	approve_ref, aerr := abi.encode_call_selector(
		[4]u8{0x09, 0x5e, 0xa7, 0xb3},
		types_arr[:],
		approve_vals[:],
		context.allocator,
	)
	testing.expect_value(t, aerr, abi.Error.None)
	if aerr == .None {
		dst: [80]u8
		e20w_fill_sentinel(dst[:])
		got, gerr := erc20_approve_calldata_buf(spender, amount, dst[:])
		e20w_expect_buf(t, got, gerr, approve_ref, dst[:])
		allocated, oerr := erc20_approve_calldata(spender, amount, context.allocator)
		testing.expect(t, oerr == nil)
		if oerr == nil {
			e20w_expect_same(t, allocated, approve_ref)
			delete(allocated, context.allocator)
		}
		delete(approve_ref, context.allocator)
	}
}

@(test)
test_erc20_transfer_from_calldata_buf_differential :: proc(t: ^testing.T) {
	from := e20w_addr(0x10)
	to := e20w_addr(0x30)
	amount := types.u256_from_u64(0x1234_5678)
	types_arr := [3]abi.Abi_Type{abi.Type_Address{}, abi.Type_Address{}, abi.Type_Uint{bits = 256}}
	vals := [3]abi.Abi_Value{
		abi.Val_Address{value = from},
		abi.Val_Address{value = to},
		abi.Val_Uint{value = amount},
	}
	ref, ferr := abi.encode_call_selector(
		[4]u8{0x23, 0xb8, 0x72, 0xdd},
		types_arr[:],
		vals[:],
		context.allocator,
	)
	testing.expect_value(t, ferr, abi.Error.None)
	if ferr != .None {
		return
	}
	defer delete(ref, context.allocator)
	dst: [112]u8
	e20w_fill_sentinel(dst[:])
	got, gerr := erc20_transfer_from_calldata_buf(from, to, amount, dst[:])
	e20w_expect_buf(t, got, gerr, ref, dst[:])
	allocated, oerr := erc20_transfer_from_calldata(from, to, amount, context.allocator)
	testing.expect(t, oerr == nil)
	if oerr == nil {
		e20w_expect_same(t, allocated, ref)
		delete(allocated, context.allocator)
	}
}

@(private)
e20w_check_u256_decode :: proc(t: ^testing.T, data: []u8) {
	uint_types := [1]abi.Abi_Type{abi.Type_Uint{bits = 256}}
	old, old_err := abi.decode_params(uint_types[:], data, context.allocator)
	v, derr := decode_single_u256(data, context.allocator)
	if old_err != .None {
		e20w_expect_abi_error(t, derr, old_err)
		return
	}
	defer abi.values_destroy(old, context.allocator)
	testing.expect(t, derr == nil)
	ov, ok := old[0].(abi.Val_Uint)
	testing.expect(t, ok)
	if ok {
		testing.expect(t, types.u256_eq(v, ov.value))
	}
}

@(test)
test_erc20_u256_decode_differential :: proc(t: ^testing.T) {
	uint_types := [1]abi.Abi_Type{abi.Type_Uint{bits = 256}}
	vals := [1]abi.Abi_Value{abi.Val_Uint{value = types.u256_from_u64(42)}}
	data, uerr := abi.encode_params(uint_types[:], vals[:], context.allocator)
	testing.expect_value(t, uerr, abi.Error.None)
	if uerr != .None {
		return
	}
	defer delete(data, context.allocator)
	e20w_check_u256_decode(t, data)
	rng: u64 = 0x1234_5678
	for _ in 0 ..< 40 {
		mut := e20w_mutate_copy(data, &rng)
		defer delete(mut)
		e20w_check_u256_decode(t, mut)
		rng = e20w_next(&rng)
	}
}

@(private)
e20w_check_address_decode :: proc(t: ^testing.T, data: []u8) {
	addr_types := [1]abi.Abi_Type{abi.Type_Address{}}
	old, old_err := abi.decode_params(addr_types[:], data, context.allocator)
	v, derr := decode_single_address(data, context.allocator)
	if old_err != .None {
		e20w_expect_abi_error(t, derr, old_err)
		return
	}
	defer abi.values_destroy(old, context.allocator)
	ov, ok := old[0].(abi.Val_Address)
	testing.expect(t, derr == nil && ok && v == ov.value)
}

@(test)
test_erc20_address_decode_differential :: proc(t: ^testing.T) {
	addr_types := [1]abi.Abi_Type{abi.Type_Address{}}
	vals := [1]abi.Abi_Value{abi.Val_Address{value = e20w_addr(0x44)}}
	data, aerr := abi.encode_params(addr_types[:], vals[:], context.allocator)
	testing.expect_value(t, aerr, abi.Error.None)
	if aerr != .None {
		return
	}
	defer delete(data, context.allocator)
	e20w_check_address_decode(t, data)
	dirty := make([]u8, len(data))
	defer delete(dirty)
	copy(dirty, data)
	dirty[0] = 0x01
	e20w_check_address_decode(t, dirty)
	rng: u64 = 0xABCD_EF01
	for _ in 0 ..< 32 {
		mut := e20w_mutate_copy(data, &rng)
		defer delete(mut)
		e20w_check_address_decode(t, mut)
		rng = e20w_next(&rng)
	}
}

@(private)
e20w_check_string_decode :: proc(t: ^testing.T, data: []u8) {
	str_types := [1]abi.Abi_Type{abi.Type_String{}}
	old, old_err := abi.decode_params(str_types[:], data, context.allocator)
	v, derr := decode_single_string(data, context.allocator)
	if old_err != .None {
		e20w_expect_abi_error(t, derr, old_err)
		return
	}
	defer abi.values_destroy(old, context.allocator)
	ov, ok := old[0].(abi.Val_String)
	testing.expect(t, derr == nil && ok && v == ov.value)
	if len(v) > 0 {
		delete(v, context.allocator)
	}
}

@(test)
test_erc20_string_decode_differential :: proc(t: ^testing.T) {
	str_types := [1]abi.Abi_Type{abi.Type_String{}}
	for s in ([?]string{"", "DAI", "Dai Stablecoin", "01234567890123456789012345678901"}) {
		svals := [1]abi.Abi_Value{abi.Val_String{value = s}}
		data, serr := abi.encode_params(str_types[:], svals[:], context.allocator)
		testing.expect_value(t, serr, abi.Error.None)
		if serr != .None {
			continue
		}
		e20w_check_string_decode(t, data)
		rng: u64 = 0x5566_7788
		for _ in 0 ..< 24 {
			mut := e20w_mutate_copy(data, &rng)
			defer delete(mut)
			e20w_check_string_decode(t, mut)
			rng = e20w_next(&rng)
		}
		delete(data, context.allocator)
	}
}

@(test)
test_erc20_word_path_zero_allocation :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	old_allocator := context.allocator
	context.allocator = mem.tracking_allocator(&track)

	to := e20w_addr(0x77)
	amount := types.u256_from_u64(1_000_000)
	buf: [ERC20_TRANSFER_CALLDATA_BYTES]u8
	out, cerr := erc20_transfer_calldata_buf(to, amount, buf[:])
	testing.expect(t, cerr == nil && len(out) == ERC20_TRANSFER_CALLDATA_BYTES)

	word: [32]u8
	value_bytes := types.u256_to_be_bytes(amount)
	copy(word[:], value_bytes[:])
	got, verr := decode_single_u256(word[:], context.allocator)
	testing.expect(t, verr == nil && types.u256_eq(got, amount))

	addr_word: [32]u8
	addr := to
	copy(addr_word[12:], addr[:])
	got_addr, aerr := decode_single_address(addr_word[:], context.allocator)
	testing.expect(t, aerr == nil && got_addr == addr)

	// String result decoding keeps the owned contract with one allocation.
	string_data: [96]u8
	string_data[31] = 32
	string_data[63] = 3
	string_data[64] = 'D'
	string_data[65] = 'A'
	string_data[66] = 'I'
	s, serr := decode_single_string(string_data[:], context.allocator)
	testing.expect(t, serr == nil && s == "DAI")
	if len(s) > 0 {
		delete(s, context.allocator)
	}

	context.allocator = old_allocator
	testing.expect_value(t, track.current_memory_allocated, i64(0))
	testing.expect_value(t, len(track.allocation_map), 0)
	mem.tracking_allocator_destroy(&track)
}
