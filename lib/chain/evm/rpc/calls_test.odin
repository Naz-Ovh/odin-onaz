package evm_rpc

import "core:testing"
import types "onaz:chain/evm/types"

ADDR_FROM :: "0xf39fd6e51aad88f6f4ce6ab8827279cfffb92266"
ADDR_TO :: "0x70997970c51812dc3a010c7d01b50e0d17dc79c8"
TX_HASH :: "0x5c504ed432cb51138bcf09aa5e8a410dd4a1e204ef84bfed1be16dfba1b22060"

TX_JSON :: `{"blockHash":"0x88e96d4537bea4d9c05d12549907b32561d3bf31f45aae734cdc119f13406cb6","blockNumber":"0x103a8b7","from":"0xf39fd6e51aad88f6f4ce6ab8827279cfffb92266","gas":"0x5208","gasPrice":"0x3b9aca00","hash":"0x5c504ed432cb51138bcf09aa5e8a410dd4a1e204ef84bfed1be16dfba1b22060","input":"0xa9059cbb","nonce":"0x2a","to":"0x70997970c51812dc3a010c7d01b50e0d17dc79c8","transactionIndex":"0x0","value":"0xde0b6b3a7640000","type":"0x2","maxFeePerGas":"0x77359400","maxPriorityFeePerGas":"0x3b9aca00","chainId":"0x1"}`

LOG_JSON :: `{"address":"0x70997970c51812dc3a010c7d01b50e0d17dc79c8","topics":["0x5c504ed432cb51138bcf09aa5e8a410dd4a1e204ef84bfed1be16dfba1b22060"],"data":"0x0000000000000000000000000000000000000000000000000000000000000001","blockNumber":"0x103a8b7","transactionHash":"0x5c504ed432cb51138bcf09aa5e8a410dd4a1e204ef84bfed1be16dfba1b22060","transactionIndex":"0x0","blockHash":"0x88e96d4537bea4d9c05d12549907b32561d3bf31f45aae734cdc119f13406cb6","logIndex":"0x0","removed":false}`

RECEIPT_JSON :: `{"blockHash":"0x88e96d4537bea4d9c05d12549907b32561d3bf31f45aae734cdc119f13406cb6","blockNumber":"0x103a8b7","contractAddress":null,"cumulativeGasUsed":"0x5208","effectiveGasPrice":"0x3b9aca00","from":"0xf39fd6e51aad88f6f4ce6ab8827279cfffb92266","gasUsed":"0x5208","logs":[` + LOG_JSON + `],"status":"0x1","to":"0x70997970c51812dc3a010c7d01b50e0d17dc79c8","transactionHash":"0x5c504ed432cb51138bcf09aa5e8a410dd4a1e204ef84bfed1be16dfba1b22060","transactionIndex":"0x0","type":"0x2"}`

