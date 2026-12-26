#+build js
package main

import "base:runtime"
import browser "onaz:chain/evm/rpc/browser"
import rpc "onaz:chain/evm/rpc"
import types "onaz:chain/evm/types"

foreign import ws_subscription_test_lib "evm_ws_subscription_test"

foreign ws_subscription_test_lib {
	ws_sub_config_url :: proc "contextless" (kind: i32, ptr: rawptr, cap: i32) -> i32 ---
	ws_sub_report_event :: proc "contextless" (
		id: i32,
		result_ptr: rawptr,
		result_len: i32,
		err_present: i32,
		err_code: i32,
	) ---
	ws_sub_report_notification :: proc "contextless" (
		seq: i32,
		sub_ptr: rawptr,
		sub_len: i32,
		result_ptr: rawptr,
		result_len: i32,
		err_present: i32,
		err_code: i32,
	) ---
	ws_sub_report_fail :: proc "contextless" (ptr: rawptr, len: i32) ---
}

TEST_SUB_ID :: "0xcd0c3e8af590364c09d0fa6a1210faf5"
TEST_PARENT_HASH :: "0x5c504ed432cb51138bcf09aa5e8a410dd4a1e204ef84bfed1be16dfba1b22060"
TEST_BLOCK_HASH :: "0x88e96d4537bea4d9c05d12549907b32561d3bf31f45aae734cdc119f13406cb6"
TEST_MINER :: "0xf39fd6e51aad88f6f4ce6ab8827279cfffb92266"
TEST_LOG_ADDRESS :: "0x70997970c51812dc3a010c7d01b50e0d17dc79c8"

NEW_HEADS_RESULT :: `{"baseFeePerGas":"0x3b9aca00","gasLimit":"0x1c9c380","gasUsed":"0x5208","hash":"` + TEST_BLOCK_HASH + `","miner":"` + TEST_MINER + `","number":"0x103a8b7","parentHash":"` + TEST_PARENT_HASH + `","timestamp":"0x66f0c0a0"}`
LOGS_RESULT :: `{"address":"` + TEST_LOG_ADDRESS + `","topics":["` + TEST_PARENT_HASH + `"],"data":"0x0000000000000000000000000000000000000000000000000000000000000001","blockNumber":"0x103a8b7","blockHash":"` + TEST_BLOCK_HASH + `","transactionHash":"` + TEST_PARENT_HASH + `","transactionIndex":"0x0","logIndex":"0x0","removed":false}`

Ws_Sub_State :: struct {
	allocator:     runtime.Allocator,
	adapter:       browser.Ws_Adapter,
	initialized:   bool,
	notification_seq: i32,
}

ws_sub_state: Ws_Sub_State

ws_sub_fail :: proc(label: string) {
	ws_sub_report_fail(rawptr(raw_data(label)), i32(len(label)))
}

ws_sub_error_code :: proc(err: rpc.Error) -> i32 {
	switch e in err {
	case nil:
		return 0
	case rpc.Transport_Error:
		switch e {
		case .Not_Configured:
			return 10
		case .Unsupported_Transport:
			return 11
		case .Custom_Failed:
			return 12
		case .Response_Too_Large:
			return 13
		case .Ws_Failed:
			return 14
		case .Subscription_Queue_Full:
			return 15
		case .None, .Not_Found, .Http_Failed, .Http_Status, .Mock_Response_Invalid,
			.Subscription_Not_Found:
			return 19
		}
	case rpc.Decode_Error:
		switch e {
		case .Invalid_Json:
			return 20
		case .Invalid_Envelope:
			return 21
		case .Wrong_Type:
			return 22
		case .Missing_Field:
			return 23
		case .Missing_Result:
			return 24
		case .None:
			return 0
		case .Missing_Error:
			return 25
		case .Invalid_Id:
			return 26
		case .Invalid_Quantity:
			return 27
		case .Invalid_Hex:
			return 28
		case .Invalid_Address:
			return 29
		case .Invalid_Hash:
			return 31
		case .Overflow:
			return 32
		case .Allocation_Failed:
			return 33
		}
	case rpc.Rpc_Error:
		return 30
	}
	return 40
}

