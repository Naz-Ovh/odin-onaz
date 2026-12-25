package blake3

// BLAKE3 cryptographic hash in pure Odin. The Context is streaming and has a
// valid zero value: a zero-initialised Context starts an empty message, so
// init is optional and resets only an existing Context. finalize does not
// consume the Context, so more input may follow. No allocation, no threads.

import "base:intrinsics"
import "core:encoding/endian"

// DIGEST_SIZE is the default BLAKE3 digest length in bytes.
DIGEST_SIZE :: 32

// BLOCK_SIZE is the compression block length in bytes.
BLOCK_SIZE :: 64

// CHUNK_SIZE is the chunk length in bytes (16 blocks).
CHUNK_SIZE :: 1024

// BLOCKS_PER_CHUNK is the number of 64-byte blocks in a chunk.
@(private)
BLOCKS_PER_CHUNK :: CHUNK_SIZE / BLOCK_SIZE

// MAX_DEGREE is the widest parallel lane count (AVX2).
@(private)
MAX_DEGREE :: 8

// MAX_DEGREE_OR_2 is at least two, so scalar subtrees yield two CVs.
@(private)
MAX_DEGREE_OR_2 :: 8

// KEY_SIZE is the keyed-hash key length in bytes.
KEY_SIZE :: 32

// MAX_DEPTH is the maximum subtree stack depth for 2^64 bytes.
MAX_DEPTH :: 54

// Digest is a 32-byte BLAKE3 digest.
Digest :: [DIGEST_SIZE]u8

// Key is a 32-byte keyed-hash key.
Key :: [KEY_SIZE]u8

// Chunk_State is the current chunk being absorbed.
@(private)
Chunk_State :: struct {
	cv:                [8]u32,
	counter:           u64,
	buf:               [BLOCK_SIZE]u8,
	buf_len:           u8,
	blocks_compressed: u8,
	flags:             u8,
}

// Context is the streaming BLAKE3 state. Its zero value is a valid empty
// unkeyed message.
Context :: struct {
	key:          [8]u32,
	chunk:        Chunk_State,
	cv_stack_len: u8,
	cv_stack:     [MAX_DEPTH + 1][32]u8,
}

// Output is a deferred compression node (a chunk or parent waiting to be
// finalized as chaining value or root output).
@(private)
Output :: struct {
	input_cv:  [8]u32,
	block:     [BLOCK_SIZE]u8,
	counter:   u64,
	block_len: u8,
	flags:     u8,
}

// ensure_init initialises a zero-value Context as an empty unkeyed message.
@(private)
ensure_init :: #force_inline proc "contextless" (ctx: ^Context) {
	if ctx.key == ([8]u32{}) && ctx.chunk.flags == 0 {
		ctx.key = IV
		ctx.chunk.cv = IV
	}
}

// chunk_reset clears the current chunk for chunk_counter.
@(private)
chunk_reset :: proc "contextless" (chunk: ^Chunk_State, key: [8]u32, counter: u64) {
	chunk.cv = key
	chunk.counter = counter
	chunk.buf_len = 0
	chunk.blocks_compressed = 0
}

// chunk_len returns the number of bytes currently absorbed in chunk.
@(private, require_results)
chunk_len :: #force_inline proc "contextless" (chunk: ^Chunk_State) -> int {
	return int(chunk.blocks_compressed) * BLOCK_SIZE + int(chunk.buf_len)
}

// chunk_start_flag returns CHUNK_START for the first block of a chunk.
@(private, require_results)
chunk_start_flag :: #force_inline proc "contextless" (chunk: ^Chunk_State) -> u8 {
	return CHUNK_START if chunk.blocks_compressed == 0 else 0
}

