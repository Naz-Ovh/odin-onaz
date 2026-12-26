package mirror

import "base:runtime"
import json "core:encoding/json"
import "core:mem"
import "core:testing"

@(private)
OOM_ACCOUNT_JSON :: `{"account":"0.0.2","alias":"a","auto_renew_period":105825166,"balance":{"balance":3384347739420820540,"timestamp":"1797282537.538204132","tokens":[{"token_id":"0.0.200001","balance":8,"decimals":3,"freeze_status":"UNFROZEN","kyc_status":"GRANTED"}]},"created_timestamp":"1706812520.644859498","decline_reward":false,"deleted":false,"ethereum_nonce":0,"evm_address":"0x0000000000000000000000000000000000000002","expiry_timestamp":"1812637686.644859498","key":{"_type":"ED25519","key":"e06b22e0966108fa5d63fc6ae53f9824319b891cd4d6050dbf2b242be7e13344"},"memo":"memo","receiver_sig_required":false}`

@(private)
Mirror_OOM_Alloc :: struct {
	backing: runtime.Allocator,
	fail_at: int,
	count:   int,
	denied:  bool,
}

@(private)
mirror_oom_alloc_proc :: proc(
	allocator_data: rawptr,
	mode: runtime.Allocator_Mode,
	size, alignment: int,
	old_memory: rawptr,
	old_size: int,
	location := #caller_location,
) -> ([]u8, runtime.Allocator_Error) {
	st := (^Mirror_OOM_Alloc)(allocator_data)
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
Mirror_OOM_Case :: enum {
	Account_Info,
	Account_Balance,
	Token_Balances_Page,
	Transactions_Page,
	Exchange_Rate_Set,
	Network_Fees,
	Network_Nodes_Page,
	Contract_Call_Result,
	Mirror_Error,
	Mirror_Fallback,
	Transaction_Value,
}

@(private)
mirror_oom_call_accounts :: proc(c: Mirror_OOM_Case, allocator: runtime.Allocator) -> bool {
	#partial switch c {
	case .Account_Info:
		v, err := decode_account_info(OOM_ACCOUNT_JSON, allocator)
		if err != nil {
			return true
		}
		account_info_destroy(&v, allocator)
	case .Account_Balance:
		v, err := decode_account_balance(BALANCES_JSON, allocator)
		if err != nil {
			return true
		}
		balance_destroy(&v, allocator)
	case .Token_Balances_Page:
		v, err := decode_token_balances_page(TOKENS_PAGE1, allocator)
		if err != nil {
			return true
		}
		token_balance_page_destroy(&v, allocator)
	}
	return false
}

@(private)
mirror_oom_call_transactions :: proc(c: Mirror_OOM_Case, allocator: runtime.Allocator) -> bool {
	#partial switch c {
	case .Transactions_Page:
		v, err := decode_transactions_page(TX_PAGE1, allocator)
		if err != nil {
			return true
		}
		transactions_page_destroy(&v, allocator)
	case .Transaction_Value:
		v, jerr := json.parse_string(TX2_JSON, json.Specification.JSON, true, context.allocator)
		if jerr != nil {
			return true
		}
		defer json.destroy_value(v, context.allocator)
		tx, err := decode_transaction_value(v, allocator)
		if err != nil {
			return true
		}
		transaction_destroy(&tx, allocator)
	}
	return false
}

@(private)
mirror_oom_call_network :: proc(c: Mirror_OOM_Case, allocator: runtime.Allocator) -> bool {
	#partial switch c {
	case .Exchange_Rate_Set:
		_, err := decode_exchange_rate_set(EXCHANGE_JSON, allocator)
		if err != nil {
			return true
		}
	case .Network_Fees:
		v, err := decode_network_fees(FEES_JSON, allocator)
		if err != nil {
			return true
		}
		network_fees_destroy(&v, allocator)
	case .Network_Nodes_Page:
		v, err := decode_network_nodes_page(NODES_PAGE1, allocator)
		if err != nil {
			return true
		}
		network_nodes_page_destroy(&v, allocator)
	case .Contract_Call_Result:
		v, err := decode_contract_call_result(CONTRACT_RESULT_JSON, allocator)
		if err != nil {
			return true
		}
		delete(v, allocator)
	}
	return false
}

