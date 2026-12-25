package wallet_calls

import "base:runtime"
import client "onaz:chain/evm/client"
import eip5792 "onaz:chain/evm/eip5792"
import rpc "onaz:chain/evm/rpc"
import types "onaz:chain/evm/types"

// Sans-I/O asynchronous wallet request router for browser wallets. It handles
// the four EIP-5792 methods and forwards every other method to the client
// async EIP-1193 state. Steps are Send, Approve, Submit, Done, Cancelled,
// Unknown or (with recovery) Prepare.

Async_Router_Phase :: enum u8 {
	Idle,
	Sending,
	Awaiting_Reply,
	Awaiting_Approval,
	Awaiting_Submit,
	Awaiting_Recovery,
	Working,
	Done,
	Failed,
	Cancelled,
	Unknown,
}

Async_Router_Kind :: enum u8 {
	None,
	Client,
	Send_Calls,
	Get_Capabilities,
	Get_Calls_Status,
	Show_Calls_Status,
}

Async_Router_Action_Kind :: enum u8 {
	None,
	Send,
	Approve,
	Submit,
	Prepare,
	Done,
	Cancelled,
	Unknown,
}

Async_Router_Action :: struct {
	kind:               Async_Router_Action_Kind,
	generation:         u64,
	approval_token:     u64,
	prepare_generation: u64,
	request_id:         u64,
	method:             string,
	target:             ^rpc.Client,
	batch_id:           string,
	batch:              Batch_View,
	result:             string,
	tx_hash:            types.Hash,
	attempt:            client.Async_Tx_Attempt,
}

Async_Router_Reply :: client.Async_Wallet_Reply

Async_Router_Outcome_Kind :: enum u8 {
	Cancelled,
	Unknown,
}

// Async_Router_Outcome reports one aborted table request. batch_id is owned
// when non-empty (delete with the table allocator); tx_hash is set for
// Unknown raw sends; request_id is the host id to abort, if any.
Async_Router_Outcome :: struct {
	id:         Async_Router_Request_Id,
	kind:       Async_Router_Outcome_Kind,
	tx_hash:    types.Hash,
	batch_id:   string,
	request_id: u64,
}

Async_Router_Approval_Kind :: enum u8 {
	None,
	Request,
	Batch,
}

Async_Router_Approval_View :: struct {
	kind:    Async_Router_Approval_Kind,
	request: client.Approval_Request,
	batch:   Batch_View,
}

// Async_Router_State is caller-owned state for one forwarded or 5792 request.
// Zero value is idle; start pins allocator and destroy releases it.
Async_Router_State :: struct {
	phase:          Async_Router_Phase,
	kind:           Async_Router_Kind,
	allocator:      runtime.Allocator,
	caller:         client.Wallet_Caller,
	origin_owned:   string,
	inner:          client.Async_Wallet_State,
	inner_action:   client.Async_Wallet_Action,
	wc_state:       Wc_Send_State,
	result_json:    string,
	request_id:     u64,
	generation:     u64,
	approval_token: u64,
	busy:           bool,
}

@(private, require_results)
async_router_reusable :: proc(phase: Async_Router_Phase) -> bool {
	switch phase {
	case .Idle, .Done, .Failed, .Cancelled, .Unknown:
		return true
	case .Sending, .Awaiting_Reply, .Awaiting_Approval, .Awaiting_Submit, .Awaiting_Recovery, .Working:
		return false
	}
	return false
}

@(private)
async_router_clear :: proc(s: ^Async_Router_State) {
	if s == nil {
		return
	}
	alloc := s.allocator
	client.async_wallet_destroy(&s.inner)
	s.inner = {}
	if s.kind == .Send_Calls {
		wc_send_state_destroy(&s.wc_state, alloc)
	}
	if len(s.origin_owned) > 0 {
		delete(s.origin_owned, alloc)
	}
	if len(s.result_json) > 0 {
		delete(s.result_json, alloc)
	}
	s.origin_owned = ""
	s.result_json = ""
	s.caller = {}
	s.inner_action = {}
	s.request_id = 0
	s.approval_token = 0
}

@(private, require_results)
async_router_finish_done :: proc(s: ^Async_Router_State, result: string) -> (Async_Router_Action, client.Error) {
	act := Async_Router_Action{kind = .Done, generation = s.generation, result = result}
	phase := Async_Router_Phase.Done
	gen := s.generation
	async_router_clear(s)
	s.phase = phase
	s.generation = gen
	return act, nil
}

@(private, require_results)
async_router_finish_cancelled :: proc(s: ^Async_Router_State, request_id: u64) -> (Async_Router_Action, client.Error) {
	s.generation += 1
	act := Async_Router_Action{kind = .Cancelled, generation = s.generation, request_id = request_id}
	async_router_clear(s)
	s.phase = .Cancelled
	return act, nil
}

@(private, require_results)
async_router_fail :: proc(s: ^Async_Router_State, err: client.Error) -> (Async_Router_Action, client.Error) {
	s.generation += 1
	async_router_clear(s)
	s.phase = .Failed
	return {}, err
}