CALL_MOCK_TABLE := []Mock_Entry{
			{
				method   = "eth_chainId",
				params   = "[]",
				response = "{\"jsonrpc\":\"2.0\",\"id\":1,\"result\":\"0x1\"}",
			},
			{
				method   = "eth_blockNumber",
				params   = "[]",
				response = "{\"jsonrpc\":\"2.0\",\"id\":2,\"result\":\"0x103a8b7\"}",
			},
			{
				method   = "eth_getBalance",
				params   = `["0xf39fd6e51aad88f6f4ce6ab8827279cfffb92266","latest"]`,
				response = "{\"jsonrpc\":\"2.0\",\"id\":3,\"result\":\"0x1bc16d674ec80000\"}",
			},
			{
				method   = "eth_getTransactionCount",
				params   = `["0xf39fd6e51aad88f6f4ce6ab8827279cfffb92266","0x7b"]`,
				response = "{\"jsonrpc\":\"2.0\",\"id\":4,\"result\":\"0x2a\"}",
			},
			{
				method   = "eth_gasPrice",
				params   = "[]",
				response = "{\"jsonrpc\":\"2.0\",\"id\":5,\"result\":\"0x3b9aca00\"}",
			},
			{
				method   = "eth_maxPriorityFeePerGas",
				params   = "[]",
				response = "{\"jsonrpc\":\"2.0\",\"id\":6,\"result\":\"0x3b9aca00\"}",
			},
			{
				method   = "eth_feeHistory",
				params   = `["0x4","latest",[25,50,75]]`,
				response = `{"jsonrpc":"2.0","id":7,"result":{"oldestBlock":"0xfff0f7","baseFeePerGas":["0x3b9aca00","0x3b9aca00","0x3b9aca00","0x3b9aca00","0x3b9aca00"],"gasUsedRatio":[0.5,0.75,1,0.25],"reward":[["0x3b9aca00","0x77359400","0xb2d05e00"],["0x3b9aca00","0x77359400","0xb2d05e00"],["0x3b9aca00","0x77359400","0xb2d05e00"],["0x3b9aca00","0x77359400","0xb2d05e00"]]}}`,
			},
			{
				method   = "eth_estimateGas",
				params   = `[{"from":"0xf39fd6e51aad88f6f4ce6ab8827279cfffb92266","to":"0x70997970c51812dc3a010c7d01b50e0d17dc79c8","data":"0xa9059cbb"}]`,
				response = "{\"jsonrpc\":\"2.0\",\"id\":8,\"result\":\"0x5208\"}",
			},
			{
				method   = "eth_call",
				params   = `[{"to":"0x70997970c51812dc3a010c7d01b50e0d17dc79c8","data":"0xa9059cbb"},"latest"]`,
				response = `{"jsonrpc":"2.0","id":9,"result":"0x0000000000000000000000000000000000000000000000000000000000000001"}`,
			},
			{
				method   = "eth_sendRawTransaction",
				params   = `["0x02f801"]`,
				response = `{"jsonrpc":"2.0","id":10,"result":"0x5c504ed432cb51138bcf09aa5e8a410dd4a1e204ef84bfed1be16dfba1b22060"}`,
			},
			{
				method   = "eth_getCode",
				params   = `["0x70997970c51812dc3a010c7d01b50e0d17dc79c8","latest"]`,
				response = `{"jsonrpc":"2.0","id":11,"result":"0x6080604052600080fd"}`,
			},
			{
				method   = "eth_getStorageAt",
				params   = `["0x70997970c51812dc3a010c7d01b50e0d17dc79c8","0x0","latest"]`,
				response = `{"jsonrpc":"2.0","id":12,"result":"0x000000000000000000000000000000000000000000000000000000000000002a"}`,
			},
			{
				method   = "eth_getTransactionReceipt",
				params   = `["0x5c504ed432cb51138bcf09aa5e8a410dd4a1e204ef84bfed1be16dfba1b22060"]`,
				response = "{\"jsonrpc\":\"2.0\",\"id\":13,\"result\":" + RECEIPT_JSON + "}",
			},
			{
				method   = "eth_getTransactionByHash",
				params   = `["0x5c504ed432cb51138bcf09aa5e8a410dd4a1e204ef84bfed1be16dfba1b22060"]`,
				response = "{\"jsonrpc\":\"2.0\",\"id\":14,\"result\":" + TX_JSON + "}",
			},
			{
				method   = "eth_getBlockByNumber",
				params   = `["latest",false]`,
				response = `{"jsonrpc":"2.0","id":15,"result":{"baseFeePerGas":"0x3b9aca00","difficulty":"0x0","extraData":"0x","gasLimit":"0x1c9c380","gasUsed":"0x5208","hash":"0x88e96d4537bea4d9c05d12549907b32561d3bf31f45aae734cdc119f13406cb6","logsBloom":"0x00","miner":"0xf39fd6e51aad88f6f4ce6ab8827279cfffb92266","nonce":"0x0000000000000000","number":"0x103a8b7","parentHash":"0x5c504ed432cb51138bcf09aa5e8a410dd4a1e204ef84bfed1be16dfba1b22060","timestamp":"0x66f0c0a0","transactions":["0x5c504ed432cb51138bcf09aa5e8a410dd4a1e204ef84bfed1be16dfba1b22060"],"uncles":[]}}`,
			},
			{
				method   = "eth_getBlockByNumber",
				params   = `["latest",true]`,
				response = "{\"jsonrpc\":\"2.0\",\"id\":16,\"result\":{\"baseFeePerGas\":\"0x3b9aca00\",\"gasLimit\":\"0x1c9c380\",\"gasUsed\":\"0x5208\",\"hash\":\"0x88e96d4537bea4d9c05d12549907b32561d3bf31f45aae734cdc119f13406cb6\",\"miner\":\"0xf39fd6e51aad88f6f4ce6ab8827279cfffb92266\",\"number\":\"0x103a8b7\",\"parentHash\":\"0x5c504ed432cb51138bcf09aa5e8a410dd4a1e204ef84bfed1be16dfba1b22060\",\"timestamp\":\"0x66f0c0a0\",\"transactions\":[" + TX_JSON + "]}}",
			},
			{
				method   = "eth_getLogs",
				params   = `[{"fromBlock":"0x0","toBlock":"latest","address":"0x70997970c51812dc3a010c7d01b50e0d17dc79c8","topics":["0x5c504ed432cb51138bcf09aa5e8a410dd4a1e204ef84bfed1be16dfba1b22060",null]}]`,
				response = "{\"jsonrpc\":\"2.0\",\"id\":17,\"result\":[" + LOG_JSON + "]}",
			},
}

