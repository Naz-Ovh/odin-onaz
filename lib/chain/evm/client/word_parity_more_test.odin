package client

import "core:testing"
import abi "onaz:chain/evm/abi"
import types "onaz:chain/evm/types"

// R2 differential tests for approval, batch, permit and multicall wire paths.

@(private)
wpm_expect_error_parity :: proc(t: ^testing.T, got: Error, want: abi.Error) {
	if want == .None {
		testing.expect(t, got == nil)
		return
	}
	wp_expect_abi_error(t, got, want)
}

@(private)
wpm_decode_erc721_bool :: proc(data: []u8) -> (bool, Error) {
	return erc721_decode_is_approved_for_all(data)
}

@(private)
wpm_decode_erc1155_bool :: proc(data: []u8) -> (bool, Error) {
	return erc1155_decode_is_approved_for_all(data)
}

@(private)
wpm_ref_decode_exact :: proc(type_strs: []string, data: []u8) -> ([]abi.Abi_Value, abi.Error) {
	if len(data) < 32 {
		return nil, .Input_Too_Short
	}
	if len(data) > 32 {
		return nil, .Invalid_Length
	}
	return wp_ref_decode(type_strs, data)
}

@(private)
wpm_check_u256_exact :: proc(t: ^testing.T, decoder: proc([]u8) -> (types.U256, Error), data: []u8) {
	old, old_err := wpm_ref_decode_exact([]string{"uint256"}, data)
	got, gerr := decoder(data)
	wpm_expect_error_parity(t, gerr, old_err)
	if old_err == .None {
		ov := old[0].(abi.Val_Uint)
		testing.expect(t, types.u256_eq(got, ov.value))
		abi.values_destroy(old, context.allocator)
	}
}

@(private)
wpm_check_address_exact :: proc(t: ^testing.T, decoder: proc([]u8) -> (types.Address, Error), data: []u8) {
	old, old_err := wpm_ref_decode_exact([]string{"address"}, data)
	got, gerr := decoder(data)
	wpm_expect_error_parity(t, gerr, old_err)
	if old_err == .None {
		ov := old[0].(abi.Val_Address)
		testing.expect_value(t, got, ov.value)
		abi.values_destroy(old, context.allocator)
	}
}

@(private)
wpm_check_bool_exact :: proc(t: ^testing.T, decoder: proc([]u8) -> (bool, Error), data: []u8) {
	old, old_err := wpm_ref_decode_exact([]string{"bool"}, data)
	got, gerr := decoder(data)
	wpm_expect_error_parity(t, gerr, old_err)
	if old_err == .None {
		ov := old[0].(abi.Val_Bool)
		testing.expect_value(t, got, ov.value)
		abi.values_destroy(old, context.allocator)
	}
}

@(private)
wpm_check_hash_exact :: proc(t: ^testing.T, data: []u8, got: types.Hash, gerr: Error) {
	if len(data) < 32 {
		wpm_expect_error_parity(t, gerr, .Input_Too_Short)
		return
	}
	if len(data) > 32 {
		wpm_expect_error_parity(t, gerr, .Invalid_Length)
		return
	}
	testing.expect(t, gerr == nil)
	if gerr == nil {
		want := types.Hash{}
		copy(want[:], data[:32])
		testing.expect_value(t, got, want)
	}
}

