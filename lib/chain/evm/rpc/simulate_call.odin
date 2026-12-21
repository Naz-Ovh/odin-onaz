package evm_rpc

import "base:runtime"
import "core:strings"

// SIMULATE_CALL_METHOD is the only JSON-RPC method built by this opt-in
// simulation wrapper.
SIMULATE_CALL_METHOD :: "eth_call"

@(private, require_results)
simulate_call_map_error :: proc(err: Simulation_Error) -> Error {
	switch err {
	case .None:
		return nil
	case .Invalid_Fee_Fields, .Invalid_Block:
		return Decode_Error.Invalid_Quantity
	case .Invalid_Builder, .State_And_State_Diff, .Duplicate_Account, .Duplicate_Slot:
		return Decode_Error.Wrong_Type
	case .Overflow:
		return Decode_Error.Overflow
	case .Allocation_Failed:
		return Decode_Error.Allocation_Failed
	}
	return Decode_Error.Wrong_Type
}

// simulate_call_prefix_len formats only the request prefix into fixed stack
// storage so the exact request allocation does not duplicate method/id
// formatting logic.
@(private, require_results)
simulate_call_prefix_len :: proc(id: u64) -> int {
	scratch_bytes: [256]u8
	scratch := strings.builder_from_bytes(scratch_bytes[:])
	request_begin(&scratch, id, SIMULATE_CALL_METHOD)
	return len(scratch.buf)
}

// simulate_call_build_request validates params once, measures their exact
// width once, allocates the full request once, and writes the prefix, checked
// params and closing bytes into that fixed exact buffer without resizing,
// cloning or a second validation/measurement pass.
@(private, require_results)
simulate_call_build_request :: proc(
	id: u64,
	params: Eth_Call_Params,
	allocator: runtime.Allocator,
) -> ([]u8, Error) {
	prefix_len := simulate_call_prefix_len(id)
	needed, serr := simulation_params_measure(params, allocator, false)
	if serr != .None {
		return nil, simulate_call_map_error(serr)
	}
	if prefix_len < 0 || needed < 0 ||
		prefix_len > max(int) - 2 || needed > max(int) - prefix_len - 2 {
		return nil, Decode_Error.Overflow
	}
	total := prefix_len + needed + 2
	out, aerr := make([]u8, total, allocator)
	if aerr != nil {
		return nil, Decode_Error.Allocation_Failed
	}
	b := strings.builder_from_bytes(out)
	request_begin(&b, id, SIMULATE_CALL_METHOD)
	if len(b.buf) != prefix_len {
		delete(out, allocator)
		return nil, Decode_Error.Allocation_Failed
	}
	if !simulation_params_write_checked(&b, params, needed, false) ||
		len(b.buf) != prefix_len + needed {
		delete(out, allocator)
		return nil, Decode_Error.Allocation_Failed
	}
	request_end(&b)
	if len(b.buf) != total {
		delete(out, allocator)
		return nil, Decode_Error.Allocation_Failed
	}
	return out, nil
}

@(private, require_results)
simulate_call_simple_json_string_body :: proc(body: string) -> bool {
	for i in 0 ..< len(body) {
		c := body[i]
		if c == '\\' || c == '"' || c < 0x20 {
			return false
		}
	}
	return true
}

// simulate_call_decode_result decodes the raw JSON result span. The common
// unescaped "0x..." string is decoded straight into owned return bytes without
// an intermediate JSON string copy; escaped or non-string results fall back to
// the package's strict decoder so wire/error semantics stay identical.
@(private, require_results)
simulate_call_decode_result :: proc(raw: string, allocator: runtime.Allocator) -> ([]u8, Error) {
	if len(raw) >= 2 && raw[0] == '"' && raw[len(raw) - 1] == '"' {
		body := raw[1:len(raw) - 1]
		if simulate_call_simple_json_string_body(body) {
			return parse_data_bytes(body, allocator)
		}
	}
	return decode_result_bytes(raw, allocator)
}

// simulate_call performs one synchronous eth_call with optional state and
// block overrides on a native Client and returns the caller-owned return bytes.
// Params are validated and the exact request allocation is built before
// next_id advances; a validation or request-allocation failure leaves
// Client.next_id unchanged. RPC errors retain their owned Rpc_Error.data;
// release them with error_destroy. Delete returned bytes with allocator.
@(require_results)
simulate_call :: proc(
	c: ^Client,
	params: Eth_Call_Params,
	allocator := context.allocator,
) -> ([]u8, Error) {
	if c == nil {
		return nil, Transport_Error.Not_Configured
	}
	old_next := c.next_id
	id := client_next_id(c)
	request, berr := simulate_call_build_request(id, params, allocator)
	if berr != nil {
		c.next_id = old_next
		return nil, berr
	}
	raw, err := client_perform_single(c, id, string(request), allocator)
	delete(request, allocator)
	if err != nil {
		return nil, err
	}
	defer delete(raw, allocator)
	return simulate_call_decode_result(raw, allocator)
}

// simulate_call_begin builds one owned eth_call request for Async_Session with
// the candidate id embedded in the request. The slot and id are committed only
// after request construction succeeds, so validation/OOM failures leave the
// session unchanged and leak no pending slot. The caller sends request bytes
// and deletes them with allocator; complete with simulate_call_complete.
@(require_results)
simulate_call_begin :: proc(
	s: ^Async_Session,
	params: Eth_Call_Params,
	allocator := context.allocator,
) -> (u64, []u8, Error) {
	if s == nil {
		return 0, nil, Transport_Error.Not_Configured
	}
	full := len(s.pending) > 0 && s.count >= len(s.pending)
	candidate := async_session_candidate(s)
	overflow := candidate > ASYNC_SESSION_MAX_ID
	if full || overflow {
		if err := eth_call_params_validate(params, allocator); err != .None {
			return 0, nil, simulate_call_map_error(err)
		}
		if full {
			return 0, nil, Transport_Error.Subscription_Queue_Full
		}
		return 0, nil, Decode_Error.Overflow
	}

	out, berr := simulate_call_build_request(candidate, params, allocator)
	if berr != nil {
		return 0, nil, berr
	}
	if err := async_session_ensure_storage(s, allocator); err != nil {
		delete(out, allocator)
		return 0, nil, err
	}
	if s.count >= len(s.pending) {
		delete(out, allocator)
		return 0, nil, Transport_Error.Subscription_Queue_Full
	}
	id, rerr := async_session_register(s)
	if rerr != nil {
		delete(out, allocator)
		return 0, nil, rerr
	}
	return id, out, nil
}

// simulate_call_complete consumes one pending id via async_complete, preserving
// its envelope/id checks, response cap, terminal slot removal and owned
// Rpc_Error data, then decodes the raw eth_call result into caller-owned return
// bytes. The response is borrowed; returned bytes are independent and deleted
// with allocator. RPC errors are released with error_destroy.
@(require_results)
simulate_call_complete :: proc(
	s: ^Async_Session,
	id: u64,
	response: string,
	allocator := context.allocator,
) -> ([]u8, Error) {
	raw, err := async_complete(s, id, response, allocator)
	if err != nil {
		return nil, err
	}
	defer delete(raw, allocator)
	return simulate_call_decode_result(raw, allocator)
}
