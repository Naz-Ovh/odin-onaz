package evm_rpc

import "base:runtime"
import "core:strings"
import "core:testing"
import types "onaz:chain/evm/types"

ANVIL_FROM_HEX :: "0xf39fd6e51aad88f6f4ce6ab8827279cfffb92266"
ANVIL_TO_HEX :: "0x70997970c51812dc3a010c7d01b50e0d17dc79c8"
TEST_TX_HASH_HEX :: "0x5c504ed432cb51138bcf09aa5e8a410dd4a1e204ef84bfed1be16dfba1b22060"
TEST_BLOCK_HASH_HEX :: "0x88e96d4537bea4d9c05d12549907b32561d3bf31f45aae734cdc119f13406cb6"

@(private, require_results)
test_addr :: proc(s: string) -> types.Address {
	a, err := parse_data_address(s)
	if err != nil {
		return {}
	}
	return a
}

@(private, require_results)
test_hash :: proc(s: string) -> types.Hash {
	h, err := parse_data_hash(s)
	if err != nil {
		return {}
	}
	return h
}

@(test)
test_quantity_edges :: proc(t: ^testing.T) {
	v0, e0 := parse_quantity_u256("0x0")
	testing.expect(t, e0 == nil)
	testing.expect(t, types.u256_is_zero(v0))
	v1, e1 := parse_quantity_u256("0x10")
	testing.expect(t, e1 == nil)
	testing.expect(t, types.u256_eq(v1, types.u256_from_u64(16)))
	max_s := "0xffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff"
	vmax, emax := parse_quantity_u256(max_s)
	testing.expect(t, emax == nil)
	testing.expect(t, types.u256_eq(vmax, types.U256_MAX))

	bad := []string{"", "0x", "0X", "0x01", "0x00", "0x0001", "0xgg", "10", "0x-1"}
	for s in bad {
		_, err := parse_quantity_u256(s)
		testing.expect(t, err == Decode_Error.Invalid_Quantity)
	}
	overflow_s := "0x10000000000000000000000000000000000000000000000000000000000000000"
	_, over_err := parse_quantity_u256(overflow_s)
	testing.expect(t, over_err == Decode_Error.Overflow)

	u64_max, umok := parse_quantity_u64("0xffffffffffffffff")
	testing.expect(t, umok == nil && u64_max == max(u64))
	_, um_over := parse_quantity_u64("0x10000000000000000")
	testing.expect(t, um_over == Decode_Error.Overflow)
}

@(test)
test_data_parsing_edges :: proc(t: ^testing.T) {
	empty, e0 := parse_data_bytes("0x")
	testing.expect(t, e0 == nil && len(empty) == 0)
	bytes, e1 := parse_data_bytes("0xdeadBEEF")
	testing.expect(t, e1 == nil && len(bytes) == 4)
	testing.expect(t, bytes[0] == 0xde && bytes[3] == 0xef)
	delete(bytes)
	_, odd := parse_data_bytes("0xabc")
	testing.expect(t, odd == Decode_Error.Invalid_Hex)
	_, noprefix := parse_data_bytes("deadbeef")
	testing.expect(t, noprefix == Decode_Error.Invalid_Hex)
	_, badhex := parse_data_bytes("0xzz")
	testing.expect(t, badhex == Decode_Error.Invalid_Hex)

	addr, aerr := parse_data_address(ANVIL_FROM_HEX)
	testing.expect(t, aerr == nil)
	testing.expect(t, addr == test_addr(ANVIL_FROM_HEX))
	_, abad := parse_data_address("0x1234")
	testing.expect(t, abad == Decode_Error.Invalid_Address)

	h, herr := parse_data_hash(TEST_TX_HASH_HEX)
	testing.expect(t, herr == nil)
	testing.expect(t, h == test_hash(TEST_TX_HASH_HEX))
	_, hbad := parse_data_hash("0x1234")
	testing.expect(t, hbad == Decode_Error.Invalid_Hash)
}

