package rpc

import "base:runtime"
import json "core:encoding/json"
import "core:strings"
import types "onaz:chain/evm/types"

// --- eth_subscription notifications ---

// Subscription_Notification is one queued eth_subscription notification.
// Both strings are owned; release with subscription_notification_destroy.
Subscription_Notification :: struct {
	sub_id:     string,
	result_raw: string,
}

// subscription_notification_destroy releases the owned strings in n and
// zeroes it.
subscription_notification_destroy :: proc(n: ^Subscription_Notification, allocator := context.allocator) {
	if n == nil {
		return
	}
	if len(n.sub_id) > 0 {
		delete(n.sub_id, allocator)
	}
	if len(n.result_raw) > 0 {
		delete(n.result_raw, allocator)
	}
	n^ = {}
}

// parse_subscription_notification decodes one JSON-RPC notification of the
// form {"jsonrpc":"2.0","method":"eth_subscription","params":
// {"subscription":"0x...","result":...}}. It returns the owned subscription
// id string and the exact raw JSON text of result (the caller deletes both
// with allocator). It rejects responses, wrong JSON-RPC versions and other
// methods.
@(require_results)
parse_subscription_notification :: proc(data: string, allocator := context.allocator) -> (sub_id: string, result_raw: string, err: Error) {
	if !validate_whole_json(data) {
		return "", "", Decode_Error.Invalid_Json
	}
	start := skip_ws(data, 0)
	if start >= len(data) || data[start] != '{' {
		return "", "", Decode_Error.Invalid_Envelope
	}
	ver_span, has_ver := find_field_span(data, start, "jsonrpc")
	if !has_ver || data[ver_span.start:ver_span.end] != "\"2.0\"" {
		return "", "", Decode_Error.Invalid_Envelope
	}
	if _, has_id := find_field_span(data, start, "id"); has_id {
		return "", "", Decode_Error.Invalid_Envelope
	}
	method_span, has_method := find_field_span(data, start, "method")
	if !has_method || data[method_span.start] != '"' {
		return "", "", Decode_Error.Invalid_Envelope
	}
	method, merr := decode_json_string_value(data[method_span.start:method_span.end], allocator)
	if merr != .None {
		return "", "", merr
	}
	if method != "eth_subscription" {
		delete(method, allocator)
		return "", "", Decode_Error.Invalid_Envelope
	}
	delete(method, allocator)

	params_span, has_params := find_field_span(data, start, "params")
	if !has_params || data[params_span.start] != '{' {
		return "", "", Decode_Error.Missing_Field
	}
	sub_span, has_sub := find_field_span(data, params_span.start, "subscription")
	if !has_sub || data[sub_span.start] != '"' {
		return "", "", Decode_Error.Missing_Field
	}
	parsed_sub, serr := decode_json_string_value(data[sub_span.start:sub_span.end], allocator)
	if serr != .None {
		return "", "", serr
	}
	res_span, has_res := find_field_span(data, params_span.start, "result")
	if !has_res {
		delete(parsed_sub, allocator)
		return "", "", Decode_Error.Missing_Result
	}
	parsed_result, cerr := clone_string_alloc(data[res_span.start:res_span.end], allocator)
	if cerr != .None {
		delete(parsed_sub, allocator)
		return "", "", cerr
	}
	return parsed_sub, parsed_result, nil
}

// --- Bounded notification queue ---

// DEFAULT_SUBSCRIPTION_QUEUE_CAPACITY is the bounded queue size used by a
// Ws_Transport when no queue_capacity is configured.
DEFAULT_SUBSCRIPTION_QUEUE_CAPACITY :: 64

// Subscription_Queue is a fixed-capacity FIFO of subscription notifications.
// It never grows past its configured capacity; pushing when full returns
// Transport_Error.Subscription_Queue_Full. The zero value is a valid empty
// queue that uses the default capacity on first push.
Subscription_Queue :: struct {
	items:     []Subscription_Notification,
	count:     int,
	capacity:  int,
	allocator: runtime.Allocator,
}

subscription_queue_allocator :: proc(q: ^Subscription_Queue) -> runtime.Allocator {
	if q.allocator.procedure == nil {
		return context.allocator
	}
	return q.allocator
}

