package sol_rpc

import "core:strings"
import "core:testing"
import core "onaz:chain/solana/core"

TEST_MNEMONIC :: "test test test test test test test test test test test junk"
TEST_PAYER :: "oeYf6KAJkLYhBuR8CiGc6L4D4Xtfepr85fuDgA9kq96"
TEST_RECIPIENT :: "AqynRZwvVqUPRwRJXvm6odUb3t93fDjnWe3p6BeuUFxD"
TEST_BLOCKHASH :: "4wBqpZM9xaSheZzJSMawUKKwhdpChKbZ5eu5ky4Vigw"
TEST_SIGNATURE :: "2NWBnh9cm5Zdyn9rfu2XWupZG6m5upHmVQTybNX8ywXabKDnkUBN34kuR3sHytyMMoB6Kvg5tgSkxk6QFS7YzTC5"
TEST_MINT :: "EPjFWdd5AufqSSqeM2qN1xzybapC8G4wEGGkZwyTDt1v"
TEST_TOKEN_ACCOUNT :: "9xQeWvG816bUx9EPjHmaT23yvVM2ZWbrrpZb9PusVFin"
TEST_TOKEN_PROGRAM :: "TokenkegQfeZyiNwAJbNbGKPFXCWuBvf9Ss623VQ5DA"
TEST_SYSTEM_PROGRAM :: "11111111111111111111111111111111"
TEST_TX_BASE64 :: "AUSPgA4x3dMXtH5/n3oibYuvT96C6CcX3e+K266Wpf9FaVoIS03/1zuq6BiVwdu6bcQV1WdGLNZdRwZMIsMM3gIBAAEDC/Mrnw2wlnIDj+o2E5sY+YpfAUnvTOAzLkS5p36Dwi2SRUQfSnUupjKMbY0tKvyzbRMduZikfKBNbV2Fh9CwEgAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAQIDBAUGBwgJCgsMDQ4PEBESExQVFhcYGRobHB0eHyABAgIAAQwCAAAAQEIPAAAAAAA="

ACCOUNT_JSON :: `{"data":["AQIDBA==","base64"],"executable":false,"lamports":2039280,"owner":"TokenkegQfeZyiNwAJbNbGKPFXCWuBvf9Ss623VQ5DA","rentEpoch":18446744073709551615,"space":165}`

TX_JSON :: `{"slot":341198700,"blockTime":1733241600,"version":"legacy","meta":{"err":null,"fee":5000,"preBalances":[10000000000,0,1],"postBalances":[9999994995,1000000,1],"logMessages":["Program 11111111111111111111111111111111 invoke [1]","Program 11111111111111111111111111111111 success"],"computeUnitsConsumed":150},"transaction":{"signatures":["2NWBnh9cm5Zdyn9rfu2XWupZG6m5upHmVQTybNX8ywXabKDnkUBN34kuR3sHytyMMoB6Kvg5tgSkxk6QFS7YzTC5"],"message":{"header":{"numRequiredSignatures":1,"numReadonlySignedAccounts":0,"numReadonlyUnsignedAccounts":1},"accountKeys":["oeYf6KAJkLYhBuR8CiGc6L4D4Xtfepr85fuDgA9kq96","AqynRZwvVqUPRwRJXvm6odUb3t93fDjnWe3p6BeuUFxD","11111111111111111111111111111111"],"recentBlockhash":"4wBqpZM9xaSheZzJSMawUKKwhdpChKbZ5eu5ky4Vigw","instructions":[{"programIdIndex":2,"accounts":[0,1],"data":"3Bxs4Bc3VYuGVB19","stackHeight":null}]}}}`

@(private, require_results)
test_pubkey :: proc(s: string) -> core.Pubkey {
	p, err := core.pubkey_from_base58(s)
	if err != .None {
		return {}
	}
	return p
}

@(private, require_results)
test_signature :: proc(s: string) -> core.Signature {
	sig, err := core.signature_from_base58(s)
	if err != .None {
		return {}
	}
	return sig
}

