package client

import rpc "onaz:chain/evm/rpc"
import types "onaz:chain/evm/types"

@(private, require_results)
async_wallet_chain_changed :: proc() -> Error {
	return Error(Eip1193_Error{code = EIP1193_INVALID_PARAMS, message = "Chain changed"})
}

@(private, require_results)
async_wallet_reply_raw_unknown :: proc(
	s: ^Async_Wallet_State,
	host_id: u64,
	err: Error,
) -> (Async_Wallet_Action, Error) {
	hash: types.Hash
	if d, ok := &s.data.(Async_Wallet_Send_Data); ok {
		hash = d.raw_hash
	}
	return async_wallet_finish_unknown(s, hash, host_id, err)
}

@(private, require_results)
async_wallet_reply_recovery :: proc(
	c: ^Client,
	s: ^Async_Wallet_State,
	reply: Async_Wallet_Reply,
	host_id: u64,
) -> (Async_Wallet_Action, Error) {
	ev, rerr := async_tx_recovery_on_reply(c, s.recovery, s.caller, Async_Tx_Reply{
		request_id = reply.request_id,
		result     = reply.result,
		err        = reply.err,
	})
	hash: types.Hash
	raw_begun := false
	if d, ok := &s.data.(Async_Wallet_Send_Data); ok {
		hash = d.raw_hash
		raw_begun = d.raw_begun
	}
	// A transaction that may already be on the network never ends as Failed.
	if rerr != nil && raw_begun {
		return async_wallet_finish_unknown(s, hash, host_id, rerr)
	}
	switch ev.kind {
	case .None:
		if rerr != nil {
			return async_wallet_fail(s, rerr)
		}
		return async_wallet_ok(s, .Sending, Async_Wallet_Action{kind = .None})
	case .Action:
		if rerr != nil {
			return async_wallet_fail(s, rerr)
		}
		return async_wallet_map_tx_action(c, s, ev.action)
	case .Prepare:
		s.phase = .Awaiting_Recovery
		s.step = .None
		s.request_id = 0
		s.begun = false
		s.generation += 1
		return Async_Wallet_Action{
			kind               = .Prepare,
			generation         = s.generation,
			prepare_generation = ev.prepare_generation,
			attempt            = ev.attempt,
			method             = "eth_sendRawTransaction",
			target             = &c.rpc,
		}, nil
	case .Submitted:
		submitted := ev.action.tx_hash
		if submitted == (types.Hash{}) {
			submitted = ev.attempt.hash
		}
		return async_wallet_finish_submitted(s, submitted)
	case .Unknown:
		if hash == (types.Hash{}) {
			hash = ev.attempt.hash
		}
		return async_wallet_finish_unknown(s, hash, host_id, rerr)
	}
	return async_wallet_fail(s, Error(Client_Error.Internal))
}

@(private, require_results)
async_wallet_reply_tx :: proc(
	c: ^Client,
	s: ^Async_Wallet_State,
	reply: Async_Wallet_Reply,
	host_id: u64,
) -> (Async_Wallet_Action, Error) {
	d, ok := &s.data.(Async_Wallet_Send_Data)
	if !ok || d.tx == nil {
		return async_wallet_fail(s, Error(Client_Error.Internal))
	}
	was_raw := d.tx.phase == .Awaiting_Reply && d.tx.step == .Send_Raw
	if s.recovery != nil {
		return async_wallet_reply_recovery(c, s, reply, host_id)
	}
	if was_raw && reply.err != nil {
		cerr := async_wallet_clone_error(s, reply.err)
		return async_wallet_reply_raw_unknown(s, host_id, cerr)
	}
	if d.tx.phase == .Awaiting_Reply && d.tx.step == .Verify_Chain {
		if _, aerr := verify_approval_account(c, s.caller, s.trusted_local, s.account); aerr != nil {
			return async_wallet_fail(s, aerr)
		}
	}
	act, terr := async_tx_on_reply(c, d.tx, Async_Tx_Reply{
		request_id = reply.request_id,
		result     = reply.result,
		err        = reply.err,
	})
	if terr != nil {
		if was_raw {
			return async_wallet_reply_raw_unknown(s, host_id, terr)
		}
		return async_wallet_fail(s, terr)
	}
	return async_wallet_map_tx_action(c, s, act)
}

