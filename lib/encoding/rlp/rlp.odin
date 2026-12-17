// Core types, encoded-length helpers, and the strict canonical header codec
// for Ethereum Recursive Length Prefix (RLP) encoding.
//
// References: Ethereum Yellow Paper Appendix B and alloy-rlp semantics.
package rlp

// MAX_DEPTH bounds nested list depth accepted by decoding and validation.
// A payload of exactly MAX_DEPTH nested lists is valid; one more is not.
MAX_DEPTH :: 64

// Error is the result code of every fallible RLP operation. None (the zero
// value) means success, so a zero-initialised Error is a valid result.
Error :: enum {
	None,
	Input_Too_Short,
	Trailing_Bytes,
	Non_Canonical_Single_Byte,
	Non_Canonical_Size,
	Non_Canonical_Int,
	Unexpected_List,
	Unexpected_String,
	Length_Overflow,
	Int_Overflow,
	Max_Depth_Exceeded,
	Buffer_Too_Small,
	Alloc_Failed,
}

// Header describes one decoded RLP length prefix. payload_len is the number
// of payload bytes following the prefix; it never includes the prefix itself.
Header :: struct {
	is_list:     bool,
	payload_len: int,
}

// Decoder is a non-owning, zero-copy cursor over an RLP byte slice. The
// slice is borrowed: decoding never allocates, copies, or keeps the input alive
// beyond the caller's own lifetime guarantees. depth is the list nesting of
// this cursor (0 at the top level, incremented by decode_list).
Decoder :: struct {
	data:  []u8,
	pos:   int,
	depth: int,
}

// Encoder accumulates RLP bytes in a dynamic buffer. The zero value is valid
// and allocates with context.allocator on first use; use encoder_init to pin
// an allocator and capacity, and encoder_destroy to release the buffer.
Encoder :: struct {
	buf: [dynamic]u8,
}

// length_byte_count returns the number of big-endian bytes needed to write
// payload_len, or 0 when payload_len <= 0.
@(private = "package", require_results)
length_byte_count :: proc(payload_len: int) -> int {
	n := 0
	v := payload_len
	for v > 0 {
		n += 1
		v >>= 8
	}
	return n
}

// header_byte_len returns the prefix length for a non-negative payload_len:
// 1 byte for payloads below 56, otherwise 1 plus the length-of-length.
@(private = "package", require_results)
header_byte_len :: proc(payload_len: int) -> int {
	if payload_len < 56 {
		return 1
	}
	return 1 + length_byte_count(payload_len)
}

// int_encoded_len returns the total encoded length of an integer whose
// minimal big-endian payload is payload_len bytes. single_byte is the payload
// byte when payload_len is 1 (it selects the one-byte form below 0x80).
@(private = "package", require_results)
int_encoded_len :: proc(payload_len: int, single_byte: u8) -> int {
	if payload_len == 0 {
		return 1
	}
	if payload_len == 1 && single_byte < 0x80 {
		return 1
	}
	return header_byte_len(payload_len) + payload_len
}

// u64_byte_len returns the minimal big-endian byte count of v (0 for zero).
@(private = "package", require_results)
u64_byte_len :: proc(v: u64) -> int {
	n := 0
	x := v
	for x > 0 {
		n += 1
		x >>= 8
	}
	return n
}

// u128_byte_len returns the minimal big-endian byte count of v (0 for zero).
@(private = "package", require_results)
u128_byte_len :: proc(v: u128) -> int {
	n := 0
	x := v
	for x > 0 {
		n += 1
		x >>= 8
	}
	return n
}

// u256_byte_len returns the minimal big-endian byte count of little-endian
// limbs (0 for zero).
@(private = "package", require_results)
u256_byte_len :: proc(limbs: [4]u64) -> int {
	for li := 3; li >= 0; li -= 1 {
		if limbs[li] != 0 {
			return li * 8 + u64_byte_len(limbs[li])
		}
	}
	return 0
}

// bytes_encoded_len returns the RLP encoded length of a byte string: 1 for a
// single byte below 0x80, otherwise prefix length plus payload length.
bytes_encoded_len :: proc(data: []u8) -> int {
	if len(data) == 1 && data[0] < 0x80 {
		return 1
	}
	return header_byte_len(len(data)) + len(data)
}

// u64_encoded_len returns the RLP encoded length of v as an integer, where
// zero encodes as the empty string (1 byte, 0x80).
u64_encoded_len :: proc(v: u64) -> int {
	bl := u64_byte_len(v)
	return int_encoded_len(bl, u8(v))
}

// u128_encoded_len returns the RLP encoded length of v as an integer, where
// zero encodes as the empty string (1 byte, 0x80).
u128_encoded_len :: proc(v: u128) -> int {
	bl := u128_byte_len(v)
	return int_encoded_len(bl, u8(v))
}

