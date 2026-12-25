package client

import rpc "onaz:chain/evm/rpc"
import signer "onaz:chain/evm/signer"
import types "onaz:chain/evm/types"

@(private, require_results)
async_wallet_finish_submitted :: proc(s: ^Async_Wallet_State, hash_in: types.Hash) -> (Async_Wallet_Action, Error) {
	hash := hash_in
	if hash == (types.Hash{}) {
		if d, ok := &s.data.(Async_Wallet_Send_Data); ok {
			hash = d.raw_hash
		}
	}
	result, ferr := format_hash_json(hash, s.allocator)
	if ferr != nil || len(result) == 0 {
		if len(result) > 0 {
			delete(result, s.allocator)
		}
		return async_wallet_finish_unknown(s, hash, s.host_id, nil)
	}
	s.generation += 1
	return async_wallet_finish_done(s, result)
}

@(private, require_results)
async_wallet_map_tx_action :: proc(
	c: ^Client,
	s: ^Async_Wallet_State,
	act: Async_Tx_Action,
) -> (Async_Wallet_Action, Error) {
	d, ok := &s.data.(Async_Wallet_Send_Data)
	if !ok {
		return async_wallet_fail(s, Error(Client_Error.Internal))
	}
	switch act.kind {
	case .None:
		return async_wallet_ok(s, .Sending, Async_Wallet_Action{kind = .None})
	case .Send:
		d.tx_action = act
		s.phase = .Sending
		s.step = .Tx_Embedded
		s.request_id = 0
		s.host_id = 0
		s.begun = false
		s.bound_epoch = c.chain_epoch
		s.generation += 1
		if act.method == "eth_sendRawTransaction" {
			d.raw_begun = false
			if send, sok := &d.tx.data.(Async_Tx_Send); sok {
				d.raw_hash = types.keccak256(send.raw)
			}
		}
		return Async_Wallet_Action{
			kind       = .Send,
			generation = s.generation,
			method     = act.method,
			target     = &c.rpc,
		}, nil
	case .Approve:
		d.tx_action = act
		s.phase = .Awaiting_Approval
		s.step = .None
		s.request_id = 0
		s.begun = false
		s.generation += 1
		s.approval_token = act.approval_token
		return Async_Wallet_Action{
			kind           = .Approve,
			generation     = s.generation,
			approval_token = act.approval_token,
		}, nil
	case .Submitted:
		return async_wallet_finish_submitted(s, act.tx_hash)
	case .Cancelled:
		return async_wallet_finish_cancelled(s, 0)
	}
	return {}, nil
}

// async_wallet_tx_state returns the embedded transaction state for
// eth_sendTransaction so a host can inspect or drive recovery helpers.
@(require_results)
async_wallet_tx_state :: proc(s: ^Async_Wallet_State) -> (^Async_Tx_State, bool) {
	if s == nil || s.method_kind != .Send_Transaction {
		return nil, false
	}
	d, ok := &s.data.(Async_Wallet_Send_Data)
	if !ok || d.tx == nil {
		return nil, false
	}
	return d.tx, true
}

// async_wallet_approval_view exposes the exact approval content while the
// token matches the pending approval. All slices are borrowed read-only.
@(require_results)
async_wallet_approval_view :: proc(s: ^Async_Wallet_State, token: u64) -> (Approval_Request, bool) {
	if s == nil || s.phase != .Awaiting_Approval || s.approval_token == 0 || token != s.approval_token {
		return {}, false
	}
	switch s.method_kind {
	case .Request_Accounts:
		return approval_request_accounts(s.params_owned, s.account, s.approval_chain, s.caller.origin), true
	case .Personal_Sign:
		if d, ok := &s.data.(Async_Wallet_Message_Data); ok {
			return approval_request_message("personal_sign", s.params_owned, s.account, s.approval_chain, d.data, s.caller.origin), true
		}
	case .Eth_Sign:
		if d, ok := &s.data.(Async_Wallet_Message_Data); ok {
			return approval_request_message("eth_sign", s.params_owned, s.account, s.approval_chain, d.data, s.caller.origin), true
		}
	case .Typed_Data:
		if d, ok := &s.data.(Async_Wallet_Typed_Data); ok {
			return approval_request_typed(s.params_owned, s.account, s.approval_chain, transmute([]u8)d.params.typed_json, s.caller.origin), true
		}
	case .Send_Transaction:
		d, ok := &s.data.(Async_Wallet_Send_Data)
		if ok && d.tx != nil {
			if ap, aok := &d.tx.data.(Async_Tx_Approval); aok {
				filled_chain, has_chain := filled_tx_chain_id(ap.tx)
				if has_chain {
					return approval_request_tx(s.params_owned, s.account, filled_chain, ap.tx, s.caller.origin), true
				}
			}
		}
	case .Switch_Chain:
		return approval_request_switch(s.params_owned, s.account, s.requested_chain, s.caller.origin), true
	case .None, .Chain_Id, .Accounts, .Passthrough:
	}
	return {}, false
}