@(test)
test_request_builder_single_and_batch :: proc(t: ^testing.T) {
	b := strings.builder_make()
	defer strings.builder_destroy(&b)
	request_begin(&b, 7, "eth_getBalance")
	param_address(&b, test_addr(ANVIL_FROM_HEX))
	param_block_tag(&b, Block_Tag_Name.Latest)
	request_end(&b)
	want := "{\"jsonrpc\":\"2.0\",\"id\":7,\"method\":\"eth_getBalance\",\"params\":[\"0xf39fd6e51aad88f6f4ce6ab8827279cfffb92266\",\"latest\"]}"
	testing.expect_value(t, strings.to_string(b), want)

	b2 := strings.builder_make()
	defer strings.builder_destroy(&b2)
	batch_begin(&b2)
	request_begin(&b2, 1, "eth_chainId")
	request_end(&b2)
	request_begin(&b2, 2, "eth_blockNumber")
	request_end(&b2)
	batch_end(&b2)
	want_batch := "[{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"eth_chainId\",\"params\":[]},{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"eth_blockNumber\",\"params\":[]}]"
	testing.expect_value(t, strings.to_string(b2), want_batch)

	b3 := strings.builder_make()
	defer strings.builder_destroy(&b3)
	request_begin(&b3, 3, "eth_call")
	data := []u8{0xa9, 0x05, 0x9c, 0xbb}
	call := Call_Request{
		from    = test_addr(ANVIL_FROM_HEX),
		to      = test_addr(ANVIL_TO_HEX),
		gas     = u64(21000),
		value   = types.u256_from_u64(1),
		data    = data,
		nonce   = u64(42),
		chain_id = u64(1),
	}
	param_call_object(&b3, call)
	param_block_tag(&b3, Block_Tag(u64(123)))
	request_end(&b3)
	want_call := "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"eth_call\",\"params\":[{\"from\":\"0xf39fd6e51aad88f6f4ce6ab8827279cfffb92266\",\"to\":\"0x70997970c51812dc3a010c7d01b50e0d17dc79c8\",\"gas\":\"0x5208\",\"value\":\"0x1\",\"data\":\"0xa9059cbb\",\"nonce\":\"0x2a\",\"chainId\":\"0x1\"},\"0x7b\"]}"
	testing.expect_value(t, strings.to_string(b3), want_call)
}

@(test)
test_request_builder_filter_and_percentiles :: proc(t: ^testing.T) {
	b := strings.builder_make()
	defer strings.builder_destroy(&b)
	request_begin(&b, 9, "eth_getLogs")
	topic := test_hash(TEST_TX_HASH_HEX)
	filter := Log_Filter{
		from_block = u64(0),
		to_block   = Block_Tag_Name.Latest,
		address    = test_addr(ANVIL_TO_HEX),
		topics     = []Maybe(types.Hash){topic, nil},
	}
	param_log_filter(&b, filter)
	request_end(&b)
	want := "{\"jsonrpc\":\"2.0\",\"id\":9,\"method\":\"eth_getLogs\",\"params\":[{\"fromBlock\":\"0x0\",\"toBlock\":\"latest\",\"address\":\"0x70997970c51812dc3a010c7d01b50e0d17dc79c8\",\"topics\":[\"0x5c504ed432cb51138bcf09aa5e8a410dd4a1e204ef84bfed1be16dfba1b22060\",null]}]}"
	testing.expect_value(t, strings.to_string(b), want)

	b2 := strings.builder_make()
	defer strings.builder_destroy(&b2)
	request_begin(&b2, 10, "eth_feeHistory")
	param_quantity_u64(&b2, 4)
	param_block_tag(&b2, Block_Tag_Name.Latest)
	param_percentiles(&b2, []f64{25, 50, 75})
	request_end(&b2)
	want2 := "{\"jsonrpc\":\"2.0\",\"id\":10,\"method\":\"eth_feeHistory\",\"params\":[\"0x4\",\"latest\",[25,50,75]]}"
	testing.expect_value(t, strings.to_string(b2), want2)
}

@(test)
test_response_parse_and_error_data :: proc(t: ^testing.T) {
	raw := "{\"jsonrpc\":\"2.0\",\"id\":1,\"result\":{\"ok\":true,\"n\":2}}"
	r, err := parse_response(raw)
	testing.expect(t, err == nil)
	id, idok := r.id.?
	testing.expect(t, idok && id == 1)
	testing.expect_value(t, r.result, "{\"ok\":true,\"n\":2}")
	_, has_err := r.error.?
	testing.expect(t, !has_err)
	rpc_response_destroy(&r)

	null_raw := "{\"jsonrpc\":\"2.0\",\"id\":2,\"result\":null}"
	rn, nerr := parse_response(null_raw)
	testing.expect(t, nerr == nil)
	testing.expect_value(t, rn.result, "null")
	rpc_response_destroy(&rn)

	err_raw := "{\"jsonrpc\":\"2.0\",\"id\":3,\"error\":{\"code\":3,\"message\":\"execution reverted\",\"data\":\"0x08c379a0\"}}"
	re, eerr := parse_response(err_raw)
	testing.expect(t, eerr == nil)
	rerr, has := re.error.?
	testing.expect(t, has && rerr.code == 3)
	testing.expect_value(t, rerr.message, "execution reverted")
	testing.expect_value(t, rerr.data, "0x08c379a0")
	rpc_response_destroy(&re)

	bad_inputs := []string{
		"not json",
		"{\"jsonrpc\":\"1.0\",\"id\":1,\"result\":\"0x1\"}",
		"{\"jsonrpc\":\"2.0\",\"id\":1}",
		"{\"jsonrpc\":\"2.0\",\"id\":1,\"result\":\"0x1\",\"error\":{\"code\":1,\"message\":\"x\"}}",
		"{\"jsonrpc\":\"2.0\",\"id\":-1,\"result\":\"0x1\"}",
	}
	for s in bad_inputs {
		rb, berr := parse_response(s)
		testing.expect(t, berr != nil)
		rpc_response_destroy(&rb)
	}
}

