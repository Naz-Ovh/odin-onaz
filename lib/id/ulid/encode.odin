// Fast Crockford Base32 ULID formatting and parsing with SIMD fast paths.
package ulid

import "base:intrinsics"
import "core:simd"

@(rodata)
ENCODE_TABLE := [32]u8{
	'0', '1', '2', '3', '4', '5', '6', '7', '8', '9',
	'A', 'B', 'C', 'D', 'E', 'F', 'G', 'H', 'J', 'K',
	'M', 'N', 'P', 'Q', 'R', 'S', 'T', 'V', 'W', 'X',
	'Y', 'Z',
}

@(rodata)
STRICT_LUT := [256]u8{
	255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255,
	255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255,
	255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255,
	0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 255, 255, 255, 255, 255, 255,
	255, 10, 11, 12, 13, 14, 15, 16, 17, 255, 18, 19, 255, 20, 21, 255,
	22, 23, 24, 25, 26, 255, 27, 28, 29, 30, 31, 255, 255, 255, 255, 255,
	255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255,
	255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255,
	255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255,
	255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255,
	255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255,
	255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255,
	255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255,
	255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255,
	255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255,
	255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255,
}

@(rodata)
TOLERANT_LUT := [256]u8{
	255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255,
	255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255,
	255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255,
	0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 255, 255, 255, 255, 255, 255,
	255, 10, 11, 12, 13, 14, 15, 16, 17, 1, 18, 19, 1, 20, 21, 0,
	22, 23, 24, 25, 26, 255, 27, 28, 29, 30, 31, 255, 255, 255, 255, 255,
	255, 10, 11, 12, 13, 14, 15, 16, 17, 1, 18, 19, 1, 20, 21, 0,
	22, 23, 24, 25, 26, 255, 27, 28, 29, 30, 31, 255, 255, 255, 255, 255,
	255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255,
	255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255,
	255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255,
	255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255,
	255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255,
	255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255,
	255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255,
	255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255,
}

when simd.HAS_HARDWARE_SIMD {
	@(private, rodata)
	EXPAND_M1_KEEP := simd.u64x2{0xFFFFF, 0xFFFFF}
	@(private, rodata)
	EXPAND_M1_MOVE := simd.u64x2{0xFFFFF00000, 0xFFFFF00000}
	@(private, rodata)
	EXPAND_M2_KEEP := simd.u64x2{0x000003FF000003FF, 0x000003FF000003FF}
	@(private, rodata)
	EXPAND_M2_MOVE := simd.u64x2{0x000FFC00000FFC00, 0x000FFC00000FFC00}
	@(private, rodata)
	EXPAND_M3_KEEP := simd.u64x2{0x001F001F001F001F, 0x001F001F001F001F}
	@(private, rodata)
	EXPAND_M3_MOVE := simd.u64x2{0x03E003E003E003E0, 0x03E003E003E003E0}
	@(private, rodata)
	SHIFT_12 := simd.u64x2{12, 12}
	@(private, rodata)
	ENC_LO_TABLE := simd.u8x16{
		'0', '1', '2', '3', '4', '5', '6', '7',
		'8', '9', 'A', 'B', 'C', 'D', 'E', 'F',
	}
	@(private, rodata)
	ENC_HI_TABLE := simd.u8x16{
		'G', 'H', 'J', 'K', 'M', 'N', 'P', 'Q',
		'R', 'S', 'T', 'V', 'W', 'X', 'Y', 'Z',
	}
	@(private, rodata)
	STRICT_LO_TABLE := simd.u8x16{
		0, 10, 11, 12, 13, 14, 15, 16,
		17, 255, 18, 19, 255, 20, 21, 255,
	}
	@(private, rodata)
	STRICT_HI_TABLE := simd.u8x16{
		22, 23, 24, 25, 26, 255, 27, 28,
		29, 30, 31, 0, 0, 0, 0, 0,
	}
	@(private, rodata)
	DEC_LO_TABLE := simd.u8x16{
		0, 10, 11, 12, 13, 14, 15, 16,
		17, 1, 18, 19, 1, 20, 21, 0,
	}
	@(private, rodata)
	DEC_HI_TABLE := simd.u8x16{
		22, 23, 24, 25, 26, 255, 27, 28,
		29, 30, 31, 0, 0, 0, 0, 0,
	}
	@(private, rodata)
	STRICT_BAD_CHAR := simd.u8x16{
		0, 0, 0, 0, 0, 'U', 0, 0,
		0, 'I', 0, 0, 'L', 0, 0, 'O',
	}
	@(private, rodata)
	PACK_M16_LOW := simd.u16x8{0x1F, 0x1F, 0x1F, 0x1F, 0x1F, 0x1F, 0x1F, 0x1F}
	@(private, rodata)
	PACK_S16_5 := simd.u16x8{5, 5, 5, 5, 5, 5, 5, 5}
	@(private, rodata)
	PACK_S16_8 := simd.u16x8{8, 8, 8, 8, 8, 8, 8, 8}
	@(private, rodata)
	PACK_M32_LOW := simd.u32x4{0x3FF, 0x3FF, 0x3FF, 0x3FF}
	@(private, rodata)
	PACK_S32_10 := simd.u32x4{10, 10, 10, 10}
	@(private, rodata)
	PACK_S32_16 := simd.u32x4{16, 16, 16, 16}
	@(private, rodata)
	PACK_M64_LOW := simd.u64x2{0xFFFFF, 0xFFFFF}
	@(private, rodata)
	SHIFT_3 := simd.u64x2{3, 3}
	@(private, rodata)
	SHIFT_6 := simd.u64x2{6, 6}
	@(private, rodata)
	SHIFT_20 := simd.u64x2{20, 20}
	@(private, rodata)
	SHIFT_32 := simd.u64x2{32, 32}
}