// subscription_queue_init prepares a bounded queue with capacity slots
// (DEFAULT_SUBSCRIPTION_QUEUE_CAPACITY when capacity <= 0). Storage is
// allocated on the first push with allocator.
@(require_results)
subscription_queue_init :: proc(capacity := DEFAULT_SUBSCRIPTION_QUEUE_CAPACITY, allocator := context.allocator) -> Subscription_Queue {
	cap := capacity
	if cap <= 0 {
		cap = DEFAULT_SUBSCRIPTION_QUEUE_CAPACITY
	}
	return Subscription_Queue{
		capacity  = cap,
		allocator = allocator,
	}
}

// subscription_queue_destroy releases every queued notification and the
// backing storage. It is safe on the zero value and zeroes q.
subscription_queue_destroy :: proc(q: ^Subscription_Queue) {
	if q == nil {
		return
	}
	alloc := subscription_queue_allocator(q)
	for i in 0 ..< q.count {
		subscription_notification_destroy(&q.items[i], alloc)
	}
	if len(q.items) > 0 {
		delete(q.items, alloc)
	}
	q^ = {}
}

// subscription_queue_len returns the number of queued notifications.
subscription_queue_len :: proc(q: ^Subscription_Queue) -> int {
	if q == nil {
		return 0
	}
	return q.count
}

@(private, require_results)
subscription_queue_ensure_storage :: proc(q: ^Subscription_Queue, allocator: runtime.Allocator) -> Error {
	if len(q.items) > 0 {
		return nil
	}
	cap := q.capacity
	if cap <= 0 {
		cap = DEFAULT_SUBSCRIPTION_QUEUE_CAPACITY
	}
	if q.allocator.procedure == nil {
		q.allocator = allocator
	}
	alloc := subscription_queue_allocator(q)
	buf, aerr := make([]Subscription_Notification, cap, alloc)
	if aerr != nil {
		return Decode_Error.Allocation_Failed
	}
	q.items = buf
	q.capacity = cap
	return nil
}

// subscription_queue_push appends notification at the tail. It takes
// ownership of notification on success; on failure the caller still owns
// it (for example after Transport_Error.Subscription_Queue_Full).
@(require_results)
subscription_queue_push :: proc(q: ^Subscription_Queue, notification: Subscription_Notification, allocator := context.allocator) -> Error {
	if q == nil {
		return Transport_Error.Not_Configured
	}
	if err := subscription_queue_ensure_storage(q, allocator); err != nil {
		return err
	}
	if q.count >= len(q.items) {
		return Transport_Error.Subscription_Queue_Full
	}
	q.items[q.count] = notification
	q.count += 1
	return nil
}

// subscription_queue_pop removes and returns the oldest notification. The
// caller owns the returned strings and releases them with
// subscription_notification_destroy using the queue's allocator.
subscription_queue_pop :: proc(q: ^Subscription_Queue) -> (Subscription_Notification, bool) {
	if q == nil || q.count == 0 {
		return {}, false
	}
	item := q.items[0]
	if q.count > 1 {
		copy(q.items[0:q.count - 1], q.items[1:q.count])
	}
	q.count -= 1
	q.items[q.count] = {}
	return item, true
}

@(private, require_results)
subscription_queue_take :: proc(q: ^Subscription_Queue, sub_id: string) -> (Subscription_Notification, bool) {
	if q == nil {
		return {}, false
	}
	for i in 0 ..< q.count {
		if q.items[i].sub_id != sub_id {
			continue
		}
		item := q.items[i]
		if i + 1 < q.count {
			copy(q.items[i:q.count - 1], q.items[i + 1:q.count])
		}
		q.count -= 1
		q.items[q.count] = {}
		return item, true
	}
	return {}, false
}

// --- Subscription handles and events ---

// Subscription_Kind selects how the raw notification result is decoded.
Subscription_Kind :: enum {
	New_Heads,
	Logs,
	New_Pending_Transactions,
}

// Subscription is an active eth_subscribe handle returned by
// subscribe_new_heads, subscribe_logs or subscribe_pending_txs. id is owned;
// release it with subscription_destroy (or after unsubscribe, which only
// clears active).
Subscription :: struct {
	id:     string,
	kind:   Subscription_Kind,
	active: bool,
}

// subscription_destroy releases the owned subscription id and zeroes s. It
// is safe on an unsubscribed or zero Subscription.
subscription_destroy :: proc(s: ^Subscription, allocator := context.allocator) {
	if s == nil {
		return
	}
	if len(s.id) > 0 {
		delete(s.id, allocator)
	}
	s^ = {}
}

// Subscription_Event is one decoded eth_subscription result: a newHeads
// Block_Header, a logs Log, or a newPendingTransactions hash. Release with
// subscription_event_destroy.
Subscription_Event :: union {
	Block_Header,
	Log,
	types.Hash,
}

