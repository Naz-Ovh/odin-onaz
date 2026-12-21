package client

import "core:mem"
import "core:strings"
import "core:testing"
import abi "onaz:chain/evm/abi"
import rpc "onaz:chain/evm/rpc"
import types "onaz:chain/evm/types"

@(private)
anb_expect_result_abi_error :: proc(
	t: ^testing.T,
	q: ^Async_ERC1155_Balance_Of_Batch_Query,
	raw: string,
	dst: []types.U256,
	sentinel: types.U256,
	want: abi.Error,
) {
	anb_mask_dst(dst, sentinel)
	got, err := async_erc1155_balance_of_batch_result(q, raw, dst)
	anb_expect_abi_error(t, err, want)
	testing.expect(t, len(got) == 0 && anb_dst_is(dst, sentinel))
}

@(private)
anb_expect_result_decode_error :: proc(
	t: ^testing.T,
	q: ^Async_ERC1155_Balance_Of_Batch_Query,
	raw: string,
	dst: []types.U256,
	sentinel: types.U256,
	want: rpc.Decode_Error,
) {
	anb_mask_dst(dst, sentinel)
	got, err := async_erc1155_balance_of_batch_result(q, raw, dst)
	testing.expect(t, len(got) == 0 && is_decode_error(err, want))
	testing.expect(t, anb_dst_is(dst, sentinel))
}

@(private)
anb_expect_result_client_error :: proc(
	t: ^testing.T,
	q: ^Async_ERC1155_Balance_Of_Batch_Query,
	raw: string,
	dst: []types.U256,
	sentinel: types.U256,
	want: Client_Error,
) {
	anb_mask_dst(dst, sentinel)
	got, err := async_erc1155_balance_of_batch_result(q, raw, dst)
	anb_expect_client_error(t, err, want)
	testing.expect(t, len(got) == 0 && anb_dst_is(dst, sentinel))
}

@(test)
test_async_nft_batch_result_valid_sync_parity_and_zero_alloc :: proc(t: ^testing.T) {
	token := must_addr(ANVIL1_HEX)
	accounts := [3]types.Address{anb_addr(0x11), anb_addr(0x22), anb_addr(0x33)}
	ids := [3]types.U256{types.u256_from_u64(1), types.u256_from_u64(2), types.u256_from_u64(3)}
	values := [3]types.U256{
		types.u256_from_u64(0),
		anb_u256_pattern(0x40),
		anb_u256_pattern(0xf0),
	}
	counts := [3]int{0, 1, 3}
	sentinel := types.u256_from_u64(909)
	for count in counts {
		q := Async_ERC1155_Balance_Of_Batch_Query{
			token    = token,
			accounts = accounts[:count],
			ids      = ids[:count],
			block    = rpc.Block_Tag_Name.Latest,
		}
		wire, werr := anb_result_wire(values[:count], context.allocator)
		testing.expect(t, werr == abi.Error.None)
		if werr != .None {
			continue
		}
		sync_values, serr := erc1155_decode_balance_of_batch(wire, context.allocator)
		testing.expect(t, serr == nil && len(sync_values) == count)
		if serr == nil {
			for i in 0 ..< count {
				testing.expect(t, types.u256_eq(sync_values[i], values[i]))
			}
			if len(sync_values) > 0 {
				delete(sync_values, context.allocator)
			}
		}
		raw := anb_json_hex_result(wire, context.allocator)
		dst: [4]types.U256
		anb_mask_dst(dst[:], sentinel)
		track: mem.Tracking_Allocator
		mem.tracking_allocator_init(&track, context.allocator)
		ta := mem.tracking_allocator(&track)
		got, derr := async_erc1155_balance_of_batch_result(&q, raw, dst[:], ta)
		testing.expect(t, derr == nil && len(got) == count)
		if derr == nil {
			for i in 0 ..< count {
				testing.expect(t, types.u256_eq(got[i], values[i]))
			}
			if count > 0 {
				testing.expect(t, raw_data(got) == raw_data(dst[:]))
				testing.expect(t, types.u256_eq(dst[3], sentinel))
			}
		}
		testing.expect_value(t, track.total_allocation_count, i64(0))
		testing.expect_value(t, len(track.allocation_map), 0)
		testing.expect_value(t, track.current_memory_allocated, i64(0))
		testing.expect_value(t, len(track.bad_free_array), 0)
		mem.tracking_allocator_destroy(&track)
		async_read_test_delete_string(raw)
		delete(wire, context.allocator)
	}
}

