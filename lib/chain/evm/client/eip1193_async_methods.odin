package client

import "base:runtime"
import "core:encoding/json"
import "core:strings"
import rpc "onaz:chain/evm/rpc"
import types "onaz:chain/evm/types"

// async_wallet_start begins one origin-bound request. The returned action is
// the next host step, or Done with an owned result string.
@(require_results)
async_wallet_start :: proc(
	c: ^Client,
	s: ^Async_Wallet_State,
	caller: Wallet_Caller,
	method: string,
	params_json: string,
	allocator := context.allocator,
) -> (Async_Wallet_Action, Error) {
	return async_wallet_start_impl(c, s, caller, false, method, params_json, nil, {}, allocator)
}

// async_wallet_start_local begins one legacy trusted-local request.
@(require_results)
async_wallet_start_local :: proc(
	c: ^Client,
	s: ^Async_Wallet_State,
	method: string,
	params_json: string,
	allocator := context.allocator,
) -> (Async_Wallet_Action, Error) {
	return async_wallet_start_impl(c, s, Wallet_Caller{}, true, method, params_json, nil, {}, allocator)
}

// async_wallet_start_recovery is async_wallet_start with the optional
// crash-recovery gate bound to the embedded eth_sendTransaction state.
@(require_results)
async_wallet_start_recovery :: proc(
	c: ^Client,
	s: ^Async_Wallet_State,
	caller: Wallet_Caller,
	method: string,
	params_json: string,
	recovery: ^Async_Tx_Recovery_State,
	scratch: Async_Tx_Recovery_Scratch,
	allocator := context.allocator,
) -> (Async_Wallet_Action, Error) {
	if recovery == nil {
		return {}, Error(Client_Error.Invalid_Params)
	}
	return async_wallet_start_impl(c, s, caller, false, method, params_json, recovery, scratch, allocator)
}

@(private, require_results)
async_wallet_start_impl :: proc(
	c: ^Client,
	s: ^Async_Wallet_State,
	caller: Wallet_Caller,
	trusted_local: bool,
	method: string,
	params_json: string,
	recovery: ^Async_Tx_Recovery_State,
	scratch: Async_Tx_Recovery_Scratch,
	allocator: runtime.Allocator,
) -> (Async_Wallet_Action, Error) {
	if s == nil || c == nil {
		if c == nil && s != nil {
			return {}, Error(Client_Error.Null_Client)
		}
		return {}, Error(Client_Error.Invalid_Params)
	}
	if s.busy || !async_wallet_phase_reusable(s.phase) {
		return {}, Error(Client_Error.Invalid_Params)
	}
	if !trusted_local {
		if err := check_caller(caller); err != nil {
			return {}, err
		}
	}
	async_wallet_clear_data(s)
	gen := s.generation
	s^ = Async_Wallet_State{
		phase            = .Working,
		allocator        = allocator,
		trusted_local    = trusted_local,
		generation       = gen,
		recovery         = recovery,
		recovery_scratch = scratch,
		bound_epoch      = c.chain_epoch,
	}
	params_clone, perr := clone_string_alloc(params_json, allocator)
	if perr != nil {
		return async_wallet_fail(s, perr)
	}
	s.params_owned = params_clone
	if !trusted_local {
		origin_clone, oerr := clone_string_alloc(caller.origin, allocator)
		if oerr != nil {
			return async_wallet_fail(s, oerr)
		}
		s.origin_owned = origin_clone
		s.caller = Wallet_Caller{origin = origin_clone, permissions = caller.permissions}
	}
	return async_wallet_start_method(c, s, method)
}

@(private, require_results)
async_wallet_clone_error :: proc(s: ^Async_Wallet_State, err: rpc.Error) -> Error {
	actual := err
	if actual == nil {
		actual = rpc.Transport_Error.Custom_Failed
	}
	owned, ok := async_tx_clone_rpc_error(actual, s.allocator)
	if !ok {
		return Error(rpc.Decode_Error.Allocation_Failed)
	}
	return map_rpc_error(owned)
}

