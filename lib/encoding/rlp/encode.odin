// Encoder for canonical Ethereum RLP, backed by a single dynamic buffer.
//
// Integers use the minimal big-endian payload, so zero is the empty string
// (0x80) and never the single byte 0x00. Encode failures (allocation) can
// leave partial bytes in the buffer; callers must not consume the result
// after an error and should reset or destroy the encoder.
package rlp

import "base:runtime"

// append_byte appends one byte to e, mapping failure to Alloc_Failed.
@(private = "package", require_results)
append_byte :: proc(e: ^Encoder, b: u8) -> Error {
	_, aerr := append(&e.buf, b)
	if aerr != nil {
		return .Alloc_Failed
	}
	return .None
}

// append_slice appends all of data to e.
@(private = "package", require_results)
append_slice :: proc(e: ^Encoder, data: []u8) -> Error {
	if len(data) == 0 {
		return .None
	}
	_, aerr := append(&e.buf, ..data)
	if aerr != nil {
		return .Alloc_Failed
	}
	return .None
}

// append_header writes the canonical prefix of h to e.
@(private = "package", require_results)
append_header :: proc(e: ^Encoder, h: Header) -> Error {
	tmp: [9]u8
	n, herr := header_encode_buf(h, tmp[:])
	if herr != .None {
		return herr
	}
	return append_slice(e, tmp[:n])
}

// encode_uint_be encodes a full-width big-endian integer payload, trimming
// leading zero bytes. An all-zero payload encodes as 0x80.
@(private = "package", require_results)
encode_uint_be :: proc(e: ^Encoder, be: []u8) -> Error {
	start := 0
	for start < len(be) && be[start] == 0 {
		start += 1
	}
	payload := be[start:]
	if len(payload) == 0 {
		return append_byte(e, 0x80)
	}
	if len(payload) == 1 && payload[0] < 0x80 {
		return append_byte(e, payload[0])
	}
	herr := append_header(e, Header{is_list = false, payload_len = len(payload)})
	if herr != .None {
		return herr
	}
	return append_slice(e, payload)
}

// encoder_init prepares e to encode with allocator, reserving cap_hint bytes
// of capacity when cap_hint is positive (negative hints are treated as 0).
// If e already holds a buffer it is released first. A nil e yields
// Alloc_Failed. Pair with encoder_destroy.
@(require_results)
encoder_init :: proc(e: ^Encoder, cap_hint: int = 0, allocator := context.allocator) -> Error {
	if e == nil {
		return .Alloc_Failed
	}
	if raw_data(e.buf) != nil {
		delete(e.buf)
	}
	fresh: [dynamic]u8
	fresh.allocator = allocator
	e.buf = fresh
	if cap_hint > 0 {
		if rerr := reserve(&e.buf, cap_hint); rerr != nil {
			return .Alloc_Failed
		}
	}
	return .None
}

// encoder_destroy releases the buffer owned by e and zeroes it. Destroying a
// nil or already-destroyed encoder is a no-op. The zeroed encoder can be
// re-initialised with encoder_init.
encoder_destroy :: proc(e: ^Encoder) {
	if e == nil {
		return
	}
	delete(e.buf)
	e.buf = {}
}

// encoder_reset empties e while keeping its capacity and allocator, so the
// same buffer can be reused for the next value.
encoder_reset :: proc(e: ^Encoder) {
	if e == nil {
		return
	}
	clear(&e.buf)
}

// encoder_bytes returns a non-owning view of the bytes encoded so far. The
// view is invalidated by any later encode, reset, or destroy call on e.
encoder_bytes :: proc(e: ^Encoder) -> []u8 {
	if e == nil {
		return nil
	}
	return e.buf[:]
}

// encode_bytes encodes data as an RLP byte string. A single byte below 0x80
// encodes as itself; every other payload carries a string prefix.
@(require_results)
encode_bytes :: proc(e: ^Encoder, data: []u8) -> Error {
	if e == nil {
		return .Alloc_Failed
	}
	if len(data) == 1 && data[0] < 0x80 {
		return append_byte(e, data[0])
	}
	herr := append_header(e, Header{is_list = false, payload_len = len(data)})
	if herr != .None {
		return herr
	}
	return append_slice(e, data)
}

