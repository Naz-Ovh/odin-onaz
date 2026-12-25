package wallet_calls

import client "onaz:chain/evm/client"
import rpc "onaz:chain/evm/rpc"
import "base:runtime"

// Forwarded client request and step helpers for Async_Router_State.

@(private, require_results)
async_router_client_terminal :: proc(phase: client.Async_Wallet_Phase) -> bool {
	switch phase {
	case .Done, .Failed, .Cancelled, .Unknown, .Idle:
		return true
	case .Sending, .Awaiting_Reply, .Awaiting_Approval, .Signing, .Working, .Awaiting_Recovery:
		return false
	}
	return false
}

@(private, require_results)
async_router_phase_from_client :: proc(phase: client.Async_Wallet_Phase) -> Async_Router_Phase {
	switch phase {
	case .Done: return .Done
	case .Cancelled: return .Cancelled
	case .Unknown: return .Unknown
	case .Failed: return .Failed
	case .Idle: return .Idle
	case .Sending, .Awaiting_Reply, .Awaiting_Approval, .Signing, .Working, .Awaiting_Recovery:
	}
	return .Failed
}

@(private, require_results)
async_router_from_client :: proc(
	s: ^Async_Router_State,
	a: client.Async_Wallet_Action,
) -> Async_Router_Action {
	kind: Async_Router_Action_Kind
	switch a.kind {
	case .None: kind = .None
	case .Send: kind = .Send
	case .Approve: kind = .Approve
	case .Prepare: kind = .Prepare
	case .Done: kind = .Done
	case .Cancelled: kind = .Cancelled
	case .Unknown: kind = .Unknown
	}
	out := Async_Router_Action{
		kind               = kind,
		generation         = a.generation,
		approval_token     = a.approval_token,
		prepare_generation = a.prepare_generation,
		request_id         = a.request_id,
		method             = a.method,
		target             = a.target,
		result             = a.result,
		tx_hash            = a.tx_hash,
		attempt            = a.attempt,
	}
	s.generation = a.generation
	s.approval_token = a.approval_token
	return out
}

@(private, require_results)
async_router_after_client :: proc(
	s: ^Async_Router_State,
	a: client.Async_Wallet_Action,
	err: client.Error,
) -> (Async_Router_Action, client.Error) {
	if a.kind == .None {
		if err != nil && async_router_client_terminal(s.inner.phase) {
			phase := async_router_phase_from_client(s.inner.phase)
			gen := s.generation
			async_router_clear(s)
			s.phase = phase
			s.generation = gen
		}
		return {}, err
	}
	out := async_router_from_client(s, a)
	if err != nil {
		phase: Async_Router_Phase
		switch a.kind {
		case .Cancelled: phase = .Cancelled
		case .Unknown: phase = .Unknown
		case .None, .Send, .Approve, .Prepare, .Done:
			phase = async_router_phase_from_client(s.inner.phase)
		}
		gen := out.generation
		async_router_clear(s)
		s.phase = phase
		s.generation = gen
		return out, err
	}
	switch a.kind {
	case .None:
	case .Send:
		s.inner_action = a
		s.phase = .Sending
	case .Approve:
		s.inner_action = a
		s.phase = .Awaiting_Approval
	case .Prepare:
		s.inner_action = a
		s.phase = .Awaiting_Recovery
	case .Done:
		async_router_clear(s)
		s.phase = .Done
		s.generation = a.generation
	case .Cancelled:
		async_router_clear(s)
		s.phase = .Cancelled
		s.generation = a.generation
	case .Unknown:
		async_router_clear(s)
		s.phase = .Unknown
		s.generation = a.generation
	}
	return out, nil
}

@(private, require_results)
async_router_origin :: proc(s: ^Async_Router_State) -> string {
	if s.kind == .Client {
		return s.inner.caller.origin
	}
	return s.origin_owned
}

// async_router_approval_view returns the exact borrowed approval content for
// the pending Approve token, either a client request or an EIP-5792 batch.
@(require_results)
async_router_approval_view :: proc(
	s: ^Async_Router_State,
	approval_token: u64,
) -> (Async_Router_Approval_View, bool) {
	if s == nil || s.phase != .Awaiting_Approval || approval_token == 0 ||
		approval_token != s.approval_token {
		return {}, false
	}
	if s.kind == .Client {
		req, ok := client.async_wallet_approval_view(&s.inner, approval_token)
		if !ok {
			return {}, false
		}
		return Async_Router_Approval_View{kind = .Request, request = req}, true
	}
	if s.kind == .Send_Calls {
		return Async_Router_Approval_View{kind = .Batch, batch = s.wc_state.view}, true
	}
	return {}, false
}

// async_router_begin builds a native RPC request for a forwarded Send action.
@(require_results)
async_router_begin :: proc(
	router: ^Router,
	s: ^Async_Router_State,
	action: Async_Router_Action,
	session: ^rpc.Async_Session,
	allocator := context.allocator,
) -> (u64, []u8, client.Error) {
	if s == nil || router == nil || s.kind != .Client || action.kind != .Send ||
		action.generation != s.inner_action.generation {
		return 0, nil, client.Error(client.Client_Error.Invalid_Params)
	}
	id, body, err := client.async_wallet_begin(router.client, &s.inner, s.inner_action, session, allocator)
	if err == nil {
		s.request_id = id
	}
	return id, body, err
}

