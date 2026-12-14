package mirror

import "base:runtime"
import "core:testing"
import "onaz:net/http"
import core "onaz:chain/hedera/core"

// Recorded-style mirror JSON: real testnet response shapes with
// long arrays (transactions, public keys) trimmed to one entry.
ACCOUNT_JSON :: `{"account":"0.0.2","alias":null,"auto_renew_period":105825166,"balance":{"balance":3384347739420820540,"timestamp":"1797282537.538204132","tokens":[{"token_id":"0.0.200001","balance":8}]},"created_timestamp":"1706812520.644859498","decline_reward":false,"deleted":false,"ethereum_nonce":0,"evm_address":"0x0000000000000000000000000000000000000002","expiry_timestamp":"1812637686.644859498","key":{"_type":"ED25519","key":"e06b22e0966108fa5d63fc6ae53f9824319b891cd4d6050dbf2b242be7e13344"},"max_automatic_token_associations":0,"memo":"","pending_reward":0,"receiver_sig_required":false,"staked_account_id":null,"staked_node_id":null,"stake_period_start":null,"transactions":[],"links":{"next":null}}`

BALANCES_JSON :: `{"timestamp":"1797282549.003339104","balances":[{"account":"0.0.2","balance":3384347739420820547,"tokens":[]}],"links":{"next":null}}`

TOKENS_PAGE1 :: `{"tokens":[{"automatic_association":true,"balance":5,"created_timestamp":"123456789.000000001","decimals":3,"freeze_status":"UNFROZEN","kyc_status":"GRANTED","token_id":"0.0.27335"}],"links":{"next":"/api/v1/accounts/0.0.2/tokens?limit=1&token.id=gt:0.0.27335"}}`
TOKENS_PAGE2 :: `{"tokens":[{"automatic_association":false,"balance":9,"created_timestamp":"123456790.000000002","decimals":0,"freeze_status":"UNFROZEN","kyc_status":"NOT_APPLICABLE","token_id":"0.0.30000"}],"links":{"next":null}}`

TX1_JSON :: `{"batch_key":null,"bytes":null,"charged_tx_fee":7,"consensus_timestamp":"1234567890.000000007","entity_id":"0.0.2281979","max_fee":"33","memo_base64":null,"name":"CRYPTOTRANSFER","nft_transfers":[{"is_approval":true,"receiver_account_id":"0.0.121","sender_account_id":"0.0.122","serial_number":1,"token_id":"0.0.123"}],"node":"0.0.3","nonce":0,"parent_consensus_timestamp":null,"result":"SUCCESS","scheduled":false,"staking_reward_transfers":[],"token_transfers":[{"token_id":"0.0.90000","account":"0.0.9","amount":1200,"is_approval":false}],"transaction_hash":"vigzKe2J7fv4ktHBbNTSzQmKq7Lzdq1/lJMmHT+a2KgvdhAuadlvS4eKeqKjIRmW","transaction_id":"0.0.8-1234567890-000000006","transfers":[{"account":"0.0.3","amount":2,"is_approval":false},{"account":"0.0.8","amount":-3,"is_approval":false}],"valid_duration_seconds":"120","valid_start_timestamp":"1234567890.000000006"}`

TX2_JSON :: `{"charged_tx_fee":11,"consensus_timestamp":"1234567891.000000002","entity_id":null,"max_fee":50,"memo_base64":"","name":"CONSENSUSSUBMITMESSAGE","nft_transfers":[],"node":"0.0.4","nonce":1,"result":"SUCCESS","scheduled":false,"token_transfers":[],"transaction_hash":"F63PddJUyCYOiLJOIUyM5BaHg9XWvJyH9ILxYpmsLAhAQLOTXr4V0oGY6duGJWhw","transaction_id":"0.0.9-1234567891-000000001","transfers":[{"account":"0.0.9","amount":-11,"is_approval":false}],"valid_duration_seconds":"120","valid_start_timestamp":"1234567891.000000001"}`

TX_PAGE1 :: `{"transactions":[` + TX1_JSON + `],"links":{"next":"/api/v1/transactions?limit=1&timestamp=lt:1234567890.000000007"}}`
TX_PAGE2 :: `{"transactions":[` + TX2_JSON + `],"links":{"next":null}}`
TX_BY_ID :: `{"transactions":[` + TX1_JSON + `]}`

EXCHANGE_JSON :: `{"current_rate":{"cent_equivalent":139086,"expiration_time":1797285600,"hbar_equivalent":30000},"next_rate":{"cent_equivalent":138005,"expiration_time":1797289200,"hbar_equivalent":30000},"timestamp":"1797282061.427137732"}`