// encode_string encodes s as an RLP byte string without copying s.
@(require_results)
encode_string :: proc(e: ^Encoder, s: string) -> Error {
	// Read-only view of string bytes; encode_bytes never mutates its slice.
	return encode_bytes(e, transmute([]u8)s)
}

// encode_bool encodes false as 0x80 and true as 0x01.
@(require_results)
encode_bool :: proc(e: ^Encoder, v: bool) -> Error {
	if e == nil {
		return .Alloc_Failed
	}
	return append_byte(e, 0x01 if v else 0x80)
}

// encode_u8 encodes v as an RLP integer (0 encodes as 0x80).
@(require_results)
encode_u8 :: proc(e: ^Encoder, v: u8) -> Error {
	if e == nil {
		return .Alloc_Failed
	}
	tmp := [1]u8{v}
	return encode_uint_be(e, tmp[:])
}

// encode_u16 encodes v as an RLP integer (0 encodes as 0x80).
@(require_results)
encode_u16 :: proc(e: ^Encoder, v: u16) -> Error {
	if e == nil {
		return .Alloc_Failed
	}
	tmp := [2]u8{u8(v >> 8), u8(v)}
	return encode_uint_be(e, tmp[:])
}

// encode_u32 encodes v as an RLP integer (0 encodes as 0x80).
@(require_results)
encode_u32 :: proc(e: ^Encoder, v: u32) -> Error {
	if e == nil {
		return .Alloc_Failed
	}
	tmp := [4]u8{u8(v >> 24), u8(v >> 16), u8(v >> 8), u8(v)}
	return encode_uint_be(e, tmp[:])
}

// encode_u64 encodes v as an RLP integer (0 encodes as 0x80).
@(require_results)
encode_u64 :: proc(e: ^Encoder, v: u64) -> Error {
	if e == nil {
		return .Alloc_Failed
	}
	tmp: [8]u8
	for i in 0 ..< 8 {
		shift := uint(7 - i) * 8
		tmp[i] = u8(v >> shift)
	}
	return encode_uint_be(e, tmp[:])
}

// encode_u128 encodes v as an RLP integer (0 encodes as 0x80).
@(require_results)
encode_u128 :: proc(e: ^Encoder, v: u128) -> Error {
	if e == nil {
		return .Alloc_Failed
	}
	tmp: [16]u8
	for i in 0 ..< 16 {
		shift := uint(15 - i) * 8
		tmp[i] = u8(v >> shift)
	}
	return encode_uint_be(e, tmp[:])
}

// encode_u256_limbs encodes little-endian limbs as an RLP integer (zero
// encodes as 0x80). limbs[0] is the least significant limb, matching the
// layout shared with callers composing a 256-bit integer from this package.
@(require_results)
encode_u256_limbs :: proc(e: ^Encoder, limbs: [4]u64) -> Error {
	if e == nil {
		return .Alloc_Failed
	}
	tmp: [32]u8
	for li in 0 ..< 4 {
		limb := limbs[3 - li]
		for bi in 0 ..< 8 {
			shift := uint(7 - bi) * 8
			tmp[li * 8 + bi] = u8(limb >> shift)
		}
	}
	return encode_uint_be(e, tmp[:])
}

// encode_raw appends already-encoded RLP bytes verbatim, without validating
// or re-encoding them. Callers are responsible for canonical form.
@(require_results)
encode_raw :: proc(e: ^Encoder, already_rlp: []u8) -> Error {
	if e == nil {
		return .Alloc_Failed
	}
	return append_slice(e, already_rlp)
}

// encode_list_header writes the list prefix for a payload of payload_len
// bytes. It is the zero-move path: the caller precomputes the payload length
// (for example with bytes_encoded_len and friends) and pays no shifting cost.
// A negative payload_len yields Length_Overflow.
@(require_results)
encode_list_header :: proc(e: ^Encoder, payload_len: int) -> Error {
	if e == nil {
		return .Alloc_Failed
	}
	if payload_len < 0 {
		return .Length_Overflow
	}
	return append_header(e, Header{is_list = true, payload_len = payload_len})
}

