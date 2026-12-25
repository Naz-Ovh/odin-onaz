package ens

import "base:runtime"
import rpc "onaz:chain/evm/rpc"
import types "onaz:chain/evm/types"

// Asynchronous two-step reverse-plus-forward ENS lookup. The state records
// the caller-visible pending request id, keeps the resolver address and block
// tag across both steps, and rejects stale responses without mutation.

// Async_Lookup_Address_Query pins an address, resolver address and block.
Async_Lookup_Address_Query :: struct {
	addr:               types.Address,
	universal_resolver: types.Address,
	block:              rpc.Block_Tag,
}

// Async_Lookup_Address_Phase is the state of one reverse-plus-forward flow.
Async_Lookup_Address_Phase :: enum u8 {
	Idle,
	Reverse,
	Forward,
	Done,
	Failed,
	Cancelled,
}

// Async_Lookup_Address_State holds one lookup_address flow. Zero value is
// valid; start/begin pins the allocator used for all owned steps and results.
Async_Lookup_Address_State :: struct {
	query:      Async_Lookup_Address_Query,
	phase:      Async_Lookup_Address_Phase,
	pending_id: u64,
	primary:    string,
	allocator:  runtime.Allocator,
}

// Async_Lookup_Address_Update is one browser-managed step outcome. When
// done is true, name is an owned result; otherwise request is the owned next
// reverse-plus-forward request to begin and destroy.
Async_Lookup_Address_Update :: struct {
	done:    bool,
	name:    string,
	request: Async_Request,
}

// Async_Lookup_Address_Outcome is one native session step outcome. When
// done is true, name is an owned result; otherwise id and body are the next
// request id and owned body to send and delete.
Async_Lookup_Address_Outcome :: struct {
	done: bool,
	name: string,
	id:   u64,
	body: []u8,
}

@(private, require_results)
async_lookup_phase_reusable :: proc(phase: Async_Lookup_Address_Phase) -> bool {
	switch phase {
	case .Idle, .Done, .Failed, .Cancelled:
		return true
	case .Reverse, .Forward:
		return false
	}
	return false
}

// async_lookup_address_start initializes state and prepares the reverse
// request. The caller begins the returned request with its transport and
// reports the assigned id through async_lookup_address_on_sent.
@(require_results)
async_lookup_address_start :: proc(
	state: ^Async_Lookup_Address_State,
	q: ^Async_Lookup_Address_Query,
	allocator := context.allocator,
) -> (Async_Request, Error) {
	if state == nil || q == nil || !async_query_valid(q.block, q.universal_resolver) {
		return {}, .Invalid_Query
	}
	if !async_lookup_phase_reusable(state.phase) {
		return {}, .Invalid_Query
	}
	if len(state.primary) > 0 {
		delete(state.primary, state.allocator)
		state.primary = ""
	}
	data, derr := encode_lookup_address_call(q.addr, allocator)
	if derr != .None {
		return {}, derr
	}
	req, rerr := async_request_create(q.universal_resolver, q.block, data, allocator)
	if rerr != .None {
		return {}, rerr
	}
	state^ = Async_Lookup_Address_State{
		query     = q^,
		phase     = .Reverse,
		allocator = allocator,
	}
	return req, .None
}

// async_lookup_address_on_sent attaches the caller-visible request id to the
// prepared step. A second report before completion is rejected.
@(require_results)
async_lookup_address_on_sent :: proc(state: ^Async_Lookup_Address_State, id: u64) -> Error {
	if state == nil || id == 0 || state.pending_id != 0 {
		return .Invalid_Query
	}
	if state.phase != .Reverse && state.phase != .Forward {
		return .Invalid_Query
	}
	state.pending_id = id
	return .None
}

// async_lookup_address_pending_id returns the current pending id, or 0.
@(require_results)
async_lookup_address_pending_id :: proc(state: ^Async_Lookup_Address_State) -> u64 {
	if state == nil {
		return 0
	}
	return state.pending_id
}

// async_lookup_address_abort releases the owned primary name and cancels the
// local state without touching a transport. Safe on nil and zero states.
async_lookup_address_abort :: proc(state: ^Async_Lookup_Address_State) {
	if state == nil {
		return
	}
	if len(state.primary) > 0 {
		delete(state.primary, state.allocator)
		state.primary = ""
	}
	state.pending_id = 0
	state.phase = .Cancelled
}

@(private)
async_lookup_address_fail :: proc(state: ^Async_Lookup_Address_State) {
	if len(state.primary) > 0 {
		delete(state.primary, state.allocator)
		state.primary = ""
	}
	state.pending_id = 0
	state.phase = .Failed
}

