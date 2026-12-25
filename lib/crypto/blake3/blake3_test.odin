package blake3

import "core:testing"

// ---------------------------------------------------------------------------
// Scalar reference implementation (test only)
// ---------------------------------------------------------------------------

@(private, require_results)
ref_chunk_output :: proc(data: []u8, key: [8]u32, counter: u64, flags: u8) -> Output {
	cv := key
	d := data
	blocks: u8 = 0
	for len(d) > BLOCK_SIZE {
		block := load_block_words(d[:BLOCK_SIZE])
		f := flags | (CHUNK_START if blocks == 0 else 0)
		compress_in_place_scalar(&cv, &block, BLOCK_SIZE, counter, f)
		blocks += 1
		d = d[BLOCK_SIZE:]
	}
	block_bytes: [BLOCK_SIZE]u8
	copy(block_bytes[:len(d)], d)
	return Output{
		input_cv  = cv,
		block     = block_bytes,
		counter   = counter,
		block_len = u8(len(d)),
		flags     = flags | (CHUNK_START if blocks == 0 else 0) | CHUNK_END,
	}
}

@(private, require_results)
ref_output_cv :: proc(o: ^Output) -> [32]u8 {
	cv := o.input_cv
	block := load_block_words(o.block[:])
	compress_in_place_scalar(&cv, &block, u32(o.block_len), o.counter, o.flags)
	out: [32]u8
	store_cv(out[:], cv)
	return out
}

@(private, require_results)
ref_subtree_cv :: proc(data: []u8, key: [8]u32, counter: u64, flags: u8) -> [32]u8 {
	o := ref_subtree_output(data, key, counter, flags)
	return ref_output_cv(&o)
}

@(private, require_results)
ref_subtree_output :: proc(data: []u8, key: [8]u32, counter: u64, flags: u8) -> Output {
	if len(data) <= CHUNK_SIZE {
		return ref_chunk_output(data, key, counter, flags)
	}
	left_len := left_subtree_len(len(data))
	lcv := ref_subtree_cv(data[:left_len], key, counter, flags)
	rcv := ref_subtree_cv(data[left_len:], key, counter + u64(left_len / CHUNK_SIZE), flags)
	parent_block: [64]u8
	copy(parent_block[:32], lcv[:])
	copy(parent_block[32:], rcv[:])
	return Output{
		input_cv  = key,
		block     = parent_block,
		counter   = 0,
		block_len = BLOCK_SIZE,
		flags     = flags | PARENT,
	}
}

@(private)
ref_root_bytes :: proc(o: ^Output, seek: u64, dst: []u8) {
	block_counter := seek / 64
	offset := int(seek % 64)
	pos := 0
	wide: [64]u8
	if offset != 0 {
		compress_xof_scalar_bytes(o.input_cv, ([^]u8)(rawptr(&o.block[0])), u32(o.block_len), block_counter, o.flags | ROOT, &wide)
		n := min(64 - offset, len(dst))
		copy(dst[:n], wide[offset:offset + n])
		pos = n
		block_counter += 1
	}
	for pos + 64 <= len(dst) {
		compress_xof_scalar_bytes(o.input_cv, ([^]u8)(rawptr(&o.block[0])), u32(o.block_len), block_counter, o.flags | ROOT, &wide)
		copy(dst[pos:pos + 64], wide[:])
		pos += 64
		block_counter += 1
	}
	if pos < len(dst) {
		compress_xof_scalar_bytes(o.input_cv, ([^]u8)(rawptr(&o.block[0])), u32(o.block_len), block_counter, o.flags | ROOT, &wide)
		copy(dst[pos:], wide[:len(dst) - pos])
	}
}

@(private)
ref_xof :: proc(data: []u8, key_words: [8]u32, flags: u8, dst: []u8, seek: u64) {
	o := ref_subtree_output(data, key_words, 0, flags)
	ref_root_bytes(&o, seek, dst)
}