when simd.HAS_HARDWARE_SIMD {
	// expand8x2 spreads two 40-bit chunks into 16 group bytes.
	@(private, require_results)
	expand8x2 :: #force_inline proc "contextless" (x: simd.u64x2) -> simd.u64x2 {
		y1 := (x & EXPAND_M1_KEEP) | simd.shl(x & EXPAND_M1_MOVE, SHIFT_12)
		y2 := (y1 & EXPAND_M2_KEEP) | simd.shl(y1 & EXPAND_M2_MOVE, SHIFT_6)
		y3 := (y2 & EXPAND_M3_KEEP) | simd.shl(y2 & EXPAND_M3_MOVE, SHIFT_3)
		return y3
	}

	// crockford_ascii16 maps 16 5-bit values (0..31) to Crockford Base32 ASCII.
	@(private, require_results)
	crockford_ascii16 :: #force_inline proc "contextless" (x: simd.u8x16) -> simd.u8x16 {
		S :: simd.i8x16
		lo := simd.runtime_swizzle(ENC_LO_TABLE, x)
		hi := simd.runtime_swizzle(ENC_HI_TABLE, x)
		is_hi := simd.lanes_gt(transmute(S)x, S(15))
		return simd.select(is_hi, hi, lo)
	}

	// encode_simd writes the 26-character form using SIMD unpacking and mapping.
	@(private, require_results)
	encode_simd :: #force_inline proc "contextless" (u: Ulid, dst: []u8) -> (string, Error) #no_bounds_check {
		if len(dst) < ENCODED_LEN {
			return "", .Buffer_Too_Small
		}
		// Bounds: dst has >= 26 bytes; the unaligned 16-byte stores at dst[2]
		// and dst[10] cover 2..17 and 10..25. Unaligned intrinsics need no
		// alignment and write only into live caller storage.
		raw := transmute(simd.u8x16)u
		x_ab := simd.shuffle(raw, raw,
			5, 4, 3, 2, 1, 0, 0, 0,
			10, 9, 8, 7, 6, 0, 0, 0,
		)
		x_bc := simd.shuffle(raw, raw,
			10, 9, 8, 7, 6, 0, 0, 0,
			15, 14, 13, 12, 11, 0, 0, 0,
		)
		y_ab := expand8x2(transmute(simd.u64x2)x_ab)
		y_bc := expand8x2(transmute(simd.u64x2)x_bc)
		g_ab := simd.shuffle(transmute(simd.u8x16)y_ab, transmute(simd.u8x16)y_ab,
			7, 6, 5, 4, 3, 2, 1, 0,
			15, 14, 13, 12, 11, 10, 9, 8,
		)
		g_bc := simd.shuffle(transmute(simd.u8x16)y_bc, transmute(simd.u8x16)y_bc,
			7, 6, 5, 4, 3, 2, 1, 0,
			15, 14, 13, 12, 11, 10, 9, 8,
		)
		dst[0] = ENCODE_TABLE[u[0] >> 5]
		dst[1] = ENCODE_TABLE[u[0] & 0x1f]
		intrinsics.unaligned_store((^simd.u8x16)(&dst[2]), crockford_ascii16(g_ab))
		intrinsics.unaligned_store((^simd.u8x16)(&dst[10]), crockford_ascii16(g_bc))
		return string(dst[:ENCODED_LEN]), .None
	}
}

