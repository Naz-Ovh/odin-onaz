package mirror

import "core:strings"
import core "onaz:chain/hedera/core"

// Query_Param is one borrowed query name/value pair for
// build_url_path. Values are emitted verbatim (mirror operators
// like "gte:..." contain ':' and '.'); characters that would
// change the URL structure are rejected instead of encoded.
Query_Param :: struct {
	name:  string,
	value: string,
}

@(private, require_results)
bad_query_byte :: proc(c: u8) -> bool {
	return c <= 0x20 || c == '&' || c == '#' || c == '?' || c == '+'
}

// account_ref_validate checks a borrowed id-or-alias-or-evm
// reference for use in a path or query value: non-empty, ASCII
// letters/digits plus '.', '-' and '_', so it can never break out
// of its URL slot.
@(require_results)
account_ref_validate :: proc(ref: string) -> Error {
	if len(ref) == 0 {
		return Decode_Error.Invalid_Account_Ref
	}
	for i in 0 ..< len(ref) {
		c := ref[i]
		ok_char := (c >= '0' && c <= '9') || (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || c == '.' || c == '-' || c == '_'
		if !ok_char {
			return Decode_Error.Invalid_Account_Ref
		}
	}
	return nil
}

// build_url_path joins path (must start with '/', no query) with
// params as "path?name=value&...". The result is caller-owned.
@(require_results)
build_url_path :: proc(path: string, params: []Query_Param, allocator := context.allocator) -> (string, Error) {
	if len(path) == 0 || path[0] != '/' {
		return "", Decode_Error.Invalid_Query
	}
	for i in 0 ..< len(path) {
		if bad_query_byte(path[i]) || path[i] == '=' {
			return "", Decode_Error.Invalid_Query
		}
	}
	for p in params {
		if len(p.name) == 0 {
			return "", Decode_Error.Invalid_Query
		}
		for i in 0 ..< len(p.name) {
			if bad_query_byte(p.name[i]) || p.name[i] == '=' {
				return "", Decode_Error.Invalid_Query
			}
		}
		for i in 0 ..< len(p.value) {
			if bad_query_byte(p.value[i]) {
				return "", Decode_Error.Invalid_Query
			}
		}
	}
	b := strings.builder_make(allocator)
	defer strings.builder_destroy(&b)
	strings.write_string(&b, path)
	if len(params) > 0 {
		strings.write_byte(&b, '?')
		for i in 0 ..< len(params) {
			if i > 0 {
				strings.write_byte(&b, '&')
			}
			strings.write_string(&b, params[i].name)
			strings.write_byte(&b, '=')
			strings.write_string(&b, params[i].value)
		}
	}
	cloned, cerr := strings.clone(strings.to_string(b), allocator)
	if cerr != nil {
		return "", Decode_Error.Allocation_Failed
	}
	return cloned, nil
}

@(private, require_results)
finish_builder :: proc(b: ^strings.Builder, allocator := context.allocator) -> (string, Error) {
	cloned, cerr := strings.clone(strings.to_string(b^), allocator)
	if cerr != nil {
		return "", Decode_Error.Allocation_Failed
	}
	return cloned, nil
}

// account_info_path builds "/api/v1/accounts/{ref}".
@(require_results)
account_info_path :: proc(account_ref: string, allocator := context.allocator) -> (string, Error) {
	if err := account_ref_validate(account_ref); err != nil {
		return "", err
	}
	b := strings.builder_make(allocator)
	defer strings.builder_destroy(&b)
	strings.write_string(&b, "/api/v1/accounts/")
	strings.write_string(&b, account_ref)
	return finish_builder(&b, allocator)
}

// balances_path builds "/api/v1/balances?account.id={ref}".
@(require_results)
balances_path :: proc(account_ref: string, allocator := context.allocator) -> (string, Error) {
	if err := account_ref_validate(account_ref); err != nil {
		return "", err
	}
	params := []Query_Param{{name = "account.id", value = account_ref}}
	return build_url_path("/api/v1/balances", params, allocator)
}

// token_balances_path builds "/api/v1/accounts/{ref}/tokens" with
// optional limit (0 omits; 1..100 valid) and order params.
@(require_results)
token_balances_path :: proc(account_ref: string, limit: int, order: Order, allocator := context.allocator) -> (string, Error) {
	if err := account_ref_validate(account_ref); err != nil {
		return "", err
	}
	if limit < 0 || limit > 100 {
		return "", Decode_Error.Invalid_Query
	}
	b := strings.builder_make(allocator)
	defer strings.builder_destroy(&b)
	strings.write_string(&b, "/api/v1/accounts/")
	strings.write_string(&b, account_ref)
	strings.write_string(&b, "/tokens")
	first := true
	if limit > 0 {
		strings.write_byte(&b, '?')
		strings.write_string(&b, "limit=")
		write_i64_builder(&b, i64(limit))
		first = false
	}
	if ov := order_query_value(order); len(ov) > 0 {
		strings.write_byte(&b, '?' if first else '&')
		strings.write_string(&b, "order=")
		strings.write_string(&b, ov)
	}
	return finish_builder(&b, allocator)
}

@(private, require_results)
validate_timestamp_pair :: proc(filter: Transaction_Filter) -> Error {
	from_ts, has_from := filter.timestamp_from.?
	to_ts, has_to := filter.timestamp_to.?
	if has_from {
		if err := core.timestamp_validate(from_ts); err != .None {
			return map_core_error(err)
		}
	}
	if has_to {
		if err := core.timestamp_validate(to_ts); err != .None {
			return map_core_error(err)
		}
	}
	if has_from && has_to {
		if from_ts.seconds > to_ts.seconds || (from_ts.seconds == to_ts.seconds && from_ts.nanos > to_ts.nanos) {
			return Decode_Error.Invalid_Query
		}
	}
	return nil
}

@(private)
append_param :: proc(b: ^strings.Builder, first: ^bool, name, value: string) {
	strings.write_byte(b, '?' if first^ else '&')
	first^ = false
	strings.write_string(b, name)
	strings.write_byte(b, '=')
	strings.write_string(b, value)
}

// transactions_path builds the GET /transactions path for filter,
// in the fixed parameter order account.id, transactiontype, type,
// result, timestamp=gte:... then timestamp=lte:..., limit, order.
// The result is caller-owned.
@(require_results)
transactions_path :: proc(filter: Transaction_Filter, allocator := context.allocator) -> (string, Error) {
	if err := validate_timestamp_pair(filter); err != nil {
		return "", err
	}
	if filter.limit < 0 || filter.limit > 100 {
		return "", Decode_Error.Invalid_Query
	}
	if len(filter.account) > 0 {
		if err := account_ref_validate(filter.account); err != nil {
			return "", err
		}
	}
	if len(filter.transaction_type) > 0 {
		for i in 0 ..< len(filter.transaction_type) {
			c := filter.transaction_type[i]
			ok_char := (c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') || c == '_'
			if !ok_char {
				return "", Decode_Error.Invalid_Query
			}
		}
	}
	b := strings.builder_make(allocator)
	defer strings.builder_destroy(&b)
	strings.write_string(&b, "/api/v1/transactions")
	first := true
	if len(filter.account) > 0 {
		append_param(&b, &first, "account.id", filter.account)
	}
	if len(filter.transaction_type) > 0 {
		append_param(&b, &first, "transactiontype", filter.transaction_type)
	}
	switch filter.balance_type {
	case .Any:
	case .Credit:
		append_param(&b, &first, "type", "credit")
	case .Debit:
		append_param(&b, &first, "type", "debit")
	}
	switch filter.result {
	case .Any:
	case .Success:
		append_param(&b, &first, "result", "success")
	case .Fail:
		append_param(&b, &first, "result", "fail")
	}
	if from_ts, has_from := filter.timestamp_from.?; has_from {
		value, ferr := timestamp_format(from_ts, allocator)
		if ferr != nil {
			return "", ferr
		}
		defer delete(value, allocator)
		append_param(&b, &first, "timestamp", "gte:")
		strings.write_string(&b, value)
	}
	if to_ts, has_to := filter.timestamp_to.?; has_to {
		value, ferr := timestamp_format(to_ts, allocator)
		if ferr != nil {
			return "", ferr
		}
		defer delete(value, allocator)
		append_param(&b, &first, "timestamp", "lte:")
		strings.write_string(&b, value)
	}
	if filter.limit > 0 {
		append_param(&b, &first, "limit", "")
		write_i64_builder(&b, i64(filter.limit))
	}
	if ov := order_query_value(filter.order); len(ov) > 0 {
		append_param(&b, &first, "order", ov)
	}
	return finish_builder(&b, allocator)
}

// transaction_by_id_path builds "/api/v1/transactions/{tx_id}".
@(require_results)
transaction_by_id_path :: proc(tid: core.Transaction_Id, allocator := context.allocator) -> (string, Error) {
	formatted, ferr := transaction_id_format(tid, allocator)
	if ferr != nil {
		return "", ferr
	}
	defer delete(formatted, allocator)
	b := strings.builder_make(allocator)
	defer strings.builder_destroy(&b)
	strings.write_string(&b, "/api/v1/transactions/")
	strings.write_string(&b, formatted)
	return finish_builder(&b, allocator)
}