@(private, require_results)
async_wallet_reply_switch :: proc(c: ^Client, s: ^Async_Wallet_State, reply: Async_Wallet_Reply) -> (Async_Wallet_Action, Error) {
	actual, derr := rpc.decode_result_u64(reply.result, s.allocator)
	if derr != nil {
		return async_wallet_fail(s, map_rpc_error(derr))
	}
	if actual != s.requested_chain {
		return async_wallet_fail(s, Error(Eip1193_Error{code = EIP1193_UNRECOGNIZED_CHAIN, message = "Unrecognized chain"}))
	}
	result, cerr := clone_string_alloc("null", s.allocator)
	if cerr != nil {
		return async_wallet_fail(s, cerr)
	}
	old := c.rpc
	c.rpc = s.candidate
	s.candidate = {}
	s.has_candidate = false
	rpc.client_destroy(&old)
	c.chain_id = s.requested_chain
	c.chain_epoch += 1
	return async_wallet_finish_done(s, result)
}

@(private, require_results)
async_wallet_reply_tx_live_chain :: proc(c: ^Client, s: ^Async_Wallet_State, reply: Async_Wallet_Reply) -> (Async_Wallet_Action, Error) {
	if reply.err != nil {
		err := async_wallet_clone_error(s, reply.err)
		return async_wallet_fail(s, err)
	}
	active, derr := rpc.decode_result_u64(reply.result, s.allocator)
	if derr != nil {
		return async_wallet_fail(s, map_rpc_error(derr))
	}
	c.chain_id = active
	d, ok := &s.data.(Async_Wallet_Send_Data)
	if !ok || d.tx == nil {
		return async_wallet_fail(s, Error(Client_Error.Internal))
	}
	if supplied, has := d.req.chain_id.?; has && supplied != active {
		return async_wallet_fail(s, Error(Eip1193_Error{code = EIP1193_INVALID_PARAMS, message = "Chain mismatch"}))
	}
	d.req.chain_id = active
	act, serr := async_tx_start(c, d.tx, d.req, s.allocator)
	if serr != nil {
		return async_wallet_fail(s, serr)
	}
	return async_wallet_map_tx_action(c, s, act)
}

@(private, require_results)
async_wallet_reply_simple :: proc(
	c: ^Client,
	s: ^Async_Wallet_State,
	reply: Async_Wallet_Reply,
	step: Async_Wallet_Step,
) -> (Async_Wallet_Action, Error) {
	if reply.err != nil {
		err := async_wallet_clone_error(s, reply.err)
		return async_wallet_fail(s, err)
	}
	alloc := s.allocator
	switch step {
	case .Chain_Id:
		cid, derr := rpc.decode_result_u64(reply.result, alloc)
		if derr != nil {
			return async_wallet_fail(s, map_rpc_error(derr))
		}
		c.chain_id = cid
		result, ferr := async_wallet_format_chain_json(cid, alloc)
		if ferr != nil {
			return async_wallet_fail(s, ferr)
		}
		return async_wallet_finish_done(s, result)
	case .Typed_Chain_Pre:
		active, derr := rpc.decode_result_u64(reply.result, alloc)
		if derr != nil {
			return async_wallet_fail(s, map_rpc_error(derr))
		}
		if active != s.expected_chain.? {
			return async_wallet_fail(s, Error(Eip1193_Error{code = EIP1193_INVALID_PARAMS, message = "Chain mismatch"}))
		}
		c.chain_id = active
		s.approval_chain = active
		return async_wallet_ok(s, .Awaiting_Approval, async_wallet_approve_action(s))
	case .Typed_Chain_Post:
		active, derr := rpc.decode_result_u64(reply.result, alloc)
		if derr != nil {
			return async_wallet_fail(s, map_rpc_error(derr))
		}
		return async_wallet_sign_typed_after_reply(c, s, active)
	case .Passthrough:
		if len(reply.result) == 0 {
			return async_wallet_fail(s, internal_error())
		}
		result, cerr := clone_string_alloc(reply.result, alloc)
		if cerr != nil {
			return async_wallet_fail(s, cerr)
		}
		return async_wallet_finish_done(s, result)
	case .Switch_Candidate:
		return async_wallet_reply_switch(c, s, reply)
	case .Tx_Live_Chain:
		return async_wallet_reply_tx_live_chain(c, s, reply)
	case .Tx_Embedded:
		return async_wallet_reply_tx(c, s, reply, s.host_id)
	case .None:
		return async_wallet_fail(s, Error(Client_Error.Internal))
	}
	return async_wallet_fail(s, Error(Client_Error.Internal))
}

