package eip5792

import "base:runtime"
import "core:strings"
import njson "onaz:encoding/njson"
import rpc "onaz:chain/evm/rpc"
import types "onaz:chain/evm/types"

WALLET_GET_CALLS_STATUS_METHOD :: "wallet_getCallsStatus"
WALLET_SHOW_CALLS_STATUS_METHOD :: "wallet_showCallsStatus"

CALLS_STATUS_MAX_ID_BYTES :: 4096
CALLS_STATUS_MAX_RESULT_BYTES :: 256 * 1024
CALLS_STATUS_MAX_JSON_DEPTH :: 32
CALLS_STATUS_MAX_RECEIPTS :: 256
CALLS_STATUS_MAX_LOGS :: 2048
CALLS_STATUS_MAX_TOPICS :: 256

Calls_Status_Code :: enum u32 {
	Pending        = 100,
	Confirmed      = 200,
	Failed         = 400,
	Reverted       = 500,
	Partial_Revert = 600,
}

// Call_Log is one receipt log with owned data/topics.
Call_Log :: struct {
	address: types.Address,
	topics:  []types.Hash,
	data:    []u8,
}

// Call_Receipt is one receipt in a calls status result. logs is owned.
Call_Receipt :: struct {
	logs:             []Call_Log,
	status:           u64,
	block_hash:       types.Hash,
	block_number:     u64,
	gas_used:         u64,
	transaction_hash: types.Hash,
}

// Calls_Status_Result is one decoded wallet_getCallsStatus result. id, receipts
// and optional capabilities are allocator-owned; release with
// calls_status_result_destroy. atomic is the wallet-reported property, distinct
// from the request's atomicRequired flag.
Calls_Status_Result :: struct {
	version:      string,
	id:           string,
	chain_id:     u64,
	status:       Calls_Status_Code,
	atomic:       bool,
	receipts:     []Call_Receipt,
	has_receipts: bool,
	capabilities: Maybe([]u8),
}
@(private, require_results)
calls_status_id_params_json :: proc(
	id: string,
	allocator: runtime.Allocator,
) -> (string, Error) {
	if len(id) == 0 || len(id) > CALLS_STATUS_MAX_ID_BYTES { return "", .Invalid_Id }
	n, lerr := calls_json_escaped_len(id)
	if lerr != .None { return "", lerr }
	total := n + 4
	out, aerr := make([]u8, total, allocator)
	if aerr != nil { return "", .Alloc_Failed }
	w := Calls_Writer{out = out}
	calls_put_byte(&w, '[')
	calls_put_quoted(&w, id)
	calls_put_byte(&w, ']')
	if w.pos != total {
		delete(out, allocator)
		return "", .Invalid_Request
	}
	return string(out), .None
}

// wallet_get_calls_status_params_json encodes wallet_getCallsStatus params as
// `["<escaped id>"]`. The returned string is owned and released with delete.
@(require_results)
wallet_get_calls_status_params_json :: proc(
	id: string,
	allocator := context.allocator,
) -> (string, Error) {
	return calls_status_id_params_json(id, allocator)
}

