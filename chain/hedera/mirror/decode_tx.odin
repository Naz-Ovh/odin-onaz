package mirror

import "base:runtime"
import json "core:encoding/json"
import "core:strings"

// decode_mirror_error parses a mirror error body
// ({_status:{messages:[{message,detail,data}]}}) for HTTP status,
// falling back to one generated message when the shape differs.
@(require_results)
decode_mirror_error :: proc(text: string, status: u16, allocator := context.allocator) -> Mirror_Error {
	root, perr := parse_json_text(text, allocator)
	if perr != nil {
		return fallback_mirror_error(status, allocator)
	}
	defer json.destroy_value(root, allocator)
	obj, ok := json_as_object(root)
	if !ok {
		return fallback_mirror_error(status, allocator)
	}
	status_v, has_status := obj["_status"]
	if !has_status {
		return fallback_mirror_error(status, allocator)
	}
	status_obj, sok := json_as_object(status_v)
	if !sok {
		return fallback_mirror_error(status, allocator)
	}
	msgs_v, has_msgs := status_obj["messages"]
	if !has_msgs {
		return fallback_mirror_error(status, allocator)
	}
	arr, aok := json_as_array(msgs_v)
	if !aok || len(arr) == 0 {
		return fallback_mirror_error(status, allocator)
	}
	out: Mirror_Error
	out.status = status
	msgs, merr := make([]Mirror_Message, len(arr), allocator)
	if merr != nil {
		return fallback_mirror_error(status, allocator)
	}
	out.messages = msgs
	for i in 0 ..< len(arr) {
		entry, eok := json_as_object(arr[i])
		if !eok {
			continue
		}
		msg_text, _ := opt_string_owned(entry, "message", allocator)
		detail_text, _ := opt_string_owned(entry, "detail", allocator)
		data_text, _ := opt_string_owned(entry, "data", allocator)
		out.messages[i] = Mirror_Message{message = msg_text, detail = detail_text, data = data_text}
	}
	return out
}

@(private, require_results)
fallback_mirror_error :: proc(status: u16, allocator: runtime.Allocator) -> Mirror_Error {
	b := strings.builder_make(allocator)
	defer strings.builder_destroy(&b)
	strings.write_string(&b, "http status ")
	write_u64_builder(&b, u64(status))
	text, _ := clone_json_string(strings.to_string(b), allocator)
	msgs := make([]Mirror_Message, 1, allocator)
	if msgs == nil {
		return Mirror_Error{status = status}
	}
	msgs[0] = Mirror_Message{message = text}
	return Mirror_Error{status = status, messages = msgs}
}

@(private, require_results)
decode_transfer_value :: proc(v: json.Value) -> (Transfer_Entry, Error) {
	obj, ok := json_as_object(v)
	if !ok {
		return {}, Decode_Error.Wrong_Type
	}
	out: Transfer_Entry
	acct_v, aerr := req_field(obj, "account")
	if aerr != nil {
		return {}, aerr
	}
	acct, derr := decode_entity_value(acct_v)
	if derr != nil {
		return {}, derr
	}
	out.account = acct
	amt_v, merr := req_field(obj, "amount")
	if merr != nil {
		return {}, merr
	}
	amt, aerr2 := decode_i64_value(amt_v)
	if aerr2 != nil {
		return {}, aerr2
	}
	out.amount = amt
	appr, perr := opt_bool_field(obj, "is_approval")
	if perr != nil {
		return {}, perr
	}
	if av, has_av := appr.?; has_av {
		out.is_approval = av
	}
	return out, nil
}

@(private, require_results)
decode_token_transfer_value :: proc(v: json.Value) -> (Token_Transfer, Error) {
	obj, ok := json_as_object(v)
	if !ok {
		return {}, Decode_Error.Wrong_Type
	}
	out: Token_Transfer
	tid_v, terr := req_field(obj, "token_id")
	if terr != nil {
		return {}, terr
	}
	tid, derr := decode_entity_value(tid_v)
	if derr != nil {
		return {}, derr
	}
	out.token_id = tid
	acct_v, aerr := req_field(obj, "account")
	if aerr != nil {
		return {}, aerr
	}
	acct, derr2 := decode_entity_value(acct_v)
	if derr2 != nil {
		return {}, derr2
	}
	out.account = acct
	amt_v, merr := req_field(obj, "amount")
	if merr != nil {
		return {}, merr
	}
	amt, aerr2 := decode_i64_value(amt_v)
	if aerr2 != nil {
		return {}, aerr2
	}
	out.amount = amt
	appr, perr := opt_bool_field(obj, "is_approval")
	if perr != nil {
		return {}, perr
	}
	if av, has_av := appr.?; has_av {
		out.is_approval = av
	}
	return out, nil
}

