package client

import "base:runtime"
import abi "onaz:chain/evm/abi"
import rpc "onaz:chain/evm/rpc"
import signer "onaz:chain/evm/signer"
import tx "onaz:chain/evm/tx"
import types "onaz:chain/evm/types"

// High-level EVM client: composes the rpc, abi, tx, eip712, signer and
// types packages into an ergonomic layer for dApps and wallets. It owns
// the wrapped rpc.Client and, when supplied, the signer.
//
// A higher-level client uses Client for reads, transaction filling,
// signing, sending and receipt polling. Every low-level building block
// remains public so callers can compose their own path.

Client_Error :: enum {
	None,
	Null_Client,
	Missing_Signer,
	Missing_From,
	Missing_To,
	Missing_Authorization_List,
	Unsupported_Field,
	No_Base_Fee,
	Fee_Overflow,
	Invalid_Params,
	Invalid_Log,
	Invalid_Receipt,
	Timeout,
	Null_Result,
	Alloc_Failed,
	Internal,
}

// Revert is returned when eth_call fails with revert data that decodes
// through abi.decode_revert. reason is a borrowed view into decoded
// (the Error(string) message, or a short description for panic/custom
// errors); destroy the value with error_destroy or revert_destroy.
Revert :: struct {
	decoded: abi.Decoded_Revert,
	reason:  string,
}

// Error is the single error union returned by this package. It includes
// the underlying package error enums plus client-level and EIP-1193
// errors. Call error_destroy when finished with an error that may own
// strings or revert payloads (Rpc_Error, Revert).
Error :: union {
	Client_Error,
	Eip1193_Error,
	Revert,
	rpc.Transport_Error,
	rpc.Rpc_Error,
	rpc.Decode_Error,
	tx.Error,
	signer.Error,
	abi.Error,
	types.Error,
}

// Tx_Request describes a transaction to fill, sign and send. Every field
// is optional; fill_tx only fills absent fields and never overrides a
// value the caller set. data, access_list and authorization_list are
// borrowed by fill_tx and cloned into the returned owned tx.Tx.
Tx_Request :: struct {
	from:                     Maybe(types.Address),
	to:                       Maybe(types.Address),
	value:                    Maybe(types.U256),
	data:                     Maybe([]u8),
	nonce:                    Maybe(u64),
	gas_limit:                Maybe(u64),
	max_fee_per_gas:          Maybe(types.U256),
	max_priority_fee_per_gas: Maybe(types.U256),
	gas_price:                Maybe(types.U256),
	access_list:              Maybe([]tx.Access_List_Item),
	chain_id:                 Maybe(u64),
	authorization_list:       Maybe([]tx.Signed_Authorization),
	kind:                     Maybe(tx.Tx_Type),
}

// Client wraps an rpc.Client and an optional signer. The caller moves a
// signer into client_init; whichever owns a signer destroys it exactly
// once (client_destroy does this for the client's copy).
Client :: struct {
	rpc:                   rpc.Client,
	signer:                Maybe(signer.Signer),
	chain_id:              Maybe(u64),
	chain_epoch:           u64,
	allocator:             runtime.Allocator,
	approve_user:          rawptr,
	approve:               proc(user: rawptr, req: Approval_Request) -> bool,
	allow_eth_sign:        bool,
	switch_chain_enabled:  bool,
	switch_chain_target:   Maybe(u64),
	switch_chain_user:     rawptr,
	switch_chain:          proc(user: rawptr, chain_id: u64) -> (rpc.Client, bool),
}

// client_init wraps an rpc.Client in a high-level client. The rpc client
// is moved into the result. When a signer is supplied the client takes
// ownership of it and client_destroy wipes/destroys it.
client_init :: proc(rpc_client: rpc.Client, sign_signer: Maybe(signer.Signer) = nil, allocator := context.allocator) -> Client {
	return Client{
		rpc = rpc_client,
		signer = sign_signer,
		allocator = allocator,
	}
}

// client_destroy releases the rpc transport and any signer owned by c.
// It is safe on a zero Client and a nil pointer.
client_destroy :: proc(c: ^Client) {
	if c == nil {
		return
	}
	if s, ok := &c.signer.?; ok {
		signer.signer_destroy(s)
	}
	c.signer = nil
	c.chain_id = nil
	c.chain_epoch = 0
	rpc.client_destroy(&c.rpc)
}

// client_set_approval_hook installs the EIP-1193 user-approval callback.
// With no hook installed, every signing request is rejected with 4001;
// wallets must opt in by setting a hook.
client_set_approval_hook :: proc(c: ^Client, user: rawptr, hook: proc(user: rawptr, req: Approval_Request) -> bool) {
	if c == nil {
		return
	}
	c.approve_user = user
	c.approve = hook
}