ws_sub_event_cb :: proc(user: rawptr, event: browser.Adapter_Event) {
	_ = user
	result_ptr: rawptr
	if len(event.result) > 0 {
		result_ptr = rawptr(raw_data(event.result))
	}
	err_present := i32(0)
	err_code := i32(0)
	if event.err != nil {
		err_present = 1
		err_code = ws_sub_error_code(event.err)
	}
	ws_sub_report_event(
		i32(event.id),
		result_ptr,
		i32(len(event.result)),
		err_present,
		err_code,
	)
}

ws_sub_notification_cb :: proc(user: rawptr, notification: browser.Ws_Notification) {
	_ = user
	seq := ws_sub_state.notification_seq
	ws_sub_state.notification_seq += 1
	sub_ptr: rawptr
	if len(notification.subscription_id) > 0 {
		sub_ptr = rawptr(raw_data(notification.subscription_id))
	}
	result_ptr: rawptr
	if len(notification.result) > 0 {
		result_ptr = rawptr(raw_data(notification.result))
	}
	err_present := i32(0)
	err_code := i32(0)
	if notification.err != nil {
		err_present = 1
		err_code = ws_sub_error_code(notification.err)
	}
	ws_sub_report_notification(
		seq,
		sub_ptr,
		i32(len(notification.subscription_id)),
		result_ptr,
		i32(len(notification.result)),
		err_present,
		err_code,
	)
}

@(export, link_name="ws_sub_test_init")
test_init :: proc(max_notification_bytes: i32) -> i32 {
	if ws_sub_state.initialized {
		ws_sub_fail("init called twice")
		return 2
	}
	ws_sub_state = Ws_Sub_State{allocator = context.allocator}
	zero: browser.Ws_Adapter
	zero_err := browser.ws_adapter_set_notification_callback(
		&zero, &ws_sub_state, ws_sub_notification_cb, 0,
	)
	if zero_err != rpc.Transport_Error.Not_Configured {
		rpc.error_destroy(&zero_err, ws_sub_state.allocator)
		ws_sub_fail("nil adapter callback not Not_Configured")
		return 3
	}
	url_buf: [512]u8
	n := ws_sub_config_url(0, raw_data(url_buf[:]), i32(len(url_buf)))
	if n <= 0 || int(n) > len(url_buf) {
		ws_sub_fail("config url failed")
		return 4
	}
	url := string(url_buf[:int(n)])
	options := browser.Adapter_Options{
		capacity = 4,
		user     = &ws_sub_state,
		on_event = ws_sub_event_cb,
	}
	adapter, err := browser.ws_adapter_init(url, options, ws_sub_state.allocator)
	if err != nil {
		code := ws_sub_error_code(err)
		rpc.error_destroy(&err, ws_sub_state.allocator)
		ws_sub_fail("ws adapter init failed")
		return 100 + code
	}
	ws_sub_state.adapter = adapter
	limit := u64(0)
	if max_notification_bytes > 0 {
		limit = u64(max_notification_bytes)
	}
	set_err := browser.ws_adapter_set_notification_callback(
		&ws_sub_state.adapter, &ws_sub_state, ws_sub_notification_cb, limit,
	)
	if set_err != nil {
		code := ws_sub_error_code(set_err)
		rpc.error_destroy(&set_err, ws_sub_state.allocator)
		browser.ws_adapter_destroy(&ws_sub_state.adapter)
		ws_sub_state = {}
		ws_sub_fail("set notification callback failed")
		return 100 + code
	}
	overflow := browser.ws_adapter_set_notification_callback(
		&ws_sub_state.adapter,
		&ws_sub_state,
		ws_sub_notification_cb,
		u64(max(i32)) + 1,
	)
	if overflow != rpc.Decode_Error.Overflow {
		rpc.error_destroy(&overflow, ws_sub_state.allocator)
		browser.ws_adapter_destroy(&ws_sub_state.adapter)
		ws_sub_state = {}
		ws_sub_fail("overflow callback limit not Decode_Error.Overflow")
		return 5
	}
	rpc.error_destroy(&overflow, ws_sub_state.allocator)
	ws_sub_state.initialized = true
	return 0
}

