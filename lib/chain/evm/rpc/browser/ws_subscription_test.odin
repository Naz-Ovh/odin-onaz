#+build !js
package evm_rpc_browser

import "core:strings"
import "core:testing"
import rpc "onaz:chain/evm/rpc"
import types "onaz:chain/evm/types"

@(private)
TEST_SUB_ID :: "0xcd0c3e8af590364c09d0fa6a1210faf5"

@(private)
TEST_PARENT_HASH :: "0x5c504ed432cb51138bcf09aa5e8a410dd4a1e204ef84bfed1be16dfba1b22060"

@(private)
TEST_BLOCK_HASH :: "0x88e96d4537bea4d9c05d12549907b32561d3bf31f45aae734cdc119f13406cb6"

@(private)
TEST_MINER :: "0xf39fd6e51aad88f6f4ce6ab8827279cfffb92266"

@(private)
TEST_LOG_ADDRESS :: "0x70997970c51812dc3a010c7d01b50e0d17dc79c8"

@(private)
NEW_HEADS_RESULT :: `{"baseFeePerGas":"0x3b9aca00","gasLimit":"0x1c9c380","gasUsed":"0x5208","hash":"` + TEST_BLOCK_HASH + `","miner":"` + TEST_MINER + `","number":"0x103a8b7","parentHash":"` + TEST_PARENT_HASH + `","timestamp":"0x66f0c0a0"}`

@(private)
LOGS_RESULT :: `{"address":"` + TEST_LOG_ADDRESS + `","topics":["` + TEST_PARENT_HASH + `"],"data":"0x0000000000000000000000000000000000000000000000000000000000000001","blockNumber":"0x103a8b7","blockHash":"` + TEST_BLOCK_HASH + `","transactionHash":"` + TEST_PARENT_HASH + `","transactionIndex":"0x0","logIndex":"0x0","removed":false}`

@(private)
new_heads_notification := `{"jsonrpc":"2.0","method":"eth_subscription","params":{"subscription":"` + TEST_SUB_ID + `","result":` + NEW_HEADS_RESULT + `}}`

@(private)
logs_notification := `{"jsonrpc":"2.0","method":"eth_subscription","params":{"subscription":"` + TEST_SUB_ID + `","result":` + LOGS_RESULT + `}}`

@(private, require_results)
expect_decode_error :: proc(t: ^testing.T, err: rpc.Error, want: rpc.Decode_Error) -> bool {
	de, ok := err.(rpc.Decode_Error)
	return ok && de == want
}

@(private, require_results)
expect_transport_error :: proc(t: ^testing.T, err: rpc.Error, want: rpc.Transport_Error) -> bool {
	te, ok := err.(rpc.Transport_Error)
	return ok && te == want
}

@(private)
destroy_parsed :: proc(sub_id, result_raw: string) {
	if len(sub_id) > 0 {
		delete(sub_id)
	}
	if len(result_raw) > 0 {
		delete(result_raw)
	}
}

@(test)
test_ws_subscription_parse_notification :: proc(t: ^testing.T) {
	id, result, err := ws_subscription_parse_notification(new_heads_notification)
	testing.expect(t, err == nil)
	testing.expect_value(t, id, TEST_SUB_ID)
	testing.expect_value(t, result, NEW_HEADS_RESULT)
	destroy_parsed(id, result)

	id, result, err = ws_subscription_parse_notification(logs_notification)
	testing.expect(t, err == nil)
	testing.expect_value(t, id, TEST_SUB_ID)
	testing.expect_value(t, result, LOGS_RESULT)
	destroy_parsed(id, result)

	_, _, short_err := ws_subscription_parse_notification(
		new_heads_notification,
		u64(len(new_heads_notification)) - 1,
	)
	testing.expect(t, expect_transport_error(t, short_err, .Response_Too_Large))

	exact_id, exact_result, exact_err := ws_subscription_parse_notification(
		new_heads_notification,
		u64(len(new_heads_notification)),
	)
	testing.expect(t, exact_err == nil)
	testing.expect_value(t, exact_id, TEST_SUB_ID)
	testing.expect_value(t, exact_result, NEW_HEADS_RESULT)
	destroy_parsed(exact_id, exact_result)
}

@(test)
test_ws_subscription_parse_rejects_malformed :: proc(t: ^testing.T) {
	bad := []string{
		``,
		`not json`,
		`{"jsonrpc":"2.0","id":1,"result":"0x1"}`,
		`{"jsonrpc":"1.0","method":"eth_subscription","params":{"subscription":"0x1","result":{}}}`,
		`{"jsonrpc":"2.0","method":"eth_newHeads","params":{"subscription":"0x1","result":{}}}`,
		`{"jsonrpc":"2.0","method":"eth_subscription","params":{"subscription":"0x1"}}`,
		`{"jsonrpc":"2.0","method":"eth_subscription","params":{"subscription":1,"result":{}}}`,
		`{"jsonrpc":"2.0","method":"eth_subscription","params":{"result":{}}}`,
		`{"jsonrpc":"2.0","method":"eth_subscription","params":[]}`,
		`{"jsonrpc":"2.0","method":"eth_subscription","result":{},"params":{"subscription":"0x1","result":{}}}`,
		`{"jsonrpc":"2.0","method":"eth_subscription","params":{"subscription":"0x1","result":{}},"error":{}}`,
	}
	for raw in bad {
		id, result, err := ws_subscription_parse_notification(raw)
		testing.expect(t, err != nil)
		testing.expect_value(t, id, "")
		testing.expect_value(t, result, "")
	}
}