@(private, require_results)
async_router_start_impl :: proc(
	router: ^Router,
	s: ^Async_Router_State,
	caller: client.Wallet_Caller,
	method: string,
	params_json: string,
	allocator: runtime.Allocator,
) -> (Async_Router_Action, client.Error) {
	if s == nil || router == nil || router.client == nil {
		return {}, client.Error(client.Client_Error.Null_Client)
	}
	if s.busy || !async_router_reusable(s.phase) {
		return {}, client.Error(client.Client_Error.Invalid_Params)
	}
	async_router_clear(s)
	gen := s.generation
	s^ = Async_Router_State{phase = .Working, allocator = allocator, generation = gen}
	switch method {
	case client.WALLET_GET_CAPABILITIES_METHOD:
		s.kind = .Get_Capabilities
		out, err := wc_get_capabilities_result(router, caller, params_json, allocator)
		if err != nil { return async_router_fail(s, err) }
		return async_router_finish_done(s, out)
	case eip5792.WALLET_GET_CALLS_STATUS_METHOD:
		s.kind = .Get_Calls_Status
		out, err := wc_get_calls_status_result(router, caller, params_json, allocator)
		if err != nil { return async_router_fail(s, err) }
		return async_router_finish_done(s, out)
	case eip5792.WALLET_SHOW_CALLS_STATUS_METHOD:
		s.kind = .Show_Calls_Status
		out, err := wc_show_calls_status_result(router, caller, params_json, allocator)
		if err != nil { return async_router_fail(s, err) }
		return async_router_finish_done(s, out)
	case eip5792.WALLET_SEND_CALLS_METHOD:
		s.kind = .Send_Calls
		if !wc_caller_valid(caller) {
			return async_router_fail(s, wc_unauthorized())
		}
		origin_clone, oerr := clone_router_string(caller.origin, allocator)
		if oerr != nil { return async_router_fail(s, oerr) }
		s.origin_owned = origin_clone
		s.caller = client.Wallet_Caller{origin = origin_clone, permissions = caller.permissions}
		st, st_err := wc_send_calls_pre_approve(router, s.caller, params_json, allocator)
		if st_err != nil { return async_router_fail(s, st_err) }
		s.wc_state = st
		s.generation += 1
		s.approval_token = s.generation
		s.phase = .Awaiting_Approval
		return Async_Router_Action{
			kind           = .Approve,
			generation     = s.generation,
			approval_token = s.approval_token,
			method         = eip5792.WALLET_SEND_CALLS_METHOD,
			batch          = s.wc_state.view,
		}, nil
	}
	// Forward every other method unchanged to the client async router.
	s.kind = .Client
	action, err := client.async_wallet_start(router.client, &s.inner, caller, method, params_json, allocator)
	return async_router_after_client(s, action, err)
}

// async_router_start begins one origin-bound wallet request.
@(require_results)
async_router_start :: proc(
	router: ^Router,
	s: ^Async_Router_State,
	caller: client.Wallet_Caller,
	method: string,
	params_json: string,
	allocator := context.allocator,
) -> (Async_Router_Action, client.Error) {
	return async_router_start_impl(router, s, caller, method, params_json, allocator)
}

// async_router_approve consumes the approval token. SendCalls approval
// registers Pending once and returns the Submit step.
@(require_results)
async_router_approve :: proc(
	router: ^Router,
	s: ^Async_Router_State,
	approval_token: u64,
	approved: bool,
) -> (Async_Router_Action, client.Error) {
	if s == nil || router == nil || s.busy || s.phase != .Awaiting_Approval ||
		s.approval_token == 0 || approval_token != s.approval_token {
		return {}, client.Error(client.Client_Error.Invalid_Params)
	}
	if s.kind == .Client {
		a, err := client.async_wallet_approve(router.client, &s.inner, approval_token, approved)
		return async_router_after_client(s, a, err)
	}
	if s.kind != .Send_Calls {
		return {}, client.Error(client.Client_Error.Invalid_Params)
	}
	s.busy = true
	defer s.busy = false
	if !approved {
		act, _ := async_router_finish_cancelled(s, 0)
		return act, wc_user_rejected()
	}
	result_json, post_err := wc_send_calls_post_approve(router, s.caller, &s.wc_state, s.allocator)
	if post_err != nil {
		return async_router_fail(s, post_err)
	}
	id, has_id := s.wc_state.req.id.?
	if !has_id || len(id) == 0 {
		delete(result_json, s.allocator)
		return async_router_fail(s, wc_internal())
	}
	s.result_json = result_json
	s.generation += 1
	s.approval_token = 0
	s.phase = .Awaiting_Submit
	return Async_Router_Action{
		kind       = .Submit,
		generation = s.generation,
		method     = eip5792.WALLET_SEND_CALLS_METHOD,
		batch_id   = id,
		batch      = s.wc_state.view,
	}, nil
}