@(private, require_results)
test_hash :: proc(s: string) -> core.Hash {
	h, err := core.hash_from_base58(s)
	if err != .None {
		return {}
	}
	return h
}

CALL_MOCK_TABLE := []Mock_Entry{
		{
			method   = "getBalance",
			params   = `["oeYf6KAJkLYhBuR8CiGc6L4D4Xtfepr85fuDgA9kq96",{"commitment":"finalized"}]`,
			response = `{"jsonrpc":"2.0","id":0,"result":{"context":{"apiVersion":"2.0.21","slot":341198745},"value":5000000000}}`,
		},
		{
			method   = "getAccountInfo",
			params   = `["oeYf6KAJkLYhBuR8CiGc6L4D4Xtfepr85fuDgA9kq96",{"encoding":"base64","commitment":"finalized"}]`,
			response = `{"jsonrpc":"2.0","id":0,"result":{"context":{"slot":341198745},"value":` + ACCOUNT_JSON + `}}`,
		},
		{
			method   = "getMultipleAccounts",
			params   = `[["oeYf6KAJkLYhBuR8CiGc6L4D4Xtfepr85fuDgA9kq96","AqynRZwvVqUPRwRJXvm6odUb3t93fDjnWe3p6BeuUFxD"],{"encoding":"base64","commitment":"finalized"}]`,
			response = `{"jsonrpc":"2.0","id":0,"result":{"context":{"slot":341198745},"value":[` + ACCOUNT_JSON + `,null]}}`,
		},
		{
			method   = "getLatestBlockhash",
			params   = `[{"commitment":"finalized"}]`,
			response = `{"jsonrpc":"2.0","id":0,"result":{"context":{"slot":341198745},"value":{"blockhash":"4wBqpZM9xaSheZzJSMawUKKwhdpChKbZ5eu5ky4Vigw","lastValidBlockHeight":329781234}}}`,
		},
		{
			method   = "getFeeForMessage",
			params   = `["AQID",{"commitment":"finalized"}]`,
			response = `{"jsonrpc":"2.0","id":0,"result":{"context":{"slot":341198745},"value":5000}}`,
		},
		{
			method   = "getFeeForMessage",
			params   = `["AQABAwvzK58NsJZyA4/qNhObGPmKXwFJ70zgMy5Euad+g8ItkkVEH0p1LqYyjG2NLSr8s20THbmYpHygTW1dhYfQsBIAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8gAQICAAEMAgAAAEBCDwAAAAAA",{"commitment":"finalized"}]`,
			response = `{"jsonrpc":"2.0","id":0,"result":{"context":{"slot":341198745},"value":5000}}`,
		},
		{
			method   = "getMinimumBalanceForRentExemption",
			params   = `[165,{"commitment":"finalized"}]`,
			response = `{"jsonrpc":"2.0","id":0,"result":2039280}`,
		},
		{
			method   = "getSignatureStatuses",
			params   = `[["2NWBnh9cm5Zdyn9rfu2XWupZG6m5upHmVQTybNX8ywXabKDnkUBN34kuR3sHytyMMoB6Kvg5tgSkxk6QFS7YzTC5"],{"searchTransactionHistory":false}]`,
			response = `{"jsonrpc":"2.0","id":0,"result":{"context":{"slot":341198745},"value":[{"slot":341198700,"confirmations":null,"err":null,"confirmationStatus":"finalized"}]}}`,
		},
		{
			method   = "getTransaction",
			params   = `["2NWBnh9cm5Zdyn9rfu2XWupZG6m5upHmVQTybNX8ywXabKDnkUBN34kuR3sHytyMMoB6Kvg5tgSkxk6QFS7YzTC5",{"encoding":"json","commitment":"finalized","maxSupportedTransactionVersion":0}]`,
			response = `{"jsonrpc":"2.0","id":0,"result":` + TX_JSON + `}`,
		},
		{
			method   = "getTransaction",
			params   = `["2NWBnh9cm5Zdyn9rfu2XWupZG6m5upHmVQTybNX8ywXabKDnkUBN34kuR3sHytyMMoB6Kvg5tgSkxk6QFS7YzTC5",{"encoding":"base64","commitment":"finalized","maxSupportedTransactionVersion":0}]`,
			response = `{"jsonrpc":"2.0","id":0,"result":{"slot":341198700,"blockTime":1733241600,"version":"legacy","meta":{"err":null,"fee":5000,"preBalances":[10000000000,0,1],"postBalances":[9999994995,1000000,1],"logMessages":null,"computeUnitsConsumed":150},"transaction":["` + TEST_TX_BASE64 + `","base64"]}}`,
		},
		{
			method   = "getSlot",
			params   = `[{"commitment":"confirmed"}]`,
			response = `{"jsonrpc":"2.0","id":0,"result":341198745}`,
		},
		{
			method   = "getBlockHeight",
			params   = `[{"commitment":"processed"}]`,
			response = `{"jsonrpc":"2.0","id":0,"result":329781234}`,
		},
		{
			method   = "getRecentPrioritizationFees",
			params   = `[]`,
			response = `{"jsonrpc":"2.0","id":0,"result":[{"slot":341198700,"prioritizationFee":10000},{"slot":341198701,"prioritizationFee":5000}]}`,
		},
		{
			method   = "getRecentPrioritizationFees",
			params   = `[["oeYf6KAJkLYhBuR8CiGc6L4D4Xtfepr85fuDgA9kq96"]]`,
			response = `{"jsonrpc":"2.0","id":0,"result":[{"slot":341198702,"prioritizationFee":7500}]}`,
		},
		{
			method   = "getTokenAccountsByOwner",
			params   = `["oeYf6KAJkLYhBuR8CiGc6L4D4Xtfepr85fuDgA9kq96",{"mint":"EPjFWdd5AufqSSqeM2qN1xzybapC8G4wEGGkZwyTDt1v"},{"encoding":"jsonParsed","commitment":"finalized"}]`,
			response = `{"jsonrpc":"2.0","id":0,"result":{"context":{"slot":341198745},"value":[{"pubkey":"9xQeWvG816bUx9EPjHmaT23yvVM2ZWbrrpZb9PusVFin","account":{"data":{"parsed":{"info":{"isNative":false,"mint":"EPjFWdd5AufqSSqeM2qN1xzybapC8G4wEGGkZwyTDt1v","owner":"oeYf6KAJkLYhBuR8CiGc6L4D4Xtfepr85fuDgA9kq96","state":"initialized","tokenAmount":{"amount":"1234567","decimals":6,"uiAmount":1.234567,"uiAmountString":"1.234567"}},"type":"account"},"program":"spl-token","space":165},"executable":false,"lamports":2039280,"owner":"TokenkegQfeZyiNwAJbNbGKPFXCWuBvf9Ss623VQ5DA","rentEpoch":18446744073709551615,"space":165}}]}}`,
		},
		{
			method   = "getTokenAccountBalance",
			params   = `["9xQeWvG816bUx9EPjHmaT23yvVM2ZWbrrpZb9PusVFin",{"commitment":"finalized"}]`,
			response = `{"jsonrpc":"2.0","id":0,"result":{"context":{"slot":341198745},"value":{"amount":"1234567","decimals":6,"uiAmount":1.234567,"uiAmountString":"1.234567"}}}`,
		},
		{
			method   = "requestAirdrop",
			params   = `["AqynRZwvVqUPRwRJXvm6odUb3t93fDjnWe3p6BeuUFxD",1000000000,{"commitment":"confirmed"}]`,
			response = `{"jsonrpc":"2.0","id":0,"result":"2NWBnh9cm5Zdyn9rfu2XWupZG6m5upHmVQTybNX8ywXabKDnkUBN34kuR3sHytyMMoB6Kvg5tgSkxk6QFS7YzTC5"}`,
		},
		{
			method   = "simulateTransaction",
			params   = `["AQID",{"encoding":"base64","commitment":"finalized"}]`,
			response = `{"jsonrpc":"2.0","id":0,"result":{"context":{"slot":341198745},"value":{"err":null,"accounts":null,"logs":["Program 11111111111111111111111111111111 invoke [1]","Program 11111111111111111111111111111111 success"],"unitsConsumed":150}}}`,
		},
		{
			method   = "simulateTransaction",
			params   = `["BAUG",{"encoding":"base64","commitment":"finalized"}]`,
			response = `{"jsonrpc":"2.0","id":0,"result":{"context":{"slot":341198745},"value":{"err":{"InstructionError":[0,{"Custom":1}]},"logs":["Program 11111111111111111111111111111111 invoke [1]","Program 11111111111111111111111111111111 failed: custom program error: 0x1"],"unitsConsumed":150}}}`,
		},
		{
			method   = "sendTransaction",
			params   = `["` + TEST_TX_BASE64 + `",{"encoding":"base64","skipPreflight":true,"preflightCommitment":"confirmed","maxRetries":3}]`,
			response = `{"jsonrpc":"2.0","id":0,"result":"2NWBnh9cm5Zdyn9rfu2XWupZG6m5upHmVQTybNX8ywXabKDnkUBN34kuR3sHytyMMoB6Kvg5tgSkxk6QFS7YzTC5"}`,
		},
}