// list_begin reserves a one-byte list-header slot and returns its index (the
// mark) for list_end. It returns -1 when the reservation itself fails, in
// which case list_end reports Alloc_Failed. Lists nest arbitrarily; marks
// must be closed in last-in-first-out order.
list_begin :: proc(e: ^Encoder) -> int {
	if e == nil {
		return -1
	}
	mark := len(e.buf)
	_, aerr := append(&e.buf, 0xc0)
	if aerr != nil {
		return -1
	}
	return mark
}

// list_end closes the list opened at mark. When the payload is below 56
// bytes it fills the reserved slot in place; otherwise it shifts the payload
// right by the extra header bytes and writes the long-form prefix. An
// invalid mark yields Buffer_Too_Small; a mark from a failed list_begin
// yields Alloc_Failed.
@(require_results)
list_end :: proc(e: ^Encoder, mark: int) -> Error {
	if e == nil {
		return .Alloc_Failed
	}
	if mark < 0 {
		return .Alloc_Failed
	}
	if mark >= len(e.buf) {
		return .Buffer_Too_Small
	}
	payload_len := len(e.buf) - (mark + 1)
	need := list_header_len(payload_len)
	extra := need - 1
	if extra == 0 {
		e.buf[mark] = 0xc0 + u8(payload_len)
		return .None
	}
	old_len := len(e.buf)
	if rerr := reserve(&e.buf, old_len + extra); rerr != nil {
		return .Alloc_Failed
	}
	if rerr := resize(&e.buf, old_len + extra); rerr != nil {
		return .Alloc_Failed
	}
	for i := old_len - 1; i >= mark + 1; i -= 1 {
		e.buf[i + extra] = e.buf[i]
	}
	tmp: [9]u8
	n, herr := header_encode_buf(Header{is_list = true, payload_len = payload_len}, tmp[:])
	if herr != .None {
		return herr
	}
	copy(e.buf[mark:mark + n], tmp[:n])
	return .None
}

// encoder_finish copies e into a fresh allocation owned by the caller, who
// releases it with delete(result, allocator). The encoder is not destroyed.
@(private = "package", require_results)
encoder_finish :: proc(e: ^Encoder, allocator: runtime.Allocator) -> ([]u8, Error) {
	src := encoder_bytes(e)
	out, oerr := make([]u8, len(src), allocator)
	if oerr != nil {
		return nil, .Alloc_Failed
	}
	copy(out, src)
	return out, .None
}

// encode_bytes_alloc returns a newly allocated RLP encoding of data.
@(require_results)
encode_bytes_alloc :: proc(data: []u8, allocator := context.allocator) -> ([]u8, Error) {
	e: Encoder
	if err := encoder_init(&e, bytes_encoded_len(data), allocator); err != .None {
		return nil, err
	}
	defer encoder_destroy(&e)
	if err := encode_bytes(&e, data); err != .None {
		return nil, err
	}
	return encoder_finish(&e, allocator)
}

// encode_u64_alloc returns a newly allocated RLP encoding of v as an integer.
@(require_results)
encode_u64_alloc :: proc(v: u64, allocator := context.allocator) -> ([]u8, Error) {
	e: Encoder
	if err := encoder_init(&e, u64_encoded_len(v), allocator); err != .None {
		return nil, err
	}
	defer encoder_destroy(&e)
	if err := encode_u64(&e, v); err != .None {
		return nil, err
	}
	return encoder_finish(&e, allocator)
}

// encode_list_items_alloc wraps already-encoded items in a list prefix and
// returns the newly allocated result. Concatenating the items first (the
// payload) is the caller's work; this proc only prepends the list header.
@(require_results)
encode_list_items_alloc :: proc(items: [][]u8, allocator := context.allocator) -> ([]u8, Error) {
	payload_len := 0
	for item in items {
		if len(item) > max(int) - payload_len {
			return nil, .Length_Overflow
		}
		payload_len += len(item)
	}
	cap_hint := payload_len
	header_len := list_header_len(payload_len)
	if header_len > max(int) - payload_len {
		return nil, .Length_Overflow
	}
	cap_hint += header_len
	e: Encoder
	if err := encoder_init(&e, cap_hint, allocator); err != .None {
		return nil, err
	}
	defer encoder_destroy(&e)
	if err := encode_list_header(&e, payload_len); err != .None {
		return nil, err
	}
	for item in items {
		if err := encode_raw(&e, item); err != .None {
			return nil, err
		}
	}
	return encoder_finish(&e, allocator)
}