package sol_rpc

import "base:runtime"
import "core:mem"
import "core:testing"

@(private)
Decode_OOM_Alloc :: struct {
	backing: runtime.Allocator,
	fail_at: int,
	count:   int,
	denied:  bool,
}

@(private)
decode_oom_alloc_proc :: proc(
	allocator_data: rawptr,
	mode: runtime.Allocator_Mode,
	size, alignment: int,
	old_memory: rawptr,
	old_size: int,
	location := #caller_location,
) -> ([]u8, runtime.Allocator_Error) {
	st := (^Decode_OOM_Alloc)(allocator_data)
	switch mode {
	case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
		idx := st.count
		st.count += 1
		if st.fail_at >= 0 && idx >= st.fail_at {
			st.denied = true
			return nil, .Out_Of_Memory
		}
		return st.backing.procedure(st.backing.data, mode, size, alignment, old_memory, old_size, location)
	case .Free, .Free_All, .Query_Features, .Query_Info:
		return st.backing.procedure(st.backing.data, mode, size, alignment, old_memory, old_size, location)
	}
	return nil, .Mode_Not_Implemented
}

@(private)
DECODE_TEST_ACCOUNT :: `{"data":["AQIDBA==","base64"],"executable":false,"lamports":2039280,"owner":"TokenkegQfeZyiNwAJbNbGKPFXCWuBvf9Ss623VQ5DA","rentEpoch":18446744073709551615,"space":165}`

@(private)
DECODE_TEST_BALANCE :: `{"context":{"slot":341198745},"value":5000000000}`

@(private)
DECODE_TEST_FEES :: `[{"slot":341198700,"prioritizationFee":10000},{"slot":341198701,"prioritizationFee":5000}]`

@(private)
DECODE_TEST_TOKEN_ACCOUNTS :: `{"context":{"slot":341198745},"value":[{"pubkey":"9xQeWvG816bUx9EPjHmaT23yvVM2ZWbrrpZb9PusVFin","account":{"data":{"parsed":{"info":{"isNative":false,"mint":"EPjFWdd5AufqSSqeM2qN1xzybapC8G4wEGGkZwyTDt1v","owner":"oeYf6KAJkLYhBuR8CiGc6L4D4Xtfepr85fuDgA9kq96","state":"initialized","tokenAmount":{"amount":"1234567","decimals":6,"uiAmount":1.234567,"uiAmountString":"1.234567"}},"type":"account"},"program":"spl-token","space":165},"executable":false,"lamports":2039280,"owner":"TokenkegQfeZyiNwAJbNbGKPFXCWuBvf9Ss623VQ5DA","rentEpoch":18446744073709551615,"space":165}}]}`

@(private)
DECODE_TEST_SIMULATE :: `{"context":{"slot":341198745},"value":{"err":{"InstructionError":[0,{"Custom":1}]},"logs":["a","b"],"unitsConsumed":150}}`

@(private)
DECODE_TEST_TX_BASE64 :: `{"slot":341198700,"blockTime":1733241600,"version":"legacy","meta":{"err":null,"fee":5000,"preBalances":[10000000000,0,1],"postBalances":[9999994995,1000000,1],"logMessages":null,"computeUnitsConsumed":150},"transaction":["AQIDBA==","base64"]}`

@(private)
DECODE_OOM_CASE :: enum {
	Balance,
	Account_Info,
	Multiple_Accounts,
	Latest_Blockhash,
	Fee_For_Message,
	Minimum_Balance,
	Slot,
	Signature_Statuses,
	Signature,
	Transaction_Json,
	Transaction_Base64,
	Recent_Fees,
	Token_Accounts,
	Token_Balance,
	Simulate,
	Account_Update,
	Signature_Update,
	Logs_Update,
	Slot_Update,
}