@(test)
test_ws_subscription_parse_depth_bound :: proc(t: ^testing.T) {
	b := strings.builder_make()
	defer strings.builder_destroy(&b)
	strings.write_string(&b, `{"jsonrpc":"2.0","method":"eth_subscription","params":{"subscription":"0x1","result":`)
	for _ in 0 ..< 70 {
		strings.write_byte(&b, '[')
	}
	strings.write_string(&b, `0`)
	for _ in 0 ..< 70 {
		strings.write_byte(&b, ']')
	}
	strings.write_string(&b, `}}`)
	raw := strings.to_string(b)
	_, _, err := ws_subscription_parse_notification(raw)
	testing.expect(t, expect_decode_error(t, err, .Invalid_Json))

	strings.builder_reset(&b)
	strings.write_string(&b, `{"jsonrpc":"2.0","method":"eth_subscription","params":{"subscription":"0x1","result":[`)
	for _ in 0 ..< 10 {
		strings.write_byte(&b, '[')
	}
	strings.write_string(&b, `0`)
	for _ in 0 ..< 10 {
		strings.write_byte(&b, ']')
	}
	strings.write_string(&b, `]}}`)
	id, result, ok_err := ws_subscription_parse_notification(strings.to_string(b))
	testing.expect(t, ok_err == nil)
	testing.expect_value(t, id, "0x1")
	testing.expect(t, strings.has_prefix(result, `[[[[`))
	destroy_parsed(id, result)
}

@(test)
test_ws_subscription_decode_new_heads :: proc(t: ^testing.T) {
	header, err := ws_subscription_decode_new_heads(NEW_HEADS_RESULT)
	testing.expect(t, err == nil)
	parent_path, parent_ok := rpc.parse_data_hash(TEST_PARENT_HASH)
	expected_hash, hash_ok := rpc.parse_data_hash(TEST_BLOCK_HASH)
	expected_miner, miner_ok := rpc.parse_data_address(TEST_MINER)
	testing.expect(t, parent_ok == nil && hash_ok == nil && miner_ok == nil)
	testing.expect(t, header.parent_hash == parent_path)
	testing.expect_value(t, header.timestamp, u64(0x66f0c0a0))
	testing.expect_value(t, header.gas_limit, u64(0x1c9c380))
	testing.expect_value(t, header.gas_used, u64(0x5208))
	testing.expect(t, header.miner == expected_miner)
	number, has_number := header.number.?
	testing.expect(t, has_number && number == u64(0x103a8b7))
	hash, has_hash := header.hash.?
	testing.expect(t, has_hash && hash == expected_hash)
	fee, has_fee := header.base_fee_per_gas.?
	testing.expect(t, has_fee && types.u256_eq(fee, types.u256_from_u64(0x3b9aca00)))

	_, bad_type := ws_subscription_decode_new_heads(`[]`)
	testing.expect(t, expect_decode_error(t, bad_type, .Wrong_Type))
	_, missing := ws_subscription_decode_new_heads(`{"gasLimit":"0x1"}`)
	testing.expect(t, expect_decode_error(t, missing, .Missing_Field))
	_, bad_qty := ws_subscription_decode_new_heads(
		`{"parentHash":"` + TEST_PARENT_HASH + `","timestamp":"0x01","gasLimit":"0x1","gasUsed":"0x1","miner":"` + TEST_MINER + `"}`,
	)
	testing.expect(t, expect_decode_error(t, bad_qty, .Invalid_Quantity))
}

@(test)
test_ws_subscription_decode_log :: proc(t: ^testing.T) {
	log, err := ws_subscription_decode_log(LOGS_RESULT)
	testing.expect(t, err == nil)
	expected_addr, addr_ok := rpc.parse_data_address(TEST_LOG_ADDRESS)
	expected_topic, topic_ok := rpc.parse_data_hash(TEST_PARENT_HASH)
	expected_block, block_ok := rpc.parse_data_hash(TEST_BLOCK_HASH)
	testing.expect(t, addr_ok == nil && topic_ok == nil && block_ok == nil)
	testing.expect(t, log.address == expected_addr)
	testing.expect_value(t, len(log.topics), 1)
	if len(log.topics) == 1 {
		testing.expect(t, log.topics[0] == expected_topic)
	}
	testing.expect_value(t, len(log.data), 32)
	block_number, has_number := log.block_number.?
	testing.expect(t, has_number && block_number == u64(0x103a8b7))
	block_hash, has_hash := log.block_hash.?
	testing.expect(t, has_hash && block_hash == expected_block)
	testing.expect(t, !log.removed)
	rpc.log_destroy(&log)

	_, bad := ws_subscription_decode_log(`{}`)
	testing.expect(t, bad != nil)
	_, invalid := ws_subscription_decode_log(`not json`)
	testing.expect(t, expect_decode_error(t, invalid, .Invalid_Json))
}

@(test)
test_ws_subscription_method_match :: proc(t: ^testing.T) {
	testing.expect(t, ws_subscription_method_is_eth(`"eth_subscription"`, context.allocator))
	testing.expect(t, ws_subscription_method_is_eth(`"eth_subscript\u0069on"`, context.allocator))
	testing.expect(t, !ws_subscription_method_is_eth(`"eth_newHeads"`, context.allocator))
	testing.expect(t, !ws_subscription_method_is_eth(`"bad\q"`, context.allocator))
}
