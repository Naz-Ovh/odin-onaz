package types

// --- Decimal parsing / formatting ---

DEC_CHUNK :: u64(0x8AC7_2304_89E8_0000) // 10^19, largest power fitting u64 paired chunks

// u256_dec_slow_error replays the per-digit parse on a cold invalid-digit
// path so error precedence (Overflow before a later bad digit, or
// Invalid_Decimal otherwise) matches the original implementation.
@(private, require_results)
u256_dec_slow_error :: proc(v_in: U256, t: string) -> Error {
	v := v_in
	for i in 0 ..< len(t) {
		c := t[i]
		if c < '0' || c > '9' {
			return .Invalid_Decimal
		}
		nv, err := u256_mul_add_small(v, 10, u64(c - '0'))
		if err != .None {
			return err
		}
		v = nv
	}
	return .None
}

// u256_dec_mul_add does v*mul + add with a single u128 pass and overflow check.
@(private, require_results)
u256_dec_mul_add :: proc(v: U256, mul, add: u64) -> (r: U256, err: Error) {
	carry := u128(add)
	for i in 0 ..< 4 {
		t := u128(v.limbs[i]) * u128(mul) + carry
		r.limbs[i] = u64(t)
		carry = t >> 64
	}
	if carry != 0 {
		return {}, .Overflow
	}
	return r, .None
}

// u256_from_dec parses a decimal string (optional leading '+').
// Empty input, signs other than '+', and non-digits are
// .Invalid_Decimal; overflow is .Overflow. Digits are accumulated in
// 19-digit chunks (one u128 multiply-add per chunk, no 256-bit division
// and no per-digit full multiply).
@(require_results)
u256_from_dec :: proc(s: string) -> (U256, Error) {
	t := s
	if len(t) > 0 && t[0] == '+' {
		t = t[1:]
	}
	if len(t) == 0 {
		return {}, .Invalid_Decimal
	}
	first_len := len(t) % 19
	if first_len == 0 {
		first_len = 19
	}
	mul: u64 = 1
	for _ in 0 ..< first_len {
		mul *= 10
	}
	v: U256
	i := 0
	for i < len(t) {
		chunk_len := 19
		if i == 0 {
			chunk_len = first_len
		}
		chunk: u64
		for k in 0 ..< chunk_len {
			c := t[i + k]
			if c < '0' || c > '9' {
				return {}, u256_dec_slow_error(v, t[i:])
			}
			chunk = chunk * 10 + u64(c - '0')
		}
		nv, err := u256_dec_mul_add(v, mul, chunk)
		if err != .None {
			return {}, err
		}
		v = nv
		i += chunk_len
		mul = DEC_CHUNK
	}
	return v, .None
}

// dec_digits_u64 returns the decimal digit count of v (1 for zero).
@(private, require_results)
dec_digits_u64 :: proc(v_in: u64) -> int {
	v := v_in
	if v == 0 {
		return 1
	}
	n := 0
	for v > 0 {
		v /= 10
		n += 1
	}
	return n
}

// write_u64_dec writes v in decimal at dst start; len(dst) must be >= 20.
// Digits are written directly into dst from right to left, no scratch copy.
write_u64_dec :: proc(dst: []u8, v_in: u64) -> int {
	if v_in == 0 {
		dst[0] = '0'
		return 1
	}
	n := dec_digits_u64(v_in)
	v := v_in
	i := n
	for i > 0 {
		i -= 1
		dst[i] = u8('0' + v % 10)
		v /= 10
	}
	return n
}

// write_u64_padded19 writes exactly 19 decimal digits (zero padded).
write_u64_padded19 :: proc(dst: []u8, v_in: u64) {
	v := v_in
	i := 19
	for i > 0 {
		i -= 1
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
	need := dec_digits_u64(chunks[n - 1]) + 19 * (n - 1)
	if len(buf) < need {
		return "", .Buffer_Too_Small
	}
	pos := write_u64_dec(buf, chunks[n - 1])
	for i := n - 2; i >= 0; i -= 1 {
		write_u64_padded19(buf[pos:], chunks[i])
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