@(private)
make_calls_mock :: proc() -> Mock_Transport {
	return Mock_Transport{entries = CALL_MOCK_TABLE}
}

@(test)
test_typed_basic_calls :: proc(t: ^testing.T) {
	c := client_init(make_calls_mock())
	defer client_destroy(&c)

	cid, e0 := chain_id(&c)
	testing.expect(t, e0 == nil && cid == 1)
	bn, e1 := block_number(&c)
	testing.expect(t, e1 == nil && bn == 0x103a8b7)
	from := test_addr(ADDR_FROM)
	bal, e2 := get_balance(&c, from, Block_Tag_Name.Latest)
	testing.expect(t, e2 == nil)
	testing.expect(t, types.u256_eq(bal, types.u256_from_u64(0x1bc16d674ec80000)))
	nonce, e3 := get_transaction_count(&c, from, Block_Tag(u64(123)))
	testing.expect(t, e3 == nil && nonce == 42)
	gp, e4 := gas_price(&c)
	testing.expect(t, e4 == nil && types.u256_eq(gp, types.u256_from_u64(0x3b9aca00)))
	mp, e5 := max_priority_fee_per_gas(&c)
	testing.expect(t, e5 == nil && types.u256_eq(mp, types.u256_from_u64(0x3b9aca00)))
}

@(test)
test_typed_fee_history_and_calls :: proc(t: ^testing.T) {
	c := client_init(make_calls_mock())
	defer client_destroy(&c)

	fh, e0 := fee_history(&c, 4, Block_Tag_Name.Latest, []f64{25, 50, 75})
	testing.expect(t, e0 == nil)
	testing.expect_value(t, fh.oldest_block, u64(0xfff0f7))
	testing.expect_value(t, len(fh.base_fee_per_gas), 5)
	testing.expect(t, types.u256_eq(fh.base_fee_per_gas[0], types.u256_from_u64(0x3b9aca00)))
	testing.expect_value(t, len(fh.gas_used_ratio), 4)
	testing.expect_value(t, fh.gas_used_ratio[1], 0.75)
	testing.expect_value(t, len(fh.reward), 4)
	testing.expect_value(t, len(fh.reward[0]), 3)
	testing.expect(t, types.u256_eq(fh.reward[0][2], types.u256_from_u64(0xb2d05e00)))
	fee_history_destroy(&fh)

	data := []u8{0xa9, 0x05, 0x9c, 0xbb}
	from := test_addr(ADDR_FROM)
	to := test_addr(ADDR_TO)
	est, e1 := estimate_gas(&c, Call_Request{from = from, to = to, data = data})
	testing.expect(t, e1 == nil && est == 21000)
	ret, e2 := call(&c, Call_Request{to = to, data = data}, Block_Tag_Name.Latest)
	testing.expect(t, e2 == nil && len(ret) == 32 && ret[31] == 1)
	delete(ret)
	h, e3 := send_raw_transaction(&c, []u8{0x02, 0xf8, 0x01})
	testing.expect(t, e3 == nil && h == test_hash(TX_HASH))
	code, e4 := get_code(&c, to, Block_Tag_Name.Latest)
	testing.expect(t, e4 == nil && len(code) == 9 && code[0] == 0x60 && code[8] == 0xfd)
	delete(code)
	slot, e5 := get_storage_at(&c, to, types.u256_from_u64(0), Block_Tag_Name.Latest)
	testing.expect(t, e5 == nil && types.u256_eq(slot, types.u256_from_u64(0x2a)))
}

