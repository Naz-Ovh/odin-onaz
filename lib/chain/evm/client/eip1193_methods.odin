package client

import "base:runtime"
import "core:encoding/json"
import "core:strings"
import eip712 "onaz:chain/evm/eip712"
import rpc "onaz:chain/evm/rpc"
import signer "onaz:chain/evm/signer"
import tx "onaz:chain/evm/tx"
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
	// The prompt may have rotated or removed the signer: never grant or
	// return an address that the hook did not approve.
	now_addr, has_now := client_signer_address(c)
	if !has_now || now_addr != addr {
		return "", unauthorized()
	}
	if gerr := origin_permissions_grant(caller.permissions, caller.origin, now_addr); gerr != nil {
		return "", gerr
	}
	return format_accounts_json(now_addr, true, allocator)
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
	fresh, verr := verify_approval_state(c, caller, trusted_local, signer_addr, nil, allocator)
	if verr != nil {
		return "", verr
	}
	sig, serr := signer.signer_sign_message(fresh, data)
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
	fresh, verr := verify_approval_state(c, caller, trusted_local, signer_addr, nil, allocator)
	if verr != nil {
		return "", verr
	}
	hash: types.Hash
	copy(hash[:], data)
	sig, serr := signer.signer_sign_hash(fresh, hash)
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
	domain_chain, names_chain, domain_err := typed_data_domain_chain(td.domain)
	if domain_err != nil {
		return "", domain_err
	}
	approval_chain := c.chain_id
	expected_chain: Maybe(u64) = nil
	if names_chain {
		active_chain, acerr := actual_chain_id(c, allocator)
		if acerr != nil {
			return "", acerr
		}
		if active_chain != domain_chain {
			return "", Error(Eip1193_Error{code = EIP1193_INVALID_PARAMS, message = "Chain mismatch"})
		}
		approval_chain = active_chain
		expected_chain = domain_chain
	}
	req := Approval_Request{
		method          = "eth_signTypedData_v4",
		params_json     = params_json,
		account         = signer_addr,
		chain_id        = approval_chain,
		typed_data_json = transmute([]u8)typed_json,
		origin          = caller.origin,
	}
	if aerr2 := check_approval(c, req); aerr2 != nil {
		return "", aerr2
	}
	fresh, verr := verify_approval_state(c, caller, trusted_local, signer_addr, expected_chain, allocator)
	if verr != nil {
		return "", verr
	}
	sig, serr := signer.signer_sign_typed_data(fresh, &td, allocator)
	if serr != .None {
		return "", Error(serr)
	}
	return format_signature_json(sig, allocator)
}

// filled_tx_chain_id extracts the concrete chain id from a filled tx.
@(private, require_results)
filled_tx_chain_id :: proc(filled: tx.Tx) -> (u64, bool) {
	switch v in filled {
	case tx.Legacy_Tx:
		if cid, ok := v.chain_id.?; ok {
			return cid, true
		}
		return 0, false
	case tx.Eip2930_Tx:
		return v.chain_id, true
	case tx.Eip1559_Tx:
		return v.chain_id, true
	case tx.Eip7702_Tx:
		return v.chain_id, true
	}
	return 0, false
}

// tx_request_from_filled builds a borrowed, fully-filled Tx_Request view
// of filled for the approval hook. Slices alias filled's owned slices;
// the view must never be passed to tx_request_destroy.
@(private, require_results)
tx_request_from_filled :: proc(filled: tx.Tx, from: types.Address) -> Tx_Request {
	req := Tx_Request{from = from}
	switch v in filled {
	case tx.Legacy_Tx:
		req.chain_id = v.chain_id
		req.to = v.to
		req.value = v.value
		req.data = v.input
		req.nonce = v.nonce
		req.gas_limit = v.gas_limit
		req.gas_price = v.gas_price
		req.kind = tx.Tx_Type.Legacy
	case tx.Eip2930_Tx:
		req.chain_id = v.chain_id
		req.to = v.to
		req.value = v.value
		req.data = v.input
		req.nonce = v.nonce
		req.gas_limit = v.gas_limit
		req.gas_price = v.gas_price
		req.access_list = v.access_list
		req.kind = tx.Tx_Type.Eip_2930
	case tx.Eip1559_Tx:
		req.chain_id = v.chain_id
		req.to = v.to
		req.value = v.value
		req.data = v.input
		req.nonce = v.nonce
		req.gas_limit = v.gas_limit
		req.max_fee_per_gas = v.max_fee_per_gas
		req.max_priority_fee_per_gas = v.max_priority_fee_per_gas
		req.access_list = v.access_list
		req.kind = tx.Tx_Type.Eip_1559
	case tx.Eip7702_Tx:
		req.chain_id = v.chain_id
		req.to = v.to
		req.value = v.value
		req.data = v.input
		req.nonce = v.nonce
		req.gas_limit = v.gas_limit
		req.max_fee_per_gas = v.max_fee_per_gas
		req.max_priority_fee_per_gas = v.max_priority_fee_per_gas
		req.access_list = v.access_list
		req.authorization_list = v.authorization_list
		req.kind = tx.Tx_Type.Eip_7702
	}
	return req
}