// ---------------------------------------------------------------------------
// Helpers
// ---------------------------------------------------------------------------

@(private, require_results)
hex_nibble :: proc(c: u8) -> (u8, bool) {
	switch {
	case c >= '0' && c <= '9':
		return c - '0', true
	case c >= 'a' && c <= 'f':
		return c - 'a' + 10, true
	case c >= 'A' && c <= 'F':
		return c - 'A' + 10, true
	}
	return 0, false
}

@(private)
decode_hex :: proc(src: string, dst: []u8) -> bool {
	if len(src) != len(dst) * 2 {
		return false
	}
	for i in 0 ..< len(dst) {
		hi, ok1 := hex_nibble(src[2 * i])
		lo, ok2 := hex_nibble(src[2 * i + 1])
		if !ok1 || !ok2 {
			return false
		}
		dst[i] = (hi << 4) | lo
	}
	return true
}

@(private)
bytes_of :: proc(s: string) -> []u8 {
	return transmute([]u8)s
}

@(private)
slice_eq :: proc(a, b: []u8) -> bool {
	if len(a) != len(b) {
		return false
	}
	for i in 0 ..< len(a) {
		if a[i] != b[i] {
			return false
		}
	}
	return true
}

@(private, require_results)
test_key :: proc() -> Key {
	k: Key
	copy(k[:], bytes_of(VECTOR_KEY))
	return k
}

// xorshift64 is a deterministic test PRNG.
@(private)
xorshift64 :: proc(state: ^u64) -> u64 {
	x := state^
	x ~= x << 13
	x ~= x >> 7
	x ~= x << 17
	state^ = x
	return x
}

// ---------------------------------------------------------------------------
// Official vectors
// ---------------------------------------------------------------------------

@(test)
test_blake3_official_vectors :: proc(t: ^testing.T) {
	buf: [102400]u8
	for &b, i in buf {
		b = u8(i % 251)
	}
	key := test_key()
	for v in TEST_VECTORS {
		input := buf[:v.input_len]
		want: [131]u8
		got: [131]u8
		if !testing.expect(t, decode_hex(v.hash, want[:])) {
			return
		}
		hash_xof(input, got[:])
		testing.expect(t, got == want, "hash xof vector")
		d := hash(input)
		testing.expect(t, slice_eq(d[:], want[:32]), "hash vector")
		if !testing.expect(t, decode_hex(v.keyed, want[:])) {
			return
		}
		keyed_hash_xof(key, input, got[:])
		testing.expect(t, got == want, "keyed xof vector")
		kd := keyed_hash(key, input)
		testing.expect(t, slice_eq(kd[:], want[:32]), "keyed vector")
		if !testing.expect(t, decode_hex(v.derived, want[:])) {
			return
		}
		derive_key_xof(VECTOR_CONTEXT, input, got[:])
		testing.expect(t, got == want, "derive xof vector")
		dd := derive_key(VECTOR_CONTEXT, input)
		testing.expect(t, slice_eq(dd[:], want[:32]), "derive vector")
	}
}

// ---------------------------------------------------------------------------
// Scalar reference differential over random lengths and splits
// ---------------------------------------------------------------------------

@(test)
test_blake3_random_lengths_and_splits :: proc(t: ^testing.T) {
	buf: [102400]u8
	rng: u64 = 0x1234_5678_9abc_def1
	for &b in buf {
		b = u8(xorshift64(&rng))
	}
	key := test_key()
	key_words := load_key_words(bytes_of(VECTOR_KEY))
	lengths := [8]int{0, 1, 63, 64, 65, 1023, 1024, 1025}
	for n in lengths {
		check_length(t, buf[:n], key, key_words, &rng)
	}
	for _ in 0 ..< 120 {
		n := int(xorshift64(&rng) % 102401)
		check_length(t, buf[:n], key, key_words, &rng)
	}
	// All short lengths exercise the one-block and one-chunk fast paths.
	for n in 0 ..= 130 {
		d := hash(buf[:n])
		want: Digest
		ref_xof(buf[:n], IV, 0, want[:], 0)
		testing.expect(t, d == want, "short length")
	}
}

