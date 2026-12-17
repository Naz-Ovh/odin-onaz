package zstd

import "core:mem"
import "core:os"
import "core:testing"

zstd_decompress_cli :: proc(data: []u8) -> (out: []u8, ok: bool) {
	path, mok := make_temp_file(data)
	if !mok {
		return nil, false
	}
	defer {
		remove_temp(path)
		delete(path)
	}
	args: [dynamic]string
	defer delete(args)
	append(&args, "/usr/bin/zstd", "-q", "-d", "-c", path)
	state, stdout, stderr, perr := os.process_exec(
		os.Process_Desc{command = args[:]},
		context.allocator,
	)
	delete(stderr)
	if perr != nil || state.exit_code != 0 {
		delete(stdout)
		return nil, false
	}
	return stdout, true
}

make_json_input :: proc(size: int) -> []u8 {
	lines := []string{
		"{\"id\": 1024, \"name\": \"zstandard\", \"ok\": true, \"tags\": [\"odin\", \"fast\"]},",
		"{\"id\": 1025, \"name\": \"decoder\", \"ok\": true, \"tags\": [\"pure\", \"frame\"]},",
		"{\"id\": 1026, \"name\": \"encoder\", \"ok\": false, \"tags\": [\"fast\", \"dfast\"]},",
	}
	data := make([]u8, size, context.allocator)
	pos := 0
	idx := 0
	for pos < size {
		line := lines[idx % len(lines)]
		n := min(len(line), size - pos)
		copy(data[pos:pos + n], line[:n])
		pos += n
		idx += 1
	}
	return data
}

make_code_input :: proc(size: int) -> []u8 {
	lines := []string{
		"proc encode_block(e: ^Encoder, dst: []u8) -> (int, Error) {\n",
		"\tif e == nil { return 0, .Invalid_Argument }\n",
		"\tfor i in 0..<len(e.seqs) { e.seqs[i].lit_len = 0 }\n",
		"\treturn compress_frame(e, dst, 128 * 1024)\n",
		"}\n",
	}
	data := make([]u8, size, context.allocator)
	pos := 0
	idx := 0
	for pos < size {
		line := lines[idx % len(lines)]
		n := min(len(line), size - pos)
		copy(data[pos:pos + n], line[:n])
		pos += n
		idx += 1
	}
	return data
}

make_binary_input :: proc(size: int) -> []u8 {
	data := make([]u8, size, context.allocator)
	rng: u32 = 0x1234ABCD
	for i in 0..<size {
		if (i / 257) % 3 == 0 {
			data[i] = u8(0x80 + int(rng >> 24) % 128)
		} else {
			rng ~= rng << 13
			rng ~= rng >> 17
			rng ~= rng << 5
			data[i] = u8(rng >> 16)
		}
		if i % 1000 < 40 {
			data[i] = 0xFF
		}
	}
	return data
}

make_large_input :: proc(size: int) -> []u8 {
	data := make([]u8, size, context.allocator)
	pos := 0
	seed: u32 = 5
	for pos < size {
		chunk := min(19000, size - pos)
		rng := make_text(chunk, seed)
		copy(data[pos:pos + chunk], rng)
		delete(rng)
		pos += chunk
		seed += 1
	}
	return data
}

make_printable_input :: proc(size: int, seed: u32) -> []u8 {
	data := make([]u8, size, context.allocator)
	rng := seed * 2654435761 + 7
	for i in 0..<size {
		rng ~= rng << 13
		rng ~= rng >> 17
		rng ~= rng << 5
		data[i] = u8(32 + int(rng >> 24) % 95)
	}
	return data
}

Encoder_Input_Case :: struct {
	name:  string,
	data:  []u8,
	owned: bool,
}

check_encoder_case :: proc(t: ^testing.T, c: Encoder_Input_Case, checksum: bool) {
	for level in 1..=4 {
		comp, cerr := compress(c.data, level, checksum, context.allocator)
		if cerr != .None {
			testing.expectf(t, false, "%s level %d compress: %v", c.name, level, cerr)
			continue
		}
		defer delete(comp)
		out, derr := decompress(comp, context.allocator)
		if derr != .None {
			testing.expectf(t, false, "%s level %d odin decode: %v", c.name, level, derr)
			continue
		}
		defer delete(out)
		expect_bytes(t, out, c.data, c.name)
		cli_out, ok := zstd_decompress_cli(comp)
		if !ok {
			testing.expectf(t, false, "%s level %d zstd cli decode failed", c.name, level)
			continue
		}
		defer delete(cli_out)
		expect_bytes(t, cli_out, c.data, c.name)
	}
}

