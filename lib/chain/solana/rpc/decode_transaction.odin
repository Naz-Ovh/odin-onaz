package sol_rpc

import "base:runtime"
import "core:strconv"
import "core:strings"
import njson "onaz:encoding/njson"
import core "onaz:chain/solana/core"

@(private, require_results)
decode_u64_array_value :: proc(v: Json_Val, allocator: runtime.Allocator) -> ([]u64, Error) {
	arr, ok := json_as_array(v)
	if !ok {
		return nil, Decode_Error.Wrong_Type
	}
	n := json_array_len(arr)
	if n == 0 {
		return nil, nil
	}
	out, aerr := make([]u64, n, allocator)
	if aerr != nil {
		return nil, Decode_Error.Allocation_Failed
	}
	it := json_array_iter(arr)
	for i in 0 ..< n {
		elem, elem_ok := json_array_next(&it)
		if !elem_ok {
			delete(out, allocator)
			return nil, Decode_Error.Wrong_Type
		}
		val, nerr := decode_u64_json(elem)
		if nerr != nil {
			delete(out, allocator)
			return nil, nerr
		}
		out[i] = val
	}
	return out, nil
}

@(private, require_results)
decode_signature_array_value :: proc(v: Json_Val, allocator: runtime.Allocator) -> ([]core.Signature, Error) {
	arr, ok := json_as_array(v)
	if !ok {
		return nil, Decode_Error.Wrong_Type
	}
	n := json_array_len(arr)
	if n == 0 {
		return nil, nil
	}
	out, aerr := make([]core.Signature, n, allocator)
	if aerr != nil {
		return nil, Decode_Error.Allocation_Failed
	}
	it := json_array_iter(arr)
	for i in 0 ..< n {
		elem, elem_ok := json_array_next(&it)
		if !elem_ok {
			delete(out, allocator)
			return nil, Decode_Error.Wrong_Type
		}
		sig, serr := decode_signature_json(elem)
		if serr != nil {
			delete(out, allocator)
			return nil, serr
		}
		out[i] = sig
	}
	return out, nil
}

@(private, require_results)
decode_version_field :: proc(obj: Json_Val, allocator: runtime.Allocator) -> (Maybe(string), Error) {
	v, has := json_field(obj, "version")
	if !has || json_is_null(v) {
		return nil, nil
	}
	switch njson.node_kind(v.doc, v.id) {
	case .String:
		s, sok := json_as_string(v)
		if !sok {
			return nil, Decode_Error.Wrong_Type
		}
		cloned, cerr := strings.clone(s, allocator)
		if cerr != nil {
			return nil, Decode_Error.Allocation_Failed
		}
		return cloned, nil
	case .Int:
		n, nok := njson.node_as_i64(v.doc, v.id)
		if !nok {
			return nil, Decode_Error.Wrong_Type
		}
		buf: [24]u8
		s, _ := strconv.write_int(buf[:], n, 10)
		cloned, cerr := strings.clone(s, allocator)
		if cerr != nil {
			return nil, Decode_Error.Allocation_Failed
		}
		return cloned, nil
	case .Uint:
		n, nok := njson.node_as_u64(v.doc, v.id)
		if !nok {
			return nil, Decode_Error.Wrong_Type
		}
		buf: [24]u8
		s, _ := strconv.write_uint(buf[:], n, 10)
		cloned, cerr := strings.clone(s, allocator)
		if cerr != nil {
			return nil, Decode_Error.Allocation_Failed
		}
		return cloned, nil
	case .Null, .Float, .Bool, .Array, .Object:
		return nil, Decode_Error.Wrong_Type
	}
	return nil, Decode_Error.Wrong_Type
}

