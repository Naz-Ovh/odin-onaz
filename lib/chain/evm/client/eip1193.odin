package client

import "base:runtime"
import "core:strings"
import abi "onaz:chain/evm/abi"
import eip712 "onaz:chain/evm/eip712"
import rpc "onaz:chain/evm/rpc"
import signer "onaz:chain/evm/signer"
import txpkg "onaz:chain/evm/tx"
import types "onaz:chain/evm/types"


// EIP-1193 wallet request router. A wallet built on onaz answers dApp
// requests with wallet_handle_request (legacy trusted-local mode) or
// wallet_handle_request_from (origin-bound mode). It implements chain
// id, accounts, personal_sign, opt-in eth_sign, eth_signTypedData_v4,
// eth_sendTransaction and an opt-in wallet_switchEthereumChain. In
// origin mode, account access and signing require a permission granted
// to the caller's origin and RPC passthrough is limited to safe reads.
// eth_sendTransaction fills once, shows the approval hook the exact
// filled transaction, and never refills after prompting. Switching
// requires a host-supplied candidate rpc.Client for the target chain;
// the swap commits only after the candidate's actual chain verifies.

EIP1193_USER_REJECTED :: i64(4001)
EIP1193_UNAUTHORIZED :: i64(4100)
EIP1193_UNSUPPORTED_METHOD :: i64(4200)
EIP1193_INVALID_PARAMS :: i64(-32602)
EIP1193_INTERNAL_ERROR :: i64(-32603)
EIP1193_UNRECOGNIZED_CHAIN :: i64(4902)

// Eip1193_Error carries an EIP-1193 / EIP-1474 error code. message is a
// static literal (no ownership).
Eip1193_Error :: struct {
	code:    i64,
	message: string,
}

// Approval_Request is passed to the client's approval hook before any
// signing. All slices and origin are borrowed for the duration of the
// hook call; origin is empty in legacy trusted-local mode. For
// eth_sendTransaction, tx is a fully-filled borrowed view of filled_tx
// (every field concrete) and filled_tx is the exact owned transaction
// that will be signed without refilling; neither may be destroyed or
// retained by the hook.
Approval_Request :: struct {
	method:          string,
	params_json:     string,
	account:         types.Address,
	chain_id:        Maybe(u64),
	message:         []u8,
	typed_data_json: []u8,
	tx:              Maybe(Tx_Request),
	origin:          string,
	filled_tx:       Maybe(txpkg.Tx),
}

@(private, require_results)
invalid_params :: proc() -> Error {
	return Error(Eip1193_Error{code = EIP1193_INVALID_PARAMS, message = "Invalid params"})
}

@(private, require_results)
unauthorized :: proc() -> Error {
	return Error(Eip1193_Error{code = EIP1193_UNAUTHORIZED, message = "Unauthorized"})
}

@(private, require_results)
internal_error :: proc() -> Error {
	return Error(Eip1193_Error{code = EIP1193_INTERNAL_ERROR, message = "Internal error"})
}

// error_code maps any package error to its JSON-RPC error code. EIP-1193
// and server Rpc_Error codes are preserved; other errors map to -32603.
error_code :: proc(err: Error) -> i64 {
	switch v in err {
	case nil:
		return EIP1193_INTERNAL_ERROR
	case Eip1193_Error:
		return v.code
	case rpc.Rpc_Error:
		return v.code
	case Client_Error:
		if v == .Invalid_Params || v == .Invalid_Log || v == .Invalid_Receipt {
			return EIP1193_INVALID_PARAMS
		}
		return EIP1193_INTERNAL_ERROR
	case Revert:
		return EIP1193_INTERNAL_ERROR
	case rpc.Transport_Error, rpc.Decode_Error, txpkg.Error, signer.Error, abi.Error, types.Error:
		return EIP1193_INTERNAL_ERROR
	}
	return EIP1193_INTERNAL_ERROR
}

@(private, require_results)
check_approval :: proc(c: ^Client, req: Approval_Request) -> Error {
	// Secure default: with no approval hook, every signing request is
	// rejected (4001). A wallet must opt in by setting Client.approve.
	if c.approve == nil {
		return Error(Eip1193_Error{code = EIP1193_USER_REJECTED, message = "No approval hook configured"})
	}
	if c.approve(c.approve_user, req) {
		return nil
	}
	return Error(Eip1193_Error{code = EIP1193_USER_REJECTED, message = "User rejected the request"})
}