@(test)
test_r2_erc721_approval_differential :: proc(t: ^testing.T) {
	owner := wp_addr(0x10)
	op := wp_addr(0x20)
	id := types.u256_from_u64(42)
	buf: [512]u8
	approve_ref, r1 := wp_ref_encode(
		[4]u8{0x09, 0x5e, 0xa7, 0xb3},
		[]string{"address", "uint256"},
		[]abi.Abi_Value{abi.Val_Address{value = op}, abi.Val_Uint{value = id}},
	)
	testing.expect_value(t, r1, abi.Error.None)
	if r1 == .None {
		got, gerr := erc721_approve_calldata_buf(op, id, buf[:])
		testing.expect(t, gerr == nil)
		wp_expect_same_bytes(t, got, approve_ref)
		delete(approve_ref, context.allocator)
	}
	get_ref, r2 := wp_ref_encode(
		[4]u8{0x08, 0x18, 0x12, 0xfc},
		[]string{"uint256"},
		[]abi.Abi_Value{abi.Val_Uint{value = id}},
	)
	testing.expect_value(t, r2, abi.Error.None)
	if r2 == .None {
		got, gerr := erc721_get_approved_calldata_buf(id, buf[:])
		testing.expect(t, gerr == nil)
		wp_expect_same_bytes(t, got, get_ref)
		delete(get_ref, context.allocator)
	}
	set_ref, r3 := wp_ref_encode(
		[4]u8{0xa2, 0x2c, 0xb4, 0x65},
		[]string{"address", "bool"},
		[]abi.Abi_Value{abi.Val_Address{value = op}, abi.Val_Bool{value = true}},
	)
	testing.expect_value(t, r3, abi.Error.None)
	if r3 == .None {
		got, gerr := erc721_set_approval_for_all_calldata_buf(op, true, buf[:])
		testing.expect(t, gerr == nil)
		wp_expect_same_bytes(t, got, set_ref)
		delete(set_ref, context.allocator)
	}
	is_ref, r4 := wp_ref_encode(
		[4]u8{0xe9, 0x85, 0xe9, 0xc5},
		[]string{"address", "address"},
		[]abi.Abi_Value{abi.Val_Address{value = owner}, abi.Val_Address{value = op}},
	)
	testing.expect_value(t, r4, abi.Error.None)
	if r4 == .None {
		got, gerr := erc721_is_approved_for_all_calldata_buf(owner, op, buf[:])
		testing.expect(t, gerr == nil)
		wp_expect_same_bytes(t, got, is_ref)
		delete(is_ref, context.allocator)
	}
	payloads := [?][]u8{nil, []u8{1}, make([]u8, 32), make([]u8, 33)}
	defer delete(payloads[2])
	defer delete(payloads[3])
	for payload in payloads {
		stf_ref, r5 := wp_ref_encode(
			[4]u8{0xb8, 0x8d, 0x4f, 0xde},
			[]string{"address", "address", "uint256", "bytes"},
			[]abi.Abi_Value{
				abi.Val_Address{value = owner},
				abi.Val_Address{value = op},
				abi.Val_Uint{value = id},
				abi.Val_Bytes{data = payload},
			},
		)
		testing.expect_value(t, r5, abi.Error.None)
		if r5 == .None {
			got, gerr := erc721_safe_transfer_from_data_calldata_buf(owner, op, id, payload, buf[:])
			testing.expect(t, gerr == nil)
			wp_expect_same_bytes(t, got, stf_ref)
			delete(stf_ref, context.allocator)
		}
	}

	addr_buf: [32]u8
	a := wp_addr(0x44)
	copy(addr_buf[12:], a[:])
	wpm_check_address_exact(t, erc721_decode_get_approved, addr_buf[:])
	wp_seed_mutations(t, addr_buf[:], proc(t2: ^testing.T, data: []u8) {
		wpm_check_address_exact(t2, erc721_decode_get_approved, data)
	}, 0x71, 20)
	bool_buf: [32]u8
	bool_buf[31] = 1
	wpm_check_bool_exact(t, wpm_decode_erc721_bool, bool_buf[:])
	wp_seed_mutations(t, bool_buf[:], proc(t2: ^testing.T, data: []u8) {
		wpm_check_bool_exact(t2, wpm_decode_erc1155_bool, data)
	}, 0x72, 20)
}