// async_wallet_on_reply consumes a borrowed result for the current request
// id. Stale or duplicate ids return None without side effects.
@(require_results)
async_wallet_on_reply :: proc(
	c: ^Client,
	s: ^Async_Wallet_State,
	reply: Async_Wallet_Reply,
) -> (Async_Wallet_Action, Error) {
	if s == nil {
		return {}, Error(Client_Error.Invalid_Params)
	}
	if s.phase != .Awaiting_Reply || s.request_id == 0 || reply.request_id != s.request_id {
		return {}, nil
	}
	if c == nil {
		return {}, Error(Client_Error.Null_Client)
	}
	if s.busy {
		return {}, Error(Client_Error.Invalid_Params)
	}
	s.busy = true
	defer s.busy = false
	step := s.step
	host_id := s.request_id
	s.phase = .Working
	s.step = .None
	s.request_id = 0
	s.begun = false
	if s.bound_epoch != c.chain_epoch {
		if step == .Tx_Embedded {
			if d, ok := &s.data.(Async_Wallet_Send_Data); ok && d.raw_begun {
				return async_wallet_reply_raw_unknown(s, host_id, nil)
			}
		}
		return async_wallet_fail(s, async_wallet_chain_changed())
	}
	if step == .Tx_Embedded {
		return async_wallet_reply_tx(c, s, reply, host_id)
	}
	return async_wallet_reply_simple(c, s, reply, step)
}

// RPC step building, sending, cancellation and recovery wrappers.

@(private)
async_wallet_mark_raw_begun :: proc(s: ^Async_Wallet_State) {
	if s.step != .Tx_Embedded {
		return
	}
	d, ok := &s.data.(Async_Wallet_Send_Data)
	if ok && d.tx_action.method == "eth_sendRawTransaction" {
		d.raw_begun = true
	}
}

// async_wallet_begin validates a Send action and builds one native session
// request. Bytes are owned by the caller; call on_sent after sending.
@(require_results)
async_wallet_begin :: proc(
	c: ^Client,
	s: ^Async_Wallet_State,
	action: Async_Wallet_Action,
	session: ^rpc.Async_Session,
	allocator := context.allocator,
) -> (u64, []u8, Error) {
	if s == nil || c == nil || session == nil || !async_wallet_action_matches_send(c, s, action, false) {
		return 0, nil, Error(Client_Error.Invalid_Params)
	}
	if s.step == .Tx_Embedded {
		d, ok := &s.data.(Async_Wallet_Send_Data)
		if !ok || d.tx == nil {
			return 0, nil, Error(Client_Error.Internal)
		}
		id, body, berr := async_tx_begin(d.tx, d.tx_action, session, allocator)
		if berr != nil {
			return 0, nil, berr
		}
		s.request_id = id
		s.host_id = id
		s.begun = true
		async_wallet_mark_raw_begun(s)
		return id, body, nil
	}
	step := s.step
	s.begun = true
	ctx := Async_Wallet_Params_Context{s = s, generation = action.generation, step = step}
	id, body, rerr := rpc.async_begin_builder(session, action.method, &ctx, async_wallet_params_builder, allocator)
	if rerr != nil {
		s.begun = false
		if len(body) > 0 {
			delete(body, allocator)
		}
		return 0, nil, map_rpc_error(rerr)
	}
	if id == 0 || !ctx.used {
		if id != 0 {
			_ = rpc.async_cancel(session, id)
		}
		if len(body) > 0 {
			delete(body, allocator)
		}
		s.begun = false
		return 0, nil, Error(Client_Error.Invalid_Params)
	}
	s.request_id = id
	s.host_id = id
	s.begun = true
	return id, body, nil
}

