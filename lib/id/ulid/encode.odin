// Fast Crockford Base32 ULID formatting and parsing with 256-entry LUTs.
package ulid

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

// encode_into writes the 26-character Crockford Base32 form of u into dst.
@(require_results)
encode_into :: proc(u: Ulid, dst: []u8) -> (string, Error) {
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

// parse decodes a tolerant Crockford Base32 ULID; case and I/L/O aliases are accepted.
@(require_results)
parse :: proc(s: string) -> (Ulid, Error) {
	return parse_with_lut(s, &TOLERANT_LUT)
}

// parse_strict decodes a ULID accepting only exact uppercase ALPHABET characters.
@(require_results)
parse_strict :: proc(s: string) -> (Ulid, Error) {
	return parse_with_lut(s, &STRICT_LUT)
}