@(private, require_results)
decode_nft_transfer_value :: proc(v: json.Value) -> (Nft_Transfer, Error) {
	obj, ok := json_as_object(v)
	if !ok {
		return {}, Decode_Error.Wrong_Type
	}
	out: Nft_Transfer
	tid_v, terr := req_field(obj, "token_id")
	if terr != nil {
		return {}, terr
	}
	tid, derr := decode_entity_value(tid_v)
	if derr != nil {
		return {}, derr
	}
	out.token_id = tid
	sender_v, serr := req_field(obj, "sender_account_id")
	if serr != nil {
		return {}, serr
	}
	sender, derr2 := decode_entity_value(sender_v)
	if derr2 != nil {
		return {}, derr2
	}
	out.sender_account = sender
	recv_v, rerr := req_field(obj, "receiver_account_id")
	if rerr != nil {
		return {}, rerr
	}
	recv, derr3 := decode_entity_value(recv_v)
	if derr3 != nil {
		return {}, derr3
	}
	out.receiver_account = recv
	serial, serr2 := opt_i64_field(obj, "serial_number")
	if serr2 != nil {
		return {}, serr2
	}
	if sv, has_sv := serial.?; has_sv {
		out.serial_number = sv
	}
	appr, perr := opt_bool_field(obj, "is_approval")
	if perr != nil {
		return {}, perr
	}
	if av, has_av := appr.?; has_av {
		out.is_approval = av
	}
	return out, nil
}

@(private, require_results)
decode_transaction_rest :: proc(obj: json.Object, out: ^Transaction, allocator: runtime.Allocator) -> Error {
	fee, fee_err := opt_i64_field(obj, "charged_tx_fee")
	if fee_err != nil {
		return fee_err
	}
	if fv, has_fv := fee.?; has_fv {
		out^.charged_tx_fee = fv
	}
	max_fee, mf_err := opt_i64_field(obj, "max_fee")
	if mf_err != nil {
		return mf_err
	}
	if mv, has_mv := max_fee.?; has_mv {
		out^.max_fee = mv
	}
	nonce, n_err := opt_i64_field(obj, "nonce")
	if n_err != nil {
		return n_err
	}
	if nv, has_nv := nonce.?; has_nv {
		out^.nonce = nv
	}
	node_id, node_err := opt_entity_field(obj, "node")
	if node_err != nil {
		return node_err
	}
	out^.node = node_id
	entity_id, ent_err := opt_entity_field(obj, "entity_id")
	if ent_err != nil {
		return ent_err
	}
	out^.entity_id = entity_id
	sched, sched_err := opt_bool_field(obj, "scheduled")
	if sched_err != nil {
		return sched_err
	}
	if sv2, has_sv := sched.?; has_sv {
		out^.scheduled = sv2
	}
	transfers, tr_err := decode_transfers_field(obj, allocator)
	if tr_err != nil {
		return tr_err
	}
	out^.transfers = transfers
	token_txs, tt_err := decode_token_transfers_field(obj, allocator)
	if tt_err != nil {
		return tt_err
	}
	out^.token_transfers = token_txs
	nft_txs, nt_err := decode_nft_transfers_field(obj, allocator)
	if nt_err != nil {
		return nt_err
	}
	out^.nft_transfers = nft_txs
	return nil
}

// decode_transaction_value reads one mirror transaction object.
// transaction_id and consensus_timestamp are required; the rest
// default when absent or null.
@(require_results)
decode_transaction_value :: proc(v: json.Value, allocator := context.allocator) -> (Transaction, Error) {
	obj, ok := json_as_object(v)
	if !ok {
		return {}, Decode_Error.Wrong_Type
	}
	out: Transaction
	tid_v, terr := req_field(obj, "transaction_id")
	if terr != nil {
		return {}, terr
	}
	tid_s, sok := json_as_string(tid_v)
	if !sok {
		return {}, Decode_Error.Wrong_Type
	}
	tid, perr := transaction_id_parse(tid_s)
	if perr != nil {
		return {}, perr
	}
	out.transaction_id = tid
	cts_v, cerr := req_field(obj, "consensus_timestamp")
	if cerr != nil {
		return {}, cerr
	}
	cts, derr := decode_timestamp_value(cts_v)
	if derr != nil {
		return {}, derr
	}
	out.consensus_timestamp = cts
	vst, vst_err := opt_timestamp_field(obj, "valid_start_timestamp")
	if vst_err != nil {
		return {}, vst_err
	}
	out.valid_start_timestamp = vst
	type_s, terr2 := opt_string_owned(obj, "name", allocator)
	if terr2 != nil {
		return {}, terr2
	}
	out.type_name = type_s
	result_s, rerr := opt_string_owned(obj, "result", allocator)
	if rerr != nil {
		transaction_destroy(&out, allocator)
		return {}, rerr
	}
	out.result = result_s
	hash_s, herr := opt_string_owned(obj, "transaction_hash", allocator)
	if herr != nil {
		transaction_destroy(&out, allocator)
		return {}, herr
	}
	out.transaction_hash = hash_s
	memo_s, merr := opt_string_owned(obj, "memo_base64", allocator)
	if merr != nil {
		transaction_destroy(&out, allocator)
		return {}, merr
	}
	out.memo_base64 = memo_s
	if rest_err := decode_transaction_rest(obj, &out, allocator); rest_err != nil {
		transaction_destroy(&out, allocator)
		return {}, rest_err
	}
	return out, nil
}

