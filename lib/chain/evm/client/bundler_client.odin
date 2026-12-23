package client

import "base:runtime"
import "core:strings"
import jsonrpc "onaz:net/jsonrpc"
import rpc "onaz:chain/evm/rpc"
import types "onaz:chain/evm/types"

// Typed ERC-7769 bundler client for eth_estimateUserOperationGas and
// eth_sendUserOperation over native rpc.Client, rpc.Async_Session and browser
// adapter descriptors. The caller supplies an explicit verified EntryPoint
// binding (version v0.7/v0.8, address and chain id); no EntryPoint or chain is
// selected or trusted implicitly. Bundler RPC errors retain their structured
// rpc.Rpc_Error code, message and data. Sending never retries or re-signs.

BUNDLER_SEND_USER_OPERATION_METHOD :: "eth_sendUserOperation"
BUNDLER_SEND_MAX_RESULT_BYTES :: 256

Bundler_Client_Error :: enum {
	None,
	Null_Client,
	Invalid_Query,
	Invalid_Target,
	Unverified_Target,
	Target_Mismatch,
	Empty_Signature,
	Hash_Mismatch,
	Internal,
}

// Bundler_Error is the union returned by this module. rpc.Rpc_Error strings
// are owned by the caller and released with bundler_error_destroy.
Bundler_Error :: union {
	Bundler_Client_Error,
	Bundler_Codec_Error,
	User_Operation_Error,
	Bundler_Gas_Error,
	rpc.Rpc_Error,
	rpc.Transport_Error,
	rpc.Decode_Error,
}

// Bundler_Entry_Point is the explicit trust binding for one bundler call.
// verified must be set by the caller only after independently confirming the
// EntryPoint address and chain id.
Bundler_Entry_Point :: struct {
	version:     User_Operation_Version,
	entry_point: types.Address,
	chain_id:    types.U256,
	verified:    bool,
}

// Bundler_Estimate_Query borrows op and signature for the call only.
Bundler_Estimate_Query :: struct {
	target:    Bundler_Entry_Point,
	op:        ^User_Operation,
	signature: []u8,
}

// Bundler_Send_Query borrows op and signature for the call only. signature
// must be non-empty and match the caller's approved signed operation.
Bundler_Send_Query :: struct {
	target:    Bundler_Entry_Point,
	op:        ^User_Operation,
	signature: []u8,
}

Async_Bundler_Estimate_Query :: Bundler_Estimate_Query
Async_Bundler_Send_Query :: Bundler_Send_Query

// Bundler_Estimate_Result carries the decoded gas estimate and the AA94-checked
// operation copy. operation borrows the dynamic slices of the query operation
// and preserves its existing paymasterPostOpGasLimit unchanged.
Bundler_Estimate_Result :: struct {
	operation: User_Operation,
	estimate:  Bundler_Gas_Estimate,
}

// Bundler_Send_Outcome distinguishes a confirmed submission from a structured
// bundler rejection and from any transport, malformed or ambiguous result.
// Unknown is terminal: callers must not auto-retry or re-sign.
Bundler_Send_Outcome :: enum u8 {
	Unknown,
	Submitted,
	Rejected,
}

// Bundler_Send_Result reports the outcome, the locally computed expected
// userOpHash and the hash returned by the bundler when it was decoded.
Bundler_Send_Result :: struct {
	outcome:       Bundler_Send_Outcome,
	user_op_hash:  types.Hash,
	returned_hash: types.Hash,
}

@(private)
Bundler_Request_State :: struct {
	payload: []u8,
}

// Async_Bundler_Request is a move-only browser adapter descriptor with owned
// encoded params state. Release it with async_bundler_request_destroy after
// the adapter begin call returns.
Async_Bundler_Request :: struct {
	method:    string,
	user:      rawptr,
	build:     rpc.Async_Params_Builder,
	state:     ^Bundler_Request_State,
	allocator: runtime.Allocator,
}