@(private, require_results)
decode_transaction_meta_value :: proc(v: Json_Val, allocator: runtime.Allocator) -> (Transaction_Meta, Error) {
	obj, ok := json_as_object(v)
	if !ok {
		return {}, Decode_Error.Wrong_Type
	}
	out: Transaction_Meta
	var_err: Error
	out.fee, var_err = decode_required_u64(obj, "fee")
	if var_err != nil {
		return {}, var_err
	}
	out.err, var_err = decode_opt_raw_json_field(obj, "err", allocator)
	if var_err != nil {
		return {}, var_err
	}
	if pre_v, has_pre := json_field(obj, "preBalances"); has_pre && !json_is_null(pre_v) {
		out.pre_balances, var_err = decode_u64_array_value(pre_v, allocator)
		if var_err != nil {
			transaction_meta_destroy(&out, allocator)
			return {}, var_err
		}
	}
	if post_v, has_post := json_field(obj, "postBalances"); has_post && !json_is_null(post_v) {
		out.post_balances, var_err = decode_u64_array_value(post_v, allocator)
		if var_err != nil {
			transaction_meta_destroy(&out, allocator)
			return {}, var_err
		}
	}
	if logs_v, has_logs := json_field(obj, "logMessages"); has_logs && !json_is_null(logs_v) {
		out.log_messages, var_err = decode_string_array_value(logs_v, allocator)
		if var_err != nil {
			transaction_meta_destroy(&out, allocator)
			return {}, var_err
		}
	}
	out.compute_units_consumed, var_err = decode_opt_u64_field(obj, "computeUnitsConsumed")
	if var_err != nil {
		transaction_meta_destroy(&out, allocator)
		return {}, var_err
	}
	return out, nil
}

@(private, require_results)
decode_json_transaction_content :: proc(
	v: Json_Val,
	version: Maybe(string),
	allocator: runtime.Allocator,
) -> ([]core.Signature, Maybe(core.Versioned_Message), Error) {
	obj, ok := json_as_object(v)
	if !ok {
		return nil, nil, Decode_Error.Wrong_Type
	}
	sigs_v, has_sigs := json_field(obj, "signatures")
	if !has_sigs {
		return nil, nil, Decode_Error.Missing_Field
	}
	sigs, serr := decode_signature_array_value(sigs_v, allocator)
	if serr != nil {
		return nil, nil, serr
	}
	msg_v, has_msg := json_field(obj, "message")
	if !has_msg {
		delete(sigs, allocator)
		return nil, nil, Decode_Error.Missing_Field
	}
	msg, merr := decode_transaction_message_value(msg_v, version, allocator)
	if merr != nil {
		delete(sigs, allocator)
		return nil, nil, merr
	}
	return sigs, msg, nil
}

@(private, require_results)
decode_base64_transaction_content :: proc(v: Json_Val, allocator: runtime.Allocator) -> ([]u8, Error) {
	arr, ok := json_as_array(v)
	if !ok {
		return nil, Decode_Error.Wrong_Type
	}
	if json_array_len(arr) < 2 {
		return nil, Decode_Error.Wrong_Type
	}
	data_el, data_ok := json_array_at(arr, 0)
	enc_el, enc_ok := json_array_at(arr, 1)
	if !data_ok || !enc_ok {
		return nil, Decode_Error.Wrong_Type
	}
	data_s, dok := json_as_string(data_el)
	enc_s, eok := json_as_string(enc_el)
	if !dok || !eok {
		return nil, Decode_Error.Wrong_Type
	}
	if enc_s != "base64" {
		return nil, Decode_Error.Invalid_Encoding
	}
	return parse_base64_bytes(data_s, allocator)
}

