package client

import "core:strings"
import abi "onaz:chain/evm/abi"
import rpc "onaz:chain/evm/rpc"
import signer "onaz:chain/evm/signer"
import tx "onaz:chain/evm/tx"
import types "onaz:chain/evm/types"


// EIP-1193 wallet request router. A wallet built on onaz answers dApp
// requests with wallet_handle_request. It implements chain id, accounts,
// personal_sign, opt-in eth_sign, eth_signTypedData_v4, eth_sendTransaction
// and an opt-in wallet_switchEthereumChain; every other eth_* method is
// passed through to the RPC transport.

EIP1193_USER_REJECTED :: i64(4001)
EIP1193_UNAUTHORIZED :: i64(4100)
EIP1193_UNSUPPORTED_METHOD :: i64(4200)
EIP1193_INVALID_PARAMS :: i64(-32602)
EIP1193_INTERNAL_ERROR :: i64(-32603)

// Eip1193_Error carries an EIP-1193 / EIP-1474 error code. message is a
// static literal (no ownership).
Eip1193_Error :: struct {
	code:    i64,
	message: string,
}

// Approval_Request is passed to the client's approval hook before any
// signing. All slices are borrowed for the duration of the hook call.
Approval_Request :: struct {
	method:          string,
	params_json:     string,
	account:         types.Address,
	chain_id:        Maybe(u64),
	message:         []u8,
	typed_data_json: []u8,
	tx:              Maybe(Tx_Request),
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
	case rpc.Transport_Error, rpc.Decode_Error, tx.Error, signer.Error, abi.Error, types.Error:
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

// wallet_handle_request answers one EIP-1193 JSON-RPC request. It returns
// the raw JSON result text, owned by the caller (delete with allocator).
// The approval hook is called before any signing; denial returns error
// code 4001. Unknown non-eth methods return 4200; other eth_* methods are
// passed through to the RPC transport. eth_sign is refused with 4200
// unless Client.allow_eth_sign is explicitly enabled.
@(require_results)
wallet_handle_request :: proc(
	c: ^Client,
	method: string,
	params_json: string,
	allocator := context.allocator,
) -> (string, Error) {
	if c == nil {
		return "", Error(Client_Error.Null_Client)
	}
	switch method {
	case "eth_chainId":
		return wallet_eth_chain_id(c, allocator)
	case "eth_accounts":
		return wallet_eth_accounts(c, false, allocator)
	case "eth_requestAccounts":
		return wallet_eth_accounts(c, true, allocator)
	case "personal_sign":
		return wallet_personal_sign(c, params_json, allocator)
	case "eth_sign":
		if !c.allow_eth_sign {
			return "", Error(Eip1193_Error{code = EIP1193_UNSUPPORTED_METHOD, message = "eth_sign is disabled"})
		}
		return wallet_eth_sign(c, params_json, allocator)
	case "eth_signTypedData_v4":
		return wallet_sign_typed_data_v4(c, params_json, allocator)
	case "eth_sendTransaction":
		return wallet_send_transaction(c, params_json, allocator)
	case "wallet_switchEthereumChain":
		return wallet_switch_chain(c, params_json, allocator)
	}
	if strings.has_prefix(method, "eth_") {
		return wallet_rpc_passthrough(c, method, params_json, allocator)
	}
	return "", Error(Eip1193_Error{code = EIP1193_UNSUPPORTED_METHOD, message = "Unsupported method"})
}
