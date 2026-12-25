package client

import "base:runtime"
import "core:strings"
import abi "onaz:chain/evm/abi"
import rpc "onaz:chain/evm/rpc"
import types "onaz:chain/evm/types"

// Typed asynchronous Multicall3 aggregate3 requests and results over the
// committed caller-buffer codec. Requests carry an explicit deployment
// address and block tag. Results own one decoded ABI buffer plus one header
// slice; every per-call return_data view points into that single buffer.

Async_Multicall3_Query :: struct {
	contract: types.Address,
	calls:    []Multicall3_Call,
	block:    rpc.Block_Tag,
}

// Async_Multicall3_Request_State holds the encoded calldata owned by a
// prepared browser request. Its pointer stays stable inside
// Async_Multicall3_Request until async_multicall3_request_destroy.
Async_Multicall3_Request_State :: struct {
	contract: types.Address,
	block:    rpc.Block_Tag,
	calldata: []u8,
}

// Async_Multicall3_Request is a move-only browser adapter descriptor. Owned
// calldata and state are released by async_multicall3_request_destroy after
// the adapter begin call returns.
Async_Multicall3_Request :: struct {
	method:    string,
	user:      rawptr,
	build:     rpc.Async_Params_Builder,
	state:     ^Async_Multicall3_Request_State,
	allocator: runtime.Allocator,
}

// Async_Multicall3_Owned_Result owns one decoded return buffer and one header
// slice. Each results[i].return_data borrows into bytes; release all storage
// once with async_multicall3_result_destroy using the same allocator.
Async_Multicall3_Owned_Result :: struct {
	bytes:   []u8,
	results: []Multicall3_Result_View,
}

// Async_Multicall3_Borrowed_Result borrows caller-provided byte and view
// scratch. Raw JSON is not retained.
Async_Multicall3_Borrowed_Result :: struct {
	bytes:   []u8,
	results: []Multicall3_Result_View,
}

@(private, require_results)
async_mc3_checked_typed_bytes :: proc(count, elem_size: int) -> (int, Error) {
	if count < 0 || elem_size <= 0 {
		return 0, Error(Client_Error.Invalid_Params)
	}
	if u64(count) > u64(max(int)) / u64(elem_size) {
		return 0, Error(Client_Error.Invalid_Params)
	}
	return count * elem_size, nil
}

// async_mc3_borrowed_alias_check rejects destination scratch that aliases the
// other destination, raw JSON input, q.calls descriptors or borrowed callData
// before any scratch write can invalidate policy or input bytes.
@(private, require_results)
async_mc3_borrowed_alias_check :: proc(
	q: ^Async_Multicall3_Query,
	raw_result: string,
	bytes_dst: []u8,
	views_dst: []Multicall3_Result_View,
) -> Error {
	views_bytes, verr := async_mc3_checked_typed_bytes(
		len(views_dst), size_of(Multicall3_Result_View),
	)
	if verr != nil {
		return verr
	}
	calls_bytes, cerr := async_mc3_checked_typed_bytes(len(q.calls), size_of(Multicall3_Call))
	if cerr != nil {
		return cerr
	}
	bytes_ptr := raw_data(bytes_dst)
	views_ptr := raw_data(views_dst)
	raw_ptr := rawptr(raw_data(raw_result))
	calls_ptr := raw_data(q.calls)
	if nft_wire_ranges_overlap(bytes_ptr, len(bytes_dst), views_ptr, views_bytes) ||
		nft_wire_ranges_overlap(bytes_ptr, len(bytes_dst), raw_ptr, len(raw_result)) ||
		nft_wire_ranges_overlap(views_ptr, views_bytes, raw_ptr, len(raw_result)) ||
		nft_wire_ranges_overlap(bytes_ptr, len(bytes_dst), calls_ptr, calls_bytes) ||
		nft_wire_ranges_overlap(views_ptr, views_bytes, calls_ptr, calls_bytes) {
		return Error(Client_Error.Invalid_Params)
	}
	for call in q.calls {
		if nft_wire_ranges_overlap(
			bytes_ptr, len(bytes_dst), raw_data(call.call_data), len(call.call_data),
		) || nft_wire_ranges_overlap(
			views_ptr, views_bytes, raw_data(call.call_data), len(call.call_data),
		) {
			return Error(Client_Error.Invalid_Params)
		}
	}
	return nil
}

