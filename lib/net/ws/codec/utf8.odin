package ws_codec

import "core:simd"

// Incremental UTF-8 validation for text messages whose fragments can split
// a multi-byte code point. The state rejects overlong encodings, UTF-16
// surrogates, code points above U+10FFFF, invalid continuation bytes and
// truncated sequences at the end of the message. Moved from
// onaz:net/ws/utf8.odin with the same semantics.

// UTF8_State is one incremental UTF-8 validator. The zero value is valid
// and expecting a new code point.
UTF8_State :: struct {
	codepoint: u32,
	min_code:  u32,
	need:      u8,
	invalid:   bool,
}

// utf8_validate_stream feeds data into state and reports whether the bytes
// so far are still a valid UTF-8 prefix. Once invalid, the state stays
// invalid. A multi-byte sequence may be split across any number of calls;
// call utf8_validate_finish at the end of the message to reject truncation.
@(require_results)
utf8_validate_stream :: proc(state: ^UTF8_State, data: []u8) -> bool {
	if state == nil {
		return false
	}
	if state.invalid {
		return false
	}
	rest := data
	when simd.HAS_HARDWARE_SIMD {
		if len(data) >= 32 + 3 {
			// The scalar steps finish an open sequence and take the last, unfinished one.
			// What lies between is whole sequences, checked with SIMD.
			head := min(int(state.need), len(data))
			if !utf8_scalar(state, data[:head]) {
				return false
			}
			end := utf8_boundary(data)
			if state.need == 0 && end > head {
				if !utf8_valid_blocks(data[head:end]) {
					state.invalid = true
					return false
				}
				head = end
			}
			rest = data[head:]
		}
	}
	return utf8_scalar(state, rest)
}

// utf8_boundary returns where the unfinished sequence at the end of data starts, or len(data).
@(private)
utf8_boundary :: proc "contextless" (data: []u8) -> int {
	n := len(data)
	for k in 1 ..= min(3, n) {
		b := data[n - k]
		if b < 0x80 {
			break
		}
		if b >= 0xc0 {
			width := 2
			if b >= 0xf0 {
				width = 4
			} else if b >= 0xe0 {
				width = 3
			}
			return width > k ? n - k : n
		}
	}
	return n
}

// utf8_scalar is the byte by byte validator behind the stream.
@(private, require_results)
utf8_scalar :: proc "contextless" (state: ^UTF8_State, data: []u8) -> bool {
	if state.invalid {
		return false
	}
	for b in data {
		if state.need > 0 {
			if b < 0x80 || b > 0xbf {
				state.invalid = true
				return false
			}
			state.codepoint = (state.codepoint << 6) | u32(b & 0x3f)
			state.need -= 1
			if state.need == 0 {
				cp := state.codepoint
				if cp < state.min_code || (cp >= 0xd800 && cp <= 0xdfff) || cp > 0x10ffff {
					state.invalid = true
					return false
				}
			}
			continue
		}
		switch {
		case b < 0x80:
			// ASCII is complete on its own.
		case b >= 0xc2 && b <= 0xdf:
			state.codepoint = u32(b & 0x1f)
			state.min_code = 0x80
			state.need = 1
		case b >= 0xe0 && b <= 0xef:
			state.codepoint = u32(b & 0x0f)
			state.min_code = 0x800
			state.need = 2
		case b >= 0xf0 && b <= 0xf4:
			state.codepoint = u32(b & 0x07)
			state.min_code = 0x10000
			state.need = 3
		case:
			state.invalid = true
			return false
		}
	}
	return true
}

// utf8_validate_finish reports whether state ended on a complete code
// point (no truncated multi-byte sequence and no earlier error).
@(require_results)
utf8_validate_finish :: proc(state: ^UTF8_State) -> bool {
	if state == nil {
		return false
	}
	return !state.invalid && state.need == 0
}

// utf8_validate reports whether data is one complete valid UTF-8 string.
@(require_results)
utf8_validate :: proc(data: []u8) -> bool {
	when simd.HAS_HARDWARE_SIMD {
		if len(data) < 32 {
			return utf8_valid_short(data)
		}
		return utf8_valid_blocks(data)
	} else {
		state: UTF8_State
		if !utf8_scalar(&state, data) {
			return false
		}
		return utf8_validate_finish(&state)
	}
}

// close_code_valid reports whether code may appear on the wire in a Close
// frame: 1000-1003, 1007-1014 (1004-1006 and 1015 are reserved and must
// never be sent) or the application/private range 3000-4999.
@(require_results)
close_code_valid :: proc(code: u16) -> bool {
	if code >= 1000 && code <= 1003 {
		return true
	}
	if code >= 1007 && code <= 1014 {
		return true
	}
	if code >= 3000 && code <= 4999 {
		return true
	}
	return false
}