// encode_scalar is the portable LUT encoder and SIMD test reference.
@(private, require_results)
encode_scalar :: proc(u: Ulid, dst: []u8) -> (string, Error) {
	if len(dst) < ENCODED_LEN {
		return "", .Buffer_Too_Small
	}
	dst[0] = ENCODE_TABLE[u[0] >> 5]
	dst[1] = ENCODE_TABLE[u[0] & 0x1f]
	dst[2] = ENCODE_TABLE[u[1] >> 3]
	dst[3] = ENCODE_TABLE[((u[1] & 0x07) << 2) | (u[2] >> 6)]
	dst[4] = ENCODE_TABLE[(u[2] >> 1) & 0x1f]
	dst[5] = ENCODE_TABLE[((u[2] & 0x01) << 4) | (u[3] >> 4)]
	dst[6] = ENCODE_TABLE[((u[3] & 0x0f) << 1) | (u[4] >> 7)]
	dst[7] = ENCODE_TABLE[(u[4] >> 2) & 0x1f]
	dst[8] = ENCODE_TABLE[((u[4] & 0x03) << 3) | (u[5] >> 5)]
	dst[9] = ENCODE_TABLE[u[5] & 0x1f]
	dst[10] = ENCODE_TABLE[u[6] >> 3]
	dst[11] = ENCODE_TABLE[((u[6] & 0x07) << 2) | (u[7] >> 6)]
	dst[12] = ENCODE_TABLE[(u[7] >> 1) & 0x1f]
	dst[13] = ENCODE_TABLE[((u[7] & 0x01) << 4) | (u[8] >> 4)]
	dst[14] = ENCODE_TABLE[((u[8] & 0x0f) << 1) | (u[9] >> 7)]
	dst[15] = ENCODE_TABLE[(u[9] >> 2) & 0x1f]
	dst[16] = ENCODE_TABLE[((u[9] & 0x03) << 3) | (u[10] >> 5)]
	dst[17] = ENCODE_TABLE[u[10] & 0x1f]
	dst[18] = ENCODE_TABLE[u[11] >> 3]
	dst[19] = ENCODE_TABLE[((u[11] & 0x07) << 2) | (u[12] >> 6)]
	dst[20] = ENCODE_TABLE[(u[12] >> 1) & 0x1f]
	dst[21] = ENCODE_TABLE[((u[12] & 0x01) << 4) | (u[13] >> 4)]
	dst[22] = ENCODE_TABLE[((u[13] & 0x0f) << 1) | (u[14] >> 7)]
	dst[23] = ENCODE_TABLE[(u[14] >> 2) & 0x1f]
	dst[24] = ENCODE_TABLE[((u[14] & 0x03) << 3) | (u[15] >> 5)]
	dst[25] = ENCODE_TABLE[u[15] & 0x1f]
	return string(dst[:ENCODED_LEN]), .None
}

