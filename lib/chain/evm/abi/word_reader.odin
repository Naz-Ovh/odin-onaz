package abi

import "base:intrinsics"
import math_bits "core:math/bits"
import types "onaz:chain/evm/types"

// Borrowed word-level ABI reader used by direct typed decoders. Every
// procedure returns (value, Error) and checks the same padding, offset,
// length and bounds rules as the strict Abi_Value decoder. No allocation is
// made; byte slices and strings returned by word_reader_bytes/string alias
// data and stay valid only while data is alive and unchanged.

Word_Reader :: struct {
	data: []u8,
	pos:  int,
	base: int,
}

// word_reader_init starts a reader at byte 0 with offsets relative to byte 0.
word_reader_init :: proc(data: []u8) -> Word_Reader {
	return Word_Reader{data = data}
}

// word_reader_at starts a reader at pos with offsets relative to base.
word_reader_at :: proc(data: []u8, base, pos: int) -> Word_Reader {
	return Word_Reader{data = data, pos = pos, base = base}
}

// word_window returns the address of the 32-byte word at pos after one range
// check. #no_bounds_check proof: the checks prove 0 <= pos and
// len(data)-pos >= 32, so raw_data(data)+pos points at 32 readable bytes in
// the live input; callers only read offsets 0..31 from it with unaligned loads.
@(private, require_results)
word_window :: #force_inline proc(data: []u8, pos: int) -> (p: uintptr, err: Error) #no_bounds_check {
	if pos < 0 || pos > len(data) || len(data) - pos < WORD_BYTES {
		return 0, .Input_Too_Short
	}
	return uintptr(raw_data(data)) + uintptr(pos), .None
}

// word_high_zero reports whether the top unused bytes of a big-endian u256
// word (limbs in little-endian order) are all zero.
@(private, require_results)
word_high_zero :: #force_inline proc(u: types.U256, unused: int) -> bool {
	if unused <= 0 {
		return true
	}
	if unused <= 8 {
		return (u.limbs[3] >> uint(64 - unused * 8)) == 0
	}
	if u.limbs[3] != 0 {
		return false
	}
	if unused <= 16 {
		return (u.limbs[2] >> uint(128 - unused * 8)) == 0
	}
	if u.limbs[2] != 0 {
		return false
	}
	if unused <= 24 {
		return (u.limbs[1] >> uint(192 - unused * 8)) == 0
	}
	if u.limbs[1] != 0 {
		return false
	}
	return (u.limbs[0] >> uint(256 - unused * 8)) == 0
}

// word_reader_need verifies bytes remain at the current position.
@(require_results)
word_reader_need :: #force_inline proc(r: ^Word_Reader, bytes: int) -> Error {
	if bytes < 0 || r.pos < 0 || r.pos > len(r.data) ||
		bytes > len(r.data) - r.pos {
		return .Input_Too_Short
	}
	return .None
}

// word_reader_word reads one 32-byte word and advances past it.
@(require_results)
word_reader_word :: proc(r: ^Word_Reader) -> ([32]u8, Error) {
	out: [32]u8
	word, err := read_word_bytes(r.data, r.pos)
	if err != .None {
		return out, err
	}
	copy(out[:], word[:])
	r.pos += WORD_BYTES
	return out, .None
}

// word_reader_uint reads one uintN word and rejects dirty high bits.
@(require_results)
word_reader_uint :: #force_inline proc(r: ^Word_Reader, bits: u16) -> (types.U256, Error) {
	if bits < 8 || bits > 256 || bits % 8 != 0 {
		return {}, .Invalid_Type
	}
	p, werr := word_window(r.data, r.pos)
	if werr != .None {
		return {}, werr
	}
	// p addresses 32 bytes from word_window; loads at 0,8,16,24 read the four
	// big-endian limbs inside it. data stays alive for the call;
	// unaligned_load accepts any alignment. limb 3..0 map bytes 0..7..31.
	u := types.U256{limbs = {
		math_bits.from_be_u64(intrinsics.unaligned_load((^u64)(p + 24))),
		math_bits.from_be_u64(intrinsics.unaligned_load((^u64)(p + 16))),
		math_bits.from_be_u64(intrinsics.unaligned_load((^u64)(p + 8))),
		math_bits.from_be_u64(intrinsics.unaligned_load((^u64)(p))),
	}}
	r.pos += WORD_BYTES
	unused := WORD_BYTES - int(bits) / 8
	if unused > 0 && !word_high_zero(u, unused) {
		return {}, .Invalid_Padding
	}
	return u, .None
}

// word_reader_address reads one address word and rejects dirty top bytes.
@(require_results)
word_reader_address :: #force_inline proc(r: ^Word_Reader) -> (types.Address, Error) {
	p, werr := word_window(r.data, r.pos)
	if werr != .None {
		return {}, werr
	}
	// p addresses 32 bytes from word_window; top 12 bytes zero; bytes 12..32 are the address.
	if intrinsics.unaligned_load((^u64)(p)) != 0 ||
		intrinsics.unaligned_load((^u32)(p + 8)) != 0 {
		return {}, .Invalid_Padding
	}
	addr := (^types.Address)(p + 12)^
	r.pos += WORD_BYTES
	return addr, .None
}