@(private, require_results)
make_calls_mock :: proc() -> Mock_Transport {
	return Mock_Transport{entries = CALL_MOCK_TABLE}
}

@(test)
test_balance_accounts_calls :: proc(t: ^testing.T) {
	c := client_init(make_calls_mock())
	defer client_destroy(&c)
	payer := test_pubkey(TEST_PAYER)
	recipient := test_pubkey(TEST_RECIPIENT)

	bal, e0 := get_balance(&c, payer)
	testing.expect(t, e0 == nil)
	testing.expect_value(t, bal.ctx.slot, u64(341198745))
	testing.expect_value(t, bal.value, u64(5000000000))

	info_res, e1 := get_account_info(&c, payer)
	testing.expect(t, e1 == nil)
	testing.expect_value(t, info_res.ctx.slot, u64(341198745))
	info, has_info := info_res.value.?
	testing.expect(t, has_info)
	if has_info {
		testing.expect_value(t, len(info.data), 4)
		testing.expect_value(t, info.data[0], u8(1))
		testing.expect_value(t, info.data[3], u8(4))
		testing.expect_value(t, info.lamports, u64(2039280))
		testing.expect_value(t, info.rent_epoch, max(u64))
		testing.expect_value(t, info.owner, test_pubkey(TEST_TOKEN_PROGRAM))
		space, has_space := info.space.?
		testing.expect(t, has_space && space == 165)
	}
	account_info_result_destroy(&info_res)

	accounts_res, e2 := get_multiple_accounts(&c, []core.Pubkey{payer, recipient})
	testing.expect(t, e2 == nil)
	testing.expect_value(t, len(accounts_res.value), 2)
	if len(accounts_res.value) == 2 {
		_, first_ok := accounts_res.value[0].?
		_, second_ok := accounts_res.value[1].?
		testing.expect(t, first_ok && !second_ok)
	}
	multiple_accounts_result_destroy(&accounts_res)

	slot, e3 := get_slot(&c, .Confirmed)
	testing.expect(t, e3 == nil && slot == 341198745)
	height, e4 := get_block_height(&c, .Processed)
	testing.expect(t, e4 == nil && height == 329781234)
}