@(private)
mirror_oom_call_errors :: proc(c: Mirror_OOM_Case, allocator: runtime.Allocator) -> bool {
	text := NOT_FOUND_JSON if c == .Mirror_Error else `{not json`
	status := u16(404) if c == .Mirror_Error else u16(500)
	v := decode_mirror_error(text, status, allocator)
	e := Error(v)
	error_destroy(&e, allocator)
	return false
}

@(private)
mirror_oom_call :: proc(c: Mirror_OOM_Case, allocator: runtime.Allocator) -> bool {
	switch c {
	case .Account_Info, .Account_Balance, .Token_Balances_Page:
		return mirror_oom_call_accounts(c, allocator)
	case .Transactions_Page, .Transaction_Value:
		return mirror_oom_call_transactions(c, allocator)
	case .Exchange_Rate_Set, .Network_Fees, .Network_Nodes_Page, .Contract_Call_Result:
		return mirror_oom_call_network(c, allocator)
	case .Mirror_Error, .Mirror_Fallback:
		return mirror_oom_call_errors(c, allocator)
	}
	return false
}

@(private)
mirror_expect_oom_clean :: proc(t: ^testing.T, c: Mirror_OOM_Case, label: string) {
	for fail_at := 0; fail_at < 512; fail_at += 1 {
		track: mem.Tracking_Allocator
		mem.tracking_allocator_init(&track, context.allocator)
		st := Mirror_OOM_Alloc{backing = mem.tracking_allocator(&track), fail_at = fail_at}
		alloc := runtime.Allocator{data = &st, procedure = mirror_oom_alloc_proc}
		failed := mirror_oom_call(c, alloc)
		leaked := track.current_memory_allocated != 0 || len(track.allocation_map) != 0
		testing.expectf(t, !leaked, "%s fail_at=%d leaked=%d allocs=%d", label, fail_at, track.current_memory_allocated, len(track.allocation_map))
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
		"account_info",
		"account_balance",
		"token_balances_page",
		"transactions_page",
		"exchange_rate_set",
		"network_fees",
		"network_nodes_page",
		"contract_call_result",
		"mirror_error",
		"mirror_fallback",
		"transaction_value",
	}
	for label, i in labels {
		mirror_expect_oom_clean(t, Mirror_OOM_Case(i), label)
	}
}

@(private)
check_missing_null_account :: proc(t: ^testing.T) {
	base, berr := decode_account_info(`{"account":"0.0.2"}`, context.temp_allocator)
	testing.expect(t, berr == nil)
	full, ferr := decode_account_info(`{"account":"0.0.2","alias":null,"memo":null,"evm_address":null,"key":null,"balance":null,"auto_renew_period":null,"created_timestamp":null,"expiry_timestamp":null,"ethereum_nonce":null,"deleted":null,"decline_reward":null,"receiver_sig_required":null}`, context.temp_allocator)
	testing.expect(t, ferr == nil)
	testing.expect_value(t, full.account.num, base.account.num)
	testing.expect_value(t, len(full.alias), 0)
	testing.expect_value(t, len(full.memo), 0)
	_, has_evm := full.evm_address.?
	testing.expect(t, !has_evm)
	_, has_key := full.key.?
	testing.expect(t, !has_key)
	testing.expect(t, !full.has_balance)
	_, has_bt := full.balance_timestamp.?
	testing.expect(t, !has_bt)
	_, has_arp := full.auto_renew_period.?
	testing.expect(t, !has_arp)
	_, has_ct := full.created_timestamp.?
	testing.expect(t, !has_ct)
	_, has_et := full.expiry_timestamp.?
	testing.expect(t, !has_et)
	_, has_nonce := full.ethereum_nonce.?
	testing.expect(t, !has_nonce)
	testing.expect(t, !full.deleted && !full.decline_reward && !full.receiver_sig_required)
	testing.expect_value(t, len(full.tokens), 0)

	tok_a, ta := decode_token_balances_page(`{"tokens":[{"token_id":"0.0.1","balance":1}]}`, context.temp_allocator)
	testing.expect(t, ta == nil)
	tok_b, tb := decode_token_balances_page(`{"tokens":[{"token_id":"0.0.1","balance":1,"decimals":null,"automatic_association":null,"created_timestamp":null,"freeze_status":null,"kyc_status":null}],"links":{"next":null}}`, context.temp_allocator)
	testing.expect(t, tb == nil)
	testing.expect_value(t, len(tok_a.token_balances), 1)
	testing.expect_value(t, len(tok_b.token_balances), 1)
	testing.expect_value(t, tok_a.next_path, "")
	testing.expect_value(t, tok_b.next_path, "")
	if len(tok_a.token_balances) == 1 && len(tok_b.token_balances) == 1 {
		testing.expect_value(t, tok_b.token_balances[0].freeze_status, "")
		testing.expect_value(t, tok_b.token_balances[0].kyc_status, "")
		_, hd := tok_b.token_balances[0].decimals.?
		testing.expect(t, !hd)
		_, ha := tok_b.token_balances[0].automatic_association.?
		testing.expect(t, !ha)
		_, hc := tok_b.token_balances[0].created_timestamp.?
		testing.expect(t, !hc)
	}
}