// chunk_update absorbs data into the current chunk, keeping the last block
// buffered so CHUNK_END lands on the final block.
@(private)
chunk_update :: proc "contextless" (chunk: ^Chunk_State, data: []u8) {
	d := data
	cv := chunk.cv
	blocks := chunk.blocks_compressed
	flags := chunk.flags
	counter := chunk.counter
	if chunk.buf_len > 0 {
		take := min(BLOCK_SIZE - int(chunk.buf_len), len(d))
		copy(chunk.buf[chunk.buf_len:int(chunk.buf_len) + take], d[:take])
		chunk.buf_len += u8(take)
		d = d[take:]
		if len(d) == 0 {
			chunk.cv = cv
			return
		}
		f := flags | (CHUNK_START if blocks == 0 else 0)
		compress_in_place(&cv, ([^]u8)(rawptr(&chunk.buf[0])), BLOCK_SIZE, counter, f)
		blocks += 1
		chunk.buf_len = 0
	}
	for len(d) > BLOCK_SIZE {
		f := flags | (CHUNK_START if blocks == 0 else 0)
		compress_in_place(&cv, ([^]u8)(raw_data(d)), BLOCK_SIZE, counter, f)
		blocks += 1
		d = d[BLOCK_SIZE:]
	}
	if len(d) > 0 {
		copy(chunk.buf[:len(d)], d)
		chunk.buf_len = u8(len(d))
	}
	chunk.cv = cv
	chunk.blocks_compressed = blocks
}

// chunk_output creates the deferred output for the current chunk.
@(private, require_results)
chunk_output :: proc "contextless" (chunk: ^Chunk_State) -> Output {
	block_bytes: [BLOCK_SIZE]u8
	if chunk.buf_len == BLOCK_SIZE {
		block_bytes = chunk.buf
	} else {
		copy(block_bytes[:int(chunk.buf_len)], chunk.buf[:int(chunk.buf_len)])
	}
	return Output{
		input_cv  = chunk.cv,
		block     = block_bytes,
		counter   = chunk.counter,
		block_len = chunk.buf_len,
		flags     = chunk.flags | chunk_start_flag(chunk) | CHUNK_END,
	}
}

// parent_output creates the deferred output for a parent block.
@(private, require_results)
parent_output :: proc "contextless" (block_bytes: []u8, key: [8]u32, flags: u8) -> Output {
	out: Output
	out.input_cv = key
	copy(out.block[:], block_bytes[:BLOCK_SIZE])
	out.counter = 0
	out.block_len = BLOCK_SIZE
	out.flags = flags | PARENT
	return out
}

// output_chaining_value writes the node's 32-byte chaining value to dst.
@(private)
output_chaining_value :: proc "contextless" (out: ^Output, dst: []u8) {
	cv := out.input_cv
	compress_in_place(&cv, ([^]u8)(rawptr(&out.block[0])), u32(out.block_len), out.counter, out.flags)
	store_cv(dst, cv)
}

// output_root_bytes writes out_len bytes of root output starting at seek.
@(private)
output_root_bytes :: proc "contextless" (out: ^Output, seek: u64, dst: []u8) {
	if len(dst) == 0 {
		return
	}
	block_counter := seek / 64
	offset := int(seek % 64)
	pos := 0
	wide: [64]u8
	if offset != 0 {
		compress_xof(out.input_cv, ([^]u8)(rawptr(&out.block[0])), u32(out.block_len), block_counter, out.flags | ROOT, &wide)
		n := min(64 - offset, len(dst))
		copy(dst[:n], wide[offset:offset + n])
		pos = n
		block_counter += 1
	}
	for pos + 64 <= len(dst) {
		compress_xof(out.input_cv, ([^]u8)(rawptr(&out.block[0])), u32(out.block_len), block_counter, out.flags | ROOT, &wide)
		copy(dst[pos:pos + 64], wide[:])
		pos += 64
		block_counter += 1
	}
	if pos < len(dst) {
		compress_xof(out.input_cv, ([^]u8)(rawptr(&out.block[0])), u32(out.block_len), block_counter, out.flags | ROOT, &wide)
		copy(dst[pos:], wide[:len(dst) - pos])
	}
}