@(private, require_results)
async_mc3_query_check :: proc(q: ^Async_Multicall3_Query) -> Error {
	if q == nil || q.block == nil || types.address_is_zero(q.contract) {
		return Error(Client_Error.Invalid_Params)
	}
	return nil
}

@(private)
async_mc3_params :: proc(user: rawptr, b: ^strings.Builder) {
	state := (^Async_Multicall3_Request_State)(user)
	rpc.param_call_object(b, rpc.Call_Request{to = state.contract, data = state.calldata})
	rpc.param_block_tag(b, state.block)
}

// async_multicall3_request encodes q with the buffer codec and returns a
// borrowed browser/native builder descriptor. q.calls are borrowed only for
// this call; the request owns its encoded calldata and state. Keep q.calls
// only for result validation, and release the request after adapter begin.
@(require_results)
async_multicall3_request :: proc(
	q: ^Async_Multicall3_Query,
	allocator := context.allocator,
) -> (Async_Multicall3_Request, Error) {
	if qerr := async_mc3_query_check(q); qerr != nil {
		return {}, qerr
	}
	required, rerr := multicall3_aggregate3_required_bytes(q.calls)
	if rerr != nil {
		return {}, rerr
	}
	calldata, aerr := make([]u8, required, allocator)
	if aerr != nil {
		return {}, Error(rpc.Decode_Error.Allocation_Failed)
	}
	encoded, cerr := multicall3_aggregate3_calldata_buf(q.calls, calldata)
	if cerr != nil {
		delete(calldata, allocator)
		return {}, cerr
	}
	state := new(Async_Multicall3_Request_State, allocator)
	if state == nil {
		delete(calldata, allocator)
		return {}, Error(rpc.Decode_Error.Allocation_Failed)
	}
	state^ = Async_Multicall3_Request_State{
		contract = q.contract,
		block    = q.block,
		calldata = encoded,
	}
	return Async_Multicall3_Request{
		method    = "eth_call",
		user      = state,
		build     = async_mc3_params,
		state     = state,
		allocator = allocator,
	}, nil
}

// async_multicall3_request_destroy releases a prepared request's owned state
// and calldata, then zeroes the descriptor. Safe on nil and zero requests.
async_multicall3_request_destroy :: proc(req: ^Async_Multicall3_Request) {
	if req == nil {
		return
	}
	if req.state != nil {
		if len(req.state.calldata) > 0 {
			delete(req.state.calldata, req.allocator)
		}
		free(req.state, req.allocator)
	}
	req^ = {}
}

// async_multicall3_begin builds and registers one native eth_call request for
// aggregate3 on q.contract at the explicit q.block. Returns owned request bytes
// for the host to send and delete; decode later with
// async_multicall3_complete. The encoded calldata is temporary and freed
// before return.
@(require_results)
async_multicall3_begin :: proc(
	s: ^rpc.Async_Session,
	q: ^Async_Multicall3_Query,
	allocator := context.allocator,
) -> (u64, []u8, Error) {
	if qerr := async_mc3_query_check(q); qerr != nil {
		return 0, nil, qerr
	}
	if s == nil {
		return 0, nil, Error(rpc.Transport_Error.Not_Configured)
	}
	required, rerr := multicall3_aggregate3_required_bytes(q.calls)
	if rerr != nil {
		return 0, nil, rerr
	}
	calldata, aerr := make([]u8, required, allocator)
	if aerr != nil {
		return 0, nil, Error(rpc.Decode_Error.Allocation_Failed)
	}
	defer delete(calldata, allocator)
	encoded, cerr := multicall3_aggregate3_calldata_buf(q.calls, calldata)
	if cerr != nil {
		return 0, nil, cerr
	}
	state := Async_Multicall3_Request_State{
		contract = q.contract,
		block    = q.block,
		calldata = encoded,
	}
	id, body, berr := async_read_begin(s, Async_Read_Request{
		method = "eth_call",
		user   = &state,
		build  = async_mc3_params,
	}, allocator)
	if berr != nil {
		return 0, nil, berr
	}
	return id, body, nil
}

