package client

import "core:fmt"
import "core:mem"
import "core:testing"
import "core:time"
import abi "onaz:chain/evm/abi"
import types "onaz:chain/evm/types"

@(private)
EA_ADDR_A_HEX :: "f39fd6e51aad88f6f4ce6ab8827279cfffb92266"
@(private)
EA_ADDR_B_HEX :: "70997970c51812dc3a010c7d01b50e0d17dc79c8"
@(private)
EA_ZERO12 :: "000000000000000000000000"
@(private)
EA_PAD28 :: "00000000000000000000000000000000000000000000000000000000"
@(private)
EA_WORD_0 :: "0000000000000000000000000000000000000000000000000000000000000000"
@(private)
EA_WORD_1 :: "0000000000000000000000000000000000000000000000000000000000000001"
@(private)
EA_WORD_42 :: "000000000000000000000000000000000000000000000000000000000000002a"
@(private)
EA_WORD_4 :: "0000000000000000000000000000000000000000000000000000000000000004"
@(private)
EA_WORD_128 :: "0000000000000000000000000000000000000000000000000000000000000080"

@(private, require_results)
ea_addr :: proc(hex: string) -> types.Address {
	a, err := types.address_from_hex(hex)
	assert(err == .None)
	return a
}

@(private, require_results)
ea_hex :: proc(data: []u8, buf: []u8) -> string {
	n, err := types.hex_encode_buf(data, buf)
	assert(err == .None)
	return string(buf[:n])
}

@(private)
ea_expect_abi_error :: proc(t: ^testing.T, err: Error, want: abi.Error) {
	testing.expect(t, err != nil)
	if err == nil {
		return
	}
	got, ok := err.(abi.Error)
	testing.expect(t, ok)
	if ok {
		testing.expect_value(t, got, want)
	}
}

@(private)
ea_expect_client_error :: proc(t: ^testing.T, err: Error, want: Client_Error) {
	testing.expect(t, err != nil)
	if err == nil {
		return
	}
	got, ok := err.(Client_Error)
	testing.expect(t, ok)
	if ok {
		testing.expect_value(t, got, want)
	}
}