// actual_chain_id queries the live RPC endpoint (never the cache) and
// refreshes the client chain cache from the verified answer.
@(private, require_results)
actual_chain_id :: proc(c: ^Client, allocator: runtime.Allocator) -> (u64, Error) {
	cid, rerr := rpc.chain_id(&c.rpc, allocator)
	if rerr != nil {
		return 0, map_rpc_error(rerr)
	}
	c.chain_id = cid
	return cid, nil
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
	// Fill exactly once. The approval hook sees the complete filled
	// transaction, and that same transaction is signed below.
	act_chain, act_err := actual_chain_id(c, allocator)
	if act_err != nil {
		return "", act_err
	}
	filled, ferr := fill_tx(c, req, allocator)
	if ferr != nil {
		return "", ferr
	}
	defer tx.tx_destroy(&filled, allocator)
	filled_chain, chain_ok := filled_tx_chain_id(filled)
	if !chain_ok || filled_chain != act_chain {
		return "", Error(Eip1193_Error{code = EIP1193_INVALID_PARAMS, message = "Chain mismatch"})
	}
	view := tx_request_from_filled(filled, signer_addr)
	approval := Approval_Request{
		method      = "eth_sendTransaction",
		params_json = params_json,
		account     = signer_addr,
		chain_id    = filled_chain,
		tx          = view,
		origin      = caller.origin,
		filled_tx   = filled,
	}
	if aerr := check_approval(c, approval); aerr != nil {
		return "", aerr
	}
	// The prompt may have taken time or mutated wallet state: verify the
	// same signer, the same permission and the same actual chain still
	// hold before signing. Never refill; any drift rejects the request.
	if _, verr := verify_approval_state(c, caller, trusted_local, signer_addr, filled_chain, allocator); verr != nil {
		return "", verr
	}
	hash, serr := send_filled_tx(c, filled, allocator)
	if serr != nil {
		return "", serr
	}
	return format_hash_json(hash, allocator)
}

// wallet_switch_chain atomically selects a new network. The host
// provider builds a NEW owned candidate rpc.Client for the requested
// chain without touching the live client; the candidate's actual chain
// is verified via eth_chainId on the candidate itself, and only then is
// the live client swapped (old client destroyed, cache set to the
// verified chain). Every failure destroys the candidate and leaves the
// live client and its chain cache exactly as they were.
@(private, require_results)
wallet_switch_chain :: proc(c: ^Client, caller: Wallet_Caller, params_json: string, allocator: runtime.Allocator) -> (string, Error) {
	if !c.switch_chain_enabled || c.switch_chain == nil {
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
	if qerr != nil || requested == 0 {
		return "", invalid_params()
	}
	if target, has_target := c.switch_chain_target.?; has_target && target != requested {
		return "", Error(Eip1193_Error{code = EIP1193_INVALID_PARAMS, message = "Unsupported chain"})
	}
	acct, _ := client_signer_address(c)
	approval := Approval_Request{
		method      = "wallet_switchEthereumChain",
		params_json = params_json,
		account     = acct,
		chain_id    = requested,
		origin      = caller.origin,
	}
	if aerr := check_approval(c, approval); aerr != nil {
		return "", aerr
	}
	// The host may disable switching while the approval prompt is open.
	if !c.switch_chain_enabled || c.switch_chain == nil {
		return "", Error(Eip1193_Error{code = EIP1193_UNSUPPORTED_METHOD, message = "Switching disabled"})
	}
	if target, restricted := c.switch_chain_target.?; restricted && target != requested {
		return "", invalid_params()
	}
	candidate, known := c.switch_chain(c.switch_chain_user, requested)
	if !known {
		// The provider contract returns a zero client on false, so this
		// is safe and also prevents a leak from a misbehaving provider.
		rpc.client_destroy(&candidate)
		return "", Error(Eip1193_Error{code = EIP1193_UNRECOGNIZED_CHAIN, message = "Unrecognized chain"})
	}
	actual, verr := rpc.chain_id(&candidate, allocator)
	if verr != nil {
		rpc.client_destroy(&candidate)
		return "", map_rpc_error(verr)
	}
	if actual != requested {
		rpc.client_destroy(&candidate)
		return "", Error(Eip1193_Error{code = EIP1193_UNRECOGNIZED_CHAIN, message = "Unrecognized chain"})
	}
	// Allocate the reply before committing the swap so failure leaves the live client intact.
	result, alloc_err := clone_string_alloc("null", allocator)
	if alloc_err != nil {
		rpc.client_destroy(&candidate)
		return "", alloc_err
	}
	old := c.rpc
	c.rpc = candidate
	rpc.client_destroy(&old)
	c.chain_id = requested
	c.chain_epoch += 1
	return result, nil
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