// bundler_error_destroy releases owned rpc.Rpc_Error strings and zeroes err.
bundler_error_destroy :: proc(err: ^Bundler_Error, allocator := context.allocator) {
	if err == nil {
		return
	}
	if rerr, ok := err^.(rpc.Rpc_Error); ok {
		if len(rerr.message) > 0 {
			delete(rerr.message, allocator)
		}
		if len(rerr.data) > 0 {
			delete(rerr.data, allocator)
		}
	}
	err^ = nil
}

@(private, require_results)
bundler_from_request_error :: proc(err: Bundler_Request_Error) -> Bundler_Error {
	if err == nil {
		return nil
	}
	switch v in err {
	case Bundler_Codec_Error:
		return Bundler_Error(v)
	case User_Operation_Error:
		return Bundler_Error(v)
	}
	return Bundler_Error(Bundler_Client_Error.Internal)
}

@(private, require_results)
bundler_from_rpc_error :: proc(err: rpc.Error) -> Bundler_Error {
	if err == nil {
		return nil
	}
	switch v in err {
	case rpc.Transport_Error:
		return Bundler_Error(v)
	case rpc.Rpc_Error:
		return Bundler_Error(v)
	case rpc.Decode_Error:
		return Bundler_Error(v)
	}
	return Bundler_Error(Bundler_Client_Error.Internal)
}

@(private, require_results)
bundler_from_jsonrpc_error :: proc(err: jsonrpc.Error) -> Bundler_Error {
	if err == nil {
		return nil
	}
	switch v in err {
	case jsonrpc.Transport_Error:
		return Bundler_Error(rpc.Transport_Error(v))
	case jsonrpc.Rpc_Error:
		return Bundler_Error(rpc.Rpc_Error(v))
	case jsonrpc.Decode_Error:
		switch v {
		case .None:
			return nil
		case .Invalid_Json:
			return Bundler_Error(rpc.Decode_Error.Invalid_Json)
		case .Invalid_Envelope:
			return Bundler_Error(rpc.Decode_Error.Invalid_Envelope)
		case .Missing_Result:
			return Bundler_Error(rpc.Decode_Error.Missing_Result)
		case .Missing_Error:
			return Bundler_Error(rpc.Decode_Error.Missing_Error)
		case .Invalid_Id:
			return Bundler_Error(rpc.Decode_Error.Invalid_Id)
		case .Overflow:
			return Bundler_Error(rpc.Decode_Error.Overflow)
		case .Missing_Field:
			return Bundler_Error(rpc.Decode_Error.Missing_Field)
		case .Wrong_Type:
			return Bundler_Error(rpc.Decode_Error.Wrong_Type)
		case .Allocation_Failed:
			return Bundler_Error(rpc.Decode_Error.Allocation_Failed)
		}
	case jsonrpc.Opaque_Error:
		if v.code >= int(rpc.Decode_Error.Invalid_Quantity) &&
			v.code <= int(rpc.Decode_Error.Invalid_Hash) {
			return Bundler_Error(rpc.Decode_Error(v.code))
		}
		return Bundler_Error(rpc.Decode_Error.Wrong_Type)
	}
	return Bundler_Error(Bundler_Client_Error.Internal)
}

@(private, require_results)
bundler_validate_target :: proc(t: ^Bundler_Entry_Point) -> Bundler_Error {
	if t == nil {
		return Bundler_Client_Error.Invalid_Target
	}
	if !t.verified {
		return Bundler_Client_Error.Unverified_Target
	}
	if t.version != .V07 && t.version != .V08 {
		return Bundler_Client_Error.Invalid_Target
	}
	if types.address_is_zero(t.entry_point) || types.u256_is_zero(t.chain_id) {
		return Bundler_Client_Error.Invalid_Target
	}
	return nil
}

@(private, require_results)
bundler_validate_operation :: proc(
	t: ^Bundler_Entry_Point,
	op: ^User_Operation,
) -> Bundler_Error {
	if op == nil {
		return Bundler_Error(User_Operation_Error.Null_Operation)
	}
	if op.version != t.version || op.entry_point != t.entry_point ||
		!types.u256_eq(op.chain_id, t.chain_id) {
		return Bundler_Client_Error.Target_Mismatch
	}
	return nil
}