@(private)
decode_oom_call :: proc(c: DECODE_OOM_CASE, allocator: runtime.Allocator) -> bool {
	switch c {
	case .Balance:
		v, err := decode_result_balance(DECODE_TEST_BALANCE, allocator)
		if err != nil {
			return true
		}
		_ = v
	case .Account_Info:
		v, err := decode_result_account_info(
			`{"context":{"slot":341198745},"value":` + DECODE_TEST_ACCOUNT + `}`,
			allocator,
		)
		if err != nil {
			return true
		}
		account_info_result_destroy(&v, allocator)
	case .Multiple_Accounts:
		v, err := decode_result_multiple_accounts(
			`{"context":{"slot":341198745},"value":[` + DECODE_TEST_ACCOUNT + `,null]}`,
			allocator,
		)
		if err != nil {
			return true
		}
		multiple_accounts_result_destroy(&v, allocator)
	case .Latest_Blockhash:
		v, err := decode_result_latest_blockhash(
			`{"context":{"slot":1},"value":{"blockhash":"4wBqpZM9xaSheZzJSMawUKKwhdpChKbZ5eu5ky4Vigw","lastValidBlockHeight":329781234}}`,
			allocator,
		)
		if err != nil {
			return true
		}
		_ = v
	case .Fee_For_Message:
		v, err := decode_result_fee_for_message(`{"context":{"slot":1},"value":5000}`, allocator)
		if err != nil {
			return true
		}
		_ = v
	case .Minimum_Balance:
		_, err := decode_result_minimum_balance(`2039280`, allocator)
		if err != nil {
			return true
		}
	case .Slot:
		_, err := decode_result_slot(`341198745`, allocator)
		if err != nil {
			return true
		}
	case .Signature_Statuses:
		v, err := decode_result_signature_statuses(
			`{"context":{"slot":1},"value":[null,{"slot":2,"confirmations":1,"err":{"x":1},"confirmationStatus":"finalized"}]}`,
			allocator,
		)
		if err != nil {
			return true
		}
		signature_statuses_result_destroy(&v, allocator)
	case .Signature:
		_, err := decode_result_signature(
			`"2NWBnh9cm5Zdyn9rfu2XWupZG6m5upHmVQTybNX8ywXabKDnkUBN34kuR3sHytyMMoB6Kvg5tgSkxk6QFS7YzTC5"`,
			allocator,
		)
		if err != nil {
			return true
		}
	case .Transaction_Json:
		v, err := decode_result_transaction_json(TX_JSON, allocator)
		if err != nil {
			return true
		}
		if info, has := v.?; has {
			transaction_info_destroy(&info, allocator)
		}
	case .Transaction_Base64:
		v, err := decode_result_transaction_base64(DECODE_TEST_TX_BASE64, allocator)
		if err != nil {
			return true
		}
		if info, has := v.?; has {
			transaction_info_destroy(&info, allocator)
		}
	case .Recent_Fees:
		fees, err := decode_result_recent_prioritization_fees(DECODE_TEST_FEES, allocator)
		if err != nil {
			return true
		}
		prioritization_fees_destroy(&fees, allocator)
	case .Token_Accounts:
		v, err := decode_result_token_accounts_by_owner(DECODE_TEST_TOKEN_ACCOUNTS, allocator)
		if err != nil {
			return true
		}
		token_accounts_result_destroy(&v, allocator)
	case .Token_Balance:
		v, err := decode_result_token_account_balance(
			`{"context":{"slot":1},"value":{"amount":"1234567","decimals":6,"uiAmount":1.5,"uiAmountString":"1.5"}}`,
			allocator,
		)
		if err != nil {
			return true
		}
		token_account_balance_result_destroy(&v, allocator)
	case .Simulate:
		v, err := decode_result_simulate_transaction(DECODE_TEST_SIMULATE, allocator)
		if err != nil {
			return true
		}
		simulate_transaction_result_destroy(&v, allocator)
	case .Account_Update:
		v, err := decode_account_update(
			`{"context":{"slot":1},"value":` + DECODE_TEST_ACCOUNT + `}`,
			allocator,
		)
		if err != nil {
			return true
		}
		account_update_destroy(&v, allocator)
	case .Signature_Update:
		v, err := decode_signature_update(
			`{"context":{"slot":1},"value":{"err":{"x":1},"confirmationStatus":"confirmed"}}`,
			allocator,
		)
		if err != nil {
			return true
		}
		signature_update_destroy(&v, allocator)
	case .Logs_Update:
		v, err := decode_logs_update(
			`{"context":{"slot":1},"value":{"signature":"2NWBnh9cm5Zdyn9rfu2XWupZG6m5upHmVQTybNX8ywXabKDnkUBN34kuR3sHytyMMoB6Kvg5tgSkxk6QFS7YzTC5","err":{"x":1},"logs":["a","b"]}}`,
			allocator,
		)
		if err != nil {
			return true
		}
		logs_update_destroy(&v, allocator)
	case .Slot_Update:
		v, err := decode_slot_update(`{"context":{"slot":1},"value":341198745}`, allocator)
		if err != nil {
			return true
		}
		_ = v
	}
	return false
}

@(private)
decode_expect_oom_clean :: proc(t: ^testing.T, c: DECODE_OOM_CASE, label: string) {
	for fail_at := 0; fail_at < 1024; fail_at += 1 {
		track: mem.Tracking_Allocator
		mem.tracking_allocator_init(&track, context.allocator)
		st := Decode_OOM_Alloc{backing = mem.tracking_allocator(&track), fail_at = fail_at}
		alloc := runtime.Allocator{data = &st, procedure = decode_oom_alloc_proc}
		failed := decode_oom_call(c, alloc)
		leaked := track.current_memory_allocated != 0 || len(track.allocation_map) != 0
		testing.expectf(
			t,
			!leaked,
			"%s fail_at=%d leaked=%d allocs=%d",
			label,
			fail_at,
			track.current_memory_allocated,
			len(track.allocation_map),
		)
		mem.tracking_allocator_destroy(&track)
		if leaked {
			return
		}
		if !failed && !st.denied {
			testing.expect(t, st.count > 0, label)
			return
		}
	}
	testing.expectf(t, false, "%s did not finish within OOM steps", label)
}

