package client

import "base:runtime"
import "core:encoding/json"
import eip712 "onaz:chain/evm/eip712"
import rpc "onaz:chain/evm/rpc"
import signer "onaz:chain/evm/signer"
import tx "onaz:chain/evm/tx"
import types "onaz:chain/evm/types"

// Pure EIP-1193 request decoding, approval content and post-approval checks
// shared by the synchronous router and the asynchronous state machine.

Wallet_Sign_Params :: struct {
	addr: types.Address,
	data: []u8,
}

// decode_wallet_sign_params parses personal_sign or eth_sign params, checks
// signer and origin, then decodes the message or 32-byte eth_sign digest.
@(require_results)
decode_wallet_sign_params :: proc(
	c: ^Client,
	caller: Wallet_Caller,
	trusted_local: bool,
	method: string,
	params_json: string,
	allocator: runtime.Allocator,
) -> (Wallet_Sign_Params, Error) {
	root, arr, perr := parse_params(params_json, allocator)
	if perr != nil {
		return {}, perr
	}
	defer json.destroy_value(root, allocator)
	addr_hex, data_hex: string
	addr_ok, data_ok: bool
	if method == "eth_sign" {
		addr_hex, addr_ok = param_string(arr, 0)
		data_hex, data_ok = param_string(arr, 1)
	} else {
		data_hex, data_ok = param_string(arr, 0)
		addr_hex, addr_ok = param_string(arr, 1)
	}
	if !data_ok || !addr_ok {
		return {}, invalid_params()
	}
	addr, aerr := rpc.parse_data_address(addr_hex)
	if aerr != nil {
		return {}, invalid_params()
	}
	account, auth_err := wallet_authorize_active_account(c, caller, trusted_local, addr)
	if auth_err != nil {
		return {}, auth_err
	}
	data, derr := rpc.parse_data_bytes(data_hex, allocator)
	if derr != nil {
		return {}, invalid_params()
	}
	if method == "eth_sign" && len(data) != 32 {
		delete(data, allocator)
		return {}, invalid_params()
	}
	return Wallet_Sign_Params{addr = account, data = data}, nil
}

Wallet_Typed_Params :: struct {
	root:         json.Value,
	addr:         types.Address,
	typed_json:   string,
	typed:        eip712.Typed_Data,
	domain_chain: u64,
	names_chain:  bool,
}

// decode_wallet_typed_params parses eth_signTypedData_v4 params, checks the
// account and origin before parsing the typed-data JSON, then reads chainId.
@(require_results)
decode_wallet_typed_params :: proc(
	c: ^Client,
	caller: Wallet_Caller,
	trusted_local: bool,
	params_json: string,
	allocator: runtime.Allocator,
) -> (Wallet_Typed_Params, Error) {
	root, arr, perr := parse_params(params_json, allocator)
	if perr != nil {
		return {}, perr
	}
	keep_root := false
	defer if !keep_root { json.destroy_value(root, allocator) }
	addr_hex, addr_ok := param_string(arr, 0)
	typed_json, typed_ok := param_string(arr, 1)
	if !addr_ok || !typed_ok {
		return {}, invalid_params()
	}
	addr, aerr := rpc.parse_data_address(addr_hex)
	if aerr != nil {
		return {}, invalid_params()
	}
	account, auth_err := wallet_authorize_active_account(c, caller, trusted_local, addr)
	if auth_err != nil {
		return {}, auth_err
	}
	td, terr := eip712.parse_typed_data_json(transmute([]u8)typed_json, allocator)
	if terr != .None {
		if terr == .Alloc_Failed {
			return {}, Error(Client_Error.Alloc_Failed)
		}
		return {}, invalid_params()
	}
	domain_chain, names_chain, domain_err := typed_data_domain_chain(td.domain)
	if domain_err != nil {
		eip712.typed_data_destroy(&td, allocator)
		return {}, domain_err
	}
	keep_root = true
	return Wallet_Typed_Params{
		root         = root,
		addr         = account,
		typed_json   = typed_json,
		typed        = td,
		domain_chain = domain_chain,
		names_chain  = names_chain,
	}, nil
}

wallet_typed_params_destroy :: proc(p: ^Wallet_Typed_Params, allocator: runtime.Allocator) {
	if p == nil {
		return
	}
	eip712.typed_data_destroy(&p.typed, allocator)
	if p.root != nil {
		json.destroy_value(p.root, allocator)
	}
	p^ = {}
}

// wallet_authorize_active_account requires a signer, optional address match
// and origin grant, returning the active account address.
@(private, require_results)
wallet_authorize_active_account :: proc(
	c: ^Client,
	caller: Wallet_Caller,
	trusted_local: bool,
	supplied: Maybe(types.Address),
) -> (types.Address, Error) {
	addr, has_signer := client_signer_address(c)
	if !has_signer {
		return {}, unauthorized()
	}
	if want, ok := supplied.?; ok && want != addr {
		return {}, unauthorized()
	}
	if err := require_origin_account(caller, trusted_local, addr); err != nil {
		return {}, err
	}
	return addr, nil
}

