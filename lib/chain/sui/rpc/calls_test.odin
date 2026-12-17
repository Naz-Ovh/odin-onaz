package sui_rpc

import "core:encoding/base64"
import "core:strings"
import "core:testing"
import sui "onaz:chain/sui/core"

BALANCE_RESPONSE :: `{"jsonrpc":"2.0","id":1,"result":` + BALANCE_JSON + `}`
ALL_BALANCES_RESPONSE :: `{"jsonrpc":"2.0","id":1,"result":` + ALL_BALANCES_JSON + `}`
COINS_PAGE_RESPONSE :: `{"jsonrpc":"2.0","id":1,"result":` + COINS_PAGE_JSON + `}`
COINS_PAGE2_RESPONSE :: `{"jsonrpc":"2.0","id":1,"result":` + COINS_PAGE2_JSON + `}`
OBJECT_RESPONSE :: `{"jsonrpc":"2.0","id":1,"result":` + OBJECT_JSON + `}`
MISSING_OBJECT_RESPONSE :: `{"jsonrpc":"2.0","id":1,"result":` + MISSING_OBJECT_JSON + `}`
MULTI_OBJECTS_RESPONSE :: `{"jsonrpc":"2.0","id":1,"result":` + MULTI_OBJECTS_JSON + `}`
DRY_RUN_RESPONSE :: `{"jsonrpc":"2.0","id":1,"result":` + DRY_RUN_JSON + `}`
DRY_RUN_FAILURE_RESPONSE :: `{"jsonrpc":"2.0","id":1,"result":` + DRY_RUN_FAILURE_JSON + `}`
EXECUTE_RESPONSE :: `{"jsonrpc":"2.0","id":1,"result":` + EXECUTE_JSON + `}`
EVENTS_PAGE_RESPONSE :: `{"jsonrpc":"2.0","id":1,"result":` + EVENTS_PAGE_JSON + `}`
EVENTS_PAGE2_RESPONSE :: `{"jsonrpc":"2.0","id":1,"result":` + EVENTS_PAGE2_JSON + `}`

GET_OBJECT_PARAMS :: `["0x53e4567ccafa5f36ce84c80aa8bc9be64e0d5ae796884274aef3005ae6733809",{"showBcs":false,"showContent":true,"showDisplay":false,"showOwner":true,"showPreviousTransaction":true,"showStorageRebate":true,"showType":true}]`

@(test)
test_typed_balances_and_coin_paging :: proc(t: ^testing.T) {
	owner := test_addr(OWNER_HEX)
	mock := Mock_Transport{entries = []Mock_Entry{
		{
			method   = "suix_getBalance",
			params   = `["0xa6f5a7953a75dc632e696cabe60560522a017bf2fb0bd930d1ec22c06f1ee4e4","0x2::sui::SUI"]`,
			response = BALANCE_RESPONSE,
		},
		{
			method   = "suix_getAllBalances",
			params   = `["0xa6f5a7953a75dc632e696cabe60560522a017bf2fb0bd930d1ec22c06f1ee4e4"]`,
			response = ALL_BALANCES_RESPONSE,
		},
		{
			method   = "suix_getCoins",
			params   = `["0xa6f5a7953a75dc632e696cabe60560522a017bf2fb0bd930d1ec22c06f1ee4e4","0x2::sui::SUI",null,null]`,
			response = COINS_PAGE_RESPONSE,
		},
		{
			method   = "suix_getCoins",
			params   = `["0xa6f5a7953a75dc632e696cabe60560522a017bf2fb0bd930d1ec22c06f1ee4e4","0x2::sui::SUI","abcd",2]`,
			response = COINS_PAGE2_RESPONSE,
		},
	}}
	c := client_init(mock)
	defer client_destroy(&c)

	bal, berr := get_balance(&c, owner)
	testing.expect(t, berr == nil)
	testing.expect_value(t, bal.coin_type, "0x2::sui::SUI")
	testing.expect_value(t, bal.coin_object_count, u64(15))
	testing.expect_value(t, bal.total_balance, u128(3000000000))
	funds, has_funds := bal.funds_in_address_balance.?
	testing.expect(t, has_funds && funds == 42)
	balance_destroy(&bal)

	all, aerr := get_all_balances(&c, owner)
	testing.expect(t, aerr == nil)
	testing.expect_value(t, len(all), 1)
	if len(all) == 1 {
		testing.expect_value(t, all[0].total_balance, u128(3000000000))
	}
	balances_destroy(&all)

	page, perr := get_coins(&c, owner)
	testing.expect(t, perr == nil)
	testing.expect_value(t, len(page.data), 3)
	testing.expect_value(t, page.has_next_page, true)
	cursor, has_cursor := page.next_cursor.?
	testing.expect(t, has_cursor && cursor == "abcd")
	if len(page.data) > 0 {
		testing.expect_value(t, page.data[0].version, u64(103626))
		testing.expect_value(t, page.data[0].balance, u64(200000000))
	}
	page2, p2err := get_coins(&c, owner, DEFAULT_COIN_TYPE, cursor, 2)
	testing.expect(t, p2err == nil)
	testing.expect_value(t, len(page2.data), 1)
	testing.expect_value(t, page2.has_next_page, false)
	_, has_next_cursor := page2.next_cursor.?
	testing.expect(t, !has_next_cursor)
	coin_page_destroy(&page2)
	coin_page_destroy(&page)
}