@(private, require_results)
decode_transaction_info_value :: proc(
	v: Json_Val,
	encoding: Transaction_Encoding,
	allocator: runtime.Allocator,
) -> (Transaction_Info, Error) {
	obj, ok := json_as_object(v)
	if !ok {
		return {}, Decode_Error.Wrong_Type
	}
	out: Transaction_Info
	out.encoding = encoding
	var_err: Error
	out.slot, var_err = decode_required_u64(obj, "slot")
	if var_err != nil {
		return {}, var_err
	}
	out.block_time, var_err = decode_opt_i64_field(obj, "blockTime")
	if var_err != nil {
		return {}, var_err
	}
	out.version, var_err = decode_version_field(obj, allocator)
	if var_err != nil {
		return {}, var_err
	}
	if meta_v, has_meta := json_field(obj, "meta"); has_meta && !json_is_null(meta_v) {
		meta, merr := decode_transaction_meta_value(meta_v, allocator)
		if merr != nil {
			transaction_info_destroy(&out, allocator)
			return {}, merr
		}
		out.meta = meta
	}
	tx_v, has_tx := json_field(obj, "transaction")
	if !has_tx {
		transaction_info_destroy(&out, allocator)
		return {}, Decode_Error.Missing_Field
	}
	switch encoding {
	case .Json:
		sigs, msg, terr := decode_json_transaction_content(tx_v, out.version, allocator)
		if terr != nil {
			transaction_info_destroy(&out, allocator)
			return {}, terr
		}
		out.signatures = sigs
		out.message = msg
	case .Base64:
		bytes, terr := decode_base64_transaction_content(tx_v, allocator)
		if terr != nil {
			transaction_info_destroy(&out, allocator)
			return {}, terr
		}
		out.transaction_bytes = bytes
	}
	return out, nil
}

// decode_result_transaction decodes a getTransaction result according to the
// requested encoding. A JSON null result returns an unset Maybe.
@(require_results)
decode_result_transaction :: proc(
	raw: string,
	encoding: Transaction_Encoding,
	allocator := context.allocator,
) -> (Maybe(Transaction_Info), Error) {
	doc: Json_Doc
	root, perr := parse_result_json(raw, allocator, &doc)
	if perr != nil {
		return nil, perr
	}
	defer destroy_json_doc(&doc)
	if json_is_null(root) {
		return nil, nil
	}
	info, ierr := decode_transaction_info_value(root, encoding, allocator)
	if ierr != nil {
		return nil, ierr
	}
	return info, nil
}

// decode_result_transaction_json is the JSON-encoding convenience decoder.
@(require_results)
decode_result_transaction_json :: proc(raw: string, allocator := context.allocator) -> (Maybe(Transaction_Info), Error) {
	return decode_result_transaction(raw, .Json, allocator)
}

// decode_result_transaction_base64 is the base64-encoding convenience decoder.
@(require_results)
decode_result_transaction_base64 :: proc(raw: string, allocator := context.allocator) -> (Maybe(Transaction_Info), Error) {
	return decode_result_transaction(raw, .Base64, allocator)
}

// decode_result_recent_prioritization_fees decodes a
// getRecentPrioritizationFees result.
@(require_results)
decode_result_recent_prioritization_fees :: proc(
	raw: string,
	allocator := context.allocator,
) -> ([]Prioritization_Fee, Error) {
	doc: Json_Doc
	root, perr := parse_result_json(raw, allocator, &doc)
	if perr != nil {
		return nil, perr
	}
	defer destroy_json_doc(&doc)
	arr, ok := json_as_array(root)
	if !ok {
		return nil, Decode_Error.Wrong_Type
	}
	n := json_array_len(arr)
	if n == 0 {
		return nil, nil
	}
	out, aerr := make([]Prioritization_Fee, n, allocator)
	if aerr != nil {
		return nil, Decode_Error.Allocation_Failed
	}
	it := json_array_iter(arr)
	for i in 0 ..< n {
		elem, elem_ok := json_array_next(&it)
		if !elem_ok {
			delete(out, allocator)
			return nil, Decode_Error.Wrong_Type
		}
		obj, obj_ok := json_as_object(elem)
		if !obj_ok {
			delete(out, allocator)
			return nil, Decode_Error.Wrong_Type
		}
		slot, serr := decode_required_u64(obj, "slot")
		if serr != nil {
			delete(out, allocator)
			return nil, serr
		}
		fee, ferr := decode_required_u64(obj, "prioritizationFee")
		if ferr != nil {
			delete(out, allocator)
			return nil, ferr
		}
		out[i] = Prioritization_Fee{slot = slot, prioritization_fee = fee}
	}
	return out, nil
}