@(test)
test_blockhash_fee_rent_calls :: proc(t: ^testing.T) {
	c := client_init(make_calls_mock())
	defer client_destroy(&c)

	bh, e0 := get_latest_blockhash(&c)
	testing.expect(t, e0 == nil)
	testing.expect_value(t, bh.ctx.slot, u64(341198745))
	testing.expect(t, bh.value.blockhash == test_hash(TEST_BLOCKHASH))
	testing.expect_value(t, bh.value.last_valid_block_height, u64(329781234))

	fee, e1 := get_fee_for_message_bytes(&c, []u8{1, 2, 3})
	testing.expect(t, e1 == nil)
	testing.expect_value(t, fee.ctx.slot, u64(341198745))
	fee_value, has_fee := fee.value.?
	testing.expect(t, has_fee && fee_value == 5000)

	rent, e2 := get_minimum_balance_for_rent_exemption(&c, 165)
	testing.expect(t, e2 == nil && rent == 2039280)
}

@(test)
test_status_transaction_calls :: proc(t: ^testing.T) {
	c := client_init(make_calls_mock())
	defer client_destroy(&c)
	sig := test_signature(TEST_SIGNATURE)

	statuses, e0 := get_signature_statuses(&c, []core.Signature{sig})
	testing.expect(t, e0 == nil)
	testing.expect_value(t, statuses.ctx.slot, u64(341198745))
	testing.expect_value(t, len(statuses.value), 1)
	if len(statuses.value) == 1 {
		status, ok := statuses.value[0].?
		testing.expect(t, ok && status.slot == 341198700)
		if ok {
			commitment, has_commitment := status.confirmation_status.?
			testing.expect(t, has_commitment && commitment == .Finalized)
			_, has_conf := status.confirmations.?
			_, has_err := status.err.?
			testing.expect(t, !has_conf && !has_err)
		}
	}
	signature_statuses_result_destroy(&statuses)

	maybe_json, e1 := get_transaction(&c, sig, .Json)
	testing.expect(t, e1 == nil)
	json_info, has_json := maybe_json.?
	testing.expect(t, has_json)
	if has_json {
		testing.expect_value(t, json_info.slot, u64(341198700))
		testing.expect_value(t, json_info.block_time.(i64), i64(1733241600))
		testing.expect_value(t, json_info.encoding, Transaction_Encoding.Json)
		testing.expect_value(t, len(json_info.signatures), 1)
		testing.expect(t, json_info.signatures[0] == sig)
		meta, has_meta := json_info.meta.?
		testing.expect(t, has_meta)
		if has_meta {
			testing.expect_value(t, meta.fee, u64(5000))
			testing.expect_value(t, len(meta.log_messages), 2)
			testing.expect_value(t, meta.compute_units_consumed.(u64), u64(150))
		}
		msg, has_msg := json_info.message.?
		testing.expect(t, has_msg)
		if legacy, is_legacy := msg.(core.Message); is_legacy {
			testing.expect_value(t, len(legacy.account_keys), 3)
			testing.expect_value(t, len(legacy.instructions), 1)
			testing.expect_value(t, len(legacy.instructions[0].data), 12)
			testing.expect(t, legacy.recent_blockhash == test_hash(TEST_BLOCKHASH))
		}
		transaction_info_destroy(&json_info)
	}

	maybe_b64, e2 := get_transaction(&c, sig, .Base64)
	testing.expect(t, e2 == nil)
	b64_info, has_b64 := maybe_b64.?
	testing.expect(t, has_b64)
	if has_b64 {
		testing.expect_value(t, len(b64_info.transaction_bytes), 215)
		testing.expect_value(t, b64_info.transaction_bytes[0], u8(1))
		testing.expect_value(t, len(b64_info.signatures), 0)
		transaction_info_destroy(&b64_info)
	}
}

