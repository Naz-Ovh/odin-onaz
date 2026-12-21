package client

import "base:runtime"
import "core:fmt"
import "core:mem"
import "core:strings"
import "core:testing"
import "core:time"
import abi "onaz:chain/evm/abi"
import rpc "onaz:chain/evm/rpc"
import types "onaz:chain/evm/types"

@(private, require_results)
atm_json_from_bytes :: proc(
	bytes: []u8,
	hex_buf: []u8,
	json_buf: []u8,
) -> (raw: string, ok: bool) {
	if len(hex_buf) < 2 + 2 * len(bytes) {
		return "", false
	}
	hex_buf[0] = '0'
	hex_buf[1] = 'x'
	n, herr := types.hex_encode_buf(bytes, hex_buf[2:2 + 2 * len(bytes)])
	if herr != .None || n != 2 * len(bytes) {
		return "", false
	}
	return quote_json_string(json_buf, string(hex_buf[:2 + n]))
}

@(private, require_results)
atm_word_json :: proc(
	value: types.U256,
	hex_buf: []u8,
	json_buf: []u8,
) -> (raw: string, ok: bool) {
	word := types.u256_to_be_bytes(value)
	return atm_json_from_bytes(word[:], hex_buf, json_buf)
}

@(private)
atm_write_word_u64 :: proc(dst: []u8, pos: int, value: u64) {
	for i in 0 ..< 24 {
		dst[pos + i] = 0
	}
	for i in 0 ..< 8 {
		dst[pos + 24 + i] = u8(value >> (56 - u8(i) * 8))
	}
}

@(private, require_results)
atm_encoded_string :: proc(t: ^testing.T, text: string) -> []u8 {
	param_types := [1]abi.Abi_Type{abi.Type_String{}}
	values := [1]abi.Abi_Value{abi.Abi_Value(abi.Val_String{value = text})}
	encoded, err := abi.encode_params(param_types[:], values[:])
	testing.expect_value(t, err, abi.Error.None)
	return encoded
}

@(private)
ATM_String_Decode_Proc :: #type proc(
	result: string,
	allocator: runtime.Allocator,
) -> (string, Error)

@(private)
atm_check_string_decoder :: proc(
	t: ^testing.T,
	decode: ATM_String_Decode_Proc,
	text: string,
	allocator: runtime.Allocator,
) {
	encoded := atm_encoded_string(t, text)
	defer delete(encoded)
	hex_buf: [512]u8
	json_buf: [600]u8
	raw, ok := atm_json_from_bytes(encoded, hex_buf[:], json_buf[:])
	testing.expect(t, ok)
	if !ok {
		return
	}
	got, gerr := decode(raw, allocator)
	testing.expect(t, gerr == nil && got == text)
	if len(got) > 0 {
		for i in 0 ..< len(hex_buf) {
			hex_buf[i] = 'x'
		}
		for i in 0 ..< len(json_buf) {
			json_buf[i] = 'x'
		}
		testing.expect_value(t, got, text)
		delete(got, allocator)
	}
}

@(test)
test_async_metadata_erc20_request_parity :: proc(t: ^testing.T) {
	token := must_addr(ANVIL1_HEX)
	q := Async_ERC20_Metadata_Query{token = token}

	name_data, e0 := erc20_name_calldata(context.allocator)
	testing.expect(t, e0 == nil)
	if e0 == nil {
		defer delete(name_data, context.allocator)
		asynft_compare_request(t, async_erc20_name_request(&q), token, name_data, nil)
	}
	symbol_data, e1 := erc20_symbol_calldata(context.allocator)
	testing.expect(t, e1 == nil)
	if e1 == nil {
		defer delete(symbol_data, context.allocator)
		q_symbol := Async_ERC20_Metadata_Query{token = token, block = rpc.Block_Tag(u64(0))}
		asynft_compare_request(
			t, async_erc20_symbol_request(&q_symbol), token, symbol_data, q_symbol.block,
		)
	}
	decimals_data, e2 := erc20_decimals_calldata(context.allocator)
	testing.expect(t, e2 == nil)
	if e2 == nil {
		defer delete(decimals_data, context.allocator)
		asynft_compare_request(t, async_erc20_decimals_request(&q), token, decimals_data, nil)
	}
	supply_data, e3 := erc20_total_supply_calldata(context.allocator)
	testing.expect(t, e3 == nil)
	if e3 == nil {
		defer delete(supply_data, context.allocator)
		asynft_compare_request(
			t, async_erc20_total_supply_request(&q), token, supply_data, nil,
		)
	}

	nil_reqs := [4]Async_Read_Request{
		async_erc20_name_request(nil),
		async_erc20_symbol_request(nil),
		async_erc20_decimals_request(nil),
		async_erc20_total_supply_request(nil),
	}
	for req in nil_reqs {
		testing.expect(t, req.method == "" && req.user == nil && req.build == nil)
	}
}