@(private, require_results)
bundler_estimate_prepare :: proc(q: ^Bundler_Estimate_Query) -> (int, Bundler_Error) {
	if q == nil {
		return 0, Bundler_Client_Error.Invalid_Query
	}
	if err := bundler_validate_target(&q.target); err != nil {
		return 0, err
	}
	if err := bundler_validate_operation(&q.target, q.op); err != nil {
		return 0, err
	}
	size, perr := bundler_request_estimate_params_size(q.op, q.signature)
	if perr != nil {
		return 0, bundler_from_request_error(perr)
	}
	return size, nil
}

@(private, require_results)
bundler_send_prepare :: proc(q: ^Bundler_Send_Query) -> (types.Hash, int, Bundler_Error) {
	if q == nil {
		return {}, 0, Bundler_Client_Error.Invalid_Query
	}
	if err := bundler_validate_target(&q.target); err != nil {
		return {}, 0, err
	}
	if err := bundler_validate_operation(&q.target, q.op); err != nil {
		return {}, 0, err
	}
	if len(q.signature) == 0 {
		return {}, 0, Bundler_Client_Error.Empty_Signature
	}
	size, perr := bundler_request_send_params_size(q.op, q.signature)
	if perr != nil {
		return {}, 0, bundler_from_request_error(perr)
	}
	expected, herr := user_operation_hash(q.op)
	if herr != .None {
		return {}, 0, Bundler_Error(herr)
	}
	return expected, size, nil
}

@(private, require_results)
bundler_send_expected_hash :: proc(
	q: ^Bundler_Send_Query,
) -> (types.Hash, Bundler_Error) {
	expected, _, err := bundler_send_prepare(q)
	return expected, err
}

@(private, require_results)
bundler_estimate_alloc_params :: proc(
	q: ^Bundler_Estimate_Query,
	size: int,
	allocator: runtime.Allocator,
) -> ([]u8, Bundler_Error) {
	params, aerr := make([]u8, size, allocator)
	if aerr != nil {
		return nil, Bundler_Error(rpc.Decode_Error.Allocation_Failed)
	}
	out, berr := bundler_request_estimate_params_buf(q.op, q.signature, params)
	if berr != nil {
		delete(params, allocator)
		return nil, bundler_from_request_error(berr)
	}
	return out, nil
}

@(private, require_results)
bundler_send_alloc_params :: proc(
	q: ^Bundler_Send_Query,
	size: int,
	allocator: runtime.Allocator,
) -> ([]u8, Bundler_Error) {
	params, aerr := make([]u8, size, allocator)
	if aerr != nil {
		return nil, Bundler_Error(rpc.Decode_Error.Allocation_Failed)
	}
	out, berr := bundler_request_send_params_buf(q.op, q.signature, params)
	if berr != nil {
		delete(params, allocator)
		return nil, bundler_from_request_error(berr)
	}
	return out, nil
}

@(private)
bundler_request_state_params :: proc(user: rawptr, b: ^strings.Builder) {
	state := (^Bundler_Request_State)(user)
	if state == nil || len(state.payload) < 2 {
		return
	}
	rpc.param_raw(b, string(state.payload[1:len(state.payload) - 1]))
}

@(private, require_results)
bundler_request_from_params :: proc(
	method: string,
	params: []u8,
	allocator: runtime.Allocator,
) -> (Async_Bundler_Request, Bundler_Error) {
	state := new(Bundler_Request_State, allocator)
	if state == nil {
		delete(params, allocator)
		return {}, Bundler_Error(rpc.Decode_Error.Allocation_Failed)
	}
	state.payload = params
	return Async_Bundler_Request{
		method    = method,
		user      = state,
		build     = bundler_request_state_params,
		state     = state,
		allocator = allocator,
	}, nil
}

