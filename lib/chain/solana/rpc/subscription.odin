package sol_rpc

import "base:runtime"
import "core:strings"
import core "onaz:chain/solana/core"
import "onaz:net/jsonrpc"

Subscription_Notification :: jsonrpc.Subscription_Notification
subscription_notification_destroy :: jsonrpc.subscription_notification_destroy
DEFAULT_SUBSCRIPTION_QUEUE_CAPACITY :: jsonrpc.DEFAULT_SUBSCRIPTION_QUEUE_CAPACITY
Subscription_Queue :: jsonrpc.Subscription_Queue
subscription_queue_init :: jsonrpc.subscription_queue_init
subscription_queue_destroy :: jsonrpc.subscription_queue_destroy
subscription_queue_len :: jsonrpc.subscription_queue_len
subscription_queue_allocator :: jsonrpc.subscription_queue_allocator
subscription_queue_pop :: jsonrpc.subscription_queue_pop
subscription_queue_take :: jsonrpc.subscription_queue_take

// subscription_queue_push appends a notification, returning
// Transport_Error.Subscription_Queue_Full at capacity.
@(require_results)
subscription_queue_push :: proc(
	q: ^Subscription_Queue,
	n: Subscription_Notification,
	allocator := context.allocator,
) -> Error {
	return generic_error(jsonrpc.subscription_queue_push(q, n, allocator))
}

// parse_subscription_notification parses one notification, optionally
// requiring expected_method. Returned strings are owned.
@(require_results)
parse_subscription_notification :: proc(
	data: string,
	expected_method := "",
	allocator := context.allocator,
) -> (string, string, Error) {
	id, result, err := jsonrpc.parse_subscription_notification_raw(data, expected_method, allocator)
	return id, result, generic_error(err)
}

// parse_account_notification parses an accountNotification.
@(require_results)
parse_account_notification :: proc(data: string, allocator := context.allocator) -> (string, string, Error) {
	return parse_subscription_notification(data, "accountNotification", allocator)
}

// parse_signature_notification parses a signatureNotification.
@(require_results)
parse_signature_notification :: proc(data: string, allocator := context.allocator) -> (string, string, Error) {
	return parse_subscription_notification(data, "signatureNotification", allocator)
}

// parse_logs_notification parses a logsNotification.
@(require_results)
parse_logs_notification :: proc(data: string, allocator := context.allocator) -> (string, string, Error) {
	return parse_subscription_notification(data, "logsNotification", allocator)
}

// parse_slot_notification parses a slotNotification.
@(require_results)
parse_slot_notification :: proc(data: string, allocator := context.allocator) -> (string, string, Error) {
	return parse_subscription_notification(data, "slotNotification", allocator)
}

@(private, require_results)
subscription_start :: proc(
	c: ^Client,
	kind: Subscription_Kind,
	method, params_json: string,
	allocator: runtime.Allocator,
) -> (Subscription, Error) {
	if c == nil {
		return {}, Transport_Error.Not_Configured
	}
	id, err := jsonrpc.subscribe(&c.inner, method, params_json, allocator)
	if err != nil {
		return {}, generic_error(err)
	}
	return Subscription{id = id, kind = kind, active = true}, nil
}

// account_subscribe subscribes to account updates for pubkey using base64
// account data encoding.
@(require_results)
account_subscribe :: proc(
	c: ^Client,
	pubkey: core.Pubkey,
	commitment := DEFAULT_COMMITMENT,
	allocator := context.allocator,
) -> (Subscription, Error) {
	b := strings.builder_make(allocator)
	defer strings.builder_destroy(&b)
	param_array_begin(&b)
	param_pubkey(&b, pubkey)
	param_account_config(&b, commitment)
	param_array_end(&b)
	return subscription_start(c, .Account, "accountSubscribe", strings.to_string(b), allocator)
}

// signature_subscribe subscribes to status updates for a signature.
@(require_results)
signature_subscribe :: proc(
	c: ^Client,
	signature: core.Signature,
	commitment := DEFAULT_COMMITMENT,
	allocator := context.allocator,
) -> (Subscription, Error) {
	b := strings.builder_make(allocator)
	defer strings.builder_destroy(&b)
	param_array_begin(&b)
	param_signature(&b, signature)
	param_commitment_config(&b, commitment)
	param_array_end(&b)
	return subscription_start(c, .Signature, "signatureSubscribe", strings.to_string(b), allocator)
}