// subscription_event_destroy releases the owned payload in event and
// clears it to nil.
subscription_event_destroy :: proc(event: ^Subscription_Event, allocator := context.allocator) {
	if event == nil || event^ == nil {
		return
	}
	switch &v in event^ {
	case Block_Header:
		block_header_destroy(&v, allocator)
	case Log:
		log_destroy(&v, allocator)
	case types.Hash:
		_ = v
	}
	event^ = nil
}

@(private, require_results)
decode_subscription_header :: proc(raw: string, allocator: runtime.Allocator) -> (Block_Header, Error) {
	root, perr := parse_result_json(raw, allocator)
	if perr != nil {
		return {}, perr
	}
	defer json.destroy_value(root, allocator)
	obj, ok := json_as_object(root)
	if !ok {
		return {}, Decode_Error.Wrong_Type
	}
	out: Block_Header
	err: Error
	out.parent_hash, err = decode_required_hash(obj, "parentHash")
	if err != nil {
		return {}, err
	}
	out.timestamp, err = decode_required_u64(obj, "timestamp")
	if err != nil {
		return {}, err
	}
	out.gas_limit, err = decode_required_u64(obj, "gasLimit")
	if err != nil {
		return {}, err
	}
	out.gas_used, err = decode_required_u64(obj, "gasUsed")
	if err != nil {
		return {}, err
	}
	out.miner, err = decode_required_address(obj, "miner")
	if err != nil {
		return {}, err
	}
	out.number, err = decode_opt_u64_field(obj, "number")
	if err != nil {
		return {}, err
	}
	out.hash, err = decode_opt_hash_field(obj, "hash")
	if err != nil {
		return {}, err
	}
	out.base_fee_per_gas, err = decode_opt_u256_field(obj, "baseFeePerGas")
	if err != nil {
		return {}, err
	}
	return out, nil
}

@(private, require_results)
decode_subscription_event :: proc(kind: Subscription_Kind, result_raw: string, allocator: runtime.Allocator) -> (Subscription_Event, Error) {
	switch kind {
	case .New_Heads:
		header, herr := decode_subscription_header(result_raw, allocator)
		if herr != nil {
			return nil, herr
		}
		return header, nil
	case .Logs:
		root, perr := parse_result_json(result_raw, allocator)
		if perr != nil {
			return nil, perr
		}
		defer json.destroy_value(root, allocator)
		log, lerr := decode_log_value(root, allocator)
		if lerr != nil {
			return nil, lerr
		}
		return log, nil
	case .New_Pending_Transactions:
		root, perr := parse_result_json(result_raw, allocator)
		if perr != nil {
			return nil, perr
		}
		defer json.destroy_value(root, allocator)
		s, sok := json_as_string_value(root)
		if !sok {
			return nil, Decode_Error.Wrong_Type
		}
		h, herr := parse_data_hash(s)
		if herr != nil {
			return nil, herr
		}
		return h, nil
	}
	return nil, Decode_Error.Invalid_Envelope
}

@(private, require_results)
ws_state_of_client :: proc(c: ^Client) -> (^Ws_State, Error) {
	if c == nil {
		return nil, Transport_Error.Not_Configured
	}
	switch &v in c.transport {
	case Ws_Transport:
		if v.state == nil {
			return nil, Transport_Error.Not_Configured
		}
		return v.state, nil
	case Http_Transport, Mock_Transport, Custom_Transport:
		return nil, Transport_Error.Unsupported_Transport
	}
	return nil, Transport_Error.Unsupported_Transport
}

@(private, require_results)
subscription_start :: proc(c: ^Client, kind: Subscription_Kind, filter: ^Log_Filter, allocator: runtime.Allocator) -> (Subscription, Error) {
	if _, serr := ws_state_of_client(c); serr != nil {
		return {}, serr
	}
	b := strings.builder_make(allocator)
	defer strings.builder_destroy(&b)
	id := client_next_id(c)
	request_begin(&b, id, "eth_subscribe")
	switch kind {
	case .New_Heads:
		param_string(&b, "newHeads")
	case .Logs:
		param_string(&b, "logs")
		if filter == nil {
			return {}, Decode_Error.Missing_Field
		}
		param_log_filter(&b, filter^)
	case .New_Pending_Transactions:
		param_string(&b, "newPendingTransactions")
	}
	request_end(&b)
	raw, err := client_perform_single(c, id, strings.to_string(b), allocator)
	if err != nil {
		return {}, err
	}
	defer delete(raw, allocator)
	sub_id, serr := decode_json_string_value(raw, allocator)
	if serr != .None {
		return {}, serr
	}
	return Subscription{id = sub_id, kind = kind, active = true}, nil
}