// wallet_show_calls_status_params_json encodes wallet_showCallsStatus params as
// `["<escaped id>"]`. The returned string is owned and released with delete.
@(require_results)
wallet_show_calls_status_params_json :: proc(
	id: string,
	allocator := context.allocator,
) -> (string, Error) {
	return calls_status_id_params_json(id, allocator)
}
@(private, require_results)
calls_status_read_string :: proc(
	c: ^njson.Cursor,
	scratch: ^[dynamic]u8,
) -> (string, Error) {
	kind, kerr := njson.cursor_peek_kind(c)
	if kerr.code != .None { return "", calls_njson_error(kerr) }
	if kind != .String { return "", .Wrong_Type }
	s, _, serr := njson.cursor_read_string(c, scratch)
	if serr.code != .None { return "", calls_njson_error(serr) }
	return s, .None
}
@(private, require_results)
calls_status_read_quantity :: proc(
	c: ^njson.Cursor,
	scratch: ^[dynamic]u8,
) -> (u64, Error) {
	s, serr := calls_status_read_string(c, scratch)
	if serr != .None { return 0, serr }
	v, qerr := rpc.parse_quantity_u64(s)
	if qerr != nil { return 0, calls_map_rpc_error(qerr) }
	return v, .None
}
@(private, require_results)
calls_status_read_address :: proc(
	c: ^njson.Cursor,
	scratch: ^[dynamic]u8,
) -> (types.Address, Error) {
	s, serr := calls_status_read_string(c, scratch)
	if serr != .None {
		return {}, serr
	}
	addr, aerr := rpc.parse_data_address(s)
	if aerr != nil {
		return {}, calls_map_rpc_error(aerr)
	}
	return addr, .None
}
@(private, require_results)
calls_status_read_hash :: proc(
	c: ^njson.Cursor,
	scratch: ^[dynamic]u8,
) -> (types.Hash, Error) {
	s, serr := calls_status_read_string(c, scratch)
	if serr != .None {
		return {}, serr
	}
	h, herr := rpc.parse_data_hash(s)
	if herr != nil {
		return {}, calls_map_rpc_error(herr)
	}
	return h, .None
}
@(private, require_results)
calls_status_read_bool :: proc(c: ^njson.Cursor) -> (bool, Error) {
	kind, kerr := njson.cursor_peek_kind(c)
	if kerr.code != .None { return false, calls_njson_error(kerr) }
	if kind != .Bool { return false, .Wrong_Type }
	v, berr := njson.cursor_read_bool(c)
	if berr.code != .None { return false, calls_njson_error(berr) }
	return v, .None
}
@(private, require_results)
calls_status_read_dynamic_bytes :: proc(
	c: ^njson.Cursor,
	scratch: ^[dynamic]u8,
	allocator: runtime.Allocator,
) -> ([]u8, Error) {
	kind, kerr := njson.cursor_peek_kind(c)
	if kerr.code != .None { return nil, calls_njson_error(kerr) }
	if kind != .String { return nil, .Wrong_Type }
	s, _, serr := njson.cursor_read_string(c, scratch)
	if serr.code != .None { return nil, calls_njson_error(serr) }
	data, derr := rpc.parse_data_bytes(s, allocator)
	if derr != nil { return nil, calls_map_rpc_error(derr) }
	return data, .None
}
@(private)
call_log_destroy :: proc(log: ^Call_Log, allocator: runtime.Allocator) {
	if log == nil { return }
	if len(log.topics) > 0 { delete(log.topics, allocator) }
	if len(log.data) > 0 { delete(log.data, allocator) }
	log^ = {}
}
@(private)
call_receipt_destroy :: proc(receipt: ^Call_Receipt, allocator: runtime.Allocator) {
	if receipt == nil { return }
	for i in 0 ..< len(receipt.logs) {
		call_log_destroy(&receipt.logs[i], allocator)
	}
	if len(receipt.logs) > 0 { delete(receipt.logs, allocator) }
	receipt^ = {}
}