// async_bundler_request_destroy releases a prepared browser request's owned
// params and state. Safe on nil and zero requests; repeated calls are safe.
async_bundler_request_destroy :: proc(req: ^Async_Bundler_Request) {
	if req == nil {
		return
	}
	if req.state != nil {
		if len(req.state.payload) > 0 {
			delete(req.state.payload, req.allocator)
		}
		free(req.state, req.allocator)
	}
	req^ = {}
}

@(private, require_results)
bundler_native_post :: proc(
	c: ^Client,
	method: string,
	params_json: string,
	allocator: runtime.Allocator,
) -> (string, Bundler_Error) {
	if c == nil {
		return "", Bundler_Client_Error.Null_Client
	}
	cap_hint := len(method) + len(params_json) + 128
	b, berr := strings.builder_make_len_cap(0, cap_hint, allocator)
	if berr != nil {
		return "", Bundler_Error(rpc.Decode_Error.Allocation_Failed)
	}
	defer strings.builder_destroy(&b)
	id := rpc.client_next_id(&c.rpc)
	rpc.request_begin(&b, id, method)
	if len(params_json) >= 2 {
		rpc.param_raw(&b, params_json[1:len(params_json) - 1])
	}
	rpc.request_end(&b)
	body, terr := rpc.transport_send(
		c.rpc.transport, transmute([]u8)strings.to_string(b), allocator,
	)
	if terr != nil {
		return "", bundler_from_rpc_error(terr)
	}
	checked, cerr := jsonrpc.check_response_size(
		body, c.rpc.max_response_bytes, allocator,
	)
	if cerr != nil {
		return "", bundler_from_jsonrpc_error(cerr)
	}
	defer if len(checked) > 0 {
		delete(checked, allocator)
	}
	raw, perr := jsonrpc.parse_single_result(string(checked), id, allocator)
	if perr != nil {
		return "", bundler_from_jsonrpc_error(perr)
	}
	return raw, nil
}

// bundler_estimate_user_operation_gas_checked_result decodes one borrowed
// eth_estimateUserOperationGas result for q, applies AA94 through committed
// bundler_gas helpers and returns the checked operation plus estimate. The
// existing paymasterPostOpGasLimit is neither invented nor overwritten.
@(require_results)
bundler_estimate_user_operation_gas_checked_result :: proc(
	raw: string,
	q: ^Bundler_Estimate_Query,
	allocator := context.allocator,
) -> (Bundler_Estimate_Result, Bundler_Error) {
	if _, perr := bundler_estimate_prepare(q); perr != nil {
		return {}, perr
	}
	estimate, gerr := bundler_estimate_user_operation_gas_for_operation(
		q.op, raw, allocator,
	)
	if gerr != .None {
		return {}, Bundler_Error(gerr)
	}
	operation, uerr := bundler_gas_apply_aa94(q.op, estimate)
	if uerr != .None {
		return {}, Bundler_Error(uerr)
	}
	return Bundler_Estimate_Result{operation = operation, estimate = estimate}, nil
}

// bundler_estimate_user_operation_gas calls eth_estimateUserOperationGas for
// q with params encoded by bundler_request and decodes the result through the
// committed bundler_gas decoder and AA94 check. Structured bundler RPC errors
// remain rpc.Rpc_Error.
@(require_results)
bundler_estimate_user_operation_gas :: proc(
	c: ^Client,
	q: ^Bundler_Estimate_Query,
	allocator := context.allocator,
) -> (Bundler_Estimate_Result, Bundler_Error) {
	if c == nil {
		return {}, Bundler_Client_Error.Null_Client
	}
	size, perr := bundler_estimate_prepare(q)
	if perr != nil {
		return {}, perr
	}
	params, aerr := bundler_estimate_alloc_params(q, size, allocator)
	if aerr != nil {
		return {}, aerr
	}
	defer delete(params, allocator)
	raw, nerr := bundler_native_post(
		c, BUNDLER_ESTIMATE_USER_OPERATION_GAS_METHOD, string(params), allocator,
	)
	if nerr != nil {
		return {}, nerr
	}
	defer if len(raw) > 0 {
		delete(raw, allocator)
	}
	return bundler_estimate_user_operation_gas_checked_result(raw, q, allocator)
}