// async_lookup_address_step consumes one borrowed raw JSON result for id.
// Stale or mismatched ids leave state untouched and return .Stale_Response.
@(require_results)
async_lookup_address_step :: proc(
	state: ^Async_Lookup_Address_State,
	id: u64,
	raw_result: string,
) -> (Async_Lookup_Address_Update, Error) {
	if state == nil {
		return {}, .Invalid_Query
	}
	if state.phase != .Reverse && state.phase != .Forward {
		return {}, .Stale_Response
	}
	if id == 0 || id != state.pending_id {
		return {}, .Stale_Response
	}
	state.pending_id = 0
	switch state.phase {
	case .Reverse:
		ret, derr := async_decode_result_data(raw_result, state.allocator)
		if derr != .None {
			async_lookup_address_fail(state)
			return {}, derr
		}
		primary, perr := decode_reverse_coin_primary(ret, state.allocator)
		if len(ret) > 0 {
			delete(ret, state.allocator)
		}
		if perr != .None {
			async_lookup_address_fail(state)
			return {}, perr
		}
		state.primary = primary
		data, eerr := encode_resolve_address_call(primary, state.allocator)
		if eerr != .None {
			async_lookup_address_fail(state)
			return {}, eerr
		}
		req, rerr := async_request_create(
			state.query.universal_resolver,
			state.query.block,
			data,
			state.allocator,
		)
		if rerr != .None {
			async_lookup_address_fail(state)
			return {}, rerr
		}
		state.phase = .Forward
		return Async_Lookup_Address_Update{request = req}, .None
	case .Forward:
		ret, derr := async_decode_result_data(raw_result, state.allocator)
		if derr != .None {
			async_lookup_address_fail(state)
			return {}, derr
		}
		forward, ferr := decode_address_resolution(ret, state.allocator)
		if len(ret) > 0 {
			delete(ret, state.allocator)
		}
		if ferr != .None {
			async_lookup_address_fail(state)
			return {}, ferr
		}
		if forward != state.query.addr {
			async_lookup_address_fail(state)
			return {}, .Forward_Mismatch
		}
		name := state.primary
		state.primary = ""
		state.phase = .Done
		return Async_Lookup_Address_Update{done = true, name = name}, .None
	case .Idle, .Done, .Failed, .Cancelled:
		return {}, .Stale_Response
	}
	return {}, .Stale_Response
}

// async_lookup_address_begin starts the reverse step on s and returns its id
// and owned body. complete returns the next forward request when needed.
@(require_results)
async_lookup_address_begin :: proc(
	s: ^rpc.Async_Session,
	state: ^Async_Lookup_Address_State,
	q: ^Async_Lookup_Address_Query,
	allocator := context.allocator,
) -> (u64, []u8, Error) {
	if state == nil {
		return 0, nil, .Invalid_Query
	}
	req, rerr := async_lookup_address_start(state, q, allocator)
	if rerr != .None {
		return 0, nil, rerr
	}
	defer async_request_destroy(&req)
	id, body, berr := async_request_begin(s, &req, allocator)
	if berr != .None {
		async_lookup_address_fail(state)
		return 0, nil, berr
	}
	if serr := async_lookup_address_on_sent(state, id); serr != .None {
		_ = rpc.async_cancel(s, id)
		if len(body) > 0 {
			delete(body, allocator)
		}
		async_lookup_address_fail(state)
		return 0, nil, serr
	}
	return id, body, .None
}

// async_lookup_address_complete consumes id and advances the flow. It returns
// a next owned id/body to send, or the owned confirmed name when done.
@(require_results)
async_lookup_address_complete :: proc(
	s: ^rpc.Async_Session,
	state: ^Async_Lookup_Address_State,
	id: u64,
	response: string,
) -> (Async_Lookup_Address_Outcome, Error) {
	if state == nil {
		return {}, .Invalid_Query
	}
	if state.phase != .Reverse && state.phase != .Forward {
		return {}, .Stale_Response
	}
	if id == 0 || id != state.pending_id {
		return {}, .Stale_Response
	}
	if s == nil {
		async_lookup_address_fail(state)
		return {}, .Rpc_Transport_Error
	}
	raw, rerr := rpc.async_complete(s, id, response, state.allocator)
	if rerr != nil {
		err := map_rpc_error(&rerr, state.allocator)
		async_lookup_address_fail(state)
		return {}, err
	}
	defer if len(raw) > 0 {
		delete(raw, state.allocator)
	}
	update, uerr := async_lookup_address_step(state, id, raw)
	if uerr != .None {
		return {}, uerr
	}
	if update.done {
		return Async_Lookup_Address_Outcome{done = true, name = update.name}, .None
	}
	req := update.request
	defer async_request_destroy(&req)
	next_id, next_body, berr := async_request_begin(s, &req, state.allocator)
	if berr != .None {
		async_lookup_address_fail(state)
		return {}, berr
	}
	if serr := async_lookup_address_on_sent(state, next_id); serr != .None {
		_ = rpc.async_cancel(s, next_id)
		if len(next_body) > 0 {
			delete(next_body, state.allocator)
		}
		async_lookup_address_fail(state)
		return {}, serr
	}
	return Async_Lookup_Address_Outcome{id = next_id, body = next_body}, .None
}

// async_lookup_address_cancel cancels the pending step id on s and releases
// state-owned storage. A later response is stale.
async_lookup_address_cancel :: proc(
	s: ^rpc.Async_Session,
	state: ^Async_Lookup_Address_State,
) -> bool {
	if state == nil {
		return false
	}
	id := state.pending_id
	cancelled := false
	if id != 0 {
		cancelled = rpc.async_cancel(s, id)
	}
	async_lookup_address_abort(state)
	return cancelled
}