// calls_status_result_destroy releases id, receipts, logs and optional
// capabilities raw JSON, then zeroes result. Safe on nil and repeat calls.
calls_status_result_destroy :: proc(
	result: ^Calls_Status_Result,
	allocator := context.allocator,
) {
	if result == nil { return }
	if len(result.id) > 0 { delete(result.id, allocator) }
	for i in 0 ..< len(result.receipts) {
		call_receipt_destroy(&result.receipts[i], allocator)
	}
	if len(result.receipts) > 0 { delete(result.receipts, allocator) }
	if caps, has := result.capabilities.?; has && len(caps) > 0 { delete(caps, allocator) }
	result^ = {}
}
@(private, require_results)
calls_status_parse_topics :: proc(
	c: ^njson.Cursor,
	scratch: ^[dynamic]u8,
	allocator: runtime.Allocator,
) -> ([]types.Hash, Error) {
	kind, kerr := njson.cursor_peek_kind(c)
	if kerr.code != .None { return nil, calls_njson_error(kerr) }
	if kind != .Array { return nil, .Wrong_Type }
	if err := njson.cursor_enter_array(c); err.code != .None { return nil, calls_njson_error(err) }
	items := [dynamic]types.Hash{}
	items.allocator = allocator
	defer delete(items)
	first := true
	count := 0
	for {
		has_more, eerr := njson.cursor_next_elem(c, &first)
		if eerr.code != .None { return nil, calls_njson_error(eerr) }
		if !has_more { break }
		if count >= CALLS_STATUS_MAX_TOPICS { return nil, .Invalid_Size }
		h, herr := calls_status_read_hash(c, scratch)
		if herr != .None { return nil, herr }
		if _, aerr := append(&items, h); aerr != nil { return nil, .Alloc_Failed }
		count += 1
	}
	if len(items) == 0 { return nil, .None }
	out, oerr := make([]types.Hash, len(items), allocator)
	if oerr != nil { return nil, .Alloc_Failed }
	copy(out, items[:])
	return out, .None
}
@(private, require_results)
calls_status_parse_log :: proc(
	c: ^njson.Cursor,
	allocator: runtime.Allocator,
) -> (Call_Log, Error) {
	kind, kerr := njson.cursor_peek_kind(c)
	if kerr.code != .None {
		return {}, calls_njson_error(kerr)
	}
	if kind != .Object {
		return {}, .Wrong_Type
	}
	if err := njson.cursor_enter_object(c); err.code != .None {
		return {}, calls_njson_error(err)
	}
	scratch := [dynamic]u8{}
	scratch.allocator = allocator
	defer delete(scratch)
	log: Call_Log
	keep := false
	defer if !keep {
		call_log_destroy(&log, allocator)
	}
	seen := u8(0)
	first := true
	for {
		key, has_more, ferr := njson.cursor_next_field(c, &first, &scratch)
		if ferr.code != .None {
			return {}, calls_njson_error(ferr)
		}
		if !has_more { break }
		switch key {
		case "address":
			addr, aerr := calls_status_read_address(c, &scratch)
			if aerr != .None {
				return {}, aerr
			}
			log.address = addr
			seen = seen | 1
		case "data":
			data, derr := calls_status_read_dynamic_bytes(c, &scratch, allocator)
			if derr != .None {
				return {}, derr
			}
			log.data = data
			seen = seen | 2
		case "topics":
			topics, terr := calls_status_parse_topics(c, &scratch, allocator)
			if terr != .None {
				return {}, terr
			}
			log.topics = topics
			seen = seen | 4
		case:
			if serr := njson.cursor_skip(c); serr.code != .None {
				return {}, calls_njson_error(serr)
			}
		}
	}
	if seen != 7 {
		return {}, .Missing_Field
	}
	keep = true
	return log, .None
}
@(private)
calls_status_clear_logs :: proc(logs: []Call_Log, allocator: runtime.Allocator) {
	for i in 0 ..< len(logs) {
		call_log_destroy(&logs[i], allocator)
	}
}
@(private, require_results)
calls_status_parse_logs :: proc(
	c: ^njson.Cursor,
	allocator: runtime.Allocator,
) -> ([]Call_Log, Error) {
	kind, kerr := njson.cursor_peek_kind(c)
	if kerr.code != .None { return nil, calls_njson_error(kerr) }
	if kind != .Array { return nil, .Wrong_Type }
	if err := njson.cursor_enter_array(c); err.code != .None { return nil, calls_njson_error(err) }
	items := [dynamic]Call_Log{}
	items.allocator = allocator
	keep := false
	defer if !keep {
		calls_status_clear_logs(items[:], allocator)
		delete(items)
	}
	first := true
	count := 0
	for {
		has_more, eerr := njson.cursor_next_elem(c, &first)
		if eerr.code != .None { return nil, calls_njson_error(eerr) }
		if !has_more { break }
		if count >= CALLS_STATUS_MAX_LOGS { return nil, .Invalid_Size }
		log, lerr := calls_status_parse_log(c, allocator)
		if lerr != .None { return nil, lerr }
		if _, aerr := append(&items, log); aerr != nil {
			call_log_destroy(&log, allocator)
			return nil, .Alloc_Failed
		}
		count += 1
	}
	if len(items) == 0 {
		keep = true
		return nil, .None
	}
	out, oerr := make([]Call_Log, len(items), allocator)
	if oerr != nil { return nil, .Alloc_Failed }
	copy(out, items[:])
	// Ownership moved into out; only release dynamic backing.
	delete(items)
	keep = true
	return out, .None
}

