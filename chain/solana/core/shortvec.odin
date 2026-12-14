// Solana compact-u16 ("shortvec") encoding and strict decoding.
//
// Values are base-128 little-endian digits with the high bit marking
// continuation. A value uses 1..3 bytes for 0..65535. Decoding rejects
// non-canonical encodings (a multi-byte value whose final byte is zero),
// continuation past the third byte, and values overflowing u16.
package solana_core

// shortvec_encoded_len returns the exact encoded length of value (1..3).
@(require_results)
shortvec_encoded_len :: proc(value: u16) -> int {
	if value < 0x80 {
		return 1
	}
	if value < 0x4000 {
		return 2
	}
	return 3
}

// shortvec_encode_into writes value into dst and returns the number of bytes
// written. Returns .Buffer_Too_Small without touching dst if dst is short.
@(require_results)
shortvec_encode_into :: proc(dst: []u8, value: u16) -> (n: int, err: Error) {
	needed := shortvec_encoded_len(value)
	if len(dst) < needed {
		return 0, .Buffer_Too_Small
	}
	v := value
	for i in 0 ..< needed {
		b := u8(v & 0x7f)
		v >>= 7
		if i + 1 < needed {
			b |= 0x80
		}
		dst[i] = b
	}
	return needed, .None
}

// shortvec_encode encodes value into a newly allocated slice owned by the
// caller (release with delete(result, allocator)).
@(require_results)
shortvec_encode :: proc(value: u16, allocator := context.allocator) -> ([]u8, Error) {
	needed := shortvec_encoded_len(value)
	out, aerr := make([]u8, needed, allocator)
	if aerr != nil {
		return nil, .Alloc_Failed
	}
	_, err := shortvec_encode_into(out, value)
	if err != .None {
		delete(out, allocator)
		return nil, err
	}
	return out, .None
}

// shortvec_decode strictly decodes the compact-u16 at the start of src and
// returns its value and consumed byte count. Trailing bytes are allowed and
// left to the caller. Non-canonical, truncated, overflowing, and too-long
// encodings are rejected with .Invalid_Shortvec.
@(require_results)
shortvec_decode :: proc(src: []u8) -> (value: u16, consumed: int, err: Error) {
	if len(src) == 0 {
		return 0, 0, .Invalid_Shortvec
	}
	result: u16
	for i in 0 ..< 3 {
		if i >= len(src) {
			return 0, 0, .Invalid_Shortvec
		}
		b := src[i]
		if i == 2 && (b & 0x80) != 0 {
			// Continuation on the third byte means more than 3 bytes.
			return 0, 0, .Invalid_Shortvec
		}
		if i == 2 && (b & 0x7f) > 0x03 {
			// Bits 16 and above cannot fit in a u16.
			return 0, 0, .Invalid_Shortvec
		}
		if i > 0 && b == 0 {
			// A multi-byte encoding ending in zero is non-canonical.
			return 0, 0, .Invalid_Shortvec
		}
		result |= u16(b & 0x7f) << uint(i * 7)
		if (b & 0x80) == 0 {
			return result, i + 1, .None
		}
	}
	return 0, 0, .Invalid_Shortvec
}
