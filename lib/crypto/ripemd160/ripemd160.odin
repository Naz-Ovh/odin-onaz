// RIPEMD-160 (Dobbertin, Bosselaers, Preneel), implemented from the
// designers' published pseudo-code because core:crypto has no
// RIPEMD-160. Moved here from crypto/bip32, which used it privately
// for HASH160 fingerprints; crypto/bip32 and crypto/slip10 now share
// this package.
//
// High level: hash (one-shot digest) and hash160 (SHA-256 then
// RIPEMD-160, in hash160.odin). Low level: the streaming Context with
// init / update / final, shaped like the core:crypto hash contexts.
package ripemd160

// DIGEST_SIZE is the byte length of a RIPEMD-160 digest.
DIGEST_SIZE :: 20

// BLOCK_SIZE is the byte length of one RIPEMD-160 block.
BLOCK_SIZE :: 64

// Digest is a RIPEMD-160 digest.
Digest :: [DIGEST_SIZE]u8

// Context is the streaming RIPEMD-160 state. The zero value is not
// valid; call init before update. Calling final ends the message:
// re-init to hash another one.
Context :: struct {
	state:      [5]u32,
	buffer:     [BLOCK_SIZE]u8,
	buffer_len: int,
	total_len:  u64,
}

// init resets ctx to the start of a new message.
init :: proc(ctx: ^Context) {
	if ctx == nil {
		return
	}
	ctx.state = {0x67452301, 0xEFCDAB89, 0x98BADCFE, 0x10325476, 0xC3D2E1F0}
	ctx.buffer = {}
	ctx.buffer_len = 0
	ctx.total_len = 0
}

// update absorbs data into ctx, processing every full 64-byte block.
// Chunks may split the message anywhere, including mid-block.
update :: proc(ctx: ^Context, data: []u8) {
	if ctx == nil {
		return
	}
	ctx.total_len += u64(len(data))
	pos := 0
	if ctx.buffer_len > 0 {
		take := BLOCK_SIZE - ctx.buffer_len
		if take > len(data) {
			take = len(data)
		}
		copy(ctx.buffer[ctx.buffer_len:], data[:take])
		ctx.buffer_len += take
		pos += take
		if ctx.buffer_len == BLOCK_SIZE {
			state := ctx.state
			block(&state, ctx.buffer[:])
			ctx.state = state
			ctx.buffer_len = 0
		}
	}
	for pos + BLOCK_SIZE <= len(data) {
		state := ctx.state
		block(&state, data[pos:pos + BLOCK_SIZE])
		ctx.state = state
		pos += BLOCK_SIZE
	}
	if pos < len(data) {
		copy(ctx.buffer[:], data[pos:])
		ctx.buffer_len = len(data) - pos
	}
}

// final pads the message (0x80, zeroes, then the message bit length
// as a 64-bit little-endian integer) and writes the digest to out.
final :: proc(ctx: ^Context, out: ^Digest) {
	if ctx == nil || out == nil {
		return
	}
	bit_len := ctx.total_len * 8
	ctx.buffer[ctx.buffer_len] = 0x80
	ctx.buffer_len += 1
	if ctx.buffer_len > 56 {
		for i in ctx.buffer_len ..< BLOCK_SIZE {
			ctx.buffer[i] = 0
		}
		state := ctx.state
		block(&state, ctx.buffer[:])
		ctx.state = state
		ctx.buffer_len = 0
	}
	for i in ctx.buffer_len ..< 56 {
		ctx.buffer[i] = 0
	}
	for i in 0 ..< 8 {
		ctx.buffer[56 + i] = u8((bit_len >> u32(i * 8)) & 0xFF)
	}
	state := ctx.state
	block(&state, ctx.buffer[:])
	ctx.state = state
	for i in 0 ..< 5 {
		for j in 0 ..< 4 {
			out[i * 4 + j] = u8((state[i] >> u32(j * 8)) & 0xFF)
		}
	}
}

// hash returns the RIPEMD-160 digest of data in one call.
@(require_results)
hash :: proc(data: []u8) -> Digest {
	ctx: Context
	init(&ctx)
	update(&ctx, data)
	out: Digest
	final(&ctx, &out)
	return out
}

@(private = "package", require_results)
f :: proc "contextless" (round: int, x, y, z: u32) -> u32 {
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
rol :: proc "contextless" (x: u32, s: u32) -> u32 {
	return (x << s) | (x >> (32 - s))
}

// block absorbs one 64-byte block into state (the compression
// function), updating state in place.
@(private = "package")
block :: proc(state: ^[5]u32, block: []u8) {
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
		t := rol(a + f(round, b, c, d) + words[r_left[j]] + k_left[round], u32(s_left[j])) + e
		a = e
		e = d
		d = rol(c, 10)
		c = b
		b = t
		rround := 4 - round
		tp := rol(ap + f(rround, bp, cp, dp) + words[r_right[j]] + k_right[round], u32(s_right[j])) + ep
		ap = ep
		ep = dp
		dp = rol(cp, 10)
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
