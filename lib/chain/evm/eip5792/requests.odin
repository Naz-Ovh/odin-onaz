package eip5792

import "base:runtime"
import jsonrpc "onaz:net/jsonrpc"
import njson "onaz:encoding/njson"
import rpc "onaz:chain/evm/rpc"
import types "onaz:chain/evm/types"

// Strict incoming EIP-5792 wallet request decoders. Decoded strings and byte
// slices are allocator-owned and released by their destroy procs. Unknown
// keys in the fixed request schemas are rejected; capability objects are open
// maps and their non-optional metadata is preserved as raw object JSON.

// Get_Capabilities_Params is a decoded wallet_getCapabilities params call.
Get_Capabilities_Params :: struct {
	address:   types.Address,
	chain_ids: []u64,
}

// Calls_Status_Params is a decoded wallet_getCallsStatus or
// wallet_showCallsStatus params call.
Calls_Status_Params :: struct {
	id: string,
}

@(private, require_results)
req_read_string :: proc(c: ^njson.Cursor, scratch: ^[dynamic]u8) -> (string, Error) {
	kind, kerr := njson.cursor_peek_kind(c)
	if kerr.code != .None { return "", calls_njson_error(kerr) }
	if kind != .String { return "", .Wrong_Type }
	s, _, serr := njson.cursor_read_string(c, scratch)
	if serr.code != .None { return "", calls_njson_error(serr) }
	return s, .None
}

@(private, require_results)
req_read_bool :: proc(c: ^njson.Cursor) -> (bool, Error) {
	kind, kerr := njson.cursor_peek_kind(c)
	if kerr.code != .None { return false, calls_njson_error(kerr) }
	if kind != .Bool { return false, .Wrong_Type }
	v, berr := njson.cursor_read_bool(c)
	if berr.code != .None { return false, calls_njson_error(berr) }
	return v, .None
}

@(private, require_results)
req_parse_quantity_u64 :: proc(c: ^njson.Cursor, scratch: ^[dynamic]u8) -> (u64, Error) {
	s, serr := req_read_string(c, scratch)
	if serr != .None { return 0, serr }
	if len(s) < 3 || s[0] != '0' || s[1] != 'x' { return 0, .Invalid_Quantity }
	if len(s) > 3 && s[2] == '0' { return 0, .Invalid_Quantity }
	v, qerr := rpc.parse_quantity_u64(s)
	if qerr != nil { return 0, calls_map_rpc_error(qerr) }
	return v, .None
}

@(private, require_results)
req_parse_quantity_u256 :: proc(
	c: ^njson.Cursor, scratch: ^[dynamic]u8,
) -> (types.U256, Error) {
	s, serr := req_read_string(c, scratch)
	if serr != .None { return {}, serr }
	if len(s) < 3 || s[0] != '0' || s[1] != 'x' { return {}, .Invalid_Quantity }
	if len(s) > 3 && s[2] == '0' { return {}, .Invalid_Quantity }
	v, qerr := rpc.parse_quantity_u256(s)
	if qerr != nil { return {}, calls_map_rpc_error(qerr) }
	return v, .None
}

@(private, require_results)
req_parse_address :: proc(c: ^njson.Cursor, scratch: ^[dynamic]u8) -> (types.Address, Error) {
	s, serr := req_read_string(c, scratch)
	if serr != .None { return {}, serr }
	addr, aerr := rpc.parse_data_address(s)
	if aerr != nil { return {}, calls_map_rpc_error(aerr) }
	return addr, .None
}

@(private)
req_dyn_put_byte :: proc(buf: ^[dynamic]u8, b: u8) -> bool {
	if _, err := append(buf, b); err != nil { return false }
	return true
}

@(private)
req_dyn_put_bytes :: proc(buf: ^[dynamic]u8, data: []u8) -> bool {
	if len(data) == 0 { return true }
	if _, err := append(buf, ..data); err != nil { return false }
	return true
}

