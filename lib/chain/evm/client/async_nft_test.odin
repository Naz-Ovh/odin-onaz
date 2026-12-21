package client

import "core:mem"
import "core:strings"
import "core:testing"
import abi "onaz:chain/evm/abi"
import rpc "onaz:chain/evm/rpc"
import types "onaz:chain/evm/types"

@(private)
asynft_expect_decode_error :: proc(t: ^testing.T, err: Error, want: rpc.Decode_Error) {
	de, ok := err.(rpc.Decode_Error)
	testing.expect(t, ok && de == want)
}

@(private)
asynft_expect_types_error :: proc(t: ^testing.T, err: Error, want: types.Error) {
	te, ok := err.(types.Error)
	testing.expect(t, ok && te == want)
}

@(private)
asynft_expect_abi_error :: proc(t: ^testing.T, err: Error, want: abi.Error) {
	ae, ok := err.(abi.Error)
	testing.expect(t, ok && ae == want)
}

@(private)
asynft_expect_transport_error :: proc(t: ^testing.T, err: Error, want: rpc.Transport_Error) {
	te, ok := err.(rpc.Transport_Error)
	testing.expect(t, ok && te == want)
}

@(private, require_results)
asynft_word_json :: proc(
	word: []u8,
	hex_buf: []u8,
	json_buf: []u8,
) -> (raw: string, ok: bool) {
	if len(word) != 32 || len(hex_buf) < 66 {
		return "", false
	}
	hex_buf[0] = '0'
	hex_buf[1] = 'x'
	n, herr := types.hex_encode_buf(word, hex_buf[2:])
	if herr != .None || n != 64 {
		return "", false
	}
	return quote_json_string(json_buf, string(hex_buf[:66]))
}

@(private)
asynft_compare_request :: proc(
	t: ^testing.T,
	req: Async_Read_Request,
	token: types.Address,
	calldata: []u8,
	block: rpc.Block_Tag,
) {
	s_nft, nerr := rpc.async_session_init(2)
	testing.expect(t, nerr == nil)
	defer rpc.async_session_destroy(&s_nft)
	s_plain, perr := rpc.async_session_init(2)
	testing.expect(t, perr == nil)
	defer rpc.async_session_destroy(&s_plain)

	state_nft := Async_Read_Test_Alloc_State{backing = context.allocator, fail_at = -1}
	id_nft, body_nft, berr_nft := async_read_begin(
		&s_nft, req, make_counting_allocator(&state_nft),
	)
	plain_q := Async_Call_Query{to = token, calldata = calldata, block = block}
	state_plain := Async_Read_Test_Alloc_State{backing = context.allocator, fail_at = -1}
	id_plain, body_plain, berr_plain := async_read_begin(
		&s_plain, async_call_request(&plain_q), make_counting_allocator(&state_plain),
	)
	testing.expect(t, berr_nft == nil && berr_plain == nil)
	testing.expect_value(t, id_nft, id_plain)
	testing.expect_value(t, string(body_nft), string(body_plain))
	testing.expect_value(t, state_nft.alloc_count, state_plain.alloc_count)
	testing.expect(t, state_nft.alloc_count > 0)

	s_browser, berr_init := rpc.async_session_init(2)
	testing.expect(t, berr_init == nil)
	defer rpc.async_session_destroy(&s_browser)
	state_browser := Async_Read_Test_Alloc_State{backing = context.allocator, fail_at = -1}
	bid, bbody, berr_begin := rpc.async_begin_builder(
		&s_browser, req.method, req.user, req.build, make_counting_allocator(&state_browser),
	)
	testing.expect(t, berr_begin == nil && bid == id_nft)
	testing.expect_value(t, string(bbody), string(body_nft))
	testing.expect_value(t, state_browser.alloc_count, state_nft.alloc_count)
	async_read_test_delete_bytes(bbody)
	async_read_test_delete_bytes(body_nft)
	async_read_test_delete_bytes(body_plain)
}

