package jsonrpc

import "base:runtime"

// Subscription notifications and bounded queue.

// Subscription_Notification is one queued subscription notification.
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

// parse_subscription_notification parses a notification and optionally checks its method.
@(require_results)
parse_subscription_notification :: proc(data: string, expected_method: string, allocator := context.allocator) -> (sub_id: string, result_raw: string, err: Error) {
	return parse_notification_id(data, expected_method, false, allocator)
}

// parse_subscription_notification_raw preserves subscription id types as JSON.
@(require_results)
parse_subscription_notification_raw :: proc(data, expected_method: string, allocator := context.allocator) -> (string, string, Error) {
	return parse_notification_id(data, expected_method, true, allocator)
}

@(private, require_results)
parse_notification_id :: proc(data, expected_method: string, raw_ids: bool, allocator: runtime.Allocator) -> (sub_id: string, result_raw: string, err: Error) {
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
	if len(expected_method) > 0 && method != expected_method {
		delete(method, allocator)
		return "", "", Decode_Error.Invalid_Envelope
	}
	delete(method, allocator)

	params_span, has_params := find_field_span(data, start, "params")
	if !has_params || data[params_span.start] != '{' {
		return "", "", Decode_Error.Missing_Field
	}
	sub_span, has_sub := find_field_span(data, params_span.start, "subscription")
	if !has_sub {
		return "", "", Decode_Error.Missing_Field
	}
	sub_raw := data[sub_span.start:sub_span.end]
	parsed_sub: string
	serr: Decode_Error
	if raw_ids {
		parsed_sub, serr = normalize_subscription_id(sub_raw, allocator)
	} else {
		parsed_sub, serr = decode_json_string_value(sub_raw, allocator)
	}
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

@(require_results)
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
// notification_next_state waits for a result for sub_id, queuing other subscriptions.
// The returned JSON text belongs to allocator.
@(require_results)
notification_next_state :: proc(state: ^Ws_State, sub_id: string, allocator := context.allocator) -> (string, Error) {
	if state == nil || len(sub_id) == 0 {
		return "", Transport_Error.Subscription_Not_Found
	}
	for {
		if n, found := subscription_queue_take(&state.queue, sub_id); found {
			result, err := clone_string_alloc(n.result_raw, allocator)
			subscription_notification_destroy(&n, state.allocator)
			if err != .None {
				return "", err
			}
			return result, nil
		}
		frame, rerr := ws_state_recv_text(state, allocator)
		if rerr != nil {
			return "", rerr
		}
		data := string(frame)
		kind, ok := ws_classify_message(data)
		if !ok || kind != .Notification {
			delete(frame, allocator)
			return "", Decode_Error.Invalid_Envelope
		}
		id, result, err := parse_notification_id(data, state.notification_method, state.raw_subscription_ids, state.allocator)
		delete(frame, allocator)
		if err != nil {
			return "", err
		}
		if id == sub_id {
			out, cerr := clone_string_alloc(result, allocator)
			delete(id, state.allocator)
			delete(result, state.allocator)
			if cerr != .None {
				return "", cerr
			}
			return out, nil
		}
		qerr := subscription_queue_push(&state.queue, Subscription_Notification{sub_id = id, result_raw = result}, state.allocator)
		if qerr != nil {
			delete(id, state.allocator)
			delete(result, state.allocator)
			return "", qerr
		}
	}
}
// client_ws_state returns the WebSocket state used for subscriptions.
@(require_results)
client_ws_state :: proc(c: ^Client) -> (^Ws_State, Error) {
	if c == nil {
		return nil, Transport_Error.Not_Configured
	}
	switch &transport in c.transport {
	case Ws_Transport:
		if transport.state == nil {
			return nil, Transport_Error.Not_Configured
		}
		return transport.state, nil
	case Http_Transport, Mock_Transport, Custom_Transport:
		return nil, Transport_Error.Unsupported_Transport
	}
	return nil, Transport_Error.Unsupported_Transport
}

// normalize_subscription_id returns a canonical JSON string or unsigned integer id.
@(private, require_results)
normalize_subscription_id :: proc(raw: string, allocator: runtime.Allocator) -> (string, Decode_Error) {
	if len(raw) == 0 {
		return "", .Invalid_Id
	}
	if raw[0] == '"' {
		value, err := decode_json_string_value(raw, allocator)
		if err != .None {
			return "", err
		}
		defer delete(value, allocator)
		rb: Request_Builder
		request_builder_init(&rb, allocator)
		defer request_builder_destroy(&rb)
		write_json_string(request_builder_builder(&rb), value)
		text, berr := request_builder_finish(&rb)
		if berr != nil {
			return "", .Allocation_Failed
		}
		return text, .None
	}
	if _, ok := parse_u64_raw(raw); !ok {
		return "", .Invalid_Id
	}
	return clone_string_alloc(raw, allocator)
}

// subscribe returns the owned id as canonical JSON, preserving string or integer type.
@(require_results)
subscribe :: proc(c: ^Client, method, params_json_raw: string, allocator := context.allocator) -> (string, Error) {
	if _, err := client_ws_state(c); err != nil {
		return "", err
	}
	raw, err := call(c, method, params_json_raw, allocator)
	if err != nil {
		return "", err
	}
	defer delete(raw, allocator)
	id, derr := normalize_subscription_id(raw, allocator)
	if derr != .None {
		return "", derr
	}
	return id, nil
}

// notification_next returns the next owned JSON result for sub_id.
@(require_results)
notification_next :: proc(c: ^Client, sub_id: string, allocator := context.allocator) -> (string, Error) {
	state, err := client_ws_state(c)
	if err != nil {
		return "", err
	}
	return notification_next_state(state, sub_id, allocator)
}

// unsubscribe invokes the supplied unsubscribe method and requires a true result.
@(require_results)
unsubscribe :: proc(c: ^Client, method, sub_id: string, allocator := context.allocator) -> Error {
	if _, err := client_ws_state(c); err != nil {
		return err
	}
	if len(sub_id) == 0 {
		return Transport_Error.Subscription_Not_Found
	}
	rb: Request_Builder
	request_builder_init(&rb, allocator)
	defer request_builder_destroy(&rb)
	b := request_builder_builder(&rb)
	param_array_begin(b)
	param_raw(b, sub_id)
	param_array_end(b)
	text, berr := request_builder_finish(&rb)
	if berr != nil { return berr }
	defer delete(text, allocator)
	raw, err := call(c, method, text, allocator)
	if err != nil {
		return err
	}
	defer delete(raw, allocator)
	if raw == "true" {
		return nil
	}
	if raw == "false" {
		return Transport_Error.Subscription_Not_Found
	}
	return Decode_Error.Wrong_Type
}
