package ens

import rpc "onaz:chain/evm/rpc"
import types "onaz:chain/evm/types"

// Asynchronous ENS address and text lookups over rpc.Async_Session and
// browser adapters. Requests use the shared calldata encoder and results use
// the same strict decoders as the synchronous path.

// Async_Resolve_Address_Query pins a name, resolver address and block tag.
Async_Resolve_Address_Query :: struct {
	name:               string,
	universal_resolver: types.Address,
	block:              rpc.Block_Tag,
}

// Async_Get_Text_Query pins a name, record key, resolver address and block.
Async_Get_Text_Query :: struct {
	name:               string,
	key:                string,
	universal_resolver: types.Address,
	block:              rpc.Block_Tag,
}

// async_resolve_address_request encodes one addr lookup without touching a
// session. The returned request is owned by the caller.
@(require_results)
async_resolve_address_request :: proc(
	q: ^Async_Resolve_Address_Query,
	allocator := context.allocator,
) -> (Async_Request, Error) {
	if q == nil || !async_query_valid(q.block, q.universal_resolver) {
		return {}, .Invalid_Query
	}
	data, derr := encode_resolve_address_call(q.name, allocator)
	if derr != .None {
		return {}, derr
	}
	return async_request_create(q.universal_resolver, q.block, data, allocator)
}

// async_resolve_address_begin starts one addr lookup on s and returns its id
// plus owned request bytes to send and delete.
@(require_results)
async_resolve_address_begin :: proc(
	s: ^rpc.Async_Session,
	q: ^Async_Resolve_Address_Query,
	allocator := context.allocator,
) -> (u64, []u8, Error) {
	req, rerr := async_resolve_address_request(q, allocator)
	if rerr != .None {
		return 0, nil, rerr
	}
	defer async_request_destroy(&req)
	return async_request_begin(s, &req, allocator)
}

// async_resolve_address_result decodes one raw JSON result into an address.
@(require_results)
async_resolve_address_result :: proc(
	result: string,
	allocator := context.allocator,
) -> (types.Address, Error) {
	ret, derr := async_decode_result_data(result, allocator)
	if derr != .None {
		return {}, derr
	}
	defer if len(ret) > 0 {
		delete(ret, allocator)
	}
	return decode_address_resolution(ret, allocator)
}

// async_resolve_address_complete consumes id, frees the response, and decodes
// the addr lookup result. RPC and decode errors are terminal for id.
@(require_results)
async_resolve_address_complete :: proc(
	s: ^rpc.Async_Session,
	id: u64,
	response: string,
	allocator := context.allocator,
) -> (types.Address, Error) {
	raw, cerr := async_complete_raw(s, id, response, allocator)
	if cerr != .None {
		return {}, cerr
	}
	defer if len(raw) > 0 {
		delete(raw, allocator)
	}
	return async_resolve_address_result(raw, allocator)
}

// async_resolve_address_cancel drops a pending addr lookup id.
async_resolve_address_cancel :: proc(s: ^rpc.Async_Session, id: u64) -> bool {
	return rpc.async_cancel(s, id)
}

// async_get_text_request encodes one text record lookup. The returned request
// is owned by the caller.
@(require_results)
async_get_text_request :: proc(
	q: ^Async_Get_Text_Query,
	allocator := context.allocator,
) -> (Async_Request, Error) {
	if q == nil || !async_query_valid(q.block, q.universal_resolver) {
		return {}, .Invalid_Query
	}
	data, derr := encode_get_text_call(q.name, q.key, allocator)
	if derr != .None {
		return {}, derr
	}
	return async_request_create(q.universal_resolver, q.block, data, allocator)
}

// async_get_text_begin starts one text record lookup on s and returns its id
// plus owned request bytes to send and delete.
@(require_results)
async_get_text_begin :: proc(
	s: ^rpc.Async_Session,
	q: ^Async_Get_Text_Query,
	allocator := context.allocator,
) -> (u64, []u8, Error) {
	req, rerr := async_get_text_request(q, allocator)
	if rerr != .None {
		return 0, nil, rerr
	}
	defer async_request_destroy(&req)
	return async_request_begin(s, &req, allocator)
}

// async_get_text_result decodes one raw JSON result into an owned string.
@(require_results)
async_get_text_result :: proc(
	result: string,
	allocator := context.allocator,
) -> (string, Error) {
	ret, derr := async_decode_result_data(result, allocator)
	if derr != .None {
		return "", derr
	}
	defer if len(ret) > 0 {
		delete(ret, allocator)
	}
	return decode_text_resolution(ret, allocator)
}

// async_get_text_complete consumes id, frees the response, and decodes the
// text record. RPC and decode errors are terminal for id.
@(require_results)
async_get_text_complete :: proc(
	s: ^rpc.Async_Session,
	id: u64,
	response: string,
	allocator := context.allocator,
) -> (string, Error) {
	raw, cerr := async_complete_raw(s, id, response, allocator)
	if cerr != .None {
		return "", cerr
	}
	defer if len(raw) > 0 {
		delete(raw, allocator)
	}
	return async_get_text_result(raw, allocator)
}

// async_get_text_cancel drops a pending text record lookup id.
async_get_text_cancel :: proc(s: ^rpc.Async_Session, id: u64) -> bool {
	return rpc.async_cancel(s, id)
}
