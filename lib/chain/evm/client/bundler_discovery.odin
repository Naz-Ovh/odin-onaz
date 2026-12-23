package client

import "base:runtime"
import "core:strings"
import njson "onaz:encoding/njson"
import rpc "onaz:chain/evm/rpc"
import types "onaz:chain/evm/types"
import jsonrpc "onaz:net/jsonrpc"

// Typed eth_supportedEntryPoints discovery for ERC-4337 bundlers.
//
// Native callers use bundler_supported_entry_points. Async sessions use
// async_bundler_supported_entry_points_begin then
// async_bundler_supported_entry_points_complete. Browser fetch/ws/provider
// adapters pass async_bundler_supported_entry_points_request to *_begin_builder
// and decode Adapter_Event.result with bundler_supported_entry_points_result;
// clone Adapter_Event.err with bundler_supported_entry_points_error_clone.
//
// Results are strict bounded arrays (at most BUNDLER_SUPPORTED_ENTRY_POINTS_MAX)
// of 20-byte addresses in server order, without zero or duplicate addresses.
// The returned address slice is owned by the caller; release it with
// bundler_discovery_result_destroy. RPC errors are preserved unchanged.
//
// Discovery does not query or verify the chain ID, does not trust the
// addresses as compatible with the caller's chain, and does not select a
// preferred EntryPoint. Verify the chain ID separately before relying on the
// list.

BUNDLER_SUPPORTED_ENTRY_POINTS_METHOD :: "eth_supportedEntryPoints"
BUNDLER_SUPPORTED_ENTRY_POINTS_MAX :: 64

@(private)
BUNDLER_DISCOVERY_REQUEST_CAP :: 128

@(private)
BUNDLER_DISCOVERY_MAX_RESULT_BYTES :: 64 * 1024

// Bundler_Discovery_Result owns the decoded entry_point addresses. Release it
// with bundler_discovery_result_destroy using the allocator passed to the
// decoder.
Bundler_Discovery_Result :: struct {
	entry_points: []types.Address,
}

// Async_Bundler_Discovery_Query carries no fields; pass a live local value to
// async_bundler_supported_entry_points_request. The descriptor borrows it only
// until the adapter begin call returns.
Async_Bundler_Discovery_Query :: struct {}

@(private, require_results)
bundler_discovery_map_jsonrpc_error :: proc(err: jsonrpc.Error) -> Error {
	switch value in err {
	case nil:
		return nil
	case jsonrpc.Transport_Error:
		return Error(rpc.Transport_Error(value))
	case jsonrpc.Rpc_Error:
		return Error(rpc.Rpc_Error(value))
	case jsonrpc.Decode_Error:
		switch value {
		case .None:
			return nil
		case .Invalid_Json:
			return Error(rpc.Decode_Error.Invalid_Json)
		case .Invalid_Envelope:
			return Error(rpc.Decode_Error.Invalid_Envelope)
		case .Missing_Result:
			return Error(rpc.Decode_Error.Missing_Result)
		case .Missing_Error:
			return Error(rpc.Decode_Error.Missing_Error)
		case .Invalid_Id:
			return Error(rpc.Decode_Error.Invalid_Id)
		case .Overflow:
			return Error(rpc.Decode_Error.Overflow)
		case .Missing_Field:
			return Error(rpc.Decode_Error.Missing_Field)
		case .Wrong_Type:
			return Error(rpc.Decode_Error.Wrong_Type)
		case .Allocation_Failed:
			return Error(rpc.Decode_Error.Allocation_Failed)
		}
	case jsonrpc.Opaque_Error:
		if value.code >= int(rpc.Decode_Error.Invalid_Quantity) &&
			value.code <= int(rpc.Decode_Error.Invalid_Hash) {
			return Error(rpc.Decode_Error(value.code))
		}
		return Error(rpc.Decode_Error.Wrong_Type)
	}
	return Error(Client_Error.Internal)
}

@(private, require_results)
bundler_discovery_njson_error :: proc(err: njson.Error) -> Error {
	if err.code == .No_Mem {
		return Error(rpc.Decode_Error.Allocation_Failed)
	}
	return Error(rpc.Decode_Error.Invalid_Json)
}