@(test)
test_async_metadata_nft_request_parity :: proc(t: ^testing.T) {
	token := must_addr(ANVIL1_HEX)
	id := types.u256_from_u64(42)
	q721 := Async_ERC721_Token_URI_Query{token = token, token_id = id}
	uri_data, uerr := erc721_token_uri_calldata(id, context.allocator)
	testing.expect(t, uerr == nil)
	if uerr == nil {
		defer delete(uri_data, context.allocator)
		asynft_compare_request(
			t, async_erc721_token_uri_request(&q721), token, uri_data, nil,
		)
	}
	q1155 := Async_ERC1155_URI_Query{
		token = token,
		id    = types.U256_MAX,
		block = rpc.Block_Tag(u64(9)),
	}
	uri_data2, uerr2 := erc1155_uri_calldata(types.U256_MAX, context.allocator)
	testing.expect(t, uerr2 == nil)
	if uerr2 == nil {
		defer delete(uri_data2, context.allocator)
		asynft_compare_request(
			t, async_erc1155_uri_request(&q1155), token, uri_data2, q1155.block,
		)
	}
	testing.expect(t, async_erc721_token_uri_request(nil) == Async_Read_Request{})
	testing.expect(t, async_erc1155_uri_request(nil) == Async_Read_Request{})
}

@(test)
test_async_metadata_string_results_and_ownership :: proc(t: ^testing.T) {
	state := Async_Read_Test_Alloc_State{backing = context.allocator, fail_at = -1}
	alloc := make_counting_allocator(&state)
	atm_check_string_decoder(t, async_erc20_name_result, "Dai Stablecoin", alloc)
	atm_check_string_decoder(t, async_erc20_symbol_result, "DAI", alloc)
	atm_check_string_decoder(
		t, async_erc721_token_uri_result, "https://example.com/token/42.json", alloc,
	)
	atm_check_string_decoder(
		t, async_erc1155_uri_result, "ipfs://collection/{id}.json", alloc,
	)
	testing.expect_value(t, state.alloc_count, 4)
	atm_check_string_decoder(t, async_erc20_name_result, "", alloc)
	testing.expect_value(t, state.alloc_count, 4)
}

@(test)
test_async_metadata_numeric_results_and_decimals :: proc(t: ^testing.T) {
	state := Async_Read_Test_Alloc_State{backing = context.allocator, fail_at = -1}
	alloc := make_counting_allocator(&state)
	hex_buf: [66]u8
	json_buf: [80]u8
	values := [4]types.U256{
		types.u256_from_u64(0),
		types.u256_from_u64(6),
		types.u256_from_u64(18),
		types.u256_from_u64(255),
	}
	want_decimals := [4]u8{0, 6, 18, 255}
	for value, i in values {
		raw, ok := atm_word_json(value, hex_buf[:], json_buf[:])
		testing.expect(t, ok)
		total, terr := async_erc20_total_supply_result(raw, alloc)
		testing.expect(t, terr == nil && types.u256_eq(total, value))
		dec, derr := async_erc20_decimals_result(raw, alloc)
		testing.expect(t, derr == nil && dec == want_decimals[i])
	}
	raw, ok := atm_word_json(types.u256_from_u64(256), hex_buf[:], json_buf[:])
	testing.expect(t, ok)
	_, over := async_erc20_decimals_result(raw, alloc)
	testing.expect(t, is_types_error(over, .Overflow))
	raw_max, ok_max := atm_word_json(types.U256_MAX, hex_buf[:], json_buf[:])
	testing.expect(t, ok_max)
	total_max, max_err := async_erc20_total_supply_result(raw_max, alloc)
	testing.expect(t, max_err == nil && types.u256_eq(total_max, types.U256_MAX))
	_, max_dec := async_erc20_decimals_result(raw_max, alloc)
	testing.expect(t, is_types_error(max_dec, .Overflow))
	testing.expect_value(t, state.alloc_count, 0)
}