// u256_limbs_encoded_len returns the RLP encoded length of little-endian
// limbs as an integer, where zero encodes as the empty string (1 byte, 0x80).
u256_limbs_encoded_len :: proc(limbs: [4]u64) -> int {
	bl := u256_byte_len(limbs)
	return int_encoded_len(bl, u8(limbs[0]))
}

// list_header_len returns the prefix length of a list whose payload (the
// concatenated encoded items) is payload_len bytes. It returns 0 for a
// negative payload_len, which is never a valid payload length.
list_header_len :: proc(payload_len: int) -> int {
	if payload_len < 0 {
		return 0
	}
	return header_byte_len(payload_len)
}

// header_encode_buf writes the canonical length prefix of h into out and
// returns the number of bytes written. Writing a one-byte string payload
// emits 0x81; callers encoding a single byte below 0x80 write that byte
// directly instead (see encode_bytes). It returns Buffer_Too_Small without
// writing when out is too short, and Length_Overflow for a negative
// payload_len.
@(require_results)
header_encode_buf :: proc(h: Header, out: []u8) -> (int, Error) {
	if h.payload_len < 0 {
		return 0, .Length_Overflow
	}
	need := header_byte_len(h.payload_len)
	if len(out) < need {
		return 0, .Buffer_Too_Small
	}
	if h.payload_len < 56 {
		base: u8 = 0xc0 if h.is_list else 0x80
		out[0] = base + u8(h.payload_len)
		return 1, .None
	}
	base: u8 = 0xf7 if h.is_list else 0xb7
	ll := length_byte_count(h.payload_len)
	out[0] = base + u8(ll)
	for i in 0 ..< ll {
		shift := uint(ll - 1 - i) * 8
		out[1 + i] = u8(h.payload_len >> shift)
	}
	return need, .None
}

// payload_range returns the payload byte range and total encoded size for
// an item whose header was decoded from input. A single byte below 0x80 is
// its own payload, so its range is the byte itself rather than the bytes
// after a one-byte prefix.
@(private = "package", require_results)
payload_range :: proc(input: []u8, h: Header, consumed: int) -> (start: int, end: int) {
	if !h.is_list && consumed == 1 && h.payload_len == 1 && len(input) > 0 && input[0] < 0x80 {
		return 0, 1
	}
	return consumed, consumed + h.payload_len
}

// decode_long_header decodes a long-form prefix (0xb8..0xbf or 0xf8..0xff)
// at the start of input, enforcing canonical length encoding and bounds.
@(private = "package", require_results)
decode_long_header :: proc(input: []u8, is_list: bool) -> (h: Header, consumed: int, err: Error) {
	base: u8 = 0xf7 if is_list else 0xb7
	ll := int(input[0] - base)
	if len(input) < 1 + ll {
		err = .Input_Too_Short
		return
	}
	if input[1] == 0 {
		err = .Non_Canonical_Size
		return
	}
	payload_u: u64
	for i in 0 ..< ll {
		payload_u = (payload_u << 8) | u64(input[1 + i])
	}
	if payload_u > u64(max(int)) {
		err = .Length_Overflow
		return
	}
	payload_len := int(payload_u)
	if payload_len < 56 {
		err = .Non_Canonical_Size
		return
	}
	remaining := len(input) - (1 + ll)
	if payload_len > remaining {
		err = .Length_Overflow
		return
	}
	h = Header{is_list = is_list, payload_len = payload_len}
	consumed = 1 + ll
	return
}

// header_decode strictly decodes the length prefix at the start of input.
// Single bytes below 0x80 report a one-byte string payload. It rejects the
// non-canonical single-byte form (0x81 followed by a byte below 0x80), the
// long form for payloads below 56 bytes, and a length-of-length with a
// leading zero byte. A prefix whose payload exceeds the remaining input is
// Length_Overflow; a missing or truncated prefix is Input_Too_Short. On
// error the returned header and consumed count are zero.
@(require_results)
header_decode :: proc(input: []u8) -> (h: Header, consumed: int, err: Error) {
	if len(input) == 0 {
		err = .Input_Too_Short
		return
	}
	b0 := input[0]
	if b0 < 0x80 {
		h = Header{is_list = false, payload_len = 1}
		consumed = 1
		return
	}
	if b0 <= 0xb7 {
		payload_len := int(b0 - 0x80)
		remaining := len(input) - 1
		if payload_len > remaining {
			err = .Length_Overflow
			return
		}
		if payload_len == 1 && input[1] < 0x80 {
			err = .Non_Canonical_Single_Byte
			return
		}
		h = Header{is_list = false, payload_len = payload_len}
		consumed = 1
		return
	}
	if b0 <= 0xbf {
		return decode_long_header(input, false)
	}
	if b0 <= 0xf7 {
		payload_len := int(b0 - 0xc0)
		remaining := len(input) - 1
		if payload_len > remaining {
			err = .Length_Overflow
			return
		}
		h = Header{is_list = true, payload_len = payload_len}
		consumed = 1
		return
	}
	return decode_long_header(input, true)
}