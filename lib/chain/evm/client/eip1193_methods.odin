package client

import "base:runtime"
import "core:encoding/json"
import "core:strings"
import eip712 "onaz:chain/evm/eip712"
import rpc "onaz:chain/evm/rpc"
import signer "onaz:chain/evm/signer"
import types "onaz:chain/evm/types"

@(private, require_results)
wallet_eth_chain_id :: proc(c: ^Client, allocator: runtime.Allocator) -> (string, Error) {
	cid, cerr := chain_id(c, allocator)
	if cerr != nil {
		return "", cerr
	}
	b := strings.builder_make(allocator)
	defer strings.builder_destroy(&b)
	write_quantity_json(&b, cid)
	return finish_json_builder(&b, allocator)
}

@(private, require_results)
format_accounts_json :: proc(addr: types.Address, expose: bool, allocator: runtime.Allocator) -> (string, Error) {
	b := strings.builder_make(allocator)
	defer strings.builder_destroy(&b)
	strings.write_byte(&b, '[')
	if expose {
		write_address_json(&b, addr)
	}
	strings.write_byte(&b, ']')
	return finish_json_builder(&b, allocator)
}

// wallet_eth_accounts answers eth_accounts (require_request=false) and
// eth_requestAccounts. Legacy trusted-local mode keeps its historical
// behavior. In origin mode eth_accounts exposes the signer only when
// the caller's origin holds a grant for it; eth_requestAccounts prompts
// once through the approval hook and records the grant on approval.
@(private, require_results)
wallet_eth_accounts :: proc(c: ^Client, caller: Wallet_Caller, trusted_local: bool, require_request: bool, params_json: string, allocator: runtime.Allocator) -> (string, Error) {
	addr, has_signer := client_signer_address(c)
	if trusted_local {
		if require_request && !has_signer {
			return "", unauthorized()
		}
		return format_accounts_json(addr, has_signer, allocator)
	}
	granted, has_grant := origin_permissions_lookup(caller.permissions, caller.origin)
	if has_signer && has_grant && granted == addr {
		return format_accounts_json(addr, true, allocator)
	}
	if !require_request {
		return format_accounts_json(addr, false, allocator)
	}
	if !has_signer {
		return "", unauthorized()
	}
	req := Approval_Request{
		method      = "eth_requestAccounts",
		params_json = params_json,
		account     = addr,
		chain_id    = c.chain_id,
		origin      = caller.origin,
	}
	if aerr := check_approval(c, req); aerr != nil {
		return "", aerr
	}
	if gerr := origin_permissions_grant(caller.permissions, caller.origin, addr); gerr != nil {
		return "", gerr
	}
	return format_accounts_json(addr, true, allocator)
}

@(private, require_results)
wallet_personal_sign :: proc(c: ^Client, caller: Wallet_Caller, trusted_local: bool, params_json: string, allocator: runtime.Allocator) -> (string, Error) {
	root, arr, perr := parse_params(params_json, allocator)
	if perr != nil {
		return "", perr
	}
	defer json.destroy_value(root, allocator)
	data_hex, data_ok := param_string(arr, 0)
	addr_hex, addr_ok := param_string(arr, 1)
	if !data_ok || !addr_ok {
		return "", invalid_params()
	}
	addr, aerr := rpc.parse_data_address(addr_hex)
	if aerr != nil {
		return "", invalid_params()
	}
	s, has_signer := &c.signer.?
	if !has_signer {
		return "", unauthorized()
	}
	signer_addr := signer.signer_address(s)
	if addr != signer_addr {
		return "", unauthorized()
	}
	if oerr := require_origin_account(caller, trusted_local, signer_addr); oerr != nil {
		return "", oerr
	}
	data, derr := rpc.parse_data_bytes(data_hex, allocator)
	if derr != nil {
		return "", invalid_params()
	}
	defer delete(data, allocator)
	req := Approval_Request{
		method      = "personal_sign",
		params_json = params_json,
		account     = signer_addr,
		chain_id    = c.chain_id,
		message     = data,
		origin      = caller.origin,
	}
	if aerr2 := check_approval(c, req); aerr2 != nil {
		return "", aerr2
	}
	sig, serr := signer.signer_sign_message(s, data)
	if serr != .None {
		return "", Error(serr)
	}
	return format_signature_json(sig, allocator)
}