FEES_JSON :: `{"fees":[{"gas":183,"transaction_type":"ContractCall"},{"gas":183,"transaction_type":"ContractCreate"},{"gas":183,"transaction_type":"EthereumTransaction"}],"timestamp":"1796148000.110780008"}`

NODES_PAGE1 :: `{"nodes":[{"admin_key":{"_type":"ED25519","key":"c67e3c4172e3eea8e4f45714240e453ab8702e7fc13d7ea58e523e6caeb8a38e"},"decline_reward":false,"description":"Hosted by Hedera","file_id":"0.0.102","memo":null,"node_account_id":"0.0.3","node_id":0,"service_endpoints":[{"domain_name":"","ip_address_v4":"34.94.106.61","port":50211},{"domain_name":"","ip_address_v4":"50.18.132.211","port":50212}]}],"links":{"next":"/api/v1/network/nodes?limit=1&node.id=gt:0"}}`
NODES_PAGE2 :: `{"nodes":[{"decline_reward":true,"description":"Other","file_id":"0.0.102","memo":"0.0.4","node_account_id":"0.0.4","node_id":1,"service_endpoints":[{"domain_name":"node2.example","ip_address_v4":"10.0.0.5","port":50211}]}],"links":{"next":null}}`

CONTRACT_RESULT_JSON :: `{"result":"0x0000000000005710"}`

NOT_FOUND_JSON :: `{"_status":{"messages":[{"message":"Not found"}]}}`

CONTRACT_CALL_BODY :: `{"to":"0x0000000000000000000000000000000000000002","data":"0x47f1aae7","estimate":false}`
CONTRACT_CALL_BODY_EST :: `{"to":"0x0000000000000000000000000000000000000002","data":"0x47f1aae7","from":"0x00000000000000000000000000000000000004e2","estimate":true}`

TX_FILTER_PATH :: "/api/v1/transactions?account.id=0.0.2&transactiontype=CRYPTOTRANSFER&result=success&timestamp=gte:1234567890.000000000&timestamp=lte:1234567899.123456789&limit=1&order=desc"

MOCK_TABLE := []Mock_Entry{
	{method = "GET", path = "/api/v1/accounts/0.0.2", response = ACCOUNT_JSON},
	{method = "GET", path = "/api/v1/accounts/0.0.999999999", response = NOT_FOUND_JSON, status = 404},
	{method = "GET", path = "/api/v1/balances?account.id=0.0.2", response = BALANCES_JSON},
	{method = "GET", path = "/api/v1/accounts/0.0.2/tokens", response = TOKENS_PAGE1},
	{method = "GET", path = "/api/v1/accounts/0.0.2/tokens?limit=1&token.id=gt:0.0.27335", response = TOKENS_PAGE2},
	{method = "GET", path = "/api/v1/transactions", response = TX_PAGE1},
	{method = "GET", path = TX_FILTER_PATH, response = TX_PAGE1},
	{method = "GET", path = "/api/v1/transactions?limit=1&timestamp=lt:1234567890.000000007", response = TX_PAGE2},
	{method = "GET", path = "/api/v1/transactions/0.0.8-1234567890-000000006", response = TX_BY_ID},
	{method = "GET", path = "/api/v1/network/exchangerate", response = EXCHANGE_JSON},
	{method = "GET", path = "/api/v1/network/fees", response = FEES_JSON},
	{method = "GET", path = "/api/v1/network/nodes", response = NODES_PAGE1},
	{method = "GET", path = "/api/v1/network/nodes?limit=1&node.id=gt:0", response = NODES_PAGE2},
	{method = "POST", path = "/api/v1/contracts/call", request_body = CONTRACT_CALL_BODY, response = CONTRACT_RESULT_JSON},
	{method = "POST", path = "/api/v1/contracts/call", request_body = CONTRACT_CALL_BODY_EST, response = CONTRACT_RESULT_JSON},
}

make_mock_client :: proc() -> Client {
	return client_init(Mock_Transport{entries = MOCK_TABLE})
}