@(private)
req_dyn_put_quoted :: proc(buf: ^[dynamic]u8, s: string) -> bool {
	start := len(buf)
	n := len(s)
	if n < 0 || start > max(int) - n - 2 { return false }
	if aerr := non_zero_resize(buf, start + n + 2); aerr != .None { return false }
	buf[start] = '"'
	written, ok := jsonrpc.json_string_escape(
		buf[start + 1:start + n + 1], s, .Unicode_Controls,
	)
	if !ok {
		escaped, nok := jsonrpc.json_string_escaped_len(s, .Unicode_Controls)
		if !nok || escaped > max(int) - start - 2 { return false }
		if aerr := non_zero_resize(buf, start + escaped + 2); aerr != .None { return false }
		buf[start] = '"'
		written, ok = jsonrpc.json_string_escape(
			buf[start + 1:start + escaped + 1], s, .Unicode_Controls,
		)
		if !ok || written != escaped { return false }
	}
	buf[start + 1 + written] = '"'
	return true
}

@(private)
req_capability_destroy :: proc(cap: ^Capability, allocator: runtime.Allocator) {
	if cap == nil { return }
	if len(cap.name) > 0 { delete(cap.name, allocator) }
	if payload, has := cap.payload_json.?; has && len(payload) > 0 {
		delete(payload, allocator)
	}
	cap^ = {}
}

@(private)
req_call_destroy :: proc(call: ^Call, allocator: runtime.Allocator) {
	if call == nil { return }
	if data, has := call.data.?; has && len(data) > 0 { delete(data, allocator) }
	for i in 0 ..< len(call.capabilities) {
		req_capability_destroy(&call.capabilities[i], allocator)
	}
	if len(call.capabilities) > 0 { delete(call.capabilities, allocator) }
	call^ = {}
}

@(private)
req_calls_clear :: proc(calls: []Call, allocator: runtime.Allocator) {
	for i in 0 ..< len(calls) {
		req_call_destroy(&calls[i], allocator)
	}
}

// send_calls_params_destroy releases every owned string and byte slice in a
// decoded Send_Calls_Params and zeroes it. Safe on nil and repeated calls.
send_calls_params_destroy :: proc(params: ^Send_Calls_Params, allocator := context.allocator) {
	if params == nil { return }
	if id, has := params.id.?; has && len(id) > 0 { delete(id, allocator) }
	req_calls_clear(params.calls, allocator)
	if len(params.calls) > 0 { delete(params.calls, allocator) }
	for i in 0 ..< len(params.capabilities) {
		req_capability_destroy(&params.capabilities[i], allocator)
	}
	if len(params.capabilities) > 0 { delete(params.capabilities, allocator) }
	params^ = {}
}

// get_capabilities_params_destroy releases decoded chain ids and zeroes it.
get_capabilities_params_destroy :: proc(
	params: ^Get_Capabilities_Params,
	allocator := context.allocator,
) {
	if params == nil { return }
	if len(params.chain_ids) > 0 { delete(params.chain_ids, allocator) }
	params^ = {}
}

// calls_status_params_destroy releases the decoded batch id and zeroes it.
calls_status_params_destroy :: proc(
	params: ^Calls_Status_Params,
	allocator := context.allocator,
) {
	if params == nil { return }
	if len(params.id) > 0 { delete(params.id, allocator) }
	params^ = {}
}