@(test)
test_r2_erc1155_safe_batch_differential :: proc(t: ^testing.T) {
	from := wp_addr(0x12)
	to := wp_addr(0x34)
	ids := [2]types.U256{types.u256_from_u64(1), types.U256_MAX}
	amounts := [2]types.U256{types.u256_from_u64(2), types.u256_from_u64(3)}
	data := []u8{0xde, 0xad, 0xbe, 0xef}
	dst: [1024]u8
	id_items := make([]abi.Abi_Value, len(ids))
	defer delete(id_items)
	for v, i in ids {
		id_items[i] = abi.Val_Uint{value = v}
	}
	amt_items := make([]abi.Abi_Value, len(amounts))
	defer delete(amt_items)
	for v, i in amounts {
		amt_items[i] = abi.Val_Uint{value = v}
	}
	batch_ref, br := wp_ref_encode(
		[4]u8{0x2e, 0xb2, 0xc2, 0xd6},
		[]string{"address", "address", "uint256[]", "uint256[]", "bytes"},
		[]abi.Abi_Value{
			abi.Val_Address{value = from},
			abi.Val_Address{value = to},
			abi.Val_Array{items = id_items},
			abi.Val_Array{items = amt_items},
			abi.Val_Bytes{data = data},
		},
	)
	testing.expect_value(t, br, abi.Error.None)
	if br == .None {
		got, gerr := erc1155_safe_batch_transfer_from_calldata_buf(
			from, to, ids[:], amounts[:], data, dst[:],
		)
		testing.expect(t, gerr == nil)
		wp_expect_same_bytes(t, got, batch_ref)
		delete(batch_ref, context.allocator)
	}
	set_ref, sr := wp_ref_encode(
		[4]u8{0xa2, 0x2c, 0xb4, 0x65},
		[]string{"address", "bool"},
		[]abi.Abi_Value{abi.Val_Address{value = to}, abi.Val_Bool{value = true}},
	)
	testing.expect_value(t, sr, abi.Error.None)
	if sr == .None {
		got, gerr := erc1155_set_approval_for_all_calldata_buf(to, true, dst[:68])
		testing.expect(t, gerr == nil)
		wp_expect_same_bytes(t, got, set_ref)
		delete(set_ref, context.allocator)
	}
	is_ref, ir := wp_ref_encode(
		[4]u8{0xe9, 0x85, 0xe9, 0xc5},
		[]string{"address", "address"},
		[]abi.Abi_Value{abi.Val_Address{value = from}, abi.Val_Address{value = to}},
	)
	testing.expect_value(t, ir, abi.Error.None)
	if ir == .None {
		got, gerr := erc1155_is_approved_for_all_calldata_buf(from, to, dst[:68])
		testing.expect(t, gerr == nil)
		wp_expect_same_bytes(t, got, is_ref)
		delete(is_ref, context.allocator)
	}
}

@(test)
test_r2_erc20_permit_differential :: proc(t: ^testing.T) {
	from := wp_addr(0x12)
	to := wp_addr(0x34)
	rh: types.Hash
	rh[0] = 1; rh[1] = 2; rh[2] = 3
	sh: types.Hash
	sh[0] = 4; sh[1] = 5; sh[2] = 6
	permit_ref, pr := wp_ref_encode(
		[4]u8{0xd5, 0x05, 0xac, 0xcf},
		[]string{"address", "address", "uint256", "uint256", "uint8", "bytes32", "bytes32"},
		[]abi.Abi_Value{
			abi.Val_Address{value = from},
			abi.Val_Address{value = to},
			abi.Val_Uint{value = types.u256_from_u64(5)},
			abi.Val_Uint{value = types.u256_from_u64(6)},
			abi.Val_Uint{value = types.u256_from_u64(27)},
			abi.Val_Fixed_Bytes{data = rh, len = 32},
			abi.Val_Fixed_Bytes{data = sh, len = 32},
		},
	)
	testing.expect_value(t, pr, abi.Error.None)
	if pr == .None {
		pbuf: [256]u8
		got, gerr := erc20_permit_calldata_buf(
			from, to, types.u256_from_u64(5), types.u256_from_u64(6), 27,
			rh, sh, pbuf[:],
		)
		testing.expect(t, gerr == nil)
		wp_expect_same_bytes(t, got, permit_ref)
	}
	nonces_ref, nr := wp_ref_encode(
		[4]u8{0x7e, 0xce, 0xbe, 0x00},
		[]string{"address"},
		[]abi.Abi_Value{abi.Val_Address{value = from}},
	)
	testing.expect_value(t, nr, abi.Error.None)
	if nr == .None {
		pbuf: [64]u8
		got, gerr := erc20_nonces_calldata_buf(from, pbuf[:])
		testing.expect(t, gerr == nil)
		wp_expect_same_bytes(t, got, nonces_ref)
		delete(nonces_ref, context.allocator)
	}
	if pr == .None {
		token := wp_addr(0x78)
		req, rerr := erc20_permit_request(
			token, from, to, types.u256_from_u64(5), types.u256_from_u64(6), 27,
			rh, sh, context.allocator,
		)
		testing.expect(t, rerr == nil)
		if rerr == nil {
			d, dok := req.data.?
			testing.expect(t, dok)
			if dok {
				wp_expect_same_bytes(t, d, permit_ref)
			}
			tx_request_destroy(&req, context.allocator)
		}
		delete(permit_ref, context.allocator)
	}
	ds_ref, dr := wp_ref_encode(
		[4]u8{0x36, 0x44, 0xe5, 0x15},
		[]string{},
		[]abi.Abi_Value{},
	)
	testing.expect_value(t, dr, abi.Error.None)
	if dr == .None {
		dbuf: [4]u8
		got, gerr := erc20_domain_separator_calldata_buf(dbuf[:])
		testing.expect(t, gerr == nil)
		wp_expect_same_bytes(t, got, ds_ref)
		delete(ds_ref, context.allocator)
	}

	word_buf, werr := wp_ref_encode_params(
		[]string{"uint256"},
		[]abi.Abi_Value{abi.Val_Uint{value = types.u256_from_u64(99)}},
	)
	testing.expect_value(t, werr, abi.Error.None)
	if werr == .None {
		wpm_check_u256_exact(t, erc20_decode_nonces, word_buf)
		wp_seed_mutations(t, word_buf, proc(t2: ^testing.T, data2: []u8) {
			wpm_check_u256_exact(t2, erc20_decode_nonces, data2)
		}, 0x73, 20)
		delete(word_buf, context.allocator)
	}
	hash_data: [32]u8
	for i in 0 ..< 32 {
		hash_data[i] = u8(i + 1)
	}
	h, herr := erc20_decode_domain_separator(hash_data[:])
	wpm_check_hash_exact(t, hash_data[:], h, herr)
	wp_seed_mutations(t, hash_data[:], proc(t2: ^testing.T, data2: []u8) {
		got, gerr := erc20_decode_domain_separator(data2)
		wpm_check_hash_exact(t2, data2, got, gerr)
	}, 0x74, 20)
}