@(private, require_results)
calls_status_parse_receipt :: proc(
	c: ^njson.Cursor,
	allocator: runtime.Allocator,
) -> (Call_Receipt, Error) {
	kind, kerr := njson.cursor_peek_kind(c)
	if kerr.code != .None {
		return {}, calls_njson_error(kerr)
	}
	if kind != .Object {
		return {}, .Wrong_Type
	}
	if err := njson.cursor_enter_object(c); err.code != .None {
		return {}, calls_njson_error(err)
	}
	scratch := [dynamic]u8{}
	scratch.allocator = allocator
	defer delete(scratch)
	receipt: Call_Receipt
	keep := false
	defer if !keep {
		call_receipt_destroy(&receipt, allocator)
	}
	seen := u8(0)
	first := true
	for {
		key, has_more, ferr := njson.cursor_next_field(c, &first, &scratch)
		if ferr.code != .None {
			return {}, calls_njson_error(ferr)
		}
		if !has_more { break }
		switch key {
		case "logs":
			logs, lerr := calls_status_parse_logs(c, allocator)
			if lerr != .None {
				return {}, lerr
			}
			receipt.logs = logs
			seen = seen | 1
		case "status":
			v, verr := calls_status_read_quantity(c, &scratch)
			if verr != .None {
				return {}, verr
			}
			if v > 1 {
				return {}, .Invalid_Quantity
			}
			receipt.status = v
			seen = seen | 2
		case "blockHash":
			h, herr := calls_status_read_hash(c, &scratch)
			if herr != .None {
				return {}, herr
			}
			receipt.block_hash = h
			seen = seen | 4
		case "blockNumber":
			v, verr := calls_status_read_quantity(c, &scratch)
			if verr != .None {
				return {}, verr
			}
			receipt.block_number = v
			seen = seen | 8
		case "gasUsed":
			v, verr := calls_status_read_quantity(c, &scratch)
			if verr != .None {
				return {}, verr
			}
			receipt.gas_used = v
			seen = seen | 16
		case "transactionHash":
			h, herr := calls_status_read_hash(c, &scratch)
			if herr != .None {
				return {}, herr
			}
			receipt.transaction_hash = h
			seen = seen | 32
		case:
			if serr := njson.cursor_skip(c); serr.code != .None {
				return {}, calls_njson_error(serr)
			}
		}
	}
	if seen != 63 {
		return {}, .Missing_Field
	}
	keep = true
	return receipt, .None
}

@(private)
calls_status_clear_receipts :: proc(
	receipts: []Call_Receipt,
	allocator: runtime.Allocator,
) {
	for i in 0 ..< len(receipts) {
		call_receipt_destroy(&receipts[i], allocator)
	}
}

