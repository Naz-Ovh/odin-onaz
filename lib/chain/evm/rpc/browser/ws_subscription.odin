package evm_rpc_browser

import "base:runtime"
import json "core:encoding/json"
import "core:strings"
import njson "onaz:encoding/njson"
import rpc "onaz:chain/evm/rpc"
import types "onaz:chain/evm/types"
import "onaz:net/jsonrpc"

// WebSocket subscription notifications are compiled into js_wasm32 modules
// only when EVM_WS_SUBSCRIPTIONS is enabled. The pure parsing/decoding
// helpers below stay available on native targets for offline tests.
WS_SUBSCRIPTIONS_ENABLED :: #config(EVM_WS_SUBSCRIPTIONS, false)

// DEFAULT_WS_NOTIFICATION_BYTES bounds one raw eth_subscription frame when no
// explicit max_notification_bytes is configured.
DEFAULT_WS_NOTIFICATION_BYTES :: rpc.DEFAULT_MAX_RESPONSE_BYTES

// WS_NOTIFICATION_MAX_DEPTH limits JSON nesting during notification scans.
WS_NOTIFICATION_MAX_DEPTH :: 64

when !WS_SUBSCRIPTIONS_ENABLED && ODIN_OS == .JS {
	// Keeps imports type-checked without emitting helper code or state.
	@(private)
	WS_Subscription_Disabled_Marker :: struct {
		allocator: runtime.Allocator,
		value:     json.Object,
		builder:   strings.Builder,
		cursor:    njson.Cursor,
		err:       rpc.Error,
		address:   types.Address,
		span:      jsonrpc.Json_Span,
	}
}

