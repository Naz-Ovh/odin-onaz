package client

import "base:runtime"
import rpc "onaz:chain/evm/rpc"
import signer "onaz:chain/evm/signer"
import tx "onaz:chain/evm/tx"
import types "onaz:chain/evm/types"

// Sans-I/O transaction lifecycle: fill, explicit approval, sign, submit.
// The host owns Async_Tx_State and an rpc.Async_Session, begins Send actions
// with async_tx_begin/async_tx_begin_host, reports ids with async_tx_on_sent,
// and feeds borrowed replies. The submitted hash goes to Receipt_Tracker; no
// RPC, clock, polling or callback runs here.

Async_Tx_Phase :: enum u8 {
	Idle,
	Filling,
	Beginning,
	Signing,
	Sending,
	Awaiting_Reply,
	Awaiting_Approval,
	Done,
	Failed,
	Cancelled,
}

// Async_Tx_Action_Kind names the single next host step.
Async_Tx_Action_Kind :: enum u8 {
	None,
	Send,
	Approve,
	Submitted,
	Cancelled,
}

// Async_Tx_Action is compact: no transaction is copied into it. generation
// binds Send actions to begin/on_sent/on_send_failed; approval_token binds
// Approve actions to approval_view/approve.
Async_Tx_Action :: struct {
	kind:           Async_Tx_Action_Kind,
	generation:     u64,
	approval_token: u64,
	request_id:     u64,
	method:         string,
	tx_hash:        types.Hash,
}

// Async_Tx_Reply is a borrowed terminal result, matching Adapter_Event.
// result and err stay owned by the host and are not retained.
Async_Tx_Reply :: struct {
	request_id: u64,
	result:     string,
	err:        rpc.Error,
}

// Async_Tx_State is caller-owned bounded state. Size is the largest phase
// variant (the owned request snapshot); later phases reuse the same storage.
// Zero value is idle; release with async_tx_destroy.
Async_Tx_State :: struct {
	phase:        Async_Tx_Phase,
	step:         Async_Tx_Step,
	allocator:    runtime.Allocator,
	request_id:   u64,
	generation:   u64,
	bound_chain:  u64,
	bound_signer: types.Address,
	builder_used: bool,
	data:         Async_Tx_Data,
}

// async_tx_start clones req and advances to the first RPC request or, when
// every field is already supplied, directly to the approval boundary.
@(require_results)
async_tx_start :: proc(
	c: ^Client,
	s: ^Async_Tx_State,
	req: Tx_Request,
	allocator := context.allocator,
) -> (Async_Tx_Action, Error) {
	if s == nil {
		return {}, Error(Client_Error.Invalid_Params)
	}
	if c == nil {
		return {}, Error(Client_Error.Null_Client)
	}
	#partial switch s.phase {
	case .Idle, .Done, .Failed, .Cancelled:
	case .Filling, .Beginning, .Signing, .Sending, .Awaiting_Reply, .Awaiting_Approval:
		return {}, Error(Client_Error.Invalid_Params)
	}
	addr, has_signer := client_signer_address(c)
	if !has_signer {
		return {}, Error(Client_Error.Missing_Signer)
	}
	if supplied, has := req.from.?; has && supplied != addr {
		return {}, Error(Eip1193_Error{code = EIP1193_UNAUTHORIZED, message = "Unauthorized account"})
	}
	cloned, cerr := async_tx_clone_request(req, allocator)
	if cerr != nil {
		return {}, cerr
	}
	_, chain_supplied := req.chain_id.?
	_, nonce_supplied := req.nonce.?
	async_tx_clear_data(s)
	gen := s.generation
	s^ = Async_Tx_State{
		phase        = .Filling,
		allocator    = allocator,
		generation   = gen,
		bound_signer = addr,
		data         = Async_Tx_Fill{
			req            = cloned,
			chain_supplied = chain_supplied,
			nonce_supplied = nonce_supplied,
		},
	}
	return async_tx_advance(c, s, true)
}

// async_tx_on_sent records the host session id for a begun Send action. The
// action must match and request_id must equal the nonzero id returned by
// async_tx_begin/begin_host; wrong, zero, duplicate or stale calls reject.
@(require_results)
async_tx_on_sent :: proc(s: ^Async_Tx_State, action: Async_Tx_Action, request_id: u64) -> Error {
	if !async_tx_action_matches_send(s, action) || !s.builder_used {
		return Error(Client_Error.Invalid_Params)
	}
	if request_id == 0 || s.request_id != request_id {
		return Error(Client_Error.Invalid_Params)
	}
	s.phase = .Awaiting_Reply
	async_tx_release_sent_transients(s)
	return nil
}