// async_router_begin_host builds a browser-adapter request for a Send action.
@(require_results)
async_router_begin_host :: proc(
	router: ^Router,
	s: ^Async_Router_State,
	action: Async_Router_Action,
	begin: client.Async_Wallet_Host_Begin_Proc,
	begin_user: rawptr,
) -> (u64, client.Error) {
	if s == nil || router == nil || s.kind != .Client || action.kind != .Send ||
		action.generation != s.inner_action.generation {
		return 0, client.Error(client.Client_Error.Invalid_Params)
	}
	id, err := client.async_wallet_begin_host(router.client, &s.inner, s.inner_action, begin, begin_user)
	if err == nil {
		s.request_id = id
	}
	return id, err
}

// async_router_on_sent binds a begun Send action to its host id.
@(require_results)
async_router_on_sent :: proc(
	s: ^Async_Router_State,
	action: Async_Router_Action,
	request_id: u64,
) -> client.Error {
	if s == nil || s.kind != .Client || action.kind != .Send ||
		action.generation != s.inner_action.generation {
		return client.Error(client.Client_Error.Invalid_Params)
	}
	if err := client.async_wallet_on_sent(&s.inner, s.inner_action, request_id); err != nil {
		return err
	}
	s.request_id = request_id
	s.phase = .Awaiting_Reply
	return nil
}

// async_router_on_send_failed reports a failed Send for a forwarded request.
@(require_results)
async_router_on_send_failed :: proc(
	router: ^Router,
	s: ^Async_Router_State,
	action: Async_Router_Action,
	err: rpc.Error,
) -> (Async_Router_Action, client.Error) {
	if s == nil || router == nil || s.kind != .Client || action.kind != .Send ||
		action.generation != s.inner_action.generation {
		return {}, client.Error(client.Client_Error.Invalid_Params)
	}
	a, out_err := client.async_wallet_on_send_failed(router.client, &s.inner, s.inner_action, err)
	return async_router_after_client(s, a, out_err)
}

// async_router_on_reply feeds one reply for a forwarded request.
@(require_results)
async_router_on_reply :: proc(
	router: ^Router,
	s: ^Async_Router_State,
	reply: Async_Router_Reply,
) -> (Async_Router_Action, client.Error) {
	if s == nil {
		return {}, client.Error(client.Client_Error.Invalid_Params)
	}
	if s.kind != .Client {
		return {}, nil
	}
	a, err := client.async_wallet_on_reply(router.client, &s.inner, reply)
	return async_router_after_client(s, a, err)
}

// async_router_recovery_register_save registers a durable save for a Prepare.
@(require_results)
async_router_recovery_register_save :: proc(
	router: ^Router,
	s: ^Async_Router_State,
	save: client.Async_Tx_Recovery_Save,
) -> client.Error {
	if s == nil || router == nil || s.kind != .Client || s.phase != .Awaiting_Recovery {
		return client.Error(client.Client_Error.Invalid_Params)
	}
	return client.async_wallet_recovery_register_save(router.client, &s.inner, save)
}

// async_router_recovery_arm consumes the commit proof and returns the raw Send.
@(require_results)
async_router_recovery_arm :: proc(
	router: ^Router,
	s: ^Async_Router_State,
	commit: client.Async_Tx_Recovery_Commit,
) -> (Async_Router_Action, client.Error) {
	if s == nil || router == nil || s.kind != .Client || s.phase != .Awaiting_Recovery {
		return {}, client.Error(client.Client_Error.Invalid_Params)
	}
	a, err := client.async_wallet_recovery_arm(router.client, &s.inner, commit)
	return async_router_after_client(s, a, err)
}

@(private, require_results)
clone_router_string :: proc(s: string, allocator: runtime.Allocator) -> (string, client.Error) {
	if len(s) == 0 {
		return "", nil
	}
	out, err := make([]u8, len(s), allocator)
	if err != nil {
		return "", client.Error(client.Client_Error.Alloc_Failed)
	}
	copy(out, transmute([]u8)s)
	return string(out), nil
}

// async_router_start_recovery starts a forwarded request with the client
// crash-recovery gate bound to an embedded eth_sendTransaction state.
@(require_results)
async_router_start_recovery :: proc(
	router: ^Router,
	s: ^Async_Router_State,
	caller: client.Wallet_Caller,
	method: string,
	params_json: string,
	recovery: ^client.Async_Tx_Recovery_State,
	scratch: client.Async_Tx_Recovery_Scratch,
	allocator := context.allocator,
) -> (Async_Router_Action, client.Error) {
	if s == nil || router == nil || router.client == nil {
		return {}, client.Error(client.Client_Error.Null_Client)
	}
	if recovery == nil || s.busy || !async_router_reusable(s.phase) {
		return {}, client.Error(client.Client_Error.Invalid_Params)
	}
	async_router_clear(s)
	gen := s.generation
	s^ = Async_Router_State{phase = .Working, allocator = allocator, generation = gen}
	s.kind = .Client
	action, err := client.async_wallet_start_recovery(
		router.client, &s.inner, caller, method, params_json, recovery, scratch, allocator,
	)
	return async_router_after_client(s, action, err)
}