@(private)
check_missing_null_transactions :: proc(t: ^testing.T) {
	tx_a, xa := decode_transactions_page(`{"transactions":[{"transaction_id":"0.0.8-1-1","consensus_timestamp":"1.000000001"}]}`, context.temp_allocator)
	testing.expect(t, xa == nil)
	tx_b, xb := decode_transactions_page(`{"transactions":[{"transaction_id":"0.0.8-1-1","consensus_timestamp":"1.000000001","valid_start_timestamp":null,"name":null,"result":null,"transaction_hash":null,"memo_base64":null,"charged_tx_fee":null,"max_fee":null,"nonce":null,"node":null,"entity_id":null,"scheduled":null,"transfers":null,"token_transfers":null,"nft_transfers":null}],"links":{}}`, context.temp_allocator)
	testing.expect(t, xb == nil)
	if xa != nil || xb != nil || len(tx_a.transactions) != 1 || len(tx_b.transactions) != 1 {
		return
	}
	ta_tx := tx_b.transactions[0]
	testing.expect_value(t, ta_tx.type_name, "")
	testing.expect_value(t, ta_tx.result, "")
	testing.expect_value(t, ta_tx.transaction_hash, "")
	testing.expect_value(t, ta_tx.memo_base64, "")
	testing.expect_value(t, ta_tx.charged_tx_fee, i64(0))
	testing.expect_value(t, ta_tx.max_fee, i64(0))
	testing.expect_value(t, ta_tx.nonce, i64(0))
	testing.expect(t, !ta_tx.scheduled)
	_, hvs := ta_tx.valid_start_timestamp.?
	testing.expect(t, !hvs)
	_, hnode := ta_tx.node.?
	testing.expect(t, !hnode)
	_, hent := ta_tx.entity_id.?
	testing.expect(t, !hent)
	testing.expect_value(t, len(ta_tx.transfers), 0)
	testing.expect_value(t, len(ta_tx.token_transfers), 0)
	testing.expect_value(t, len(ta_tx.nft_transfers), 0)
	testing.expect_value(t, len(tx_b.next_path), 0)
}

@(private)
check_missing_null_network :: proc(t: ^testing.T) {
	fee_a, fa := decode_network_fees(`{"fees":[{}]}`, context.temp_allocator)
	testing.expect(t, fa == nil)
	fee_b, fb := decode_network_fees(`{"fees":[{"gas":null,"transaction_type":null}],"timestamp":null}`, context.temp_allocator)
	testing.expect(t, fb == nil)
	if fa == nil && fb == nil {
		testing.expect_value(t, len(fee_a.fees), 1)
		testing.expect_value(t, len(fee_b.fees), 1)
		testing.expect_value(t, fee_b.fees[0].transaction_type, "")
		testing.expect_value(t, fee_b.fees[0].gas, i64(0))
		_, hts := fee_b.timestamp.?
		testing.expect(t, !hts)
	}

	node_a, na := decode_network_nodes_page(`{"nodes":[{"node_account_id":"0.0.3"}]}`, context.temp_allocator)
	testing.expect(t, na == nil)
	node_b, nb := decode_network_nodes_page(`{"nodes":[{"node_account_id":"0.0.3","node_id":null,"file_id":null,"description":null,"memo":null,"decline_reward":null,"service_endpoints":null}],"links":{"next":null}}`, context.temp_allocator)
	testing.expect(t, nb == nil)
	if na == nil && nb == nil && len(node_a.nodes) == 1 && len(node_b.nodes) == 1 {
		nd := node_b.nodes[0]
		testing.expect_value(t, nd.description, "")
		testing.expect_value(t, nd.memo, "")
		testing.expect_value(t, nd.node_id, i64(0))
		testing.expect(t, !nd.decline_reward)
		testing.expect_value(t, len(nd.service_endpoints), 0)
		_, hf := nd.file_id.?
		testing.expect(t, !hf)
	}
}