@(test)
test_prioritization_token_calls :: proc(t: ^testing.T) {
	c := client_init(make_calls_mock())
	defer client_destroy(&c)
	payer := test_pubkey(TEST_PAYER)

	fees, e0 := get_recent_prioritization_fees(&c)
	testing.expect(t, e0 == nil && len(fees) == 2)
	if len(fees) == 2 {
		testing.expect_value(t, fees[0].slot, u64(341198700))
		testing.expect_value(t, fees[0].prioritization_fee, u64(10000))
	}
	prioritization_fees_destroy(&fees)

	fees2, e1 := get_recent_prioritization_fees(&c, []core.Pubkey{payer})
	testing.expect(t, e1 == nil && len(fees2) == 1)
	prioritization_fees_destroy(&fees2)

	accounts, e2 := get_token_accounts_by_owner(&c, payer, Token_Account_Filter{mint = test_pubkey(TEST_MINT)})
	testing.expect(t, e2 == nil)
	testing.expect_value(t, accounts.ctx.slot, u64(341198745))
	testing.expect_value(t, len(accounts.value), 1)
	if len(accounts.value) == 1 {
		acct := accounts.value[0]
		testing.expect_value(t, acct.pubkey, test_pubkey(TEST_TOKEN_ACCOUNT))
		testing.expect_value(t, acct.mint, test_pubkey(TEST_MINT))
		testing.expect_value(t, acct.token_owner, payer)
		testing.expect_value(t, acct.owner, test_pubkey(TEST_TOKEN_PROGRAM))
		testing.expect_value(t, acct.state, "initialized")
		testing.expect_value(t, acct.token_amount.amount, u64(1234567))
		testing.expect_value(t, acct.token_amount.decimals, u8(6))
		testing.expect_value(t, acct.token_amount.ui_amount_string, "1.234567")
	}
	token_accounts_result_destroy(&accounts)

	balance, e3 := get_token_account_balance(&c, test_pubkey(TEST_TOKEN_ACCOUNT))
	testing.expect(t, e3 == nil)
	testing.expect_value(t, balance.ctx.slot, u64(341198745))
	testing.expect_value(t, balance.value.amount, u64(1234567))
	testing.expect_value(t, balance.value.decimals, u8(6))
	ui, has_ui := balance.value.ui_amount.?
	testing.expect(t, has_ui && ui > 1.23 && ui < 1.24)
	token_account_balance_result_destroy(&balance)
}