@(test)
test_decode_allocation_failure_every_step :: proc(t: ^testing.T) {
	labels := []string{
		"balance",
		"account_info",
		"multiple_accounts",
		"latest_blockhash",
		"fee_for_message",
		"minimum_balance",
		"slot",
		"signature_statuses",
		"signature",
		"transaction_json",
		"transaction_base64",
		"recent_fees",
		"token_accounts",
		"token_balance",
		"simulate",
		"account_update",
		"signature_update",
		"logs_update",
		"slot_update",
	}
	for label, i in labels {
		decode_expect_oom_clean(t, DECODE_OOM_CASE(i), label)
	}
}

@(test)
test_decode_missing_and_null_fields :: proc(t: ^testing.T) {
	alloc := context.temp_allocator

	_, e1 := decode_result_balance(`{}`, alloc)
	testing.expect_value(t, e1, Decode_Error.Missing_Field)
	_, e2 := decode_result_balance(`{"context":null,"value":1}`, alloc)
	testing.expect_value(t, e2, Decode_Error.Wrong_Type)
	_, e3 := decode_result_balance(`{"context":{"slot":1}}`, alloc)
	testing.expect_value(t, e3, Decode_Error.Missing_Field)
	_, e4 := decode_result_balance(`{"context":{"slot":1},"value":null}`, alloc)
	testing.expect_value(t, e4, Decode_Error.Wrong_Type)
	_, e5 := decode_result_balance(`{"context":{"slot":null},"value":1}`, alloc)
	testing.expect_value(t, e5, Decode_Error.Wrong_Type)

	_, e6 := decode_result_account_info(`{"context":{"slot":1}}`, alloc)
	testing.expect_value(t, e6, Decode_Error.Missing_Field)
	_, e7 := decode_result_account_info(`{"context":{"slot":1},"value":null}`, alloc)
	testing.expect(t, e7 == nil)
	_, e8 := decode_result_account_info(
		`{"context":{"slot":1},"value":{"data":["AQID","base64"],"executable":null,"lamports":1,"owner":"11111111111111111111111111111111","rentEpoch":0}}`,
		alloc,
	)
	testing.expect_value(t, e8, Decode_Error.Wrong_Type)
	_, e9 := decode_result_account_info(
		`{"context":{"slot":1},"value":{"data":["AQID","base64"],"executable":false,"lamports":1,"owner":"11111111111111111111111111111111","rentEpoch":0,"space":null}}`,
		alloc,
	)
	testing.expect(t, e9 == nil)

	_, e10 := decode_result_multiple_accounts(`{"context":{"slot":1}}`, alloc)
	testing.expect_value(t, e10, Decode_Error.Missing_Field)
	_, e11 := decode_result_multiple_accounts(`{"context":{"slot":1},"value":null}`, alloc)
	testing.expect_value(t, e11, Decode_Error.Wrong_Type)
	_, e12 := decode_result_multiple_accounts(`{"context":{"slot":1},"value":[]}`, alloc)
	testing.expect(t, e12 == nil)

	_, e13 := decode_result_latest_blockhash(`{"context":{"slot":1},"value":{}}`, alloc)
	testing.expect_value(t, e13, Decode_Error.Missing_Field)
	_, e14 := decode_result_latest_blockhash(`{"context":{"slot":1},"value":{"blockhash":null}}`, alloc)
	testing.expect_value(t, e14, Decode_Error.Wrong_Type)

	_, e15 := decode_result_fee_for_message(`{"context":{"slot":1}}`, alloc)
	testing.expect_value(t, e15, Decode_Error.Missing_Field)
	fee, e16 := decode_result_fee_for_message(`{"context":{"slot":1},"value":null}`, alloc)
	testing.expect(t, e16 == nil)
	_, has_fee := fee.value.?
	testing.expect(t, !has_fee)

	_, e17 := decode_result_signature_statuses(`{"context":{"slot":1},"value":[{}]}`, alloc)
	testing.expect_value(t, e17, Decode_Error.Missing_Field)
	_, e18 := decode_result_signature_statuses(`{"context":{"slot":1},"value":[{"slot":null}]}`, alloc)
	testing.expect_value(t, e18, Decode_Error.Wrong_Type)
	_, e19 := decode_result_signature_statuses(
		`{"context":{"slot":1},"value":[{"slot":1,"confirmations":null,"err":null,"confirmationStatus":null}]}`,
		alloc,
	)
	testing.expect(t, e19 == nil)

	_, e20 := decode_result_transaction_json(`{}`, alloc)
	testing.expect_value(t, e20, Decode_Error.Missing_Field)
	_, e21 := decode_result_transaction_json(`{"slot":null}`, alloc)
	testing.expect_value(t, e21, Decode_Error.Wrong_Type)
	tx, e22 := decode_result_transaction_json(`{"slot":1,"blockTime":null,"version":null,"meta":null}`, alloc)
	testing.expect_value(t, e22, Decode_Error.Missing_Field)
	_, has_tx := tx.?
	testing.expect(t, !has_tx)

	_, e23 := decode_result_recent_prioritization_fees(`[{}]`, alloc)
	testing.expect_value(t, e23, Decode_Error.Missing_Field)
	_, e24 := decode_result_recent_prioritization_fees(`[{"slot":1,"prioritizationFee":null}]`, alloc)
	testing.expect_value(t, e24, Decode_Error.Wrong_Type)

	_, e25 := decode_result_token_account_balance(
		`{"context":{"slot":1},"value":{"amount":"1","decimals":0,"uiAmount":null,"uiAmountString":"1"}}`,
		alloc,
	)
	testing.expect(t, e25 == nil)
	_, e26 := decode_result_token_account_balance(
		`{"context":{"slot":1},"value":{"amount":null,"decimals":0,"uiAmountString":"1"}}`,
		alloc,
	)
	testing.expect_value(t, e26, Decode_Error.Wrong_Type)

	_, e27 := decode_account_update(`{"context":{"slot":1}}`, alloc)
	testing.expect_value(t, e27, Decode_Error.Missing_Field)
	_, e28 := decode_logs_update(`{"context":{"slot":1},"value":{"signature":null,"err":null,"logs":null}}`, alloc)
	testing.expect(t, e28 == nil)
	_, e29 := decode_slot_update(`{"context":{"slot":1},"value":null}`, alloc)
	testing.expect_value(t, e29, Decode_Error.Wrong_Type)
	free_all(context.temp_allocator)
}

