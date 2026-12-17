// Bitcoin-alphabet Base58 encoding and decoding.
//
// The conversion works on little-endian u32 limbs: encoding repeatedly
// divides the limb array by 58^5 (five digits at a time, u64 carries) and
// decoding multiplies limbs by 58^5 chunks, so no byte-wise bignum loop is
// used on the data. Leading zero bytes encode to leading '1' characters
// exactly, and vice versa. The allocating entry points are the high-level
// API; encode_into/decode_into are the zero-persistent-allocation building
// blocks (scratch space comes from context.temp_allocator and is wiped).
package base58

import "core:mem"

// Error is the result code of every fallible Base58 operation. None (the
// zero value) means success.
Error :: enum {
	None,
	Invalid_Character,
	Buffer_Too_Small,
	Invalid_Checksum,
	Invalid_Length,
	Alloc_Failed,
}

ALPHABET :: "123456789ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz"

// CHUNK_BASE is 58^5, the largest power of 58 that keeps a u32 limb times
// the base inside a u64.
CHUNK_BASE :: u64(656356768)

// encoded_len_max returns an upper bound on the encoded length (in
// characters) of data_len bytes. It is a safe bound, never below the exact
// encoded length; use encode_into to learn the exact length of a value.
@(require_results)
encoded_len_max :: proc(data_len: int) -> int {
	if data_len <= 0 {
		return 0
	}
	return int((i128(data_len) * 11) / 8) + 1
}

// decoded_len_max returns an upper bound on the decoded length (in bytes)
// of an encoded string of s_len characters. The bound is s_len itself:
// each leading '1' decodes to a whole zero byte, and the remaining value
// needs at most that many bytes again.
@(require_results)
decoded_len_max :: proc(s_len: int) -> int {
	if s_len <= 0 {
		return 0
	}
	return s_len
}

// decode_char maps one Base58 character to its value 0..57.
@(private = "package", require_results)
decode_char :: proc "contextless" (c: u8) -> (value: u8, ok: bool) {
	if c >= '1' && c <= '9' {
		return c - '1', true
	}
	if c >= 'A' && c <= 'H' {
		return 9 + (c - 'A'), true
	}
	if c >= 'J' && c <= 'N' {
		return 17 + (c - 'J'), true
	}
	if c >= 'P' && c <= 'Z' {
		return 22 + (c - 'P'), true
	}
	if c >= 'a' && c <= 'k' {
		return 33 + (c - 'a'), true
	}
	if c >= 'm' && c <= 'z' {
		return 44 + (c - 'm'), true
	}
	return 0, false
}

// count_leading_zero_bytes returns the number of leading 0x00 bytes.
@(private = "package", require_results)
count_leading_zero_bytes :: proc "contextless" (data: []u8) -> int {
	n := 0
	for n < len(data) && data[n] == 0 {
		n += 1
	}
	return n
}

// count_leading_ones returns the number of leading '1' characters.
@(private = "package", require_results)
count_leading_ones :: proc "contextless" (s: string) -> int {
	n := 0
	for n < len(s) && s[n] == '1' {
		n += 1
	}
	return n
}

// encode_into writes the Base58 encoding of data into dst and returns the
// number of characters written. dst must hold at least the exact encoded
// length (.Buffer_Too_Small otherwise, and dst is left untouched). Scratch
// limbs and digits are taken from context.temp_allocator and wiped before
// returning; no persistent allocation is made.
@(require_results)
encode_into :: proc(dst: []u8, data: []u8) -> (n: int, err: Error) {
	if len(data) == 0 {
		return 0, .None
	}
	zeros := count_leading_zero_bytes(data)
	if zeros == len(data) {
		if len(dst) < zeros {
			return 0, .Buffer_Too_Small
		}
		for i in 0 ..< zeros {
			dst[i] = '1'
		}
		return zeros, .None
	}
	body := data[zeros:]
	limb_count := (len(body) + 3) / 4
	limbs := make([]u32, limb_count, context.temp_allocator)
	if len(limbs) == 0 {
		return 0, .Alloc_Failed
	}
	defer mem.zero(raw_data(limbs), len(limbs) * size_of(u32))
	for i in 0 ..< len(body) {
		from_end := len(body) - 1 - i
		limbs[from_end / 4] |= u32(body[i]) << u32((from_end % 4) * 8)
	}
	// One extra chunk of headroom: digits are produced five at a time.
	digits := make([]u8, encoded_len_max(len(body)) + 5, context.temp_allocator)
	if len(digits) == 0 {
		return 0, .Alloc_Failed
	}
	defer mem.zero(raw_data(digits), len(digits))
	active := limb_count
	for active > 0 && limbs[active - 1] == 0 {
		active -= 1
	}
	alphabet := ALPHABET
	digit_count := 0
	for active > 0 {
		rem: u64 = 0
		for i := active - 1; i >= 0; i -= 1 {
			cur := (rem << 32) | u64(limbs[i])
			limbs[i] = u32(cur / CHUNK_BASE)
			rem = cur % CHUNK_BASE
		}
		for active > 0 && limbs[active - 1] == 0 {
			active -= 1
		}
		for _ in 0 ..< 5 {
			digits[digit_count] = alphabet[rem % 58]
			rem /= 58
			digit_count += 1
		}
	}
	for digit_count > 0 && digits[digit_count - 1] == '1' {
		digit_count -= 1
	}
	total := zeros + digit_count
	if len(dst) < total {
		return 0, .Buffer_Too_Small
	}
	for i in 0 ..< zeros {
		dst[i] = '1'
	}
	for i in 0 ..< digit_count {
		dst[zeros + i] = digits[digit_count - 1 - i]
	}
	return total, .None
}