@(private)
check_length :: proc(t: ^testing.T, data: []u8, key: Key, key_words: [8]u32, rng: ^u64) {
	// Unkeyed, keyed and derive modes against the scalar reference.
	want: [96]u8
	got: [96]u8
	ref_xof(data, IV, 0, want[:], 0)
	hash_xof(data, got[:])
	testing.expect(t, got == want, "unkeyed xof")
	d := hash(data)
	testing.expect(t, slice_eq(d[:], want[:32]), "unkeyed 32")

	ref_xof(data, key_words, KEYED_HASH, want[:], 0)
	keyed_hash_xof(key, data, got[:])
	testing.expect(t, got == want, "keyed xof")

	ctx_key: [32]u8
	ref_xof(bytes_of(VECTOR_CONTEXT), IV, DERIVE_KEY_CONTEXT, ctx_key[:], 0)
	kw2 := load_key_words(ctx_key[:])
	ref_xof(data, kw2, DERIVE_KEY_MATERIAL, want[:], 0)
	derive_key_xof(VECTOR_CONTEXT, data, got[:])
	testing.expect(t, got == want, "derive xof")

	// Streaming with random split points and finalize reuse.
	ref_xof(data, IV, 0, want[:], 0)
	split := int(xorshift64(rng) % u64(len(data) + 1))
	ctx: Context
	init(&ctx)
	update(&ctx, data[:split])
	update(&ctx, data[split:])
	finalize(&ctx, got[:])
	testing.expect(t, got == want, "stream split")
	finalize(&ctx, got[:])
	testing.expect(t, got == want, "finalize repeat")

	// Keyed streaming.
	kctx: Context
	init_keyed(&kctx, key)
	third := len(data) / 3
	update(&kctx, data[:third])
	update(&kctx, data[third:2 * third])
	update(&kctx, data[2 * third:])
	finalize(&kctx, got[:])
	ref_xof(data, key_words, KEYED_HASH, want[:], 0)
	testing.expect(t, got == want, "keyed stream")

	// Derived-key streaming.
	dctx: Context
	init_derive_key(&dctx, VECTOR_CONTEXT)
	update(&dctx, data[:split])
	update(&dctx, data[split:])
	finalize(&dctx, got[:])
	ref_xof(data, kw2, DERIVE_KEY_MATERIAL, want[:], 0)
	testing.expect(t, got == want, "derive stream")
}

@(test)
test_blake3_zero_init_reset_and_nil :: proc(t: ^testing.T) {
	buf: [5000]u8
	for &b, i in buf {
		b = u8(i * 7 + 3)
	}
	zero: Context
	want_empty := hash(nil)
	got: Digest
	finalize(&zero, got[:])
	testing.expect(t, got == want_empty, "zero context is empty")
	update(&zero, buf[:17])
	finalize(&zero, got[:])
	testing.expect(t, got == hash(buf[:17]), "zero context then update")

	// finalize does not consume state: more input may follow.
	ctx: Context
	init(&ctx)
	update(&ctx, buf[:100])
	first: Digest
	finalize(&ctx, first[:])
	first2: Digest
	finalize(&ctx, first2[:])
	update(&ctx, buf[100:])
	second: Digest
	finalize(&ctx, second[:])
	testing.expect(t, first == first2, "finalize stable")
	testing.expect(t, second == hash(buf[:]), "finalize then update")

	// reset keeps the mode and key.
	init_keyed(&ctx, test_key())
	update(&ctx, buf[:333])
	finalize(&ctx, first[:])
	reset(&ctx)
	update(&ctx, buf[:10])
	finalize(&ctx, second[:])
	testing.expect(t, second == keyed_hash(test_key(), buf[:10]), "reset keyed mismatch")
	init_keyed(&ctx, test_key())
	update(&ctx, buf[:50]); reset(&ctx); update(&ctx, buf[:10]); finalize(&ctx, got[:]); testing.expect(t, got == keyed_hash(test_key(), buf[:10]), "reset keyed twice")
	init_keyed(&ctx, test_key())
	update(&ctx, buf[:50])
	reset(&ctx)
	update(&ctx, buf[:250])
	finalize(&ctx, got[:])
	testing.expect(t, got == keyed_hash(test_key(), buf[:250]), "reset keyed")

	// Nil guards and zero-length output.
	init(nil)
	init_keyed(nil, test_key())
	init_derive_key(nil, "ctx")
	reset(nil)
	update(nil, buf[:])
	finalize(nil, got[:])
	hash_xof(buf[:10], nil)
	testing.expect(t, size_of(Context) < 2048, "Context under 2 KiB")
}