@(test)
test_account_info_and_balance :: proc(t: ^testing.T) {
	c := make_mock_client()
	defer client_destroy(&c)

	info, err := account_info(&c, "0.0.2")
	testing.expect(t, err == nil)
	testing.expect_value(t, info.account.num, u64(2))
	testing.expect_value(t, info.balance, i64(3384347739420820540))
	testing.expect(t, info.has_balance)
	if bal_ts, ok := info.balance_timestamp.?; ok {
		testing.expect_value(t, bal_ts.seconds, i64(1797282537))
		testing.expect_value(t, bal_ts.nanos, i32(538204132))
	} else {
		testing.expect(t, false, "balance timestamp")
	}
	testing.expect_value(t, len(info.tokens), 1)
	if len(info.tokens) == 1 {
		testing.expect_value(t, info.tokens[0].token_id.num, u64(200001))
		testing.expect_value(t, info.tokens[0].balance, i64(8))
	}
	if evm_addr, ok := info.evm_address.?; ok {
		testing.expect_value(t, evm_addr[19], u8(2))
	} else {
		testing.expect(t, false, "evm address")
	}
	testing.expect_value(t, info.memo, "")
	if arp, ok := info.auto_renew_period.?; ok {
		testing.expect_value(t, arp, i64(105825166))
	} else {
		testing.expect(t, false, "auto renew")
	}
	if key_info, ok := info.key.?; ok {
		testing.expect_value(t, key_info.type_name, "ED25519")
		testing.expect_value(t, len(key_info.key_hex), 64)
		if pub, pok := key_info.public_key.?; pok {
			_, is_ed := pub.(core.Ed25519_Public_Key)
			testing.expect(t, is_ed)
		} else {
			testing.expect(t, false, "parsed public key")
		}
	} else {
		testing.expect(t, false, "key")
	}
	account_info_destroy(&info)

	bal, berr := account_balance(&c, "0.0.2")
	testing.expect(t, berr == nil)
	testing.expect_value(t, bal.account.num, u64(2))
	testing.expect_value(t, bal.balance, i64(3384347739420820547))
	balance_destroy(&bal)
}

@(test)
test_token_balances_paging :: proc(t: ^testing.T) {
	c := make_mock_client()
	defer client_destroy(&c)

	page, err := token_balances_page(&c, "0.0.2", 0, .Default)
	testing.expect(t, err == nil)
	testing.expect_value(t, len(page.token_balances), 1)
	testing.expect_value(t, page.next_path, "/api/v1/accounts/0.0.2/tokens?limit=1&token.id=gt:0.0.27335")
	token_balance_page_destroy(&page)

	all, aerr := token_balances_all(&c, "0.0.2", 10)
	testing.expect(t, aerr == nil)
	testing.expect_value(t, len(all), 2)
	if len(all) == 2 {
		testing.expect_value(t, all[0].token_id.num, u64(27335))
		testing.expect_value(t, all[0].balance, i64(5))
		testing.expect_value(t, all[1].token_id.num, u64(30000))
		testing.expect_value(t, all[1].balance, i64(9))
	}
	tokens := all
	token_balances_destroy(&tokens)

	_, bound_err := token_balances_all(&c, "0.0.2", 1)
	bound_copy := bound_err
	testing.expect(t, bound_err != nil)
	if derr, ok := bound_copy.(Decode_Error); ok {
		testing.expect_value(t, derr, Decode_Error.Too_Many_Pages)
	} else {
		testing.expect(t, false, "expected Too_Many_Pages")
	}
	error_destroy(&bound_err)
}

@(test)
test_transactions_and_by_id :: proc(t: ^testing.T) {
	c := make_mock_client()
	defer client_destroy(&c)

	filter := Transaction_Filter{
		account          = "0.0.2",
		transaction_type = "CRYPTOTRANSFER",
		result           = .Success,
		timestamp_from   = core.Timestamp{seconds = 1234567890},
		timestamp_to     = core.Timestamp{seconds = 1234567899, nanos = 123456789},
		limit            = 1,
		order            = .Desc,
	}
	path, path_err := transactions_path(filter)
	testing.expect(t, path_err == nil)
	testing.expect_value(t, path, TX_FILTER_PATH)
	defer delete(path)

	page, err := transactions_page(&c, filter)
	testing.expect(t, err == nil)
	testing.expect_value(t, len(page.transactions), 1)
	if len(page.transactions) == 1 {
		tx := page.transactions[0]
		testing.expect_value(t, tx.transaction_id.account.num, u64(8))
		testing.expect_value(t, tx.transaction_id.valid_start.seconds, i64(1234567890))
		testing.expect_value(t, tx.transaction_id.valid_start.nanos, i32(6))
		testing.expect_value(t, tx.consensus_timestamp.nanos, i32(7))
		testing.expect_value(t, tx.type_name, "CRYPTOTRANSFER")
		testing.expect_value(t, tx.result, "SUCCESS")
		testing.expect_value(t, tx.charged_tx_fee, i64(7))
		testing.expect_value(t, tx.max_fee, i64(33))
		testing.expect_value(t, len(tx.transfers), 2)
		if len(tx.transfers) == 2 {
			testing.expect_value(t, tx.transfers[1].amount, i64(-3))
		}
		testing.expect_value(t, len(tx.token_transfers), 1)
		testing.expect_value(t, len(tx.nft_transfers), 1)
		if len(tx.nft_transfers) == 1 {
			testing.expect_value(t, tx.nft_transfers[0].serial_number, i64(1))
		}
	}
	transactions_page_destroy(&page)

	all, aerr := transactions_all(&c, Transaction_Filter{}, 10)
	testing.expect(t, aerr == nil)
	testing.expect_value(t, len(all), 2)
	txs := all
	transactions_destroy(&txs)

	tid, terr := transaction_id_parse("0.0.8-1234567890-000000006")
	testing.expect(t, terr == nil)
	one, berr := transaction_by_id(&c, tid)
	testing.expect(t, berr == nil)
	testing.expect_value(t, one.type_name, "CRYPTOTRANSFER")
	transaction_destroy(&one)
}