// encode_into writes the 26-character Crockford Base32 form of u into dst.
@(require_results)
encode_into :: #force_inline proc(u: Ulid, dst: []u8) -> (string, Error) {
	when simd.HAS_HARDWARE_SIMD {
		return encode_simd(u, dst)
	} else {
		return encode_scalar(u, dst)
	}
}

// to_string allocates a 26-character ULID string using allocator.
@(require_results)
to_string :: proc(u: Ulid, allocator := context.allocator) -> (string, Error) {
	buf, aerr := make([]u8, ENCODED_LEN, allocator)
	if aerr != nil {
		return "", .Out_Of_Memory
	}
	str, ferr := encode_into(u, buf)
	if ferr != .None {
		delete(buf, allocator)
		return "", ferr
	}
	return str, .None
}

@(private, require_results)
decode_with_lut :: proc(s: string, lut: ^[256]u8) -> ([ENCODED_LEN]u8, Error) {
	values: [ENCODED_LEN]u8
	if len(s) != ENCODED_LEN {
		return values, .Invalid_Length
	}
	for i in 0 ..< ENCODED_LEN {
		v := lut[s[i]]
		if v == 0xff {
			return values, .Invalid_Character
		}
		values[i] = v
	}
	if values[0] > 7 {
		return values, .Overflow
	}
	return values, .None
}

@(private, require_results)
unpack_values :: proc(v: [ENCODED_LEN]u8) -> Ulid {
	u: Ulid
	u[0] = ((v[0] & 0x07) << 5) | v[1]
	u[1] = (v[2] << 3) | (v[3] >> 2)
	u[2] = ((v[3] & 0x03) << 6) | (v[4] << 1) | (v[5] >> 4)
	u[3] = ((v[5] & 0x0f) << 4) | (v[6] >> 1)
	u[4] = ((v[6] & 0x01) << 7) | (v[7] << 2) | (v[8] >> 3)
	u[5] = ((v[8] & 0x07) << 5) | v[9]
	u[6] = (v[10] << 3) | (v[11] >> 2)
	u[7] = ((v[11] & 0x03) << 6) | (v[12] << 1) | (v[13] >> 4)
	u[8] = ((v[13] & 0x0f) << 4) | (v[14] >> 1)
	u[9] = ((v[14] & 0x01) << 7) | (v[15] << 2) | (v[16] >> 3)
	u[10] = ((v[16] & 0x07) << 5) | v[17]
	u[11] = (v[18] << 3) | (v[19] >> 2)
	u[12] = ((v[19] & 0x03) << 6) | (v[20] << 1) | (v[21] >> 4)
	u[13] = ((v[21] & 0x0f) << 4) | (v[22] >> 1)
	u[14] = ((v[22] & 0x01) << 7) | (v[23] << 2) | (v[24] >> 3)
	u[15] = ((v[24] & 0x07) << 5) | v[25]
	return u
}

@(private, require_results)
parse_with_lut :: proc(s: string, lut: ^[256]u8) -> (Ulid, Error) {
	values, err := decode_with_lut(s, lut)
	if err != .None {
		return Ulid{}, err
	}
	return unpack_values(values), .None
}

