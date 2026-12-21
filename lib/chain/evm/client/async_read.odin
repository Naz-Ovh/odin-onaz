package client

import "base:runtime"
import "core:strings"
import abi "onaz:chain/evm/abi"
import rpc "onaz:chain/evm/rpc"
import types "onaz:chain/evm/types"
import jsonrpc "onaz:net/jsonrpc"

// Caller-driven async reads over rpc.Async_Session and the browser RPC
// adapters: build an Async_Read_Request, begin it, decode the result.
// No call blocks, polls or spawns a thread.
//
// Begin a read, send the owned body, and free it:
//	q := client.Async_Balance_Query{addr = addr}
//	req := client.async_balance_request(&q)
//	id, body, berr := client.async_read_begin(&s, req)
//	if berr != nil { client.error_destroy(&berr); return }
//	send_and_remember_id(id, body); delete(body)
//
// Later, complete with the response and free the owned raw result:
//	raw, rerr := client.async_read_complete(&s, id, response)
//	if rerr != nil { client.error_destroy(&rerr); return }
//	bal, derr := client.async_balance_result(raw); delete(raw)
//	if derr != nil { client.error_destroy(&derr); return }
//	use(bal)
//
// Direct fixed-query helpers skip the descriptor; body is owned by caller:
//	id, body, berr := client.async_balance_begin(&s, addr) // default Latest
//	// async_nonce_begin defaults Pending. Send body, then delete(body).
//
// Adapter hosts call *_begin_builder(req.method, req.user, req.build)
// immediately. req and the query it borrows are immutable for that call;
// do not retain req.user or req.build after it returns. Decode
// Adapter_Event.result with the matching *_result helper; clone
// Adapter_Event.err with async_read_error_clone before the callback returns.

// Async_Read_Request is an immutable borrowed descriptor for one typed
// request. begin calls build(user, b) synchronously; keep the query alive
// and unchanged until the begin returns, and never retain user or build.
// A nil query constructor returns an empty descriptor that async_read_begin
// rejects as Client_Error.Invalid_Params.
Async_Read_Request :: struct {
	method: string,
	user:   rawptr,
	build:  rpc.Async_Params_Builder,
}

// Async_Balance_Query holds eth_getBalance params. Zero block means Latest.
Async_Balance_Query :: struct {
	addr:  types.Address,
	block: rpc.Block_Tag,
}

// Async_Nonce_Query holds eth_getTransactionCount params. Zero block means
// Pending.
Async_Nonce_Query :: struct {
	addr:  types.Address,
	block: rpc.Block_Tag,
}

// Async_Call_Query holds eth_call params. calldata is borrowed for the begin
// call only. Zero block means Latest.
Async_Call_Query :: struct {
	to:       types.Address,
	calldata: []u8,
	block:    rpc.Block_Tag,
}

// Async_ERC20_Balance_Query holds balanceOf(owner) call params. Zero block
// means Latest.
Async_ERC20_Balance_Query :: struct {
	token: types.Address,
	owner: types.Address,
	block: rpc.Block_Tag,
}

// Async_ERC20_Allowance_Query holds allowance(owner, spender) call params.
// Zero block means Latest.
Async_ERC20_Allowance_Query :: struct {
	token:   types.Address,
	owner:   types.Address,
	spender: types.Address,
	block:   rpc.Block_Tag,
}

// async_read_block_tag maps a zero Block_Tag to the op default; an explicit
// number (including 0) or named tag is preserved.
@(private, require_results)
async_read_block_tag :: proc(block: rpc.Block_Tag, fallback: rpc.Block_Tag_Name) -> rpc.Block_Tag {
	if block == nil {
		return fallback
	}
	return block
}

// async_balance_params writes q's params; async_read_begin validated user and
// build before calling this private builder.
@(private)
async_balance_params :: proc(user: rawptr, b: ^strings.Builder) {
	q := (^Async_Balance_Query)(user)
	rpc.param_address(b, q.addr)
	rpc.param_block_tag(b, async_read_block_tag(q.block, .Latest))
}

@(private)
async_nonce_params :: proc(user: rawptr, b: ^strings.Builder) {
	q := (^Async_Nonce_Query)(user)
	rpc.param_address(b, q.addr)
	rpc.param_block_tag(b, async_read_block_tag(q.block, .Pending))
}

