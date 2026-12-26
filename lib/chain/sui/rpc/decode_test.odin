package sui_rpc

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
Decode_OOM_Case :: enum {
	Balance,
	All_Balances,
	Coins,
	Object,
	Objects,
	U64,
	Chain_Id,
	Dry_Run,
	Transaction_Block,
	Events,
}

@(private)
decode_oom_call :: proc(c: Decode_OOM_Case, allocator: runtime.Allocator) -> bool {
	switch c {
	case .Balance:
		v, err := decode_result_balance(BALANCE_JSON, allocator)
		if err != nil {
			return true
		}
		balance_destroy(&v, allocator)
	case .All_Balances:
		v, err := decode_result_all_balances(ALL_BALANCES_JSON, allocator)
		if err != nil {
			return true
		}
		balances_destroy(&v, allocator)
	case .Coins:
		v, err := decode_result_coins(COINS_PAGE_JSON, allocator)
		if err != nil {
			return true
		}
		coin_page_destroy(&v, allocator)
	case .Object:
		v, err := decode_result_object(OBJECT_JSON, allocator)
		if err != nil {
			return true
		}
		object_response_destroy(&v, allocator)
	case .Objects:
		v, err := decode_result_objects(MULTI_OBJECTS_JSON, allocator)
		if err != nil {
			return true
		}
		object_responses_destroy(&v, allocator)
	case .U64:
		_, err := decode_result_u64(`"123456789"`, allocator)
		if err != nil {
			return true
		}
	case .Chain_Id:
		s, err := decode_result_chain_identifier(`"4f4c1a2e"`, allocator)
		if err != nil {
			return true
		}
		delete(s, allocator)
	case .Dry_Run:
		v, err := decode_result_dry_run(DRY_RUN_JSON, allocator)
		if err != nil {
			return true
		}
		dry_run_result_destroy(&v, allocator)
	case .Transaction_Block:
		v, err := decode_result_transaction_block(EXECUTE_JSON, allocator)
		if err != nil {
			return true
		}
		transaction_block_result_destroy(&v, allocator)
	case .Events:
		v, err := decode_result_events(EVENTS_PAGE_JSON, allocator)
		if err != nil {
			return true
		}
		event_page_destroy(&v, allocator)
	}
	return false
}

@(private)
decode_expect_oom_clean :: proc(t: ^testing.T, c: Decode_OOM_Case, label: string) {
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
		"all_balances",
		"coins",
		"object",
		"objects",
		"u64",
		"chain_id",
		"dry_run",
		"transaction_block",
		"events",
	}
	for label, i in labels {
		decode_expect_oom_clean(t, Decode_OOM_Case(i), label)
	}
}