@(test)
test_network_endpoints :: proc(t: ^testing.T) {
	c := make_mock_client()
	defer client_destroy(&c)

	rates, err := exchange_rate(&c)
	testing.expect(t, err == nil)
	testing.expect_value(t, rates.current_rate.cent_equivalent, i64(139086))
	testing.expect_value(t, rates.current_rate.hbar_equivalent, i64(30000))
	testing.expect_value(t, rates.next_rate.cent_equivalent, i64(138005))
	if ts, ok := rates.timestamp.?; ok {
		testing.expect_value(t, ts.seconds, i64(1797282061))
	}

	fees, ferr := network_fees(&c)
	testing.expect(t, ferr == nil)
	testing.expect_value(t, len(fees.fees), 3)
	if len(fees.fees) == 3 {
		testing.expect_value(t, fees.fees[0].transaction_type, "ContractCall")
		testing.expect_value(t, fees.fees[2].gas, i64(183))
	}
	network_fees_destroy(&fees)

	nodes, nerr := network_nodes_all(&c, 10)
	testing.expect(t, nerr == nil)
	testing.expect_value(t, len(nodes), 2)
	if len(nodes) == 2 {
		testing.expect_value(t, nodes[0].node_account_id.num, u64(3))
		testing.expect_value(t, nodes[0].node_id, i64(0))
		testing.expect_value(t, len(nodes[0].service_endpoints), 2)
		if len(nodes[0].service_endpoints) == 2 {
			testing.expect_value(t, nodes[0].service_endpoints[0].ip_address_v4, "34.94.106.61")
			testing.expect_value(t, nodes[0].service_endpoints[0].port, i64(50211))
		}
		testing.expect_value(t, nodes[1].node_account_id.num, u64(4))
	}
	node_slice := nodes
	network_nodes_destroy(&node_slice)
}

@(test)
test_contract_call :: proc(t: ^testing.T) {
	to: [20]u8
	to[19] = 2
	from_addr_val: [20]u8
	from_addr_val[18] = 0x04
	from_addr_val[19] = 0xe2
	c := make_mock_client()
	defer client_destroy(&c)

	body, berr := contract_call_body(to, []u8{0x47, 0xf1, 0xaa, 0xe7}, nil, false)
	testing.expect(t, berr == nil)
	testing.expect_value(t, string(body), CONTRACT_CALL_BODY)
	defer delete(body)

	result, cerr := contract_call(&c, to, []u8{0x47, 0xf1, 0xaa, 0xe7})
	testing.expect(t, cerr == nil)
	testing.expect_value(t, len(result), 8)
	if len(result) == 8 {
		testing.expect_value(t, result[6], u8(0x57))
		testing.expect_value(t, result[7], u8(0x10))
	}
	delete(result)

	est, eerr := contract_call(&c, to, []u8{0x47, 0xf1, 0xaa, 0xe7}, from_addr_val, true)
	testing.expect(t, eerr == nil)
	testing.expect_value(t, len(est), 8)
	delete(est)
}