// async_tx_on_send_failed fails a Send action whose begin failed or whose host
// transport failed after begin. If begin returned an id, the host must cancel
// that registration itself. err is borrowed; returned Rpc_Error strings use
// the state allocator.
@(require_results)
async_tx_on_send_failed :: proc(
	s: ^Async_Tx_State,
	action: Async_Tx_Action,
	err: rpc.Error,
) -> Error {
	if !async_tx_action_matches_send(s, action) || !s.builder_used {
		return Error(Client_Error.Invalid_Params)
	}
	actual := err
	if actual == nil {
		actual = rpc.Transport_Error.Custom_Failed
	}
	owned, ok := async_tx_clone_rpc_error(actual, s.allocator)
	async_tx_mark_failed(s)
	if !ok {
		return Error(rpc.Decode_Error.Allocation_Failed)
	}
	return map_rpc_error(owned)
}

// async_tx_on_reply consumes a borrowed result for the current request id.
// Stale, duplicate and unrelated ids return Action None without side effects.
// Returned Rpc_Error strings are owned and allocated with the state allocator.
@(require_results)
async_tx_on_reply :: proc(
	c: ^Client,
	s: ^Async_Tx_State,
	reply: Async_Tx_Reply,
) -> (Async_Tx_Action, Error) {
	if s == nil {
		return {}, Error(Client_Error.Invalid_Params)
	}
	if s.phase != .Awaiting_Reply || s.request_id == 0 || reply.request_id != s.request_id {
		return {}, nil
	}
	if c == nil {
		return {}, Error(Client_Error.Null_Client)
	}
	step := s.step
	s.phase = .Filling
	s.step = .None
	s.request_id = 0
	s.builder_used = false
	if reply.err != nil {
		return async_tx_on_reply_error(c, s, step, reply.err)
	}
	return async_tx_on_reply_result(c, s, step, reply.result)
}

@(private, require_results)
async_tx_on_reply_error :: proc(
	c: ^Client,
	s: ^Async_Tx_State,
	step: Async_Tx_Step,
	err: rpc.Error,
) -> (Async_Tx_Action, Error) {
	if step == .Max_Priority {
		return async_tx_priority_fallback(c, s, err)
	}
	if step == .Priority_Fallback_Probe {
		return async_tx_fail_saved_error(s)
	}
	if step == .Fee_Probe {
		if f, ok := &s.data.(Async_Tx_Fill); ok {
			if _, has_kind := f.req.kind.?; !has_kind && async_tx_rpc_method_not_found(err) {
				f.probe = Fee_Probe{probed = true}
				return async_tx_advance(c, s, false)
			}
		}
	}
	return async_tx_fail_reply_error(s, err)
}

@(private, require_results)
async_tx_on_reply_result :: proc(
	c: ^Client,
	s: ^Async_Tx_State,
	step: Async_Tx_Step,
	raw_result: string,
) -> (Async_Tx_Action, Error) {
	switch step {
	case .Chain_Fill:
		id, derr := async_tx_decode_result_u64(raw_result, s.allocator)
		if derr != nil {
			return async_tx_fail_owned_rpc(s, derr)
		}
		f, ok := &s.data.(Async_Tx_Fill)
		if !ok {
			return async_tx_fail(s, Error(Client_Error.Internal))
		}
		f.req.chain_id = id
		c.chain_id = id
		return async_tx_advance(c, s, true)
	case .Fee_Probe:
		f, ok := &s.data.(Async_Tx_Fill)
		if !ok {
			return async_tx_fail(s, Error(Client_Error.Internal))
		}
		probe, derr := async_tx_decode_fee_probe(raw_result, s.allocator)
		if derr != nil {
			return async_tx_fail_owned_rpc(s, derr)
		}
		f.probe = probe
		return async_tx_advance(c, s, false)
	case .Priority_Fallback_Probe:
		return async_tx_priority_probe_reply(c, s, raw_result)
	case .Nonce:
		v, derr := async_tx_decode_result_u64(raw_result, s.allocator)
		if derr != nil {
			return async_tx_fail_owned_rpc(s, derr)
		}
		f, ok := &s.data.(Async_Tx_Fill)
		if !ok {
			return async_tx_fail(s, Error(Client_Error.Internal))
		}
		f.req.nonce = v
		return async_tx_advance(c, s, false)
	case .Gas_Estimate:
		v, derr := async_tx_decode_result_u64(raw_result, s.allocator)
		if derr != nil {
			return async_tx_fail_owned_rpc(s, derr)
		}
		f, ok := &s.data.(Async_Tx_Fill)
		if !ok {
			return async_tx_fail(s, Error(Client_Error.Internal))
		}
		f.req.gas_limit = v
		return async_tx_advance(c, s, false)
	case .Gas_Price:
		v, derr := async_tx_decode_result_u256(raw_result, s.allocator)
		if derr != nil {
			return async_tx_fail_owned_rpc(s, derr)
		}
		f, ok := &s.data.(Async_Tx_Fill)
		if !ok {
			return async_tx_fail(s, Error(Client_Error.Internal))
		}
		f.req.gas_price = v
		return async_tx_advance(c, s, false)
	case .Max_Priority:
		v, derr := async_tx_decode_result_u256(raw_result, s.allocator)
		if derr != nil {
			return async_tx_fail_owned_rpc(s, derr)
		}
		f, ok := &s.data.(Async_Tx_Fill)
		if !ok {
			return async_tx_fail(s, Error(Client_Error.Internal))
		}
		return async_tx_assign_fetched_priority(c, s, f, v)
	case .Verify_Chain:
		v, derr := async_tx_decode_result_u64(raw_result, s.allocator)
		if derr != nil {
			return async_tx_fail_owned_rpc(s, derr)
		}
		return async_tx_verify_reply(c, s, v)
	case .Send_Raw:
		hash, derr := async_tx_decode_result_hash(raw_result, s.allocator)
		if derr != nil {
			return async_tx_fail_owned_rpc(s, derr)
		}
		async_tx_clear_data(s)
		s.phase = .Done
		s.step = .None
		return Async_Tx_Action{kind = .Submitted, generation = s.generation, tx_hash = hash}, nil
	case .None:
		return async_tx_fail(s, Error(Client_Error.Internal))
	}
	return async_tx_fail(s, Error(Client_Error.Internal))
}