@(test)
test_encoder_inputs_and_checksum :: proc(t: ^testing.T) {
	empty := make([]u8, 0, context.allocator)
	one := []u8{'x'}
	rle := make([]u8, 300, context.allocator)
	defer delete(rle)
	for i in 0..<len(rle) {
		rle[i] = 'Q'
	}
	text := make_text(9000, 11)
	defer delete(text)
	json := make_json_input(7000)
	defer delete(json)
	code := make_code_input(8000)
	defer delete(code)
	binary := make_binary_input(12000)
	defer delete(binary)
	incomp := make_random_bytes(60000, 77)
	defer delete(incomp)
	large := make_large_input(560 * 1024)
	defer delete(large)
	ascii := make_printable_input(20000, 41)
	defer delete(ascii)

	cases := []Encoder_Input_Case{
		{name = "empty", data = empty},
		{name = "one", data = one},
		{name = "rle", data = rle},
		{name = "text", data = text},
		{name = "json", data = json},
		{name = "code", data = code},
		{name = "binary", data = binary},
		{name = "incompressible", data = incomp},
		{name = "large", data = large},
		{name = "ascii", data = ascii},
	}
	for c in cases {
		check_encoder_case(t, c, false)
	}
	check_encoder_case(t, cases[3], true)
	check_encoder_case(t, cases[8], true)
	check_encoder_case(t, cases[9], true)
}

@(test)
test_encoder_streaming_and_errors :: proc(t: ^testing.T) {
	data := make_large_input(300 * 1024)
	defer delete(data)
	chunks := []int{1, 7, 64, 4096}
	for level in 1..=4 {
		chunk := chunks[(level - 1) % len(chunks)]
		e: Encoder
		if ierr := encoder_init(
			&e,
			Encoder_Config{level = level, checksum = true},
			context.allocator,
		); ierr != .None {
			testing.expectf(t, false, "init level %d: %v", level, ierr)
			continue
		}
		defer encoder_destroy(&e)
		out := make([]u8, compress_bound(len(data)) + 128, context.allocator)
		defer delete(out)
		written, berr := compress_stream_begin(&e, out, u64(len(data)), true)
		if berr != .None {
			testing.expectf(t, false, "begin level %d: %v", level, berr)
			continue
		}
		total := written
		read := 0
		for read < len(data) {
			n := min(chunk, len(data) - read)
			rd, wr, werr := compress_stream_write(
				&e,
				out[total:],
				data[read:read + n],
			)
			if werr != .None {
				testing.expectf(t, false, "write level %d: %v", level, werr)
				break
			}
			read += rd
			total += wr
			if rd == 0 && wr == 0 {
				testing.expect(t, false, "stream made no progress")
				break
			}
		}
		ew, eerr := compress_stream_end(&e, out[total:])
		if eerr != .None {
			testing.expectf(t, false, "end level %d: %v", level, eerr)
			continue
		}
		total += ew
		out2, derr := decompress(out[:total], context.allocator)
		if derr != .None {
			testing.expectf(t, false, "stream decode level %d: %v", level, derr)
			continue
		}
		defer delete(out2)
		expect_bytes(t, out2, data, "stream odin")
		cli_out, ok := zstd_decompress_cli(out[:total])
		if !ok {
			testing.expectf(t, false, "stream cli level %d failed", level)
			continue
		}
		defer delete(cli_out)
		expect_bytes(t, cli_out, data, "stream cli")
	}
}