@(test)
test_typed_objects_and_chain_info :: proc(t: ^testing.T) {
	object_id := test_addr(OBJECT_ID_HEX)
	missing_id, _ := sui.address_from_hex("0x999")
	options := Object_Data_Options{
		show_bcs                  = false,
		show_content              = true,
		show_display              = false,
		show_owner                = true,
		show_previous_transaction = true,
		show_storage_rebate       = true,
		show_type                 = true,
	}
	mock := Mock_Transport{entries = []Mock_Entry{
		{method = "sui_getObject", params = GET_OBJECT_PARAMS, response = OBJECT_RESPONSE},
		{
			method   = "sui_getObject",
			params   = `["0x0000000000000000000000000000000000000000000000000000000000000999",{}]`,
			response = MISSING_OBJECT_RESPONSE,
		},
		{
			method   = "sui_multiGetObjects",
			params   = `[["0x77b3482580ee8d5bdc5b824808df54bfec4fc817622e5add0e48f749f01def98","0x9060d87664c26a3f9a509228c21b16dc6797cf787c839a07edc03e6338421091"],{}]`,
			response = MULTI_OBJECTS_RESPONSE,
		},
		{
			method   = "suix_getReferenceGasPrice",
			params   = "[]",
			response = `{"jsonrpc":"2.0","id":1,"result":"1000"}`,
		},
		{
			method   = "sui_getLatestCheckpointSequenceNumber",
			params   = "[]",
			response = `{"jsonrpc":"2.0","id":1,"result":"123456"}`,
		},
		{
			method   = "sui_getChainIdentifier",
			params   = "[]",
			response = `{"jsonrpc":"2.0","id":1,"result":"4f4c1a2e"}`,
		},
	}}
	c := client_init(mock)
	defer client_destroy(&c)

	resp, oerr := get_object(&c, object_id, options)
	testing.expect(t, oerr == nil)
	data, has_data := resp.data.?
	testing.expect(t, has_data)
	if has_data {
		testing.expect(t, data.object_id == object_id)
		testing.expect_value(t, data.version, u64(1))
		testing.expect_value(t, data.digest, "33K5ZXJ3RyubvYaHuEnQ1QXmmbhgtrFwp199dnEbL4n7")
		typ, has_type := data.type_name.?
		testing.expect(t, has_type && typ == "0x2::coin::Coin<0x2::sui::SUI>")
		owner, has_owner := data.owner.?
		testing.expect(t, has_owner)
		if has_owner {
			addr_owner, is_addr := owner.(Owner_Address)
			testing.expect(t, is_addr && addr_owner.address == test_addr(OBJECT_OWNER_HEX))
		}
		content, has_content := data.content_json.?
		testing.expect(t, has_content && len(content) > 0)
	}
	object_response_destroy(&resp)

	missing, merr := get_object(&c, missing_id)
	testing.expect(t, merr == nil)
	_, has_missing_data := missing.data.?
	testing.expect(t, !has_missing_data)
	missing_err, has_missing_err := missing.error.?
	testing.expect(t, has_missing_err)
	if has_missing_err {
		testing.expect(t, missing_err.code == .Not_Exists)
		obj_id, has_obj_id := missing_err.object_id.?
		testing.expect(t, has_obj_id && obj_id == test_addr(OBJECT_ID_HEX))
	}
	object_response_destroy(&missing)

	ids := [2]sui.Address{
		test_addr(MULTI_OBJECT_ID_HEX),
		test_addr(SECOND_OBJECT_ID_HEX),
	}
	objects, mgoerr := multi_get_objects(&c, ids[:])
	testing.expect(t, mgoerr == nil)
	testing.expect_value(t, len(objects), 2)
	if len(objects) == 2 {
		_, has_first := objects[0].data.?
		testing.expect(t, has_first)
		second_err, has_second_err := objects[1].error.?
		testing.expect(t, has_second_err && second_err.code == .Not_Exists)
	}
	object_responses_destroy(&objects)

	gas_price, gerr := get_reference_gas_price(&c)
	testing.expect(t, gerr == nil && gas_price == 1000)
	checkpoint, cerr := get_latest_checkpoint_sequence_number(&c)
	testing.expect(t, cerr == nil && checkpoint == 123456)
	chain_id, cid_err := get_chain_identifier(&c)
	testing.expect(t, cid_err == nil && chain_id == "4f4c1a2e")
	delete(chain_id)
}