@(export, link_name="ws_sub_test_begin")
test_begin :: proc(kind: i32) -> i32 {
	if !ws_sub_state.initialized {
		ws_sub_fail("begin before init")
		return 0
	}
	method := ""
	params := ""
	switch kind {
	case 0:
		method = "eth_subscribe"
		params = `["newHeads"]`
	case 1:
		method = "eth_subscribe"
		params = `["logs"]`
	case 2:
		method = "eth_unsubscribe"
		params = `["` + TEST_SUB_ID + `"]`
	case 3:
		method = "eth_chainId"
	case 4:
		method = "eth_fixture_close"
	case 5:
		method = "eth_fixture_bad_json"
	case 6:
		method = "eth_fixture_bad_method"
	case 7:
		method = "eth_fixture_bad_object"
	case 8:
		method = "eth_fixture_bad_sub"
	case 9:
		method = "eth_fixture_oversize_note"
	case 10:
		method = "eth_fixture_notify_logs"
	case 11:
		method = "eth_fixture_both"
	case:
		ws_sub_fail("unsupported begin kind")
		return 0
	}
	id, err := browser.ws_adapter_begin(&ws_sub_state.adapter, method, params)
	if err != nil {
		code := ws_sub_error_code(err)
		rpc.error_destroy(&err, ws_sub_state.allocator)
		ws_sub_fail("ws begin failed")
		return -code
	}
	return i32(id)
}

@(export, link_name="ws_sub_test_pending")
test_pending :: proc() -> i32 {
	if !ws_sub_state.initialized {
		return 0
	}
	return i32(browser.ws_adapter_pending(&ws_sub_state.adapter))
}

@(export, link_name="ws_sub_test_destroy")
test_destroy :: proc() -> i32 {
	if ws_sub_state.initialized {
		browser.ws_adapter_destroy(&ws_sub_state.adapter)
	}
	ws_sub_state = {}
	return 0
}

@(export, link_name="ws_sub_test_decode_new_heads")
test_decode_new_heads :: proc() -> i32 {
	header, err := browser.ws_subscription_decode_new_heads(NEW_HEADS_RESULT, context.allocator)
	if err != nil {
		code := ws_sub_error_code(err)
		rpc.error_destroy(&err, context.allocator)
		return 100 + code
	}
	defer rpc.block_header_destroy(&header, context.allocator)
	expected_parent, perr := types.hash_from_hex(TEST_PARENT_HASH)
	expected_hash, herr := types.hash_from_hex(TEST_BLOCK_HASH)
	expected_miner, aerr := types.address_from_hex(TEST_MINER)
	if perr != .None || herr != .None || aerr != .None {
		return 1
	}
	if header.parent_hash != expected_parent {
		return 2
	}
	if header.timestamp != u64(0x66f0c0a0) || header.gas_limit != u64(0x1c9c380) ||
		header.gas_used != u64(0x5208) {
		return 3
	}
	if header.miner != expected_miner {
		return 4
	}
	number, has_number := header.number.?
	if !has_number || number != u64(0x103a8b7) {
		return 5
	}
	hash, has_hash := header.hash.?
	if !has_hash || hash != expected_hash {
		return 6
	}
	fee, has_fee := header.base_fee_per_gas.?
	if !has_fee || !types.u256_eq(fee, types.u256_from_u64(0x3b9aca00)) {
		return 7
	}
	return 0
}

@(export, link_name="ws_sub_test_decode_log")
test_decode_log :: proc() -> i32 {
	log, err := browser.ws_subscription_decode_log(LOGS_RESULT, context.allocator)
	if err != nil {
		code := ws_sub_error_code(err)
		rpc.error_destroy(&err, context.allocator)
		return 100 + code
	}
	defer rpc.log_destroy(&log, context.allocator)
	expected_addr, aerr := types.address_from_hex(TEST_LOG_ADDRESS)
	expected_topic, terr := types.hash_from_hex(TEST_PARENT_HASH)
	expected_block, berr := types.hash_from_hex(TEST_BLOCK_HASH)
	if aerr != .None || terr != .None || berr != .None {
		return 1
	}
	if log.address != expected_addr {
		return 2
	}
	if len(log.topics) != 1 || log.topics[0] != expected_topic {
		return 3
	}
	if len(log.data) != 32 {
		return 4
	}
	block_number, has_number := log.block_number.?
	if !has_number || block_number != u64(0x103a8b7) {
		return 5
	}
	block_hash, has_hash := log.block_hash.?
	if !has_hash || block_hash != expected_block {
		return 6
	}
	if log.removed {
		return 7
	}
	return 0
}

main :: proc() {}
