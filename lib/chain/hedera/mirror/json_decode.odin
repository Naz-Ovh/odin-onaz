package mirror

import "base:runtime"
import core "onaz:chain/hedera/core"

// decode_token_balance_value reads one {token_id, balance, ...}
// object (simple balance entries and accounts/{id}/tokens entries).
@(private, require_results)
decode_token_balance_value :: proc(v: Json_Val, allocator: runtime.Allocator) -> (Token_Balance, Error) {
	obj, ok := json_as_object(v)
	if !ok {
		return {}, Decode_Error.Wrong_Type
	}
	out: Token_Balance
	tid_v, terr := req_field(obj, "token_id")
	if terr != nil {
		return {}, terr
	}
	tid, derr := decode_entity_value(tid_v)
	if derr != nil {
		return {}, derr
	}
	out.token_id = tid
	bal_v, berr := req_field(obj, "balance")
	if berr != nil {
		return {}, berr
	}
	bal, aerr := decode_i64_value(bal_v)
	if aerr != nil {
		return {}, aerr
	}
	out.balance = bal
	dec, derr2 := opt_i64_field(obj, "decimals")
	if derr2 != nil {
		return {}, derr2
	}
	out.decimals = dec
	assoc, derr3 := opt_bool_field(obj, "automatic_association")
	if derr3 != nil {
		return {}, derr3
	}
	out.automatic_association = assoc
	cts, derr4 := opt_timestamp_field(obj, "created_timestamp")
	if derr4 != nil {
		return {}, derr4
	}
	out.created_timestamp = cts
	freeze, ferr := opt_string_owned(obj, "freeze_status", allocator)
	if ferr != nil {
		return {}, ferr
	}
	out.freeze_status = freeze
	kyc, kerr := opt_string_owned(obj, "kyc_status", allocator)
	if kerr != nil {
		token_balance_destroy(&out, allocator)
		return {}, kerr
	}
	out.kyc_status = kyc
	return out, nil
}

@(private, require_results)
decode_token_balance_array :: proc(obj: Json_Val, key: string, allocator: runtime.Allocator) -> ([]Token_Balance, Error) {
	v, has := json_field(obj, key)
	if !has || json_is_null(v) {
		return nil, nil
	}
	arr, ok := json_as_array(v)
	if !ok {
		return nil, Decode_Error.Wrong_Type
	}
	count := json_array_len(arr)
	if count == 0 {
		return nil, nil
	}
	out, aerr := make([]Token_Balance, count, allocator)
	if aerr != nil {
		return nil, Decode_Error.Allocation_Failed
	}
	it := json_array_iter(arr)
	for i in 0 ..< count {
		elem, eok := json_array_next(&it)
		if !eok {
			for j in 0 ..< i {
				token_balance_destroy(&out[j], allocator)
			}
			delete(out, allocator)
			return nil, Decode_Error.Wrong_Type
		}
		tb, terr := decode_token_balance_value(elem, allocator)
		if terr != nil {
			for j in 0 ..< i {
				token_balance_destroy(&out[j], allocator)
			}
			delete(out, allocator)
			return nil, terr
		}
		out[i] = tb
	}
	return out, nil
}

// decode_public_key reads a { _type, key } object (or null) into
// Public_Key_Info. The parsed core key is filled when the hex is a
// raw Ed25519/ECDSA key or DER; other shapes keep only the hex.
@(private, require_results)
decode_public_key :: proc(obj: Json_Val, allocator: runtime.Allocator) -> (Maybe(Public_Key_Info), Error) {
	v, has := json_field(obj, "key")
	if !has || json_is_null(v) {
		return nil, nil
	}
	key_obj, ok := json_as_object(v)
	if !ok {
		return nil, Decode_Error.Wrong_Type
	}
	info: Public_Key_Info
	type_name, terr := opt_string_owned(key_obj, "_type", allocator)
	if terr != nil {
		return nil, terr
	}
	info.type_name = type_name
	key_hex, kerr := opt_string_owned(key_obj, "key", allocator)
	if kerr != nil {
		public_key_info_destroy(&info, allocator)
		return nil, kerr
	}
	info.key_hex = key_hex
	raw, rerr := decode_hex_bytes(key_hex, allocator)
	if rerr != nil {
		public_key_info_destroy(&info, allocator)
		return nil, rerr
	}
	defer delete(raw, allocator)
	if len(raw) == 32 && info.type_name != "ECDSA_SECP256K1" {
		pub: core.Ed25519_Public_Key
		copy(pub[:], raw)
		info.public_key = core.Public_Key(pub)
	} else if len(raw) == 33 {
		pub33: core.Ecdsa_Public_Key
		copy(pub33[:], raw)
		info.public_key = core.Public_Key(pub33)
	} else {
		der_pub, derr := core.public_key_from_der(raw)
		if derr == .None {
			info.public_key = der_pub
		}
	}
	return info, nil
}