// async_multicall3_validate_results checks exact result count, positional
// alignment with q.calls, and allowFailure semantics: a call with
// allowFailure=false cannot have success=false in a successful aggregate3
// response. Failed calls with allowFailure=true keep their failure return_data
// unchanged. Positional validation cannot detect a server returning the same
// count in a reordered order because result entries carry no call identity.
@(require_results)
async_multicall3_validate_results :: proc(
	q: ^Async_Multicall3_Query,
	results: []Multicall3_Result_View,
) -> Error {
	if qerr := async_mc3_query_check(q); qerr != nil {
		return qerr
	}
	if len(results) != len(q.calls) {
		return Error(abi.Error.Invalid_Length)
	}
	for i in 0 ..< len(results) {
		if !q.calls[i].allow_failure && !results[i].success {
			return Error(Client_Error.Invalid_Params)
		}
	}
	return nil
}

// async_multicall3_decode_owned decodes a raw JSON result string into owned
// storage. It uses one allocation for the decoded ABI bytes and one for the
// result header slice, independent of result count; return_data slices are
// views into bytes, never per-result copies. On error nothing is returned and
// no allocation remains. Release with async_multicall3_result_destroy.
@(require_results)
async_multicall3_decode_owned :: proc(
	q: ^Async_Multicall3_Query,
	raw_result: string,
	allocator := context.allocator,
) -> (Async_Multicall3_Owned_Result, Error) {
	if qerr := async_mc3_query_check(q); qerr != nil {
		return {}, qerr
	}
	inner, inner_owned, jerr := async_read_json_string(raw_result, allocator)
	if jerr != nil {
		return {}, jerr
	}
	defer if inner_owned {
		delete(inner, allocator)
	}
	bytes, perr := rpc.parse_data_bytes(inner, allocator)
	if perr != nil {
		return {}, map_rpc_error(perr)
	}
	views: []Multicall3_Result_View
	if len(q.calls) > 0 {
		allocated, aerr := make([]Multicall3_Result_View, len(q.calls), allocator)
		if aerr != nil {
			if len(bytes) > 0 {
				delete(bytes, allocator)
			}
			return {}, Error(rpc.Decode_Error.Allocation_Failed)
		}
		views = allocated
	}
	decoded, derr := multicall3_decode_aggregate3_view(bytes, len(q.calls), views)
	if derr != nil {
		if len(views) > 0 {
			delete(views, allocator)
		}
		if len(bytes) > 0 {
			delete(bytes, allocator)
		}
		return {}, derr
	}
	if verr := async_multicall3_validate_results(q, decoded); verr != nil {
		if len(views) > 0 {
			delete(views, allocator)
		}
		if len(bytes) > 0 {
			delete(bytes, allocator)
		}
		return {}, verr
	}
	return Async_Multicall3_Owned_Result{bytes = bytes, results = decoded}, nil
}