@(private, require_results)
req_parse_capability :: proc(
	c: ^njson.Cursor,
	allocator: runtime.Allocator,
) -> (Capability, Error) {
	kind, kerr := njson.cursor_peek_kind(c)
	if kerr.code != .None { return {}, calls_njson_error(kerr) }
	if kind != .Object { return {}, .Wrong_Type }
	if err := njson.cursor_enter_object(c); err.code != .None {
		return {}, calls_njson_error(err)
	}
	scratch := [dynamic]u8{}
	scratch.allocator = allocator
	defer delete(scratch)
	payload := [dynamic]u8{}
	payload.allocator = allocator
	defer delete(payload)
	has_payload := false
	out: Capability
	first := true
	for {
		key, has_more, ferr := njson.cursor_next_field(c, &first, &scratch)
		if ferr.code != .None { return {}, calls_njson_error(ferr) }
		if !has_more { break }
		if key == "optional" {
			v, berr := req_read_bool(c)
			if berr != .None { return {}, berr }
			out.optional = v
			continue
		}
		if !has_payload {
			has_payload = true
			if !req_dyn_put_byte(&payload, '{') { return {}, .Alloc_Failed }
		} else if !req_dyn_put_byte(&payload, ',') {
			return {}, .Alloc_Failed
		}
		if !req_dyn_put_quoted(&payload, key) || !req_dyn_put_byte(&payload, ':') {
			return {}, .Alloc_Failed
		}
		raw, rerr := njson.cursor_read_raw(c)
		if rerr.code != .None { return {}, calls_njson_error(rerr) }
		if !req_dyn_put_bytes(&payload, raw) { return {}, .Alloc_Failed }
		if len(payload) > SEND_CALLS_MAX_CAPABILITY_PAYLOAD_BYTES { return {}, .Invalid_Size }
	}
	if !has_payload { return out, .None }
	if !req_dyn_put_byte(&payload, '}') { return {}, .Alloc_Failed }
	if len(payload) > SEND_CALLS_MAX_CAPABILITY_PAYLOAD_BYTES { return {}, .Invalid_Size }
	owned, aerr := make([]u8, len(payload), allocator)
	if aerr != nil { return {}, .Alloc_Failed }
	copy(owned, payload[:])
	out.payload_json = string(owned)
	return out, .None
}

@(private, require_results)
req_parse_capabilities :: proc(
	c: ^njson.Cursor,
	allocator: runtime.Allocator,
) -> ([]Capability, Error) {
	kind, kerr := njson.cursor_peek_kind(c)
	if kerr.code != .None { return nil, calls_njson_error(kerr) }
	if kind != .Object { return nil, .Wrong_Type }
	if err := njson.cursor_enter_object(c); err.code != .None {
		return nil, calls_njson_error(err)
	}
	scratch := [dynamic]u8{}
	scratch.allocator = allocator
	defer delete(scratch)
	items := [dynamic]Capability{}
	items.allocator = allocator
	keep := false
	defer {
		if !keep {
			for i in 0 ..< len(items) {
				req_capability_destroy(&items[i], allocator)
			}
		}
		delete(items)
	}
	first := true
	count := 0
	for {
		key, has_more, ferr := njson.cursor_next_field(c, &first, &scratch)
		if ferr.code != .None { return nil, calls_njson_error(ferr) }
		if !has_more { break }
		if count >= SEND_CALLS_MAX_CAPABILITIES { return nil, .Invalid_Request }
		if len(key) == 0 || len(key) > SEND_CALLS_MAX_ID_BYTES { return nil, .Invalid_Request }
		for existing in items {
			if existing.name == key { return nil, .Duplicate_Field }
		}
		cap, cerr := req_parse_capability(c, allocator)
		if cerr != .None { return nil, cerr }
		name, nerr := wallet_clone_string(key, allocator)
		if nerr != .None {
			req_capability_destroy(&cap, allocator)
			return nil, nerr
		}
		cap.name = name
		if _, aerr := append(&items, cap); aerr != nil {
			req_capability_destroy(&cap, allocator)
			return nil, .Alloc_Failed
		}
		count += 1
	}
	if len(items) == 0 {
		keep = true
		return nil, .None
	}
	out, oerr := make([]Capability, len(items), allocator)
	if oerr != nil { return nil, .Alloc_Failed }
	copy(out, items[:])
	keep = true
	return out, .None
}

@(private, require_results)
req_parse_call :: proc(c: ^njson.Cursor, allocator: runtime.Allocator) -> (Call, Error) {
	kind, kerr := njson.cursor_peek_kind(c)
	if kerr.code != .None { return {}, calls_njson_error(kerr) }
	if kind != .Object { return {}, .Wrong_Type }
	if err := njson.cursor_enter_object(c); err.code != .None {
		return {}, calls_njson_error(err)
	}
	scratch := [dynamic]u8{}
	scratch.allocator = allocator
	defer delete(scratch)
	out: Call
	keep := false
	defer if !keep { req_call_destroy(&out, allocator) }
	first := true
	for {
		key, has_more, ferr := njson.cursor_next_field(c, &first, &scratch)
		if ferr.code != .None { return {}, calls_njson_error(ferr) }
		if !has_more { break }
		switch key {
		case "to":
			addr, aerr := req_parse_address(c, &scratch)
			if aerr != .None { return {}, aerr }
			out.to = addr
		case "data":
			s, serr := req_read_string(c, &scratch)
			if serr != .None { return {}, serr }
			data, derr := rpc.parse_data_bytes(s, allocator)
			if derr != nil { return {}, calls_map_rpc_error(derr) }
			out.data = data
		case "value":
			v, verr := req_parse_quantity_u256(c, &scratch)
			if verr != .None { return {}, verr }
			out.value = v
		case "capabilities":
			caps, cap_err := req_parse_capabilities(c, allocator)
			if cap_err != .None { return {}, cap_err }
			out.capabilities = caps
		case:
			return {}, .Invalid_Request
		}
	}
	keep = true
	return out, .None
}