// wallet_accounts_prepare_origin decides eth_accounts / eth_requestAccounts
// for origin mode, with trusted-local handled inline by callers.
@(private, require_results)
wallet_accounts_prepare_origin :: proc(
	c: ^Client,
	caller: Wallet_Caller,
	require_request: bool,
) -> (addr: types.Address, expose: bool, need_approval: bool, err: Error) {
	active, has_signer := client_signer_address(c)
	granted, has_grant := origin_permissions_lookup(caller.permissions, caller.origin)
	if has_signer && has_grant && granted == active {
		return active, true, false, nil
	}
	if !require_request {
		return active, false, false, nil
	}
	if !has_signer {
		return {}, false, false, unauthorized()
	}
	return active, false, true, nil
}

// decode_wallet_tx_request_params checks params shape and account permission
// before parsing the transaction object, matching the synchronous order.
@(private, require_results)
decode_wallet_tx_request_params :: proc(
	c: ^Client,
	caller: Wallet_Caller,
	trusted_local: bool,
	params_json: string,
	allocator: runtime.Allocator,
) -> (types.Address, Tx_Request, Error) {
	root, arr, perr := parse_params(params_json, allocator)
	if perr != nil {
		return {}, {}, perr
	}
	defer json.destroy_value(root, allocator)
	if len(arr) < 1 {
		return {}, {}, invalid_params()
	}
	obj, ok := arr[0].(json.Object)
	if !ok {
		return {}, {}, invalid_params()
	}
	account, auth_err := wallet_authorize_active_account(c, caller, trusted_local, nil)
	if auth_err != nil {
		return {}, {}, auth_err
	}
	tx_req, rerr := parse_tx_request(obj, account, allocator)
	if rerr != nil {
		return {}, {}, rerr
	}
	return account, tx_req, nil
}

@(private, require_results)
wallet_decode_switch_chain_params :: proc(
	params_json: string,
	allocator: runtime.Allocator,
) -> (u64, Error) {
	root, arr, perr := parse_params(params_json, allocator)
	if perr != nil {
		return 0, perr
	}
	defer json.destroy_value(root, allocator)
	if len(arr) < 1 {
		return 0, invalid_params()
	}
	obj, ok := arr[0].(json.Object)
	if !ok {
		return 0, invalid_params()
	}
	cid_v, has := obj["chainId"]
	if !has {
		return 0, invalid_params()
	}
	cid_s, sok := json_string_value(cid_v)
	if !sok {
		return 0, invalid_params()
	}
	requested, qerr := rpc.parse_quantity_u64(cid_s)
	if qerr != nil || requested == 0 {
		return 0, invalid_params()
	}
	return requested, nil
}

@(private, require_results)
approval_request_message :: proc(
	method: string,
	params_json: string,
	account: types.Address,
	chain_id: Maybe(u64),
	data: []u8,
	origin: string,
) -> Approval_Request {
	return Approval_Request{
		method      = method,
		params_json = params_json,
		account     = account,
		chain_id    = chain_id,
		message     = data,
		origin      = origin,
	}
}

@(private, require_results)
approval_request_typed :: proc(
	params_json: string,
	account: types.Address,
	chain_id: Maybe(u64),
	typed_data_json: []u8,
	origin: string,
) -> Approval_Request {
	return Approval_Request{
		method          = "eth_signTypedData_v4",
		params_json     = params_json,
		account         = account,
		chain_id        = chain_id,
		typed_data_json = typed_data_json,
		origin          = origin,
	}
}

@(private, require_results)
approval_request_accounts :: proc(
	params_json: string,
	account: types.Address,
	chain_id: Maybe(u64),
	origin: string,
) -> Approval_Request {
	return Approval_Request{
		method      = "eth_requestAccounts",
		params_json = params_json,
		account     = account,
		chain_id    = chain_id,
		origin      = origin,
	}
}

@(private, require_results)
approval_request_switch :: proc(
	params_json: string,
	account: types.Address,
	requested: u64,
	origin: string,
) -> Approval_Request {
	return Approval_Request{
		method      = "wallet_switchEthereumChain",
		params_json = params_json,
		account     = account,
		chain_id    = requested,
		origin      = origin,
	}
}

@(private, require_results)
approval_request_tx :: proc(
	params_json: string,
	account: types.Address,
	chain_id: u64,
	filled: tx.Tx,
	origin: string,
) -> Approval_Request {
	return Approval_Request{
		method      = "eth_sendTransaction",
		params_json = params_json,
		account     = account,
		chain_id    = chain_id,
		tx          = tx_request_from_filled(filled, account),
		origin      = origin,
		filled_tx   = filled,
	}
}

// verify_approval_chain compares a live chain id with the chain expected by
// an approval; nil expects no chain check.
@(private, require_results)
verify_approval_chain :: proc(expected: Maybe(u64), actual: u64) -> Error {
	if want, ok := expected.?; ok && actual != want {
		return Error(Eip1193_Error{code = EIP1193_INVALID_PARAMS, message = "Chain changed"})
	}
	return nil
}

// verify_approval_account is the single in-memory post-approval check of
// signer address and origin grant; it returns the fresh signer.
@(private, require_results)
verify_approval_account :: proc(
	c: ^Client,
	caller: Wallet_Caller,
	trusted_local: bool,
	account: types.Address,
) -> (^signer.Signer, Error) {
	now_addr, has_now := client_signer_address(c)
	if !has_now || now_addr != account {
		return nil, unauthorized()
	}
	if oerr := require_origin_account(caller, trusted_local, account); oerr != nil {
		return nil, oerr
	}
	s, has_signer := &c.signer.?
	if !has_signer {
		return nil, unauthorized()
	}
	return s, nil
}