@(test)
test_async_nft_erc721_request_wire_parity :: proc(t: ^testing.T) {
	token := must_addr(ANVIL1_HEX)
	owner := must_addr(ANVIL0_HEX)
	operator := must_addr(ANVIL1_HEX)
	token_id := types.u256_from_u64(42)
	hex_buf: [256]u8

	owned, oerr := erc721_owner_of_calldata(token_id, context.allocator)
	testing.expect(t, oerr == nil)
	if oerr == nil {
		defer delete(owned, context.allocator)
		q := Async_ERC721_Owner_Query{token = token, token_id = token_id}
		asynft_compare_request(t, async_erc721_owner_request(&q), token, owned, nil)
	}

	owned, oerr = erc721_balance_of_calldata(owner, context.allocator)
	testing.expect(t, oerr == nil)
	if oerr == nil {
		defer delete(owned, context.allocator)
		q := Async_ERC721_Balance_Query{
			token = token, owner = owner, block = rpc.Block_Tag(u64(0)),
		}
		asynft_compare_request(t, async_erc721_balance_request(&q), token, owned, q.block)
	}

	get_data, gerr := erc721_get_approved_calldata_buf(token_id, hex_buf[:])
	testing.expect(t, gerr == nil)
	if gerr == nil {
		q := Async_ERC721_Get_Approved_Query{token = token, token_id = token_id}
		asynft_compare_request(t, async_erc721_get_approved_request(&q), token, get_data, nil)
	}

	is_data, ierr := erc721_is_approved_for_all_calldata_buf(owner, operator, hex_buf[:])
	testing.expect(t, ierr == nil)
	if ierr == nil {
		q := Async_ERC721_Is_Approved_For_All_Query{
			token = token, owner = owner, operator = operator,
		}
		asynft_compare_request(
			t, async_erc721_is_approved_for_all_request(&q), token, is_data, nil,
		)
	}
}

@(test)
test_async_nft_erc1155_request_wire_parity :: proc(t: ^testing.T) {
	token := must_addr(ANVIL1_HEX)
	owner := must_addr(ANVIL0_HEX)
	operator := must_addr(ANVIL1_HEX)
	id := types.u256_from_u64(7)
	buf: [68]u8

	owned, berr := erc1155_balance_of_calldata(owner, id, context.allocator)
	testing.expect(t, berr == nil)
	if berr == nil {
		defer delete(owned, context.allocator)
		q := Async_ERC1155_Balance_Query{
			token = token, owner = owner, id = id, block = rpc.Block_Tag_Name.Pending,
		}
		asynft_compare_request(
			t, async_erc1155_balance_request(&q), token, owned, q.block,
		)
	}

	is_data, ierr := erc1155_is_approved_for_all_calldata_buf(owner, operator, buf[:])
	testing.expect(t, ierr == nil)
	if ierr == nil {
		q := Async_ERC1155_Is_Approved_For_All_Query{
			token = token, owner = owner, operator = operator,
		}
		asynft_compare_request(
			t, async_erc1155_is_approved_for_all_request(&q), token, is_data, nil,
		)
	}
}

@(test)
test_async_nft_nil_and_empty_descriptors :: proc(t: ^testing.T) {
	nil_reqs := [6]Async_Read_Request{
		async_erc721_owner_request(nil),
		async_erc721_balance_request(nil),
		async_erc721_get_approved_request(nil),
		async_erc721_is_approved_for_all_request(nil),
		async_erc1155_balance_request(nil),
		async_erc1155_is_approved_for_all_request(nil),
	}
	for req in nil_reqs {
		testing.expect(t, req.method == "" && req.user == nil && req.build == nil)
	}
}