// logs_subscribe subscribes to transaction logs matching filter.
@(require_results)
logs_subscribe :: proc(
	c: ^Client,
	filter := Logs_Filter{},
	commitment := DEFAULT_COMMITMENT,
	allocator := context.allocator,
) -> (Subscription, Error) {
	b := strings.builder_make(allocator)
	defer strings.builder_destroy(&b)
	param_array_begin(&b)
	param_logs_filter(&b, filter)
	param_commitment_config(&b, commitment)
	param_array_end(&b)
	return subscription_start(c, .Logs, "logsSubscribe", strings.to_string(b), allocator)
}

// slot_subscribe subscribes to slot updates. slotSubscribe takes no params.
@(require_results)
slot_subscribe :: proc(c: ^Client, allocator := context.allocator) -> (Subscription, Error) {
	return subscription_start(c, .Slot, "slotSubscribe", "[]", allocator)
}

// unsubscribe sends the matching unsubscribe method for sub and marks it
// inactive when the node confirms. Release sub with subscription_destroy.
@(require_results)
unsubscribe :: proc(c: ^Client, sub: ^Subscription, allocator := context.allocator) -> Error {
	if c == nil {
		return Transport_Error.Not_Configured
	}
	if sub == nil || !sub.active || len(sub.id) == 0 {
		return Transport_Error.Subscription_Not_Found
	}
	method: string
	switch sub.kind {
	case .Account:
		method = "accountUnsubscribe"
	case .Signature:
		method = "signatureUnsubscribe"
	case .Logs:
		method = "logsUnsubscribe"
	case .Slot:
		method = "slotUnsubscribe"
	}
	err := jsonrpc.unsubscribe(&c.inner, method, sub.id, allocator)
	if err != nil {
		return generic_error(err)
	}
	sub.active = false
	return nil
}

@(private, require_results)
subscription_next_raw :: proc(
	c: ^Client,
	sub: ^Subscription,
	expected_kind: Subscription_Kind,
	allocator: runtime.Allocator,
) -> (string, Error) {
	if c == nil {
		return "", Transport_Error.Not_Configured
	}
	if sub == nil || !sub.active || len(sub.id) == 0 {
		return "", Transport_Error.Subscription_Not_Found
	}
	if sub.kind != expected_kind {
		return "", Decode_Error.Wrong_Type
	}
	raw, err := jsonrpc.notification_next(&c.inner, sub.id, allocator)
	return raw, generic_error(err)
}

// account_next waits for and decodes the next accountNotification for sub.
@(require_results)
account_next :: proc(
	c: ^Client,
	sub: ^Subscription,
	allocator := context.allocator,
) -> (Account_Update, Error) {
	raw, err := subscription_next_raw(c, sub, .Account, allocator)
	if err != nil {
		return {}, err
	}
	defer delete(raw, allocator)
	return decode_account_update(raw, allocator)
}

// signature_next waits for and decodes the next signatureNotification for sub.
@(require_results)
signature_next :: proc(
	c: ^Client,
	sub: ^Subscription,
	allocator := context.allocator,
) -> (Signature_Update, Error) {
	raw, err := subscription_next_raw(c, sub, .Signature, allocator)
	if err != nil {
		return {}, err
	}
	defer delete(raw, allocator)
	return decode_signature_update(raw, allocator)
}

// logs_next waits for and decodes the next logsNotification for sub.
@(require_results)
logs_next :: proc(
	c: ^Client,
	sub: ^Subscription,
	allocator := context.allocator,
) -> (Logs_Update, Error) {
	raw, err := subscription_next_raw(c, sub, .Logs, allocator)
	if err != nil {
		return {}, err
	}
	defer delete(raw, allocator)
	return decode_logs_update(raw, allocator)
}

// slot_next waits for and decodes the next slotNotification for sub.
@(require_results)
slot_next :: proc(
	c: ^Client,
	sub: ^Subscription,
	allocator := context.allocator,
) -> (Slot_Update, Error) {
	raw, err := subscription_next_raw(c, sub, .Slot, allocator)
	if err != nil {
		return {}, err
	}
	defer delete(raw, allocator)
	return decode_slot_update(raw, allocator)
}