when WS_SUBSCRIPTIONS_ENABLED || ODIN_OS != .JS {

// Ws_Notification is a borrowed callback view of one eth_subscription
// notification or parse failure. subscription_id and result are owned by the
// adapter and valid only for the callback. On failure both are empty and err
// is set. Clone or copy anything kept after the callback returns.
Ws_Notification :: struct {
	subscription_id: string,
	result:          string,
	err:             rpc.Error,
}

// Ws_Notification_Proc receives one synchronous subscription notification or
// failure report. Do not retain borrowed fields or the adapter state.
Ws_Notification_Proc :: proc(user: rawptr, notification: Ws_Notification)

// ws_subscription_json_within_depth validates complete JSON within the fixed
// nesting bound before any DOM allocation or envelope scan.
@(private, require_results)
ws_subscription_json_within_depth :: proc(data: string) -> bool {
	c := njson.cursor_init_string(data, WS_NOTIFICATION_MAX_DEPTH)
	if err := njson.cursor_skip(&c); err.code != .None {
		return false
	}
	return njson.cursor_finish_trailing(&c).code == .None
}

// ws_subscription_parse_notification parses one bounded eth_subscription
// frame into owned subscription id and raw result JSON. It rejects oversized
// input with Response_Too_Large and malformed/depth-exceeded input with
// Decode_Error before returning any storage.
@(require_results)
ws_subscription_parse_notification :: proc(
	data: string,
	max_bytes: u64 = 0,
	allocator := context.allocator,
) -> (subscription_id: string, result_raw: string, err: rpc.Error) {
	limit := max_bytes
	if limit == 0 {
		limit = DEFAULT_WS_NOTIFICATION_BYTES
	}
	if u64(len(data)) > limit {
		return "", "", rpc.Transport_Error.Response_Too_Large
	}
	if len(data) == 0 || !ws_subscription_json_within_depth(data) {
		return "", "", rpc.Decode_Error.Invalid_Json
	}
	start := jsonrpc.skip_ws(data, 0)
	if start >= len(data) || data[start] != '{' {
		return "", "", rpc.Decode_Error.Invalid_Envelope
	}
	_, has_result := jsonrpc.find_field_span(data, start, "result")
	_, has_error := jsonrpc.find_field_span(data, start, "error")
	if has_result || has_error {
		return "", "", rpc.Decode_Error.Invalid_Envelope
	}
	return rpc.parse_subscription_notification(data, allocator)
}

// ws_subscription_method_is_eth matches a raw JSON string span against
// "eth_subscription" without allocating for the common unescaped case.
@(require_results)
ws_subscription_method_is_eth :: proc(raw_method: string, allocator: runtime.Allocator) -> bool {
	if raw_method == `"eth_subscription"` {
		return true
	}
	if len(raw_method) < 2 || raw_method[0] != '"' ||
		raw_method[len(raw_method) - 1] != '"' || strings.index_byte(raw_method, '\\') < 0 {
		return false
	}
	decoded, err := jsonrpc.decode_json_string_value(raw_method, allocator)
	if err != .None {
		return false
	}
	defer delete(decoded, allocator)
	return decoded == "eth_subscription"
}

@(private, require_results)
ws_subscription_parse_result_json :: proc(raw: string, allocator: runtime.Allocator) -> (json.Value, rpc.Error) {
	if len(raw) == 0 || !ws_subscription_json_within_depth(raw) {
		return nil, rpc.Decode_Error.Invalid_Json
	}
	value, err := json.parse_string(raw, json.DEFAULT_SPECIFICATION, true, allocator)
	if err != nil {
		return nil, rpc.Decode_Error.Invalid_Json
	}
	return value, nil
}

@(private, require_results)
ws_json_object :: proc(v: json.Value) -> (json.Object, bool) {
	switch val in v {
	case json.Object:
		return val, true
	case json.Null, json.Integer, json.Float, json.Boolean, json.String, json.Array:
		return nil, false
	}
	return nil, false
}

@(private, require_results)
ws_json_is_null :: proc(v: json.Value) -> bool {
	switch _ in v {
	case json.Null:
		return true
	case json.Integer, json.Float, json.Boolean, json.String, json.Array, json.Object:
		return false
	}
	return false
}

@(private, require_results)
ws_json_as_string :: proc(v: json.Value) -> (string, bool) {
	switch val in v {
	case json.String:
		return string(val), true
	case json.Null, json.Integer, json.Float, json.Boolean, json.Array, json.Object:
		return "", false
	}
	return "", false
}

@(private, require_results)
ws_json_as_array :: proc(v: json.Value) -> (json.Array, bool) {
	switch val in v {
	case json.Array:
		return val, true
	case json.Null, json.Integer, json.Float, json.Boolean, json.String, json.Object:
		return nil, false
	}
	return nil, false
}

@(private, require_results)
ws_u64_json :: proc(v: json.Value) -> (u64, rpc.Error) {
	switch val in v {
	case json.String:
		return rpc.parse_quantity_u64(string(val))
	case json.Integer:
		if i64(val) < 0 {
			return 0, rpc.Decode_Error.Invalid_Quantity
		}
		return u64(val), nil
	case json.Null, json.Float, json.Boolean, json.Array, json.Object:
		return 0, rpc.Decode_Error.Wrong_Type
	}
	return 0, rpc.Decode_Error.Wrong_Type
}

@(private, require_results)
ws_u256_json :: proc(v: json.Value) -> (types.U256, rpc.Error) {
	switch val in v {
	case json.String:
		return rpc.parse_quantity_u256(string(val))
	case json.Integer:
		if i64(val) < 0 {
			return {}, rpc.Decode_Error.Invalid_Quantity
		}
		return types.u256_from_u64(u64(val)), nil
	case json.Null, json.Float, json.Boolean, json.Array, json.Object:
		return {}, rpc.Decode_Error.Wrong_Type
	}
	return {}, rpc.Decode_Error.Wrong_Type
}

@(private, require_results)
ws_required_hash :: proc(obj: json.Object, key: string) -> (types.Hash, rpc.Error) {
	v, has := obj[key]
	if !has {
		return {}, rpc.Decode_Error.Missing_Field
	}
	s, ok := ws_json_as_string(v)
	if !ok {
		return {}, rpc.Decode_Error.Wrong_Type
	}
	return rpc.parse_data_hash(s)
}

@(private, require_results)
ws_required_address :: proc(obj: json.Object, key: string) -> (types.Address, rpc.Error) {
	v, has := obj[key]
	if !has {
		return {}, rpc.Decode_Error.Missing_Field
	}
	s, ok := ws_json_as_string(v)
	if !ok {
		return {}, rpc.Decode_Error.Wrong_Type
	}
	return rpc.parse_data_address(s)
}

@(private, require_results)
ws_required_u64 :: proc(obj: json.Object, key: string) -> (u64, rpc.Error) {
	v, has := obj[key]
	if !has {
		return 0, rpc.Decode_Error.Missing_Field
	}
	return ws_u64_json(v)
}

@(private, require_results)
ws_opt_u64 :: proc(obj: json.Object, key: string) -> (Maybe(u64), rpc.Error) {
	v, has := obj[key]
	if !has || ws_json_is_null(v) {
		return nil, nil
	}
	n, err := ws_u64_json(v)
	if err != nil {
		return nil, err
	}
	return n, nil
}

@(private, require_results)
ws_opt_u256 :: proc(obj: json.Object, key: string) -> (Maybe(types.U256), rpc.Error) {
	v, has := obj[key]
	if !has || ws_json_is_null(v) {
		return nil, nil
	}
	n, err := ws_u256_json(v)
	if err != nil {
		return nil, err
	}
	return n, nil
}

@(private, require_results)
ws_opt_hash :: proc(obj: json.Object, key: string) -> (Maybe(types.Hash), rpc.Error) {
	v, has := obj[key]
	if !has || ws_json_is_null(v) {
		return nil, nil
	}
	s, ok := ws_json_as_string(v)
	if !ok {
		return nil, rpc.Decode_Error.Wrong_Type
	}
	h, err := rpc.parse_data_hash(s)
	if err != nil {
		return nil, err
	}
	return h, nil
}

// ws_subscription_decode_new_heads decodes a newHeads notification result
// into rpc.Block_Header, matching the native subscription header fields.
@(require_results)
ws_subscription_decode_new_heads :: proc(
	result_raw: string,
	allocator := context.allocator,
) -> (rpc.Block_Header, rpc.Error) {
	root, perr := ws_subscription_parse_result_json(result_raw, allocator)
	if perr != nil {
		return {}, perr
	}
	defer json.destroy_value(root, allocator)
	obj, ok := ws_json_object(root)
	if !ok {
		return {}, rpc.Decode_Error.Wrong_Type
	}
	out: rpc.Block_Header
	err: rpc.Error
	out.parent_hash, err = ws_required_hash(obj, "parentHash")
	if err != nil {
		return {}, err
	}
	out.timestamp, err = ws_required_u64(obj, "timestamp")
	if err != nil {
		return {}, err
	}
	out.gas_limit, err = ws_required_u64(obj, "gasLimit")
	if err != nil {
		return {}, err
	}
	out.gas_used, err = ws_required_u64(obj, "gasUsed")
	if err != nil {
		return {}, err
	}
	out.miner, err = ws_required_address(obj, "miner")
	if err != nil {
		return {}, err
	}
	out.number, err = ws_opt_u64(obj, "number")
	if err != nil {
		return {}, err
	}
	out.hash, err = ws_opt_hash(obj, "hash")
	if err != nil {
		return {}, err
	}
	out.base_fee_per_gas, err = ws_opt_u256(obj, "baseFeePerGas")
	if err != nil {
		return {}, err
	}
	return out, nil
}

@(private, require_results)
ws_subscription_decode_log_value :: proc(result_raw: string, allocator: runtime.Allocator) -> (rpc.Log, rpc.Error) {
	if len(result_raw) == 0 || !ws_subscription_json_within_depth(result_raw) {
		return {}, rpc.Decode_Error.Invalid_Json
	}
	b := strings.builder_make(allocator)
	defer strings.builder_destroy(&b)
	strings.write_string(&b, `{"jsonrpc":"2.0","id":0,"result":[`)
	strings.write_string(&b, result_raw)
	strings.write_string(&b, `]}`)
	template := strings.to_string(b)
	entries := [1]rpc.Mock_Entry{{method = "eth_getLogs", response = template}}
	mock := rpc.Mock_Transport{entries = entries[:]}
	c := rpc.client_init(mock, allocator)
	defer rpc.client_destroy(&c)
	c.max_response_bytes = u64(len(template)) + 1
	logs, err := rpc.get_logs(&c, rpc.Log_Filter{}, allocator)
	if err != nil {
		return {}, err
	}
	if len(logs) != 1 {
		rpc.logs_destroy(&logs, allocator)
		return {}, rpc.Decode_Error.Wrong_Type
	}
	out := logs[0]
	delete(logs, allocator)
	return out, nil
}

// ws_subscription_decode_log decodes one logs notification result into
// rpc.Log using the existing rpc log decoder. Release owned slices with
// rpc.log_destroy.
@(require_results)
ws_subscription_decode_log :: proc(
	result_raw: string,
	allocator := context.allocator,
) -> (rpc.Log, rpc.Error) {
	return ws_subscription_decode_log_value(result_raw, allocator)
}

}