@(private, require_results)
decode_transfers_field :: proc(obj: json.Object, allocator: runtime.Allocator) -> ([]Transfer_Entry, Error) {
	v, has := obj["transfers"]
	if !has || json_is_null(v) {
		return nil, nil
	}
	arr, ok := json_as_array(v)
	if !ok {
		return nil, Decode_Error.Wrong_Type
	}
	if len(arr) == 0 {
		return nil, nil
	}
	out, aerr := make([]Transfer_Entry, len(arr), allocator)
	if aerr != nil {
		return nil, Decode_Error.Allocation_Failed
	}
	for i in 0 ..< len(arr) {
		entry, terr := decode_transfer_value(arr[i])
		if terr != nil {
			delete(out, allocator)
			return nil, terr
		}
		out[i] = entry
	}
	return out, nil
}

@(private, require_results)
decode_token_transfers_field :: proc(obj: json.Object, allocator: runtime.Allocator) -> ([]Token_Transfer, Error) {
	v, has := obj["token_transfers"]
	if !has || json_is_null(v) {
		return nil, nil
	}
	arr, ok := json_as_array(v)
	if !ok {
		return nil, Decode_Error.Wrong_Type
	}
	if len(arr) == 0 {
		return nil, nil
	}
	out, aerr := make([]Token_Transfer, len(arr), allocator)
	if aerr != nil {
		return nil, Decode_Error.Allocation_Failed
	}
	for i in 0 ..< len(arr) {
		entry, terr := decode_token_transfer_value(arr[i])
		if terr != nil {
			delete(out, allocator)
			return nil, terr
		}
		out[i] = entry
	}
	return out, nil
}

@(private, require_results)
decode_nft_transfers_field :: proc(obj: json.Object, allocator: runtime.Allocator) -> ([]Nft_Transfer, Error) {
	v, has := obj["nft_transfers"]
	if !has || json_is_null(v) {
		return nil, nil
	}
	arr, ok := json_as_array(v)
	if !ok {
		return nil, Decode_Error.Wrong_Type
	}
	if len(arr) == 0 {
		return nil, nil
	}
	out, aerr := make([]Nft_Transfer, len(arr), allocator)
	if aerr != nil {
		return nil, Decode_Error.Allocation_Failed
	}
	for i in 0 ..< len(arr) {
		entry, terr := decode_nft_transfer_value(arr[i])
		if terr != nil {
			delete(out, allocator)
			return nil, terr
		}
		out[i] = entry
	}
	return out, nil
}

// decode_transactions_page parses one GET /transactions page.
@(require_results)
decode_transactions_page :: proc(text: string, allocator := context.allocator) -> (Transactions_Page, Error) {
	root, perr := parse_json_text(text, allocator)
	if perr != nil {
		return {}, perr
	}
	defer json.destroy_value(root, allocator)
	obj, ok := json_as_object(root)
	if !ok {
		return {}, Decode_Error.Wrong_Type
	}
	txs_v, terr := req_field(obj, "transactions")
	if terr != nil {
		return {}, terr
	}
	arr, aok := json_as_array(txs_v)
	if !aok {
		return {}, Decode_Error.Wrong_Type
	}
	out: Transactions_Page
	if len(arr) > 0 {
		txs, aerr := make([]Transaction, len(arr), allocator)
		if aerr != nil {
			return {}, Decode_Error.Allocation_Failed
		}
		for i in 0 ..< len(arr) {
			tx, tx_err := decode_transaction_value(arr[i], allocator)
			if tx_err != nil {
				for j in 0 ..< i {
					transaction_destroy(&txs[j], allocator)
				}
				delete(txs, allocator)
				return {}, tx_err
			}
			txs[i] = tx
		}
		out.transactions = txs
	}
	next_path, nerr := decode_links_next(obj, allocator)
	if nerr != nil {
		transactions_page_destroy(&out, allocator)
		return {}, nerr
	}
	out.next_path = next_path
	return out, nil
}