// async_bundler_estimate_user_operation_gas_request builds a browser adapter
// descriptor with owned encoded params. q is borrowed only for this call.
@(require_results)
async_bundler_estimate_user_operation_gas_request :: proc(
	q: ^Bundler_Estimate_Query,
	allocator := context.allocator,
) -> (Async_Bundler_Request, Bundler_Error) {
	size, perr := bundler_estimate_prepare(q)
	if perr != nil {
		return {}, perr
	}
	params, aerr := bundler_estimate_alloc_params(q, size, allocator)
	if aerr != nil {
		return {}, aerr
	}
	return bundler_request_from_params(
		BUNDLER_ESTIMATE_USER_OPERATION_GAS_METHOD, params, allocator,
	)
}

// async_bundler_estimate_user_operation_gas_begin validates q, builds and
// registers one async eth_estimateUserOperationGas request and returns owned
// request bytes for the host to send and delete.
@(require_results)
async_bundler_estimate_user_operation_gas_begin :: proc(
	s: ^rpc.Async_Session,
	q: ^Bundler_Estimate_Query,
	allocator := context.allocator,
) -> (u64, []u8, Bundler_Error) {
	size, perr := bundler_estimate_prepare(q)
	if perr != nil {
		return 0, nil, perr
	}
	if s == nil {
		return 0, nil, Bundler_Error(rpc.Transport_Error.Not_Configured)
	}
	params, aerr := bundler_estimate_alloc_params(q, size, allocator)
	if aerr != nil {
		return 0, nil, aerr
	}
	defer delete(params, allocator)
	state := Bundler_Request_State{payload = params}
	id, body, berr := rpc.async_begin_builder(
		s,
		BUNDLER_ESTIMATE_USER_OPERATION_GAS_METHOD,
		&state,
		bundler_request_state_params,
		allocator,
	)
	if berr != nil {
		return 0, nil, bundler_from_rpc_error(berr)
	}
	return id, body, nil
}

// async_bundler_estimate_user_operation_gas_complete consumes id and decodes
// the response for q. RPC errors keep their structured rpc.Rpc_Error form;
// stale ids return Transport_Error.Not_Found without allocating.
@(require_results)
async_bundler_estimate_user_operation_gas_complete :: proc(
	s: ^rpc.Async_Session,
	q: ^Bundler_Estimate_Query,
	id: u64,
	response: string,
	allocator := context.allocator,
) -> (Bundler_Estimate_Result, Bundler_Error) {
	if _, perr := bundler_estimate_prepare(q); perr != nil {
		return {}, perr
	}
	raw, rerr := rpc.async_complete(s, id, response, allocator)
	if rerr != nil {
		return {}, bundler_from_rpc_error(rerr)
	}
	defer if len(raw) > 0 {
		delete(raw, allocator)
	}
	return bundler_estimate_user_operation_gas_checked_result(raw, q, allocator)
}

@(private, require_results)
bundler_send_decode_hash :: proc(
	raw: string,
	allocator: runtime.Allocator,
) -> (types.Hash, Bundler_Error) {
	if len(raw) == 0 || len(raw) > BUNDLER_SEND_MAX_RESULT_BYTES {
		return {}, Bundler_Error(rpc.Decode_Error.Invalid_Json)
	}
	inner, owned, jerr := async_read_json_string(raw, allocator)
	if jerr != nil {
		if de, ok := jerr.(rpc.Decode_Error); ok {
			return {}, Bundler_Error(de)
		}
		return {}, Bundler_Client_Error.Internal
	}
	defer if owned {
		delete(inner, allocator)
	}
	if len(inner) != 66 || inner[0] != '0' ||
		(inner[1] != 'x' && inner[1] != 'X') {
		return {}, Bundler_Error(rpc.Decode_Error.Invalid_Hash)
	}
	out: types.Hash
	if _, herr := types.hex_decode_buf(inner[2:], out[:]); herr != .None {
		return {}, Bundler_Error(rpc.Decode_Error.Invalid_Hash)
	}
	return out, nil
}

