// Low-level zero-copy BCS decoder over a borrowed byte slice.
//
// Getters return slices and strings that alias the input and never allocate.
// Every getter leaves the cursor unchanged on error. finish is strict and
// rejects trailing bytes.
package bcs

import "core:unicode/utf8"

// Decoder is a non-owning cursor over a BCS byte slice. The zero value is a
// valid empty cursor. depth tracks nested containers entered through
// decoder_enter_container and is capped at MAX_DEPTH.
Decoder :: struct {
	data:  []u8,
	pos:   int,
	depth: int,
}

// decoder_init returns a cursor over data at position 0 and depth 0.
decoder_init :: proc(data: []u8) -> Decoder {
	return Decoder{data = data, pos = 0, depth = 0}
}

// remaining returns the not-yet-consumed suffix of the cursor.
remaining :: proc(d: ^Decoder) -> []u8 {
	if d == nil {
		return nil
	}
	if d.pos <= 0 {
		return d.data
	}
	if d.pos >= len(d.data) {
		return d.data[len(d.data):]
	}
	return d.data[d.pos:]
}

// decoder_remaining is the rlp-style spelling of remaining.
decoder_remaining :: proc(d: ^Decoder) -> []u8 {
	return remaining(d)
}

// remaining_len returns the number of unconsumed bytes.
remaining_len :: proc(d: ^Decoder) -> int {
	return len(remaining(d))
}

// decoder_is_empty reports whether the cursor has no remaining bytes.
decoder_is_empty :: proc(d: ^Decoder) -> bool {
	return remaining_len(d) == 0
}

// finish verifies that the cursor consumed all input, returning
// Trailing_Bytes otherwise.
@(require_results)
finish :: proc(d: ^Decoder) -> Error {
	if d == nil {
		return .Alloc_Failed
	}
	if remaining_len(d) != 0 {
		return .Trailing_Bytes
	}
	return .None
}

// decoder_enter_container increments the container depth for a struct or
// enum decode, rejecting nesting past MAX_DEPTH. Pair with
// decoder_leave_container.
@(require_results)
decoder_enter_container :: proc(d: ^Decoder) -> Error {
	if d == nil {
		return .Alloc_Failed
	}
	if d.depth >= MAX_DEPTH {
		return .Max_Depth_Exceeded
	}
	d.depth += 1
	return .None
}

// decoder_leave_container decrements the container depth.
decoder_leave_container :: proc(d: ^Decoder) {
	if d == nil {
		return
	}
	if d.depth > 0 {
		d.depth -= 1
	}
}

@(private = "package", require_results)
read_raw :: proc(d: ^Decoder, n: int) -> ([]u8, Error) {
	if d == nil {
		return nil, .Alloc_Failed
	}
	if n < 0 {
		return nil, .Length_Overflow
	}
	if d.pos < 0 || d.pos > len(d.data) {
		return nil, .Invalid_Target
	}
	if n > len(d.data) - d.pos {
		return nil, .Input_Too_Short
	}
	out := d.data[d.pos:d.pos + n]
	d.pos += n
	return out, .None
}

// get_raw returns n raw bytes without a length prefix as a zero-copy view.
@(require_results)
get_raw :: proc(d: ^Decoder, n: int) -> ([]u8, Error) {
	return read_raw(d, n)
}

// get_fixed copies exactly len(out) raw bytes into out. A short input yields
// Input_Too_Short and leaves out and the cursor unchanged.
@(require_results)
get_fixed :: proc(d: ^Decoder, out: []u8) -> Error {
	if d == nil {
		return .Alloc_Failed
	}
	raw, err := read_raw(d, len(out))
	if err != .None {
		return err
	}
	copy(out, raw)
	return .None
}

// get_bool decodes 0x00 as false and 0x01 as true; any other byte yields
// Invalid_Boolean.
@(require_results)
get_bool :: proc(d: ^Decoder) -> (bool, Error) {
	if d == nil {
		return false, .Alloc_Failed
	}
	if d.pos < 0 || d.pos >= len(d.data) {
		return false, .Input_Too_Short
	}
	b := d.data[d.pos]
	if b > 1 {
		return false, .Invalid_Boolean
	}
	d.pos += 1
	return b == 1, .None
}

// get_u8 decodes an unsigned 8-bit integer.
@(require_results)
get_u8 :: proc(d: ^Decoder) -> (u8, Error) {
	raw, err := read_raw(d, 1)
	if err != .None {
		return 0, err
	}
	return raw[0], .None
}

// get_u16 decodes a little-endian unsigned 16-bit integer.
@(require_results)
get_u16 :: proc(d: ^Decoder) -> (u16, Error) {
	raw, err := read_raw(d, 2)
	if err != .None {
		return 0, err
	}
	return u16(raw[0]) | (u16(raw[1]) << 8), .None
}

// get_u32 decodes a little-endian unsigned 32-bit integer.
@(require_results)
get_u32 :: proc(d: ^Decoder) -> (u32, Error) {
	raw, err := read_raw(d, 4)
	if err != .None {
		return 0, err
	}
	v: u32
	for i in 0 ..< 4 {
		v |= u32(raw[i]) << (uint(i) * 8)
	}
	return v, .None
}

// get_u64 decodes a little-endian unsigned 64-bit integer.
@(require_results)
get_u64 :: proc(d: ^Decoder) -> (u64, Error) {
	raw, err := read_raw(d, 8)
	if err != .None {
		return 0, err
	}
	v: u64
	for i in 0 ..< 8 {
		v |= u64(raw[i]) << (uint(i) * 8)
	}
	return v, .None
}