@(test)
test_async_nft_batch_result_hex_and_header_errors :: proc(t: ^testing.T) {
	token := must_addr(ANVIL1_HEX)
	accounts := [2]types.Address{anb_addr(0x11), anb_addr(0x22)}
	ids := [2]types.U256{types.u256_from_u64(1), types.u256_from_u64(2)}
	q := Async_ERC1155_Balance_Of_Batch_Query{
		token    = token,
		accounts = accounts[:],
		ids      = ids[:],
		block    = rpc.Block_Tag_Name.Latest,
	}
	values := [2]types.U256{anb_u256_pattern(0x11), anb_u256_pattern(0x22)}
	wire, werr := anb_result_wire(values[:], context.allocator)
	testing.expect(t, werr == abi.Error.None)
	if werr != .None {
		return
	}
	defer delete(wire, context.allocator)
	dst: [2]types.U256
	sentinel := types.u256_from_u64(909)

	anb_expect_result_decode_error(t, &q, `null`, dst[:], sentinel, .Wrong_Type)
	inner_buf: [64]u8
	bad_hex_cases := [?]string{"0x123", "0xzz", "1234"}
	for inner in bad_hex_cases {
		raw, ok := quote_json_string(inner_buf[:], inner)
		testing.expect(t, ok)
		anb_expect_result_decode_error(t, &q, raw, dst[:], sentinel, .Invalid_Hex)
	}
	empty_raw, empty_ok := quote_json_string(inner_buf[:], "0x")
	testing.expect(t, empty_ok)
	anb_expect_result_abi_error(t, &q, empty_raw, dst[:], sentinel, .Input_Too_Short)

	short_buf: [31]u8
	short_raw := anb_json_hex_result(short_buf[:], context.allocator)
	anb_expect_result_abi_error(t, &q, short_raw, dst[:], sentinel, .Input_Too_Short)
	async_read_test_delete_string(short_raw)

	offset_buf: [32]u8
	nft_wire_write_u64(offset_buf[:], 0, 32)
	offset_raw := anb_json_hex_result(offset_buf[:], context.allocator)
	anb_expect_result_abi_error(t, &q, offset_raw, dst[:], sentinel, .Input_Too_Short)
	async_read_test_delete_string(offset_raw)

	bad_offset := make([]u8, len(wire), context.allocator)
	defer delete(bad_offset, context.allocator)
	copy(bad_offset, wire)
	nft_wire_write_u64(bad_offset, 0, 64)
	bad_offset_raw := anb_json_hex_result(bad_offset, context.allocator)
	anb_expect_result_abi_error(t, &q, bad_offset_raw, dst[:], sentinel, .Invalid_Offset)
	async_read_test_delete_string(bad_offset_raw)
	copy(bad_offset, wire)
	bad_offset[0] = 1
	bad_pad_raw := anb_json_hex_result(bad_offset, context.allocator)
	anb_expect_result_abi_error(t, &q, bad_pad_raw, dst[:], sentinel, .Invalid_Offset)
	async_read_test_delete_string(bad_pad_raw)
}