@(test)
test_airdrop_and_simulate_calls :: proc(t: ^testing.T) {
	c := client_init(make_calls_mock())
	defer client_destroy(&c)

	sig, e0 := request_airdrop(&c, test_pubkey(TEST_RECIPIENT), 1_000_000_000, .Confirmed)
	testing.expect(t, e0 == nil)
	testing.expect(t, sig == test_signature(TEST_SIGNATURE))

	sim, e1 := simulate_transaction_bytes(&c, []u8{1, 2, 3})
	testing.expect(t, e1 == nil)
	testing.expect_value(t, sim.ctx.slot, u64(341198745))
	_, has_err := sim.value.err.?
	testing.expect(t, !has_err)
	testing.expect_value(t, len(sim.value.logs), 2)
	testing.expect_value(t, sim.value.units_consumed.(u64), u64(150))
	simulate_transaction_result_destroy(&sim)
}

@(test)
test_simulate_error_with_logs :: proc(t: ^testing.T) {
	c := client_init(make_calls_mock())
	defer client_destroy(&c)
	sim, err := simulate_transaction_bytes(&c, []u8{4, 5, 6})
	testing.expect(t, err == nil)
	testing.expect_value(t, sim.ctx.slot, u64(341198745))
	raw_err, has_err := sim.value.err.?
	testing.expect(t, has_err)
	if has_err {
		testing.expect(t, strings.contains(raw_err, "InstructionError"))
		testing.expect(t, strings.contains(raw_err, "Custom"))
	}
	testing.expect_value(t, len(sim.value.logs), 2)
	if len(sim.value.logs) == 2 {
		testing.expect(t, strings.contains(sim.value.logs[1], "custom program error: 0x1"))
	}
	units, has_units := sim.value.units_consumed.?
	testing.expect(t, has_units && units == 150)
	simulate_transaction_result_destroy(&sim)
}