@(private, require_results)
async_wallet_finish_signature :: proc(
	s: ^Async_Wallet_State,
	sig: types.Signature,
	serr: signer.Error,
) -> (Async_Wallet_Action, Error) {
	if serr != .None {
		return async_wallet_fail(s, Error(serr))
	}
	result, ferr := format_signature_json(sig, s.allocator)
	if ferr != nil || len(result) == 0 {
		if len(result) > 0 {
			delete(result, s.allocator)
		}
		if ferr != nil {
			return async_wallet_fail(s, ferr)
		}
		return async_wallet_fail(s, Error(Client_Error.Alloc_Failed))
	}
	return async_wallet_finish_done(s, result)
}

@(private, require_results)
async_wallet_approve_accounts :: proc(c: ^Client, s: ^Async_Wallet_State) -> (Async_Wallet_Action, Error) {
	now_addr, has_now := client_signer_address(c)
	if !has_now || now_addr != s.account {
		return async_wallet_fail(s, unauthorized())
	}
	if gerr := origin_permissions_grant(s.caller.permissions, s.caller.origin, now_addr); gerr != nil {
		return async_wallet_fail(s, gerr)
	}
	result, ferr := format_accounts_json(now_addr, true, s.allocator)
	if ferr != nil {
		return async_wallet_fail(s, ferr)
	}
	return async_wallet_finish_done(s, result)
}

@(private, require_results)
async_wallet_approve_message :: proc(c: ^Client, s: ^Async_Wallet_State) -> (Async_Wallet_Action, Error) {
	d, ok := &s.data.(Async_Wallet_Message_Data)
	if !ok {
		return async_wallet_fail(s, Error(Client_Error.Internal))
	}
	fresh, verr := verify_approval_account(c, s.caller, s.trusted_local, s.account)
	if verr != nil {
		return async_wallet_fail(s, verr)
	}
	s.phase = .Signing
	sig: types.Signature
	serr: signer.Error
	if s.method_kind == .Eth_Sign {
		hash: types.Hash
		copy(hash[:], d.data)
		sig, serr = signer.signer_sign_hash(fresh, hash)
	} else {
		sig, serr = signer.signer_sign_message(fresh, d.data)
	}
	s.phase = .Awaiting_Approval
	return async_wallet_finish_signature(s, sig, serr)
}

@(private, require_results)
async_wallet_approve_typed :: proc(c: ^Client, s: ^Async_Wallet_State) -> (Async_Wallet_Action, Error) {
	if want, has_want := s.expected_chain.?; has_want && want != 0 {
		return async_wallet_ok(s, .Sending, async_wallet_send_action(c, s, .Typed_Chain_Post, "eth_chainId", &c.rpc))
	}
	fresh, verr := verify_approval_account(c, s.caller, s.trusted_local, s.account)
	if verr != nil {
		return async_wallet_fail(s, verr)
	}
	d, ok := &s.data.(Async_Wallet_Typed_Data)
	if !ok {
		return async_wallet_fail(s, Error(Client_Error.Internal))
	}
	s.phase = .Signing
	sig, serr := signer.signer_sign_typed_data(fresh, &d.params.typed, s.allocator)
	s.phase = .Awaiting_Approval
	return async_wallet_finish_signature(s, sig, serr)
}