@(private, require_results)
async_wallet_start_method :: proc(
	c: ^Client,
	s: ^Async_Wallet_State,
	method: string,
) -> (Async_Wallet_Action, Error) {
	switch method {
	case "eth_chainId":
		return async_wallet_start_chain_id(c, s)
	case "eth_accounts", "eth_requestAccounts":
		return async_wallet_start_accounts(c, s, method)
	case "personal_sign", "eth_sign":
		return async_wallet_start_sign(c, s, method)
	case "eth_signTypedData_v4":
		return async_wallet_start_typed(c, s)
	case "eth_sendTransaction":
		return async_wallet_start_tx(c, s)
	case "wallet_switchEthereumChain":
		return async_wallet_start_switch(c, s)
	}
	if strings.has_prefix(method, "eth_") {
		return async_wallet_start_passthrough(c, s, method)
	}
	return async_wallet_fail(s, Error(Eip1193_Error{code = EIP1193_UNSUPPORTED_METHOD, message = "Unsupported method"}))
}

@(private, require_results)
async_wallet_start_chain_id :: proc(c: ^Client, s: ^Async_Wallet_State) -> (Async_Wallet_Action, Error) {
	s.method_kind = .Chain_Id
	if cid, ok := c.chain_id.?; ok {
		result, ferr := async_wallet_format_chain_json(cid, s.allocator)
		if ferr != nil {
			return async_wallet_fail(s, ferr)
		}
		return async_wallet_finish_done(s, result)
	}
	return async_wallet_ok(s, .Sending, async_wallet_send_action(c, s, .Chain_Id, "eth_chainId", &c.rpc))
}

@(private, require_results)
async_wallet_start_accounts :: proc(
	c: ^Client,
	s: ^Async_Wallet_State,
	method: string,
) -> (Async_Wallet_Action, Error) {
	require_request := method == "eth_requestAccounts"
	s.method_kind = .Request_Accounts if require_request else .Accounts
	addr: types.Address
	expose, need_approval: bool
	aerr: Error
	if s.trusted_local {
		active, has_signer := client_signer_address(c)
		if require_request && !has_signer {
			return async_wallet_fail(s, unauthorized())
		}
		addr = active
		expose = has_signer
	} else {
		addr, expose, need_approval, aerr = wallet_accounts_prepare_origin(c, s.caller, require_request)
	}
	if aerr != nil {
		return async_wallet_fail(s, aerr)
	}
	if !need_approval {
		result, ferr := format_accounts_json(addr, expose, s.allocator)
		if ferr != nil {
			return async_wallet_fail(s, ferr)
		}
		return async_wallet_finish_done(s, result)
	}
	s.account = addr
	s.approval_chain = c.chain_id
	return async_wallet_ok(s, .Awaiting_Approval, async_wallet_approve_action(s))
}

@(private, require_results)
async_wallet_start_sign :: proc(
	c: ^Client,
	s: ^Async_Wallet_State,
	method: string,
) -> (Async_Wallet_Action, Error) {
	if method == "eth_sign" {
		s.method_kind = .Eth_Sign
		if !c.allow_eth_sign {
			return async_wallet_fail(s, Error(Eip1193_Error{code = EIP1193_UNSUPPORTED_METHOD, message = "eth_sign is disabled"}))
		}
	} else {
		s.method_kind = .Personal_Sign
	}
	params, derr := decode_wallet_sign_params(c, s.caller, s.trusted_local, method, s.params_owned, s.allocator)
	if derr != nil {
		return async_wallet_fail(s, derr)
	}
	s.account = params.addr
	s.approval_chain = c.chain_id
	s.data = Async_Wallet_Message_Data{data = params.data}
	return async_wallet_ok(s, .Awaiting_Approval, async_wallet_approve_action(s))
}

@(private, require_results)
async_wallet_start_typed :: proc(c: ^Client, s: ^Async_Wallet_State) -> (Async_Wallet_Action, Error) {
	s.method_kind = .Typed_Data
	params, derr := decode_wallet_typed_params(c, s.caller, s.trusted_local, s.params_owned, s.allocator)
	if derr != nil {
		return async_wallet_fail(s, derr)
	}
	s.account = params.addr
	s.data = Async_Wallet_Typed_Data{params = params}
	if params.names_chain {
		s.expected_chain = params.domain_chain
		return async_wallet_ok(s, .Sending, async_wallet_send_action(c, s, .Typed_Chain_Pre, "eth_chainId", &c.rpc))
	}
	s.approval_chain = c.chain_id
	return async_wallet_ok(s, .Awaiting_Approval, async_wallet_approve_action(s))
}