// hash_chunk_output hashes a whole message chunk (0..CHUNK_SIZE bytes) into
// a deferred output without touching a Context.
@(private, require_results)
hash_chunk_output :: proc "contextless" (data: []u8, key: [8]u32, counter: u64, flags: u8) -> Output {
	cv := key
	d := data
	blocks: u8 = 0
	for len(d) > BLOCK_SIZE {
		f := flags | (CHUNK_START if blocks == 0 else 0)
		compress_in_place(&cv, ([^]u8)(raw_data(d)), BLOCK_SIZE, counter, f)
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

// hash_root_xof writes root output for a one-shot message without Context.
@(private)
hash_root_xof :: #force_inline proc "contextless" (data: []u8, key: [8]u32, flags: u8, dst: []u8, seek: u64) {
	if len(data) <= CHUNK_SIZE {
		if seek == 0 && len(dst) <= 64 {
			// Root fast path: chain the chunk blocks directly without Output.
			cv := key
			d := data
			blocks := 0
			for len(d) > BLOCK_SIZE {
				f := flags | (CHUNK_START if blocks == 0 else 0)
				compress_in_place(&cv, ([^]u8)(raw_data(d)), BLOCK_SIZE, 0, f)
				blocks += 1
				d = d[BLOCK_SIZE:]
			}
			block: [BLOCK_SIZE]u8
			copy(block[:len(d)], d)
			f := flags | (CHUNK_START if blocks == 0 else 0) | CHUNK_END | ROOT
			wide: [64]u8
			compress_xof(cv, ([^]u8)(&block[0]), u32(len(d)), 0, f, &wide)
			copy(dst, wide[:len(dst)])
			return
		}
		o := hash_chunk_output(data, key, 0, flags)
		output_root_bytes(&o, seek, dst)
		return
	}
	cv_pair: [64]u8
	compress_subtree_to_parent_node(data, key, 0, flags, &cv_pair)
	o := parent_output(cv_pair[:], key, flags)
	output_root_bytes(&o, seek, dst)
}

// load_key_words loads key words (little-endian) from bytes.
@(private, require_results)
load_key_words :: proc "contextless" (key: []u8) -> [8]u32 #no_bounds_check {
	// Bounds: key is a 32-byte key slice; offsets 0..28 stay inside it.
	out: [8]u32
	for i in 0 ..< 8 {
		out[i] = endian.unchecked_get_u32le(key[i * 4:])
	}
	return out
}

// init_mode sets ctx to an empty message for key words and base flags.
@(private)
init_mode :: proc "contextless" (ctx: ^Context, key_words: [8]u32, flags: u8) {
	ctx.key = key_words
	ctx.chunk = Chunk_State{cv = key_words, flags = flags}
	ctx.cv_stack_len = 0
}

// init clears ctx to an empty unkeyed message (a zero value is valid).
init :: proc "contextless" (ctx: ^Context) {
	if ctx == nil {
		return
	}
	init_mode(ctx, IV, 0)
}

// init_keyed initializes ctx for keyed hashing with key.
init_keyed :: proc "contextless" (ctx: ^Context, key: Key) {
	if ctx == nil {
		return
	}
	key_copy := key
	kw := load_key_words(key_copy[:])
	init_mode(ctx, kw, KEYED_HASH)
}

// init_derive_key initializes ctx for key derivation from context_string.
init_derive_key :: proc "contextless" (ctx: ^Context, context_string: string) {
	if ctx == nil {
		return
	}
	context_key := derive_context_key(context_string)
	kw := load_key_words(context_key[:])
	init_mode(ctx, kw, DERIVE_KEY_MATERIAL)
}

// reset returns ctx to an empty message with the same key and mode.
reset :: proc "contextless" (ctx: ^Context) {
	if ctx == nil {
		return
	}
	ensure_init(ctx)
	chunk_reset(&ctx.chunk, ctx.key, 0)
	ctx.cv_stack_len = 0
}

// round_down_power_of_two returns the largest power of two <= x.
@(private, require_results)
round_down_power_of_two :: #force_inline proc "contextless" (x: int) -> int {
	return 1 << (intrinsics.count_leading_zeros(uint(x)) ~ (size_of(uint) * 8 - 1))
}

// left_subtree_len chooses the left subtree length for input_len > CHUNK.
@(private, require_results)
left_subtree_len :: #force_inline proc "contextless" (input_len: int) -> int {
	full_chunks := (input_len - 1) / CHUNK_SIZE
	return round_down_power_of_two(full_chunks) * CHUNK_SIZE
}

// merge_cv_stack lazily merges stack entries above popcount(total_chunks).
@(private)
merge_cv_stack :: proc "contextless" (ctx: ^Context, total_chunks: u64) {
	post := int(intrinsics.count_ones(total_chunks))
	for int(ctx.cv_stack_len) > post {
		top := int(ctx.cv_stack_len) - 2
		parent_block: [BLOCK_SIZE]u8
		copy(parent_block[:32], ctx.cv_stack[top][:])
		copy(parent_block[32:], ctx.cv_stack[top + 1][:])
		out := parent_output(parent_block[:], ctx.key, ctx.chunk.flags)
		output_chaining_value(&out, ctx.cv_stack[top][:])
		ctx.cv_stack_len -= 1
	}
}

