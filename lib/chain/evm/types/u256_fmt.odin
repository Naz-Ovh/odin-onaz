package types

import "core:encoding/endian"
import "core:strings"

// alloc_string_copy clones s with allocator ("" on allocation failure).
// Shared by the allocating *_string wrappers in this package.
alloc_string_copy :: proc(s: string, allocator := context.allocator) -> string {
	cloned := strings.clone(s, allocator)
	return cloned
}

// --- Small-operand helpers (parsing hot paths) ---

@(require_results)
u256_mul_u64_checked :: proc(v: U256, m: u64) -> (U256, Error) {
	r: U256
	carry: u128
	for i in 0 ..< 4 {
		t := u128(v.limbs[i]) * u128(m) + carry
		r.limbs[i] = u64(t)
		carry = t >> 64
	}
	if carry != 0 {
		return r, .Overflow
	}
	return r, .None
}

@(require_results)
u256_mul_add_small :: proc(v: U256, mul: u64, add: u64) -> (U256, Error) {
	r, err := u256_mul_u64_checked(v, mul)
	if err != .None {
		return r, err
	}
	return u256_checked_add(r, u256_from_u64(add))
}

// pow10_u256 returns 10^decimals for decimals <= 77, building it from
// 10^19 chunks and the u64 power table instead of 77 per-digit multiplies.
@(require_results)
pow10_u256 :: proc(decimals: u8) -> (U256, Error) {
	if decimals > 77 {
		return {}, .Overflow
	}
	r := U256{limbs = {1, 0, 0, 0}}
	d := int(decimals)
	for d >= 19 {
		nr, err := u256_mul_u64_checked(r, DEC_CHUNK)
		if err != .None {
			return {}, err
		}
		r = nr
		d -= 19
	}
	if d > 0 {
		nr, err := u256_mul_u64_checked(r, dec_pow10[d])
		if err != .None {
			return {}, err
		}
		r = nr
	}
	return r, .None
}

// --- Hex parsing / formatting ---

// u256_parse_hex_digits parses a non-empty run of hex digits without a prefix.
// #no_bounds_check proof: len(t) is checked non-zero; the overflow scan only
// indexes i < len(t); the packing loop takes min(16, pos) digits ending at
// pos <= len(t), so lo+k stays in [0, len(t)).
@(private, require_results)
u256_parse_hex_digits :: proc(t: string) -> (U256, Error) #no_bounds_check {
	if len(t) == 0 {
		return {}, .Invalid_Hex
	}
	check_invalid := len(t) <= 64
	if !check_invalid {
		// Longer input can overflow: validate left-to-right with the same
		// error precedence as the per-digit parser (Invalid_Hex before
		// Overflow, leading zeros ignored, overflow on the 65th significant
		// digit whether or not later bytes are valid).
		started := false
		sig := 0
		for i in 0 ..< len(t) {
			e := hex_decode_table[t[i]]
			if e & 0x80 != 0 {
				return {}, .Invalid_Hex
			}
			if !started {
				if e & 0x0F == 0 {
					continue
				}
				started = true
				sig = 1
			} else {
				sig += 1
				if sig > 64 {
					return {}, .Overflow
				}
			}
		}
		if !started {
			return {}, .None
		}
	}
	v: U256
	pos := len(t)
	for limb_i in 0 ..< 4 {
		if pos <= 0 {
			break
		}
		take := 16
		if pos < take {
			take = pos
		}
		lo := pos - take
		val: u64
		for k in 0 ..< take {
			e := hex_decode_table[t[lo + k]]
			if check_invalid && e & 0x80 != 0 {
				return {}, .Invalid_Hex
			}
			val = (val << 4) | u64(e & 0x0F)
		}
		v.limbs[limb_i] = val
		pos = lo
	}
	return v, .None
}

// u256_from_hex parses hex with an optional 0x/0X prefix. Empty input,
// a bare prefix, and non-hex digits are .Invalid_Hex; values above
// 2^256-1 are .Overflow. Leading zeros are accepted.
@(require_results)
u256_from_hex :: proc(s: string) -> (U256, Error) {
	return u256_parse_hex_digits(strip_hex_prefix(s))
}