@(test)
test_async_nft_erc721_and_erc1155_scalar_results :: proc(t: ^testing.T) {
	addr := must_addr(ANVIL1_HEX)
	addr_word: [32]u8
	copy(addr_word[12:], addr[:])
	balance_word: [32]u8
	balance_word[31] = 42
	true_word: [32]u8
	true_word[31] = 1
	false_word: [32]u8
	hex_buf: [66]u8
	json_buf: [80]u8

	raw, _ := asynft_word_json(addr_word[:], hex_buf[:], json_buf[:])
	got_owner, oerr := async_erc721_owner_result(raw)
	testing.expect(t, oerr == nil && got_owner == addr)
	got_approved, gerr := async_erc721_get_approved_result(raw)
	testing.expect(t, gerr == nil && got_approved == addr)

	raw, _ = asynft_word_json(balance_word[:], hex_buf[:], json_buf[:])
	got_bal, berr := async_erc721_balance_result(raw)
	testing.expect(t, berr == nil && types.u256_eq(got_bal, types.u256_from_u64(42)))
	got_bal, berr = async_erc1155_balance_result(raw)
	testing.expect(t, berr == nil && types.u256_eq(got_bal, types.u256_from_u64(42)))

	raw, _ = asynft_word_json(true_word[:], hex_buf[:], json_buf[:])
	got_true, terr := async_erc721_is_approved_for_all_result(raw)
	testing.expect(t, terr == nil && got_true)
	got_true, terr = async_erc1155_is_approved_for_all_result(raw)
	testing.expect(t, terr == nil && got_true)

	raw, _ = asynft_word_json(false_word[:], hex_buf[:], json_buf[:])
	got_false, ferr := async_erc721_is_approved_for_all_result(raw)
	testing.expect(t, ferr == nil && !got_false)
	got_false, ferr = async_erc1155_is_approved_for_all_result(raw)
	testing.expect(t, ferr == nil && !got_false)
}

@(test)
test_async_nft_strict_result_errors :: proc(t: ^testing.T) {
	addr := must_addr(ANVIL1_HEX)
	addr_word: [32]u8
	copy(addr_word[12:], addr[:])
	balance_word: [32]u8
	balance_word[31] = 42
	true_word: [32]u8
	true_word[31] = 1
	hex_buf: [66]u8
	json_buf: [128]u8

	raw, _ := asynft_word_json(balance_word[:], hex_buf[:], json_buf[:])
	_, e0 := async_erc721_owner_result(`null`)
	asynft_expect_decode_error(t, e0, .Wrong_Type)
	_, e1 := async_erc721_owner_result(`"0x1234"`)
	asynft_expect_types_error(t, e1, .Invalid_Length)
	_, e2 := async_erc721_owner_result(`"0000"`)
	asynft_expect_decode_error(t, e2, .Invalid_Hex)
	hex_buf[65] = 'z'
	bad_hex_raw, bhok := quote_json_string(json_buf[:], string(hex_buf[:66]))
	testing.expect(t, bhok)
	_, e3 := async_erc721_owner_result(bad_hex_raw)
	asynft_expect_types_error(t, e3, .Invalid_Hex)

	long_hex: [68]u8
	long_hex[0] = '0'
	long_hex[1] = 'x'
	for i in 2..<68 {
		long_hex[i] = '0'
	}
	long_raw, lok := quote_json_string(json_buf[:], string(long_hex[:68]))
	testing.expect(t, lok)
	_, e4 := async_erc1155_balance_result(long_raw)
	asynft_expect_types_error(t, e4, .Invalid_Length)
	hex_buf[65] = '0'
	short_raw, sok := quote_json_string(json_buf[:], string(hex_buf[:65]))
	testing.expect(t, sok)
	_, e5 := async_erc721_balance_result(short_raw)
	asynft_expect_types_error(t, e5, .Invalid_Length)

	dirty_addr := addr_word
	dirty_addr[0] = 1
	raw, _ = asynft_word_json(dirty_addr[:], hex_buf[:], json_buf[:])
	_, e6 := async_erc721_owner_result(raw)
	asynft_expect_abi_error(t, e6, .Invalid_Padding)
	_, e7 := async_erc721_get_approved_result(raw)
	asynft_expect_abi_error(t, e7, .Invalid_Padding)

	dirty_bool := true_word
	dirty_bool[0] = 1
	raw, _ = asynft_word_json(dirty_bool[:], hex_buf[:], json_buf[:])
	_, e8 := async_erc721_is_approved_for_all_result(raw)
	asynft_expect_abi_error(t, e8, .Invalid_Padding)
	bad_bool := true_word
	bad_bool[31] = 2
	raw, _ = asynft_word_json(bad_bool[:], hex_buf[:], json_buf[:])
	_, e9 := async_erc1155_is_approved_for_all_result(raw)
	asynft_expect_abi_error(t, e9, .Invalid_Bool)
	_ = raw
}