@(test)
test_erc721_approval_calldata_wire_vectors_and_abi_parity :: proc(t: ^testing.T) {
	a := ea_addr(EA_ADDR_A_HEX)
	b := ea_addr(EA_ADDR_B_HEX)
	token_id := types.u256_from_u64(42)

	hex_buf: [512]u8
	dst: [320]u8
	ref_buf: [320]u8

	approve, aerr := erc721_approve_calldata_buf(b, token_id, dst[:])
	testing.expect(t, aerr == nil)
	testing.expect_value(t, len(approve), ERC721_APPROVE_CALLDATA_BYTES)
	testing.expect_value(t, ea_hex(approve, hex_buf[:]),
		"095ea7b3" + EA_ZERO12 + EA_ADDR_B_HEX + EA_WORD_42)
	approve_types := [2]abi.Abi_Type{abi.Type_Address{}, abi.Type_Uint{bits = 256}}
	approve_vals := [2]abi.Abi_Value{
		abi.Abi_Value(abi.Val_Address{value = b}),
		abi.Abi_Value(abi.Val_Uint{value = token_id}),
	}
	approve_ref, aref := abi.encode_call_buf(
		"approve(address,uint256)", approve_types[:], approve_vals[:], ref_buf[:],
	)
	testing.expect_value(t, aref, abi.Error.None)
	testing.expect_value(t, string(approve), string(approve_ref))

	get_approved, gerr := erc721_get_approved_calldata_buf(token_id, dst[:])
	testing.expect(t, gerr == nil)
	testing.expect_value(t, len(get_approved), ERC721_GET_APPROVED_CALLDATA_BYTES)
	testing.expect_value(t, ea_hex(get_approved, hex_buf[:]), "081812fc" + EA_WORD_42)
	get_types := [1]abi.Abi_Type{abi.Type_Uint{bits = 256}}
	get_vals := [1]abi.Abi_Value{abi.Abi_Value(abi.Val_Uint{value = token_id})}
	get_ref, gref := abi.encode_call_buf(
		"getApproved(uint256)", get_types[:], get_vals[:], ref_buf[:],
	)
	testing.expect_value(t, gref, abi.Error.None)
	testing.expect_value(t, string(get_approved), string(get_ref))

	set_all, serr := erc721_set_approval_for_all_calldata_buf(b, true, dst[:])
	testing.expect(t, serr == nil)
	testing.expect_value(t, len(set_all), ERC721_SET_APPROVAL_FOR_ALL_CALLDATA_BYTES)
	testing.expect_value(t, ea_hex(set_all, hex_buf[:]),
		"a22cb465" + EA_ZERO12 + EA_ADDR_B_HEX + EA_WORD_1)
	set_false_buf: [68]u8
	set_false, sferr := erc721_set_approval_for_all_calldata_buf(b, false, set_false_buf[:])
	testing.expect(t, sferr == nil)
	testing.expect_value(t, ea_hex(set_false, hex_buf[:]),
		"a22cb465" + EA_ZERO12 + EA_ADDR_B_HEX + EA_WORD_0)
	set_types := [2]abi.Abi_Type{abi.Type_Address{}, abi.Type_Bool{}}
	set_vals := [2]abi.Abi_Value{
		abi.Abi_Value(abi.Val_Address{value = b}),
		abi.Abi_Value(abi.Val_Bool{value = true}),
	}
	set_ref, sref := abi.encode_call_buf(
		"setApprovalForAll(address,bool)", set_types[:], set_vals[:], ref_buf[:],
	)
	testing.expect_value(t, sref, abi.Error.None)
	testing.expect_value(t, string(set_all), string(set_ref))

	is_all, ierr := erc721_is_approved_for_all_calldata_buf(a, b, dst[:])
	testing.expect(t, ierr == nil)
	testing.expect_value(t, len(is_all), ERC721_IS_APPROVED_FOR_ALL_CALLDATA_BYTES)
	testing.expect_value(t, ea_hex(is_all, hex_buf[:]),
		"e985e9c5" + EA_ZERO12 + EA_ADDR_A_HEX + EA_ZERO12 + EA_ADDR_B_HEX)
	is_types := [2]abi.Abi_Type{abi.Type_Address{}, abi.Type_Address{}}
	is_vals := [2]abi.Abi_Value{
		abi.Abi_Value(abi.Val_Address{value = a}),
		abi.Abi_Value(abi.Val_Address{value = b}),
	}
	is_ref, iref := abi.encode_call_buf(
		"isApprovedForAll(address,address)", is_types[:], is_vals[:], ref_buf[:],
	)
	testing.expect_value(t, iref, abi.Error.None)
	testing.expect_value(t, string(is_all), string(is_ref))
}