@(private)
Async_Wallet_Host_Adapter :: struct {
	begin:  Async_Wallet_Host_Begin_Proc,
	user:   rawptr,
	target: ^rpc.Client,
}

@(private)
async_wallet_host_adapter :: proc(
	user: rawptr,
	method: string,
	params_user: rawptr,
	params_build: rpc.Async_Params_Builder,
) -> (u64, rpc.Error) {
	a := (^Async_Wallet_Host_Adapter)(user)
	return a.begin(a.user, a.target, method, params_user, params_build)
}

// async_wallet_begin_host is async_wallet_begin through a browser adapter
// begin callback carrying the live or switch-candidate target client.
@(require_results)
async_wallet_begin_host :: proc(
	c: ^Client,
	s: ^Async_Wallet_State,
	action: Async_Wallet_Action,
	begin: Async_Wallet_Host_Begin_Proc,
	begin_user: rawptr,
) -> (u64, Error) {
	if s == nil || c == nil || begin == nil || !async_wallet_action_matches_send(c, s, action, false) {
		return 0, Error(Client_Error.Invalid_Params)
	}
	if s.busy {
		return 0, Error(Client_Error.Invalid_Params)
	}
	// The host callback may re-enter; busy keeps cancel and destroy from freeing s.
	s.busy = true
	defer s.busy = false
	if s.step == .Tx_Embedded {
		d, ok := &s.data.(Async_Wallet_Send_Data)
		if !ok || d.tx == nil {
			return 0, Error(Client_Error.Internal)
		}
		adapter := Async_Wallet_Host_Adapter{begin = begin, user = begin_user, target = action.target}
		id, berr := async_tx_begin_host(d.tx, d.tx_action, async_wallet_host_adapter, &adapter)
		if berr != nil {
			return 0, berr
		}
		s.request_id = id
		s.host_id = id
		s.begun = true
		async_wallet_mark_raw_begun(s)
		return id, nil
	}
	step := s.step
	s.begun = true
	ctx := Async_Wallet_Params_Context{s = s, generation = action.generation, step = step}
	id, rerr := begin(begin_user, action.target, action.method, &ctx, async_wallet_params_builder)
	if rerr != nil {
		s.begun = false
		return 0, map_rpc_error(rerr)
	}
	if id == 0 || !ctx.used {
		s.begun = false
		return 0, Error(Client_Error.Invalid_Params)
	}
	s.request_id = id
	s.host_id = id
	s.begun = true
	return id, nil
}

// async_wallet_on_sent binds a begun Send action to its nonzero host id.
@(require_results)
async_wallet_on_sent :: proc(s: ^Async_Wallet_State, action: Async_Wallet_Action, request_id: u64) -> Error {
	if s == nil || s.phase != .Sending || !s.begun || s.request_id == 0 ||
		action.kind != .Send || action.generation != s.generation ||
		request_id == 0 || request_id != s.request_id ||
		action.method != async_wallet_current_method(s) {
		return Error(Client_Error.Invalid_Params)
	}
	if s.step == .Tx_Embedded {
		d, ok := &s.data.(Async_Wallet_Send_Data)
		if !ok || d.tx == nil {
			return Error(Client_Error.Internal)
		}
		if err := async_tx_on_sent(d.tx, d.tx_action, request_id); err != nil {
			return err
		}
	}
	s.phase = .Awaiting_Reply
	s.begun = false
	return nil
}

// async_wallet_on_send_failed fails a Send whose begin or transport failed.
// A raw send that was begun reports Unknown with hash and returns the owned
// mapped error; a send that never began fails normally.
@(require_results)
async_wallet_on_send_failed :: proc(
	c: ^Client,
	s: ^Async_Wallet_State,
	action: Async_Wallet_Action,
	err: rpc.Error,
) -> (Async_Wallet_Action, Error) {
	if s == nil || c == nil || !async_wallet_action_matches_send(c, s, action, true) {
		return {}, Error(Client_Error.Invalid_Params)
	}
	if s.step == .Tx_Embedded {
		d, ok := &s.data.(Async_Wallet_Send_Data)
		if !ok || d.tx == nil {
			return async_wallet_fail(s, Error(Client_Error.Internal))
		}
		was_raw := d.tx_action.method == "eth_sendRawTransaction"
		was_begun := d.raw_begun
		hash := d.raw_hash
		host_id := s.host_id
		terr := async_tx_on_send_failed(d.tx, d.tx_action, err)
		if was_raw && was_begun {
			return async_wallet_finish_unknown(s, hash, host_id, terr)
		}
		if terr != nil {
			return async_wallet_fail(s, terr)
		}
		return async_wallet_fail(s, Error(Client_Error.Internal))
	}
	mapped := async_wallet_clone_error(s, err)
	return async_wallet_fail(s, mapped)
}