@(test)
test_r2_multicall3_differential :: proc(t: ^testing.T) {
	calls := []Multicall3_Call{
		{target = wp_addr(0x01), allow_failure = true, call_data = nil},
		{target = wp_addr(0x02), allow_failure = false, call_data = {0xde, 0xad}},
		{target = wp_addr(0x03), allow_failure = true, call_data = make([]u8, 32)},
	}
	defer delete(calls[2].call_data)
	fields := make([][3]abi.Abi_Value, len(calls))
	defer delete(fields)
	items := make([]abi.Abi_Value, len(calls))
	defer delete(items)
	for call, i in calls {
		fields[i] = [3]abi.Abi_Value{
			abi.Val_Address{value = call.target},
			abi.Val_Bool{value = call.allow_failure},
			abi.Val_Bytes{data = call.call_data},
		}
		items[i] = abi.Val_Tuple{fields = fields[i][:]}
	}
	ref, rerr := wp_ref_encode(
		[4]u8{0x82, 0xad, 0x56, 0xcb},
		[]string{"(address,bool,bytes)[]"},
		[]abi.Abi_Value{abi.Val_Array{items = items}},
	)
	testing.expect_value(t, rerr, abi.Error.None)
	if rerr == .None {
		dst: [1024]u8
		got, gerr := multicall3_aggregate3_calldata_buf(calls, dst[:])
		testing.expect(t, gerr == nil)
		wp_expect_same_bytes(t, got, ref)
		delete(ref, context.allocator)
	}

	result_fields := make([][2]abi.Abi_Value, 2)
	defer delete(result_fields)
	result_items := make([]abi.Abi_Value, 2)
	defer delete(result_items)
	result_fields[0] = [2]abi.Abi_Value{abi.Val_Bool{value = true}, abi.Val_Bytes{data = nil}}
	result_fields[1] = [2]abi.Abi_Value{abi.Val_Bool{value = false}, abi.Val_Bytes{data = []u8{1, 2, 3}}}
	result_items[0] = abi.Val_Tuple{fields = result_fields[0][:]}
	result_items[1] = abi.Val_Tuple{fields = result_fields[1][:]}
	wire, werr := wp_ref_encode_params(
		[]string{"(bool,bytes)[]"},
		[]abi.Abi_Value{abi.Val_Array{items = result_items}},
	)
	testing.expect_value(t, werr, abi.Error.None)
	if werr == .None {
		views: [2]Multicall3_Result_View
		got, derr := multicall3_decode_aggregate3_view(wire, 2, views[:])
		testing.expect(t, derr == nil)
		if derr == nil {
			testing.expect_value(t, len(got), 2)
			testing.expect(t, got[0].success && !got[1].success)
			testing.expect_value(t, len(got[1].return_data), 3)
		}
		delete(wire, context.allocator)
	}
}
