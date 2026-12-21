package client

import "base:runtime"
import abi "onaz:chain/evm/abi"
import rpc "onaz:chain/evm/rpc"
import types "onaz:chain/evm/types"

// Typed contract-function descriptor for native, async and browser eth_call.
// function/name/input slices are borrowed immutable ABI data; encode/decode are
// compile-time thunks using existing ABI codecs. No calldata, selector or result
// is cached. Calldata and typed results are caller-owned through allocator;
// decoders must not retain raw input bytes.

Contract_Function :: struct($P: typeid, $R: typeid) {
	function: abi.Abi_Function,
	selector: [4]u8,
	encode:   proc(params: ^P, selector: [4]u8, allocator: runtime.Allocator) -> ([]u8, Error),
	decode:   proc(raw: []u8, allocator: runtime.Allocator) -> (R, Error),
}

// contract_function_make validates ABI types and derives the canonical selector
// once into the descriptor. It allocates only temporary canonical-signature
// storage with allocator and frees it before returning.
@(require_results)
contract_function_make :: proc(
	$P: typeid,
	$R: typeid,
	function: abi.Abi_Function,
	$encode: proc(params: ^P, selector: [4]u8, allocator: runtime.Allocator) -> ([]u8, Error),
	$decode: proc(raw: []u8, allocator: runtime.Allocator) -> (R, Error),
	allocator := context.allocator,
) -> (Contract_Function(P, R), Error) {
	if encode == nil || decode == nil {
		return {}, Error(Client_Error.Invalid_Params)
	}
	for input in function.inputs {
		if err := abi.validate_type(input.type); err != .None {
			return {}, Error(err)
		}
	}
	for output in function.outputs {
		if err := abi.validate_type(output.type); err != .None {
			return {}, Error(err)
		}
	}
	selector, serr := abi.function_selector_from_abi(function, allocator)
	if serr != .None {
		return {}, Error(serr)
	}
	return Contract_Function(P, R){
		function = function,
		selector = selector,
		encode   = encode,
		decode   = decode,
	}, nil
}

// contract_function_encode_call prepends a caller-supplied validated selector
// through the shared ABI count/write path without rehashing the signature.
@(require_results)
contract_function_encode_call :: proc(
	selector: [4]u8,
	param_types: []abi.Abi_Type,
	values: []abi.Abi_Value,
	allocator := context.allocator,
) -> ([]u8, Error) {
	out, err := abi.encode_call_selector(selector, param_types, values, allocator)
	if err != .None {
		return nil, Error(err)
	}
	return out, nil
}

@(private, require_results)
contract_function_encode :: proc(
	spec: Contract_Function($P, $R),
	params: ^P,
	allocator: runtime.Allocator,
) -> ([]u8, Error) {
	if len(spec.function.name) == 0 || spec.encode == nil || params == nil {
		return nil, Error(Client_Error.Invalid_Params)
	}
	calldata, err := spec.encode(params, spec.selector, allocator)
	if err != nil {
		if len(calldata) > 0 {
			delete(calldata, allocator)
		}
		return nil, err
	}
	if len(calldata) < 4 || calldata[0] != spec.selector[0] || calldata[1] != spec.selector[1] ||
		calldata[2] != spec.selector[2] || calldata[3] != spec.selector[3] {
		if len(calldata) > 0 {
			delete(calldata, allocator)
		}
		return nil, Error(abi.Error.Selector_Mismatch)
	}
	return calldata, nil
}

@(private, require_results)
contract_function_decode_bytes :: proc(
	spec: Contract_Function($P, $R),
	raw: []u8,
	allocator: runtime.Allocator,
) -> (out: R, err: Error) {
	if len(spec.function.name) == 0 || spec.decode == nil {
		return out, Error(Client_Error.Invalid_Params)
	}
	return spec.decode(raw, allocator)
}