// word_reader_offset reads and validates a dynamic offset word, advancing past
// the head word. The target is relative to base, must be 32-byte aligned, in
// range, and at or after head_end, the first byte after the enclosing head.
@(require_results)
word_reader_offset :: proc(r: ^Word_Reader, head_end: int) -> (int, Error) {
	if r.base < 0 || r.base > len(r.data) {
		return 0, .Invalid_Offset
	}
	p, werr := word_window(r.data, r.pos)
	if werr != .None {
		return 0, werr
	}
	// p addresses 32 bytes from word_window; offsets must fit u64, so the top
	// 24 bytes are three zero u64 loads and the low 8 bytes are one big-endian
	// load; data alive, unaligned_load accepts any alignment.
	r.pos += WORD_BYTES
	if intrinsics.unaligned_load((^u64)(p)) != 0 ||
		intrinsics.unaligned_load((^u64)(p + 8)) != 0 ||
		intrinsics.unaligned_load((^u64)(p + 16)) != 0 {
		return 0, .Invalid_Offset
	}
	off64 := math_bits.from_be_u64(intrinsics.unaligned_load((^u64)(p + 24)))
	if off64 % WORD_BYTES != 0 || off64 > u64(len(r.data) - r.base) {
		return 0, .Invalid_Offset
	}
	target := r.base + int(off64)
	if target < head_end {
		return 0, .Invalid_Offset
	}
	return target, .None
}

// word_reader_array_len reads a dynamic array length word, validates the
// repeated-element head against the remaining input, and positions the reader
// at the array's first element head word with offsets relative to that point.
@(require_results)
word_reader_array_len :: proc(r: ^Word_Reader, elem_words: int, elem_dynamic: bool) -> (int, Error) {
	p, werr := word_window(r.data, r.pos)
	if werr != .None {
		return 0, werr
	}
	// p addresses 32 bytes from word_window; length must fit u64 (top 24
	// bytes zero) with three zero u64 loads and one big-endian low load; data
	// alive, unaligned_load accepts any alignment.
	if intrinsics.unaligned_load((^u64)(p)) != 0 ||
		intrinsics.unaligned_load((^u64)(p + 8)) != 0 ||
		intrinsics.unaligned_load((^u64)(p + 16)) != 0 {
		return 0, .Invalid_Length
	}
	n64 := math_bits.from_be_u64(intrinsics.unaligned_load((^u64)(p + 24)))
	if n64 > u64(max(int)) {
		return 0, .Invalid_Length
	}
	if elem_dynamic && elem_words != 1 {
		return 0, .Invalid_Length
	}
	if elem_words < 0 || elem_words > max(int) / WORD_BYTES {
		return 0, .Invalid_Length
	}
	seq_pos := r.pos + WORD_BYTES
	if seq_pos > len(r.data) {
		return 0, .Input_Too_Short
	}
	if elem_words == 0 {
		if !elem_dynamic && n64 > MAX_ZERO_WIDTH_VALUES {
			return 0, .Invalid_Length
		}
	} else {
		per_elem := u64(elem_words * WORD_BYTES)
		remaining := u64(len(r.data) - seq_pos)
		if n64 > remaining / per_elem {
			return 0, .Input_Too_Short
		}
	}
	r.pos = seq_pos
	r.base = seq_pos
	return int(n64), .None
}

// word_reader_bytes reads a length-prefixed bytes value at the current
// position, validates the zero right-padding, advances past the padded value
// and returns a borrowed slice into data.
@(require_results)
word_reader_bytes :: #force_inline proc(r: ^Word_Reader) -> ([]u8, Error) {
	pos := r.pos
	p, werr := word_window(r.data, pos)
	if werr != .None {
		return nil, werr
	}
	// p addresses 32 bytes from word_window; length must fit u64 (top 24
	// bytes zero) with the low 8 bytes big-endian; data alive; any alignment.
	if intrinsics.unaligned_load((^u64)(p)) != 0 ||
		intrinsics.unaligned_load((^u64)(p + 8)) != 0 ||
		intrinsics.unaligned_load((^u64)(p + 16)) != 0 {
		return nil, .Invalid_Length
	}
	n64 := math_bits.from_be_u64(intrinsics.unaligned_load((^u64)(p + 24)))
	body_start := pos + WORD_BYTES
	remaining := len(r.data) - body_start
	if n64 > u64(remaining) {
		return nil, .Input_Too_Short
	}
	n := int(n64)
	padded64 := ((n64 + u64(WORD_BYTES - 1)) / u64(WORD_BYTES)) * u64(WORD_BYTES)
	if padded64 > u64(remaining) {
		return nil, .Input_Too_Short
	}
	padded := int(padded64)
	if !bytes_all_zero(r.data[body_start + n:body_start + padded]) {
		return nil, .Invalid_Padding
	}
	r.pos = body_start + padded
	return r.data[body_start:body_start + n], .None
}