@(private, require_results)
req_parse_call_array :: proc(
	c: ^njson.Cursor, allocator: runtime.Allocator,
) -> ([]Call, Error) {
	kind, kerr := njson.cursor_peek_kind(c)
	if kerr.code != .None { return nil, calls_njson_error(kerr) }
	if kind != .Array { return nil, .Wrong_Type }
	if err := njson.cursor_enter_array(c); err.code != .None {
		return nil, calls_njson_error(err)
	}
	items: [SEND_CALLS_MAX_CALLS]Call
	first := true
	count := 0
	for {
		has_more, eerr := njson.cursor_next_elem(c, &first)
		if eerr.code != .None {
			req_calls_clear(items[:count], allocator)
			return nil, calls_njson_error(eerr)
		}
		if !has_more { break }
		if count >= SEND_CALLS_MAX_CALLS {
			req_calls_clear(items[:count], allocator)
			return nil, .Bundle_Too_Large
		}
		call, cerr := req_parse_call(c, allocator)
		if cerr != .None {
			req_calls_clear(items[:count], allocator)
			return nil, cerr
		}
		items[count] = call
		count += 1
	}
	if count == 0 { return nil, .None }
	out, oerr := make([]Call, count, allocator)
	if oerr != nil {
		req_calls_clear(items[:count], allocator)
		return nil, .Alloc_Failed
	}
	copy(out, items[:count])
	return out, .None
}

@(private, require_results)
req_parse_send_calls_object :: proc(
	c: ^njson.Cursor,
	allocator: runtime.Allocator,
) -> (Send_Calls_Params, Error) {
	kind, kerr := njson.cursor_peek_kind(c)
	if kerr.code != .None { return {}, calls_njson_error(kerr) }
	if kind != .Object { return {}, .Wrong_Type }
	if err := njson.cursor_enter_object(c); err.code != .None {
		return {}, calls_njson_error(err)
	}
	scratch := [dynamic]u8{}
	scratch.allocator = allocator
	defer delete(scratch)
	out: Send_Calls_Params
	keep := false
	defer if !keep { send_calls_params_destroy(&out, allocator) }
	seen := u8(0)
	first := true
	for {
		key, has_more, ferr := njson.cursor_next_field(c, &first, &scratch)
		if ferr.code != .None { return {}, calls_njson_error(ferr) }
		if !has_more { break }
		switch key {
		case "version":
			s, serr := req_read_string(c, &scratch)
			if serr != .None { return {}, serr }
			if s != EIP5792_VERSION { return {}, .Unsupported_Version }
			seen |= 1
		case "id":
			s, serr := req_read_string(c, &scratch)
			if serr != .None { return {}, serr }
			if len(s) == 0 || len(s) > SEND_CALLS_MAX_ID_BYTES { return {}, .Invalid_Id }
			owned, oerr := wallet_clone_string(s, allocator)
			if oerr != .None { return {}, oerr }
			out.id = owned
			seen |= 2
		case "from":
			addr, aerr := req_parse_address(c, &scratch)
			if aerr != .None { return {}, aerr }
			out.from = addr
			seen |= 4
		case "chainId":
			v, verr := req_parse_quantity_u64(c, &scratch)
			if verr != .None { return {}, verr }
			out.chain_id = v
			seen |= 8
		case "atomicRequired":
			v, berr := req_read_bool(c)
			if berr != .None { return {}, berr }
			out.atomic_required = v
			seen |= 16
		case "calls":
			calls, cerr := req_parse_call_array(c, allocator)
			if cerr != .None { return {}, cerr }
			out.calls = calls
			seen |= 32
		case "capabilities":
			caps, cap_err := req_parse_capabilities(c, allocator)
			if cap_err != .None { return {}, cap_err }
			out.capabilities = caps
			seen |= 64
		case:
			return {}, .Invalid_Request
		}
	}
	if seen & 32 == 0 { return {}, .Missing_Field }
	required := u8(1 | 8 | 16 | 32)
	if seen & required != required { return {}, .Missing_Field }
	keep = true
	return out, .None
}