// get_u128 decodes a little-endian unsigned 128-bit integer.
@(require_results)
get_u128 :: proc(d: ^Decoder) -> (u128, Error) {
	raw, err := read_raw(d, 16)
	if err != .None {
		return 0, err
	}
	v: u128
	for i in 0 ..< 16 {
		v |= u128(raw[i]) << (uint(i) * 8)
	}
	return v, .None
}

// get_u256 decodes 32 little-endian bytes into four little-endian limbs.
@(require_results)
get_u256 :: proc(d: ^Decoder) -> (U256, Error) {
	raw, err := read_raw(d, 32)
	if err != .None {
		return {}, err
	}
	out: U256
	for li in 0 ..< 4 {
		limb: u64
		for bi in 0 ..< 8 {
			limb |= u64(raw[li * 8 + bi]) << (uint(bi) * 8)
		}
		out[li] = limb
	}
	return out, .None
}

// get_i8 decodes a signed 8-bit two's complement integer.
@(require_results)
get_i8 :: proc(d: ^Decoder) -> (i8, Error) {
	v, err := get_u8(d)
	if err != .None {
		return 0, err
	}
	return i8(v), .None
}

// get_i16 decodes a signed 16-bit little-endian two's complement integer.
@(require_results)
get_i16 :: proc(d: ^Decoder) -> (i16, Error) {
	v, err := get_u16(d)
	if err != .None {
		return 0, err
	}
	return i16(v), .None
}

// get_i32 decodes a signed 32-bit little-endian two's complement integer.
@(require_results)
get_i32 :: proc(d: ^Decoder) -> (i32, Error) {
	v, err := get_u32(d)
	if err != .None {
		return 0, err
	}
	return i32(v), .None
}

// get_i64 decodes a signed 64-bit little-endian two's complement integer.
@(require_results)
get_i64 :: proc(d: ^Decoder) -> (i64, Error) {
	v, err := get_u64(d)
	if err != .None {
		return 0, err
	}
	return i64(v), .None
}

// get_i128 decodes a signed 128-bit little-endian two's complement integer.
@(require_results)
get_i128 :: proc(d: ^Decoder) -> (i128, Error) {
	v, err := get_u128(d)
	if err != .None {
		return 0, err
	}
	return i128(v), .None
}

// get_uleb128 decodes a canonical ULEB128 unsigned 32-bit integer. It rejects
// non-minimal encodings with Non_Canonical_ULEB128 and values larger than
// u32 max with ULEB128_Overflow.
@(require_results)
get_uleb128 :: proc(d: ^Decoder) -> (u32, Error) {
	if d == nil {
		return 0, .Alloc_Failed
	}
	pos := d.pos
	val: u32
	for i in 0 ..< 5 {
		if pos < 0 || pos >= len(d.data) {
			return 0, .Input_Too_Short
		}
		b := d.data[pos]
		pos += 1
		if i == 4 && (b & 0xf0) != 0 {
			return 0, .ULEB128_Overflow
		}
		val |= u32(b & 0x7f) << (uint(i) * 7)
		if (b & 0x80) == 0 {
			if i > 0 && b == 0 {
				return 0, .Non_Canonical_ULEB128
			}
			d.pos = pos
			return val, .None
		}
	}
	return 0, .ULEB128_Overflow
}

// get_seq_len decodes a sequence length: a canonical ULEB128 value no larger
// than MAX_SEQUENCE_LENGTH.
@(require_results)
get_seq_len :: proc(d: ^Decoder) -> (int, Error) {
	if d == nil {
		return 0, .Alloc_Failed
	}
	start := d.pos
	n, err := get_uleb128(d)
	if err != .None {
		return 0, err
	}
	if u64(n) > u64(MAX_SEQUENCE_LENGTH) {
		d.pos = start
		return 0, .Sequence_Too_Long
	}
	return int(n), .None
}

// get_variant decodes a ULEB128 enum / union variant index.
@(require_results)
get_variant :: proc(d: ^Decoder) -> (u32, Error) {
	return get_uleb128(d)
}

// get_option_tag decodes 0x00 (absent) or 0x01 (present). Any other byte
// yields Invalid_Option_Tag.
@(require_results)
get_option_tag :: proc(d: ^Decoder) -> (bool, Error) {
	if d == nil {
		return false, .Alloc_Failed
	}
	if d.pos < 0 || d.pos >= len(d.data) {
		return false, .Input_Too_Short
	}
	b := d.data[d.pos]
	if b > 1 {
		return false, .Invalid_Option_Tag
	}
	d.pos += 1
	return b == 1, .None
}

// get_bytes decodes a ULEB128-length-prefixed byte vector as a zero-copy view.
@(require_results)
get_bytes :: proc(d: ^Decoder) -> ([]u8, Error) {
	if d == nil {
		return nil, .Alloc_Failed
	}
	start := d.pos
	n, err := get_seq_len(d)
	if err != .None {
		return nil, err
	}
	if n > len(d.data) - d.pos {
		d.pos = start
		return nil, .Input_Too_Short
	}
	out := d.data[d.pos:d.pos + n]
	d.pos += n
	return out, .None
}

// get_string decodes a length-prefixed UTF-8 string as a zero-copy view.
// Invalid UTF-8 yields Invalid_UTF8 and leaves the cursor unchanged.
@(require_results)
get_string :: proc(d: ^Decoder) -> (string, Error) {
	if d == nil {
		return "", .Alloc_Failed
	}
	start := d.pos
	b, err := get_bytes(d)
	if err != .None {
		return "", err
	}
	s := string(b)
	if !utf8.valid_string(s) {
		d.pos = start
		return "", .Invalid_UTF8
	}
	return s, .None
}
