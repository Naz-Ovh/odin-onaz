package types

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

// pow10_u256 returns 10^decimals for decimals <= 77.
@(require_results)
pow10_u256 :: proc(decimals: u8) -> (U256, Error) {
	if decimals > 77 {
		return {}, .Overflow
	}
	r := U256{limbs = {1, 0, 0, 0}}
	for _ in 0 ..< int(decimals) {
		nr, err := u256_mul_u64_checked(r, 10)
		if err != .None {
			return {}, err
		}
		r = nr
	}
	return r, .None
}

// --- Hex parsing / formatting ---

// u256_parse_hex_digits parses a non-empty run of hex digits without a prefix.
@(private, require_results)
u256_parse_hex_digits :: proc(t: string) -> (U256, Error) {
	if len(t) == 0 {
		return {}, .Invalid_Hex
	}
	v: U256
	for i in 0 ..< len(t) {
		nib, ok := hex_nibble(t[i])
		if !ok {
			return {}, .Invalid_Hex
		}
		if v.limbs[3] >> 60 != 0 {
			return {}, .Overflow
		}
		v = u256_shl(v, 4)
		v.limbs[0] |= u64(nib)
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
// "0x0" for zero, otherwise "0x" plus hex with no leading zeros.
@(require_results)
u256_to_quantity_hex_buf :: proc(v: U256, buf: []u8) -> (string, Error) {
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
	be := u256_to_be_bytes(v)
	enc: [64]u8
	_, eerr := hex_encode_buf(be[32 - trimmed:], enc[:2 * trimmed])
	if eerr != .None {
		return "", eerr
	}
	// Minimal form drops a leading zero nibble (e.g. 0xff, not 0x0ff).
	skip := 0
	if enc[0] == '0' {
		skip = 1
	}
	need := 2 + 2 * trimmed - skip
	if len(buf) < need {
		return "", .Buffer_Too_Small
	}
	buf[0] = '0'
	buf[1] = 'x'
	for i in 0 ..< 2 * trimmed - skip {
		buf[2 + i] = enc[skip + i]
	}
	return string(buf[:need]), .None
}

// u256_to_hex_string is the allocating form of u256_to_hex_buf
// (full 64-digit form). Returns "" on allocation failure.
@(require_results)
u256_to_hex_string :: proc(v: U256, allocator := context.allocator) -> string {
	buf: [66]u8
	s, _ := u256_to_hex_buf(v, buf[:])
	return alloc_string_copy(s, allocator)
}

// --- Decimal parsing / formatting ---

DEC_CHUNK :: u64(0x8AC7_2304_89E8_0000) // 10^19, largest power fitting u64 paired chunks

// u256_from_dec parses a decimal string (optional leading '+').
// Empty input, signs other than '+', and non-digits are
// .Invalid_Decimal; overflow is .Overflow.
@(require_results)
u256_from_dec :: proc(s: string) -> (U256, Error) {
	t := s
	if len(t) > 0 && t[0] == '+' {
		t = t[1:]
	}
	if len(t) == 0 {
		return {}, .Invalid_Decimal
	}
	v: U256
	for i in 0 ..< len(t) {
		c := t[i]
		if c < '0' || c > '9' {
			return {}, .Invalid_Decimal
		}
		nv, err := u256_mul_add_small(v, 10, u64(c - '0'))
		if err != .None {
			return {}, err
		}
		v = nv
	}
	return v, .None
}

// write_u64_dec writes v in decimal at dst start; len(dst) must be >= 20.
write_u64_dec :: proc(dst: []u8, v_in: u64) -> int {
	tmp: [20]u8
	v := v_in
	n := 0
	if v == 0 {
		dst[0] = '0'
		return 1
	}
	for v > 0 {
		tmp[n] = u8('0' + v % 10)
		v /= 10
		n += 1
	}
	for i in 0 ..< n {
		dst[i] = tmp[n - 1 - i]
	}
	return n
}

// write_u64_padded19 writes exactly 19 decimal digits (zero padded).
write_u64_padded19 :: proc(dst: []u8, v_in: u64) {
	v := v_in
	for i := 18; i >= 0; i -= 1 {
		dst[i] = u8('0' + v % 10)
		v /= 10
	}
}

// u256_to_dec_buf writes the decimal form of v into buf (needs up to
// 78 bytes). Conversion is chunked by 10^19, so it costs at most five
// single-limb divisions.
@(require_results)
u256_to_dec_buf :: proc(v: U256, buf: []u8) -> (string, Error) {
	if u256_is_zero(v) {
		if len(buf) < 1 {
			return "", .Buffer_Too_Small
		}
		buf[0] = '0'
		return string(buf[:1]), .None
	}
	chunks: [5]u64
	n := 0
	x := v
	for !u256_is_zero(x) {
		q, r := u256_div_rem_u64(x, DEC_CHUNK)
		chunks[n] = r.limbs[0]
		n += 1
		x = q
	}
	tmp: [20]u8
	need := write_u64_dec(tmp[:], u64(chunks[n - 1])) + 19 * (n - 1)
	if len(buf) < need {
		return "", .Buffer_Too_Small
	}
	pos := write_u64_dec(buf, u64(chunks[n - 1]))
	for i := n - 2; i >= 0; i -= 1 {
		write_u64_padded19(buf[pos:], u64(chunks[i]))
		pos += 19
	}
	return string(buf[:pos]), .None
}

// u256_to_dec_string is the allocating form of u256_to_dec_buf.
// Returns "" on allocation failure.
@(require_results)
u256_to_dec_string :: proc(v: U256, allocator := context.allocator) -> string {
	buf: [78]u8
	s, _ := u256_to_dec_buf(v, buf[:])
	return alloc_string_copy(s, allocator)
}

// --- Ether units ---

// parse_units parses a human decimal amount (for example "1.5") scaled
// by 10^decimals. At most one '.' is allowed; the integer or fraction
// part may be empty but at least one digit is required. A fraction
// longer than decimals is .Invalid_Decimal (strict, even for trailing
// zeros). decimals > 77 is .Overflow. Negative amounts are rejected.
@(require_results)
parse_units :: proc(s: string, decimals: u8) -> (U256, Error) {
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
	int_part := s
	frac_part := ""
	if dot >= 0 {
		int_part = s[:dot]
		frac_part = s[dot + 1:]
	}
	if int(decimals) < len(frac_part) {
		return {}, .Invalid_Decimal
	}
	value: U256
	if len(int_part) > 0 {
		iv, err := u256_from_dec(int_part)
		if err != .None {
			return {}, err
		}
		value = iv
	}
	scale, serr := pow10_u256(decimals)
	if serr != .None {
		return {}, serr
	}
	scaled, merr := u256_checked_mul(value, scale)
	if merr != .None {
		return {}, merr
	}
	value = scaled
	if len(frac_part) > 0 {
		frac_val: U256
		for i in 0 ..< len(frac_part) {
			nv, ferr := u256_mul_add_small(frac_val, 10, u64(frac_part[i] - '0'))
			if ferr != .None {
				return {}, ferr
			}
			frac_val = nv
		}
		fscale, ferr2 := pow10_u256(decimals - u8(len(frac_part)))
		if ferr2 != .None {
			return {}, ferr2
		}
		fscaled, merr2 := u256_checked_mul(frac_val, fscale)
		if merr2 != .None {
			return {}, merr2
		}
		total, aerr := u256_checked_add(value, fscaled)
		if aerr != .None {
			return {}, aerr
		}
		value = total
	}
	return value, .None
}

// format_units_buf renders v scaled down by 10^decimals: integer part,
// '.', fraction with trailing zeros trimmed (keeping one digit).
// decimals == 0 renders a plain integer. decimals > 77 is .Overflow.
@(require_results)
format_units_buf :: proc(v: U256, decimals: u8, buf: []u8) -> (string, Error) {
	if decimals > 77 {
		return "", .Overflow
	}
	dec: [78]u8
	ds, _ := u256_to_dec_buf(v, dec[:])
	d := int(decimals)
	if d == 0 {
		if len(buf) < len(ds) {
			return "", .Buffer_Too_Small
		}
		for i in 0 ..< len(ds) {
			buf[i] = ds[i]
		}
		return string(buf[:len(ds)]), .None
	}
	frac: [77]u8
	flen := 0
	int_len := len(ds) - d
	if int_len > 0 {
		for i in 0 ..< d {
			frac[i] = ds[int_len + i]
		}
		flen = d
	} else {
		for i in 0 ..< d - len(ds) {
			frac[i] = '0'
			flen += 1
		}
		for i in 0 ..< len(ds) {
			frac[flen + i] = ds[i]
			flen += 1
		}
	}
	for flen > 1 && frac[flen - 1] == '0' {
		flen -= 1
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
		for i in 0 ..< int_len {
			buf[pos + i] = ds[i]
		}
		pos += int_len
	} else {
		buf[pos] = '0'
		pos += 1
	}
	buf[pos] = '.'
	pos += 1
	for i in 0 ..< flen {
		buf[pos + i] = frac[i]
	}
	pos += flen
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