// bundler_send_user_operation_result decodes one borrowed eth_sendUserOperation
// result hash for q and strictly binds it to the locally computed expected
// userOpHash. A mismatch returns outcome Unknown with explicit Hash_Mismatch.
@(require_results)
bundler_send_user_operation_result :: proc(
	raw: string,
	q: ^Bundler_Send_Query,
	allocator := context.allocator,
) -> (Bundler_Send_Result, Bundler_Error) {
	result := Bundler_Send_Result{outcome = .Unknown}
	expected, herr := bundler_send_expected_hash(q)
	if herr != nil {
		return result, herr
	}
	result.user_op_hash = expected
	returned, derr := bundler_send_decode_hash(raw, allocator)
	if derr != nil {
		return result, derr
	}
	result.returned_hash = returned
	if returned != expected {
		return result, Bundler_Error(Bundler_Client_Error.Hash_Mismatch)
	}
	result.outcome = .Submitted
	return result, nil
}

// bundler_send_user_operation calls eth_sendUserOperation for q. The expected
// userOpHash is computed locally before the request is sent. Submitted means
// the returned hash matched exactly; a structured bundler RPC error returns
// Rejected with the preserved rpc.Rpc_Error; every transport, malformed or
// mismatched response returns Unknown. No retry or re-signing occurs.
@(require_results)
bundler_send_user_operation :: proc(
	c: ^Client,
	q: ^Bundler_Send_Query,
	allocator := context.allocator,
) -> (Bundler_Send_Result, Bundler_Error) {
	if c == nil {
		return {outcome = .Unknown}, Bundler_Client_Error.Null_Client
	}
	expected, size, perr := bundler_send_prepare(q)
	if perr != nil {
		return {outcome = .Unknown, user_op_hash = expected}, perr
	}
	params, aerr := bundler_send_alloc_params(q, size, allocator)
	if aerr != nil {
		return {outcome = .Unknown, user_op_hash = expected}, aerr
	}
	defer delete(params, allocator)
	raw, nerr := bundler_native_post(
		c, BUNDLER_SEND_USER_OPERATION_METHOD, string(params), allocator,
	)
	if nerr != nil {
		outcome := bundler_send_outcome_for_error(nerr)
		return Bundler_Send_Result{
			outcome      = outcome,
			user_op_hash = expected,
		}, nerr
	}
	defer if len(raw) > 0 {
		delete(raw, allocator)
	}
	return bundler_send_user_operation_result(raw, q, allocator)
}

// async_bundler_send_user_operation_request builds a browser adapter
// descriptor with owned encoded params after validating q and computing the
// expected userOpHash. q is borrowed only for this call.
@(require_results)
async_bundler_send_user_operation_request :: proc(
	q: ^Bundler_Send_Query,
	allocator := context.allocator,
) -> (Async_Bundler_Request, Bundler_Error) {
	_, size, perr := bundler_send_prepare(q)
	if perr != nil {
		return {}, perr
	}
	params, aerr := bundler_send_alloc_params(q, size, allocator)
	if aerr != nil {
		return {}, aerr
	}
	return bundler_request_from_params(
		BUNDLER_SEND_USER_OPERATION_METHOD, params, allocator,
	)
}

// async_bundler_send_user_operation_begin validates q, computes the expected
// userOpHash locally before sending, then builds and registers one async
// eth_sendUserOperation request. Returns owned request bytes.
@(require_results)
async_bundler_send_user_operation_begin :: proc(
	s: ^rpc.Async_Session,
	q: ^Bundler_Send_Query,
	allocator := context.allocator,
) -> (u64, []u8, Bundler_Error) {
	_, size, perr := bundler_send_prepare(q)
	if perr != nil {
		return 0, nil, perr
	}
	if s == nil {
		return 0, nil, Bundler_Error(rpc.Transport_Error.Not_Configured)
	}
	params, aerr := bundler_send_alloc_params(q, size, allocator)
	if aerr != nil {
		return 0, nil, aerr
	}
	defer delete(params, allocator)
	state := Bundler_Request_State{payload = params}
	id, body, berr := rpc.async_begin_builder(
		s,
		BUNDLER_SEND_USER_OPERATION_METHOD,
		&state,
		bundler_request_state_params,
		allocator,
	)
	if berr != nil {
		return 0, nil, bundler_from_rpc_error(berr)
	}
	return id, body, nil
}