@(test)
test_execute_exact_params_from_core_signed_pay_sui :: proc(t: ^testing.T) {
	kp, kerr := sui.keypair_from_mnemonic(TEST_MNEMONIC, "")
	testing.expect_value(t, kerr, sui.Error.None)
	if kerr != .None {
		return
	}
	defer sui.keypair_wipe(&kp)
	recipient, _ := sui.address_from_hex("0x2")
	coin_id, _ := sui.address_from_hex("0x3")
	digest_raw: [32]u8
	digest_raw[31] = 9
	gas := [1]sui.Object_Ref{{
		object_id = coin_id,
		version   = 7,
		digest    = sui.object_digest_from_bytes(digest_raw),
	}}
	tx, txerr := sui.pay_sui(kp.address, recipient, 1000, gas[:], 1000, 1_000_000)
	testing.expect_value(t, txerr, sui.Error.None)
	if txerr != .None {
		return
	}
	defer sui.transaction_data_destroy(&tx)
	tx_bytes, berr := sui.transaction_bytes(tx)
	testing.expect_value(t, berr, sui.Error.None)
	if berr != .None {
		return
	}
	defer delete(tx_bytes)
	sig, serr := sui.sign_transaction(kp, tx_bytes)
	testing.expect_value(t, serr, sui.Error.None)
	if serr != .None {
		return
	}
	defer delete(sig)
	tx_b64, b64err := base64.encode(tx_bytes, base64.ENC_TABLE)
	testing.expect(t, b64err == nil)
	defer delete(tx_b64)

	b := strings.builder_make()
	defer strings.builder_destroy(&b)
	strings.write_string(&b, `["`)
	strings.write_string(&b, tx_b64)
	strings.write_string(&b, `",["`)
	strings.write_string(&b, sig)
	strings.write_string(&b, `"],{"showEffects":true},"WaitForLocalExecution"]`)
	mock := Mock_Transport{entries = []Mock_Entry{
		{
			method   = "sui_executeTransactionBlock",
			params   = strings.to_string(b),
			response = EXECUTE_RESPONSE,
		},
	}}
	c := client_init(mock)
	defer client_destroy(&c)
	sigs := [1]string{sig}
	options := Transaction_Options{show_effects = true}
	result, eerr := execute_transaction_block(
		&c,
		tx_bytes,
		sigs[:],
		options,
		.Wait_For_Local_Execution,
	)
	testing.expect(t, eerr == nil)
	testing.expect_value(t, result.digest, DIGEST_B58)
	effects, has_effects := result.effects.?
	testing.expect(t, has_effects)
	if has_effects {
		testing.expect(t, effects.status.success)
		testing.expect_value(t, effects.gas_used.computation_cost, u64(100))
		testing.expect_value(t, effects.gas_used.storage_rebate, u64(10))
	}
	transaction_block_result_destroy(&result)
}