@(private)
check_missing_null_balance_coin :: proc(t: ^testing.T) {
	alloc := context.temp_allocator
	_, e1 := decode_result_balance(`{}`, alloc)
	testing.expect_value(t, e1, Decode_Error.Missing_Field)
	_, e2 := decode_result_balance(`{"coinType":null}`, alloc)
	testing.expect_value(t, e2, Decode_Error.Wrong_Type)
	_, e3 := decode_result_balance(`{"coinType":"x","coinObjectCount":1}`, alloc)
	testing.expect_value(t, e3, Decode_Error.Missing_Field)
	_, e4 := decode_result_balance(`{"coinType":"x","coinObjectCount":1,"totalBalance":null}`, alloc)
	testing.expect_value(t, e4, Decode_Error.Wrong_Type)
	bal, e5 := decode_result_balance(
		`{"coinType":"x","coinObjectCount":1,"totalBalance":"2","fundsInAddressBalance":null}`,
		alloc,
	)
	testing.expect(t, e5 == nil && bal.total_balance == 2)
	_, has_funds := bal.funds_in_address_balance.?
	testing.expect(t, !has_funds)
	balance_destroy(&bal, alloc)

	_, e6 := decode_result_coins(`{"hasNextPage":true}`, alloc)
	testing.expect_value(t, e6, Decode_Error.Missing_Field)
	_, e7 := decode_result_coins(`{"data":null,"hasNextPage":true}`, alloc)
	testing.expect_value(t, e7, Decode_Error.Wrong_Type)
	_, e8 := decode_result_coins(`{"data":[]}`, alloc)
	testing.expect_value(t, e8, Decode_Error.Missing_Field)
	_, e9 := decode_result_coins(`{"data":[],"hasNextPage":null}`, alloc)
	testing.expect_value(t, e9, Decode_Error.Wrong_Type)
	_, e10 := decode_result_coins(`{"data":[{}],"hasNextPage":false}`, alloc)
	testing.expect_value(t, e10, Decode_Error.Missing_Field)
	_, e11 := decode_result_coins(`{"data":[{"coinType":null}],"hasNextPage":false}`, alloc)
	testing.expect_value(t, e11, Decode_Error.Wrong_Type)
	page, e12 := decode_result_coins(
		`{"data":[{"coinType":"x","coinObjectId":"0x1","version":"1","digest":"d","balance":"2","previousTransaction":"p"}],"hasNextPage":false,"nextCursor":null}`,
		alloc,
	)
	testing.expect(t, e12 == nil && len(page.data) == 1)
	_, has_cursor := page.next_cursor.?
	testing.expect(t, !has_cursor)
	coin_page_destroy(&page, alloc)
	_, e13 := decode_result_all_balances(`null`, alloc)
	testing.expect_value(t, e13, Decode_Error.Wrong_Type)
}

@(private)
check_missing_null_object :: proc(t: ^testing.T) {
	alloc := context.temp_allocator
	empty, e1 := decode_result_object(`{}`, alloc)
	testing.expect(t, e1 == nil)
	_, has_data := empty.data.?
	_, has_err := empty.error.?
	testing.expect(t, !has_data && !has_err)
	object_response_destroy(&empty, alloc)
	_, e2 := decode_result_object(`{"data":{}}`, alloc)
	testing.expect_value(t, e2, Decode_Error.Missing_Field)
	_, e3 := decode_result_object(`{"data":{"objectId":null}}`, alloc)
	testing.expect_value(t, e3, Decode_Error.Wrong_Type)
	base, e4 := decode_result_object(`{"data":{"objectId":"0x1","version":"1","digest":"d"},"error":null}`, alloc)
	testing.expect(t, e4 == nil)
	if data, ok := base.data.?; ok {
		_, ht := data.type_name.?
		_, ho := data.owner.?
		_, hp := data.previous_transaction.?
		_, hs := data.storage_rebate.?
		_, hc := data.content_json.?
		testing.expect(t, !ht && !ho && !hp && !hs && !hc)
	}
	object_response_destroy(&base, alloc)
	_, e5 := decode_result_object(`{"data":{"objectId":"0x1","version":"1","digest":"d","owner":"Immutable"}}`, alloc)
	testing.expect(t, e5 == nil)
	_, e6 := decode_result_object(`{"data":{"objectId":"0x1","version":"1","digest":"d","owner":{"Shared":{}}}}`, alloc)
	testing.expect_value(t, e6, Decode_Error.Missing_Field)
	_, e7 := decode_result_object(`{"data":{"objectId":"0x1","version":"1","digest":"d","owner":{"Shared":{"initial_shared_version":null}}}}`, alloc)
	testing.expect_value(t, e7, Decode_Error.Wrong_Type)
	_, e8 := decode_result_object(`{"error":{}}`, alloc)
	testing.expect_value(t, e8, Decode_Error.Missing_Field)
	_, e9 := decode_result_object(`{"error":{"code":null}}`, alloc)
	testing.expect_value(t, e9, Decode_Error.Wrong_Type)
	miss, e10 := decode_result_object(`{"data":null,"error":{"code":"notExists"}}`, alloc)
	testing.expect(t, e10 == nil)
	if rerr, ok := miss.error.?; ok {
		testing.expect_value(t, rerr.code, Object_Response_Error_Code.Not_Exists)
		_, hid := rerr.object_id.?
		testing.expect(t, !hid)
	}
	object_response_destroy(&miss, alloc)
	_, e11 := decode_result_object(`{"error":{"code":"displayError"}}`, alloc)
	testing.expect_value(t, e11, Decode_Error.Missing_Field)
	_, e12 := decode_result_object(`{"error":{"code":"displayError","error":null}}`, alloc)
	testing.expect_value(t, e12, Decode_Error.Wrong_Type)
	_, e13 := decode_result_objects(`null`, alloc)
	testing.expect_value(t, e13, Decode_Error.Wrong_Type)
}