@(test)
test_async_metadata_malformed_strings :: proc(t: ^testing.T) {
	_, e0 := async_erc20_name_result(`null`)
	testing.expect(t, is_decode_error(e0, .Wrong_Type))
	_, e1 := async_erc20_symbol_result(`42`)
	testing.expect(t, is_decode_error(e1, .Wrong_Type))

	buf: [300]u8
	raw, ok := quote_json_string(buf[:], "abcd")
	testing.expect(t, ok)
	_, e2 := async_erc721_token_uri_result(raw)
	testing.expect(t, is_decode_error(e2, .Invalid_Hex))
	raw, ok = quote_json_string(buf[:], "0xabc")
	testing.expect(t, ok)
	_, e3 := async_erc1155_uri_result(raw)
	testing.expect(t, is_decode_error(e3, .Invalid_Hex))
	raw, ok = quote_json_string(buf[:], "0xzz")
	testing.expect(t, ok)
	_, e4 := async_erc20_name_result(raw)
	testing.expect(t, is_decode_error(e4, .Invalid_Hex))
	raw, ok = quote_json_string(buf[:], "0x")
	testing.expect(t, ok)
	_, e5 := async_erc20_name_result(raw)
	testing.expect(t, is_abi_error(e5, .Input_Too_Short))

	encoded := atm_encoded_string(t, "hello")
	defer delete(encoded)
	hex_buf: [300]u8
	json_buf: [360]u8
	mut := make([]u8, len(encoded))
	defer delete(mut)
	copy(mut, encoded)
	atm_write_word_u64(mut, 0, 64)
	raw, ok = atm_json_from_bytes(mut, hex_buf[:], json_buf[:])
	testing.expect(t, ok)
	_, e6 := async_erc20_name_result(raw)
	testing.expect(t, is_abi_error(e6, .Invalid_Offset))

	copy(mut, encoded)
	atm_write_word_u64(mut, 32, 33)
	raw, ok = atm_json_from_bytes(mut, hex_buf[:], json_buf[:])
	testing.expect(t, ok)
	_, e7 := async_erc721_token_uri_result(raw)
	testing.expect(t, is_abi_error(e7, .Input_Too_Short))

	copy(mut, encoded)
	for i in 32 ..< 64 {
		mut[i] = 0xff
	}
	raw, ok = atm_json_from_bytes(mut, hex_buf[:], json_buf[:])
	testing.expect(t, ok)
	_, e8 := async_erc1155_uri_result(raw)
	testing.expect(t, is_abi_error(e8, .Invalid_Length))

	copy(mut, encoded)
	mut[len(mut) - 1] = 1
	raw, ok = atm_json_from_bytes(mut, hex_buf[:], json_buf[:])
	testing.expect(t, ok)
	_, e9 := async_erc20_symbol_result(raw)
	testing.expect(t, is_abi_error(e9, .Invalid_Padding))

	trailing := make([]u8, len(encoded) + 1)
	defer delete(trailing)
	copy(trailing, encoded)
	raw, ok = atm_json_from_bytes(trailing, hex_buf[:], json_buf[:])
	testing.expect(t, ok)
	_, e10 := async_erc20_name_result(raw)
	testing.expect(t, is_abi_error(e10, .Invalid_Length))

	raw, ok = atm_json_from_bytes(encoded[:len(encoded) - 1], hex_buf[:], json_buf[:])
	testing.expect(t, ok)
	_, e11 := async_erc20_name_result(raw)
	testing.expect(t, is_abi_error(e11, .Input_Too_Short))
}