@(private, require_results)
async_wallet_raw_send_aborted :: proc(s: ^Async_Wallet_State) -> (hash: types.Hash, request_id: u64, ok: bool) {
	if s.method_kind != .Send_Transaction || s.step != .Tx_Embedded {
		return {}, 0, false
	}
	d, dok := &s.data.(Async_Wallet_Send_Data)
	if !dok || !d.raw_begun || d.raw_hash == (types.Hash{}) {
		return {}, 0, false
	}
	rid := s.request_id if s.request_id != 0 else s.host_id
	return d.raw_hash, rid, true
}

// async_wallet_cancel abandons active work, releases memory and destroys a
// pending switch candidate. A begun raw send returns Unknown with its hash.
@(require_results)
async_wallet_cancel :: proc(s: ^Async_Wallet_State) -> (Async_Wallet_Action, Error) {
	if s == nil {
		return {}, Error(Client_Error.Invalid_Params)
	}
	if s.busy || s.phase == .Signing {
		return {}, Error(Client_Error.Invalid_Params)
	}
	switch s.phase {
	case .Idle, .Done, .Failed, .Cancelled, .Unknown:
		return {}, nil
	case .Sending, .Awaiting_Reply, .Awaiting_Approval, .Awaiting_Recovery, .Working, .Signing:
	}
	if hash, rid, ok := async_wallet_raw_send_aborted(s); ok {
		return async_wallet_finish_unknown(s, hash, rid, nil)
	}
	request_id: u64
	if s.phase == .Awaiting_Reply || s.phase == .Sending {
		request_id = s.request_id if s.request_id != 0 else s.host_id
	}
	return async_wallet_finish_cancelled(s, request_id)
}

// async_wallet_destroy releases all owned data and zeroes the state while
// bumping generation. It is a no-op during an external callback.
async_wallet_destroy :: proc(s: ^Async_Wallet_State) {
	if s == nil || s.busy || s.phase == .Signing || s.phase == .Working {
		return
	}
	gen := s.generation
	async_wallet_clear_data(s)
	s^ = Async_Wallet_State{generation = gen + 1}
}

// async_wallet_recovery_register_save binds a started durable save to the
// pending Prepare action of an eth_sendTransaction request.
@(require_results)
async_wallet_recovery_register_save :: proc(
	c: ^Client,
	s: ^Async_Wallet_State,
	save: Async_Tx_Recovery_Save,
) -> Error {
	if s == nil || c == nil || s.recovery == nil || s.phase != .Awaiting_Recovery {
		return Error(Client_Error.Invalid_Params)
	}
	return async_tx_recovery_register_save(c, s.recovery, s.caller, save)
}

// async_wallet_recovery_arm consumes the durable commit proof and returns
// the one raw Send action; a raw send cannot be repeated.
@(require_results)
async_wallet_recovery_arm :: proc(
	c: ^Client,
	s: ^Async_Wallet_State,
	commit: Async_Tx_Recovery_Commit,
) -> (Async_Wallet_Action, Error) {
	if s == nil || c == nil || s.recovery == nil || s.phase != .Awaiting_Recovery {
		return {}, Error(Client_Error.Invalid_Params)
	}
	d, ok := &s.data.(Async_Wallet_Send_Data)
	if !ok || d.tx == nil {
		return {}, Error(Client_Error.Internal)
	}
	act, err := async_tx_recovery_arm(c, s.recovery, s.caller, commit)
	if err != nil {
		return async_wallet_fail(s, err)
	}
	return async_wallet_map_tx_action(c, s, act)
}