@(private)
check_missing_null_effects :: proc(t: ^testing.T) {
	alloc := context.temp_allocator
	_, e1 := decode_result_dry_run(`{}`, alloc)
	testing.expect_value(t, e1, Decode_Error.Missing_Field)
	_, e2 := decode_result_dry_run(`{"effects":null}`, alloc)
	testing.expect_value(t, e2, Decode_Error.Wrong_Type)
	_, e3 := decode_result_dry_run(`{"effects":{}}`, alloc)
	testing.expect_value(t, e3, Decode_Error.Missing_Field)
	_, e4 := decode_result_dry_run(`{"effects":{"status":null}}`, alloc)
	testing.expect_value(t, e4, Decode_Error.Wrong_Type)
	_, e5 := decode_result_dry_run(`{"effects":{"status":{"status":"success"}}}`, alloc)
	testing.expect_value(t, e5, Decode_Error.Missing_Field)
	_, e6 := decode_result_dry_run(`{"effects":{"status":{"status":"failure"}}}`, alloc)
	testing.expect_value(t, e6, Decode_Error.Missing_Field)
	_, e7 := decode_result_dry_run(`{"effects":{"status":{"status":"failure","error":null}}}`, alloc)
	testing.expect_value(t, e7, Decode_Error.Wrong_Type)
	_, e8 := decode_result_dry_run(`{"effects":{"status":{"status":"weird"}}}`, alloc)
	testing.expect_value(t, e8, Decode_Error.Wrong_Type)
	_, e9 := decode_result_dry_run(`{"effects":{"status":{"status":"success"},"gasUsed":{}}}`, alloc)
	testing.expect_value(t, e9, Decode_Error.Missing_Field)
	_, e10 := decode_result_dry_run(`{"effects":{"status":{"status":"success"},"gasUsed":{"computationCost":"1","storageCost":"2"}}}`, alloc)
	testing.expect_value(t, e10, Decode_Error.Missing_Field)
}

@(private)
check_missing_null_effects_ok :: proc(t: ^testing.T) {
	alloc := context.temp_allocator
	res, e1 := decode_result_dry_run(`{"effects":{"status":{"status":"success"},"gasUsed":{"computationCost":"1","storageCost":"2","storageRebate":"3","nonRefundableStorageFee":null},"transactionDigest":null,"executedEpoch":null},"balanceChanges":null,"events":null,"digest":null}`, alloc)
	testing.expect(t, e1 == nil)
	testing.expect_value(t, len(res.digest), 0)
	testing.expect_value(t, len(res.effects.transaction_digest), 0)
	testing.expect_value(t, res.effects.executed_epoch, u64(0))
	testing.expect_value(t, len(res.balance_changes), 0)
	testing.expect_value(t, len(res.events), 0)
	dry_run_result_destroy(&res, alloc)
	_, e2 := decode_result_dry_run(`{"effects":{"status":{"status":"success"},"gasUsed":{"computationCost":"1","storageCost":"2","storageRebate":"3"}},"balanceChanges":[{}]}`, alloc)
	testing.expect_value(t, e2, Decode_Error.Missing_Field)
	_, e3 := decode_result_dry_run(`{"effects":{"status":{"status":"success"},"gasUsed":{"computationCost":"1","storageCost":"2","storageRebate":"3"}},"balanceChanges":[{"owner":null}]}`, alloc)
	testing.expect_value(t, e3, Decode_Error.Wrong_Type)
	_, e4 := decode_result_dry_run(`{"effects":{"status":{"status":"success"},"gasUsed":{"computationCost":"1","storageCost":"2","storageRebate":"3"}},"balanceChanges":[{"owner":"Immutable","coinType":"c"}]}`, alloc)
	testing.expect_value(t, e4, Decode_Error.Missing_Field)
	_, e5 := decode_result_dry_run(`{"effects":{"status":{"status":"success"},"gasUsed":{"computationCost":"1","storageCost":"2","storageRebate":"3"}},"balanceChanges":[{"owner":"Immutable","coinType":"c","amount":null}]}`, alloc)
	testing.expect_value(t, e5, Decode_Error.Wrong_Type)
	_, e6 := decode_result_transaction_block(`{}`, alloc)
	testing.expect_value(t, e6, Decode_Error.Missing_Field)
	_, e7 := decode_result_transaction_block(`{"digest":null}`, alloc)
	testing.expect_value(t, e7, Decode_Error.Wrong_Type)
	tb, e8 := decode_result_transaction_block(`{"digest":"d","effects":null,"balanceChanges":null,"events":null}`, alloc)
	testing.expect(t, e8 == nil)
	_, heff := tb.effects.?
	testing.expect(t, !heff && len(tb.balance_changes) == 0 && len(tb.events) == 0)
	transaction_block_result_destroy(&tb, alloc)
}