// ---------------------------------------------------------------------------
// XOF seek and output lengths
// ---------------------------------------------------------------------------

@(test)
test_blake3_xof_seek :: proc(t: ^testing.T) {
	buf: [9000]u8
	for &b, i in buf {
		b = u8(i * 13 + 1)
	}
	long: [4096]u8
	hash_xof(buf[:], long[:])
	rng: u64 = 0xabcdef01
	for _ in 0 ..< 40 {
		seek := xorshift64(&rng) % 2000
		n := int(xorshift64(&rng) % 300)
		got: [300]u8
		hash_xof(buf[:], got[:n], seek)
		testing.expect(t, slice_eq(got[:n], long[int(seek):int(seek) + n]), "one-shot seek")
		ctx: Context
		update(&ctx, buf[:])
		ctx_out: [300]u8
		finalize(&ctx, ctx_out[:n], seek)
		testing.expect(t, slice_eq(ctx_out[:n], got[:n]), "stream seek")
	}
	// Exact block boundaries against the scalar reference.
	for seek in ([4]u64{0, 1, 63, 64}) {
		got: [130]u8
		derive_key_xof(VECTOR_CONTEXT, buf[:777], got[:], seek)
		ref: [130]u8
		ctx_key: [32]u8
		ref_xof(bytes_of(VECTOR_CONTEXT), IV, DERIVE_KEY_CONTEXT, ctx_key[:], 0)
		ref_xof(buf[:777], load_key_words(ctx_key[:]), DERIVE_KEY_MATERIAL, ref[:], seek)
		testing.expect(t, got == ref, "derive seek boundary")
	}
}

// ---------------------------------------------------------------------------
// Every lane backend against the scalar path
// ---------------------------------------------------------------------------

@(test)
test_blake3_hash_many_backends :: proc(t: ^testing.T) {
	buf: [20 * 1024]u8
	for &b, i in buf {
		b = u8(i * 29 + 11)
	}
	key := test_key()
	kw := load_key_words(key[:])
	rng: u64 = 0x55aa_33cc_77ee_1199
	for n in 1 ..= 17 {
		for blocks in ([2]int{1, 16}) {
			for increment in ([2]bool{false, true}) {
				inputs: [20][^]u8
				for i in 0 ..< n {
					inputs[i] = &buf[(i * 1024) % (20 * 1024)]
				}
				flags := u8(xorshift64(&rng) & 0x7f)
				fstart := u8(1)
				fend := u8(2)
				out_scalar: [20 * 32]u8
				out_128: [20 * 32]u8
				hash_many_scalar(inputs[:n], blocks, kw, 42, increment, flags, fstart, fend, out_scalar[:n * 32])
				hash_many_simd128(inputs[:n], blocks, kw, 42, increment, flags, fstart, fend, out_128[:n * 32])
				when ODIN_ARCH == .amd64 {
					if has_avx2() {
						out_avx2: [20 * 32]u8
						hash_many_avx2(inputs[:n], blocks, kw, 42, increment, flags, fstart, fend, out_avx2[:n * 32])
						testing.expect(t, slice_eq(out_avx2[:n * 32], out_scalar[:n * 32]), "avx2 matches scalar")
					}
				}
				if has_128_simd() {
					testing.expect(t, slice_eq(out_128[:n * 32], out_scalar[:n * 32]), "simd128 matches scalar")
				}
			}
		}
	}
}