@(private, require_results)
decode_account_balance_fields :: proc(obj: Json_Val, out: ^Account_Info, allocator: runtime.Allocator) -> Error {
	if bal_v, has_bal := json_field(obj, "balance"); has_bal && !json_is_null(bal_v) {
		bal_obj, bok := json_as_object(bal_v)
		if !bok {
			return Decode_Error.Wrong_Type
		}
		bal_i, bi_err := opt_i64_field(bal_obj, "balance")
		if bi_err != nil {
			return bi_err
		}
		if bal_amt, has_amt := bal_i.?; has_amt {
			out^.balance = bal_amt
			out^.has_balance = true
		}
		bal_ts, bt_err := opt_timestamp_field(bal_obj, "timestamp")
		if bt_err != nil {
			return bt_err
		}
		out^.balance_timestamp = bal_ts
		toks, tk_err := decode_token_balance_array(bal_obj, "tokens", allocator)
		if tk_err != nil {
			return tk_err
		}
		out^.tokens = toks
	}
	return nil
}

@(private, require_results)
decode_account_info_rest :: proc(obj: Json_Val, out: ^Account_Info, allocator: runtime.Allocator) -> Error {
	key_info, kerr := decode_public_key(obj, allocator)
	if kerr != nil {
		return kerr
	}
	if ki, has_ki := key_info.?; has_ki {
		out^.key = ki
	}
	arp, arp_err := opt_i64_field(obj, "auto_renew_period")
	if arp_err != nil {
		return arp_err
	}
	out^.auto_renew_period = arp
	cts, cts_err := opt_timestamp_field(obj, "created_timestamp")
	if cts_err != nil {
		return cts_err
	}
	out^.created_timestamp = cts
	ets, ets_err := opt_timestamp_field(obj, "expiry_timestamp")
	if ets_err != nil {
		return ets_err
	}
	out^.expiry_timestamp = ets
	enonce, en_err := opt_i64_field(obj, "ethereum_nonce")
	if en_err != nil {
		return en_err
	}
	out^.ethereum_nonce = enonce
	dv, dv_err := opt_bool_field(obj, "deleted")
	if dv_err != nil {
		return dv_err
	}
	if dv2, has_dv := dv.?; has_dv {
		out^.deleted = dv2
	}
	drv, drv_err := opt_bool_field(obj, "decline_reward")
	if drv_err != nil {
		return drv_err
	}
	if drv2, has_drv := drv.?; has_drv {
		out^.decline_reward = drv2
	}
	rsv, rsv_err := opt_bool_field(obj, "receiver_sig_required")
	if rsv_err != nil {
		return rsv_err
	}
	if rsv2, has_rsv := rsv.?; has_rsv {
		out^.receiver_sig_required = rsv2
	}
	return nil
}

// decode_account_info parses a GET /accounts/{id} body
// (AccountInfo; extra transactions/links fields are ignored).
@(require_results)
decode_account_info :: proc(text: string, allocator := context.allocator) -> (Account_Info, Error) {
	doc: Json_Doc
	root, perr := parse_json_text(text, &doc, allocator)
	if perr != nil {
		return {}, perr
	}
	defer destroy_json_doc(&doc)
	obj, ok := json_as_object(root)
	if !ok {
		return {}, Decode_Error.Wrong_Type
	}
	return decode_account_info_obj(obj, allocator)
}