// client_set_switch_chain_provider installs the host hook that builds a
// candidate rpc.Client for wallet_switchEthereumChain. The hook returns
// a NEW owned rpc.Client (built for chain_id, never the live client)
// and true when the chain is known, or a zero rpc.Client and false when
// it is not. On true the wallet owns the candidate: it verifies the
// candidate's actual chain, then destroys the old client on success or
// the candidate on failure. With switch_chain_enabled set but no
// provider, switching is refused with 4200.
client_set_switch_chain_provider :: proc(c: ^Client, user: rawptr, hook: proc(user: rawptr, chain_id: u64) -> (rpc.Client, bool)) {
	if c == nil {
		return
	}
	c.switch_chain_user = user
	c.switch_chain = hook
}

// tx_request_destroy releases slices owned by a Tx_Request created by a
// token transfer helper or parsed from an EIP-1193 request. Do not pass
// a request whose data/access_list slices are borrowed from the caller.
tx_request_destroy :: proc(req: ^Tx_Request, allocator := context.allocator) {
	if req == nil {
		return
	}
	if data, ok := req.data.?; ok {
		if len(data) > 0 {
			delete(data, allocator)
		}
	}
	if list, ok := req.access_list.?; ok {
		for item in list {
			if len(item.storage_keys) > 0 {
				delete(item.storage_keys, allocator)
			}
		}
		if len(list) > 0 {
			delete(list, allocator)
		}
	}
	if auths, ok := req.authorization_list.?; ok {
		if len(auths) > 0 {
			delete(auths, allocator)
		}
	}
	req^ = {}
}

// revert_destroy releases the decoded revert payload with allocator.
revert_destroy :: proc(r: ^Revert, allocator := context.allocator) {
	if r == nil {
		return
	}
	decoded := r.decoded
	abi.decoded_revert_destroy(&decoded, allocator)
	r.decoded = abi.Revert_Empty{}
	r.reason = ""
}

// error_destroy releases any owned payload in e (Rpc_Error strings or a
// Revert) and clears it to nil.
error_destroy :: proc(e: ^Error, allocator := context.allocator) {
	if e == nil {
		return
	}
	switch v in e^ {
	case rpc.Rpc_Error:
		if len(v.message) > 0 {
			delete(v.message, allocator)
		}
		if len(v.data) > 0 {
			delete(v.data, allocator)
		}
	case Revert:
		decoded := v.decoded
		abi.decoded_revert_destroy(&decoded, allocator)
	case Client_Error, Eip1193_Error, rpc.Transport_Error, rpc.Decode_Error,
		tx.Error, signer.Error, abi.Error, types.Error:
	}
	e^ = nil
}

@(private, require_results)
map_rpc_error :: proc(err: rpc.Error) -> Error {
	if err == nil {
		return nil
	}
	switch v in err {
	case rpc.Transport_Error:
		return Error(v)
	case rpc.Rpc_Error:
		return Error(v)
	case rpc.Decode_Error:
		return Error(v)
	}
	return Error(Client_Error.Internal)
}

@(private, require_results)
client_signer_address :: proc(c: ^Client) -> (types.Address, bool) {
	if c == nil {
		return {}, false
	}
	if s, ok := &c.signer.?; ok {
		return signer.signer_address(s), true
	}
	return {}, false
}


// chain_id returns eth_chainId and caches the result on the client.
@(require_results)
chain_id :: proc(c: ^Client, allocator := context.allocator) -> (u64, Error) {
	if c == nil {
		return 0, Error(Client_Error.Null_Client)
	}
	if cached, ok := c.chain_id.?; ok {
		return cached, nil
	}
	cid, err := rpc.chain_id(&c.rpc, allocator)
	if err != nil {
		return 0, map_rpc_error(err)
	}
	c.chain_id = cid
	return cid, nil
}

// balance returns the account balance at block (default latest).
@(require_results)
balance :: proc(
	c: ^Client,
	addr: types.Address,
	block: rpc.Block_Tag = rpc.Block_Tag_Name.Latest,
	allocator := context.allocator,
) -> (types.U256, Error) {
	if c == nil {
		return {}, Error(Client_Error.Null_Client)
	}
	v, err := rpc.get_balance(&c.rpc, addr, block, allocator)
	if err != nil {
		return {}, map_rpc_error(err)
	}
	return v, nil
}

// nonce returns the account nonce at block (default pending).
@(require_results)
nonce :: proc(
	c: ^Client,
	addr: types.Address,
	block: rpc.Block_Tag = rpc.Block_Tag_Name.Pending,
	allocator := context.allocator,
) -> (u64, Error) {
	if c == nil {
		return 0, Error(Client_Error.Null_Client)
	}
	v, err := rpc.get_transaction_count(&c.rpc, addr, block, allocator)
	if err != nil {
		return 0, map_rpc_error(err)
	}
	return v, nil
}

@(private)
revert_from_decoded :: proc(decoded: abi.Decoded_Revert) -> Revert {
	reason := ""
	switch v in decoded {
	case abi.Revert_Error:
		reason = v.message
	case abi.Revert_Panic:
		reason = "panic"
	case abi.Revert_Custom:
		reason = "custom error"
	case abi.Revert_Empty:
	}
	return Revert{decoded = decoded, reason = reason}
}

