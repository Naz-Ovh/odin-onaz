package blake3

// BLAKE3 compression primitives and scalar fallbacks. All words are loaded
// and stored little-endian so big-endian targets produce the same digest.

import "core:encoding/endian"

// IV is the BLAKE3 initialization vector (same constants as SHA-256).
@(private, rodata)
IV := [8]u32{
	0x6A09E667, 0xBB67AE85, 0x3C6EF372, 0xA54FF53A,
	0x510E527F, 0x9B05688C, 0x1F83D9AB, 0x5BE0CD19,
}

// Message word permutation for each of the seven rounds.
@(private, rodata)
MSG_SCHEDULE := [7][16]u8{
	{0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15},
	{2, 6, 3, 10, 7, 0, 4, 13, 1, 11, 12, 5, 9, 14, 15, 8},
	{3, 4, 10, 12, 13, 2, 7, 14, 6, 5, 9, 0, 11, 15, 8, 1},
	{10, 7, 12, 9, 14, 3, 13, 15, 4, 0, 11, 2, 5, 8, 1, 6},
	{12, 13, 9, 11, 15, 10, 14, 8, 7, 2, 5, 3, 0, 1, 6, 4},
	{9, 14, 11, 5, 8, 12, 15, 1, 13, 3, 0, 10, 2, 6, 4, 7},
	{11, 15, 5, 0, 1, 9, 8, 6, 14, 10, 2, 12, 3, 4, 7, 13},
}

// Domain separation flags.
@(private)
CHUNK_START :: u8(1 << 0)
@(private)
CHUNK_END :: u8(1 << 1)
@(private)
PARENT :: u8(1 << 2)
@(private)
ROOT :: u8(1 << 3)
@(private)
KEYED_HASH :: u8(1 << 4)
@(private)
DERIVE_KEY_CONTEXT :: u8(1 << 5)
@(private)
DERIVE_KEY_MATERIAL :: u8(1 << 6)

// load_block_words loads 16 little-endian words from a 64-byte block.
@(private, require_results)
load_block_words :: #force_inline proc "contextless" (block: []u8) -> [16]u32 #no_bounds_check {
	// Bounds: callers pass a 64-byte slice; offsets 0..60 stay inside it.
	words: [16]u32
	for i in 0 ..< 16 {
		words[i] = endian.unchecked_get_u32le(block[i * 4:])
	}
	return words
}

// store_cv stores eight words little-endian into a 32-byte chaining value.
@(private)
store_cv :: proc "contextless" (dst: []u8, cv: [8]u32) #no_bounds_check {
	// Bounds: dst always holds 32 bytes; offsets 0..28 stay inside it.
	for i in 0 ..< 8 {
		endian.unchecked_put_u32le(dst[i * 4:], cv[i])
	}
}

// load_cv loads eight little-endian words from a 32-byte chaining value.
@(private, require_results)
load_cv :: proc "contextless" (src: []u8) -> [8]u32 #no_bounds_check {
	// Bounds: src always holds 32 bytes; offsets 0..28 stay inside it.
	cv: [8]u32
	for i in 0 ..< 8 {
		cv[i] = endian.unchecked_get_u32le(src[i * 4:])
	}
	return cv
}

// rotr32 rotates w right by n bits.
@(private, require_results)
rotr32 :: #force_inline proc "contextless" (w: u32, n: u32) -> u32 {
	return (w >> n) | (w << (32 - n))
}

// g_scalar mixes four state words with two message words.
@(private)
g_scalar :: #force_inline proc "contextless" (st: ^[16]u32, a, b, c, d: int, x, y: u32) #no_bounds_check {
	// Bounds: all indices are literal 0..15 from round_scalar.
	st[a] = st[a] + st[b] + x
	st[d] = rotr32(st[d] ~ st[a], 16)
	st[c] = st[c] + st[d]
	st[b] = rotr32(st[b] ~ st[c], 12)
	st[a] = st[a] + st[b] + y
	st[d] = rotr32(st[d] ~ st[a], 8)
	st[c] = st[c] + st[d]
	st[b] = rotr32(st[b] ~ st[c], 7)
}

