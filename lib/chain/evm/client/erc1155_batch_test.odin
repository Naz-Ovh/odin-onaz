package client

import "core:mem"
import "core:testing"
import abi "onaz:chain/evm/abi"
import types "onaz:chain/evm/types"

@(private)
e1155b_test_sentinel :: proc(dst: []u8, value: u8 = 0xa5) {
	for i in 0 ..< len(dst) {
		dst[i] = value
	}
}

@(private)
e1155b_test_unchanged :: proc(t: ^testing.T, dst: []u8, value: u8 = 0xa5) {
	for b in dst {
		testing.expect_value(t, b, value)
	}
}

@(private)
e1155b_test_expect_hex :: proc(t: ^testing.T, got: []u8, want: string) {
	buf: [2048]u8
	n, herr := types.hex_encode_buf(got, buf[:])
	testing.expect_value(t, herr, types.Error.None)
	if herr == .None {
		testing.expect_value(t, string(buf[:n]), want)
	}
}

@(private)
e1155b_test_expect_abi_error :: proc(t: ^testing.T, err: Error, want: abi.Error) {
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
e1155b_test_expect_client_error :: proc(t: ^testing.T, err: Error, want: Client_Error) {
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

@(private, require_results)
e1155b_test_abi_call :: proc(
	signature: string,
	from, to: types.Address,
	ids, amounts: []types.U256,
	data: []u8,
	allocator := context.allocator,
) -> ([]u8, abi.Error) {
	id_items := make([]abi.Abi_Value, len(ids), allocator)
	defer delete(id_items, allocator)
	for id, i in ids {
		id_items[i] = abi.Abi_Value(abi.Val_Uint{value = id})
	}
	amount_items := make([]abi.Abi_Value, len(amounts), allocator)
	defer delete(amount_items, allocator)
	for amount, i in amounts {
		amount_items[i] = abi.Abi_Value(abi.Val_Uint{value = amount})
	}
	uint_elem := abi.Abi_Type(abi.Type_Uint{bits = 256})
	param_types := [5]abi.Abi_Type{
		abi.Type_Address{},
		abi.Type_Address{},
		abi.Abi_Type(abi.Type_Array{elem = &uint_elem}),
		abi.Abi_Type(abi.Type_Array{elem = &uint_elem}),
		abi.Type_Bytes{},
	}
	values := [5]abi.Abi_Value{
		abi.Abi_Value(abi.Val_Address{value = from}),
		abi.Abi_Value(abi.Val_Address{value = to}),
		abi.Abi_Value(abi.Val_Array{items = id_items}),
		abi.Abi_Value(abi.Val_Array{items = amount_items}),
		abi.Abi_Value(abi.Val_Bytes{data = data}),
	}
	return abi.encode_call(signature, param_types[:], values[:], allocator)
}

@(test)
test_erc1155_batch_wire_vectors :: proc(t: ^testing.T) {
	frm := must_addr(ANVIL0_HEX)
	to := must_addr(ANVIL1_HEX)
	dst: [1024]u8

	empty_want := "2eb2c2d6" +
		"000000000000000000000000f39fd6e51aad88f6f4ce6ab8827279cfffb92266" +
		"00000000000000000000000070997970c51812dc3a010c7d01b50e0d17dc79c8" +
		"00000000000000000000000000000000000000000000000000000000000000a0" +
		"00000000000000000000000000000000000000000000000000000000000000c0" +
		"00000000000000000000000000000000000000000000000000000000000000e0" +
		"0000000000000000000000000000000000000000000000000000000000000000" +
		"0000000000000000000000000000000000000000000000000000000000000000" +
		"0000000000000000000000000000000000000000000000000000000000000000"
	req, rerr := erc1155_safe_batch_transfer_from_required_bytes(nil, nil, nil)
	testing.expect(t, rerr == nil && req == 260)
	empty_out, eerr := erc1155_safe_batch_transfer_from_calldata_buf(
		frm, to, nil, nil, nil, dst[:260],
	)
	testing.expect(t, eerr == nil)
	if eerr == nil {
		e1155b_test_expect_hex(t, empty_out, empty_want)
	}

	ids := [1]types.U256{types.u256_from_u64(0x42)}
	amounts := [1]types.U256{types.u256_from_u64(0x2a)}
	data := []u8{0xde, 0xad, 0xbe, 0xef}
	one_want := "2eb2c2d6" +
		"000000000000000000000000f39fd6e51aad88f6f4ce6ab8827279cfffb92266" +
		"00000000000000000000000070997970c51812dc3a010c7d01b50e0d17dc79c8" +
		"00000000000000000000000000000000000000000000000000000000000000a0" +
		"00000000000000000000000000000000000000000000000000000000000000e0" +
		"0000000000000000000000000000000000000000000000000000000000000120" +
		"0000000000000000000000000000000000000000000000000000000000000001" +
		"0000000000000000000000000000000000000000000000000000000000000042" +
		"0000000000000000000000000000000000000000000000000000000000000001" +
		"000000000000000000000000000000000000000000000000000000000000002a" +
		"0000000000000000000000000000000000000000000000000000000000000004" +
		"deadbeef00000000000000000000000000000000000000000000000000000000"
	req, rerr = erc1155_safe_batch_transfer_from_required_bytes(ids[:], amounts[:], data)
	testing.expect(t, rerr == nil && req == 356)
	one_out, oerr := erc1155_safe_batch_transfer_from_calldata_buf(
		frm, to, ids[:], amounts[:], data, dst[:356],
	)
	testing.expect(t, oerr == nil)
	if oerr == nil {
		e1155b_test_expect_hex(t, one_out, one_want)
	}

}

@(test)
test_erc1155_batch_abi_parity_and_fixed_vectors :: proc(t: ^testing.T) {
	frm := must_addr(ANVIL0_HEX)
	to := must_addr(ANVIL1_HEX)
	dst: [1024]u8

	// Parity across matching arrays, empty and 33-byte payload padding.
	data33: [33]u8
	for i in 0 ..< len(data33) {
		data33[i] = u8(0xa0 + i)
	}
	ids2 := [2]types.U256{types.u256_from_u64(1), types.u256_from_u64(0x1234)}
	amounts2 := [2]types.U256{types.u256_from_u64(5), types.u256_from_u64(0x99)}
	required2, rerr2 := erc1155_safe_batch_transfer_from_required_bytes(ids2[:], amounts2[:], data33[:])
	testing.expect(t, rerr2 == nil)
	if rerr2 == nil {
		buf2, berr := erc1155_safe_batch_transfer_from_calldata_buf(
			frm, to, ids2[:], amounts2[:], data33[:], dst[:required2],
		)
		testing.expect(t, berr == nil)
		abi_bytes, aerr := e1155b_test_abi_call(
			"safeBatchTransferFrom(address,address,uint256[],uint256[],bytes)",
			frm, to, ids2[:], amounts2[:], data33[:],
		)
		testing.expect_value(t, aerr, abi.Error.None)
		if aerr == .None {
			defer delete(abi_bytes, context.allocator)
			testing.expect(t, berr == nil && len(buf2) == len(abi_bytes))
			if berr == nil {
				testing.expect_value(t, string(buf2), string(abi_bytes))
			}
		}
	}

	set_true_want := "a22cb465" +
		"00000000000000000000000070997970c51812dc3a010c7d01b50e0d17dc79c8" +
		"0000000000000000000000000000000000000000000000000000000000000001"
	set_out, serr := erc1155_set_approval_for_all_calldata_buf(to, true, dst[:68])
	testing.expect(t, serr == nil)
	if serr == nil {
		e1155b_test_expect_hex(t, set_out, set_true_want)
	}
	set_false_want := "a22cb465" +
		"00000000000000000000000070997970c51812dc3a010c7d01b50e0d17dc79c8" +
		"0000000000000000000000000000000000000000000000000000000000000000"
	set_out, serr = erc1155_set_approval_for_all_calldata_buf(to, false, dst[:68])
	testing.expect(t, serr == nil)
	if serr == nil {
		e1155b_test_expect_hex(t, set_out, set_false_want)
	}
	is_want := "e985e9c5" +
		"000000000000000000000000f39fd6e51aad88f6f4ce6ab8827279cfffb92266" +
		"00000000000000000000000070997970c51812dc3a010c7d01b50e0d17dc79c8"
	is_out, ierr := erc1155_is_approved_for_all_calldata_buf(frm, to, dst[:68])
	testing.expect(t, ierr == nil)
	if ierr == nil {
		e1155b_test_expect_hex(t, is_out, is_want)
	}
}

@(test)
test_erc1155_batch_encode_errors_no_writes :: proc(t: ^testing.T) {
	frm := must_addr(ANVIL0_HEX)
	to := must_addr(ANVIL1_HEX)
	ids := [2]types.U256{types.u256_from_u64(1), types.u256_from_u64(2)}
	amounts := [1]types.U256{types.u256_from_u64(3)}
	data := []u8{0xde, 0xad}

	// Mismatched array lengths fail before touching dst.
	dst: [512]u8
	e1155b_test_sentinel(dst[:])
	out, err := erc1155_safe_batch_transfer_from_calldata_buf(
		frm, to, ids[:], amounts[:], data, dst[:400],
	)
	testing.expect(t, out == nil)
	e1155b_test_expect_client_error(t, err, .Invalid_Params)
	e1155b_test_unchanged(t, dst[:])
	_, rerr := erc1155_safe_batch_transfer_from_required_bytes(ids[:], amounts[:], data)
	e1155b_test_expect_client_error(t, rerr, .Invalid_Params)

	// Short destination fails before any write.
	valid_amounts := [2]types.U256{types.u256_from_u64(3), types.u256_from_u64(4)}
	req, req_err := erc1155_safe_batch_transfer_from_required_bytes(ids[:], valid_amounts[:], data)
	testing.expect(t, req_err == nil)
	if req_err == nil {
		e1155b_test_sentinel(dst[:])
		out, err = erc1155_safe_batch_transfer_from_calldata_buf(
			frm, to, ids[:], valid_amounts[:], data, dst[:req - 1],
		)
		testing.expect(t, out == nil)
		e1155b_test_expect_abi_error(t, err, .Buffer_Too_Small)
		e1155b_test_unchanged(t, dst[:])
	}

	// Destination aliasing the data payload is rejected before writes.
	alias_data: [512]u8
	e1155b_test_sentinel(alias_data[:], 0x5a)
	aliased, aerr := erc1155_safe_batch_transfer_from_calldata_buf(
		frm, to, ids[:], valid_amounts[:], alias_data[32:36], alias_data[:420],
	)
	testing.expect(t, aliased == nil)
	e1155b_test_expect_client_error(t, aerr, .Invalid_Params)
	e1155b_test_unchanged(t, alias_data[:], 0x5a)

}

@(test)
test_erc1155_batch_alias_layout_and_fixed_errors :: proc(t: ^testing.T) {
	frm := must_addr(ANVIL0_HEX)
	to := must_addr(ANVIL1_HEX)

	// Destination aliasing ids or amounts storage is rejected before writes.
	alias_backing: [1024]u8
	e1155b_test_sentinel(alias_backing[:], 0x6b)
	ids_alias := mem.slice_data_cast([]types.U256, alias_backing[:size_of(types.U256)])
	one_amount := [1]types.U256{types.u256_from_u64(9)}
	aliased, aerr := erc1155_safe_batch_transfer_from_calldata_buf(
		frm, to, ids_alias, one_amount[:], nil, alias_backing[:400],
	)
	testing.expect(t, aliased == nil)
	e1155b_test_expect_client_error(t, aerr, .Invalid_Params)
	e1155b_test_unchanged(t, alias_backing[:], 0x6b)

	aliased, aerr = erc1155_safe_batch_transfer_from_calldata_buf(
		frm, to, one_amount[:], ids_alias, nil, alias_backing[:400],
	)
	testing.expect(t, aliased == nil)
	e1155b_test_expect_client_error(t, aerr, .Invalid_Params)
	e1155b_test_unchanged(t, alias_backing[:], 0x6b)

	// Checked layout rejects overflow and negative lengths.
	_, lerr := e1155b_batch_layout(-1, 0, max(int))
	e1155b_test_expect_abi_error(t, lerr, .Out_Of_Range)
	_, lerr = e1155b_batch_layout(0, -1, max(int))
	e1155b_test_expect_abi_error(t, lerr, .Out_Of_Range)
	_, lerr = e1155b_batch_layout(0, 0, -1)
	e1155b_test_expect_abi_error(t, lerr, .Out_Of_Range)
	_, lerr = e1155b_batch_layout(0, 0, 259)
	e1155b_test_expect_abi_error(t, lerr, .Out_Of_Range)
	_, lerr = e1155b_batch_layout(0, 1, 291)
	e1155b_test_expect_abi_error(t, lerr, .Out_Of_Range)
	_, lerr = e1155b_batch_layout(max(int), 0, max(int))
	e1155b_test_expect_abi_error(t, lerr, .Out_Of_Range)
	_, lerr = e1155b_batch_layout(0, max(int), max(int))
	e1155b_test_expect_abi_error(t, lerr, .Out_Of_Range)
	_, perr := e1155b_round_padded(~u64(0), ~u64(0))
	e1155b_test_expect_abi_error(t, perr, .Out_Of_Range)
	_, ferr := erc1155_safe_batch_transfer_from_required_bytes_for(-1, 0)
	e1155b_test_expect_abi_error(t, ferr, .Out_Of_Range)
	_, ferr = erc1155_safe_batch_transfer_from_required_bytes_for(0, 0)
	testing.expect(t, ferr == nil)

	// Fixed-size encoders reject short buffers without changing dst and leave
	// trailing destination bytes untouched on success.
	fixed: [72]u8
	e1155b_test_sentinel(fixed[:])
	out, err := erc1155_set_approval_for_all_calldata_buf(to, true, fixed[:67])
	testing.expect(t, out == nil)
	e1155b_test_expect_abi_error(t, err, .Buffer_Too_Small)
	e1155b_test_unchanged(t, fixed[:])
	e1155b_test_sentinel(fixed[:])
	out, err = erc1155_is_approved_for_all_calldata_buf(frm, to, fixed[:67])
	testing.expect(t, out == nil)
	e1155b_test_expect_abi_error(t, err, .Buffer_Too_Small)
	e1155b_test_unchanged(t, fixed[:])
	out, err = erc1155_set_approval_for_all_calldata_buf(to, true, fixed[:72])
	testing.expect(t, err == nil && len(out) == 68)
	if err == nil {
		for b in fixed[68:] {
			testing.expect_value(t, b, u8(0xa5))
		}
	}
	e1155b_test_sentinel(fixed[:])
	out, err = erc1155_is_approved_for_all_calldata_buf(frm, to, fixed[:72])
	testing.expect(t, err == nil && len(out) == 68)
	if err == nil {
		for b in fixed[68:] {
			testing.expect_value(t, b, u8(0xa5))
		}
	}
}

@(private)
e1155b_test_bool_word :: proc(last: u8, high: u8 = 0) -> [32]u8 {
	word: [32]u8
	word[0] = high
	word[31] = last
	return word
}

@(test)
test_erc1155_batch_bool_results_strict_and_no_allocations :: proc(t: ^testing.T) {
	true_word := e1155b_test_bool_word(1)
	false_word := e1155b_test_bool_word(0)
	ok, err := erc1155_decode_is_approved_for_all(true_word[:])
	testing.expect(t, err == nil && ok)
	ok, err = erc1155_decode_is_approved_for_all(false_word[:])
	testing.expect(t, err == nil && !ok)

	_, err = erc1155_decode_is_approved_for_all(nil)
	e1155b_test_expect_abi_error(t, err, .Input_Too_Short)
	_, err = erc1155_decode_is_approved_for_all(true_word[:31])
	e1155b_test_expect_abi_error(t, err, .Input_Too_Short)
	trailing: [33]u8
	copy(trailing[:32], true_word[:])
	_, err = erc1155_decode_is_approved_for_all(trailing[:])
	e1155b_test_expect_abi_error(t, err, .Invalid_Length)
	padded := e1155b_test_bool_word(1, 1)
	_, err = erc1155_decode_is_approved_for_all(padded[:])
	e1155b_test_expect_abi_error(t, err, .Invalid_Padding)
	bad_bool := e1155b_test_bool_word(2)
	_, err = erc1155_decode_is_approved_for_all(bad_bool[:])
	e1155b_test_expect_abi_error(t, err, .Invalid_Bool)

	// All successful and rejected caller-buffer helpers are allocation-free.
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	old := context.allocator
	context.allocator = mem.tracking_allocator(&track)
	mem.tracking_allocator_reset(&track)

	frm := must_addr(ANVIL0_HEX)
	to := must_addr(ANVIL1_HEX)
	ids := [2]types.U256{types.u256_from_u64(1), types.u256_from_u64(2)}
	amounts := [2]types.U256{types.u256_from_u64(3), types.u256_from_u64(4)}
	data: [33]u8
	data[0] = 0xde
	data[1] = 0xad
	buf: [512]u8
	n, nerr := erc1155_safe_batch_transfer_from_required_bytes_for(2, len(data))
	out, oerr := erc1155_safe_batch_transfer_from_calldata_buf(
		frm, to, ids[:], amounts[:], data[:], buf[:],
	)
	fixed_out, ferr := erc1155_set_approval_for_all_calldata_buf(to, true, buf[:68])
	is_out, iserr := erc1155_is_approved_for_all_calldata_buf(frm, to, buf[:68])
	ok_true, bterr := erc1155_decode_is_approved_for_all(true_word[:])
	ok_false, bferr := erc1155_decode_is_approved_for_all(false_word[:])
	_, berr := erc1155_decode_is_approved_for_all(bad_bool[:])
	context.allocator = old

	testing.expect(t, nerr == nil && n == 452)
	testing.expect(t, oerr == nil && len(out) == 452)
	testing.expect(t, ferr == nil && len(fixed_out) == 68)
	testing.expect(t, iserr == nil && len(is_out) == 68)
	testing.expect(t, bterr == nil && ok_true)
	testing.expect(t, bferr == nil && !ok_false)
	testing.expect(t, berr != nil)
	testing.expect_value(t, track.total_allocation_count, 0)
	testing.expect_value(t, track.total_memory_allocated, 0)
	testing.expect_value(t, track.peak_memory_allocated, 0)
	testing.expect_value(t, track.current_memory_allocated, 0)
	testing.expect_value(t, len(track.allocation_map), 0)
	testing.expect_value(t, len(track.bad_free_array), 0)
}
