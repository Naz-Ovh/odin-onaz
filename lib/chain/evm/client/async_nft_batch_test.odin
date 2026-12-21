package client

import "core:fmt"
import "core:mem"
import "core:strings"
import "core:testing"
import "core:time"
import abi "onaz:chain/evm/abi"
import rpc "onaz:chain/evm/rpc"
import types "onaz:chain/evm/types"

@(private)
Anb_Alias_Buf :: struct #raw_union {
	bytes:    [512]u8,
	accounts: [4]types.Address,
	ids:      [4]types.U256,
}

@(private)
anb_addr :: proc(value: u8) -> types.Address {
	address: types.Address
	for i in 0 ..< len(address) {
		address[i] = value
	}
	return address
}

@(private, require_results)
anb_u256_pattern :: proc(seed: u8) -> types.U256 {
	word: [32]u8
	for i in 0 ..< len(word) {
		word[i] = seed + u8(i * 7)
	}
	return types.u256_from_be_bytes(word)
}

@(private, require_results)
anb_result_wire :: proc(values: []types.U256, allocator := context.allocator) -> ([]u8, abi.Error) {
	items := make([]abi.Abi_Value, len(values), allocator)
	defer delete(items, allocator)
	for value, i in values {
		items[i] = abi.Abi_Value(abi.Val_Uint{value = value})
	}
	uint_elem := abi.Abi_Type(abi.Type_Uint{bits = 256})
	param_types := [1]abi.Abi_Type{abi.Abi_Type(abi.Type_Array{elem = &uint_elem})}
	values_arr := [1]abi.Abi_Value{abi.Abi_Value(abi.Val_Array{items = items})}
	return abi.encode_params(param_types[:], values_arr[:], allocator)
}

@(private, require_results)
anb_json_hex_result :: proc(payload: []u8, allocator := context.allocator) -> string {
	b := strings.builder_make(allocator)
	strings.write_string(&b, `"0x`)
	digits := types.HEX_DIGITS_LOWER
	for value in payload {
		strings.write_byte(&b, digits[value >> 4])
		strings.write_byte(&b, digits[value & 0x0f])
	}
	strings.write_byte(&b, '"')
	return strings.to_string(b)
}

@(private, require_results)
anb_rpc_response :: proc(raw_result: string, id: u64, allocator := context.allocator) -> string {
	b := strings.builder_make(allocator)
	strings.write_string(&b, `{"jsonrpc":"2.0","id":`)
	strings.write_uint(&b, uint(id))
	strings.write_string(&b, `,"result":`)
	strings.write_string(&b, raw_result)
	strings.write_byte(&b, '}')
	return strings.to_string(b)
}

@(private)
anb_mask_dst :: proc(dst: []types.U256, value: types.U256) {
	for i in 0 ..< len(dst) {
		dst[i] = value
	}
}

@(private, require_results)
anb_dst_is :: proc(dst: []types.U256, value: types.U256) -> bool {
	for item in dst {
		if !types.u256_eq(item, value) {
			return false
		}
	}
	return true
}