@(test)
test_blake3_compress_single_block_differential :: proc(t: ^testing.T) {
	rng: u64 = 0x0f1e2d3c4b5a6978
	for _ in 0 ..< 300 {
		cv: [8]u32
		block: [16]u32
		for i in 0 ..< 8 {
			cv[i] = u32(xorshift64(&rng))
		}
		for i in 0 ..< 16 {
			block[i] = u32(xorshift64(&rng))
		}
		counter := xorshift64(&rng)
		flags := u8(xorshift64(&rng) & 0xff)
		block_len := u32(xorshift64(&rng) % 65)
		block_bytes: [64]u8
		for i in 0 ..< 16 {
			endian_put_u32_test(block_bytes[:], i, block[i])
		}
		a := cv
		b := cv
		compress_in_place_scalar(&a, &block, block_len, counter, flags)
		compress_in_place(&b, ([^]u8)(&block_bytes[0]), block_len, counter, flags)
		testing.expect(t, a == b, "compress_in_place lane differential")
		out_a, out_b: [64]u8
		compress_xof_scalar(cv, &block, block_len, counter, flags, &out_a)
		compress_xof(cv, ([^]u8)(&block_bytes[0]), block_len, counter, flags, &out_b)
		testing.expect(t, out_a == out_b, "compress_xof lane differential")
	}
}

@(private)
endian_put_u32_test :: proc(buf: []u8, i: int, w: u32) {
	buf[i * 4 + 0] = u8(w)
	buf[i * 4 + 1] = u8(w >> 8)
	buf[i * 4 + 2] = u8(w >> 16)
	buf[i * 4 + 3] = u8(w >> 24)
}

@(test)
test_blake3_one_shot_vs_stream_range :: proc(t: ^testing.T) {
	buf: [20000]u8
	for &b, i in buf {
		b = u8(i * 37 + 11)
	}
	key := test_key()
	for n := 1025; n <= 20000; n += 37 {
		data := buf[:n]
		// Split at awkward positions to cross chunk and block boundaries.
		cuts := [3]int{0, n / 3 + 7, n - 19}
		// Unkeyed.
		want: [96]u8
		hash_xof(data, want[:], 37)
		ctx: Context
		init(&ctx)
		update(&ctx, data[cuts[0]:cuts[1]])
		update(&ctx, data[cuts[1]:cuts[2]])
		update(&ctx, data[cuts[2]:])
		got: [96]u8
		finalize(&ctx, got[:], 37)
		testing.expect(t, got == want, "unkeyed one-shot vs stream xof")
		d: Digest
		finalize(&ctx, d[:])
		testing.expect(t, d == hash(data), "unkeyed one-shot vs stream digest")
		// Keyed.
		keyed_hash_xof(key, data, want[:], 37)
		kctx: Context
		init_keyed(&kctx, key)
		update(&kctx, data[cuts[0]:cuts[1]])
		update(&kctx, data[cuts[1]:])
		finalize(&kctx, got[:], 37)
		testing.expect(t, got == want, "keyed one-shot vs stream xof")
		// Derive-key.
		derive_key_xof(VECTOR_CONTEXT, data, want[:], 37)
		dctx: Context
		init_derive_key(&dctx, VECTOR_CONTEXT)
		update(&dctx, data[cuts[0]:cuts[2]])
		update(&dctx, data[cuts[2]:])
		finalize(&dctx, got[:], 37)
		testing.expect(t, got == want, "derive one-shot vs stream xof")
	}
}