@(private)
check_missing_null_events :: proc(t: ^testing.T) {
	alloc := context.temp_allocator
	_, e1 := decode_result_events(`{}`, alloc)
	testing.expect_value(t, e1, Decode_Error.Missing_Field)
	page0, e2 := decode_result_events(`{"data":null,"hasNextPage":false}`, alloc)
	testing.expect(t, e2 == nil && len(page0.data) == 0)
	event_page_destroy(&page0, alloc)
	_, e3 := decode_result_events(`{"data":[],"hasNextPage":null}`, alloc)
	testing.expect_value(t, e3, Decode_Error.Wrong_Type)
	_, e4 := decode_result_events(`{"data":[{}],"hasNextPage":false}`, alloc)
	testing.expect_value(t, e4, Decode_Error.Missing_Field)
	_, e5 := decode_result_events(`{"data":[{"id":{}}],"hasNextPage":false}`, alloc)
	testing.expect_value(t, e5, Decode_Error.Missing_Field)
	page, e6 := decode_result_events(`{"data":[{"id":{"txDigest":"d","eventSeq":"1"},"packageId":"0x1","sender":"0x2","transactionModule":"m","type":"t","parsedJson":null,"bcs":null,"timestampMs":null}],"nextCursor":null,"hasNextPage":false}`, alloc)
	testing.expect(t, e6 == nil && len(page.data) == 1)
	if len(page.data) == 1 {
		ev := page.data[0]
		testing.expect_value(t, ev.parsed_json, "null")
		testing.expect_value(t, len(ev.bcs), 0)
		_, hts := ev.timestamp_ms.?
		testing.expect(t, !hts)
	}
	_, hcur := page.next_cursor.?
	testing.expect(t, !hcur)
	event_page_destroy(&page, alloc)
	_, e7 := decode_result_events(`{"data":[{"id":{"txDigest":"d","eventSeq":"1"},"packageId":"0x1","sender":"0x2","transactionModule":"m","type":"t","parsedJson":"some_value"}],"hasNextPage":false}`, alloc)
	testing.expect(t, e7 == nil)
	_, e8 := decode_result_events(`{"data":[{"id":{"txDigest":"d","eventSeq":"1"},"packageId":"0x1","sender":"0x2","transactionModule":"m","type":"t","parsedJson":1,"bcs":"","bcsEncoding":null}],"hasNextPage":false}`, alloc)
	testing.expect_value(t, e8, Decode_Error.Wrong_Type)
}

@(test)
test_missing_and_null_fields :: proc(t: ^testing.T) {
	check_missing_null_balance_coin(t)
	check_missing_null_object(t)
	check_missing_null_effects(t)
	check_missing_null_effects_ok(t)
	check_missing_null_events(t)
	free_all(context.temp_allocator)
}