@(test)
test_async_metadata_malformed_numeric :: proc(t: ^testing.T) {
	state := Async_Read_Test_Alloc_State{backing = context.allocator, fail_at = -1}
	alloc := make_counting_allocator(&state)
	hex_buf: [100]u8
	json_buf: [120]u8
	word := types.u256_to_be_bytes(types.u256_from_u64(42))
	hex_buf[0] = '0'
	hex_buf[1] = 'x'
	_, herr := types.hex_encode_buf(word[:], hex_buf[2:66])
	testing.expect_value(t, herr, types.Error.None)

	short_raw, sok := quote_json_string(json_buf[:], string(hex_buf[:65]))
	testing.expect(t, sok)
	_, e0 := async_erc20_total_supply_result(short_raw, alloc)
	testing.expect(t, is_types_error(e0, .Invalid_Length))
	long_buf: [68]u8
	copy(long_buf[:66], hex_buf[:66])
	copy(long_buf[66:68], "00")
	long_raw, lok := quote_json_string(json_buf[:], string(long_buf[:68]))
	testing.expect(t, lok)
	_, e1 := async_erc20_total_supply_result(long_raw, alloc)
	testing.expect(t, is_types_error(e1, .Invalid_Length))
	_, e2 := async_erc20_total_supply_result(`"0x"`, alloc)
	testing.expect(t, is_types_error(e2, .Invalid_Length))
	hex_buf[65] = 'z'
	bad_hex_raw, bok := quote_json_string(json_buf[:], string(hex_buf[:66]))
	testing.expect(t, bok)
	_, e3 := async_erc20_total_supply_result(bad_hex_raw, alloc)
	testing.expect(t, is_types_error(e3, .Invalid_Hex))
	no_prefix_raw, nok := quote_json_string(json_buf[:], string(hex_buf[2:66]))
	testing.expect(t, nok)
	_, e4 := async_erc20_decimals_result(no_prefix_raw, alloc)
	testing.expect(t, is_decode_error(e4, .Invalid_Hex))
	_, e5 := async_erc20_decimals_result(`null`, alloc)
	testing.expect(t, is_decode_error(e5, .Wrong_Type))
	testing.expect_value(t, state.alloc_count, 0)
}

@(test)
test_async_metadata_escaped_oom_and_cleanup :: proc(t: ^testing.T) {
	text := "metadata"
	encoded := atm_encoded_string(t, text)
	defer delete(encoded)
	hex_buf: [256]u8
	json_buf: [320]u8
	raw, ok := atm_json_from_bytes(encoded, hex_buf[:], json_buf[:])
	testing.expect(t, ok)
	escaped_builder := strings.builder_make(context.allocator)
	defer strings.builder_destroy(&escaped_builder)
	strings.write_string(&escaped_builder, `"\u0030`)
	strings.write_string(&escaped_builder, raw[2:])
	escaped := strings.to_string(escaped_builder)

	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	tracked := mem.tracking_allocator(&track)
	state := Async_Read_Test_Alloc_State{backing = tracked, fail_at = 0}
	alloc := make_counting_allocator(&state)
	got, err := async_erc20_name_result(raw, alloc)
	testing.expect(t, got == "" && is_abi_error(err, .Alloc_Failed))

	saw_oom, saw_ok := false, false
	for limit in 0 ..< 16 {
		mem.tracking_allocator_reset(&track)
		state = Async_Read_Test_Alloc_State{backing = tracked, fail_at = limit}
		alloc = make_counting_allocator(&state)
		got, err = async_erc721_token_uri_result(escaped, alloc)
		if err == nil {
			saw_ok = true
			testing.expect(t, got == text)
			delete(got, alloc)
			testing.expect(t, track.current_memory_allocated == 0 &&
				len(track.allocation_map) == 0 && len(track.bad_free_array) == 0)
			break
		}
		saw_oom = true
		testing.expect(t, got == "" && (is_decode_error(err, .Allocation_Failed) ||
			is_abi_error(err, .Alloc_Failed)))
		testing.expect(t, track.current_memory_allocated == 0 &&
			len(track.allocation_map) == 0 && len(track.bad_free_array) == 0)
	}
	testing.expect(t, saw_oom && saw_ok)

	mem.tracking_allocator_reset(&track)
	state = Async_Read_Test_Alloc_State{backing = tracked, fail_at = -1}
	alloc = make_counting_allocator(&state)
	got, err = async_erc1155_uri_result(escaped, alloc)
	testing.expect(t, err == nil && got == text && state.alloc_count > 2)
	delete(got, alloc)
	testing.expect(t, track.current_memory_allocated == 0 &&
		len(track.allocation_map) == 0 && len(track.bad_free_array) == 0)

	mem.tracking_allocator_reset(&track)
	state = Async_Read_Test_Alloc_State{backing = tracked, fail_at = -1}
	alloc = make_counting_allocator(&state)
	got, err = async_erc20_symbol_result(`"0x\u0030\u0030"`, alloc)
	testing.expect(t, got == "" && is_abi_error(err, .Input_Too_Short))
	testing.expect(t, track.current_memory_allocated == 0 &&
		len(track.allocation_map) == 0 && len(track.bad_free_array) == 0)

	session, serr := rpc.async_session_init(2)
	testing.expect(t, serr == nil)
	defer rpc.async_session_destroy(&session)
	q := Async_ERC20_Metadata_Query{token = must_addr(ANVIL1_HEX)}
	mem.tracking_allocator_reset(&track)
	state = Async_Read_Test_Alloc_State{backing = tracked, fail_at = 0}
	alloc = make_counting_allocator(&state)
	id, body, berr := async_read_begin(&session, async_erc20_name_request(&q), alloc)
	testing.expect(t, id == 0 && len(body) == 0 && berr != nil &&
		rpc.async_session_len(&session) == 0 && track.current_memory_allocated == 0)
}