@(test)
test_typed_receipt_tx_block_logs :: proc(t: ^testing.T) {
	c := client_init(make_calls_mock())
	defer client_destroy(&c)

	tx_hash := test_hash(TX_HASH)
	maybe_rec, e0 := get_transaction_receipt(&c, tx_hash)
	testing.expect(t, e0 == nil)
	rec, has_rec := maybe_rec.?
	testing.expect(t, has_rec)
	if has_rec {
		testing.expect(t, rec.transaction_hash == tx_hash)
		testing.expect_value(t, rec.status.(u64), u64(1))
		testing.expect_value(t, rec.gas_used, u64(21000))
		testing.expect_value(t, len(rec.logs), 1)
		testing.expect(t, rec.logs[0].address == test_addr(ADDR_TO))
		testing.expect_value(t, len(rec.logs[0].topics), 1)
		testing.expect_value(t, len(rec.logs[0].data), 32)
		receipt_destroy(&rec)
	}

	maybe_tx, e1 := get_transaction_by_hash(&c, tx_hash)
	testing.expect(t, e1 == nil)
	tx, has_tx := maybe_tx.?
	testing.expect(t, has_tx)
	if has_tx {
		testing.expect(t, tx.hash == tx_hash)
		testing.expect_value(t, tx.nonce, u64(42))
		testing.expect_value(t, len(tx.input), 4)
		testing.expect(t, types.u256_eq(tx.value, types.u256_from_u64(0xde0b6b3a7640000)))
		testing.expect_value(t, tx.chain_id.(u64), u64(1))
		transaction_info_destroy(&tx)
	}

	maybe_block, e2 := get_block_by_number(&c, Block_Tag_Name.Latest, false)
	testing.expect(t, e2 == nil)
	block, has_block := maybe_block.?
	testing.expect(t, has_block)
	if has_block {
		testing.expect_value(t, len(block.transaction_hashes), 1)
		testing.expect(t, block.transaction_hashes[0] == tx_hash)
		testing.expect_value(t, len(block.transactions), 0)
		testing.expect_value(t, block.number.(u64), u64(0x103a8b7))
		testing.expect(t, types.u256_eq(block.base_fee_per_gas.(types.U256), types.u256_from_u64(0x3b9aca00)))
		block_header_destroy(&block)
	}

	maybe_full, e3 := get_block_by_number(&c, Block_Tag_Name.Latest, true)
	testing.expect(t, e3 == nil)
	full, has_full := maybe_full.?
	testing.expect(t, has_full)
	if has_full {
		testing.expect_value(t, len(full.transactions), 1)
		testing.expect(t, full.transactions[0].hash == tx_hash)
		testing.expect_value(t, len(full.transaction_hashes), 0)
		block_header_destroy(&full)
	}

	to := test_addr(ADDR_TO)
	topic := test_hash(TX_HASH)
	filter := Log_Filter{
		from_block = u64(0),
		to_block   = Block_Tag_Name.Latest,
		address    = to,
		topics     = []Maybe(types.Hash){topic, nil},
	}
	logs, e4 := get_logs(&c, filter)
	testing.expect(t, e4 == nil)
	testing.expect_value(t, len(logs), 1)
	if len(logs) == 1 {
		testing.expect(t, logs[0].address == to)
		testing.expect_value(t, len(logs[0].topics), 1)
		testing.expect_value(t, len(logs[0].data), 32)
		testing.expect_value(t, logs[0].removed, false)
	}
	logs_destroy(&logs)
}

@(test)
test_null_receipt_and_null_tx :: proc(t: ^testing.T) {
	mock := Mock_Transport{
		entries = []Mock_Entry{
			{
				method   = "eth_getTransactionReceipt",
				params   = `["0x5c504ed432cb51138bcf09aa5e8a410dd4a1e204ef84bfed1be16dfba1b22060"]`,
				response = `{"jsonrpc":"2.0","id":1,"result":null}`,
			},
			{
				method   = "eth_getTransactionByHash",
				params   = `["0x5c504ed432cb51138bcf09aa5e8a410dd4a1e204ef84bfed1be16dfba1b22060"]`,
				response = `{"jsonrpc":"2.0","id":2,"result":null}`,
			},
		},
	}
	c := client_init(mock)
	defer client_destroy(&c)
	h := test_hash(TX_HASH)
	rec, e0 := get_transaction_receipt(&c, h)
	testing.expect(t, e0 == nil)
	_, has_rec := rec.?
	testing.expect(t, !has_rec)
	tx, e1 := get_transaction_by_hash(&c, h)
	testing.expect(t, e1 == nil)
	_, has_tx := tx.?
	testing.expect(t, !has_tx)
}