@(test)
test_typed_dry_run_transaction_and_events :: proc(t: ^testing.T) {
	mock := Mock_Transport{entries = []Mock_Entry{
		{method = "sui_dryRunTransactionBlock", params = `["Ag=="]`, response = DRY_RUN_FAILURE_RESPONSE},
		{method = "sui_dryRunTransactionBlock", params = "", response = DRY_RUN_RESPONSE},
		{
			method   = "sui_getTransactionBlock",
			params   = `["Gx7V6EteEAqSsptc1kbi1nUEMP7mhr4qV2cYS7JjzbBd",{"showBalanceChanges":true,"showEffects":true,"showEvents":true}]`,
			response = EXECUTE_RESPONSE,
		},
		{
			method   = "suix_queryEvents",
			params   = `[{"MoveModule":{"package":"0xa395759ca37c6e1ffc179184e98a6f9a2da5d78f6e34b0e5044ed52a6bc0a1bc","module":"test"}},null,100,false]`,
			response = EVENTS_PAGE_RESPONSE,
		},
		{
			method   = "suix_queryEvents",
			params   = `[{"MoveModule":{"package":"0xa395759ca37c6e1ffc179184e98a6f9a2da5d78f6e34b0e5044ed52a6bc0a1bc","module":"test"}},{"txDigest":"FFwCMgC7FHBLEwfL9JeSeR2EhMAZMykUPVW1kE3HgTMe","eventSeq":"1"},100,false]`,
			response = EVENTS_PAGE2_RESPONSE,
		},
	}}
	c := client_init(mock)
	defer client_destroy(&c)

	tx_bytes := []u8{0x01}
	dry, derr := dry_run_transaction_block(&c, tx_bytes)
	testing.expect(t, derr == nil)
	testing.expect(t, dry.effects.status.success)
	testing.expect_value(t, dry.effects.gas_used.computation_cost, u64(100))
	testing.expect_value(t, len(dry.balance_changes), 1)
	if len(dry.balance_changes) == 1 {
		testing.expect_value(t, dry.balance_changes[0].amount, i128(-1010))
	}
	dry_run_result_destroy(&dry)

	failed, ferr := dry_run_transaction_block(&c, []u8{0x02})
	testing.expect(t, ferr == nil)
	testing.expect(t, !failed.effects.status.success)
	testing.expect_value(t, failed.effects.status.error, "InsufficientGas")
	dry_run_result_destroy(&failed)

	tx_options := Transaction_Options{
		show_balance_changes = true,
		show_effects         = true,
		show_events          = true,
	}
	tx_result, terr := get_transaction_block(&c, DIGEST_B58, tx_options)
	testing.expect(t, terr == nil)
	testing.expect_value(t, tx_result.digest, DIGEST_B58)
	testing.expect_value(t, len(tx_result.balance_changes), 1)
	transaction_block_result_destroy(&tx_result)

	package_id := test_addr("0xa395759ca37c6e1ffc179184e98a6f9a2da5d78f6e34b0e5044ed52a6bc0a1bc")
	filter := Event_Filter_Move_Module{package_id = package_id, module = "test"}
	page, perr := query_events(&c, filter, Event_Id{}, 100, false)
	testing.expect(t, perr == nil)
	testing.expect_value(t, len(page.data), 1)
	testing.expect_value(t, page.has_next_page, true)
	cursor, has_cursor := page.next_cursor.?
	testing.expect(t, has_cursor && cursor.event_seq == 1)
	if len(page.data) == 1 {
		testing.expect_value(t, page.data[0].id.event_seq, u64(1))
		testing.expect_value(t, page.data[0].transaction_module, "test")
	}
	page2, p2err := query_events(&c, filter, cursor, 100, false)
	testing.expect(t, p2err == nil)
	testing.expect_value(t, len(page2.data), 1)
	testing.expect_value(t, page2.has_next_page, false)
	if len(page2.data) == 1 {
		testing.expect_value(t, page2.data[0].id.tx_digest, "FUMhRSj76es8MYeaRYeaBnppk56cuEehKwL2CiU82U7B")
	}
	event_page_destroy(&page2)
	event_page_destroy(&page)
}

@(test)
test_rpc_error_object :: proc(t: ^testing.T) {
	mock := Mock_Transport{entries = []Mock_Entry{{
		method   = "suix_getBalance",
		params   = `["0xa6f5a7953a75dc632e696cabe60560522a017bf2fb0bd930d1ec22c06f1ee4e4","0x2::sui::SUI"]`,
		response = `{"jsonrpc":"2.0","id":1,"error":{"code":-32000,"message":"Account not found","data":"details"}}`,
	}}}
	c := client_init(mock)
	defer client_destroy(&c)
	_, err := get_balance(&c, test_addr(OWNER_HEX))
	matched := false
	switch e in err {
	case Rpc_Error:
		matched = true
		testing.expect_value(t, e.code, i64(-32000))
		testing.expect_value(t, e.message, "Account not found")
		testing.expect_value(t, e.data, "details")
	case Transport_Error, Decode_Error, sui.Error, Operation_Error:
		testing.expect(t, false, "expected Rpc_Error")
	}
	testing.expect(t, matched)
	error_destroy(&err)
}