@(test)
test_decode_strict_json_and_numbers :: proc(t: ^testing.T) {
	alloc := context.temp_allocator
	_, e1 := decode_result_balance(`{"context":{"slot":1,"slot":2},"value":1}`, alloc)
	testing.expect_value(t, e1, Decode_Error.Invalid_Json)
	_, e2 := decode_result_balance("\xef\xbb\xbf" + DECODE_TEST_BALANCE, alloc)
	testing.expect_value(t, e2, Decode_Error.Invalid_Json)
	_, e3 := decode_result_balance(DECODE_TEST_BALANCE + "\x00", alloc)
	testing.expect_value(t, e3, Decode_Error.Invalid_Json)
	_, e4 := decode_result_balance(`{"context":{"slot":1,},"value":1}`, alloc)
	testing.expect_value(t, e4, Decode_Error.Invalid_Json)
	_, e5 := decode_result_balance(`{"context":{"slot":1} /*c*/ ,"value":1}`, alloc)
	testing.expect_value(t, e5, Decode_Error.Invalid_Json)
	_, e6 := decode_result_balance(`{'context':{'slot':1},'value':1}`, alloc)
	testing.expect_value(t, e6, Decode_Error.Invalid_Json)

	vmax, e7 := decode_result_slot(`18446744073709551615`, alloc)
	testing.expect(t, e7 == nil && vmax == max(u64))
	_, e8 := decode_result_slot(`18446744073709551616`, alloc)
	testing.expect_value(t, e8, Decode_Error.Wrong_Type)
	_, e9 := decode_result_slot(`-1`, alloc)
	testing.expect_value(t, e9, Decode_Error.Overflow)
	_, e10 := decode_result_slot(`"18446744073709551615"`, alloc)
	testing.expect(t, e10 == nil)
	_, e11 := decode_result_slot(`"18446744073709551616"`, alloc)
	testing.expect_value(t, e11, Decode_Error.Overflow)
	_, e12 := decode_result_slot(`1.5`, alloc)
	testing.expect_value(t, e12, Decode_Error.Wrong_Type)

	doc: Json_Doc
	root, perr := parse_result_json(`{"version":18446744073709551615}`, alloc, &doc)
	testing.expect_value(t, perr, nil)
	if perr == nil {
		ver, verr := decode_version_field(root, alloc)
		testing.expect(t, verr == nil)
		if s, has := ver.?; has {
			testing.expect_value(t, s, "18446744073709551615")
		}
		destroy_json_doc(&doc)
	}
	free_all(context.temp_allocator)
}
