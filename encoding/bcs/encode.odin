// Low-level BCS encoder backed by a growable byte buffer.
//
// Every put_* proc writes canonical BCS bytes and returns Error. The only
// allocations are growth of Encoder.buf; fixed-width integer and byte writes
// use stack temporaries and a single buffer append.
package bcs

import "base:runtime"
import "core:unicode/utf8"

// Encoder accumulates BCS bytes in a dynamic buffer. The zero value is valid
// and allocates with context.allocator on first use. Use encoder_init to pin
// an allocator and capacity, and encoder_destroy to release the buffer.
Encoder :: struct {
	buf: [dynamic]u8,
}

@(private = "package", require_results)
append_byte :: proc(e: ^Encoder, b: u8) -> Error {
	_, aerr := append(&e.buf, b)
	if aerr != nil {
		return .Alloc_Failed
	}
	return .None
}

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

@(private = "package")
write_u64_le :: proc(dst: []u8, v: u64) {
	for i in 0 ..< 8 {
		dst[i] = u8(v >> (uint(i) * 8))
	}
}

// encoder_init prepares e to encode with allocator, reserving cap_hint bytes
// when positive (negative hints are treated as 0). If e already holds a
// buffer it is released first. A nil e yields Alloc_Failed. Pair with
// encoder_destroy.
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
// nil or already-destroyed encoder is a no-op.
encoder_destroy :: proc(e: ^Encoder) {
	if e == nil {
		return
	}
	delete(e.buf)
	e.buf = {}
}

// encoder_reset empties e while keeping its capacity and allocator.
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

// put_bool encodes false as 0x00 and true as 0x01.
@(require_results)
put_bool :: proc(e: ^Encoder, v: bool) -> Error {
	if e == nil {
		return .Alloc_Failed
	}
	return append_byte(e, 1 if v else 0)
}

// put_u8 encodes an unsigned 8-bit integer.
@(require_results)
put_u8 :: proc(e: ^Encoder, v: u8) -> Error {
	if e == nil {
		return .Alloc_Failed
	}
	return append_byte(e, v)
}

// put_u16 encodes an unsigned 16-bit integer in little-endian order.
@(require_results)
put_u16 :: proc(e: ^Encoder, v: u16) -> Error {
	if e == nil {
		return .Alloc_Failed
	}
	tmp: [2]u8
	tmp[0] = u8(v)
	tmp[1] = u8(v >> 8)
	return append_slice(e, tmp[:])
}

// put_u32 encodes an unsigned 32-bit integer in little-endian order.
@(require_results)
put_u32 :: proc(e: ^Encoder, v: u32) -> Error {
	if e == nil {
		return .Alloc_Failed
	}
	tmp: [4]u8
	for i in 0 ..< 4 {
		tmp[i] = u8(v >> (uint(i) * 8))
	}
	return append_slice(e, tmp[:])
}

// put_u64 encodes an unsigned 64-bit integer in little-endian order.
@(require_results)
put_u64 :: proc(e: ^Encoder, v: u64) -> Error {
	if e == nil {
		return .Alloc_Failed
	}
	tmp: [8]u8
	write_u64_le(tmp[:], v)
	return append_slice(e, tmp[:])
}

// put_u128 encodes an unsigned 128-bit integer in little-endian order.
@(require_results)
put_u128 :: proc(e: ^Encoder, v: u128) -> Error {
	if e == nil {
		return .Alloc_Failed
	}
	tmp: [16]u8
	for i in 0 ..< 16 {
		tmp[i] = u8(v >> (uint(i) * 8))
	}
	return append_slice(e, tmp[:])
}

// put_u256 encodes a 256-bit integer as 32 little-endian bytes. limbs[0] is
// the least significant limb.
@(require_results)
put_u256 :: proc(e: ^Encoder, v: U256) -> Error {
	if e == nil {
		return .Alloc_Failed
	}
	tmp: [32]u8
	for li in 0 ..< 4 {
		write_u64_le(tmp[li * 8:(li + 1) * 8], v[li])
	}
	return append_slice(e, tmp[:])
}