@(test)
test_erc721_approval_safe_transfer_from_data_vectors :: proc(t: ^testing.T) {
	a := ea_addr(EA_ADDR_A_HEX)
	b := ea_addr(EA_ADDR_B_HEX)
	token_id := types.u256_from_u64(42)
	hex_buf: [512]u8
	dst: [320]u8
	ref_buf: [320]u8

	data := []u8{0xde, 0xad, 0xbe, 0xef}
	required, rerr := erc721_safe_transfer_from_data_required_bytes(data)
	testing.expect(t, rerr == nil && required == 196)
	stf, terr := erc721_safe_transfer_from_data_calldata_buf(a, b, token_id, data, dst[:])
	testing.expect(t, terr == nil)
	testing.expect_value(t, len(stf), 196)
	testing.expect_value(t, ea_hex(stf, hex_buf[:]),
		"b88d4fde" + EA_ZERO12 + EA_ADDR_A_HEX + EA_ZERO12 + EA_ADDR_B_HEX +
		EA_WORD_42 + EA_WORD_128 + EA_WORD_4 + "deadbeef" + EA_PAD28)
	stf_types := [4]abi.Abi_Type{
		abi.Type_Address{},
		abi.Type_Address{},
		abi.Type_Uint{bits = 256},
		abi.Type_Bytes{},
	}
	stf_vals := [4]abi.Abi_Value{
		abi.Abi_Value(abi.Val_Address{value = a}),
		abi.Abi_Value(abi.Val_Address{value = b}),
		abi.Abi_Value(abi.Val_Uint{value = token_id}),
		abi.Abi_Value(abi.Val_Bytes{data = data}),
	}
	stf_ref, stref := abi.encode_call_buf(
		"safeTransferFrom(address,address,uint256,bytes)",
		stf_types[:], stf_vals[:], ref_buf[:],
	)
	testing.expect_value(t, stref, abi.Error.None)
	testing.expect_value(t, string(stf), string(stf_ref))

	// Empty, word-aligned and over-word payload sizes.
	empty_required, eerr := erc721_safe_transfer_from_data_required_bytes(nil)
	testing.expect(t, eerr == nil && empty_required == 164)
	empty_out, eoerr := erc721_safe_transfer_from_data_calldata_buf(a, b, token_id, nil, dst[:])
	testing.expect(t, eoerr == nil && len(empty_out) == 164)
	d32: [32]u8
	for i in 0 ..< len(d32) {
		d32[i] = u8(i + 1)
	}
	d33: [33]u8
	for i in 0 ..< len(d33) {
		d33[i] = u8(0x80 + i)
	}
	for payload in ([2][]u8{d32[:], d33[:]}) {
		need, nerr := erc721_safe_transfer_from_data_required_bytes(payload)
		testing.expect(t, nerr == nil)
		got, gerr2 := erc721_safe_transfer_from_data_calldata_buf(
			a, b, token_id, payload, dst[:],
		)
		testing.expect(t, gerr2 == nil && need == len(got))
		vals := stf_vals
		vals[3] = abi.Abi_Value(abi.Val_Bytes{data = payload})
		want, werr := abi.encode_call_buf(
			"safeTransferFrom(address,address,uint256,bytes)",
			stf_types[:], vals[:], ref_buf[:],
		)
		testing.expect_value(t, werr, abi.Error.None)
		testing.expect_value(t, string(got), string(want))
	}
}