// subscribe_new_heads subscribes to eth_subscribe("newHeads"). The client's
// transport must be a Ws_Transport. Release the returned Subscription with
// subscription_destroy (after unsubscribe if desired).
@(require_results)
subscribe_new_heads :: proc(c: ^Client, allocator := context.allocator) -> (Subscription, Error) {
	return subscription_start(c, .New_Heads, nil, allocator)
}

// subscribe_logs subscribes to eth_subscribe("logs", filter). filter is
// borrowed for the call only.
@(require_results)
subscribe_logs :: proc(c: ^Client, filter: Log_Filter, allocator := context.allocator) -> (Subscription, Error) {
	f := filter
	return subscription_start(c, .Logs, &f, allocator)
}

// subscribe_pending_txs subscribes to eth_subscribe("newPendingTransactions"),
// yielding transaction hashes.
@(require_results)
subscribe_pending_txs :: proc(c: ^Client, allocator := context.allocator) -> (Subscription, Error) {
	return subscription_start(c, .New_Pending_Transactions, nil, allocator)
}

// subscription_next waits for the next notification matching sub, draining
// notifications queued while earlier requests waited for responses. It
// blocks on the socket (ws.Connect_Options.read_timeout controls the socket
// read timeout) and decodes the payload according to sub.kind. Release the
// returned event with subscription_event_destroy.
@(require_results)
subscription_next :: proc(c: ^Client, sub: ^Subscription, allocator := context.allocator) -> (Subscription_Event, Error) {
	state, serr := ws_state_of_client(c)
	if serr != nil {
		return nil, serr
	}
	if sub == nil || !sub.active || len(sub.id) == 0 {
		return nil, Transport_Error.Subscription_Not_Found
	}
	for {
		if notification, found := subscription_queue_take(&state.queue, sub.id); found {
			event, derr := decode_subscription_event(sub.kind, notification.result_raw, allocator)
			subscription_notification_destroy(&notification, state.allocator)
			if derr != nil {
				return nil, derr
			}
			return event, nil
		}
		frame, rerr := ws_state_recv_text(state, allocator)
		if rerr != nil {
			return nil, rerr
		}
		data := string(frame)
		mkind, ok := ws_classify_message(data)
		if !ok || mkind != .Notification {
			delete(frame, allocator)
			return nil, Decode_Error.Invalid_Envelope
		}
		sub_id, result_raw, perr := parse_subscription_notification(data, state.allocator)
		delete(frame, allocator)
		if perr != nil {
			return nil, perr
		}
		if sub_id == sub.id {
			event, derr := decode_subscription_event(sub.kind, result_raw, allocator)
			delete(sub_id, state.allocator)
			delete(result_raw, state.allocator)
			if derr != nil {
				return nil, derr
			}
			return event, nil
		}
		qerr := subscription_queue_push(&state.queue, Subscription_Notification{sub_id = sub_id, result_raw = result_raw}, state.allocator)
		if qerr != nil {
			delete(sub_id, state.allocator)
			delete(result_raw, state.allocator)
			return nil, qerr
		}
	}
}

// unsubscribe sends eth_unsubscribe for sub and marks it inactive when the
// node confirms. sub stays allocated; release it with subscription_destroy.
@(require_results)
unsubscribe :: proc(c: ^Client, sub: ^Subscription, allocator := context.allocator) -> Error {
	if _, serr := ws_state_of_client(c); serr != nil {
		return serr
	}
	if sub == nil || !sub.active || len(sub.id) == 0 {
		return Transport_Error.Subscription_Not_Found
	}
	b := strings.builder_make(allocator)
	defer strings.builder_destroy(&b)
	id := client_next_id(c)
	request_begin(&b, id, "eth_unsubscribe")
	param_string(&b, sub.id)
	request_end(&b)
	raw, err := client_perform_single(c, id, strings.to_string(b), allocator)
	if err != nil {
		return err
	}
	defer delete(raw, allocator)
	root, perr := parse_result_json(raw, allocator)
	if perr != nil {
		return perr
	}
	defer json.destroy_value(root, allocator)
	ok, berr := decode_bool_json(root)
	if berr != nil {
		return berr
	}
	if !ok {
		return Transport_Error.Subscription_Not_Found
	}
	sub.active = false
	return nil
}
