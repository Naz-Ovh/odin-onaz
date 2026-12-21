package client

import "base:runtime"
import abi "onaz:chain/evm/abi"
import rpc "onaz:chain/evm/rpc"
import types "onaz:chain/evm/types"

// Opt-in interpretation of a direct JSON-RPC error's data field as revert
// bytes. The original rpc.Error is borrowed and never modified, consumed, or
// freed. Callers still own it and destroy it separately with rpc.error_destroy.
// Caller-provided scratch holds the decoded hex bytes; no allocation is used
// for hex decoding, and scratch overlapping err.data or err.message is rejected
// before any write. Standard Error/Panic payloads borrow scratch. Custom error
// definitions borrow index; custom argument values are owned by the result and
// released with simulation_revert_destroy using the same allocator.
//
// Interpreting raw bytes alone cannot establish that execution reverted:
// arbitrary error data may contain revert-shaped ABI bytes. The automatic
// entry point therefore requires RPC code 3 or code -32000 with the exact
// message "execution reverted". The explicit raw entry points ignore error
// metadata and must only be used when the caller has independently established
// that the provider encodes revert data there.

Simulation_Revert_Status :: enum u8 {
	Not_Rpc_Error,
	Missing_Data,
	Unsupported_Data,
	Scratch_Too_Small,
	Scratch_Aliasing,
	Empty,
	Short,
	Non_Revert,
	Ambiguous_Selector,
	Invalid_Index,
	Malformed,
	Alloc_Failed,
	Standard_Error,
	Standard_Panic,
	Custom_Error,
}

Simulation_Revert :: struct {
	selector:     [4]u8,
	has_selector: bool,
	error:        abi.Error,
	message:      string,
	panic_code:   types.U256,
	custom:       abi.Custom_Error_View,
}

@(private, require_results)
simulation_revert_ranges_overlap :: proc(
	a: rawptr,
	a_len: int,
	b: rawptr,
	b_len: int,
) -> bool {
	if a == nil || b == nil || a_len <= 0 || b_len <= 0 {
		return false
	}
	ap := uintptr(a)
	bp := uintptr(b)
	al := uintptr(a_len)
	bl := uintptr(b_len)
	if ap <= bp {
		return bp - ap < al
	}
	return ap - bp < bl
}

@(private, require_results)
simulation_revert_is_reverted_rpc :: proc(err: rpc.Rpc_Error) -> bool {
	return err.code == 3 || (err.code == -32000 && err.message == "execution reverted")
}

// simulation_revert_interpret is the automatic opt-in entry point. It requires
// a direct rpc.Rpc_Error whose code/message establishes an execution revert
// (code 3, or code -32000 with exact message "execution reverted"). Unrelated
// errors return Non_Revert without decoding their data, even when it contains
// valid ABI. Other error variants return Not_Rpc_Error unchanged.
@(require_results)
simulation_revert_interpret :: proc(
	err: rpc.Error,
	index: ^abi.Error_Selector_Index,
	scratch: []u8,
	allocator := context.allocator,
) -> (Simulation_Revert, Simulation_Revert_Status) {
	rpc_err, ok := err.(rpc.Rpc_Error)
	if !ok {
		return Simulation_Revert{}, .Not_Rpc_Error
	}
	if !simulation_revert_is_reverted_rpc(rpc_err) {
		return Simulation_Revert{}, .Non_Revert
	}
	return simulation_revert_interpret_rpc_error(rpc_err, index, scratch, allocator)
}

// simulation_revert_interpret_raw is the explicit raw union entry point for
// providers independently confirmed by the caller. It does not inspect error
// code or message.
@(require_results)
simulation_revert_interpret_raw :: proc(
	err: rpc.Error,
	index: ^abi.Error_Selector_Index,
	scratch: []u8,
	allocator := context.allocator,
) -> (Simulation_Revert, Simulation_Revert_Status) {
	rpc_err, ok := err.(rpc.Rpc_Error)
	if !ok {
		return Simulation_Revert{}, .Not_Rpc_Error
	}
	return simulation_revert_interpret_rpc_error(rpc_err, index, scratch, allocator)
}