@(test)
test_async_nft_batch_result_count_length_and_capacity_errors :: proc(t: ^testing.T) {
	token := must_addr(ANVIL1_HEX)
	accounts := [2]types.Address{anb_addr(0x11), anb_addr(0x22)}
	ids := [2]types.U256{types.u256_from_u64(1), types.u256_from_u64(2)}
	q := Async_ERC1155_Balance_Of_Batch_Query{
		token    = token,
		accounts = accounts[:],
		ids      = ids[:],
		block    = rpc.Block_Tag_Name.Latest,
	}
	values := [2]types.U256{anb_u256_pattern(0x31), anb_u256_pattern(0x42)}
	wire, werr := anb_result_wire(values[:], context.allocator)
	testing.expect(t, werr == abi.Error.None)
	if werr != .None {
		return
	}
	defer delete(wire, context.allocator)
	raw := anb_json_hex_result(wire, context.allocator)
	defer async_read_test_delete_string(raw)
	sentinel := types.u256_from_u64(909)
	dst: [2]types.U256

	one_wire, one_err := anb_result_wire(values[:1], context.allocator)
	testing.expect(t, one_err == abi.Error.None)
	if one_err == .None {
		defer delete(one_wire, context.allocator)
		one_raw := anb_json_hex_result(one_wire, context.allocator)
		anb_expect_result_abi_error(t, &q, one_raw, dst[:], sentinel, .Invalid_Length)
		async_read_test_delete_string(one_raw)
	}

	bad_count := make([]u8, len(wire), context.allocator)
	defer delete(bad_count, context.allocator)
	copy(bad_count, wire)
	bad_count[32] = 1
	bad_count_raw := anb_json_hex_result(bad_count, context.allocator)
	anb_expect_result_abi_error(t, &q, bad_count_raw, dst[:], sentinel, .Invalid_Length)
	async_read_test_delete_string(bad_count_raw)

	truncated := make([]u8, len(wire) - 1, context.allocator)
	defer delete(truncated, context.allocator)
	copy(truncated, wire[:len(wire) - 1])
	truncated_raw := anb_json_hex_result(truncated, context.allocator)
	anb_expect_result_abi_error(t, &q, truncated_raw, dst[:], sentinel, .Input_Too_Short)
	async_read_test_delete_string(truncated_raw)

	trailing := make([]u8, len(wire) + 1, context.allocator)
	defer delete(trailing, context.allocator)
	copy(trailing, wire)
	trailing[len(wire)] = 0
	trailing_raw := anb_json_hex_result(trailing, context.allocator)
	anb_expect_result_abi_error(t, &q, trailing_raw, dst[:], sentinel, .Invalid_Length)
	async_read_test_delete_string(trailing_raw)

	small_dst: [1]types.U256
	anb_mask_dst(small_dst[:], sentinel)
	got, small_err := async_erc1155_balance_of_batch_result(&q, raw, small_dst[:])
	anb_expect_abi_error(t, small_err, .Buffer_Too_Small)
	testing.expect(t, len(got) == 0 && anb_dst_is(small_dst[:], sentinel))
}