@(private)
async_call_params :: proc(user: rawptr, b: ^strings.Builder) {
	q := (^Async_Call_Query)(user)
	rpc.param_call_object(b, rpc.Call_Request{to = q.to, data = q.calldata})
	rpc.param_block_tag(b, async_read_block_tag(q.block, .Latest))
}

@(private)
async_erc20_balance_params :: proc(user: rawptr, b: ^strings.Builder) {
	q := (^Async_ERC20_Balance_Query)(user)
	calldata: [36]u8
	calldata[0] = 0x70
	calldata[1] = 0xa0
	calldata[2] = 0x82
	calldata[3] = 0x31
	copy(calldata[16:36], q.owner[:])
	rpc.param_call_object(b, rpc.Call_Request{to = q.token, data = calldata[:]})
	rpc.param_block_tag(b, async_read_block_tag(q.block, .Latest))
}

@(private)
async_erc20_allowance_params :: proc(user: rawptr, b: ^strings.Builder) {
	q := (^Async_ERC20_Allowance_Query)(user)
	calldata: [68]u8
	calldata[0] = 0xdd
	calldata[1] = 0x62
	calldata[2] = 0xed
	calldata[3] = 0x3e
	copy(calldata[16:36], q.owner[:])
	copy(calldata[48:68], q.spender[:])
	rpc.param_call_object(b, rpc.Call_Request{to = q.token, data = calldata[:]})
	rpc.param_block_tag(b, async_read_block_tag(q.block, .Latest))
}

// async_balance_request builds the eth_getBalance descriptor. q must outlive
// and stay unchanged until the begin call returns.
@(require_results)
async_balance_request :: proc(q: ^Async_Balance_Query) -> Async_Read_Request {
	if q == nil {
		return {}
	}
	return Async_Read_Request{method = "eth_getBalance", user = q, build = async_balance_params}
}

// async_nonce_request builds the eth_getTransactionCount descriptor. q must
// outlive and stay unchanged until the begin call returns.
@(require_results)
async_nonce_request :: proc(q: ^Async_Nonce_Query) -> Async_Read_Request {
	if q == nil {
		return {}
	}
	return Async_Read_Request{
		method = "eth_getTransactionCount",
		user   = q,
		build  = async_nonce_params,
	}
}

// async_call_request builds the eth_call descriptor. q and q.calldata must
// outlive and stay unchanged until the begin call returns.
@(require_results)
async_call_request :: proc(q: ^Async_Call_Query) -> Async_Read_Request {
	if q == nil {
		return {}
	}
	return Async_Read_Request{method = "eth_call", user = q, build = async_call_params}
}

// async_erc20_balance_request builds the balanceOf call descriptor. q must
// outlive and stay unchanged until the begin call returns.
@(require_results)
async_erc20_balance_request :: proc(q: ^Async_ERC20_Balance_Query) -> Async_Read_Request {
	if q == nil {
		return {}
	}
	return Async_Read_Request{method = "eth_call", user = q, build = async_erc20_balance_params}
}

// async_erc20_allowance_request builds the allowance call descriptor. q must
// outlive and stay unchanged until the begin call returns.
@(require_results)
async_erc20_allowance_request :: proc(q: ^Async_ERC20_Allowance_Query) -> Async_Read_Request {
	if q == nil {
		return {}
	}
	return Async_Read_Request{method = "eth_call", user = q, build = async_erc20_allowance_params}
}

// async_read_begin validates req, registers it on s and returns its id plus
// owned request bytes the host sends and then deletes. Incomplete descriptors
// return Invalid_Params before touching s. Later rpc errors never leave a
// pending entry but may consume the session id counter.
@(require_results)
async_read_begin :: proc(
	s: ^rpc.Async_Session,
	req: Async_Read_Request,
	allocator := context.allocator,
) -> (u64, []u8, Error) {
	if len(req.method) == 0 || req.user == nil || req.build == nil {
		return 0, nil, Error(Client_Error.Invalid_Params)
	}
	id, bytes, err := rpc.async_begin_builder(s, req.method, req.user, req.build, allocator)
	if err != nil {
		return 0, nil, map_rpc_error(err)
	}
	return id, bytes, nil
}