// simulation_revert_interpret_rpc_error is the explicit raw Rpc_Error entry
// point. It ignores code/message; callers must have independently confirmed
// the provider's revert encoding. Scratch aliasing err.data or err.message is
// rejected before decoding writes. err remains borrowed and owned by caller.
@(require_results)
simulation_revert_interpret_rpc_error :: proc(
	err: rpc.Rpc_Error,
	index: ^abi.Error_Selector_Index,
	scratch: []u8,
	allocator := context.allocator,
) -> (Simulation_Revert, Simulation_Revert_Status) {
	scratch_ptr := rawptr(raw_data(scratch))
	if simulation_revert_ranges_overlap(
		scratch_ptr, len(scratch), rawptr(raw_data(err.data)), len(err.data),
	) || simulation_revert_ranges_overlap(
		scratch_ptr, len(scratch), rawptr(raw_data(err.message)), len(err.message),
	) {
		return Simulation_Revert{}, .Scratch_Aliasing
	}
	bytes, fail_status, ok := simulation_revert_decode_hex(err.data, scratch)
	if !ok {
		out := Simulation_Revert{}
		if fail_status == .Scratch_Too_Small {
			out.error = .Buffer_Too_Small
		}
		return out, fail_status
	}
	return simulation_revert_interpret_bytes(bytes, index, allocator)
}

@(private, require_results)
simulation_revert_decode_hex :: proc(
	data: string,
	scratch: []u8,
) -> (bytes: []u8, fail_status: Simulation_Revert_Status, ok: bool) {
	if len(data) == 0 {
		return nil, .Missing_Data, false
	}
	if len(data) < 2 || data[0] != '0' || (data[1] != 'x' && data[1] != 'X') {
		return nil, .Unsupported_Data, false
	}
	hexpart := data[2:]
	if len(hexpart) % 2 != 0 {
		return nil, .Unsupported_Data, false
	}
	for i in 0 ..< len(hexpart) {
		if _, nibble_ok := types.hex_nibble(hexpart[i]); !nibble_ok {
			return nil, .Unsupported_Data, false
		}
	}
	decoded_len := len(hexpart) / 2
	if decoded_len > len(scratch) {
		return nil, .Scratch_Too_Small, false
	}
	if decoded_len > 0 {
		if _, herr := types.hex_decode_buf(hexpart, scratch[:decoded_len]); herr != .None {
			return nil, .Unsupported_Data, false
		}
	}
	return scratch[:decoded_len], {}, true
}

@(private, require_results)
simulation_revert_interpret_bytes :: proc(
	bytes: []u8,
	index: ^abi.Error_Selector_Index,
	allocator: runtime.Allocator,
) -> (Simulation_Revert, Simulation_Revert_Status) {
	out := Simulation_Revert{}
	if len(bytes) >= 4 {
		out.has_selector = true
		out.selector = [4]u8{bytes[0], bytes[1], bytes[2], bytes[3]}
	}
	parsed := abi.revert_view_parse(bytes)
	switch parsed.kind {
	case .Empty:
		return out, .Empty
	case .Short:
		out.error = .Input_Too_Short
		return out, .Short
	case .Malformed:
		return out, .Malformed
	case .Error_String:
		message, msg_ok := abi.revert_view_error_message(parsed)
		if !msg_ok {
			return out, .Malformed
		}
		out.message = message
		return out, .Standard_Error
	case .Panic:
		code, code_ok := abi.revert_view_panic_code(parsed)
		if !code_ok {
			return out, .Malformed
		}
		out.panic_code = code
		return out, .Standard_Panic
	case .Custom:
	}

	view, custom_status := abi.custom_error_view_decode(index, bytes, allocator)
	switch custom_status {
	case .Ok:
		out.custom = view
		return out, .Custom_Error
	case .Unknown_Selector:
		return out, .Non_Revert
	case .Ambiguous_Selector:
		return out, .Ambiguous_Selector
	case .Invalid_Index:
		return out, .Invalid_Index
	case .Malformed:
		out.error = view.error
		return out, .Malformed
	case .Alloc_Failed:
		out.error = .Alloc_Failed
		return out, .Alloc_Failed
	case .Empty:
		return out, .Empty
	case .Short:
		out.error = .Input_Too_Short
		return out, .Short
	case .Standard_Error, .Standard_Panic:
		return out, .Malformed
	}
	return out, .Malformed
}

// simulation_revert_destroy releases owned custom argument values and zeroes
// the result. Borrowed scratch, index definitions, and the original Rpc_Error
// are never freed. Safe on nil/zero and idempotent after a previous destroy.
simulation_revert_destroy :: proc(
	revert: ^Simulation_Revert,
	allocator := context.allocator,
) {
	if revert == nil {
		return
	}
	abi.custom_error_view_destroy(&revert.custom, allocator)
	revert^ = {}
}