@(test)
test_encoder_streaming_nofcs_and_errors :: proc(t: ^testing.T) {
	small_data := make_text(5000, 4)
	defer delete(small_data)
	e: Encoder
	if ierr := encoder_init(&e, Encoder_Config{level = 0, checksum = false}, context.allocator); ierr != .None {
		testing.expectf(t, false, "stream init: %v", ierr)
		return
	}
	defer encoder_destroy(&e)
	tiny := make([]u8, 2, context.allocator)
	defer delete(tiny)
	_, berr := compress_stream_begin(&e, tiny)
	testing.expect_value(t, berr, Error.Output_Too_Small)
	dst := make([]u8, compress_bound(len(small_data)) + 64, context.allocator)
	defer delete(dst)
	w, berr2 := compress_stream_begin(&e, dst)
	testing.expect_value(t, berr2, Error.None)
	total := w
	for chunk_start := 0; chunk_start < len(small_data); chunk_start += 700 {
		end := min(chunk_start + 700, len(small_data))
		rd, wr, werr := compress_stream_write(&e, dst[total:], small_data[chunk_start:end])
		testing.expect_value(t, werr, Error.None)
		total += wr
		testing.expect_value(t, rd, end - chunk_start)
	}
	w2, eerr := compress_stream_end(&e, dst[total:])
	testing.expect_value(t, eerr, Error.None)
	total += w2
	out, derr := decompress(dst[:total], context.allocator)
	if derr != .None {
		testing.expectf(t, false, "nostream decode: %v", derr)
	} else {
		defer delete(out)
		expect_bytes(t, out, small_data, "stream no fcs")
	}

	// Buffer-too-small on one-shot low tier and end retry behaviour.
	comp, cerr := compress(small_data, 3, true, context.allocator)
	if cerr != .None {
		testing.expectf(t, false, "small compress: %v", cerr)
		return
	}
	defer delete(comp)
	short := make([]u8, 8, context.allocator)
	defer delete(short)
	_, oerr := compress_into(&e, short, small_data)
	testing.expect_value(t, oerr, Error.Output_Too_Small)
	_, ierr := compress_stream_end(&e, dst)
	testing.expect_value(t, ierr, Error.Invalid_Argument)
	testing.expect_value(t, compress_bound(-1), 0)
	testing.expect_value(t, compress_bound(max(int)), 0)
	testing.expect(t, compress_bound(0) > 0, "bound zero")
}
@(test)
test_encoder_window_overlap_and_partial_writes :: proc(t: ^testing.T) {
	data := make_large_input(1200 * 1024)
	defer delete(data)
	levels := [3]int{1, 3, 4}
	for level in levels {
		comp, cerr := compress(data, level, true, context.allocator)
		if cerr != .None {
			testing.expectf(t, false, "window level %d compress: %v", level, cerr)
			continue
		}
		defer delete(comp)
		out, derr := decompress(comp, context.allocator)
		if derr != .None {
			testing.expectf(t, false, "window level %d decode: %v", level, derr)
			continue
		}
		defer delete(out)
		expect_bytes(t, out, data, "window odin")
		if level == 3 {
			cli_out, ok := zstd_decompress_cli(comp)
			if !ok {
				testing.expect(t, false, "window cli decode failed")
			} else {
				defer delete(cli_out)
				expect_bytes(t, cli_out, data, "window cli")
			}
		}
	}
	// Window compaction during streaming.
	e: Encoder
	if ierr := encoder_init(&e, Encoder_Config{level = 3}, context.allocator); ierr != .None {
		testing.expectf(t, false, "window stream init: %v", ierr)
		return
	}
	defer encoder_destroy(&e)
	dst := make([]u8, compress_bound(len(data)) + 128, context.allocator)
	defer delete(dst)
	w, berr := compress_stream_begin(&e, dst, u64(len(data)), true)
	testing.expect_value(t, berr, Error.None)
	total := w
	for pos := 0; pos < len(data); pos += 4096 {
		end := min(pos + 4096, len(data))
		rd, wr, werr := compress_stream_write(&e, dst[total:], data[pos:end])
		testing.expect_value(t, werr, Error.None)
		testing.expect_value(t, rd, end - pos)
		total += wr
	}
	ew, eerr := compress_stream_end(&e, dst[total:])
	testing.expect_value(t, eerr, Error.None)
	total += ew
	out, derr := decompress(dst[:total], context.allocator)
	if derr != .None {
		testing.expectf(t, false, "window stream decode: %v", derr)
	} else {
		defer delete(out)
		expect_bytes(t, out, data, "window stream")
	}

	// Partial destination: a blocked pending block reports Output_Too_Small,
	// then drains on retry with an empty source slice.
	partial_data := make_text(128 * 1024, 99)
	defer delete(partial_data)
	pout := make([]u8, compress_bound(len(partial_data)) + 64, context.allocator)
	defer delete(pout)
	pw, pberr := compress_stream_begin(&e, pout, u64(len(partial_data)), true)
	testing.expect_value(t, pberr, Error.None)
	ptotal := pw
	rd, wr, werr := compress_stream_write(
		&e,
		pout[ptotal:ptotal + 10],
		partial_data,
	)
	testing.expect_value(t, werr, Error.Output_Too_Small)
	testing.expect_value(t, rd, len(partial_data))
	ptotal += wr
	_, wr2, werr2 := compress_stream_write(&e, pout[ptotal:], nil)
	testing.expect_value(t, werr2, Error.None)
	ptotal += wr2
	endw, eerr2 := compress_stream_end(&e, pout[ptotal:])
	testing.expect_value(t, eerr2, Error.None)
	ptotal += endw
	pout_dec, pderr := decompress(pout[:ptotal], context.allocator)
	if pderr != .None {
		testing.expectf(t, false, "partial stream decode: %v", pderr)
	} else {
		defer delete(pout_dec)
		expect_bytes(t, pout_dec, partial_data, "partial stream")
	}
}