// Fixed-query balance/nonce params: ["0x<40 hex>","<tag>"]. Delimiters are
// compact constants; max tag body is a max-u64 QUANTITY ("0x" + 16 digits).
@(private)
ASYNC_READ_ADDR_PARAMS_PREFIX :: `["0x`
@(private)
ASYNC_READ_ADDR_PARAMS_SEP :: `","`
@(private)
ASYNC_READ_ADDR_PARAMS_SUFFIX :: `"]`
@(private)
ASYNC_READ_ADDR_HEX_LEN :: 40
@(private)
ASYNC_READ_TAG_BODY_MAX :: 18
// ASYNC_READ_ADDR_PARAMS_CAP is 4 + 40 + 3 + 18 + 2 = 67 bytes.
@(private)
ASYNC_READ_ADDR_PARAMS_CAP :: len(ASYNC_READ_ADDR_PARAMS_PREFIX) + ASYNC_READ_ADDR_HEX_LEN + len(ASYNC_READ_ADDR_PARAMS_SEP) + ASYNC_READ_TAG_BODY_MAX + len(ASYNC_READ_ADDR_PARAMS_SUFFIX)

// async_read_fixed_params writes exact balance/nonce params into dst without
// allocation. dst must hold ASYNC_READ_ADDR_PARAMS_CAP bytes; errors return
// Buffer_Too_Small rather than truncating.
@(private, require_results)
async_read_fixed_params :: proc(
	addr: types.Address,
	block: rpc.Block_Tag,
	fallback: rpc.Block_Tag_Name,
	dst: []u8,
) -> (string, Error) {
	if len(dst) < ASYNC_READ_ADDR_PARAMS_CAP {
		return "", Error(types.Error.Buffer_Too_Small)
	}
	pos := 0
	copy(dst[pos:], ASYNC_READ_ADDR_PARAMS_PREFIX)
	pos += len(ASYNC_READ_ADDR_PARAMS_PREFIX)
	a := addr
	_, herr := types.hex_encode_buf(a[:], dst[pos:pos + ASYNC_READ_ADDR_HEX_LEN])
	if herr != .None {
		return "", Error(herr)
	}
	pos += ASYNC_READ_ADDR_HEX_LEN
	copy(dst[pos:], ASYNC_READ_ADDR_PARAMS_SEP)
	pos += len(ASYNC_READ_ADDR_PARAMS_SEP)
	tag := async_read_block_tag(block, fallback)
	switch t in tag {
	case u64:
		q, qerr := types.u256_to_quantity_hex_buf(types.u256_from_u64(t), dst[pos:])
		if qerr != .None {
			return "", Error(qerr)
		}
		pos += len(q)
	case rpc.Block_Tag_Name:
		name := rpc.block_tag_name_string(t)
		if len(name) > ASYNC_READ_TAG_BODY_MAX || len(name) > len(dst) - pos {
			return "", Error(types.Error.Buffer_Too_Small)
		}
		copy(dst[pos:], name)
		pos += len(name)
	}
	copy(dst[pos:], ASYNC_READ_ADDR_PARAMS_SUFFIX)
	pos += len(ASYNC_READ_ADDR_PARAMS_SUFFIX)
	return string(dst[:pos]), nil
}

@(private, require_results)
async_read_fixed_begin :: proc(
	s: ^rpc.Async_Session,
	method: string,
	addr: types.Address,
	block: rpc.Block_Tag,
	fallback: rpc.Block_Tag_Name,
	allocator: runtime.Allocator,
) -> (u64, []u8, Error) {
	params_buf: [ASYNC_READ_ADDR_PARAMS_CAP]u8
	params, perr := async_read_fixed_params(addr, block, fallback, params_buf[:])
	if perr != nil {
		return 0, nil, perr
	}
	id, bytes, err := rpc.async_begin(s, method, params, allocator)
	if err != nil {
		return 0, nil, map_rpc_error(err)
	}
	return id, bytes, nil
}

// async_balance_begin builds an owned eth_getBalance request for addr at block
// (default Latest) in one allocation and registers it on s. Delete returned
// request bytes with allocator; complete with async_read_complete then
// async_balance_result.
@(require_results)
async_balance_begin :: proc(
	s: ^rpc.Async_Session,
	addr: types.Address,
	block: rpc.Block_Tag = rpc.Block_Tag_Name.Latest,
	allocator := context.allocator,
) -> (u64, []u8, Error) {
	return async_read_fixed_begin(s, "eth_getBalance", addr, block, .Latest, allocator)
}