// decode_into decodes the Base58 string s into dst and returns the number
// of bytes written. dst must hold at least the exact decoded length
// (.Buffer_Too_Small otherwise). Any character outside the Bitcoin
// alphabet (including '0', 'O', 'I' and 'l') is .Invalid_Character.
@(require_results)
decode_into :: proc(dst: []u8, s: string) -> (n: int, err: Error) {
	for i in 0 ..< len(s) {
		_, ok := decode_char(s[i])
		if !ok {
			return 0, .Invalid_Character
		}
	}
	zeros := count_leading_ones(s)
	if zeros == len(s) {
		if len(dst) < zeros {
			return 0, .Buffer_Too_Small
		}
		for i in 0 ..< zeros {
			dst[i] = 0
		}
		return zeros, .None
	}
	body_len := len(s) - zeros
	limb_cap := (body_len * 6) / 32 + 2
	limbs := make([]u32, limb_cap, context.temp_allocator)
	if len(limbs) == 0 {
		return 0, .Alloc_Failed
	}
	defer mem.zero(raw_data(limbs), len(limbs) * size_of(u32))
	active := 0
	pos := zeros
	for pos < len(s) {
		chunk_len := len(s) - pos
		if chunk_len > 5 {
			chunk_len = 5
		}
		value: u64 = 0
		mult: u64 = 1
		for j in 0 ..< chunk_len {
			v, _ := decode_char(s[pos + j])
			value = (value * 58) + u64(v)
			mult *= 58
		}
		carry := value
		for i in 0 ..< active {
			cur := (u64(limbs[i]) * mult) + carry
			limbs[i] = u32(cur)
			carry = cur >> 32
		}
		for carry > 0 {
			limbs[active] = u32(carry)
			active += 1
			carry >>= 32
		}
		pos += chunk_len
	}
	for active > 0 && limbs[active - 1] == 0 {
		active -= 1
	}
	byte_len := 0
	if active > 0 {
		top := limbs[active - 1]
		top_bytes := 0
		for top > 0 {
			top_bytes += 1
			top >>= 8
		}
		byte_len = (active - 1) * 4 + top_bytes
	}
	total := zeros + byte_len
	if len(dst) < total {
		return 0, .Buffer_Too_Small
	}
	for i in 0 ..< zeros {
		dst[i] = 0
	}
	for i in 0 ..< byte_len {
		from_start := byte_len - 1 - i
		dst[zeros + i] = u8(limbs[from_start / 4] >> u32((from_start % 4) * 8))
	}
	return total, .None
}

// encode returns the Base58 encoding of data as a newly allocated string
// owned by the caller (free with delete). It returns "" on allocation
// failure. Encoding empty data returns "".
@(require_results)
encode :: proc(data: []u8, allocator := context.allocator) -> string {
	if len(data) == 0 {
		return ""
	}
	buf := make([]u8, encoded_len_max(len(data)), allocator)
	if len(buf) == 0 {
		return ""
	}
	n, err := encode_into(buf, data)
	if err != .None {
		delete(buf, allocator)
		return ""
	}
	return string(buf[:n])
}

// decode returns the bytes encoded by s as a newly allocated slice owned
// by the caller (free with delete). Decoding "" returns an empty slice.
@(require_results)
decode :: proc(s: string, allocator := context.allocator) -> ([]u8, Error) {
	buf := make([]u8, decoded_len_max(len(s)), allocator)
	if len(s) > 0 && len(buf) == 0 {
		return nil, .Alloc_Failed
	}
	n, err := decode_into(buf, s)
	if err != .None {
		delete(buf, allocator)
		return nil, err
	}
	return buf[:n], .None
}