@(private, require_results)
calls_status_parse_receipts :: proc(
	c: ^njson.Cursor,
	allocator: runtime.Allocator,
) -> ([]Call_Receipt, Error) {
	kind, kerr := njson.cursor_peek_kind(c)
	if kerr.code != .None { return nil, calls_njson_error(kerr) }
	if kind != .Array { return nil, .Wrong_Type }
	if err := njson.cursor_enter_array(c); err.code != .None { return nil, calls_njson_error(err) }
	items := [dynamic]Call_Receipt{}
	items.allocator = allocator
	keep := false
	defer if !keep {
		calls_status_clear_receipts(items[:], allocator)
		delete(items)
	}
	first := true
	count := 0
	for {
		has_more, eerr := njson.cursor_next_elem(c, &first)
		if eerr.code != .None { return nil, calls_njson_error(eerr) }
		if !has_more { break }
		if count >= CALLS_STATUS_MAX_RECEIPTS { return nil, .Invalid_Size }
		receipt, rerr := calls_status_parse_receipt(c, allocator)
		if rerr != .None { return nil, rerr }
		if _, aerr := append(&items, receipt); aerr != nil {
			call_receipt_destroy(&receipt, allocator)
			return nil, .Alloc_Failed
		}
		count += 1
	}
	if len(items) == 0 {
		keep = true
		return nil, .None
	}
	out, oerr := make([]Call_Receipt, len(items), allocator)
	if oerr != nil { return nil, .Alloc_Failed }
	copy(out, items[:])
	delete(items)
	keep = true
	return out, .None
}

@(private, require_results)
calls_status_parse_code :: proc(c: ^njson.Cursor) -> (Calls_Status_Code, Error) {
	kind, kerr := njson.cursor_peek_kind(c)
	if kerr.code != .None { return .Pending, calls_njson_error(kerr) }
	if kind != .Float { return .Pending, .Wrong_Type }
	v, uerr := njson.cursor_read_u64(c)
	if uerr.code != .None { return .Pending, .Invalid_Status }
	switch v {
	case 100:
		return .Pending, .None
	case 200:
		return .Confirmed, .None
	case 400:
		return .Failed, .None
	case 500:
		return .Reverted, .None
	case 600:
		return .Partial_Revert, .None
	}
	return .Pending, .Invalid_Status
}

@(private, require_results)
calls_status_take_raw_object :: proc(
	c: ^njson.Cursor,
	allocator: runtime.Allocator,
) -> ([]u8, Error) {
	kind, kerr := njson.cursor_peek_kind(c)
	if kerr.code != .None { return nil, calls_njson_error(kerr) }
	if kind != .Object { return nil, .Wrong_Type }
	raw, rerr := njson.cursor_read_raw(c)
	if rerr.code != .None { return nil, calls_njson_error(rerr) }
	out, aerr := make([]u8, len(raw), allocator)
	if aerr != nil { return nil, .Alloc_Failed }
	copy(out, raw)
	return out, .None
}

@(private, require_results)
calls_status_apply_field :: proc(
	c: ^njson.Cursor,
	scratch: ^[dynamic]u8,
	allocator: runtime.Allocator,
	key: string,
	result: ^Calls_Status_Result,
	seen: ^u8,
) -> Error {
	switch key {
	case "version":
		s, serr := calls_status_read_string(c, scratch)
		if serr != .None { return serr }
		if s != EIP5792_VERSION { return .Unsupported_Version }
		result.version = EIP5792_VERSION
		seen^ |= 1
	case "id":
		s, serr := calls_status_read_string(c, scratch)
		if serr != .None { return serr }
		if len(s) == 0 || len(s) > CALLS_STATUS_MAX_ID_BYTES { return .Invalid_Id }
		owned, oerr := strings.clone(s, allocator)
		if oerr != nil { return .Alloc_Failed }
		result.id = owned
		seen^ |= 2
	case "chainId":
		v, verr := calls_status_read_quantity(c, scratch)
		if verr != .None { return verr }
		if v == 0 { return .Invalid_Quantity }
		result.chain_id = v
		seen^ |= 4
	case "status":
		code, cerr := calls_status_parse_code(c)
		if cerr != .None { return cerr }
		result.status = code
		seen^ |= 8
	case "atomic":
		v, aerr := calls_status_read_bool(c)
		if aerr != .None { return aerr }
		result.atomic = v
		seen^ |= 16
	case "receipts":
		receipts, rerr := calls_status_parse_receipts(c, allocator)
		if rerr != .None { return rerr }
		result.receipts = receipts
		result.has_receipts = true
		seen^ |= 32
	case "capabilities":
		caps, cerr := calls_status_take_raw_object(c, allocator)
		if cerr != .None { return cerr }
		result.capabilities = caps
		seen^ |= 64
	case:
		if serr := njson.cursor_skip(c); serr.code != .None { return calls_njson_error(serr) }
	}
	return .None
}