@(private, require_results)
decode_account_info_obj :: proc(obj: Json_Val, allocator: runtime.Allocator) -> (Account_Info, Error) {
	out: Account_Info
	acct_v, aerr := req_field(obj, "account")
	if aerr != nil {
		return {}, aerr
	}
	acct, derr := decode_entity_value(acct_v)
	if derr != nil {
		return {}, derr
	}
	out.account = acct
	alias_s, lerr := opt_string_owned(obj, "alias", allocator)
	if lerr != nil {
		return {}, lerr
	}
	out.alias = alias_s
	memo_s, merr := opt_string_owned(obj, "memo", allocator)
	if merr != nil {
		account_info_destroy(&out, allocator)
		return {}, merr
	}
	out.memo = memo_s
	if evm_v, has_evm := json_field(obj, "evm_address"); has_evm && !json_is_null(evm_v) {
		evm_s, sok := json_as_string(evm_v)
		if !sok {
			account_info_destroy(&out, allocator)
			return {}, Decode_Error.Wrong_Type
		}
		addr, perr2 := parse_evm_address(evm_s)
		if perr2 != nil {
			account_info_destroy(&out, allocator)
			return {}, perr2
		}
		out.evm_address = addr
	}
	if bal_err := decode_account_balance_fields(obj, &out, allocator); bal_err != nil {
		account_info_destroy(&out, allocator)
		return {}, bal_err
	}
	if rest_err := decode_account_info_rest(obj, &out, allocator); rest_err != nil {
		account_info_destroy(&out, allocator)
		return {}, rest_err
	}
	return out, nil
}

// decode_account_balance parses a GET /balances body and returns
// its first balances entry with the response timestamp attached.
@(require_results)
decode_account_balance :: proc(text: string, allocator := context.allocator) -> (Balance, Error) {
	doc: Json_Doc
	root, perr := parse_json_text(text, &doc, allocator)
	if perr != nil {
		return {}, perr
	}
	defer destroy_json_doc(&doc)
	obj, ok := json_as_object(root)
	if !ok {
		return {}, Decode_Error.Wrong_Type
	}
	bals_v, berr := req_field(obj, "balances")
	if berr != nil {
		return {}, berr
	}
	arr, aok := json_as_array(bals_v)
	if !aok {
		return {}, Decode_Error.Wrong_Type
	}
	if json_array_len(arr) == 0 {
		return {}, Decode_Error.Missing_Field
	}
	it := json_array_iter(arr)
	first, first_ok := json_array_next(&it)
	if !first_ok {
		return {}, Decode_Error.Wrong_Type
	}
	entry, eok := json_as_object(first)
	if !eok {
		return {}, Decode_Error.Wrong_Type
	}
	out: Balance
	acct_v, aerr := req_field(entry, "account")
	if aerr != nil {
		return {}, aerr
	}
	acct, derr := decode_entity_value(acct_v)
	if derr != nil {
		return {}, derr
	}
	out.account = acct
	bal_i, bi_err := opt_i64_field(entry, "balance")
	if bi_err != nil {
		return {}, bi_err
	}
	if bal_amt, has_amt := bal_i.?; has_amt {
		out.balance = bal_amt
	}
	toks, tk_err := decode_token_balance_array(entry, "tokens", allocator)
	if tk_err != nil {
		return {}, tk_err
	}
	out.tokens = toks
	resp_ts, rt_err := opt_timestamp_field(obj, "timestamp")
	if rt_err != nil {
		balance_destroy(&out, allocator)
		return {}, rt_err
	}
	out.timestamp = resp_ts
	return out, nil
}

// decode_token_balances_page parses one accounts/{id}/tokens page.
@(require_results)
decode_token_balances_page :: proc(text: string, allocator := context.allocator) -> (Token_Balance_Page, Error) {
	doc: Json_Doc
	root, perr := parse_json_text(text, &doc, allocator)
	if perr != nil {
		return {}, perr
	}
	defer destroy_json_doc(&doc)
	obj, ok := json_as_object(root)
	if !ok {
		return {}, Decode_Error.Wrong_Type
	}
	out: Token_Balance_Page
	toks, tk_err := decode_token_balance_array(obj, "tokens", allocator)
	if tk_err != nil {
		return {}, tk_err
	}
	out.token_balances = toks
	next_path, nerr := decode_links_next(obj, allocator)
	if nerr != nil {
		token_balance_page_destroy(&out, allocator)
		return {}, nerr
	}
	out.next_path = next_path
	return out, nil
}