@(private, require_results)
async_tx_priority_fallback :: proc(
	c: ^Client,
	s: ^Async_Tx_State,
	borrowed_err: rpc.Error,
) -> (Async_Tx_Action, Error) {
	f, ok := &s.data.(Async_Tx_Fill)
	if !ok {
		return async_tx_fail(s, Error(Client_Error.Internal))
	}
	if f.probe.probed {
		if f.probe.has_reward {
			return async_tx_assign_fetched_priority(c, s, f, f.probe.reward)
		}
		return async_tx_fail_reply_error(s, borrowed_err)
	}
	owned, cloned := async_tx_clone_rpc_error(borrowed_err, s.allocator)
	if !cloned {
		return async_tx_fail(s, Error(rpc.Decode_Error.Allocation_Failed))
	}
	f.saved_error = owned
	return async_tx_send_action(s, .Priority_Fallback_Probe), nil
}

@(private, require_results)
async_tx_priority_probe_reply :: proc(
	c: ^Client,
	s: ^Async_Tx_State,
	raw_result: string,
) -> (Async_Tx_Action, Error) {
	f, ok := &s.data.(Async_Tx_Fill)
	if !ok || f.saved_error == nil {
		return async_tx_fail(s, Error(Client_Error.Internal))
	}
	probe, derr := async_tx_decode_fee_probe(raw_result, s.allocator)
	if derr != nil {
		err_copy := derr
		rpc.error_destroy(&err_copy, s.allocator)
		return async_tx_fail_saved_error(s)
	}
	f.probe = probe
	if f.probe.has_reward {
		rpc.error_destroy(&f.saved_error, s.allocator)
		f.saved_error = nil
		return async_tx_assign_fetched_priority(c, s, f, f.probe.reward)
	}
	return async_tx_fail_saved_error(s)
}

@(private, require_results)
async_tx_verify_reply :: proc(
	c: ^Client,
	s: ^Async_Tx_State,
	actual_chain: u64,
) -> (Async_Tx_Action, Error) {
	if actual_chain != s.bound_chain {
		return async_tx_fail(s, Error(Eip1193_Error{
			code    = EIP1193_INVALID_PARAMS,
			message = "Chain changed",
		}))
	}
	ap, ok := &s.data.(Async_Tx_Approval)
	if !ok {
		return async_tx_fail(s, Error(Client_Error.Internal))
	}
	if !async_tx_maybe_u64_equal(ap.cached_chain, c.chain_id) {
		return async_tx_fail(s, Error(Eip1193_Error{
			code    = EIP1193_INVALID_PARAMS,
			message = "Chain changed",
		}))
	}
	addr, has_signer := client_signer_address(c)
	if !has_signer || addr != s.bound_signer {
		return async_tx_fail(s, Error(Eip1193_Error{
			code    = EIP1193_UNAUTHORIZED,
			message = "Unauthorized",
		}))
	}
	// Signing phase makes reentrant cancel/destroy from external signer
	// callbacks return without touching ap.tx slices while they are in use.
	s.phase = .Signing
	signer_ptr := &c.signer.?
	signed, serr := signer.signer_sign_tx(signer_ptr, ap.tx, s.allocator)
	if serr != .None {
		return async_tx_fail(s, Error(serr))
	}
	if !async_tx_maybe_u64_equal(ap.cached_chain, c.chain_id) {
		return async_tx_fail(s, Error(Eip1193_Error{
			code    = EIP1193_INVALID_PARAMS,
			message = "Chain changed",
		}))
	}
	raw, eerr := tx.signed_tx_encode(signed, s.allocator)
	if eerr != .None {
		return async_tx_fail(s, Error(eerr))
	}
	tx.tx_destroy(&ap.tx, s.allocator)
	s.data = Async_Tx_Send{raw = raw}
	c.chain_id = actual_chain
	return async_tx_send_action(s, .Send_Raw), nil
}

