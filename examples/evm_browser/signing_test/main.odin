#+build js
package main

import types "onaz:chain/evm/types"

foreign import signing_test_lib "evm_signing_test"

foreign signing_test_lib {
	signing_test_report :: proc "contextless" (
		case_id: i32,
		status: i32,
		value_ptr: rawptr,
		value_len: i32,
	) ---
}

ANVIL_KEY_HEX :: "ac0974bec39a17e36ba4a6b4d238ff944bacb478cbed5efcae784d7bf4f2ff80"
ANVIL_ADDR_HEX :: "0xf39Fd6e51aad88F6F4ce6aB8827279cffFb92266"
EIP155_KEY_HEX :: "4646464646464646464646464646464646464646464646464646464646464646"

report_bytes :: proc(case_id, status: i32, data: []u8) {
	ptr: rawptr
	if len(data) > 0 {
		ptr = rawptr(raw_data(data))
	}
	signing_test_report(case_id, status, ptr, i32(len(data)))
}

report_string :: proc(case_id, status: i32, text: string) {
	report_bytes(case_id, status, transmute([]u8)text)
}

report_error :: proc(case_id, status: i32) {
	signing_test_report(case_id, status, nil, 0)
}

report_signature :: proc(case_id: i32, sig: types.Signature) {
	buf: [65]u8
	r_bytes := types.u256_to_be_bytes(sig.r)
	s_bytes := types.u256_to_be_bytes(sig.s)
	copy(buf[:32], r_bytes[:])
	copy(buf[32:64], s_bytes[:])
	buf[64] = sig.y_parity
	report_bytes(case_id, 0, buf[:])
}

signature_canonical :: proc(sig: types.Signature) -> bool {
	return types.signature_is_valid(sig) && types.signature_is_low_s(sig)
}

hex_nibble :: proc(c: u8) -> (u8, bool) {
	switch c {
	case '0' ..= '9':
		return c - '0', true
	case 'a' ..= 'f':
		return c - 'a' + 10, true
	case 'A' ..= 'F':
		return c - 'A' + 10, true
	case:
		return 0, false
	}
}

decode_hex_into :: proc(dst: []u8, text: string) -> bool {
	src := text
	if len(src) >= 2 && src[0] == '0' && (src[1] == 'x' || src[1] == 'X') {
		src = src[2:]
	}
	if len(src) != len(dst) * 2 {
		return false
	}
	for i in 0 ..< len(dst) {
		hi, hi_ok := hex_nibble(src[2 * i])
		lo, lo_ok := hex_nibble(src[2 * i + 1])
		if !hi_ok || !lo_ok {
			return false
		}
		dst[i] = hi << 4 | lo
	}
	return true
}

key_from_hex :: proc(text: string) -> (key: [32]u8, ok: bool) {
	ok = decode_hex_into(key[:], text)
	return
}

addr_from_hex :: proc(text: string) -> types.Address {
	addr, err := types.address_from_hex(text)
	if err != .None {
		return {}
	}
	return addr
}

main :: proc() {}