// contract_function_call performs one native eth_call using the typed
// descriptor, preserving caller block and allocator options.
@(require_results)
contract_function_call :: proc(
	c: ^Client,
	to: types.Address,
	spec: Contract_Function($P, $R),
	params: ^P,
	block: rpc.Block_Tag = rpc.Block_Tag_Name.Latest,
	allocator := context.allocator,
) -> (out: R, err: Error) {
	if c == nil {
		return out, Error(Client_Error.Null_Client)
	}
	calldata, cerr := contract_function_encode(spec, params, allocator)
	if cerr != nil {
		return out, cerr
	}
	defer delete(calldata, allocator)
	ret, rerr := rpc.call(&c.rpc, rpc.Call_Request{to = to, data = calldata}, block, allocator)
	if rerr != nil {
		return out, map_call_error(rerr, allocator)
	}
	defer if len(ret) > 0 {
		delete(ret, allocator)
	}
	return contract_function_decode_bytes(spec, ret, allocator)
}

// contract_function_request fills a caller-owned Async_Call_Query with encoded
// calldata. Use async_call_request(&query) for browser begin_builder, then
// contract_function_request_destroy after begin returns.
@(require_results)
contract_function_request :: proc(
	spec: Contract_Function($P, $R),
	to: types.Address,
	params: ^P,
	block: rpc.Block_Tag,
	query: ^Async_Call_Query,
	allocator := context.allocator,
) -> Error {
	if query == nil || len(query.calldata) > 0 {
		return Error(Client_Error.Invalid_Params)
	}
	calldata, cerr := contract_function_encode(spec, params, allocator)
	if cerr != nil {
		return cerr
	}
	query^ = Async_Call_Query{to = to, calldata = calldata, block = block}
	return nil
}

// contract_function_request_destroy releases calldata held by a prepared query
// and clears the query; other query fields are caller-owned values.
contract_function_request_destroy :: proc(
	query: ^Async_Call_Query,
	allocator := context.allocator,
) {
	if query == nil {
		return
	}
	if len(query.calldata) > 0 {
		delete(query.calldata, allocator)
	}
	query^ = {}
}

// contract_function_begin encodes and starts one async eth_call, returning the
// owned request body. Calldata is freed before return.
@(require_results)
contract_function_begin :: proc(
	s: ^rpc.Async_Session,
	to: types.Address,
	spec: Contract_Function($P, $R),
	params: ^P,
	block: rpc.Block_Tag = rpc.Block_Tag_Name.Latest,
	allocator := context.allocator,
) -> (u64, []u8, Error) {
	query: Async_Call_Query
	if err := contract_function_request(spec, to, params, block, &query, allocator); err != nil {
		return 0, nil, err
	}
	defer contract_function_request_destroy(&query, allocator)
	return async_read_begin(s, async_call_request(&query), allocator)
}

// contract_function_decode decodes one browser Adapter_Event.result JSON string
// into an owned typed result; it borrows result only during the call.
@(require_results)
contract_function_decode :: proc(
	spec: Contract_Function($P, $R),
	result: string,
	allocator := context.allocator,
) -> (out: R, err: Error) {
	if len(spec.function.name) == 0 || spec.decode == nil {
		return out, Error(Client_Error.Invalid_Params)
	}
	inner, owned, serr := async_read_json_string(result, allocator)
	if serr != nil {
		return out, serr
	}
	defer if owned {
		delete(inner, allocator)
	}
	ret, rerr := rpc.parse_data_bytes(inner, allocator)
	if rerr != nil {
		return out, map_rpc_error(rerr)
	}
	defer if len(ret) > 0 {
		delete(ret, allocator)
	}
	return contract_function_decode_bytes(spec, ret, allocator)
}

// contract_function_complete consumes the session id, frees the raw response,
// and decodes the result with the same path as browser contract_function_decode.
@(require_results)
contract_function_complete :: proc(
	s: ^rpc.Async_Session,
	spec: Contract_Function($P, $R),
	id: u64,
	response: string,
	allocator := context.allocator,
) -> (out: R, err: Error) {
	if len(spec.function.name) == 0 || spec.decode == nil {
		return out, Error(Client_Error.Invalid_Params)
	}
	raw, rerr := async_read_complete(s, id, response, allocator)
	if rerr != nil {
		return out, rerr
	}
	defer if len(raw) > 0 {
		delete(raw, allocator)
	}
	return contract_function_decode(spec, raw, allocator)
}