@(test)
test_async_metadata_measure :: proc(t: ^testing.T) {
	token := must_addr(ANVIL1_HEX)
	q_name := Async_ERC20_Metadata_Query{token = token}
	req_name := async_erc20_name_request(&q_name)
	encoded := atm_encoded_string(t, "Dai Stablecoin")
	defer delete(encoded)
	hex_buf: [256]u8
	json_buf: [320]u8
	string_raw, ok := atm_json_from_bytes(encoded, hex_buf[:], json_buf[:])
	testing.expect(t, ok)
	num_hex: [66]u8
	num_json: [80]u8
	num_raw, nok := atm_word_json(types.u256_from_u64(18), num_hex[:], num_json[:])
	testing.expect(t, nok)

	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	tracked := mem.tracking_allocator(&track)
	session, serr := rpc.async_session_init(16)
	testing.expect(t, serr == nil)
	defer rpc.async_session_destroy(&session)
	iters := 1000
	req_bytes := 0
	mem.tracking_allocator_reset(&track)
	req_start := time.tick_now()
	for _ in 0 ..< iters {
		id, body, berr := async_read_begin(&session, req_name, tracked)
		if berr != nil {
			testing.expect(t, false)
			break
		}
		req_bytes += len(body)
		delete(body, tracked)
		testing.expect(t, rpc.async_cancel(&session, id))
	}
	req_elapsed := time.tick_diff(req_start, time.tick_now())
	req_allocs := track.total_allocation_count
	testing.expect(t, track.current_memory_allocated == 0 && len(track.allocation_map) == 0)

	mem.tracking_allocator_reset(&track)
	str_start := time.tick_now()
	for _ in 0 ..< iters {
		got, gerr := async_erc20_name_result(string_raw, tracked)
		if gerr != nil {
			testing.expect(t, false)
			break
		}
		if len(got) > 0 {
			delete(got, tracked)
		}
	}
	str_elapsed := time.tick_diff(str_start, time.tick_now())
	str_allocs := track.total_allocation_count
	testing.expect(t, track.current_memory_allocated == 0 && len(track.allocation_map) == 0)

	mem.tracking_allocator_reset(&track)
	num_start := time.tick_now()
	for _ in 0 ..< iters {
		dec, derr := async_erc20_decimals_result(num_raw, tracked)
		if derr != nil || dec != 18 {
			testing.expect(t, false)
			break
		}
	}
	num_elapsed := time.tick_diff(num_start, time.tick_now())
	num_allocs := track.total_allocation_count
	testing.expect(t, track.current_memory_allocated == 0 && len(track.allocation_map) == 0)
	testing.expect(t, req_allocs > 0 && str_allocs == i64(iters) && num_allocs == 0)
	fmt.printfln(
		"async token metadata measure: iters=%d req_bytes=%d req_allocs=%d str_result_allocs=%d num_result_allocs=%d req_ns=%d str_ns=%d num_ns=%d",
		iters, req_bytes, req_allocs, str_allocs, num_allocs, req_elapsed, str_elapsed, num_elapsed,
	)
}