// push_cv pushes one chaining value after lazy merging.
@(private)
push_cv :: proc "contextless" (ctx: ^Context, cv: []u8, chunk_counter: u64) {
	merge_cv_stack(ctx, chunk_counter)
	i := int(ctx.cv_stack_len)
	copy(ctx.cv_stack[i][:], cv[:32])
	ctx.cv_stack_len += 1
}

// compress_parents_parallel compresses child CV pairs with SIMD hash_many.
@(private, require_results)
compress_parents_parallel :: proc "contextless" (children: []u8, key: [8]u32, flags: u8, out: []u8) -> int {
	n_children := len(children) / 32
	n_parents := n_children / 2
	inputs: [8][^]u8
	for i in 0 ..< n_parents {
		inputs[i] = raw_data(children[i * 64:])
	}
	hash_many(inputs[:n_parents], 1, key, 0, false, flags | PARENT, 0, 0, out[:n_parents * 32])
	if n_children > 2 * n_parents {
		src := n_parents * 64
		copy(out[n_parents * 32:n_parents * 32 + 32], children[src:src + 32])
		return n_parents + 1
	}
	return n_parents
}

// compress_subtree_wide returns up to simd_degree chaining values for input.
@(private, require_results)
compress_subtree_wide :: proc "contextless" (input: []u8, key: [8]u32, chunk_counter: u64, flags: u8, out: []u8) -> int {
	// Degree handling recurses with a fixed subtree width; out must hold at
	// least 2 CVs (64 bytes) and at most MAX_DEGREE CVs.
	if len(input) <= simd_degree() * CHUNK_SIZE {
		return compress_chunks_parallel(input, key, chunk_counter, flags, out)
	}
	left_len := left_subtree_len(len(input))
	right := input[left_len:]
	right_counter := chunk_counter + u64(left_len / CHUNK_SIZE)
	cv_array: [2 * MAX_DEGREE_OR_2 * 32]u8
	degree := simd_degree()
	if left_len > CHUNK_SIZE && degree == 1 {
		degree = 2
	}
	left_n := compress_subtree_wide(input[:left_len], key, chunk_counter, flags, cv_array[:degree * 32])
	right_n := compress_subtree_wide(right, key, right_counter, flags, cv_array[degree * 32:2 * degree * 32])
	if left_n == 1 {
		copy(out[:64], cv_array[:64])
		return 2
	}
	return compress_parents_parallel(cv_array[:(left_n + right_n) * 32], key, flags, out)
}

// compress_subtree_to_parent_node hashes input (> CHUNK) into two child CVs.
@(private)
compress_subtree_to_parent_node :: proc "contextless" (input: []u8, key: [8]u32, chunk_counter: u64, flags: u8, out: ^[64]u8) {
	cv_array: [MAX_DEGREE_OR_2 * 32]u8
	num_cvs := compress_subtree_wide(input, key, chunk_counter, flags, cv_array[:])
	for num_cvs > 2 {
		out_tmp: [MAX_DEGREE_OR_2 * 32]u8
		num_cvs = compress_parents_parallel(cv_array[:num_cvs * 32], key, flags, out_tmp[:])
		copy(cv_array[:num_cvs * 32], out_tmp[:num_cvs * 32])
	}
	copy(out[:64], cv_array[:64])
}

// compress_chunks_parallel hashes up to simd_degree chunks in parallel.
@(private, require_results)
compress_chunks_parallel :: proc "contextless" (input: []u8, key: [8]u32, chunk_counter: u64, flags: u8, out: []u8) -> int {
	inputs: [MAX_DEGREE][^]u8
	pos := 0
	n := 0
	for len(input) - pos >= CHUNK_SIZE {
		inputs[n] = raw_data(input[pos:])
		pos += CHUNK_SIZE
		n += 1
	}
	if n > 0 {
		hash_many(inputs[:n], BLOCKS_PER_CHUNK, key, chunk_counter, true, flags, CHUNK_START, CHUNK_END, out[:n * 32])
	}
	if len(input) > pos {
		o := hash_chunk_output(input[pos:], key, chunk_counter + u64(n), flags)
		output_chaining_value(&o, out[n * 32:n * 32 + 32])
		return n + 1
	}
	return n
}