@(test)
test_erc721_approval_calldata_bounds_overflow_and_alias :: proc(t: ^testing.T) {
	a := ea_addr(EA_ADDR_A_HEX)
	b := ea_addr(EA_ADDR_B_HEX)
	token_id := types.u256_from_u64(42)
	data := []u8{1, 2, 3, 4}
	sentinel: [320]u8
	for i in 0 ..< len(sentinel) {
		sentinel[i] = 0xa5
	}
	expect_untouched :: proc(t: ^testing.T, buf: []u8) {
		for bv in buf {
			testing.expect_value(t, bv, u8(0xa5))
		}
	}

	short_approve, aerr := erc721_approve_calldata_buf(
		b, token_id, sentinel[:ERC721_APPROVE_CALLDATA_BYTES - 1],
	)
	testing.expect(t, short_approve == nil)
	ea_expect_abi_error(t, aerr, .Buffer_Too_Small)
	expect_untouched(t, sentinel[:])
	short_get, gerr := erc721_get_approved_calldata_buf(
		token_id, sentinel[:ERC721_GET_APPROVED_CALLDATA_BYTES - 1],
	)
	testing.expect(t, short_get == nil)
	ea_expect_abi_error(t, gerr, .Buffer_Too_Small)
	expect_untouched(t, sentinel[:])
	short_set, serr := erc721_set_approval_for_all_calldata_buf(
		b, true, sentinel[:ERC721_SET_APPROVAL_FOR_ALL_CALLDATA_BYTES - 1],
	)
	testing.expect(t, short_set == nil)
	ea_expect_abi_error(t, serr, .Buffer_Too_Small)
	expect_untouched(t, sentinel[:])
	short_is, ierr := erc721_is_approved_for_all_calldata_buf(
		a, b, sentinel[:ERC721_IS_APPROVED_FOR_ALL_CALLDATA_BYTES - 1],
	)
	testing.expect(t, short_is == nil)
	ea_expect_abi_error(t, ierr, .Buffer_Too_Small)
	expect_untouched(t, sentinel[:])
	short_stf, terr := erc721_safe_transfer_from_data_calldata_buf(
		a, b, token_id, data, sentinel[:195],
	)
	testing.expect(t, short_stf == nil)
	ea_expect_abi_error(t, terr, .Buffer_Too_Small)
	expect_untouched(t, sentinel[:])

	// Extra capacity is left untouched.
	big: [320]u8
	for i in 0 ..< len(big) {
		big[i] = 0x5a
	}
	out, oerr := erc721_get_approved_calldata_buf(token_id, big[:])
	testing.expect(t, oerr == nil && len(out) == 36)
	for i in 36 ..< len(big) {
		testing.expect_value(t, big[i], u8(0x5a))
	}

	// Layout boundary checks, including negative and tight limits.
	_, lerr0 := erc721_safe_transfer_from_data_layout(0, -1)
	ea_expect_abi_error(t, lerr0, .Out_Of_Range)
	_, lerr1 := erc721_safe_transfer_from_data_layout(-1, 1000)
	ea_expect_abi_error(t, lerr1, .Out_Of_Range)
	_, lerr2 := erc721_safe_transfer_from_data_layout(0, 163)
	ea_expect_abi_error(t, lerr2, .Out_Of_Range)
	l0, l0err := erc721_safe_transfer_from_data_layout(0, 164)
	testing.expect(t, l0err == nil && l0 == 164)
	_, lerr3 := erc721_safe_transfer_from_data_layout(1, 195)
	ea_expect_abi_error(t, lerr3, .Out_Of_Range)
	l1, l1err := erc721_safe_transfer_from_data_layout(1, 196)
	testing.expect(t, l1err == nil && l1 == 196)
	_, lerr4 := erc721_safe_transfer_from_data_layout(33, 227)
	ea_expect_abi_error(t, lerr4, .Out_Of_Range)
	l33, l33err := erc721_safe_transfer_from_data_layout(33, 228)
	testing.expect(t, l33err == nil && l33 == 228)

	// Borrowed payload overlapping dst is rejected before any write.
	alias_buf: [320]u8
	for i in 0 ..< len(alias_buf) {
		alias_buf[i] = 0xa5
	}
	alias_data := alias_buf[:4]
	alias_out, alias_err := erc721_safe_transfer_from_data_calldata_buf(
		a, b, token_id, alias_data, alias_buf[:196],
	)
	testing.expect(t, alias_out == nil)
	ea_expect_client_error(t, alias_err, .Invalid_Params)
	expect_untouched(t, alias_buf[:])
}