@(private, require_results)
async_wallet_start_tx :: proc(c: ^Client, s: ^Async_Wallet_State) -> (Async_Wallet_Action, Error) {
	s.method_kind = .Send_Transaction
	account, req, rerr := decode_wallet_tx_request_params(c, s.caller, s.trusted_local, s.params_owned, s.allocator)
	if rerr != nil {
		return async_wallet_fail(s, rerr)
	}
	tx_state := new(Async_Tx_State, s.allocator)
	if tx_state == nil {
		tx_request_destroy(&req, s.allocator)
		return async_wallet_fail(s, Error(Client_Error.Alloc_Failed))
	}
	s.account = account
	s.data = Async_Wallet_Send_Data{req = req, tx = tx_state}
	if s.recovery != nil {
		if rerr2 := async_tx_recovery_init(c, tx_state, s.recovery, s.caller, s.recovery_scratch); rerr2 != nil {
			return async_wallet_fail(s, rerr2)
		}
	}
	return async_wallet_ok(s, .Sending, async_wallet_send_action(c, s, .Tx_Live_Chain, "eth_chainId", &c.rpc))
}

@(private, require_results)
async_wallet_start_switch :: proc(c: ^Client, s: ^Async_Wallet_State) -> (Async_Wallet_Action, Error) {
	s.method_kind = .Switch_Chain
	if !c.switch_chain_enabled || c.switch_chain == nil {
		return async_wallet_fail(s, Error(Eip1193_Error{code = EIP1193_UNSUPPORTED_METHOD, message = "wallet_switchEthereumChain is not supported"}))
	}
	requested, derr := wallet_decode_switch_chain_params(s.params_owned, s.allocator)
	if derr != nil {
		return async_wallet_fail(s, derr)
	}
	if target, has_target := c.switch_chain_target.?; has_target && target != requested {
		return async_wallet_fail(s, Error(Eip1193_Error{code = EIP1193_INVALID_PARAMS, message = "Unsupported chain"}))
	}
	acct, _ := client_signer_address(c)
	s.account = acct
	s.requested_chain = requested
	s.approval_chain = requested
	return async_wallet_ok(s, .Awaiting_Approval, async_wallet_approve_action(s))
}

@(private, require_results)
async_wallet_start_passthrough :: proc(
	c: ^Client,
	s: ^Async_Wallet_State,
	method: string,
) -> (Async_Wallet_Action, Error) {
	if !s.trusted_local && !is_safe_read_method(method) {
		return async_wallet_fail(s, Error(Eip1193_Error{code = EIP1193_UNSUPPORTED_METHOD, message = "Unsupported method"}))
	}
	root, _, perr := parse_params(s.params_owned, s.allocator)
	if perr != nil {
		return async_wallet_fail(s, perr)
	}
	json.destroy_value(root, s.allocator)
	method_clone, merr := clone_string_alloc(method, s.allocator)
	if merr != nil {
		return async_wallet_fail(s, merr)
	}
	s.method_owned = method_clone
	s.method_kind = .Passthrough
	return async_wallet_ok(s, .Sending, async_wallet_send_action(c, s, .Passthrough, s.method_owned, &c.rpc))
}

@(private, require_results)
async_wallet_current_method :: proc(s: ^Async_Wallet_State) -> string {
	switch s.step {
	case .Chain_Id, .Typed_Chain_Pre, .Typed_Chain_Post, .Tx_Live_Chain, .Switch_Candidate:
		return "eth_chainId"
	case .Passthrough:
		return s.method_owned
	case .Tx_Embedded:
		d, ok := &s.data.(Async_Wallet_Send_Data)
		if ok {
			return d.tx_action.method
		}
	case .None:
	}
	return ""
}
