package abi

import "core:encoding/endian"
import types "onaz:chain/evm/types"

// Borrowed immutable revert view: no heap and no ownership. raw aliases the
// caller's bytes and must stay alive and unchanged while the view or any
// borrowed accessor result is used. Error string payload bytes are untrusted:
// no UTF-8 validation is performed; validate/escape at the rendering boundary.

Revert_View_Kind :: enum u8 {
	Empty,
	Short,
	Malformed,
	Error_String,
	Panic,
	Custom,
}

// Revert_View is raw plus a validated kind and payload length. Treat fields as
// read-only parse output. Accessors check bounds and selector; only the parser
// validates offsets and padding. Never construct views from untrusted fields.
Revert_View :: struct {
	raw:           []u8,
	kind:          Revert_View_Kind,
	validated_len: int,
}

@(private, require_results)
revert_view_error_string :: proc(data: []u8) -> (length: int, ok: bool) {
	min_len := 4 + 2 * WORD_BYTES
	if len(data) < min_len {
		return 0, false
	}
	offset, oerr := word_to_u64(data, 4)
	if oerr != .None || offset != u64(WORD_BYTES) {
		return 0, false
	}
	n64, lerr := word_to_u64(data, 4 + WORD_BYTES)
	if lerr != .None {
		return 0, false
	}
	body_start := 4 + 2 * WORD_BYTES
	remaining := len(data) - body_start
	if n64 > u64(remaining) {
		return 0, false
	}
	// n64 <= remaining <= max(int), so n64 + 31 cannot overflow.
	padded := ((n64 + u64(WORD_BYTES) - 1) / u64(WORD_BYTES)) * u64(WORD_BYTES)
	if padded != u64(remaining) {
		return 0, false
	}
	n := int(n64)
	if !bytes_all_zero(data[body_start + n:body_start + int(padded)]) {
		return 0, false
	}
	return n, true
}

@(private)
REVERT_VIEW_ERROR_SELECTOR_BE :: u32(0x08c379a0)
@(private)
REVERT_VIEW_PANIC_SELECTOR_BE :: u32(0x4e487b71)

// revert_view_parse classifies and validates revert bytes without copying.
@(require_results)
revert_view_parse :: proc(data: []u8) -> Revert_View {
	view := Revert_View{raw = data}
	if len(data) == 0 {
		view.kind = .Empty
		return view
	}
	if len(data) < 4 {
		view.kind = .Short
		return view
	}
	sel := endian.unchecked_get_u32be(data)
	if sel == REVERT_VIEW_ERROR_SELECTOR_BE {
		n, ok := revert_view_error_string(data)
		if !ok {
			view.kind = .Malformed
			return view
		}
		view.kind = .Error_String
		view.validated_len = n
		return view
	}
	if sel == REVERT_VIEW_PANIC_SELECTOR_BE {
		if len(data) != 4 + WORD_BYTES {
			view.kind = .Malformed
			return view
		}
		view.kind = .Panic
		view.validated_len = WORD_BYTES
		return view
	}
	view.kind = .Custom
	view.validated_len = len(data) - 4
	return view
}

// revert_view_error_message returns the borrowed Error(string) payload bytes.
@(require_results)
revert_view_error_message :: #force_inline proc(view: Revert_View) -> (message: string, ok: bool) {
	start := 4 + 2 * WORD_BYTES
	if view.kind != .Error_String || len(view.raw) < start ||
		view.validated_len < 0 || view.validated_len > len(view.raw) - start {
		return "", false
	}
	if endian.unchecked_get_u32be(view.raw) != REVERT_VIEW_ERROR_SELECTOR_BE {
		return "", false
	}
	return string(view.raw[start:start + view.validated_len]), true
}

// revert_view_panic_code materializes the full Panic(uint256) code on access.
@(require_results)
revert_view_panic_code :: #force_inline proc(view: Revert_View) -> (code: types.U256, ok: bool) {
	if (view.kind != .Panic) | (view.validated_len != WORD_BYTES) | (len(view.raw) != 4 + WORD_BYTES) {
		return {}, false
	}
	if endian.unchecked_get_u32be(view.raw) != REVERT_VIEW_PANIC_SELECTOR_BE {
		return {}, false
	}
	word, err := read_word_bytes(view.raw, 4)
	if err != .None {
		return {}, false
	}
	return types.u256_from_be_bytes(word), true
}

@(private, require_results)
revert_view_custom_bounds :: #force_inline proc(view: Revert_View) -> bool {
	if (view.kind != .Custom) | (len(view.raw) < 4) | (view.validated_len != len(view.raw) - 4) {
		return false
	}
	sel := endian.unchecked_get_u32be(view.raw)
	return (sel != REVERT_VIEW_ERROR_SELECTOR_BE) & (sel != REVERT_VIEW_PANIC_SELECTOR_BE)
}

// revert_view_custom_selector returns the copied 4-byte unknown selector value.
@(require_results)
revert_view_custom_selector :: #force_inline proc(view: Revert_View) -> (selector: [4]u8, ok: bool) {
	if !revert_view_custom_bounds(view) {
		return {}, false
	}
	return [4]u8{view.raw[0], view.raw[1], view.raw[2], view.raw[3]}, true
}

// revert_view_custom_data returns the borrowed bytes after an unknown selector.
@(require_results)
revert_view_custom_data :: #force_inline proc(view: Revert_View) -> (data: []u8, ok: bool) {
	if !revert_view_custom_bounds(view) {
		return nil, false
	}
	return view.raw[4:], true
}