@(private)
check_missing_null_errors :: proc(t: ^testing.T) {
	_, m1 := decode_account_info(`{}`, context.temp_allocator)
	testing.expect_value(t, m1.(Decode_Error), Decode_Error.Missing_Field)
	_, m2 := decode_account_balance(`{}`, context.temp_allocator)
	testing.expect_value(t, m2.(Decode_Error), Decode_Error.Missing_Field)
	_, m3 := decode_account_balance(`{"balances":[]}`, context.temp_allocator)
	testing.expect_value(t, m3.(Decode_Error), Decode_Error.Missing_Field)
	_, m4 := decode_transactions_page(`{}`, context.temp_allocator)
	testing.expect_value(t, m4.(Decode_Error), Decode_Error.Missing_Field)
	_, m5 := decode_exchange_rate_set(`{}`, context.temp_allocator)
	testing.expect_value(t, m5.(Decode_Error), Decode_Error.Missing_Field)
	_, m6 := decode_network_nodes_page(`{}`, context.temp_allocator)
	testing.expect_value(t, m6.(Decode_Error), Decode_Error.Missing_Field)
	_, m7 := decode_contract_call_result(`{}`, context.temp_allocator)
	testing.expect_value(t, m7.(Decode_Error), Decode_Error.Missing_Field)
	_, m8 := decode_token_balances_page(`{"tokens":[{"token_id":"0.0.1"}]}`, context.temp_allocator)
	testing.expect_value(t, m8.(Decode_Error), Decode_Error.Missing_Field)
	_, m9 := decode_token_balances_page(`{"tokens":[{"token_id":null,"balance":1}]}`, context.temp_allocator)
	testing.expect_value(t, m9.(Decode_Error), Decode_Error.Wrong_Type)
	_, m10 := decode_account_info(`{"account":null}`, context.temp_allocator)
	testing.expect_value(t, m10.(Decode_Error), Decode_Error.Wrong_Type)
	_, m11 := decode_transactions_page(`{"transactions":null}`, context.temp_allocator)
	testing.expect_value(t, m11.(Decode_Error), Decode_Error.Wrong_Type)
}

@(test)
test_missing_and_null_fields :: proc(t: ^testing.T) {
	check_missing_null_account(t)
	check_missing_null_transactions(t)
	check_missing_null_network(t)
	check_missing_null_errors(t)
}

@(test)
test_strict_json_and_big_numbers :: proc(t: ^testing.T) {
	_, e1 := decode_account_info(`{"account":"0.0.2","account":"0.0.3"}`, context.temp_allocator)
	testing.expect_value(t, e1.(Decode_Error), Decode_Error.Invalid_Json)
	_, e2 := decode_account_info("\xef\xbb\xbf{\"account\":\"0.0.2\"}", context.temp_allocator)
	testing.expect_value(t, e2.(Decode_Error), Decode_Error.Invalid_Json)
	_, e3 := decode_account_info(`{"account":"0.0.2"}` + "\x00", context.temp_allocator)
	testing.expect_value(t, e3.(Decode_Error), Decode_Error.Invalid_Json)
	_, e4 := decode_account_info(`{"account":"0.0.2","balance":{"balance":9223372036854775808}}`, context.temp_allocator)
	testing.expect_value(t, e4.(Decode_Error), Decode_Error.Overflow)
	_, e5 := decode_account_info(`{"account":"0.0.2","balance":{"balance":"9223372036854775808"}}`, context.temp_allocator)
	testing.expect_value(t, e5.(Decode_Error), Decode_Error.Invalid_Amount)
	_, e6 := decode_account_info(`{"account":"0.0.2","balance":{"balance":18446744073709551616}}`, context.temp_allocator)
	testing.expect_value(t, e6.(Decode_Error), Decode_Error.Wrong_Type)
	_, e7 := decode_account_info(`{"account":9223372036854775808}`, context.temp_allocator)
	testing.expect_value(t, e7.(Decode_Error), Decode_Error.Invalid_Account_Id)
}