// decode_send_calls_params strictly decodes wallet_sendCalls params
// `[{version,id?,from?,chainId,atomicRequired,calls,capabilities?}]`.
@(require_results)
decode_send_calls_params :: proc(
	params_json: string,
	allocator := context.allocator,
) -> (Send_Calls_Params, Error) {
	if len(params_json) == 0 { return {}, .Invalid_Json }
	if len(params_json) > SEND_CALLS_MAX_REQUEST_BYTES { return {}, .Bundle_Too_Large }
	if err := calls_validate_json_strict(
		params_json, SEND_CALLS_MAX_JSON_DEPTH, allocator,
	); err != .None {
		return {}, err
	}
	c := njson.cursor_init_string(params_json, u32(SEND_CALLS_MAX_JSON_DEPTH))
	kind, kerr := njson.cursor_peek_kind(&c)
	if kerr.code != .None { return {}, calls_njson_error(kerr) }
	if kind != .Array { return {}, .Wrong_Type }
	if err := njson.cursor_enter_array(&c); err.code != .None {
		return {}, calls_njson_error(err)
	}
	first := true
	has_more, eerr := njson.cursor_next_elem(&c, &first)
	if eerr.code != .None { return {}, calls_njson_error(eerr) }
	if !has_more { return {}, .Missing_Field }
	params, perr := req_parse_send_calls_object(&c, allocator)
	if perr != .None { return {}, perr }
	keep := false
	defer if !keep { send_calls_params_destroy(&params, allocator) }
	has_more2, eerr2 := njson.cursor_next_elem(&c, &first)
	if eerr2.code != .None { return {}, calls_njson_error(eerr2) }
	if has_more2 { return {}, .Invalid_Request }
	if terr := njson.cursor_finish_trailing(&c); terr.code != .None {
		return {}, calls_njson_error(terr)
	}
	keep = true
	return params, .None
}