// async_multicall3_decode_borrowed decodes a browser Adapter_Event.result into
// caller-provided scratch. bytes_dst receives the single decoded ABI buffer;
// views_dst receives the header slice; returned views borrow both buffers.
// No allocation occurs for unescaped JSON results. allocator is used only for
// temporary unescaping of escaped JSON strings, released before return.
// bytes_dst and views_dst must not overlap each other, raw_result, q.calls
// descriptors or borrowed callData; alias, capacity and hex errors reject
// before writes. After a rejected ABI payload or allowFailure policy payload,
// bytes_dst and views_dst contain unspecified scratch and must not be used as
// a result. The returned result borrows both buffers and stays valid only
// while they remain unchanged.
@(require_results)
async_multicall3_decode_borrowed :: proc(
	q: ^Async_Multicall3_Query,
	raw_result: string,
	bytes_dst: []u8,
	views_dst: []Multicall3_Result_View,
	allocator := context.allocator,
) -> (Async_Multicall3_Borrowed_Result, Error) {
	if qerr := async_mc3_query_check(q); qerr != nil {
		return {}, qerr
	}
	inner, inner_owned, jerr := async_read_json_string(raw_result, allocator)
	if jerr != nil {
		return {}, jerr
	}
	defer if inner_owned {
		delete(inner, allocator)
	}
	if len(inner) < 2 || inner[0] != '0' || (inner[1] != 'x' && inner[1] != 'X') {
		return {}, Error(rpc.Decode_Error.Invalid_Hex)
	}
	hexpart := inner[2:]
	if len(hexpart) % 2 != 0 {
		return {}, Error(rpc.Decode_Error.Invalid_Hex)
	}
	nbytes := len(hexpart) / 2
	if nbytes > len(bytes_dst) {
		return {}, Error(types.Error.Buffer_Too_Small)
	}
	if len(views_dst) < len(q.calls) {
		return {}, Error(abi.Error.Buffer_Too_Small)
	}
	if aerr := async_mc3_borrowed_alias_check(q, raw_result, bytes_dst, views_dst); aerr != nil {
		return {}, aerr
	}
	for i in 0 ..< len(hexpart) {
		if _, ok := types.hex_nibble(hexpart[i]); !ok {
			return {}, Error(rpc.Decode_Error.Invalid_Hex)
		}
	}
	bytes := bytes_dst[:nbytes]
	if nbytes > 0 {
		if _, herr := types.hex_decode_buf(hexpart, bytes); herr != .None {
			return {}, Error(herr)
		}
	}
	views, derr := multicall3_decode_aggregate3_view(bytes, len(q.calls), views_dst)
	if derr != nil {
		return {}, derr
	}
	if verr := async_multicall3_validate_results(q, views); verr != nil {
		return {}, verr
	}
	return Async_Multicall3_Borrowed_Result{bytes = bytes, results = views}, nil
}

// async_multicall3_complete consumes the pending id, accepts an owned raw
// JSON result and returns an owned decoded result. The query is validated
// before touching the session, so an invalid query leaves id pending. RPC,
// stale-id, malformed and policy errors consume the id terminally and leave
// no allocations.
@(require_results)
async_multicall3_complete :: proc(
	s: ^rpc.Async_Session,
	q: ^Async_Multicall3_Query,
	id: u64,
	response: string,
	allocator := context.allocator,
) -> (Async_Multicall3_Owned_Result, Error) {
	if qerr := async_mc3_query_check(q); qerr != nil {
		return {}, qerr
	}
	raw, rerr := async_read_complete(s, id, response, allocator)
	if rerr != nil {
		return {}, rerr
	}
	defer if len(raw) > 0 {
		delete(raw, allocator)
	}
	return async_multicall3_decode_owned(q, raw, allocator)
}

// async_multicall3_result_destroy frees an owned decoded result's header slice
// and single ABI buffer, then zeroes the result. Use the allocator passed to
// async_multicall3_decode_owned or async_multicall3_complete.
async_multicall3_result_destroy :: proc(
	result: ^Async_Multicall3_Owned_Result,
	allocator := context.allocator,
) {
	if result == nil {
		return
	}
	if len(result.results) > 0 {
		delete(result.results, allocator)
	}
	if len(result.bytes) > 0 {
		delete(result.bytes, allocator)
	}
	result^ = {}
}
