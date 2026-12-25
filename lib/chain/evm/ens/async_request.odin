package ens

import "base:runtime"
import "core:strings"
import client "onaz:chain/evm/client"
import rpc "onaz:chain/evm/rpc"
import types "onaz:chain/evm/types"
import jsonrpc "onaz:net/jsonrpc"

// Shared asynchronous ENS request plumbing: owned eth_call descriptor,
// strict JSON result framing and RPC error mapping.

// Async_Request_State holds one encoded eth_call owned by Async_Request.
Async_Request_State :: struct {
	to:    types.Address,
	block: rpc.Block_Tag,
	data:  []u8,
}

// Async_Request is a move-only prepared eth_call descriptor. The encoded
// calldata and state are released by async_request_destroy after the host
// begin call returns.
Async_Request :: struct {
	method:    string,
	user:      rawptr,
	build:     rpc.Async_Params_Builder,
	state:     ^Async_Request_State,
	allocator: runtime.Allocator,
}

@(private, require_results)
async_query_valid :: proc(block: rpc.Block_Tag, resolver: types.Address) -> bool {
	return block != nil && !types.address_is_zero(resolver)
}

@(private)
async_request_params :: proc(user: rawptr, b: ^strings.Builder) {
	st := (^Async_Request_State)(user)
	rpc.param_call_object(b, rpc.Call_Request{to = st.to, data = st.data})
	rpc.param_block_tag(b, st.block)
}

@(private, require_results)
async_request_create :: proc(
	to: types.Address,
	block: rpc.Block_Tag,
	data: []u8,
	allocator: runtime.Allocator,
) -> (Async_Request, Error) {
	st := new(Async_Request_State, allocator)
	if st == nil {
		if len(data) > 0 {
			delete(data, allocator)
		}
		return {}, .Alloc_Failed
	}
	st^ = Async_Request_State{to = to, block = block, data = data}
	return Async_Request{
		method    = "eth_call",
		user      = st,
		build     = async_request_params,
		state     = st,
		allocator = allocator,
	}, .None
}

// async_request_destroy releases a prepared request's state and calldata and
// zeroes it. Safe on nil and zero requests.
async_request_destroy :: proc(req: ^Async_Request) {
	if req == nil {
		return
	}
	if req.state != nil {
		if len(req.state.data) > 0 {
			delete(req.state.data, req.allocator)
		}
		free(req.state, req.allocator)
	}
	req^ = {}
}

// async_request_descriptor returns the borrowed client descriptor for req.
@(require_results)
async_request_descriptor :: proc(req: ^Async_Request) -> client.Async_Read_Request {
	if req == nil || req.build == nil || req.user == nil || len(req.method) == 0 {
		return {}
	}
	return client.Async_Read_Request{method = req.method, user = req.user, build = req.build}
}

@(private, require_results)
async_request_begin :: proc(
	s: ^rpc.Async_Session,
	req: ^Async_Request,
	allocator: runtime.Allocator,
) -> (u64, []u8, Error) {
	if req == nil || req.build == nil || req.user == nil || len(req.method) == 0 {
		return 0, nil, .Invalid_Query
	}
	if s == nil {
		return 0, nil, .Rpc_Transport_Error
	}
	id, body, rerr := rpc.async_begin_builder(s, req.method, req.user, req.build, allocator)
	if rerr != nil {
		return 0, nil, map_rpc_error(&rerr, allocator)
	}
	return id, body, .None
}

@(private, require_results)
async_result_json_string :: proc(
	raw: string,
	allocator: runtime.Allocator,
) -> (value: string, owned: bool, err: Error) {
	if len(raw) < 2 || raw[0] != '"' || raw[len(raw) - 1] != '"' {
		return "", false, .Rpc_Decode_Error
	}
	inner := raw[1:len(raw) - 1]
	for i in 0 ..< len(inner) {
		c := inner[i]
		if c == '\\' {
			decoded, jerr := jsonrpc.decode_json_string_value(raw, allocator)
			if jerr != .None {
				return "", false, .Rpc_Decode_Error
			}
			return decoded, true, .None
		}
		if c == '"' || c < 0x20 {
			return "", false, .Rpc_Decode_Error
		}
	}
	return inner, false, .None
}

@(private, require_results)
async_decode_result_data :: proc(
	raw: string,
	allocator: runtime.Allocator,
) -> ([]u8, Error) {
	inner, owned, serr := async_result_json_string(raw, allocator)
	if serr != .None {
		return nil, serr
	}
	defer if owned {
		delete(inner, allocator)
	}
	data, perr := rpc.parse_data_bytes(inner, allocator)
	if perr != nil {
		return nil, map_rpc_error(&perr, allocator)
	}
	return data, .None
}

@(private, require_results)
async_complete_raw :: proc(
	s: ^rpc.Async_Session,
	id: u64,
	response: string,
	allocator: runtime.Allocator,
) -> (string, Error) {
	raw, rerr := rpc.async_complete(s, id, response, allocator)
	if rerr != nil {
		return "", map_rpc_error(&rerr, allocator)
	}
	return raw, .None
}