@(test)
test_batch_out_of_order_ids :: proc(t: ^testing.T) {
	raw := "[{\"jsonrpc\":\"2.0\",\"id\":2,\"result\":\"0x10\"},{\"jsonrpc\":\"2.0\",\"id\":1,\"result\":\"0x1\"}]"
	responses, err := parse_batch_responses(raw)
	testing.expect(t, err == nil)
	testing.expect_value(t, len(responses), 2)
	p1, ok1 := batch_response_find(responses, 1)
	p2, ok2 := batch_response_find(responses, 2)
	testing.expect(t, ok1 && ok2)
	testing.expect_value(t, p1.result, "\"0x1\"")
	testing.expect_value(t, p2.result, "\"0x10\"")
	batch_responses_destroy(&responses)
	testing.expect(t, responses == nil)
}

@(test)
test_mock_batch_out_of_order_and_cap :: proc(t: ^testing.T) {
	mock := Mock_Transport{
		reverse_batch = true,
		entries = []Mock_Entry{
			{
				method   = "eth_chainId",
				params   = "[]",
				response = "{\"jsonrpc\":\"2.0\",\"id\":1,\"result\":\"0x1\"}",
			},
			{
				method   = "eth_blockNumber",
				params   = "[]",
				response = "{\"jsonrpc\":\"2.0\",\"id\":2,\"result\":\"0x64\"}",
			},
		},
	}
	c := client_init(mock)
	defer client_destroy(&c)
	b := strings.builder_make()
	defer strings.builder_destroy(&b)
	id1 := client_next_id(&c)
	id2 := client_next_id(&c)
	batch_begin(&b)
	request_begin(&b, id1, "eth_chainId")
	request_end(&b)
	request_begin(&b, id2, "eth_blockNumber")
	request_end(&b)
	batch_end(&b)
	responses, err := client_batch_send(&c, transmute([]u8)strings.to_string(b))
	testing.expect(t, err == nil)
	testing.expect_value(t, len(responses), 2)
	r1, ok1 := batch_response_find(responses, id1)
	r2, ok2 := batch_response_find(responses, id2)
	testing.expect(t, ok1 && ok2)
	testing.expect_value(t, r1.result, "\"0x1\"")
	testing.expect_value(t, r2.result, "\"0x64\"")
	batch_responses_destroy(&responses)

	// Oversized response is rejected by the client cap.
	big_mock := Mock_Transport{
		entries = []Mock_Entry{
			{
				method   = "eth_chainId",
				params   = "[]",
				response = "{\"jsonrpc\":\"2.0\",\"id\":1,\"result\":\"0x111111111111111111111111111111111111\"}",
			},
		},
	}
	c2 := client_init(big_mock)
	defer client_destroy(&c2)
	c2.max_response_bytes = 32
	_, cap_err := chain_id(&c2)
	testing.expect(t, cap_err == Transport_Error.Response_Too_Large)
}

@(test)
test_mock_rpc_error_and_custom_transport :: proc(t: ^testing.T) {
	mock := Mock_Transport{
		entries = []Mock_Entry{
			{
				method   = "eth_chainId",
				params   = "[]",
				response = "{\"jsonrpc\":\"2.0\",\"id\":1,\"error\":{\"code\":-32000,\"message\":\"execution reverted\",\"data\":\"0x08c379a0\"}}",
			},
		},
	}
	c := client_init(mock)
	defer client_destroy(&c)
	_, err := chain_id(&c)
	switched := false
	switch e in err {
	case Rpc_Error:
		switched = true
		testing.expect_value(t, e.code, i64(-32000))
		testing.expect_value(t, e.message, "execution reverted")
		testing.expect_value(t, e.data, "0x08c379a0")
	case Transport_Error, Decode_Error:
		testing.expect(t, false, "expected Rpc_Error")
	}
	testing.expect(t, switched)
	error_destroy(&err)

	ct := Custom_Transport{send = custom_echo_send}
	c2 := client_init(ct)
	defer client_destroy(&c2)
	got, cerr := chain_id(&c2)
	testing.expect(t, cerr == nil)
	testing.expect_value(t, got, u64(0x2a))
}

@(private)
custom_echo_send :: proc(user: rawptr, request: []u8, allocator: runtime.Allocator) -> ([]u8, Error) {
	_ = user
	_ = request
	resp := "{\"jsonrpc\":\"2.0\",\"id\":1,\"result\":\"0x2a\"}"
	out, aerr := make([]u8, len(resp), allocator)
	if aerr != nil {
		return nil, Decode_Error.Allocation_Failed
	}
	copy(out, transmute([]u8)resp)
	return out, nil
}