@(private, require_results)
bundler_discovery_parse_address :: proc(text: string) -> (types.Address, Error) {
	if len(text) != 42 || text[0] != '0' || text[1] != 'x' {
		return {}, Error(rpc.Decode_Error.Invalid_Address)
	}
	address, aerr := types.address_from_hex(text)
	if aerr != .None {
		return {}, Error(rpc.Decode_Error.Invalid_Address)
	}
	if types.address_is_zero(address) {
		return {}, Error(Client_Error.Invalid_Params)
	}
	return address, nil
}

// bundler_supported_entry_points_result strictly decodes one
// eth_supportedEntryPoints raw JSON result array. It rejects non-arrays,
// non-string elements, malformed or non-canonical addresses, zero addresses,
// duplicates and lists longer than BUNDLER_SUPPORTED_ENTRY_POINTS_MAX. The
// address slice is a single allocation on success; errors allocate nothing
// permanently.
@(require_results)
bundler_supported_entry_points_result :: proc(
	raw: string,
	allocator := context.allocator,
) -> (Bundler_Discovery_Result, Error) {
	if len(raw) > BUNDLER_DISCOVERY_MAX_RESULT_BYTES {
		return {}, Error(Client_Error.Invalid_Params)
	}
	cursor := njson.cursor_init_string(raw)
	kind, kerr := njson.cursor_peek_kind(&cursor)
	if kerr.code != .None {
		return {}, bundler_discovery_njson_error(kerr)
	}
	if kind != .Array {
		return {}, Error(rpc.Decode_Error.Wrong_Type)
	}
	if err := njson.cursor_enter_array(&cursor); err.code != .None {
		return {}, bundler_discovery_njson_error(err)
	}
	scratch: [dynamic]u8
	scratch.allocator = allocator
	defer delete(scratch)
	parsed: [BUNDLER_SUPPORTED_ENTRY_POINTS_MAX]types.Address
	count := 0
	first := true
	for {
		more, eerr := njson.cursor_next_elem(&cursor, &first)
		if eerr.code != .None {
			return {}, bundler_discovery_njson_error(eerr)
		}
		if !more {
			break
		}
		elem_kind, elem_kerr := njson.cursor_peek_kind(&cursor)
		if elem_kerr.code != .None {
			return {}, bundler_discovery_njson_error(elem_kerr)
		}
		if elem_kind != .String {
			return {}, Error(rpc.Decode_Error.Wrong_Type)
		}
		text, _, serr := njson.cursor_read_string(&cursor, &scratch)
		if serr.code != .None {
			return {}, bundler_discovery_njson_error(serr)
		}
		if count >= len(parsed) {
			return {}, Error(Client_Error.Invalid_Params)
		}
		address, aerr := bundler_discovery_parse_address(text)
		if aerr != nil {
			return {}, aerr
		}
		for i in 0 ..< count {
			if parsed[i] == address {
				return {}, Error(Client_Error.Invalid_Params)
			}
		}
		parsed[count] = address
		count += 1
	}
	if terr := njson.cursor_finish_trailing(&cursor); terr.code != .None {
		return {}, bundler_discovery_njson_error(terr)
	}
	result: Bundler_Discovery_Result
	if count > 0 {
		addresses, aerr := make([]types.Address, count, allocator)
		if aerr != nil {
			return {}, Error(rpc.Decode_Error.Allocation_Failed)
		}
		copy(addresses, parsed[:count])
		result.entry_points = addresses
	}
	return result, nil
}

// bundler_discovery_result_destroy releases the result's address slice and
// zeroes the result. Safe on nil, zero and repeated calls.
bundler_discovery_result_destroy :: proc(
	result: ^Bundler_Discovery_Result,
	allocator := context.allocator,
) {
	if result == nil {
		return
	}
	if len(result.entry_points) > 0 {
		delete(result.entry_points, allocator)
	}
	result^ = {}
}

@(private, require_results)
bundler_discovery_native_call :: proc(
	c: ^rpc.Client,
	allocator: runtime.Allocator,
) -> (string, Error) {
	builder, berr := strings.builder_make_len_cap(0, BUNDLER_DISCOVERY_REQUEST_CAP, allocator)
	if berr != nil {
		return "", Error(rpc.Decode_Error.Allocation_Failed)
	}
	defer strings.builder_destroy(&builder)
	id := rpc.client_next_id(c)
	rpc.request_begin(&builder, id, BUNDLER_SUPPORTED_ENTRY_POINTS_METHOD)
	rpc.request_end(&builder)
	request := strings.to_string(builder)
	if len(request) > BUNDLER_DISCOVERY_REQUEST_CAP {
		return "", Error(Client_Error.Internal)
	}
	body, terr := rpc.transport_send(c.transport, transmute([]u8)request, allocator)
	if terr != nil {
		return "", map_rpc_error(terr)
	}
	checked, cerr := jsonrpc.check_response_size(body, c.max_response_bytes, allocator)
	if cerr != nil {
		return "", bundler_discovery_map_jsonrpc_error(cerr)
	}
	defer if len(checked) > 0 {
		delete(checked, allocator)
	}
	result, perr := jsonrpc.parse_single_result(string(checked), id, allocator)
	if perr != nil {
		return "", bundler_discovery_map_jsonrpc_error(perr)
	}
	return result, nil
}