// wallet_get_calls_status_result strictly decodes a wallet_getCallsStatus
// result. Release with calls_status_result_destroy.
@(require_results)
wallet_get_calls_status_result :: proc(
	raw: string,
	allocator := context.allocator,
) -> (Calls_Status_Result, Error) {
	if len(raw) == 0 || len(raw) > CALLS_STATUS_MAX_RESULT_BYTES {
		return {}, .Invalid_Size
	}
	if err := calls_validate_json_strict(raw, CALLS_STATUS_MAX_JSON_DEPTH, allocator); err != .None {
		return {}, err
	}
	c := njson.cursor_init_string(raw, u32(CALLS_STATUS_MAX_JSON_DEPTH))
	kind, kerr := njson.cursor_peek_kind(&c)
	if kerr.code != .None {
		return {}, calls_njson_error(kerr)
	}
	if kind != .Object {
		return {}, .Wrong_Type
	}
	if err := njson.cursor_enter_object(&c); err.code != .None {
		return {}, calls_njson_error(err)
	}
	scratch := [dynamic]u8{}
	scratch.allocator = allocator
	defer delete(scratch)
	result: Calls_Status_Result
	keep := false
	defer if !keep {
		calls_status_result_destroy(&result, allocator)
	}
	seen := u8(0)
	first := true
	for {
		key, has_more, ferr := njson.cursor_next_field(&c, &first, &scratch)
		if ferr.code != .None {
			return {}, calls_njson_error(ferr)
		}
		if !has_more { break }
		if err := calls_status_apply_field(
			&c, &scratch, allocator, key, &result, &seen,
		); err != .None {
			return {}, err
		}
	}
	if terr := njson.cursor_finish_trailing(&c); terr.code != .None {
		return {}, calls_njson_error(terr)
	}
	required := u8(1 | 2 | 4 | 8 | 16)
	if seen & required != required {
		return {}, .Missing_Field
	}
	if err := calls_status_check_invariants(result); err != .None {
		return {}, err
	}
	keep = true
	return result, .None
}

@(private, require_results)
calls_status_check_invariants :: proc(result: Calls_Status_Result) -> Error {
	switch result.status {
	case .Confirmed, .Reverted, .Partial_Revert:
		if !result.has_receipts { return .Missing_Field }
		if len(result.receipts) == 0 { return .Invalid_Status }
	case .Pending, .Failed:
	}
	return .None
}

// wallet_get_calls_status_verify checks a decoded result against the exact
// request context: id, chain, atomicRequired invariant and terminal receipts.
@(require_results)
wallet_get_calls_status_verify :: proc(
	result: Calls_Status_Result,
	expected_id: string,
	expected_chain_id: u64,
	expected_atomic_required: bool,
) -> Error {
	if len(expected_id) == 0 || len(expected_id) > CALLS_STATUS_MAX_ID_BYTES { return .Invalid_Id }
	if expected_chain_id == 0 { return .Invalid_Request }
	if result.id != expected_id { return .Unknown_Bundle_Id }
	if result.chain_id != expected_chain_id { return .Invalid_Status }
	if expected_atomic_required && !result.atomic { return .Invalid_Status }
	return calls_status_check_invariants(result)
}
