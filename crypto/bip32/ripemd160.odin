// RIPEMD-160 (Dobbertin, Bosselaers, Preneel), implemented from the
// designers' published pseudo-code because core:crypto has no RIPEMD-160.
// Only used here for the BIP-32 fingerprint: HASH160 (RIPEMD-160 of
// SHA-256) of a compressed public key. Not exported.
package bip32

// ripemd160_hash writes the 20-byte RIPEMD-160 digest of data into out.
@(private = "package")
ripemd160_hash :: proc(data: []u8, out: ^[20]u8) {
	state: [5]u32 = {0x67452301, 0xEFCDAB89, 0x98BADCFE, 0x10325476, 0xC3D2E1F0}
	full := len(data) / 64
	for b in 0 ..< full {
		ripemd160_block(&state, data[b * 64:(b + 1) * 64])
	}
	tail := data[full * 64:]
	block: [128]u8
	copy(block[:], tail)
	block[len(tail)] = 0x80
	total := 64
	if len(tail) > 55 {
		total = 128
	}
	bit_len := u64(len(data)) * 8
	for i in 0 ..< 8 {
		block[total - 8 + i] = u8((bit_len >> u32(i * 8)) & 0xFF)
	}
	ripemd160_block(&state, block[:64])
	if total == 128 {
		ripemd160_block(&state, block[64:128])
	}
	for i in 0 ..< 5 {
		for j in 0 ..< 4 {
			out[i * 4 + j] = u8((state[i] >> u32(j * 8)) & 0xFF)
		}
	}
}

@(private = "package", require_results)
ripemd160_f :: proc "contextless" (round: int, x, y, z: u32) -> u32 {
	switch round {
	case 0:
		return x ~ y ~ z
	case 1:
		return (x & y) | (~x & z)
	case 2:
		return (x | ~y) ~ z
	case 3:
		return (x & z) | (y & ~z)
	case 4:
		return x ~ (y | ~z)
	}
	return x ~ y ~ z
}

@(private = "package", require_results)
ripemd160_rol :: proc "contextless" (x: u32, s: u32) -> u32 {
	return (x << s) | (x >> (32 - s))
}

@(private = "package")
ripemd160_block :: proc(state: ^[5]u32, block: []u8) {
	r_left := [80]u8{
		0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15,
		7, 4, 13, 1, 10, 6, 15, 3, 12, 0, 9, 5, 2, 14, 11, 8,
		3, 10, 14, 4, 9, 15, 8, 1, 2, 7, 0, 6, 13, 11, 5, 12,
		1, 9, 11, 10, 0, 8, 12, 4, 13, 3, 7, 15, 14, 5, 6, 2,
		4, 0, 5, 9, 7, 12, 2, 10, 14, 1, 3, 8, 11, 6, 15, 13,
	}
	r_right := [80]u8{
		5, 14, 7, 0, 9, 2, 11, 4, 13, 6, 15, 8, 1, 10, 3, 12,
		6, 11, 3, 7, 0, 13, 5, 10, 14, 15, 8, 12, 4, 9, 1, 2,
		15, 5, 1, 3, 7, 14, 6, 9, 11, 8, 12, 2, 10, 0, 4, 13,
		8, 6, 4, 1, 3, 11, 15, 0, 5, 12, 2, 13, 9, 7, 10, 14,
		12, 15, 10, 4, 1, 5, 8, 7, 6, 2, 13, 14, 0, 3, 9, 11,
	}
	s_left := [80]u8{
		11, 14, 15, 12, 5, 8, 7, 9, 11, 13, 14, 15, 6, 7, 9, 8,
		7, 6, 8, 13, 11, 9, 7, 15, 7, 12, 15, 9, 11, 7, 13, 12,
		11, 13, 6, 7, 14, 9, 13, 15, 14, 8, 13, 6, 5, 12, 7, 5,
		11, 12, 14, 15, 14, 15, 9, 8, 9, 14, 5, 6, 8, 6, 5, 12,
		9, 15, 5, 11, 6, 8, 13, 12, 5, 12, 13, 14, 11, 8, 5, 6,
	}
	s_right := [80]u8{
		8, 9, 9, 11, 13, 15, 15, 5, 7, 7, 8, 11, 14, 14, 12, 6,
		9, 13, 15, 7, 12, 8, 9, 11, 7, 7, 12, 7, 6, 15, 13, 11,
		9, 7, 15, 11, 8, 6, 6, 14, 12, 13, 5, 14, 13, 13, 7, 5,
		15, 5, 8, 11, 14, 14, 6, 14, 6, 9, 12, 9, 12, 5, 15, 8,
		8, 5, 12, 9, 12, 5, 14, 6, 8, 13, 6, 5, 15, 13, 11, 11,
	}
	k_left := [5]u32{0x00000000, 0x5A827999, 0x6ED9EBA1, 0x8F1BBCDC, 0xA953FD4E}
	k_right := [5]u32{0x50A28BE6, 0x5C4DD124, 0x6D703EF3, 0x7A6D76E9, 0x00000000}
	words: [16]u32
	for i in 0 ..< 16 {
		words[i] = u32(block[4 * i]) | (u32(block[4 * i + 1]) << 8) | (u32(block[4 * i + 2]) << 16) | (u32(block[4 * i + 3]) << 24)
	}
	a, b, c, d, e := state[0], state[1], state[2], state[3], state[4]
	ap, bp, cp, dp, ep := state[0], state[1], state[2], state[3], state[4]
	for j in 0 ..< 80 {
		round := j / 16
		t := ripemd160_rol(a + ripemd160_f(round, b, c, d) + words[r_left[j]] + k_left[round], u32(s_left[j])) + e
		a = e
		e = d
		d = ripemd160_rol(c, 10)
		c = b
		b = t
		rround := 4 - round
		tp := ripemd160_rol(ap + ripemd160_f(rround, bp, cp, dp) + words[r_right[j]] + k_right[round], u32(s_right[j])) + ep
		ap = ep
		ep = dp
		dp = ripemd160_rol(cp, 10)
		cp = bp
		bp = tp
	}
	t := state[1] + c + dp
	state[1] = state[2] + d + ep
	state[2] = state[3] + e + ap
	state[3] = state[4] + a + bp
	state[4] = state[0] + b + cp
	state[0] = t
}