// compress_pre_scalar computes the full 16-word compression state.
@(private, require_results)
compress_pre_scalar :: #force_inline proc "contextless" (cv: [8]u32, block: ^[16]u32, block_len: u32, counter: u64, flags: u8) -> [16]u32 #no_bounds_check {
	// Bounds: schedule entries are 0..15; v indices are literal 0..15.
	st: [16]u32
	st[0] = cv[0]
	st[1] = cv[1]
	st[2] = cv[2]
	st[3] = cv[3]
	st[4] = cv[4]
	st[5] = cv[5]
	st[6] = cv[6]
	st[7] = cv[7]
	st[8] = IV[0]
	st[9] = IV[1]
	st[10] = IV[2]
	st[11] = IV[3]
	st[12] = u32(counter)
	st[13] = u32(counter >> 32)
	st[14] = block_len
	st[15] = u32(flags)
	#unroll for r in 0 ..< 7 {
		s := &MSG_SCHEDULE[r]
		g_scalar(&st, 0, 4, 8, 12, block[s[0]], block[s[1]])
		g_scalar(&st, 1, 5, 9, 13, block[s[2]], block[s[3]])
		g_scalar(&st, 2, 6, 10, 14, block[s[4]], block[s[5]])
		g_scalar(&st, 3, 7, 11, 15, block[s[6]], block[s[7]])
		g_scalar(&st, 0, 5, 10, 15, block[s[8]], block[s[9]])
		g_scalar(&st, 1, 6, 11, 12, block[s[10]], block[s[11]])
		g_scalar(&st, 2, 7, 8, 13, block[s[12]], block[s[13]])
		g_scalar(&st, 3, 4, 9, 14, block[s[14]], block[s[15]])
	}
	return st
}

// compress_in_place_scalar mixes cv in place with one block.
@(private)
compress_in_place_scalar :: proc "contextless" (cv: ^[8]u32, block: ^[16]u32, block_len: u32, counter: u64, flags: u8) {
	st := compress_pre_scalar(cv^, block, block_len, counter, flags)
	for i in 0 ..< 8 {
		cv[i] = st[i] ~ st[i + 8]
	}
}

// compress_xof_scalar writes the 64-byte extended output block.
@(private)
compress_xof_scalar :: proc "contextless" (cv: [8]u32, block: ^[16]u32, block_len: u32, counter: u64, flags: u8, out: ^[64]u8) #no_bounds_check {
	// Bounds: out has 64 bytes; 16 stores at offsets 0..60 stay inside.
	st := compress_pre_scalar(cv, block, block_len, counter, flags)
	for i in 0 ..< 8 {
		endian.unchecked_put_u32le(out[i * 4:], st[i] ~ st[i + 8])
	}
	for i in 0 ..< 8 {
		endian.unchecked_put_u32le(out[(i + 8) * 4:], st[i + 8] ~ cv[i])
	}
}

// compress_in_place_scalar_bytes loads a byte block and compresses in place.
@(private)
compress_in_place_scalar_bytes :: proc "contextless" (cv: ^[8]u32, block: [^]u8, block_len: u32, counter: u64, flags: u8) {
	words := load_block_words(block[:BLOCK_SIZE])
	compress_in_place_scalar(cv, &words, block_len, counter, flags)
}

// compress_xof_scalar_bytes loads a byte block and writes 64-byte output.
@(private)
compress_xof_scalar_bytes :: proc "contextless" (cv: [8]u32, block: [^]u8, block_len: u32, counter: u64, flags: u8, out: ^[64]u8) {
	words := load_block_words(block[:BLOCK_SIZE])
	compress_xof_scalar(cv, &words, block_len, counter, flags, out)
}

// hash_one_scalar hashes one stream of blocks with the scalar path.
@(private)
hash_one_scalar :: proc "contextless" (input: [^]u8, blocks: int, key: [8]u32, counter: u64, flags, flags_start, flags_end: u8, out: []u8) #no_bounds_check {
	// Bounds: input holds blocks*64 bytes; load_block_words reads 64 bytes
	// per block; out holds 32 bytes for store_cv.
	cv := key
	block_flags := flags | flags_start
	for b in 0 ..< blocks {
		if b + 1 == blocks {
			block_flags |= flags_end
		}
		block := load_block_words(input[b * 64:][:64])
		compress_in_place_scalar(&cv, &block, 64, counter, block_flags)
		block_flags = flags
	}
	store_cv(out, cv)
}

// hash_many_scalar hashes streams sequentially. Counter increments per stream
// when increment_counter is set.
@(private)
hash_many_scalar :: proc "contextless" (inputs: [][^]u8, blocks: int, key: [8]u32, counter: u64, increment_counter: bool, flags, flags_start, flags_end: u8, out: []u8) {
	c := counter
	for i in 0 ..< len(inputs) {
		hash_one_scalar(inputs[i], blocks, key, c, flags, flags_start, flags_end, out[i * 32:])
		if increment_counter {
			c += 1
		}
	}
}