// update absorbs data into ctx. Chunks may split the message anywhere.
update :: proc "contextless" (ctx: ^Context, data: []u8) {
	if ctx == nil || len(data) == 0 {
		return
	}
	ensure_init(ctx)
	input := data
	if chunk_len(&ctx.chunk) > 0 {
		take := min(CHUNK_SIZE - chunk_len(&ctx.chunk), len(input))
		chunk_update(&ctx.chunk, input[:take])
		input = input[take:]
		if len(input) == 0 {
			return
		}
		o := chunk_output(&ctx.chunk)
		cv: [32]u8
		output_chaining_value(&o, cv[:])
		push_cv(ctx, cv[:], ctx.chunk.counter)
		chunk_reset(&ctx.chunk, ctx.key, ctx.chunk.counter + 1)
	}
	for len(input) > CHUNK_SIZE {
		subtree_len := round_down_power_of_two(len(input))
		count_so_far := ctx.chunk.counter * CHUNK_SIZE
		for (u64(subtree_len - 1) & count_so_far) != 0 {
			subtree_len /= 2
		}
		subtree_chunks := subtree_len / CHUNK_SIZE
		if subtree_len <= CHUNK_SIZE {
			o := hash_chunk_output(input[:subtree_len], ctx.key, ctx.chunk.counter, ctx.chunk.flags)
			cv: [32]u8
			output_chaining_value(&o, cv[:])
			push_cv(ctx, cv[:], ctx.chunk.counter)
		} else {
			cv_pair: [64]u8
			compress_subtree_to_parent_node(input[:subtree_len], ctx.key, ctx.chunk.counter, ctx.chunk.flags, &cv_pair)
			push_cv(ctx, cv_pair[:32], ctx.chunk.counter)
			push_cv(ctx, cv_pair[32:], ctx.chunk.counter + u64(subtree_chunks / 2))
		}
		ctx.chunk.counter += u64(subtree_chunks)
		input = input[subtree_len:]
	}
	if len(input) > 0 {
		chunk_update(&ctx.chunk, input)
		merge_cv_stack(ctx, ctx.chunk.counter)
	}
}

// finalize writes len(dst) bytes of XOF output starting at byte seek. It
// does not consume ctx, so more input may follow.
finalize :: proc "contextless" (ctx: ^Context, dst: []u8, seek: u64 = 0) {
	if ctx == nil || len(dst) == 0 {
		return
	}
	ensure_init(ctx)
	if ctx.cv_stack_len == 0 {
		if seek == 0 && len(dst) <= 64 {
			// Single-chunk root fast path: skip Output construction.
			flags := ctx.chunk.flags | CHUNK_END | ROOT
			if ctx.chunk.blocks_compressed == 0 {
				flags |= CHUNK_START
			}
			wide: [64]u8
			if ctx.chunk.buf_len == BLOCK_SIZE {
				compress_xof(ctx.chunk.cv, ([^]u8)(rawptr(&ctx.chunk.buf[0])), BLOCK_SIZE, 0, flags, &wide)
			} else {
				block: [BLOCK_SIZE]u8
				buf_n := int(ctx.chunk.buf_len)
				copy(block[:buf_n], ctx.chunk.buf[:buf_n])
				compress_xof(ctx.chunk.cv, ([^]u8)(&block[0]), u32(ctx.chunk.buf_len), 0, flags, &wide)
			}
			copy(dst, wide[:len(dst)])
			return
		}
		o := chunk_output(&ctx.chunk)
		output_root_bytes(&o, seek, dst)
		return
	}
	o: Output
	cvs_remaining: int
	if chunk_len(&ctx.chunk) > 0 {
		cvs_remaining = int(ctx.cv_stack_len)
		o = chunk_output(&ctx.chunk)
	} else {
		cvs_remaining = int(ctx.cv_stack_len) - 2
		parent_block: [BLOCK_SIZE]u8
		copy(parent_block[:32], ctx.cv_stack[cvs_remaining][:])
		copy(parent_block[32:], ctx.cv_stack[cvs_remaining + 1][:])
		o = parent_output(parent_block[:], ctx.key, ctx.chunk.flags)
	}
	for cvs_remaining > 0 {
		cvs_remaining -= 1
		parent_block: [BLOCK_SIZE]u8
		copy(parent_block[:32], ctx.cv_stack[cvs_remaining][:32])
		output_chaining_value(&o, parent_block[32:])
		o = parent_output(parent_block[:], ctx.key, ctx.chunk.flags)
	}
	output_root_bytes(&o, seek, dst)
}