// u256_from_quantity_hex parses an Ethereum JSON-RPC QUANTITY: a
// mandatory 0x prefix, at least one digit, and no leading zeros
// ("0x0" is valid, "0x01" and "0x" are not).
@(require_results)
u256_from_quantity_hex :: proc(s: string) -> (U256, Error) {
	if len(s) < 3 || s[0] != '0' || (s[1] != 'x' && s[1] != 'X') {
		return {}, .Invalid_Hex
	}
	t := s[2:]
	if len(t) > 1 && t[0] == '0' {
		return {}, .Invalid_Hex
	}
	return u256_parse_hex_digits(t)
}

// u256_to_hex_buf writes "0x" plus the full 64 lowercase hex digits
// into buf (needs 66 bytes).
@(require_results)
u256_to_hex_buf :: proc(v: U256, buf: []u8) -> (string, Error) {
	if len(buf) < 66 {
		return "", .Buffer_Too_Small
	}
	buf[0] = '0'
	buf[1] = 'x'
	be := u256_to_be_bytes(v)
	_, err := hex_encode_buf(be[:], buf[2:66])
	if err != .None {
		return "", err
	}
	return string(buf[:66]), .None
}

// u256_to_quantity_hex_buf writes the minimal JSON-RPC QUANTITY form:
// "0x0" for zero, otherwise "0x" plus hex with no leading zeros. It
// writes straight into buf with no scratch copy and leaves buf untouched
// when it is too small.
@(require_results)
u256_to_quantity_hex_buf :: proc(v: U256, buf: []u8) -> (string, Error) #no_bounds_check {
	trimmed := u256_be_trimmed_len(v)
	if trimmed == 0 {
		if len(buf) < 3 {
			return "", .Buffer_Too_Small
		}
		buf[0] = '0'
		buf[1] = 'x'
		buf[2] = '0'
		return string(buf[:3]), .None
	}
	// #no_bounds_check proof: trimmed is 1..32, so bit is at most 248 and
	// lies in one of the four 64-bit limbs; after the need check every
	// write is inside buf[:need], and lower byte pairs use the 2-byte
	// table store at 2..need-1 only.
	top_bit := u32((trimmed - 1) * 8)
	top_byte := u8(v.limbs[top_bit >> 6] >> (top_bit & 63))
	skip := 0
	if top_byte >> 4 == 0 {
		skip = 1
	}
	need := 2 + 2 * trimmed - skip
	if len(buf) < need {
		return "", .Buffer_Too_Small
	}
	digits := HEX_DIGITS_LOWER
	buf[0] = '0'
	buf[1] = 'x'
	pos := 2
	if skip == 0 {
		buf[pos] = digits[top_byte >> 4]
		pos += 1
	}
	buf[pos] = digits[top_byte & 0x0F]
	pos += 1
	i := trimmed - 2
	for i >= 0 {
		bit := u32(i * 8)
		b := u8(v.limbs[bit >> 6] >> (bit & 63))
		endian.unchecked_put_u16le(buf[pos:], hex_pair_table[b])
		pos += 2
		i -= 1
	}
	return string(buf[:pos]), .None
}

// u256_to_hex_string is the allocating form of u256_to_hex_buf
// (full 64-digit form). Returns "" on allocation failure.
@(require_results)
u256_to_hex_string :: proc(v: U256, allocator := context.allocator) -> string {
	buf: [66]u8
	s, _ := u256_to_hex_buf(v, buf[:])
	return alloc_string_copy(s, allocator)
}

// --- Ether units ---