// async_bundler_send_user_operation_complete consumes id for q and classifies
// the reply into Submitted, Rejected or Unknown with the expected local
// userOpHash. Structured bundler RPC errors are preserved unchanged. Unknown
// responses must never be retried or re-signed.
@(require_results)
async_bundler_send_user_operation_complete :: proc(
	s: ^rpc.Async_Session,
	q: ^Bundler_Send_Query,
	id: u64,
	response: string,
	allocator := context.allocator,
) -> (Bundler_Send_Result, Bundler_Error) {
	expected, herr := bundler_send_expected_hash(q)
	if herr != nil {
		return {outcome = .Unknown, user_op_hash = expected}, herr
	}
	raw, rerr := rpc.async_complete(s, id, response, allocator)
	if rerr != nil {
		outcome := bundler_send_user_operation_outcome_for_error(rerr)
		return Bundler_Send_Result{
			outcome      = outcome,
			user_op_hash = expected,
		}, bundler_from_rpc_error(rerr)
	}
	defer if len(raw) > 0 {
		delete(raw, allocator)
	}
	return bundler_send_user_operation_result(raw, q, allocator)
}

@(private, require_results)
bundler_send_outcome_for_error :: proc(err: Bundler_Error) -> Bundler_Send_Outcome {
	if _, ok := err.(rpc.Rpc_Error); ok {
		return .Rejected
	}
	return .Unknown
}

// bundler_send_user_operation_outcome_for_error classifies a browser adapter
// error for send: structured Rpc_Error is Rejected; transport and decode
// errors are Unknown.
@(require_results)
bundler_send_user_operation_outcome_for_error :: proc(
	err: rpc.Error,
) -> Bundler_Send_Outcome {
	if err == nil {
		return .Unknown
	}
	switch _ in err {
	case rpc.Rpc_Error:
		return .Rejected
	case rpc.Transport_Error, rpc.Decode_Error:
		return .Unknown
	}
	return .Unknown
}

// bundler_client_error_clone copies a borrowed browser Adapter_Event.err into
// an owned Bundler_Error, preserving Rpc_Error strings exactly.
@(require_results)
bundler_client_error_clone :: proc(
	err: rpc.Error,
	allocator := context.allocator,
) -> Bundler_Error {
	if err == nil {
		return nil
	}
	switch v in err {
	case rpc.Rpc_Error:
		cloned, ok := async_read_rpc_error_clone(v, allocator)
		if !ok {
			return Bundler_Error(rpc.Decode_Error.Allocation_Failed)
		}
		return Bundler_Error(cloned)
	case rpc.Transport_Error:
		return Bundler_Error(v)
	case rpc.Decode_Error:
		return Bundler_Error(v)
	}
	return Bundler_Error(Bundler_Client_Error.Internal)
}

// bundler_estimate_user_operation_gas_error_clone is the estimate-specific
// browser Adapter_Event.err clone entry point.
@(require_results)
bundler_estimate_user_operation_gas_error_clone :: proc(
	err: rpc.Error,
	allocator := context.allocator,
) -> Bundler_Error {
	return bundler_client_error_clone(err, allocator)
}

// bundler_send_user_operation_error_clone is the send-specific browser
// Adapter_Event.err clone entry point.
@(require_results)
bundler_send_user_operation_error_clone :: proc(
	err: rpc.Error,
	allocator := context.allocator,
) -> Bundler_Error {
	return bundler_client_error_clone(err, allocator)
}