// async_tx_approval_view returns the exact filled transaction view while
// the token matches the pending approval. Slices alias state storage, are
// borrowed read-only (treat them as immutable), and expire at the next state
// call or async_tx_approve.
@(require_results)
async_tx_approval_view :: proc(s: ^Async_Tx_State, approval_token: u64) -> (Tx_Request, bool) {
	if s == nil || s.phase != .Awaiting_Approval || s.generation != approval_token {
		return {}, false
	}
	ap, ok := &s.data.(Async_Tx_Approval)
	if !ok {
		return {}, false
	}
	return tx_request_from_filled(ap.tx, s.bound_signer), true
}

// async_tx_approve consumes the approval token. Rejection cancels; approval
// rechecks signer and then verifies the live chain asynchronously before
// signing the already-filled transaction. Stale tokens are rejected.
@(require_results)
async_tx_approve :: proc(
	c: ^Client,
	s: ^Async_Tx_State,
	approval_token: u64,
	approved: bool,
) -> (Async_Tx_Action, Error) {
	if s == nil || s.phase != .Awaiting_Approval || s.generation != approval_token {
		return {}, Error(Client_Error.Invalid_Params)
	}
	if !approved {
		async_tx_clear_data(s)
		s.phase = .Cancelled
		s.step = .None
		s.request_id = 0
		s.builder_used = false
		s.generation += 1
		return Async_Tx_Action{kind = .Cancelled, generation = s.generation}, nil
	}
	if c == nil {
		return {}, Error(Client_Error.Null_Client)
	}
	addr, has_signer := client_signer_address(c)
	if !has_signer || addr != s.bound_signer {
		return async_tx_fail(s, Error(Eip1193_Error{
			code    = EIP1193_UNAUTHORIZED,
			message = "Unauthorized",
		}))
	}
	ap, ok := &s.data.(Async_Tx_Approval)
	if !ok {
		return async_tx_fail(s, Error(Client_Error.Internal))
	}
	if cached, has := c.chain_id.?; has && cached != s.bound_chain {
		return async_tx_fail(s, Error(Eip1193_Error{
			code    = EIP1193_INVALID_PARAMS,
			message = "Chain changed",
		}))
	}
	ap.cached_chain = c.chain_id
	return async_tx_send_action(s, .Verify_Chain), nil
}

// async_tx_cancel abandons active work and invalidates any approval token or
// pending id. request_id in the Cancelled action tells the host which
// session id to cancel; a reply delivered later is stale.
@(require_results)
async_tx_cancel :: proc(s: ^Async_Tx_State) -> (Async_Tx_Action, Error) {
	if s == nil {
		return {}, Error(Client_Error.Invalid_Params)
	}
	if s.phase == .Signing || s.phase == .Beginning {
		return {}, Error(Client_Error.Invalid_Params)
	}
	#partial switch s.phase {
	case .Idle, .Done, .Failed, .Cancelled:
		return {}, nil
	case .Filling, .Sending, .Awaiting_Reply, .Awaiting_Approval:
	}
	request_id: u64
	if s.phase == .Awaiting_Reply || s.phase == .Sending {
		request_id = s.request_id
	}
	async_tx_clear_data(s)
	s.phase = .Cancelled
	s.step = .None
	s.request_id = 0
	s.builder_used = false
	s.generation += 1
	return Async_Tx_Action{kind = .Cancelled, request_id = request_id, generation = s.generation}, nil
}

// async_tx_destroy releases owned request, transaction or raw bytes and zeroes
// phase/data while bumping generation so old actions never match a reused
// state. It is a no-op while an external signer or host begin callback is
// running. The host still owns its session and must cancel any outstanding id.
async_tx_destroy :: proc(s: ^Async_Tx_State) {
	if s == nil || s.phase == .Signing || s.phase == .Beginning {
		return
	}
	gen := s.generation
	async_tx_clear_data(s)
	s^ = Async_Tx_State{generation = gen + 1}
}