// typed_data_domain_chain returns the chainId named by a typed-data domain,
// if any. A named chainId must be a uint256 that fits u64.
@(private, require_results)
typed_data_domain_chain :: proc(domain: eip712.Val_Struct) -> (chain_id: u64, named: bool, err: Error) {
	for field in domain.fields {
		if field.name != "chainId" {
			continue
		}
		uv, ok := field.value.(eip712.Val_Uint)
		if !ok {
			return 0, true, invalid_params()
		}
		cid, cerr := types.u256_to_u64(uv.value)
		if cerr != .None {
			return 0, true, invalid_params()
		}
		return cid, true, nil
	}
	return 0, false, nil
}

// verify_approval_state re-checks signer, origin grant and (when requested)
// the live chain after approval, returning the fresh signer to use.
@(private, require_results)
verify_approval_state :: proc(
	c: ^Client,
	caller: Wallet_Caller,
	trusted_local: bool,
	account: types.Address,
	expected_chain: Maybe(u64),
	allocator: runtime.Allocator,
) -> (^signer.Signer, Error) {
	// Transport I/O may re-enter the wallet, so check the chain first.
	if want_chain, check_chain := expected_chain.?; check_chain {
		now_chain, cerr := actual_chain_id(c, allocator)
		if cerr != nil {
			return nil, cerr
		}
		if now_chain != want_chain {
			return nil, Error(Eip1193_Error{code = EIP1193_INVALID_PARAMS, message = "Chain changed"})
		}
	}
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

// wallet_handle_request answers one EIP-1193 JSON-RPC request in legacy
// trusted-local mode: the in-process caller is fully trusted, accounts
// are exposed without an origin grant, and unknown eth_* methods are
// passed through to the RPC transport. It returns the raw JSON result
// text, owned by the caller (delete with allocator). The approval hook
// is called before any signing; denial returns error code 4001. Unknown
// non-eth methods return 4200. eth_sign is refused with 4200 unless
// Client.allow_eth_sign is explicitly enabled.
@(require_results)
wallet_handle_request :: proc(
	c: ^Client,
	method: string,
	params_json: string,
	allocator := context.allocator,
) -> (string, Error) {
	return wallet_handle_request_impl(c, Wallet_Caller{}, true, method, params_json, allocator)
}

// wallet_handle_request_from answers one request for an identified
// caller whose canonical origin already passed host validation. The
// caller must carry a valid origin and a non-nil permission store;
// empty origins and nil stores are rejected with 4100 before any method
// runs. In origin mode: eth_accounts/requestAccounts and every signing
// or submission method require the caller's origin to hold a grant for
// the signer account; wallet_switchEthereumChain needs the switch
// opt-in plus a switch provider (4200 without one) and user approval;
// RPC passthrough is limited to explicit safe reads, so no signing or
// wallet method can be smuggled through it. Result ownership matches
// wallet_handle_request.
@(require_results)
wallet_handle_request_from :: proc(
	c: ^Client,
	caller: Wallet_Caller,
	method: string,
	params_json: string,
	allocator := context.allocator,
) -> (string, Error) {
	return wallet_handle_request_impl(c, caller, false, method, params_json, allocator)
}

@(private, require_results)
wallet_handle_request_impl :: proc(
	c: ^Client,
	caller: Wallet_Caller,
	trusted_local: bool,
	method: string,
	params_json: string,
	allocator: runtime.Allocator,
) -> (string, Error) {
	if c == nil {
		return "", Error(Client_Error.Null_Client)
	}
	if !trusted_local {
		if err := check_caller(caller); err != nil {
			return "", err
		}
	}
	switch method {
	case "eth_chainId":
		return wallet_eth_chain_id(c, allocator)
	case "eth_accounts":
		return wallet_eth_accounts(c, caller, trusted_local, false, params_json, allocator)
	case "eth_requestAccounts":
		return wallet_eth_accounts(c, caller, trusted_local, true, params_json, allocator)
	case "personal_sign":
		return wallet_personal_sign(c, caller, trusted_local, params_json, allocator)
	case "eth_sign":
		if !c.allow_eth_sign {
			return "", Error(Eip1193_Error{code = EIP1193_UNSUPPORTED_METHOD, message = "eth_sign is disabled"})
		}
		return wallet_eth_sign(c, caller, trusted_local, params_json, allocator)
	case "eth_signTypedData_v4":
		return wallet_sign_typed_data_v4(c, caller, trusted_local, params_json, allocator)
	case "eth_sendTransaction":
		return wallet_send_transaction(c, caller, trusted_local, params_json, allocator)
	case "wallet_switchEthereumChain":
		return wallet_switch_chain(c, caller, params_json, allocator)
	}
	if strings.has_prefix(method, "eth_") {
		return wallet_rpc_passthrough(c, caller, trusted_local, method, params_json, allocator)
	}
	return "", Error(Eip1193_Error{code = EIP1193_UNSUPPORTED_METHOD, message = "Unsupported method"})
}