// async_nonce_begin builds an owned eth_getTransactionCount request for addr
// at block (default Pending) in one allocation and registers it on s. Delete
// returned request bytes with allocator; complete with async_read_complete
// then async_nonce_result.
@(require_results)
async_nonce_begin :: proc(
	s: ^rpc.Async_Session,
	addr: types.Address,
	block: rpc.Block_Tag = rpc.Block_Tag_Name.Pending,
	allocator := context.allocator,
) -> (u64, []u8, Error) {
	return async_read_fixed_begin(s, "eth_getTransactionCount", addr, block, .Pending, allocator)
}

// async_read_complete consumes the response for id from s and returns the
// owned raw JSON result (delete with allocator). RPC errors, including
// eth_call reverts, map to owned errors (error_destroy).
@(require_results)
async_read_complete :: proc(
	s: ^rpc.Async_Session,
	id: u64,
	response: string,
	allocator := context.allocator,
) -> (string, Error) {
	raw, err := rpc.async_complete(s, id, response, allocator)
	if err != nil {
		return "", map_call_error(err, allocator)
	}
	return raw, nil
}

@(private, require_results)
async_read_jsonrpc_error :: proc(err: jsonrpc.Decode_Error) -> Error {
	switch err {
	case .None:
		return nil
	case .Invalid_Json:
		return Error(rpc.Decode_Error.Invalid_Json)
	case .Wrong_Type:
		return Error(rpc.Decode_Error.Wrong_Type)
	case .Overflow:
		return Error(rpc.Decode_Error.Overflow)
	case .Allocation_Failed:
		return Error(rpc.Decode_Error.Allocation_Failed)
	case .Invalid_Envelope, .Missing_Result, .Missing_Error, .Invalid_Id, .Missing_Field:
		return Error(rpc.Decode_Error.Invalid_Json)
	}
	return Error(rpc.Decode_Error.Invalid_Json)
}

// async_read_json_string returns the unquoted contents of a JSON string.
// Unescaped strings borrow raw (owned=false), keeping the hex fast path
// allocation-free; valid escaped strings decode into an owned string
// (owned=true) that the caller deletes with allocator.
@(private, require_results)
async_read_json_string :: proc(
	raw: string,
	allocator: runtime.Allocator,
) -> (value: string, owned: bool, err: Error) {
	if len(raw) < 2 || raw[0] != '"' || raw[len(raw) - 1] != '"' {
		return "", false, Error(rpc.Decode_Error.Wrong_Type)
	}
	inner := raw[1:len(raw) - 1]
	for i in 0 ..< len(inner) {
		c := inner[i]
		if c == '\\' {
			decoded, jerr := jsonrpc.decode_json_string_value(raw, allocator)
			if jerr != .None {
				return "", false, async_read_jsonrpc_error(jerr)
			}
			return decoded, true, nil
		}
		if c == '"' || c < 0x20 {
			return "", false, Error(rpc.Decode_Error.Invalid_Json)
		}
	}
	return inner, false, nil
}

// async_balance_result decodes an eth_getBalance raw JSON result.
@(require_results)
async_balance_result :: proc(result: string, allocator := context.allocator) -> (types.U256, Error) {
	inner, owned, serr := async_read_json_string(result, allocator)
	if serr != nil {
		return {}, serr
	}
	defer if owned {
		delete(inner, allocator)
	}
	v, err := rpc.parse_quantity_u256(inner)
	return v, map_rpc_error(err)
}

// async_nonce_result decodes an eth_getTransactionCount raw JSON result.
@(require_results)
async_nonce_result :: proc(result: string, allocator := context.allocator) -> (u64, Error) {
	inner, owned, serr := async_read_json_string(result, allocator)
	if serr != nil {
		return 0, serr
	}
	defer if owned {
		delete(inner, allocator)
	}
	v, err := rpc.parse_quantity_u64(inner)
	return v, map_rpc_error(err)
}

// async_call_result decodes an eth_call raw JSON result into owned values
// (release with abi.values_destroy).
@(require_results)
async_call_result :: proc(
	result: string,
	return_types: []abi.Abi_Type,
	allocator := context.allocator,
) -> ([]abi.Abi_Value, Error) {
	inner, owned, serr := async_read_json_string(result, allocator)
	if serr != nil {
		return nil, serr
	}
	defer if owned {
		delete(inner, allocator)
	}
	ret, err := rpc.parse_data_bytes(inner, allocator)
	if err != nil {
		return nil, map_rpc_error(err)
	}
	defer delete(ret, allocator)
	vals, aerr := abi.decode_params(return_types, ret, allocator)
	if aerr != .None {
		return nil, Error(aerr)
	}
	return vals, nil
}