@(test)
test_async_nft_stale_ids_and_completion :: proc(t: ^testing.T) {
	s, ierr := rpc.async_session_init(2)
	testing.expect(t, ierr == nil)
	defer rpc.async_session_destroy(&s)
	token := must_addr(ANVIL1_HEX)
	addr := must_addr(ANVIL0_HEX)
	addr_word: [32]u8
	copy(addr_word[12:], addr[:])
	hex_buf: [66]u8
	json_buf: [80]u8
	raw_result, _ := asynft_word_json(addr_word[:], hex_buf[:], json_buf[:])

	q := Async_ERC721_Owner_Query{token = token, token_id = types.u256_from_u64(5)}
	id, body, berr := async_read_begin(&s, async_erc721_owner_request(&q))
	testing.expect(t, berr == nil)
	async_read_test_delete_bytes(body)

	response := strings.builder_make(context.allocator)
	defer strings.builder_destroy(&response)
	strings.write_string(&response, `{"jsonrpc":"2.0","id":1,"result":`)
	strings.write_string(&response, raw_result)
	strings.write_string(&response, `}`)
	raw, cerr := async_read_complete(&s, id, strings.to_string(response))
	testing.expect(t, cerr == nil)
	got, derr := async_erc721_owner_result(raw)
	testing.expect(t, derr == nil && got == addr)
	async_read_test_delete_string(raw)

	_, dup_err := async_read_complete(&s, id, strings.to_string(response))
	asynft_expect_transport_error(t, dup_err, .Not_Found)
	_, wrong_err := async_read_complete(&s, id + 99, strings.to_string(response))
	asynft_expect_transport_error(t, wrong_err, .Not_Found)
	testing.expect_value(t, rpc.async_session_len(&s), 0)
}

@(test)
test_async_nft_result_allocations_and_escaped_cleanup :: proc(t: ^testing.T) {
	addr := must_addr(ANVIL1_HEX)
	addr_word: [32]u8
	copy(addr_word[12:], addr[:])
	balance_word: [32]u8
	balance_word[31] = 42
	true_word: [32]u8
	true_word[31] = 1
	hex_buf: [66]u8
	json_buf: [80]u8
	addr_raw, _ := asynft_word_json(addr_word[:], hex_buf[:], json_buf[:])
	bal_raw, _ := asynft_word_json(balance_word[:], hex_buf[:], json_buf[:])
	bool_raw, _ := asynft_word_json(true_word[:], hex_buf[:], json_buf[:])

	// Plain unescaped scalar results take the zero-allocation fast path.
	state := Async_Read_Test_Alloc_State{backing = context.allocator, fail_at = -1}
	alloc := make_counting_allocator(&state)
	_, e1 := async_erc721_owner_result(addr_raw, alloc)
	_, e2 := async_erc721_balance_result(bal_raw, alloc)
	_, e3 := async_erc721_get_approved_result(addr_raw, alloc)
	_, e4 := async_erc721_is_approved_for_all_result(bool_raw, alloc)
	_, e5 := async_erc1155_balance_result(bal_raw, alloc)
	_, e6 := async_erc1155_is_approved_for_all_result(bool_raw, alloc)
	testing.expect(t, e1 == nil && e2 == nil && e3 == nil && e4 == nil && e5 == nil && e6 == nil)
	testing.expect_value(t, state.alloc_count, 0)

	// Escaped JSON strings use the fallback decoder and release its allocation.
	hex_buf[0] = '0'
	hex_buf[1] = 'x'
	n, herr := types.hex_encode_buf(balance_word[:], hex_buf[2:])
	testing.expect(t, herr == .None && n == 64)
	inner: [96]u8
	copy(inner[:2], hex_buf[:2])
	copy(inner[2:64], hex_buf[2:64])
	copy(inner[64:], `\u0032a`)
	escaped_raw, sok := quote_json_string(json_buf[:], string(inner[:71]))
	testing.expect(t, sok)
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	old := context.allocator
	context.allocator = mem.tracking_allocator(&track)
	mem.tracking_allocator_reset(&track)
	got, derr := async_erc1155_balance_result(escaped_raw)
	context.allocator = old
	testing.expect(t, derr == nil && types.u256_eq(got, types.u256_from_u64(42)))
	testing.expect_value(t, track.current_memory_allocated, i64(0))
	testing.expect_value(t, len(track.allocation_map), 0)
	testing.expect_value(t, len(track.bad_free_array), 0)
}