@(test)
test_encoder_zero_alloc_reuse :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	alloc := mem.tracking_allocator(&track)

	e: Encoder
	if ierr := encoder_init(&e, Encoder_Config{level = 3, checksum = true}, alloc); ierr != .None {
		testing.expectf(t, false, "init: %v", ierr)
		return
	}
	defer encoder_destroy(&e)
	data := make_text(20000, 8)
	defer delete(data)
	dst := make([]u8, compress_bound(len(data)) + 64, context.allocator)
	defer delete(dst)

	alloc_count := track.total_allocation_count
	w1, e1 := compress_into(&e, dst, data)
	testing.expect_value(t, e1, Error.None)
	testing.expect(t, w1 > 0, "compress_into wrote")
	testing.expect_value(t, track.total_allocation_count, alloc_count)

	// Streaming reuse must not allocate either.
	stream_count := track.total_allocation_count
	written, berr := compress_stream_begin(
		&e,
		dst,
		u64(len(data)),
		true,
	)
	testing.expect_value(t, berr, Error.None)
	total := written
	for pos := 0; pos < len(data); pos += 333 {
		end := min(pos + 333, len(data))
		rd, wr, werr := compress_stream_write(&e, dst[total:], data[pos:end])
		testing.expect_value(t, werr, Error.None)
		testing.expect_value(t, rd, end - pos)
		total += wr
	}
	ew, eerr := compress_stream_end(&e, dst[total:])
	testing.expect_value(t, eerr, Error.None)
	total += ew
	testing.expect_value(t, track.total_allocation_count, stream_count)
	testing.expect(t, total > 0, "stream wrote")

	// High-tier compress uses the low tier but owns its allocation.
	out, cerr := compress(data, 1, false, context.allocator)
	if cerr != .None {
		testing.expectf(t, false, "high tier: %v", cerr)
	} else {
		defer delete(out)
		plain, derr := decompress(out, context.allocator)
		if derr != .None {
			testing.expectf(t, false, "high tier decode: %v", derr)
		} else {
			defer delete(plain)
			expect_bytes(t, plain, data, "high tier")
		}
	}
}

@(test)
test_encoder_zero_init_and_config :: proc(t: ^testing.T) {
	data := make_text(4000, 3)
	defer delete(data)
	dst := make([]u8, compress_bound(len(data)) + 64, context.allocator)
	defer delete(dst)

	zero: Encoder
	written, zerr := compress_into(&zero, dst, data)
	defer encoder_destroy(&zero)
	testing.expect_value(t, zerr, Error.None)
	plain, derr := decompress(dst[:written], context.allocator)
	if derr != .None {
		testing.expectf(t, false, "zero-init decode: %v", derr)
	} else {
		defer delete(plain)
		expect_bytes(t, plain, data, "zero-init")
	}

	c0, e0 := compress(data, 0, false, context.allocator)
	if e0 != .None {
		testing.expectf(t, false, "level 0 compress: %v", e0)
		return
	}
	defer delete(c0)
	c3, e3 := compress(data, 3, false, context.allocator)
	if e3 != .None {
		testing.expectf(t, false, "level 3 compress: %v", e3)
		return
	}
	defer delete(c3)
	expect_bytes(t, c0, c3, "level 0 equals default")

	c4, e4 := compress(data, 4, false, context.allocator)
	if e4 != .None {
		testing.expectf(t, false, "level 4 compress: %v", e4)
		return
	}
	defer delete(c4)
	c5, e5 := compress(data, 5, false, context.allocator)
	if e5 != .None {
		testing.expectf(t, false, "level 5 compress: %v", e5)
		return
	}
	defer delete(c5)
	expect_bytes(t, c5, c4, "level 5 clamps to 4")

	// window_log below 17 clamps to 128 KiB so 128 KiB blocks stay valid.
	wide := make_large_input(150 * 1024)
	defer delete(wide)
	wide_dst := make([]u8, compress_bound(len(wide)) + 64, context.allocator)
	defer delete(wide_dst)
	e: Encoder
	if ierr := encoder_init(&e, Encoder_Config{window_log = 10, checksum = true}, context.allocator); ierr != .None {
		testing.expectf(t, false, "window_log init: %v", ierr)
		return
	}
	defer encoder_destroy(&e)
	ww, werr := compress_into(&e, wide_dst, wide)
	testing.expect_value(t, werr, Error.None)
	wout, wderr := decompress(wide_dst[:ww], context.allocator)
	if wderr != .None {
		testing.expectf(t, false, "window_log decode: %v", wderr)
	} else {
		defer delete(wout)
		expect_bytes(t, wout, wide, "window_log clamp")
	}
	cli_out, ok := zstd_decompress_cli(wide_dst[:ww])
	if !ok {
		testing.expect(t, false, "window_log cli decode failed")
	} else {
		defer delete(cli_out)
		expect_bytes(t, cli_out, wide, "window_log cli")
	}
}