@(private, require_results)
async_wallet_approve_tx :: proc(c: ^Client, s: ^Async_Wallet_State, token: u64) -> (Async_Wallet_Action, Error) {
	d, ok := &s.data.(Async_Wallet_Send_Data)
	if !ok || d.tx == nil {
		return async_wallet_fail(s, Error(Client_Error.Internal))
	}
	act, aerr := async_tx_approve(c, d.tx, token, true)
	if aerr != nil {
		return async_wallet_fail(s, aerr)
	}
	return async_wallet_map_tx_action(c, s, act)
}

@(private, require_results)
async_wallet_approve_switch :: proc(c: ^Client, s: ^Async_Wallet_State) -> (Async_Wallet_Action, Error) {
	if !c.switch_chain_enabled || c.switch_chain == nil {
		return async_wallet_fail(s, Error(Eip1193_Error{code = EIP1193_UNSUPPORTED_METHOD, message = "Switching disabled"}))
	}
	if target, restricted := c.switch_chain_target.?; restricted && target != s.requested_chain {
		return async_wallet_fail(s, invalid_params())
	}
	candidate, known := c.switch_chain(c.switch_chain_user, s.requested_chain)
	if !known {
		rpc.client_destroy(&candidate)
		return async_wallet_fail(s, Error(Eip1193_Error{code = EIP1193_UNRECOGNIZED_CHAIN, message = "Unrecognized chain"}))
	}
	if s.has_candidate {
		rpc.client_destroy(&s.candidate)
	}
	s.candidate = candidate
	s.has_candidate = true
	return async_wallet_ok(s, .Sending, async_wallet_send_action(c, s, .Switch_Candidate, "eth_chainId", &s.candidate))
}

// async_wallet_approve consumes the approval token. Denial cancels with 4001;
// approval performs the shared post-approval checks before signing.
@(require_results)
async_wallet_approve :: proc(
	c: ^Client,
	s: ^Async_Wallet_State,
	approval_token: u64,
	approved: bool,
) -> (Async_Wallet_Action, Error) {
	if s == nil || c == nil || s.busy || s.phase != .Awaiting_Approval ||
		s.approval_token == 0 || approval_token != s.approval_token {
		return {}, Error(Client_Error.Invalid_Params)
	}
	s.busy = true
	defer s.busy = false
	if !approved {
		act, _ := async_wallet_finish_cancelled(s, 0)
		return act, Error(Eip1193_Error{code = EIP1193_USER_REJECTED, message = "User rejected the request"})
	}
	switch s.method_kind {
	case .Request_Accounts:
		return async_wallet_approve_accounts(c, s)
	case .Personal_Sign, .Eth_Sign:
		return async_wallet_approve_message(c, s)
	case .Typed_Data:
		return async_wallet_approve_typed(c, s)
	case .Send_Transaction:
		return async_wallet_approve_tx(c, s, approval_token)
	case .Switch_Chain:
		return async_wallet_approve_switch(c, s)
	case .None, .Chain_Id, .Accounts, .Passthrough:
	}
	return async_wallet_fail(s, Error(Client_Error.Internal))
}

@(private, require_results)
async_wallet_sign_typed_after_reply :: proc(
	c: ^Client,
	s: ^Async_Wallet_State,
	chain: u64,
) -> (Async_Wallet_Action, Error) {
	if want, has_want := s.expected_chain.?; has_want {
		if cached, has_cached := c.chain_id.?; has_cached && cached != want {
			return async_wallet_fail(s, Error(Eip1193_Error{code = EIP1193_INVALID_PARAMS, message = "Chain changed"}))
		}
	}
	c.chain_id = chain
	if cerr := verify_approval_chain(s.expected_chain, chain); cerr != nil {
		return async_wallet_fail(s, cerr)
	}
	fresh, verr := verify_approval_account(c, s.caller, s.trusted_local, s.account)
	if verr != nil {
		return async_wallet_fail(s, verr)
	}
	d, ok := &s.data.(Async_Wallet_Typed_Data)
	if !ok {
		return async_wallet_fail(s, Error(Client_Error.Internal))
	}
	s.phase = .Signing
	sig, serr := signer.signer_sign_typed_data(fresh, &d.params.typed, s.allocator)
	s.phase = .Awaiting_Reply
	return async_wallet_finish_signature(s, sig, serr)
}