@(test)
test_strict_result_json :: proc(t: ^testing.T) {
	alloc := context.temp_allocator
	_, e1 := decode_result_balance(`{"coinType":"a","coinType":"b"}`, alloc)
	testing.expect_value(t, e1, Decode_Error.Invalid_Json)
	_, e2 := decode_result_balance(`{"coinType":"a","x":{"y":1,"y":2}}`, alloc)
	testing.expect_value(t, e2, Decode_Error.Invalid_Json)
	_, e3 := decode_result_balance("\xef\xbb\xbf" + `{"coinType":"a"}`, alloc)
	testing.expect_value(t, e3, Decode_Error.Invalid_Json)
	_, e4 := decode_result_balance(`{"coinType":"a"}` + "\x00", alloc)
	testing.expect_value(t, e4, Decode_Error.Invalid_Json)
	v, e5 := decode_result_u64(`9223372036854775807`, alloc)
	testing.expect(t, e5 == nil && v == 9223372036854775807)
	_, e6 := decode_result_u64(`9223372036854775808`, alloc)
	testing.expect_value(t, e6, Decode_Error.Invalid_Number)
	_, e7 := decode_result_u64(`18446744073709551615`, alloc)
	testing.expect_value(t, e7, Decode_Error.Invalid_Number)
	_, e8 := decode_result_u64(`null`, alloc)
	testing.expect_value(t, e8, Decode_Error.Wrong_Type)
	vmax, e9 := decode_result_u64("\"18446744073709551615\"", alloc)
	testing.expect(t, e9 == nil && vmax == max(u64))
	_, e10 := decode_result_dry_run(`{"digest":"d","effects":{"status":{"status":"success"},"gasUsed":{"computationCost":"1","storageCost":"2","storageRebate":"3"}},"x":1,}`, alloc)
	testing.expect_value(t, e10, Decode_Error.Invalid_Json)
	_, e11 := decode_result_dry_run(`{"digest":"d",/*c*/"effects":{}}`, alloc)
	testing.expect_value(t, e11, Decode_Error.Invalid_Json)
	obj, e12 := decode_result_object(`{"data":{"objectId":"0x1","version":"1","digest":"d","content":{"big":18446744073709551615}}}`, alloc)
	testing.expect(t, e12 == nil)
	if data, ok := obj.data.?; ok {
		content, has := data.content_json.?
		testing.expect(t, has && content == `{"big":18446744073709551615}`)
	}
	object_response_destroy(&obj, alloc)
	free_all(context.temp_allocator)
}

@(test)
test_subtree_emit_shapes :: proc(t: ^testing.T) {
	alloc := context.temp_allocator
	obj, oerr := decode_result_object(`{"data":{"objectId":"0x1","version":"1","digest":"d","content":{"obj":{"arr":[1,{"s":"a\"b\\c\nd"}],"big":18446744073709551615},"ok":true,"nil":null}}}`, alloc)
	testing.expect(t, oerr == nil)
	if data, ok := obj.data.?; ok {
		content, has := data.content_json.?
		testing.expect(t, has && content == `{"obj":{"arr":[1,{"s":"a\"b\\c\nd"}],"big":18446744073709551615},"ok":true,"nil":null}`)
	}
	object_response_destroy(&obj, alloc)
	page, perr := decode_result_events(`{"data":[{"id":{"txDigest":"d","eventSeq":"1"},"packageId":"0x1","sender":"0x2","transactionModule":"m","type":"t","parsedJson":{"z":1,"a":[true,null,"x\ny"]}}],"hasNextPage":false}`, alloc)
	testing.expect(t, perr == nil && len(page.data) == 1)
	if len(page.data) == 1 {
		testing.expect_value(t, page.data[0].parsed_json, `{"z":1,"a":[true,null,"x\ny"]}`)
	}
	event_page_destroy(&page, alloc)
	free_all(context.temp_allocator)
}