@(test)
test_async_nft_batch_result_rejects_aliases_before_writes :: proc(t: ^testing.T) {
	token := must_addr(ANVIL1_HEX)
	accounts := [2]types.Address{anb_addr(0x11), anb_addr(0x22)}
	ids := [2]types.U256{types.u256_from_u64(1), types.u256_from_u64(2)}
	values := [2]types.U256{anb_u256_pattern(0x51), anb_u256_pattern(0x62)}
	wire, werr := anb_result_wire(values[:], context.allocator)
	testing.expect(t, werr == abi.Error.None)
	if werr != .None {
		return
	}
	defer delete(wire, context.allocator)
	raw := anb_json_hex_result(wire, context.allocator)
	defer async_read_test_delete_string(raw)

	// Destination aliases q.ids.
	buf: Anb_Alias_Buf
	buf.ids[0] = types.u256_from_u64(11)
	buf.ids[1] = types.u256_from_u64(12)
	saved_i0 := buf.ids[0]
	saved_i1 := buf.ids[1]
	id_alias_q := Async_ERC1155_Balance_Of_Batch_Query{
		token = token, accounts = accounts[:], ids = buf.ids[:2], block = rpc.Block_Tag_Name.Latest,
	}
	got_i, err_i := async_erc1155_balance_of_batch_result(&id_alias_q, raw, buf.ids[:2])
	anb_expect_client_error(t, err_i, .Invalid_Params)
	testing.expect(t, len(got_i) == 0 && types.u256_eq(buf.ids[0], saved_i0) && types.u256_eq(buf.ids[1], saved_i1))

	// Destination aliases q.accounts.
	buf = {}
	acc_alias := mem.slice_data_cast([]types.Address, buf.bytes[:2 * size_of(types.Address)])
	acc_alias[0] = anb_addr(0x71)
	acc_alias[1] = anb_addr(0x72)
	saved_a0 := acc_alias[0]
	saved_a1 := acc_alias[1]
	acc_alias_q := Async_ERC1155_Balance_Of_Batch_Query{
		token = token, accounts = acc_alias, ids = ids[:], block = rpc.Block_Tag_Name.Latest,
	}
	dst_over_acc := mem.slice_data_cast([]types.U256, buf.bytes[:2 * size_of(types.U256)])
	got_a, err_a := async_erc1155_balance_of_batch_result(&acc_alias_q, raw, dst_over_acc)
	anb_expect_client_error(t, err_a, .Invalid_Params)
	testing.expect(t, len(got_a) == 0 && acc_alias[0] == saved_a0 && acc_alias[1] == saved_a1)

	// Destination aliases the raw JSON result text.
	buf = {}
	for i in 0 ..< len(raw) {
		buf.bytes[i] = raw[i]
	}
	raw_alias := string(buf.bytes[:len(raw)])
	plain_q := Async_ERC1155_Balance_Of_Batch_Query{
		token = token, accounts = accounts[:], ids = ids[:], block = rpc.Block_Tag_Name.Latest,
	}
	dst_over_raw := mem.slice_data_cast([]types.U256, buf.bytes[:2 * size_of(types.U256)])
	got_r, err_r := async_erc1155_balance_of_batch_result(&plain_q, raw_alias, dst_over_raw)
	anb_expect_client_error(t, err_r, .Invalid_Params)
	testing.expect(t, len(got_r) == 0 && string(buf.bytes[:len(raw)]) == raw)
}

@(test)
test_async_nft_batch_result_escaped_json_and_cleanup :: proc(t: ^testing.T) {
	token := must_addr(ANVIL1_HEX)
	accounts := [2]types.Address{anb_addr(0x11), anb_addr(0x22)}
	ids := [2]types.U256{types.u256_from_u64(1), types.u256_from_u64(2)}
	q := Async_ERC1155_Balance_Of_Batch_Query{
		token    = token,
		accounts = accounts[:],
		ids      = ids[:],
		block    = rpc.Block_Tag_Name.Latest,
	}
	values := [2]types.U256{anb_u256_pattern(0x81), anb_u256_pattern(0x92)}
	wire, werr := anb_result_wire(values[:], context.allocator)
	testing.expect(t, werr == abi.Error.None)
	if werr != .None {
		return
	}
	defer delete(wire, context.allocator)
	raw := anb_json_hex_result(wire, context.allocator)
	defer async_read_test_delete_string(raw)
	escaped_builder := strings.builder_make(context.allocator)
	defer strings.builder_destroy(&escaped_builder)
	strings.write_string(&escaped_builder, `"\u0030`)
	strings.write_string(&escaped_builder, raw[2:])
	escaped_raw := strings.to_string(escaped_builder)

	dst: [2]types.U256
	sentinel := types.u256_from_u64(909)
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	ta := mem.tracking_allocator(&track)
	got, err := async_erc1155_balance_of_batch_result(&q, escaped_raw, dst[:], ta)
	testing.expect(t, err == nil && len(got) == 2)
	if err == nil {
		for i in 0 ..< 2 {
			testing.expect(t, types.u256_eq(got[i], values[i]))
		}
	}
	testing.expect(t, track.total_allocation_count > 0)
	testing.expect_value(t, len(track.allocation_map), 0)
	testing.expect_value(t, track.current_memory_allocated, i64(0))
	testing.expect_value(t, len(track.bad_free_array), 0)

	anb_mask_dst(dst[:], sentinel)
	_, bad_err := async_erc1155_balance_of_batch_result(&q, `"\q"`, dst[:], ta)
	if !is_decode_error(bad_err, .Invalid_Json) {
		testing.expect(t, false)
	}
	testing.expect(t, anb_dst_is(dst[:], sentinel))
}
