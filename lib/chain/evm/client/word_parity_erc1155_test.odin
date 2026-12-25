package client

import "core:testing"
import abi "onaz:chain/evm/abi"
import types "onaz:chain/evm/types"

// R2 differential tests for ERC-1155 builders and decoders.

@(test)
test_r2_erc1155_calldata_differential :: proc(t: ^testing.T) {
	from := wp_addr(0x12)
	to := wp_addr(0x34)
	id := types.u256_from_u64(0xabc)
	amount := types.u256_from_u64(0xdef)
	buf: [2048]u8
	payloads := [?][]u8{nil, []u8{0x01}, make([]u8, 31), make([]u8, 32), make([]u8, 33)}
	defer delete(payloads[2])
	defer delete(payloads[3])
	defer delete(payloads[4])
	for payload in payloads {
		ref, rerr := wp_ref_encode(
			[4]u8{0xf2, 0x42, 0x43, 0x2a},
			[]string{"address", "address", "uint256", "uint256", "bytes"},
			[]abi.Abi_Value{
				abi.Val_Address{value = from},
				abi.Val_Address{value = to},
				abi.Val_Uint{value = id},
				abi.Val_Uint{value = amount},
				abi.Val_Bytes{data = payload},
			},
		)
		testing.expect_value(t, rerr, abi.Error.None)
		if rerr != .None {
			continue
		}
		got, gerr := erc1155_safe_transfer_from_calldata_buf(
			from, to, id, amount, payload, buf[:],
		)
		testing.expect(t, gerr == nil)
		wp_expect_same_bytes(t, got, ref)
		allocated, aerr := erc1155_safe_transfer_from_calldata(
			from, to, id, amount, payload, context.allocator,
		)
		testing.expect(t, aerr == nil)
		if aerr == nil {
			wp_expect_same_bytes(t, allocated, ref)
			delete(allocated, context.allocator)
		}
		delete(ref, context.allocator)
	}

	bal_ref, berr := wp_ref_encode(
		[4]u8{0x00, 0xfd, 0xd5, 0x8e},
		[]string{"address", "uint256"},
		[]abi.Abi_Value{abi.Val_Address{value = from}, abi.Val_Uint{value = id}},
	)
	testing.expect_value(t, berr, abi.Error.None)
	if berr == .None {
		got, gerr := erc1155_balance_of_calldata_buf(from, id, buf[:])
		testing.expect(t, gerr == nil)
		wp_expect_same_bytes(t, got, bal_ref)
		allocated, aerr := erc1155_balance_of_calldata(from, id, context.allocator)
		testing.expect(t, aerr == nil)
		if aerr == nil {
			wp_expect_same_bytes(t, allocated, bal_ref)
			delete(allocated, context.allocator)
		}
		delete(bal_ref, context.allocator)
	}

	uri_ref, uerr := wp_ref_encode(
		[4]u8{0x0e, 0x89, 0x34, 0x1c},
		[]string{"uint256"},
		[]abi.Abi_Value{abi.Val_Uint{value = id}},
	)
	testing.expect_value(t, uerr, abi.Error.None)
	if uerr == .None {
		got, gerr := erc1155_uri_calldata_buf(id, buf[:])
		testing.expect(t, gerr == nil)
		wp_expect_same_bytes(t, got, uri_ref)
		allocated, aerr := erc1155_uri_calldata(id, context.allocator)
		testing.expect(t, aerr == nil)
		if aerr == nil {
			wp_expect_same_bytes(t, allocated, uri_ref)
			delete(allocated, context.allocator)
		}
		delete(uri_ref, context.allocator)
	}
}

@(test)
test_r2_erc1155_balance_of_batch_differential :: proc(t: ^testing.T) {
	buf: [2048]u8
	accounts := [3]types.Address{wp_addr(0x01), wp_addr(0x02), wp_addr(0x03)}
	ids := [3]types.U256{types.u256_from_u64(1), types.u256_from_u64(2), types.U256_MAX}
	acct_items := make([]abi.Abi_Value, len(accounts))
	defer delete(acct_items)
	for a, i in accounts {
		acct_items[i] = abi.Val_Address{value = a}
	}
	id_items := make([]abi.Abi_Value, len(ids))
	defer delete(id_items)
	for v, i in ids {
		id_items[i] = abi.Val_Uint{value = v}
	}
	batch_ref, bref_err := wp_ref_encode(
		[4]u8{0x4e, 0x12, 0x73, 0xf4},
		[]string{"address[]", "uint256[]"},
		[]abi.Abi_Value{
			abi.Val_Array{items = acct_items},
			abi.Val_Array{items = id_items},
		},
	)
	testing.expect_value(t, bref_err, abi.Error.None)
	if bref_err == .None {
		got, gerr := erc1155_balance_of_batch_calldata_buf(accounts[:], ids[:], buf[:])
		testing.expect(t, gerr == nil)
		wp_expect_same_bytes(t, got, batch_ref)
		allocated, aerr := erc1155_balance_of_batch_calldata(
			accounts[:], ids[:], context.allocator,
		)
		testing.expect(t, aerr == nil)
		if aerr == nil {
			wp_expect_same_bytes(t, allocated, batch_ref)
			delete(allocated, context.allocator)
		}
		delete(batch_ref, context.allocator)
	}
	mismatch_buf: [256]u8
	_, merr := erc1155_balance_of_batch_calldata_buf(accounts[:2], ids[:], mismatch_buf[:])
	ce, cok := merr.(Client_Error)
	testing.expect(t, cok && ce == .Invalid_Params)
}

@(test)
test_r2_erc1155_decoder_differential :: proc(t: ^testing.T) {
	word := types.u256_to_be_bytes(types.u256_from_u64(77))
	wp_seed_mutations(t, word[:], wp_check_u256_decoder_proc, 0x44, 16)
	vals := [3]types.U256{types.u256_from_u64(1), types.u256_from_u64(22), types.U256_MAX}
	items := make([]abi.Abi_Value, len(vals))
	defer delete(items)
	for v, i in vals {
		items[i] = abi.Val_Uint{value = v}
	}
	data, err := wp_ref_encode_params([]string{"uint256[]"}, []abi.Abi_Value{abi.Val_Array{items = items}})
	testing.expect_value(t, err, abi.Error.None)
	if err == .None {
		wp_expect_u256_array_decoder(t, erc1155_decode_balance_of_batch, data)
		rng: u64 = 0x55
		for _ in 0 ..< 24 {
			mut := wp_mutate(data, &rng)
			wp_expect_u256_array_decoder(t, erc1155_decode_balance_of_batch, mut)
			delete(mut)
			rng = wp_next(&rng)
		}
		delete(data, context.allocator)
	}
	uri_data, uerr := wp_ref_encode_params(
		[]string{"string"},
		[]abi.Abi_Value{abi.Val_String{value = "ipfs://x/{id}"}},
	)
	testing.expect_value(t, uerr, abi.Error.None)
	if uerr == .None {
		wp_seed_mutations(t, uri_data, wp_check_string_decoder_proc, 0x66, 12)
		delete(uri_data, context.allocator)
	}
}