@(private)
anb_expect_abi_error :: proc(t: ^testing.T, err: Error, want: abi.Error) {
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
anb_expect_client_error :: proc(t: ^testing.T, err: Error, want: Client_Error) {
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

@(private)
anb_compare_request :: proc(
	t: ^testing.T,
	q: ^Async_ERC1155_Balance_Of_Batch_Query,
	sync_data: []u8,
) {
	req := async_erc1155_balance_of_batch_request(q)
	testing.expect(t, req.method == "eth_call" && req.user != nil && req.build != nil)

	s_nft, nerr := rpc.async_session_init(2)
	testing.expect(t, nerr == nil)
	defer rpc.async_session_destroy(&s_nft)
	id_nft, body_nft, berr_nft := async_read_begin(&s_nft, req)
	testing.expect(t, berr_nft == nil)

	s_plain, perr := rpc.async_session_init(2)
	testing.expect(t, perr == nil)
	defer rpc.async_session_destroy(&s_plain)
	plain_q := Async_Call_Query{to = q.token, calldata = sync_data, block = q.block}
	id_plain, body_plain, berr_plain := async_read_begin(&s_plain, async_call_request(&plain_q))
	testing.expect(t, berr_plain == nil)
	testing.expect_value(t, id_nft, id_plain)
	testing.expect_value(t, string(body_nft), string(body_plain))

	s_browser, berr_init := rpc.async_session_init(2)
	testing.expect(t, berr_init == nil)
	defer rpc.async_session_destroy(&s_browser)
	bid, bbody, berr_begin := rpc.async_begin_builder(&s_browser, req.method, req.user, req.build)
	testing.expect(t, berr_begin == nil)
	testing.expect_value(t, bid, id_nft)
	testing.expect_value(t, string(bbody), string(body_nft))

	async_read_test_delete_bytes(body_nft)
	async_read_test_delete_bytes(body_plain)
	async_read_test_delete_bytes(bbody)
}

@(test)
test_async_nft_batch_request_wire_parity_and_blocks :: proc(t: ^testing.T) {
	token := must_addr(ANVIL1_HEX)
	accounts := [3]types.Address{anb_addr(0x11), anb_addr(0x22), must_addr(ANVIL0_HEX)}
	ids := [3]types.U256{
		types.u256_from_u64(0),
		types.u256_from_u64(7),
		anb_u256_pattern(0x80),
	}
	vectors := [?]struct {
		accounts: []types.Address,
		ids:      []types.U256,
		block:    rpc.Block_Tag,
	}{
		{nil, nil, nil},
		{accounts[:1], ids[:1], rpc.Block_Tag_Name.Pending},
		{accounts[:], ids[:], rpc.Block_Tag(u64(42))},
	}
	buf: [1024]u8
	for vector in vectors {
		sync_data, serr := erc1155_balance_of_batch_calldata(
			vector.accounts, vector.ids, context.allocator,
		)
		testing.expect(t, serr == nil)
		if serr != nil {
			continue
		}
		required, rerr := async_erc1155_balance_of_batch_required_bytes(
			vector.accounts, vector.ids,
		)
		testing.expect(t, rerr == nil)
		if rerr == nil {
			testing.expect_value(t, required, len(sync_data))
			out, oerr := async_erc1155_balance_of_batch_calldata_buf(
				vector.accounts, vector.ids, buf[:required],
			)
			testing.expect(t, oerr == nil)
			if oerr == nil {
				testing.expect_value(t, len(out), required)
				testing.expect_value(t, string(out), string(sync_data))
			}
			q := Async_ERC1155_Balance_Of_Batch_Query{
				token    = token,
				accounts = vector.accounts,
				ids      = vector.ids,
				block    = vector.block,
			}
			anb_compare_request(t, &q, sync_data)
		}
		delete(sync_data, context.allocator)
	}
}

@(test)
test_async_nft_batch_encode_errors_count_and_dst_bounds :: proc(t: ^testing.T) {
	token := must_addr(ANVIL1_HEX)
	accounts := [2]types.Address{anb_addr(0x11), anb_addr(0x22)}
	ids := [2]types.U256{types.u256_from_u64(1), types.u256_from_u64(2)}
	required, rerr := async_erc1155_balance_of_batch_required_bytes(accounts[:], ids[:])
	testing.expect(t, rerr == nil && required == 132 + 64 * 2)

	_, unequal := async_erc1155_balance_of_batch_required_bytes(accounts[:1], ids[:])
	anb_expect_client_error(t, unequal, .Invalid_Params)
	_, neg := async_erc1155_balance_of_batch_required_bytes_for(-1)
	anb_expect_abi_error(t, neg, .Out_Of_Range)
	_, overflow := async_erc1155_balance_of_batch_required_bytes_for(max(int))
	anb_expect_abi_error(t, overflow, .Out_Of_Range)
	empty_len, eerr := async_erc1155_balance_of_batch_required_bytes_for(0)
	testing.expect(t, eerr == nil && empty_len == 132)

	dst: [320]u8
	for i in 0 ..< len(dst) {
		dst[i] = 0xa5
	}
	_, short := async_erc1155_balance_of_batch_calldata_buf(
		accounts[:], ids[:], dst[:required - 1],
	)
	anb_expect_abi_error(t, short, .Buffer_Too_Small)
	for value in dst {
		testing.expect_value(t, value, u8(0xa5))
	}
	out, ok := async_erc1155_balance_of_batch_calldata_buf(
		accounts[:], ids[:], dst[:required + 16],
	)
	testing.expect(t, ok == nil && len(out) == required)
	for i in required ..< len(dst) {
		testing.expect_value(t, dst[i], u8(0xa5))
	}

	bad_q := Async_ERC1155_Balance_Of_Batch_Query{
		token = token, accounts = accounts[:1], ids = ids[:], block = rpc.Block_Tag_Name.Latest,
	}
	bad_req := async_erc1155_balance_of_batch_request(&bad_q)
	testing.expect(t, bad_req.method == "" && bad_req.user == nil && bad_req.build == nil)
	s, ierr := rpc.async_session_init(2)
	testing.expect(t, ierr == nil)
	defer rpc.async_session_destroy(&s)
	_, _, berr := async_read_begin(&s, async_erc1155_balance_of_batch_request(&bad_q))
	anb_expect_client_error(t, berr, .Invalid_Params)
	testing.expect_value(t, rpc.async_session_len(&s), 0)

	// Destination aliases inputs must reject before writes.
	buf: Anb_Alias_Buf
	buf.accounts[0] = anb_addr(0x33)
	buf.accounts[1] = anb_addr(0x44)
	sep_ids := [2]types.U256{types.u256_from_u64(3), types.u256_from_u64(4)}
	saved_a0 := buf.accounts[0]
	saved_a1 := buf.accounts[1]
	_, alias_accounts := async_erc1155_balance_of_batch_calldata_buf(
		buf.accounts[:2], sep_ids[:], buf.bytes[:required],
	)
	anb_expect_client_error(t, alias_accounts, .Invalid_Params)
	testing.expect(t, buf.accounts[0] == saved_a0 && buf.accounts[1] == saved_a1)

	sep_accounts := accounts
	buf.ids[0] = types.u256_from_u64(5)
	buf.ids[1] = types.u256_from_u64(6)
	saved_i0 := buf.ids[0]
	saved_i1 := buf.ids[1]
	_, alias_ids := async_erc1155_balance_of_batch_calldata_buf(
		sep_accounts[:], buf.ids[:2], buf.bytes[:required],
	)
	anb_expect_client_error(t, alias_ids, .Invalid_Params)
	testing.expect(t, types.u256_eq(buf.ids[0], saved_i0) && types.u256_eq(buf.ids[1], saved_i1))
}

@(test)
test_async_nft_batch_stale_ids_and_query_preservation :: proc(t: ^testing.T) {
	token := must_addr(ANVIL1_HEX)
	accounts := [2]types.Address{anb_addr(0x11), anb_addr(0x22)}
	ids := [2]types.U256{types.u256_from_u64(5), types.u256_from_u64(6)}
	q := Async_ERC1155_Balance_Of_Batch_Query{
		token    = token,
		accounts = accounts[:],
		ids      = ids[:],
		block    = rpc.Block_Tag_Name.Latest,
	}
	values := [2]types.U256{types.u256_from_u64(100), anb_u256_pattern(0x55)}
	wire, werr := anb_result_wire(values[:], context.allocator)
	testing.expect(t, werr == abi.Error.None)
	if werr != .None {
		return
	}
	defer delete(wire, context.allocator)
	raw := anb_json_hex_result(wire, context.allocator)
	defer async_read_test_delete_string(raw)
	response := anb_rpc_response(raw, 1, context.allocator)
	defer async_read_test_delete_string(response)

	s, ierr := rpc.async_session_init(2)
	testing.expect(t, ierr == nil)
	defer rpc.async_session_destroy(&s)
	id, body, berr := async_read_begin(&s, async_erc1155_balance_of_batch_request(&q))
	testing.expect(t, berr == nil && id == 1)
	async_read_test_delete_bytes(body)

	sentinel := types.u256_from_u64(909)
	dst: [3]types.U256
	anb_mask_dst(dst[:], sentinel)
	bad_q := q
	bad_q.ids = ids[:1]
	got_bad, bad_err := async_erc1155_balance_of_batch_result(&bad_q, raw, dst[:])
	anb_expect_client_error(t, bad_err, .Invalid_Params)
	testing.expect(t, len(got_bad) == 0 && anb_dst_is(dst[:], sentinel))
	testing.expect_value(t, rpc.async_session_len(&s), 1)

	result_raw, cerr := async_read_complete(&s, id, response)
	testing.expect(t, cerr == nil)
	if cerr == nil {
		got, derr := async_erc1155_balance_of_batch_result(&q, result_raw, dst[:])
		testing.expect(t, derr == nil && len(got) == 2)
		if derr == nil {
			for i in 0 ..< 2 {
				testing.expect(t, types.u256_eq(got[i], values[i]))
			}
			testing.expect(t, types.u256_eq(dst[2], sentinel))
		}
		async_read_test_delete_string(result_raw)
	}
	testing.expect_value(t, rpc.async_session_len(&s), 0)

	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	ta := mem.tracking_allocator(&track)
	stale_raw, stale_err := async_read_complete(&s, id, response, ta)
	testing.expect(t, len(stale_raw) == 0)
	if e, ok := stale_err.(rpc.Transport_Error); !ok || e != .Not_Found {
		testing.expect(t, false)
	}
	_, wrong_err := async_read_complete(&s, id + 99, response, ta)
	if e, ok := wrong_err.(rpc.Transport_Error); !ok || e != .Not_Found {
		testing.expect(t, false)
	}
	testing.expect_value(t, len(track.allocation_map), 0)
	testing.expect_value(t, track.current_memory_allocated, i64(0))

	id2, body2, berr2 := async_read_begin(&s, async_erc1155_balance_of_batch_request(&q))
	testing.expect(t, berr2 == nil && id2 == 2)
	async_read_test_delete_bytes(body2)
	testing.expect(t, rpc.async_cancel(&s, id2))
	_, cancel_err := async_read_complete(&s, id2, response, ta)
	if e, ok := cancel_err.(rpc.Transport_Error); !ok || e != .Not_Found {
		testing.expect(t, false)
	}
	testing.expect_value(t, len(track.allocation_map), 0)

	len_before := rpc.async_session_len(&s)
	_, _, bad_begin := async_read_begin(&s, async_erc1155_balance_of_batch_request(&bad_q))
	anb_expect_client_error(t, bad_begin, .Invalid_Params)
	testing.expect_value(t, rpc.async_session_len(&s), len_before)
}

@(test)
test_async_nft_batch_oom_paths :: proc(t: ^testing.T) {
	token := must_addr(ANVIL1_HEX)
	accounts := [2]types.Address{anb_addr(0x11), anb_addr(0x22)}
	ids := [2]types.U256{types.u256_from_u64(5), types.u256_from_u64(6)}
	q := Async_ERC1155_Balance_Of_Batch_Query{
		token    = token,
		accounts = accounts[:],
		ids      = ids[:],
		block    = rpc.Block_Tag_Name.Latest,
	}
	req := async_erc1155_balance_of_batch_request(&q)

	saw_req_fail := false
	saw_req_ok := false
	for fail_at in 0 ..< 20 {
		s, ierr := rpc.async_session_init(2, context.allocator)
		testing.expect(t, ierr == nil)
		track: mem.Tracking_Allocator
		mem.tracking_allocator_init(&track, context.allocator)
		state := Async_Read_Test_Alloc_State{
			backing = mem.tracking_allocator(&track),
			fail_at = fail_at,
		}
		alloc := make_counting_allocator(&state)
		id, body, berr := async_read_begin(&s, req, alloc)
		if berr != nil {
			saw_req_fail = true
			testing.expect_value(t, len(body), 0)
			testing.expect_value(t, rpc.async_session_len(&s), 0)
		} else {
			saw_req_ok = true
			testing.expect_value(t, id, u64(1))
			delete(body, alloc)
			testing.expect(t, rpc.async_cancel(&s, id))
		}
		testing.expect_value(t, len(track.allocation_map), 0)
		testing.expect_value(t, track.current_memory_allocated, i64(0))
		testing.expect_value(t, len(track.bad_free_array), 0)
		mem.tracking_allocator_destroy(&track)
		rpc.async_session_destroy(&s)
	}
	testing.expect(t, saw_req_fail && saw_req_ok)

	values := [2]types.U256{anb_u256_pattern(0x70), anb_u256_pattern(0x80)}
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

	saw_escape_fail := false
	saw_escape_ok := false
	dst: [2]types.U256
	sentinel := types.u256_from_u64(909)
	anb_mask_dst(dst[:], sentinel)
	for fail_at in 0 ..< 8 {
		track: mem.Tracking_Allocator
		mem.tracking_allocator_init(&track, context.allocator)
		state := Async_Read_Test_Alloc_State{
			backing = mem.tracking_allocator(&track),
			fail_at = fail_at,
		}
		alloc := make_counting_allocator(&state)
		got, err := async_erc1155_balance_of_batch_result(
			&q, escaped_raw, dst[:], alloc,
		)
		if err != nil {
			saw_escape_fail = true
			testing.expect(t, len(got) == 0 && anb_dst_is(dst[:], sentinel))
			if fail_at == 0 && !is_decode_error(err, .Allocation_Failed) {
				testing.expect(t, false)
			}
		} else {
			saw_escape_ok = true
			testing.expect(t, len(got) == 2 && types.u256_eq(dst[0], values[0]))
		}
		testing.expect_value(t, len(track.allocation_map), 0)
		testing.expect_value(t, track.current_memory_allocated, i64(0))
		testing.expect_value(t, len(track.bad_free_array), 0)
		mem.tracking_allocator_destroy(&track)
	}
	testing.expect(t, saw_escape_fail && saw_escape_ok)
}

@(test)
test_async_nft_batch_measure_and_zero_alloc :: proc(t: ^testing.T) {
	ITEM_COUNT :: 32
	accounts: [ITEM_COUNT]types.Address
	ids: [ITEM_COUNT]types.U256
	for i in 0 ..< ITEM_COUNT {
		accounts[i] = anb_addr(u8(i + 1))
		ids[i] = types.u256_from_u64(u64(i * 17 + 1))
	}
	token := must_addr(ANVIL1_HEX)
	q := Async_ERC1155_Balance_Of_Batch_Query{
		token    = token,
		accounts = accounts[:],
		ids      = ids[:],
		block    = rpc.Block_Tag_Name.Latest,
	}
	wire, werr := anb_result_wire(ids[:], context.allocator)
	testing.expect(t, werr == abi.Error.None)
	if werr != .None {
		return
	}
	defer delete(wire, context.allocator)
	raw := anb_json_hex_result(wire, context.allocator)
	defer async_read_test_delete_string(raw)

	calldata_buf: [4096]u8
	dst: [ITEM_COUNT]types.U256
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	ta := mem.tracking_allocator(&track)
	old := context.allocator
	context.allocator = ta
	iters := 1000
	encode_sink := 0
	decode_sink := 0
	start := time.tick_now()
	for _ in 0 ..< iters {
		out, err := async_erc1155_balance_of_batch_calldata_buf(
			accounts[:], ids[:], calldata_buf[:],
		)
		if err != nil {
			testing.expect(t, false)
		}
		encode_sink += len(out)
	}
	encode_ns := time.duration_seconds(time.tick_since(start)) * 1.0e9 / f64(iters)
	start = time.tick_now()
	for _ in 0 ..< iters {
		got, err := async_erc1155_balance_of_batch_result(&q, raw, dst[:])
		if err != nil {
			testing.expect(t, false)
		}
		decode_sink += len(got)
	}
	decode_ns := time.duration_seconds(time.tick_since(start)) * 1.0e9 / f64(iters)
	allocations := track.total_allocation_count
	context.allocator = old
	testing.expect_value(t, encode_sink, iters * (132 + 64 * ITEM_COUNT))
	testing.expect_value(t, decode_sink, iters * ITEM_COUNT)
	testing.expect_value(t, allocations, i64(0))
	testing.expect_value(t, len(track.allocation_map), 0)
	testing.expect_value(t, track.current_memory_allocated, i64(0))
	testing.expect_value(t, len(track.bad_free_array), 0)
	fmt.printfln(
		"async nft batch measure: count=%d iters=%d calldata=%d result_wire=%d encode_ns_op=%.1f decode_ns_op=%.1f allocs=%d",
		ITEM_COUNT,
		iters,
		132 + 64 * ITEM_COUNT,
		len(wire),
		encode_ns,
		decode_ns,
		allocations,
	)
}