// decode_get_capabilities_params strictly decodes wallet_getCapabilities
// params `[address]` or `[address, [chainId...]]`.
@(require_results)
decode_get_capabilities_params :: proc(
	params_json: string,
	allocator := context.allocator,
) -> (Get_Capabilities_Params, Error) {
	if len(params_json) == 0 { return {}, .Invalid_Json }
	if len(params_json) > SEND_CALLS_MAX_REQUEST_BYTES { return {}, .Invalid_Size }
	if err := calls_validate_json_strict(
		params_json, SEND_CALLS_MAX_JSON_DEPTH, allocator,
	); err != .None {
		return {}, err
	}
	c := njson.cursor_init_string(params_json, u32(SEND_CALLS_MAX_JSON_DEPTH))
	kind, kerr := njson.cursor_peek_kind(&c)
	if kerr.code != .None { return {}, calls_njson_error(kerr) }
	if kind != .Array { return {}, .Wrong_Type }
	if err := njson.cursor_enter_array(&c); err.code != .None {
		return {}, calls_njson_error(err)
	}
	scratch := [dynamic]u8{}
	scratch.allocator = allocator
	defer delete(scratch)
	out: Get_Capabilities_Params
	keep := false
	defer if !keep { get_capabilities_params_destroy(&out, allocator) }
	first := true
	has_more, eerr := njson.cursor_next_elem(&c, &first)
	if eerr.code != .None { return {}, calls_njson_error(eerr) }
	if !has_more { return {}, .Missing_Field }
	addr, aerr := req_parse_address(&c, &scratch)
	if aerr != .None { return {}, aerr }
	if types.address_is_zero(addr) { return {}, .Invalid_Address }
	out.address = addr
	has_more2, eerr2 := njson.cursor_next_elem(&c, &first)
	if eerr2.code != .None { return {}, calls_njson_error(eerr2) }
	if has_more2 {
		k2, pkerr := njson.cursor_peek_kind(&c)
		if pkerr.code != .None { return {}, calls_njson_error(pkerr) }
		if k2 != .Array { return {}, .Wrong_Type }
		if ierr := njson.cursor_enter_array(&c); ierr.code != .None {
			return {}, calls_njson_error(ierr)
		}
		ids: [WALLET_HANDLER_MAX_CHAINS]u64
		count := 0
		inner_first := true
		for {
			more, ierr := njson.cursor_next_elem(&c, &inner_first)
			if ierr.code != .None { return {}, calls_njson_error(ierr) }
			if !more { break }
			if count >= WALLET_HANDLER_MAX_CHAINS { return {}, .Invalid_Size }
			cid, cerr := req_parse_quantity_u64(&c, &scratch)
			if cerr != .None { return {}, cerr }
			if cid == 0 { return {}, .Invalid_Request }
			for j in 0 ..< count {
				if ids[j] == cid { return {}, .Invalid_Request }
			}
			ids[count] = cid
			count += 1
		}
		if count == 0 { return {}, .Invalid_Request }
		owned, oerr := make([]u64, count, allocator)
		if oerr != nil { return {}, .Alloc_Failed }
		copy(owned, ids[:count])
		out.chain_ids = owned
		has_more3, eerr3 := njson.cursor_next_elem(&c, &first)
		if eerr3.code != .None { return {}, calls_njson_error(eerr3) }
		if has_more3 { return {}, .Invalid_Request }
	}
	if terr := njson.cursor_finish_trailing(&c); terr.code != .None {
		return {}, calls_njson_error(terr)
	}
	keep = true
	return out, .None
}

// decode_calls_status_params strictly decodes wallet_getCallsStatus and
// wallet_showCallsStatus params `["<id>"]`.
@(require_results)
decode_calls_status_params :: proc(
	params_json: string,
	allocator := context.allocator,
) -> (Calls_Status_Params, Error) {
	if len(params_json) == 0 { return {}, .Invalid_Json }
	if len(params_json) > CALLS_STATUS_MAX_RESULT_BYTES { return {}, .Invalid_Size }
	if err := calls_validate_json_strict(
		params_json, CALLS_STATUS_MAX_JSON_DEPTH, allocator,
	); err != .None {
		return {}, err
	}
	c := njson.cursor_init_string(params_json, u32(CALLS_STATUS_MAX_JSON_DEPTH))
	kind, kerr := njson.cursor_peek_kind(&c)
	if kerr.code != .None { return {}, calls_njson_error(kerr) }
	if kind != .Array { return {}, .Wrong_Type }
	if err := njson.cursor_enter_array(&c); err.code != .None {
		return {}, calls_njson_error(err)
	}
	scratch := [dynamic]u8{}
	scratch.allocator = allocator
	defer delete(scratch)
	first := true
	has_more, eerr := njson.cursor_next_elem(&c, &first)
	if eerr.code != .None { return {}, calls_njson_error(eerr) }
	if !has_more { return {}, .Missing_Field }
	id, serr := req_read_string(&c, &scratch)
	if serr != .None { return {}, serr }
	if len(id) == 0 || len(id) > CALLS_STATUS_MAX_ID_BYTES { return {}, .Invalid_Id }
	owned, oerr := wallet_clone_string(id, allocator)
	if oerr != .None { return {}, oerr }
	out := Calls_Status_Params{id = owned}
	keep := false
	defer if !keep { calls_status_params_destroy(&out, allocator) }
	has_more2, eerr2 := njson.cursor_next_elem(&c, &first)
	if eerr2.code != .None { return {}, calls_njson_error(eerr2) }
	if has_more2 { return {}, .Invalid_Request }
	if terr := njson.cursor_finish_trailing(&c); terr.code != .None {
		return {}, calls_njson_error(terr)
	}
	keep = true
	return out, .None
}