@(private, require_results)
wallet_eth_sign :: proc(c: ^Client, caller: Wallet_Caller, trusted_local: bool, params_json: string, allocator: runtime.Allocator) -> (string, Error) {
	root, arr, perr := parse_params(params_json, allocator)
	if perr != nil {
		return "", perr
	}
	defer json.destroy_value(root, allocator)
	addr_hex, addr_ok := param_string(arr, 0)
	data_hex, data_ok := param_string(arr, 1)
	if !addr_ok || !data_ok {
		return "", invalid_params()
	}
	addr, aerr := rpc.parse_data_address(addr_hex)
	if aerr != nil {
		return "", invalid_params()
	}
	s, has_signer := &c.signer.?
	if !has_signer {
		return "", unauthorized()
	}
	signer_addr := signer.signer_address(s)
	if addr != signer_addr {
		return "", unauthorized()
	}
	if oerr := require_origin_account(caller, trusted_local, signer_addr); oerr != nil {
		return "", oerr
	}
	data, derr := rpc.parse_data_bytes(data_hex, allocator)
	if derr != nil {
		return "", invalid_params()
	}
	defer delete(data, allocator)
	if len(data) != 32 {
		return "", invalid_params()
	}
	req := Approval_Request{
		method      = "eth_sign",
		params_json = params_json,
		account     = signer_addr,
		chain_id    = c.chain_id,
		message     = data,
		origin      = caller.origin,
	}
	if aerr2 := check_approval(c, req); aerr2 != nil {
		return "", aerr2
	}
	hash: types.Hash
	copy(hash[:], data)
	sig, serr := signer.signer_sign_hash(s, hash)
	if serr != .None {
		return "", Error(serr)
	}
	return format_signature_json(sig, allocator)
}

@(private, require_results)
wallet_sign_typed_data_v4 :: proc(c: ^Client, caller: Wallet_Caller, trusted_local: bool, params_json: string, allocator: runtime.Allocator) -> (string, Error) {
	root, arr, perr := parse_params(params_json, allocator)
	if perr != nil {
		return "", perr
	}
	defer json.destroy_value(root, allocator)
	addr_hex, addr_ok := param_string(arr, 0)
	typed_json, typed_ok := param_string(arr, 1)
	if !addr_ok || !typed_ok {
		return "", invalid_params()
	}
	addr, aerr := rpc.parse_data_address(addr_hex)
	if aerr != nil {
		return "", invalid_params()
	}
	s, has_signer := &c.signer.?
	if !has_signer {
		return "", unauthorized()
	}
	signer_addr := signer.signer_address(s)
	if addr != signer_addr {
		return "", unauthorized()
	}
	if oerr := require_origin_account(caller, trusted_local, signer_addr); oerr != nil {
		return "", oerr
	}
	td, terr := eip712.parse_typed_data_json(transmute([]u8)typed_json, allocator)
	if terr != .None {
		if terr == .Alloc_Failed {
			return "", Error(Client_Error.Alloc_Failed)
		}
		return "", invalid_params()
	}
	defer eip712.typed_data_destroy(&td, allocator)
	req := Approval_Request{
		method          = "eth_signTypedData_v4",
		params_json     = params_json,
		account         = signer_addr,
		chain_id        = c.chain_id,
		typed_data_json = transmute([]u8)typed_json,
		origin          = caller.origin,
	}
	if aerr2 := check_approval(c, req); aerr2 != nil {
		return "", aerr2
	}
	sig, serr := signer.signer_sign_typed_data(s, &td, allocator)
	if serr != .None {
		return "", Error(serr)
	}
	return format_signature_json(sig, allocator)
}

