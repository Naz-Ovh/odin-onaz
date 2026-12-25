package evm_rpc

import "base:runtime"
import types "onaz:chain/evm/types"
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

@(require_results)
parse_subscription_notification :: proc(data: string, allocator := context.allocator) -> (string, string, Error) {
	id, result, err := jsonrpc.parse_subscription_notification(data, "eth_subscription", allocator)
	return id, result, generic_error(err)
}

@(require_results)
subscription_queue_push :: proc(q: ^Subscription_Queue, n: Subscription_Notification, allocator := context.allocator) -> Error {
	return generic_error(jsonrpc.subscription_queue_push(q, n, allocator))
}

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

@(private, rodata)
SUB_HEADER_FIELDS := [?]Decode_Field{
	{key = "parentHash", offset = u16(offset_of(Block_Header, parent_hash)), kind = .Hash, required = true},
	{key = "timestamp", offset = u16(offset_of(Block_Header, timestamp)), kind = .U64, required = true},
	{key = "gasLimit", offset = u16(offset_of(Block_Header, gas_limit)), kind = .U64, required = true},
	{key = "gasUsed", offset = u16(offset_of(Block_Header, gas_used)), kind = .U64, required = true},
	{key = "miner", offset = u16(offset_of(Block_Header, miner)), kind = .Address, required = true},
	{key = "number", offset = u16(offset_of(Block_Header, number)), kind = .Opt_U64},
	{key = "hash", offset = u16(offset_of(Block_Header, hash)), kind = .Opt_Hash},
	{key = "baseFeePerGas", offset = u16(offset_of(Block_Header, base_fee_per_gas)), kind = .Opt_U256},
}
#assert(len(SUB_HEADER_FIELDS) <= 64)

// decode_subscription_header decodes one newHeads result object.
@(require_results)
decode_subscription_header :: proc(raw: string, allocator: runtime.Allocator) -> (Block_Header, Error) {
	if len(raw) > RPC_MAX_JSON_BYTES {
		return {}, Decode_Error.Overflow
	}
	p: Decode_Parser
	decode_parser_init(&p, raw, allocator, u32(RPC_MAX_JSON_DEPTH))
	defer delete(p.scratch)
	out: Block_Header
	err := decode_object_fields(&p, &out, SUB_HEADER_FIELDS[:])
	if err == nil {
		err = decode_result_trailing(&p)
	}
	if err != nil {
		block_header_destroy(&out, allocator)
		if verr := validate_result_json(raw); verr != nil {
			return {}, verr
		}
		return {}, err
	}
	return out, nil
}

@(private, require_results)
decode_subscription_log :: proc(result_raw: string, allocator: runtime.Allocator) -> (Log, Error) {
	if len(result_raw) > RPC_MAX_JSON_BYTES {
		return {}, Decode_Error.Overflow
	}
	p: Decode_Parser
	decode_parser_init(&p, result_raw, allocator, u32(RPC_MAX_JSON_DEPTH))
	defer delete(p.scratch)
	out, err := decode_log_value(&p)
	if err == nil {
		err = decode_result_trailing(&p)
	}
	if err != nil {
		log_destroy(&out, allocator)
		if verr := validate_result_json(result_raw); verr != nil {
			return {}, verr
		}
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
		log_value, lerr := decode_subscription_log(result_raw, allocator)
		if lerr != nil {
			return nil, lerr
		}
		return log_value, nil
	case .New_Pending_Transactions:
		h, herr := decode_result_hash(result_raw, allocator)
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
	rb: jsonrpc.Request_Builder
	jsonrpc.request_builder_init(&rb, allocator)
	defer jsonrpc.request_builder_destroy(&rb)
	id := client_next_id(c)
	b := jsonrpc.request_builder_builder(&rb)
	request_begin(b, id, "eth_subscribe")
	switch kind {
	case .New_Heads:
		param_string(b, "newHeads")
	case .Logs:
		param_string(b, "logs")
		if filter == nil {
			return {}, Decode_Error.Missing_Field
		}
		param_log_filter(b, filter^)
	case .New_Pending_Transactions:
		param_string(b, "newPendingTransactions")
	}
	request_end(b)
	raw, err := client_perform_built(c, id, &rb, allocator)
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
	raw, err := jsonrpc.notification_next_state(state, sub.id, allocator)
	if err != nil {
		return nil, generic_error(err)
	}
	defer delete(raw, allocator)
	return decode_subscription_event(sub.kind, raw, allocator)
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
	rb: jsonrpc.Request_Builder
	jsonrpc.request_builder_init(&rb, allocator)
	defer jsonrpc.request_builder_destroy(&rb)
	id := client_next_id(c)
	b := jsonrpc.request_builder_builder(&rb)
	request_begin(b, id, "eth_unsubscribe")
	param_string(b, sub.id)
	request_end(b)
	raw, err := client_perform_built(c, id, &rb, allocator)
	if err != nil {
		return err
	}
	defer delete(raw, allocator)
	ok, berr := decode_result_bool(raw, allocator)
	if berr != nil {
		return berr
	}
	if !ok {
		return Transport_Error.Subscription_Not_Found
	}
	sub.active = false
	return nil
}