// word_reader_string reads a length-prefixed string value and returns a
// borrowed string into data. No UTF-8 validation is performed, matching the
// Abi_Value decoder.
@(require_results)
word_reader_string :: #force_inline proc(r: ^Word_Reader) -> (string, Error) {
	raw, err := word_reader_bytes(r)
	if err != .None {
		return "", err
	}
	return string(raw), .None
}

// word_reader_bool reads a canonical bool word: bytes 0..30 zero, last byte 0/1.
@(require_results)
word_reader_bool :: #force_inline proc(r: ^Word_Reader) -> (bool, Error) {
	p, werr := word_window(r.data, r.pos)
	if werr != .None {
		return false, werr
	}
	// p addresses 32 bytes from word_window; top 24 zero, low u64 big-endian.
	if intrinsics.unaligned_load((^u64)(p)) != 0 ||
		intrinsics.unaligned_load((^u64)(p + 8)) != 0 ||
		intrinsics.unaligned_load((^u64)(p + 16)) != 0 {
		return false, .Invalid_Padding
	}
	tail := math_bits.from_be_u64(intrinsics.unaligned_load((^u64)(p + 24)))
	r.pos += WORD_BYTES
	if tail >> 8 != 0 {
		return false, .Invalid_Padding
	}
	last := u8(tail)
	if last > 1 {
		return false, .Invalid_Bool
	}
	return last == 1, .None
}

// word_high_all_ones reports whether the top unused bytes are all 0xff.
@(private, require_results)
word_high_all_ones :: #force_inline proc(u: types.U256, unused: int) -> bool {
	not_u := types.U256{limbs = {
		~u.limbs[0],
		~u.limbs[1],
		~u.limbs[2],
		~u.limbs[3],
	}}
	return word_high_zero(not_u, unused)
}

// word_reader_int reads one intN word and validates its sign extension.
@(require_results)
word_reader_int :: #force_inline proc(r: ^Word_Reader, bits: u16) -> (types.I256, Error) {
	if bits < 8 || bits > 256 || bits % 8 != 0 {
		return {}, .Invalid_Type
	}
	p, werr := word_window(r.data, r.pos)
	if werr != .None {
		return {}, werr
	}
	// p addresses 32 bytes from word_window; load four big-endian limbs.
	u := types.U256{limbs = {
		math_bits.from_be_u64(intrinsics.unaligned_load((^u64)(p + 24))),
		math_bits.from_be_u64(intrinsics.unaligned_load((^u64)(p + 16))),
		math_bits.from_be_u64(intrinsics.unaligned_load((^u64)(p + 8))),
		math_bits.from_be_u64(intrinsics.unaligned_load((^u64)(p))),
	}}
	r.pos += WORD_BYTES
	if bits < 256 {
		low_idx := WORD_BYTES - int(bits) / 8
		sign_byte := intrinsics.unaligned_load((^u8)(p + uintptr(low_idx)))
		unused := low_idx
		if sign_byte & 0x80 != 0 {
			if !word_high_all_ones(u, unused) {
				return {}, .Invalid_Padding
			}
		} else if !word_high_zero(u, unused) {
			return {}, .Invalid_Padding
		}
	}
	return types.I256{limbs = u.limbs}, .None
}

// word_low_zero reports whether the last tail bytes (low bytes) are zero.
@(private, require_results)
word_low_zero :: #force_inline proc(u: types.U256, tail: int) -> bool {
	if tail <= 0 {
		return true
	}
	if tail <= 8 {
		return (u.limbs[0] << uint(64 - tail * 8)) == 0
	}
	if u.limbs[0] != 0 {
		return false
	}
	if tail <= 16 {
		return (u.limbs[1] << uint(128 - tail * 8)) == 0
	}
	if u.limbs[1] != 0 {
		return false
	}
	if tail <= 24 {
		return (u.limbs[2] << uint(192 - tail * 8)) == 0
	}
	if u.limbs[2] != 0 {
		return false
	}
	return (u.limbs[3] << uint(256 - tail * 8)) == 0
}

// word_reader_fixed_bytes reads one bytesN word (1..32 bytes) with zero padding.
@(require_results)
word_reader_fixed_bytes :: #force_inline proc(r: ^Word_Reader, $N: int) -> ([N]u8, Error) {
	if N < 1 || N > WORD_BYTES {
		return {}, .Invalid_Type
	}
	p, werr := word_window(r.data, r.pos)
	if werr != .None {
		return {}, werr
	}
	// p addresses 32 bytes from word_window; N <= 32; unaligned loads are safe.
	if N == WORD_BYTES {
		value := (^[N]u8)(p)^
		r.pos += WORD_BYTES
		return value, .None
	}
	u := types.U256{limbs = {
		math_bits.from_be_u64(intrinsics.unaligned_load((^u64)(p + 24))),
		math_bits.from_be_u64(intrinsics.unaligned_load((^u64)(p + 16))),
		math_bits.from_be_u64(intrinsics.unaligned_load((^u64)(p + 8))),
		math_bits.from_be_u64(intrinsics.unaligned_load((^u64)(p))),
	}}
	r.pos += WORD_BYTES
	if !word_low_zero(u, WORD_BYTES - N) {
		return {}, .Invalid_Padding
	}
	value := (^[N]u8)(p)^
	return value, .None
}