// async_router_on_submit reports the host submit outcome for a Send step.
@(require_results)
async_router_on_submit :: proc(
	router: ^Router,
	s: ^Async_Router_State,
	action: Async_Router_Action,
	submit_result: Submit_Result,
) -> (Async_Router_Action, client.Error) {
	if s == nil || router == nil || s.kind != .Send_Calls || s.phase != .Awaiting_Submit ||
		action.kind != .Submit || action.generation != s.generation {
		return {}, client.Error(client.Client_Error.Invalid_Params)
	}
	id, _ := s.wc_state.req.id.?
	result_json := s.result_json
	s.result_json = ""
	out, err := wc_send_calls_submit_result(router, s.caller, id, result_json, submit_result, s.allocator)
	if err != nil {
		return async_router_fail(s, err)
	}
	return async_router_finish_done(s, out)
}

@(private, require_results)
async_router_clone_batch_id :: proc(s: ^Async_Router_State) -> (string, client.Error) {
	id, has := s.wc_state.req.id.?
	if !has || len(id) == 0 {
		return "", nil
	}
	return clone_router_string(id, s.allocator)
}

@(private, require_results)
async_router_finish_submit_unknown :: proc(s: ^Async_Router_State) -> (Async_Router_Action, client.Error) {
	batch_id, berr := async_router_clone_batch_id(s)
	if berr != nil {
		return {}, berr
	}
	s.generation += 1
	act := Async_Router_Action{
		kind       = .Unknown,
		generation = s.generation,
		method     = eip5792.WALLET_SEND_CALLS_METHOD,
		batch_id   = batch_id,
	}
	gen := s.generation
	async_router_clear(s)
	s.phase = .Unknown
	s.generation = gen
	return act, nil
}

// async_router_cancel abandons state and releases all owned memory. A batch
// already at Submit returns Unknown with its owned batch_id; a begun raw send
// returns Unknown with its tx hash.
@(require_results)
async_router_cancel :: proc(s: ^Async_Router_State) -> (Async_Router_Action, client.Error) {
	if s == nil {
		return {}, client.Error(client.Client_Error.Invalid_Params)
	}
	if s.busy {
		return {}, client.Error(client.Client_Error.Invalid_Params)
	}
	switch s.phase {
	case .Idle, .Done, .Failed, .Cancelled, .Unknown:
		return {}, nil
	case .Sending, .Awaiting_Reply, .Awaiting_Approval, .Awaiting_Submit, .Awaiting_Recovery, .Working:
	}
	if s.kind == .Client {
		a, err := client.async_wallet_cancel(&s.inner)
		if err != nil {
			return {}, err
		}
		if a.kind == .None {
			return {}, nil
		}
		request_id := s.request_id
		if a.request_id != 0 {
			request_id = a.request_id
		}
		out := async_router_from_client(s, a)
		out.request_id = request_id
		phase := Async_Router_Phase.Cancelled
		if a.kind == .Unknown {
			phase = .Unknown
		}
		async_router_clear(s)
		s.phase = phase
		s.generation = a.generation
		return out, nil
	}
	if s.kind == .Send_Calls && s.phase == .Awaiting_Submit {
		return async_router_finish_submit_unknown(s)
	}
	request_id := s.request_id if (s.phase == .Awaiting_Reply || s.phase == .Sending) else u64(0)
	return async_router_finish_cancelled(s, request_id)
}

// async_router_destroy_outcome releases one state and optionally reports a
// Submit batch as Unknown; returns false while a callback is active.
async_router_destroy_outcome :: proc(s: ^Async_Router_State, outcome: ^Async_Router_Outcome) -> bool {
	if s == nil || s.busy || s.inner.busy {
		return false
	}
	if outcome != nil && s.kind == .Send_Calls && s.phase == .Awaiting_Submit {
		batch_id, berr := async_router_clone_batch_id(s)
		if berr != nil {
			return false
		}
		outcome^ = Async_Router_Outcome{
			kind   = .Unknown,
			batch_id = batch_id,
			request_id = s.request_id,
		}
		gen := s.generation + 1
		async_router_clear(s)
		s^ = Async_Router_State{phase = .Unknown, generation = gen}
		return true
	}
	if outcome != nil {
		action, err := async_router_cancel(s)
		if err != nil {
			e := err
			client.error_destroy(&e, s.allocator)
			return false
		}
		if action.kind != .None {
			outcome^ = Async_Router_Outcome{
				kind       = .Unknown if action.kind == .Unknown else .Cancelled,
				tx_hash    = action.tx_hash,
				batch_id   = action.batch_id,
				request_id = action.request_id,
			}
		}
		return true
	}
	gen := s.generation
	async_router_clear(s)
	s^ = Async_Router_State{generation = gen + 1}
	return true
}

// async_router_destroy releases all owned state and zeroes it.
async_router_destroy :: proc(s: ^Async_Router_State) {
	_ = async_router_destroy_outcome(s, nil)
}