@(test)
test_erc721_approval_strict_scalar_decoders :: proc(t: ^testing.T) {
	b := ea_addr(EA_ADDR_B_HEX)
	addr_word: [32]u8
	copy(addr_word[12:], b[:])
	got_addr, aerr := erc721_decode_get_approved(addr_word[:])
	testing.expect(t, aerr == nil && got_addr == b)

	zero_word: [32]u8
	got_false, ferr := erc721_decode_is_approved_for_all(zero_word[:])
	testing.expect(t, ferr == nil && !got_false)
	true_word := zero_word
	true_word[31] = 1
	got_true, terr := erc721_decode_is_approved_for_all(true_word[:])
	testing.expect(t, terr == nil && got_true)

	_, empty_err := erc721_decode_get_approved(nil)
	ea_expect_abi_error(t, empty_err, .Input_Too_Short)
	_, short_err := erc721_decode_get_approved(addr_word[:31])
	ea_expect_abi_error(t, short_err, .Input_Too_Short)
	too_long: [33]u8
	copy(too_long[:32], addr_word[:])
	_, long_err := erc721_decode_get_approved(too_long[:])
	ea_expect_abi_error(t, long_err, .Invalid_Length)
	_, long_bool_err := erc721_decode_is_approved_for_all(too_long[:])
	ea_expect_abi_error(t, long_bool_err, .Invalid_Length)
	_, short_bool_err := erc721_decode_is_approved_for_all(nil)
	ea_expect_abi_error(t, short_bool_err, .Input_Too_Short)

	dirty_addr := addr_word
	dirty_addr[0] = 1
	_, dirty_addr_err := erc721_decode_get_approved(dirty_addr[:])
	ea_expect_abi_error(t, dirty_addr_err, .Invalid_Padding)

	dirty_bool := true_word
	dirty_bool[0] = 1
	_, dirty_bool_err := erc721_decode_is_approved_for_all(dirty_bool[:])
	ea_expect_abi_error(t, dirty_bool_err, .Invalid_Padding)
	bad_bool := zero_word
	bad_bool[31] = 2
	_, bad_bool_err := erc721_decode_is_approved_for_all(bad_bool[:])
	ea_expect_abi_error(t, bad_bool_err, .Invalid_Bool)
	bad_bool[31] = 0xff
	_, bad_bool_err2 := erc721_decode_is_approved_for_all(bad_bool[:])
	ea_expect_abi_error(t, bad_bool_err2, .Invalid_Bool)
}

@(test)
test_erc721_approval_zero_alloc_and_measure :: proc(t: ^testing.T) {
	a := ea_addr(EA_ADDR_A_HEX)
	b := ea_addr(EA_ADDR_B_HEX)
	token_id := types.u256_from_u64(42)
	data := []u8{0xde, 0xad, 0xbe, 0xef}
	dst: [256]u8
	word: [32]u8
	copy(word[12:], b[:])
	zero_word: [32]u8

	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	old := context.allocator
	context.allocator = mem.tracking_allocator(&track)
	iters := 2000
	bytes_written := 0
	start := time.tick_now()
	for _ in 0 ..< iters {
		p1, e1 := erc721_approve_calldata_buf(b, token_id, dst[:])
		p2, e2 := erc721_get_approved_calldata_buf(token_id, dst[:])
		p3, e3 := erc721_set_approval_for_all_calldata_buf(b, true, dst[:])
		p4, e4 := erc721_is_approved_for_all_calldata_buf(a, b, dst[:])
		p5, e5 := erc721_safe_transfer_from_data_calldata_buf(a, b, token_id, data, dst[:])
		_, e6 := erc721_safe_transfer_from_data_required_bytes(data)
		_, e7 := erc721_decode_get_approved(word[:])
		_, e8 := erc721_decode_is_approved_for_all(zero_word[:])
		if e1 != nil || e2 != nil || e3 != nil || e4 != nil || e5 != nil ||
			e6 != nil || e7 != nil || e8 != nil {
			testing.expect(t, false)
		}
		bytes_written += len(p1) + len(p2) + len(p3) + len(p4) + len(p5)
	}
	elapsed := time.tick_diff(start, time.tick_now())
	allocations := track.total_allocation_count
	context.allocator = old
	testing.expect_value(t, allocations, i64(0))
	testing.expect_value(t, len(track.allocation_map), 0)
	fmt.printfln(
		"erc721 approval measure: iters=%d ops=%d calldata_bytes=%d allocs=%d ns=%d",
		iters, iters * 8, bytes_written, allocations, elapsed,
	)
}