// bundler_supported_entry_points reads eth_supportedEntryPoints through the
// client's RPC transport and returns the strict decoded address list. RPC
// errors remain rpc.Rpc_Error values without revert decoding. The chain ID is
// not checked and no EntryPoint is trusted or selected automatically.
@(require_results)
bundler_supported_entry_points :: proc(
	c: ^Client,
	allocator := context.allocator,
) -> (Bundler_Discovery_Result, Error) {
	if c == nil {
		return {}, Error(Client_Error.Null_Client)
	}
	raw, err := bundler_discovery_native_call(&c.rpc, allocator)
	if err != nil {
		return {}, err
	}
	defer if len(raw) > 0 {
		delete(raw, allocator)
	}
	return bundler_supported_entry_points_result(raw, allocator)
}

@(private)
async_bundler_supported_entry_points_params :: proc(user: rawptr, b: ^strings.Builder) {
	_ = user
	_ = b
}

// async_bundler_supported_entry_points_request builds the no-parameter
// eth_supportedEntryPoints descriptor for rpc.Async_Session and browser
// *_begin_builder adapters. q must outlive and stay unchanged until the begin
// call returns; nil returns an empty descriptor.
@(require_results)
async_bundler_supported_entry_points_request :: proc(
	q: ^Async_Bundler_Discovery_Query,
) -> Async_Read_Request {
	if q == nil {
		return {}
	}
	return Async_Read_Request{
		method = BUNDLER_SUPPORTED_ENTRY_POINTS_METHOD,
		user   = q,
		build  = async_bundler_supported_entry_points_params,
	}
}

// async_bundler_supported_entry_points_begin builds and registers one native
// async eth_supportedEntryPoints request. Returns owned request bytes for the
// host to send and delete; complete later with
// async_bundler_supported_entry_points_complete.
@(require_results)
async_bundler_supported_entry_points_begin :: proc(
	s: ^rpc.Async_Session,
	allocator := context.allocator,
) -> (u64, []u8, Error) {
	id, body, err := rpc.async_begin(
		s, BUNDLER_SUPPORTED_ENTRY_POINTS_METHOD, "", allocator,
	)
	if err != nil {
		return 0, nil, map_rpc_error(err)
	}
	return id, body, nil
}

// async_bundler_supported_entry_points_complete consumes id and decodes the
// response. RPC errors preserve their code, message and data without revert
// decoding; stale ids return Transport_Error.Not_Found. Decode errors consume
// the id terminally and leave no allocations.
@(require_results)
async_bundler_supported_entry_points_complete :: proc(
	s: ^rpc.Async_Session,
	id: u64,
	response: string,
	allocator := context.allocator,
) -> (Bundler_Discovery_Result, Error) {
	raw, err := rpc.async_complete(s, id, response, allocator)
	if err != nil {
		return {}, map_rpc_error(err)
	}
	defer if len(raw) > 0 {
		delete(raw, allocator)
	}
	return bundler_supported_entry_points_result(raw, allocator)
}

// bundler_supported_entry_points_error_clone copies a borrowed browser
// Adapter_Event.err into an owned client Error while preserving rpc.Rpc_Error
// code, message and data exactly (no revert decoding). Release with
// error_destroy.
@(require_results)
bundler_supported_entry_points_error_clone :: proc(
	err: rpc.Error,
	allocator := context.allocator,
) -> Error {
	if err == nil {
		return nil
	}
	switch value in err {
	case rpc.Rpc_Error:
		cloned, ok := async_read_rpc_error_clone(value, allocator)
		if !ok {
			return Error(Client_Error.Alloc_Failed)
		}
		return Error(cloned)
	case rpc.Transport_Error:
		return Error(value)
	case rpc.Decode_Error:
		return Error(value)
	}
	return Error(Client_Error.Internal)
}
