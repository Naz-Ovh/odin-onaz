package types

// Differential tests against the pre-optimisation implementations, kept here only as an oracle.
@(private)
old_hex_encode_buf :: proc(src: []u8, dst: []u8) -> (n: int, err: Error) {
	if len(dst) < 2 * len(src) {
		return 0, .Buffer_Too_Small
	}
	digits := HEX_DIGITS_LOWER
	for i in 0 ..< len(src) {
		dst[2 * i] = digits[src[i] >> 4]
		dst[2 * i + 1] = digits[src[i] & 0x0F]
	}
	return 2 * len(src), .None
}
@(private)
old_hex_decode_buf :: proc(src: string, dst: []u8) -> (n: int, err: Error) {
	if len(src) % 2 != 0 {
		return 0, .Invalid_Length
	}
	if len(dst) != len(src) / 2 {
		return 0, .Invalid_Length
	}
	for i in 0 ..< len(dst) {
		hi, ok_hi := hex_nibble(src[2 * i])
		lo, ok_lo := hex_nibble(src[2 * i + 1])
		if !ok_hi || !ok_lo {
			return 0, .Invalid_Hex
		}
		dst[i] = (hi << 4) | lo
	}
	return len(dst), .None
}
@(private)
old_checksum_hex :: proc(addr: Address, out: ^[40]u8) {
	aa := addr
	lower: [40]u8
	old_hex_encode_buf(aa[:], lower[:])
	h := keccak256(lower[:])
	for i in 0 ..< 40 {
		c := lower[i]
		nib := h[i / 2] >> 4
		if i % 2 == 1 {
			nib = h[i / 2] & 0x0F
		}
		if hex_is_alpha(c) && nib >= 8 {
			out[i] = c - 'a' + 'A'
		} else {
			out[i] = c
		}
	}
}
@(private)
old_address_from_hex :: proc(s: string) -> (Address, Error) {
	hexpart := strip_hex_prefix(s)
	if len(hexpart) != 40 {
		return {}, .Invalid_Length
	}
	addr: Address
	_, err := old_hex_decode_buf(hexpart, addr[:])
	if err != .None {
		return {}, err
	}
	has_lower := false
	has_upper := false
	for i in 0 ..< 40 {
		c := hexpart[i]
		if c >= 'a' && c <= 'f' {
			has_lower = true
		} else if c >= 'A' && c <= 'F' {
			has_upper = true
		}
	}
	if has_lower && has_upper {
		want: [40]u8
		old_checksum_hex(addr, &want)
		if string(want[:]) != hexpart {
			return {}, .Invalid_Checksum
		}
	}
	return addr, .None
}
@(private)
old_address_from_hex_eip55 :: proc(s: string) -> (Address, Error) {
	hexpart := strip_hex_prefix(s)
	if len(hexpart) != 40 {
		return {}, .Invalid_Length
	}
	addr: Address
	_, err := old_hex_decode_buf(hexpart, addr[:])
	if err != .None {
		return {}, err
	}
	want: [40]u8
	old_checksum_hex(addr, &want)
	if string(want[:]) != hexpart {
		return {}, .Invalid_Checksum
	}
	return addr, .None
}
@(private)
old_u256_parse_hex_digits :: proc(t: string) -> (U256, Error) {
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
@(private)
old_u256_from_hex :: proc(s: string) -> (U256, Error) {
	return old_u256_parse_hex_digits(strip_hex_prefix(s))
}
@(private)
old_u256_from_quantity_hex :: proc(s: string) -> (U256, Error) {
	if len(s) < 3 || s[0] != '0' || (s[1] != 'x' && s[1] != 'X') {
		return {}, .Invalid_Hex
	}
	t := s[2:]
	if len(t) > 1 && t[0] == '0' {
		return {}, .Invalid_Hex
	}
	return old_u256_parse_hex_digits(t)
}
@(private)
old_u256_to_quantity_hex_buf :: proc(v: U256, buf: []u8) -> (string, Error) {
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
	old_hex_encode_buf(be[32 - trimmed:], enc[:2 * trimmed])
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
@(private)
old_u256_from_dec :: proc(s: string) -> (U256, Error) {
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
@(private)
old_write_u64_dec :: proc(dst: []u8, v_in: u64) -> int {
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
@(private)
old_write_u64_padded19 :: proc(dst: []u8, v_in: u64) {
	v := v_in
	for i := 18; i >= 0; i -= 1 {
		dst[i] = u8('0' + v % 10)
		v /= 10
	}
}
@(private)
old_u256_to_dec_buf :: proc(v: U256, buf: []u8) -> (string, Error) {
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
	need := old_write_u64_dec(tmp[:], u64(chunks[n - 1])) + 19 * (n - 1)
	if len(buf) < need {
		return "", .Buffer_Too_Small
	}
	pos := old_write_u64_dec(buf, u64(chunks[n - 1]))
	for i := n - 2; i >= 0; i -= 1 {
		old_write_u64_padded19(buf[pos:], u64(chunks[i]))
		pos += 19
	}
	return string(buf[:pos]), .None
}
@(private)
next_rand :: proc(state: ^u64) -> u64 {
	state^ = state^ * 6364136223846793005 + 1442695040888963407
	return state^ >> 11
}

@(private)
old_pow10_u256 :: proc(decimals: u8) -> (U256, Error) {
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

@(private)
old_parse_units :: proc(s: string, decimals: u8) -> (U256, Error) {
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
		iv, err := old_u256_from_dec(int_part)
		if err != .None {
			return {}, err
		}
		value = iv
	}
	scale, serr := old_pow10_u256(decimals)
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
		fscale, ferr2 := old_pow10_u256(decimals - u8(len(frac_part)))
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

@(private)
old_format_units_buf :: proc(v: U256, decimals: u8, buf: []u8) -> (string, Error) {
	if decimals > 77 {
		return "", .Overflow
	}
	dec: [78]u8
	ds, _ := old_u256_to_dec_buf(v, dec[:])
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
		copy(frac[flen:], ds)
		flen += len(ds)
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