@(private, require_results)
wallet_send_transaction :: proc(c: ^Client, caller: Wallet_Caller, trusted_local: bool, params_json: string, allocator: runtime.Allocator) -> (string, Error) {
	root, arr, perr := parse_params(params_json, allocator)
	if perr != nil {
		return "", perr
	}
	defer json.destroy_value(root, allocator)
	if len(arr) < 1 {
		return "", invalid_params()
	}
	obj, ok := arr[0].(json.Object)
	if !ok {
		return "", invalid_params()
	}
	s, has_signer := &c.signer.?
	if !has_signer {
		return "", unauthorized()
	}
	signer_addr := signer.signer_address(s)
	if oerr := require_origin_account(caller, trusted_local, signer_addr); oerr != nil {
		return "", oerr
	}
	req, rerr := parse_tx_request(obj, signer_addr, allocator)
	if rerr != nil {
		return "", rerr
	}
	defer tx_request_destroy(&req, allocator)
	tx_copy := req
	approval := Approval_Request{
		method      = "eth_sendTransaction",
		params_json = params_json,
		account     = signer_addr,
		chain_id    = c.chain_id,
		tx          = tx_copy,
		origin      = caller.origin,
	}
	if aerr := check_approval(c, approval); aerr != nil {
		return "", aerr
	}
	hash, serr := send_tx(c, req, allocator)
	if serr != nil {
		return "", serr
	}
	return format_hash_json(hash, allocator)
}

@(private, require_results)
wallet_switch_chain :: proc(c: ^Client, params_json: string, allocator: runtime.Allocator) -> (string, Error) {
	if !c.switch_chain_enabled {
		return "", Error(Eip1193_Error{code = EIP1193_UNSUPPORTED_METHOD, message = "wallet_switchEthereumChain is not supported"})
	}
	root, arr, perr := parse_params(params_json, allocator)
	if perr != nil {
		return "", perr
	}
	defer json.destroy_value(root, allocator)
	if len(arr) < 1 {
		return "", invalid_params()
	}
	obj, ok := arr[0].(json.Object)
	if !ok {
		return "", invalid_params()
	}
	cid_v, has := obj["chainId"]
	if !has {
		return "", invalid_params()
	}
	cid_s, sok := json_string_value(cid_v)
	if !sok {
		return "", invalid_params()
	}
	requested, qerr := rpc.parse_quantity_u64(cid_s)
	if qerr != nil {
		return "", invalid_params()
	}
	if target, has_target := c.switch_chain_target.?; has_target && target != requested {
		return "", Error(Eip1193_Error{code = EIP1193_INVALID_PARAMS, message = "Unsupported chain"})
	}
	c.chain_id = requested
	b := strings.builder_make(allocator)
	defer strings.builder_destroy(&b)
	strings.write_string(&b, "null")
	return finish_json_builder(&b, allocator)
}

@(private, require_results)
wallet_rpc_passthrough :: proc(
	c: ^Client,
	caller: Wallet_Caller,
	trusted_local: bool,
	method: string,
	params_json: string,
	allocator: runtime.Allocator,
) -> (string, Error) {
	// Origin mode never forwards arbitrary methods: only explicit safe
	// reads may reach the transport, so signing, submission and wallet
	// state methods cannot bypass the handlers above.
	if !trusted_local && !is_safe_read_method(method) {
		return "", Error(Eip1193_Error{code = EIP1193_UNSUPPORTED_METHOD, message = "Unsupported method"})
	}
	root, _, perr := parse_params(params_json, allocator)
	if perr != nil {
		return "", perr
	}
	defer json.destroy_value(root, allocator)
	trimmed := strings.trim_space(params_json)
	b := strings.builder_make(allocator)
	defer strings.builder_destroy(&b)
	id := rpc.client_next_id(&c.rpc)
	rpc.request_begin(&b, id, method)
	if len(trimmed) > 2 {
		strings.write_string(&b, trimmed[1:len(trimmed) - 1])
	}
	rpc.request_end(&b)
	body, terr := rpc.transport_send(c.rpc.transport, transmute([]u8)strings.to_string(b), allocator)
	if terr != nil {
		return "", map_rpc_error(terr)
	}
	defer if len(body) > 0 {
		delete(body, allocator)
	}
	resp, rerr := rpc.parse_response(string(body), allocator)
	if rerr != nil {
		return "", map_rpc_error(rerr)
	}
	if rid, has := resp.id.?; !has || rid != id {
		rpc.rpc_response_destroy(&resp, allocator)
		return "", internal_error()
	}
	if rpc_err, has := resp.error.?; has {
		resp.error = nil
		rpc.rpc_response_destroy(&resp, allocator)
		return "", Error(rpc_err)
	}
	if len(resp.result) == 0 {
		rpc.rpc_response_destroy(&resp, allocator)
		return "", internal_error()
	}
	result := resp.result
	resp.result = ""
	rpc.rpc_response_destroy(&resp, allocator)
	return result, nil
}