@(test)
test_send_transaction_exact_base64_core_tx :: proc(t: ^testing.T) {
	c := client_init(make_calls_mock())
	defer client_destroy(&c)
	kp, kerr := core.keypair_from_mnemonic(TEST_MNEMONIC, "", 0)
	testing.expect_value(t, kerr, core.Error.None)
	defer core.keypair_destroy(&kp)
	recipient := test_pubkey(TEST_RECIPIENT)
	ix, ix_err := core.system_transfer(kp.pubkey, recipient, 1_000_000)
	testing.expect_value(t, ix_err, core.Error.None)
	defer core.instruction_destroy(&ix)
	instructions := [1]core.Instruction{ix}
	tx, tx_err := core.transaction_new(instructions[:], kp.pubkey, test_hash(TEST_BLOCKHASH))
	testing.expect_value(t, tx_err, core.Error.None)
	defer core.transaction_destroy(&tx)
	keypairs := [1]core.Keypair{kp}
	defer core.keypair_destroy(&keypairs[0])
	testing.expect_value(t, core.transaction_sign(&tx, keypairs[:]), core.Error.None)

	fee_res, fee_err := get_fee_for_message(&c, tx.message)
	testing.expect(t, fee_err == nil)
	testing.expect_value(t, fee_res.value.(u64), u64(5000))

	opts := Send_Transaction_Options{
		skip_preflight       = true,
		preflight_commitment = Commitment.Confirmed,
		max_retries          = u64(3),
	}
	sig, send_err := send_transaction(&c, tx, opts)
	testing.expect(t, send_err == nil)
	testing.expect(t, sig == test_signature(TEST_SIGNATURE))
	testing.expect(t, sig == tx.signatures[0])
}

@(test)
test_null_account_and_transaction_and_rpc_error :: proc(t: ^testing.T) {
	mock := Mock_Transport{entries = []Mock_Entry{
		{
			method   = "getAccountInfo",
			params   = `["AqynRZwvVqUPRwRJXvm6odUb3t93fDjnWe3p6BeuUFxD",{"encoding":"base64","commitment":"finalized"}]`,
			response = `{"jsonrpc":"2.0","id":0,"result":{"context":{"slot":341198745},"value":null}}`,
		},
		{
			method   = "getTransaction",
			params   = `["2NWBnh9cm5Zdyn9rfu2XWupZG6m5upHmVQTybNX8ywXabKDnkUBN34kuR3sHytyMMoB6Kvg5tgSkxk6QFS7YzTC5",{"encoding":"json","commitment":"finalized","maxSupportedTransactionVersion":0}]`,
			response = `{"jsonrpc":"2.0","id":0,"result":null}`,
		},
		{
			method   = "getBalance",
			params   = `["oeYf6KAJkLYhBuR8CiGc6L4D4Xtfepr85fuDgA9kq96",{"commitment":"finalized"}]`,
			response = `{"jsonrpc":"2.0","id":0,"error":{"code":-32002,"message":"Transaction simulation failed: Blockhash not found","data":{"context":{"slot":341198745}}}}`,
		},
	}}
	c := client_init(mock)
	defer client_destroy(&c)

	account, e0 := get_account_info(&c, test_pubkey(TEST_RECIPIENT))
	testing.expect(t, e0 == nil)
	testing.expect_value(t, account.ctx.slot, u64(341198745))
	_, has_account := account.value.?
	testing.expect(t, !has_account)
	account_info_result_destroy(&account)

	tx, e1 := get_transaction(&c, test_signature(TEST_SIGNATURE), .Json)
	testing.expect(t, e1 == nil)
	_, has_tx := tx.?
	testing.expect(t, !has_tx)

	_, e2 := get_balance(&c, test_pubkey(TEST_PAYER))
	testing.expect(t, e2 != nil)
	rpc_err, is_rpc := e2.(Rpc_Error)
	testing.expect(t, is_rpc)
	if is_rpc {
		testing.expect_value(t, rpc_err.code, i64(-32002))
		testing.expect_value(t, rpc_err.message, "Transaction simulation failed: Blockhash not found")
		testing.expect(t, strings.contains(rpc_err.data, "341198745"))
	}
	error_destroy(&e2)
	testing.expect(t, e2 == nil)
}