when simd.HAS_HARDWARE_SIMD {
	// decode_strict16 maps 16 chars to values and a 0xff lane validity mask.
	@(private, require_results)
	decode_strict16 :: #force_inline proc "contextless" (c: simd.u8x16) -> (simd.u8x16, simd.u8x16) {
		V :: simd.u8x16
		S :: simd.i8x16
		d := c - V('0')
		is_d := simd.lanes_eq(simd.saturating_sub(d, V(9)), V(0))
		is_az := simd.lanes_eq(simd.saturating_sub(c - V('A'), V(25)), V(0))
		lo_val := simd.runtime_swizzle(STRICT_LO_TABLE, c)
		hi_val := simd.runtime_swizzle(STRICT_HI_TABLE, c)
		is_hi := simd.lanes_gt(transmute(S)c, S('O'))
		val_let := simd.select(is_hi, hi_val, lo_val)
		valid := is_d | (is_az & simd.lanes_ge(transmute(S)val_let, S(0)))
		return simd.select(is_d, d, val_let), valid
	}

	// decode_tolerant16 maps 16 chars using case folding and I/L/O aliases.
	@(private, require_results)
	decode_tolerant16 :: #force_inline proc "contextless" (c: simd.u8x16) -> (simd.u8x16, simd.u8x16) {
		V :: simd.u8x16
		up := c & V(0xdf)
		d := c - V('0')
		is_d := simd.lanes_eq(simd.saturating_sub(d, V(9)), V(0))
		is_az := simd.lanes_eq(simd.saturating_sub(up - V('A'), V(25)), V(0))
		lo_val := simd.runtime_swizzle(DEC_LO_TABLE, c)
		hi_val := simd.runtime_swizzle(DEC_HI_TABLE, c)
		is_hi := simd.lanes_gt(transmute(simd.i8x16)up, simd.i8x16('O'))
		val_let := simd.select(is_hi, hi_val, lo_val)
		valid := is_d | (is_az & simd.lanes_ge(transmute(simd.i8x16)val_let, simd.i8x16(0)))
		return simd.select(is_d, d, val_let), valid
	}

	// valid_strict16 returns a 0xff validity mask for strict uppercase chars.
	@(private, require_results)
	valid_strict16 :: #force_inline proc "contextless" (c: simd.u8x16) -> simd.u8x16 {
		V :: simd.u8x16
		bad_ch := simd.runtime_swizzle(STRICT_BAD_CHAR, c)
		is_d := simd.lanes_eq(simd.saturating_sub(c - V('0'), V(9)), V(0))
		is_az := simd.lanes_eq(simd.saturating_sub(c - V('A'), V(25)), V(0))
		return is_d | (is_az & simd.lanes_ne(c, bad_ch))
	}

	// valid_tolerant16 returns a 0xff validity mask for tolerant chars.
	@(private, require_results)
	valid_tolerant16 :: #force_inline proc "contextless" (c: simd.u8x16) -> simd.u8x16 {
		V :: simd.u8x16
		up := c & V(0xdf)
		is_d := simd.lanes_eq(simd.saturating_sub(c - V('0'), V(9)), V(0))
		is_az := simd.lanes_eq(simd.saturating_sub(up - V('A'), V(25)), V(0))
		return is_d | (is_az & simd.lanes_ne(up, V('U')))
	}

	// pack16 packs 16 5-bit lanes into two 40-bit big-endian values per u64 lane.
	@(private, require_results)
	pack16 :: #force_inline proc "contextless" (v: simd.u8x16) -> simd.u64x2 {
		x := transmute(simd.u16x8)v
		p := simd.shl(x & PACK_M16_LOW, PACK_S16_5) |
			simd.shr(x, PACK_S16_8)
		u := transmute(simd.u32x4)p
		q := simd.shl(u & PACK_M32_LOW, PACK_S32_10) |
			simd.shr(u, PACK_S32_16)
		w := transmute(simd.u64x2)q
		return simd.shl(w & PACK_M64_LOW, SHIFT_20) | simd.shr(w, SHIFT_32)
	}

	// parse_tail10_values decodes validated chars 16..25 into V bits 49..0.
	@(private, require_results)
	parse_tail10_values :: #force_inline proc "contextless" (s: string, lut: ^[256]u8) -> u64 #no_bounds_check {
		// Bounds: callers verify len(s) == 26, so indices 16..25 are in range.
		// Chars were already validated, so every LUT value is 0..31.
		v0 := u64(lut[s[16]])
		v1 := u64(lut[s[17]])
		v2 := u64(lut[s[18]])
		v3 := u64(lut[s[19]])
		v4 := u64(lut[s[20]])
		v5 := u64(lut[s[21]])
		v6 := u64(lut[s[22]])
		v7 := u64(lut[s[23]])
		v8 := u64(lut[s[24]])
		v9 := u64(lut[s[25]])
		a := (v0 << 45) | (v1 << 40) | (v2 << 35) | (v3 << 30) | (v4 << 25)
		b := (v5 << 20) | (v6 << 15) | (v7 << 10) | (v8 << 5) | v9
		return a | b
	}

	// finish_parse_simd validates decoded lanes, packs them, and checks overflow.
	@(private, require_results)
	finish_parse_simd :: #force_inline proc "contextless" (
		val0, valid0, valid_tail: simd.u8x16, acc: u64,
	) -> (Ulid, Error) {
		if transmute(u16)intrinsics.simd_extract_msbs(valid0 & valid_tail) != 0xffff {
			return Ulid{}, .Invalid_Character
		}
		if simd.extract(val0, 0) > 7 {
			return Ulid{}, .Overflow
		}
		p0 := pack16(val0)
		v := (u128(simd.extract(p0, 0)) << 90) |
			(u128(simd.extract(p0, 1)) << 50) |
			u128(acc)
		return transmute(Ulid)u128be(v), .None
	}

	// parse_simd_strict decodes strict uppercase Crockford Base32.
	@(private, require_results)
	parse_simd_strict :: #force_inline proc "contextless" (s: string) -> (Ulid, Error) {
		if len(s) != ENCODED_LEN {
			return Ulid{}, .Invalid_Length
		}
		// Bounds: len(s) == 26; loads read s[0..16) and s[10..26).
		// Unaligned loads need no alignment and borrow live caller storage.
		base := uintptr(raw_data(s))
		v0 := intrinsics.unaligned_load((^simd.u8x16)(base))
		vt := intrinsics.unaligned_load((^simd.u8x16)(base + 10))
		val0, valid0 := decode_strict16(v0)
		valid_tail := valid_strict16(vt)
		if transmute(u16)intrinsics.simd_extract_msbs(valid0 & valid_tail) != 0xffff ||
			simd.extract(val0, 0) > 7 {
			return finish_parse_simd(val0, valid0, valid_tail, 0)
		}
		acc := parse_tail10_values(s, &STRICT_LUT)
		return finish_parse_simd(val0, valid0, valid_tail, acc)
	}

	// parse_simd_tolerant decodes case-insensitive Crockford Base32 aliases.
	@(private, require_results)
	parse_simd_tolerant :: #force_inline proc "contextless" (s: string) -> (Ulid, Error) {
		if len(s) != ENCODED_LEN {
			return Ulid{}, .Invalid_Length
		}
		// Bounds: len(s) == 26; loads read s[0..16) and s[10..26).
		// Unaligned loads need no alignment and borrow live caller storage.
		base := uintptr(raw_data(s))
		v0 := intrinsics.unaligned_load((^simd.u8x16)(base))
		vt := intrinsics.unaligned_load((^simd.u8x16)(base + 10))
		val0, valid0 := decode_tolerant16(v0)
		valid_tail := valid_tolerant16(vt)
		if transmute(u16)intrinsics.simd_extract_msbs(valid0 & valid_tail) != 0xffff ||
			simd.extract(val0, 0) > 7 {
			return finish_parse_simd(val0, valid0, valid_tail, 0)
		}
		acc := parse_tail10_values(s, &TOLERANT_LUT)
		return finish_parse_simd(val0, valid0, valid_tail, acc)
	}
}

// parse decodes a tolerant Crockford Base32 ULID; case and I/L/O aliases are accepted.
@(require_results)
parse :: #force_inline proc(s: string) -> (Ulid, Error) {
	when simd.HAS_HARDWARE_SIMD {
		return parse_simd_tolerant(s)
	} else {
		return parse_with_lut(s, &TOLERANT_LUT)
	}
}

// parse_strict decodes a ULID accepting only exact uppercase ALPHABET characters.
@(require_results)
parse_strict :: #force_inline proc(s: string) -> (Ulid, Error) {
	when simd.HAS_HARDWARE_SIMD {
		return parse_simd_strict(s)
	} else {
		return parse_with_lut(s, &STRICT_LUT)
	}
}