@(private, require_results)
map_call_error :: proc(err: rpc.Error, allocator: runtime.Allocator) -> Error {
	if err == nil {
		return nil
	}
	if rerr, ok := err.(rpc.Rpc_Error); ok {
		if len(rerr.data) >= 2 && rerr.data[0] == '0' && rerr.data[1] == 'x' {
			data, perr := rpc.parse_data_bytes(rerr.data, allocator)
			if perr == nil {
				decoded, derr := abi.decode_revert(data, allocator)
				if len(data) > 0 {
					delete(data, allocator)
				}
				if derr == .None {
					if len(rerr.message) > 0 {
						delete(rerr.message, allocator)
					}
					if len(rerr.data) > 0 {
						delete(rerr.data, allocator)
					}
					return Error(revert_from_decoded(decoded))
				}
			}
		}
		return Error(rerr)
	}
	return map_rpc_error(err)
}

// call_contract_calldata is the low-level eth_call path: send already
// encoded calldata to to and decode the return bytes as return_types.
// The returned values are owned by the caller; release them with
// abi.values_destroy.
@(require_results)
call_contract_calldata :: proc(
	c: ^Client,
	to: types.Address,
	calldata: []u8,
	return_types: []abi.Abi_Type,
	block: rpc.Block_Tag = rpc.Block_Tag_Name.Latest,
	allocator := context.allocator,
) -> ([]abi.Abi_Value, Error) {
	if c == nil {
		return nil, Error(Client_Error.Null_Client)
	}
	call := rpc.Call_Request{to = to, data = calldata}
	ret, err := rpc.call(&c.rpc, call, block, allocator)
	if err != nil {
		return nil, map_call_error(err, allocator)
	}
	defer delete(ret, allocator)
	vals, aerr := abi.decode_params(return_types, ret, allocator)
	if aerr != .None {
		return nil, Error(aerr)
	}
	return vals, nil
}

@(require_results)
call_contract_function :: proc(
	c: ^Client,
	to: types.Address,
	function: abi.Abi_Function,
	args: []abi.Abi_Value,
	block: rpc.Block_Tag = rpc.Block_Tag_Name.Latest,
	allocator := context.allocator,
) -> ([]abi.Abi_Value, Error) {
	sig, serr := abi.function_canonical_sig(function, allocator)
	if serr != .None {
		return nil, Error(serr)
	}
	defer if len(sig) > 0 {
		delete(sig, allocator)
	}
	param_types: []abi.Abi_Type
	if len(function.inputs) > 0 {
		arr, aerr := make([]abi.Abi_Type, len(function.inputs), allocator)
		if aerr != nil {
			return nil, Error(Client_Error.Alloc_Failed)
		}
		defer delete(arr, allocator)
		for input, i in function.inputs {
			arr[i] = input.type
		}
		param_types = arr
	}
	calldata, eerr := abi.encode_call(sig, param_types, args, allocator)
	if eerr != .None {
		return nil, Error(eerr)
	}
	defer delete(calldata, allocator)
	return_types: []abi.Abi_Type
	if len(function.outputs) > 0 {
		arr, aerr := make([]abi.Abi_Type, len(function.outputs), allocator)
		if aerr != nil {
			return nil, Error(Client_Error.Alloc_Failed)
		}
		defer delete(arr, allocator)
		for output, i in function.outputs {
			arr[i] = output.type
		}
		return_types = arr
	}
	return call_contract_calldata(c, to, calldata, return_types, block, allocator)
}

@(require_results)
call_contract_selector :: proc(
	c: ^Client,
	to: types.Address,
	selector: [4]u8,
	param_types: []abi.Abi_Type,
	args: []abi.Abi_Value,
	return_types: []abi.Abi_Type,
	block: rpc.Block_Tag = rpc.Block_Tag_Name.Latest,
	allocator := context.allocator,
) -> ([]abi.Abi_Value, Error) {
	encoded, eerr := abi.encode_params(param_types, args, allocator)
	if eerr != .None {
		return nil, Error(eerr)
	}
	defer if len(encoded) > 0 {
		delete(encoded, allocator)
	}
	calldata, aerr := make([]u8, 4 + len(encoded), allocator)
	if aerr != nil {
		return nil, Error(Client_Error.Alloc_Failed)
	}
	defer delete(calldata, allocator)
	calldata[0] = selector[0]
	calldata[1] = selector[1]
	calldata[2] = selector[2]
	calldata[3] = selector[3]
	copy(calldata[4:], encoded)
	return call_contract_calldata(c, to, calldata, return_types, block, allocator)
}

// call_contract reads a contract function. Use the Abi_Function form with
// args (decoded against the function's inputs/outputs), or the selector
// form with explicit param_types, args and return_types. A revert with
// revert data returns a Revert error carrying the decoded reason.
call_contract :: proc {
	call_contract_function,
	call_contract_selector,
}