make_full_alphabet_input :: proc(size: int, seed: u32) -> []u8 {
	data := make([]u8, size, context.allocator)
	hot := [8]u8{0xFF, 0xFE, 0x80, 0x90, 0xA0, 0xB0, 0xC0, 0xD0}
	rng := seed * 2654435761 + 17
	for i in 0..<size {
		if i < 256 {
			data[i] = u8(i)
			continue
		}
		rng = rng * 1664525 + 1013904223
		pick := (rng >> 24) & 0xff
		if pick < 40 {
			data[i] = u8(rng >> 8)
		} else {
			data[i] = hot[(rng >> 16) & 7]
		}
	}
	return data
}

@(test)
test_encoder_full_alphabet_huffman :: proc(t: ^testing.T) {
	sizes := [2]int{6000, 300 * 1024}
	for size in sizes {
		data := make_full_alphabet_input(size, u32(size))
		defer delete(data)
		for level in 1..=4 {
			comp, cerr := compress(data, level, true, context.allocator)
			if cerr != .None {
				testing.expectf(t, false, "full alphabet level %d compress: %v", level, cerr)
				continue
			}
			if len(comp) >= len(data) {
				testing.expectf(
					t,
					false,
					"full alphabet level %d did not compress: %d >= %d",
					level,
					len(comp),
					len(data),
				)
			}
			out, derr := decompress(comp, context.allocator)
			if derr != .None {
				testing.expectf(t, false, "full alphabet level %d odin decode: %v", level, derr)
				delete(comp)
				continue
			}
			expect_bytes(t, out, data, "full alphabet odin")
			delete(out)
			cli_out, ok := zstd_decompress_cli(comp)
			delete(comp)
			if !ok {
				testing.expectf(t, false, "full alphabet level %d zstd cli decode failed", level)
				continue
			}
			expect_bytes(t, cli_out, data, "full alphabet cli")
			delete(cli_out)
		}
	}
}

@(test)
test_encoder_repeat_huffman_tree :: proc(t: ^testing.T) {
	src := make_full_alphabet_input(4096, 77)
	defer delete(src)
	e: Encoder
	if ierr := encoder_init(&e, Encoder_Config{level = 3}, context.allocator); ierr != .None {
		testing.expectf(t, false, "repeat tree init: %v", ierr)
		return
	}
	defer encoder_destroy(&e)
	dst1 := make([]u8, 8192, context.allocator)
	defer delete(dst1)
	dst2 := make([]u8, 8192, context.allocator)
	defer delete(dst2)
	copy(e.literals[:len(src)], src)
	e.literals_len = len(src)
	n1, ok1 := encode_literals(&e, dst1)
	if !ok1 || n1 <= 0 {
		testing.expect(t, false, "first literal encoding failed")
		return
	}
	if (dst1[0] & 3) != 2 {
		testing.expectf(t, false, "first literal type %d, want new Huffman tree", dst1[0] & 3)
	}
	// Same histogram in a different order must reuse the previous Huffman tree.
	// Rotate the source by one position to keep the exact histogram.
	first := src[0]
	copy(e.literals[:len(src) - 1], src[1:])
	e.literals[len(src) - 1] = first
	e.literals_len = len(src)
	n2, ok2 := encode_literals(&e, dst2)
	if !ok2 || n2 <= 0 {
		testing.expect(t, false, "second literal encoding failed")
		return
	}
	if (dst2[0] & 3) != 3 {
		testing.expectf(t, false, "second literal type %d, want treeless reuse", dst2[0] & 3)
	}
	if n2 >= n1 {
		testing.expectf(t, false, "repeat tree size %d not smaller than %d", n2, n1)
	}
}