// put_i8 encodes a signed 8-bit integer in two's complement.
@(require_results)
put_i8 :: proc(e: ^Encoder, v: i8) -> Error {
	return put_u8(e, u8(v))
}

// put_i16 encodes a signed 16-bit integer in little-endian two's complement.
@(require_results)
put_i16 :: proc(e: ^Encoder, v: i16) -> Error {
	return put_u16(e, u16(v))
}

// put_i32 encodes a signed 32-bit integer in little-endian two's complement.
@(require_results)
put_i32 :: proc(e: ^Encoder, v: i32) -> Error {
	return put_u32(e, u32(v))
}

// put_i64 encodes a signed 64-bit integer in little-endian two's complement.
@(require_results)
put_i64 :: proc(e: ^Encoder, v: i64) -> Error {
	return put_u64(e, u64(v))
}

// put_i128 encodes a signed 128-bit integer in little-endian two's complement.
@(require_results)
put_i128 :: proc(e: ^Encoder, v: i128) -> Error {
	return put_u128(e, u128(v))
}

// put_uleb128 encodes a canonical ULEB128 unsigned 32-bit integer.
@(require_results)
put_uleb128 :: proc(e: ^Encoder, v: u32) -> Error {
	if e == nil {
		return .Alloc_Failed
	}
	tmp: [5]u8
	n := 0
	x := v
	for {
		b := u8(x & 0x7f)
		x >>= 7
		if x != 0 {
			b |= 0x80
		}
		tmp[n] = b
		n += 1
		if x == 0 {
			break
		}
	}
	return append_slice(e, tmp[:n])
}

// put_seq_len writes a variable-length sequence length: a ULEB128 value that
// must fit in MAX_SEQUENCE_LENGTH.
@(require_results)
put_seq_len :: proc(e: ^Encoder, length: int) -> Error {
	if length < 0 || length > MAX_SEQUENCE_LENGTH {
		return .Sequence_Too_Long
	}
	return put_uleb128(e, u32(length))
}

// put_variant writes the ULEB128 variant index of a BCS enum / Odin union.
@(require_results)
put_variant :: proc(e: ^Encoder, index: u32) -> Error {
	return put_uleb128(e, index)
}

// put_option_tag writes 0x01 for a present option and 0x00 for an absent one.
@(require_results)
put_option_tag :: proc(e: ^Encoder, present: bool) -> Error {
	return put_bool(e, present)
}

// put_raw appends data verbatim without a length prefix. Use it for fixed
// byte arrays and for composing pre-encoded fragments; use put_bytes for a
// BCS variable-length byte vector.
@(require_results)
put_raw :: proc(e: ^Encoder, data: []u8) -> Error {
	if e == nil {
		return .Alloc_Failed
	}
	return append_slice(e, data)
}

// put_bytes writes a BCS byte vector: ULEB128 byte length followed by data.
@(require_results)
put_bytes :: proc(e: ^Encoder, data: []u8) -> Error {
	if e == nil {
		return .Alloc_Failed
	}
	if err := put_seq_len(e, len(data)); err != .None {
		return err
	}
	return append_slice(e, data)
}

// put_string validates that s is UTF-8 and writes it as a length-prefixed byte
// sequence. Invalid UTF-8 yields Invalid_UTF8.
@(require_results)
put_string :: proc(e: ^Encoder, s: string) -> Error {
	if e == nil {
		return .Alloc_Failed
	}
	if !utf8.valid_string(s) {
		return .Invalid_UTF8
	}
	return put_bytes(e, transmute([]u8)s)
}

// encoder_finish copies the encoded bytes into a fresh allocation owned by
// the caller, who frees it with delete(result, allocator).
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