@(test)
test_not_found_error :: proc(t: ^testing.T) {
	c := make_mock_client()
	defer client_destroy(&c)

	_, err := account_info(&c, "0.0.999999999")
	testing.expect(t, err != nil)
	if merr, ok := err.(Mirror_Error); ok {
		testing.expect_value(t, merr.status, u16(404))
		testing.expect_value(t, len(merr.messages), 1)
		if len(merr.messages) == 1 {
			testing.expect_value(t, merr.messages[0].message, "Not found")
		}
	} else {
		testing.expect(t, false, "expected Mirror_Error")
	}
	error_destroy(&err)
	testing.expect(t, err == nil)
}

custom_big_send :: proc(user: rawptr, method: http.Method, path: string, body: []u8, allocator: runtime.Allocator) -> (Transport_Response, Error) {
	_ = user
	_ = method
	_ = path
	_ = body
	big := make([]u8, 64, allocator)
	for i in 0 ..< len(big) {
		big[i] = 'x'
	}
	return Transport_Response{status = 200, body = big}, nil
}

@(test)
test_response_cap_and_mock_miss :: proc(t: ^testing.T) {
	custom := Custom_Transport{send = custom_big_send}
	c := client_init(custom)
	defer client_destroy(&c)
	c.max_response_bytes = 10
	_, err := account_info(&c, "0.0.2")
	testing.expect(t, err != nil)
	if terr, ok := err.(Transport_Error); ok {
		testing.expect_value(t, terr, Transport_Error.Response_Too_Large)
	} else {
		testing.expect(t, false, "expected Response_Too_Large")
	}
	error_destroy(&err)

	mc := make_mock_client()
	defer client_destroy(&mc)
	_, merr := account_info(&mc, "0.0.777")
	testing.expect(t, merr != nil)
	if terr, ok := merr.(Transport_Error); ok {
		testing.expect_value(t, terr, Transport_Error.Not_Found)
	} else {
		testing.expect(t, false, "expected Not_Found")
	}
	error_destroy(&merr)
}

@(test)
test_strict_decode_rejections :: proc(t: ^testing.T) {
	_, ferr := decode_account_info(`{"account":"0.0.2","balance":{"balance":1.5,"timestamp":"1.000000001","tokens":[]}}`, context.temp_allocator)
	testing.expect(t, ferr != nil)
	if derr, ok := ferr.(Decode_Error); ok {
		testing.expect_value(t, derr, Decode_Error.Wrong_Type)
	} else {
		testing.expect(t, false, "expected Wrong_Type for float balance")
	}

	_, terr := decode_account_info(`{"account":"0.0.2","created_timestamp":"12.1234567890"}`, context.temp_allocator)
	testing.expect(t, terr != nil)
	if derr, ok := terr.(Decode_Error); ok {
		testing.expect_value(t, derr, Decode_Error.Invalid_Timestamp)
	} else {
		testing.expect(t, false, "expected Invalid_Timestamp")
	}

	_, berr := decode_account_info(`{"balance":{}}`, context.temp_allocator)
	testing.expect(t, berr != nil)

	_, jerr := decode_transactions_page(`{not json`, context.temp_allocator)
	testing.expect(t, jerr != nil)
}

@(test)
test_paginator_and_query_builder :: proc(t: ^testing.T) {
	pag, err := paginator_init("/api/v1/transactions?limit=1", 2, context.temp_allocator)
	testing.expect(t, err == nil)
	testing.expect_value(t, paginator_path(&pag), "/api/v1/transactions?limit=1")
	testing.expect(t, !paginator_done(&pag))
	testing.expect(t, paginator_advance(&pag, "/api/v1/transactions?limit=1&timestamp=lt:1.000000001", context.temp_allocator) == nil)
	adv_err := paginator_advance(&pag, "/api/v1/transactions?limit=1&timestamp=lt:0.999999999", context.temp_allocator)
	testing.expect(t, adv_err != nil)
	if derr, ok := adv_err.(Decode_Error); ok {
		testing.expect_value(t, derr, Decode_Error.Too_Many_Pages)
	}
	testing.expect(t, paginator_done(&pag))
	paginator_destroy(&pag, context.temp_allocator)

	_, qerr := transactions_path(Transaction_Filter{limit = 101}, context.temp_allocator)
	testing.expect(t, qerr != nil)
	_, rerr := account_info_path("0.0.2/evil", context.temp_allocator)
	testing.expect(t, rerr != nil)
	built, berr := build_url_path("/api/v1/balances", []Query_Param{{name = "account.id", value = "0.0.2"}})
	testing.expect(t, berr == nil)
	testing.expect_value(t, built, "/api/v1/balances?account.id=0.0.2")
	defer delete(built)
}