// parse_units parses a human decimal amount (for example "1.5") scaled
// by 10^decimals. At most one '.' is allowed; the integer or fraction
// part may be empty but at least one digit is required. A fraction
// longer than decimals is .Invalid_Decimal (strict, even for trailing
// zeros). decimals > 77 is .Overflow. Negative amounts are rejected.
// The validated digits are parsed once in 19-digit chunks and scaled once
// by pow10_u256 instead of parsing the two parts separately.
// #no_bounds_check proof: every indexed loop runs i in 0..<len(s), dot is
// in 0..<len(s) or -1, first_len is 1..=19 for dec_pow10, and chunk_len
// tracks complete chunks inside s.
@(require_results)
parse_units :: proc(s: string, decimals: u8) -> (U256, Error) #no_bounds_check {
	if decimals > 77 {
		return {}, .Overflow
	}
	if len(s) == 0 {
		return {}, .Invalid_Decimal
	}
	dot := -1
	digits := 0
	for i in 0 ..< len(s) {
		c := s[i]
		if c == '.' {
			if dot >= 0 {
				return {}, .Invalid_Decimal
			}
			dot = i
			continue
		}
		if c < '0' || c > '9' {
			return {}, .Invalid_Decimal
		}
		digits += 1
	}
	if digits == 0 {
		return {}, .Invalid_Decimal
	}
	frac_len := 0
	if dot >= 0 {
		frac_len = len(s) - dot - 1
	}
	if int(decimals) < frac_len {
		return {}, .Invalid_Decimal
	}
	first_len := digits % 19
	if first_len == 0 {
		first_len = 19
	}
	value: U256
	chunk: u64
	chunk_len := 0
	mul := dec_pow10[first_len]
	target := first_len
	for i in 0 ..< len(s) {
		if i == dot {
			continue
		}
		chunk = chunk * 10 + u64(s[i] - '0')
		chunk_len += 1
		if chunk_len == target {
			nv, err := u256_dec_mul_add(value, mul, chunk)
			if err != .None {
				return {}, err
			}
			value = nv
			chunk = 0
			chunk_len = 0
			target = 19
			mul = DEC_CHUNK
		}
	}
	scale_exp := int(decimals) - frac_len
	if scale_exp == 0 {
		return value, .None
	}
	scale, serr := pow10_u256(u8(scale_exp))
	if serr != .None {
		return {}, serr
	}
	scaled, merr := u256_checked_mul(value, scale)
	if merr != .None {
		return {}, merr
	}
	return scaled, .None
}

// format_units_buf renders v scaled down by 10^decimals: integer part,
// '.', fraction with trailing zeros trimmed (keeping one digit).
// decimals == 0 renders a plain integer. decimals > 77 is .Overflow.
// It writes into buf directly instead of building a separate frac array.
@(require_results)
format_units_buf :: proc(v: U256, decimals: u8, buf: []u8) -> (string, Error) {
	if decimals > 77 {
		return "", .Overflow
	}
	if decimals == 0 {
		return u256_to_dec_buf(v, buf)
	}
	dec: [78]u8
	ds, _ := u256_to_dec_buf(v, dec[:])
	d := int(decimals)
	n := len(ds)
	int_len := n - d
	zeros := 0
	frac_start := 0
	if n > d {
		frac_start = n - d
	} else {
		zeros = d - n
	}
	flen := d
	if n == 1 && ds[0] == '0' {
		flen = 1
	} else {
		for flen > 1 && ds[frac_start + flen - zeros - 1] == '0' {
			flen -= 1
		}
	}
	shown_int := int_len
	if shown_int < 1 {
		shown_int = 1
	}
	total := shown_int + 1 + flen
	if len(buf) < total {
		return "", .Buffer_Too_Small
	}
	pos := 0
	if int_len > 0 {
		copy(buf[:int_len], ds[:int_len])
		pos = int_len
	} else {
		buf[0] = '0'
		pos = 1
	}
	buf[pos] = '.'
	pos += 1
	take_zeros := zeros
	if take_zeros > flen {
		take_zeros = flen
	}
	for i in 0 ..< take_zeros {
		buf[pos + i] = '0'
	}
	pos += take_zeros
	remain := flen - take_zeros
	if remain > 0 {
		copy(buf[pos:pos + remain], ds[frac_start:frac_start + remain])
		pos += remain
	}
	return string(buf[:pos]), .None
}

// format_units is the allocating form of format_units_buf.
// Returns "" on allocation failure or error.
@(require_results)
format_units :: proc(v: U256, decimals: u8, allocator := context.allocator) -> string {
	buf: [160]u8
	s, err := format_units_buf(v, decimals, buf[:])
	if err != .None {
		return ""
	}
	return alloc_string_copy(s, allocator)
}