// async_erc20_u256_result decodes exactly one 32-byte ABI word directly into
// a U256 without ABI heap arrays. Common unescaped results allocate nothing;
// escaped JSON strings allocate only in the fallback decoder.
@(private, require_results)
async_erc20_u256_result :: proc(result: string, allocator: runtime.Allocator) -> (types.U256, Error) {
	inner, owned, serr := async_read_json_string(result, allocator)
	if serr != nil {
		return {}, serr
	}
	defer if owned {
		delete(inner, allocator)
	}
	if len(inner) < 2 || inner[0] != '0' || (inner[1] != 'x' && inner[1] != 'X') {
		return {}, Error(rpc.Decode_Error.Invalid_Hex)
	}
	word: [32]u8
	if _, herr := types.hex_decode_buf(inner[2:], word[:]); herr != .None {
		return {}, Error(herr)
	}
	return types.u256_from_be_bytes(word), nil
}

// async_erc20_balance_result decodes a balanceOf eth_call result.
@(require_results)
async_erc20_balance_result :: proc(result: string, allocator := context.allocator) -> (types.U256, Error) {
	return async_erc20_u256_result(result, allocator)
}

// async_erc20_allowance_result decodes an allowance eth_call result.
@(require_results)
async_erc20_allowance_result :: proc(result: string, allocator := context.allocator) -> (types.U256, Error) {
	return async_erc20_u256_result(result, allocator)
}

// async_read_revert_error decodes 0x revert data into an owned Revert.
// Returns (err, true) when decode completed, including allocation failure;
// (nil, false) when the data is not a decodable revert.
@(private, require_results)
async_read_revert_error :: proc(encoded: string, allocator: runtime.Allocator) -> (Error, bool) {
	if len(encoded) < 2 || encoded[0] != '0' || encoded[1] != 'x' {
		return nil, false
	}
	// Revert data shorter than a 4-byte selector is never decodable.
	if len(encoded) < 10 {
		return nil, false
	}
	data, perr := rpc.parse_data_bytes(encoded, allocator)
	if perr != nil {
		if de, ok := perr.(rpc.Decode_Error); ok && de == .Allocation_Failed {
			return Error(Client_Error.Alloc_Failed), true
		}
		return nil, false
	}
	decoded, derr := abi.decode_revert(data, allocator)
	if len(data) > 0 {
		delete(data, allocator)
	}
	if derr == .Alloc_Failed {
		return Error(Client_Error.Alloc_Failed), true
	}
	if derr != .None {
		return nil, false
	}
	return Error(revert_from_decoded(decoded)), true
}

@(private, require_results)
async_read_clone_string :: proc(s: string, allocator: runtime.Allocator) -> (string, bool) {
	if len(s) == 0 {
		return "", true
	}
	out, aerr := make([]u8, len(s), allocator)
	if aerr != nil {
		return "", false
	}
	copy(out, s)
	return string(out), true
}

@(private, require_results)
async_read_rpc_error_clone :: proc(src: rpc.Rpc_Error, allocator: runtime.Allocator) -> (rpc.Rpc_Error, bool) {
	message, mok := async_read_clone_string(src.message, allocator)
	if !mok {
		return {}, false
	}
	data, dok := async_read_clone_string(src.data, allocator)
	if !dok {
		if len(message) > 0 {
			delete(message, allocator)
		}
		return {}, false
	}
	return rpc.Rpc_Error{code = src.code, message = message, data = data}, true
}

// async_read_error_clone copies a borrowed rpc error (for example
// Adapter_Event.err) into an owned client Error, decoding revert data when
// present. The input is not modified or freed; release the result with
// error_destroy.
@(require_results)
async_read_error_clone :: proc(err: rpc.Error, allocator := context.allocator) -> Error {
	if err == nil {
		return nil
	}
	switch v in err {
	case rpc.Rpc_Error:
		if revert, handled := async_read_revert_error(v.data, allocator); handled {
			return revert
		}
		cloned, cok := async_read_rpc_error_clone(v, allocator)
		if !cok {
			return Error(Client_Error.Alloc_Failed)
		}
		return Error(cloned)
	case rpc.Transport_Error:
		return Error(v)
	case rpc.Decode_Error:
		return Error(v)
	}
	return Error(Client_Error.Internal)
}