when WS_SUBSCRIPTIONS_ENABLED && ODIN_OS == .JS {

// ws_adapter_set_notification_callback registers or clears the opt-in
// eth_subscription callback. A nil callback restores default ignore behavior.
// max_notification_bytes zero uses the adapter response byte limit.
@(require_results)
ws_adapter_set_notification_callback :: proc(
	a: ^Ws_Adapter,
	user: rawptr,
	on_notification: Ws_Notification_Proc,
	max_notification_bytes: u64 = 0,
) -> rpc.Error {
	if a == nil || a.state == nil {
		return rpc.Transport_Error.Not_Configured
	}
	if max_notification_bytes > u64(max(i32)) {
		return rpc.Decode_Error.Overflow
	}
	state := a.state
	if on_notification == nil {
		state.notification_user = nil
		state.on_notification = nil
		state.max_notification_bytes = 0
		return nil
	}
	limit := max_notification_bytes
	if limit == 0 {
		limit = state.core.max_response_bytes
	}
	if limit == 0 {
		limit = DEFAULT_WS_NOTIFICATION_BYTES
	}
	state.notification_user = user
	state.on_notification = on_notification
	state.max_notification_bytes = limit
	return nil
}

@(private, require_results)
ws_subscription_notify_enabled :: proc(state: ^Ws_State) -> bool {
	return state != nil && state.on_notification != nil
}

@(private)
ws_subscription_deliver :: proc(state: ^Ws_State, frame: string) {
	callback := state.on_notification
	if callback == nil {
		return
	}
	user := state.notification_user
	alloc := state.core.allocator
	limit := state.max_notification_bytes
	if limit == 0 {
		limit = state.core.max_response_bytes
	}
	subscription_id, result_raw, parse_err := ws_subscription_parse_notification(frame, limit, alloc)
	if parse_err != nil {
		err := parse_err
		callback(user, Ws_Notification{err = err})
		rpc.error_destroy(&err, alloc)
		return
	}
	callback(user, Ws_Notification{subscription_id = subscription_id, result = result_raw})
	if len(subscription_id) > 0 {
		delete(subscription_id, alloc)
	}
	if len(result_raw) > 0 {
		delete(result_raw, alloc)
	}
}

}
