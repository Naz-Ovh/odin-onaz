package ws

// UTF-8 validation and close-code checks, delegating to the shared
// onaz:net/ws/codec implementation (strict rules: no overlong forms,
// no surrogates, nothing above U+10FFFF, truncation rejected at the
// end of a message).

import wc "onaz:net/ws/codec"

// UTF8_State is one incremental UTF-8 validator. The zero value is
// valid and expecting a new code point.
UTF8_State :: wc.UTF8_State

// utf8_validate_stream feeds data into state and reports whether the
// bytes so far are still a valid UTF-8 prefix. Once invalid, the
// state stays invalid. A multi-byte sequence may be split across any
// number of calls; call utf8_validate_finish at message end.
@(require_results)
utf8_validate_stream :: proc(state: ^UTF8_State, data: []u8) -> bool {
	return wc.utf8_validate_stream(state, data)
}

// utf8_validate_finish reports whether state ends on a code point
// boundary (no truncated sequence pending).
@(require_results)
utf8_validate_finish :: proc(state: ^UTF8_State) -> bool {
	return wc.utf8_validate_finish(state)
}

// utf8_validate reports whether data is complete valid UTF-8.
@(require_results)
utf8_validate :: proc(data: []u8) -> bool {
	return wc.utf8_validate(data)
}

// close_code_valid reports whether code may appear on the wire in a
// Close frame (RFC 6455 section 7.4 / IANA registry ranges).
@(require_results)
close_code_valid :: proc(code: u16) -> bool {
	return wc.close_code_valid(code)
}