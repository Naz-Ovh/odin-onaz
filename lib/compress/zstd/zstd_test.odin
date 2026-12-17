package zstd

import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"

make_text :: proc(size: int, seed: u32) -> []u8 {
	data := make([]u8, size, context.allocator)
	words := []string{
		"zstandard ", "decoder ", "pure-odin ", "frame ", "sequence ",
		"literals ", "repeat-offset ", "entropy ", "huffman ", "checksum ",
	}
	rng := seed * 2654435761 + 12345
	pos := 0
	for pos < size {
		rng = rng * 1664525 + 1013904223
		word := words[int(rng >> 16) % len(words)]
		n := min(len(word), size - pos)
		copy(data[pos:pos + n], word[:n])
		pos += n
		if pos < size && (rng & 15) == 0 {
			data[pos] = u8('0' + int(rng >> 8) % 10)
			pos += 1
		}
	}
	return data
}

make_random_bytes :: proc(size: int, seed: u32) -> []u8 {
	data := make([]u8, size, context.allocator)
	rng := seed * 747796405 + 2891336453
	for i in 0..<size {
		rng ~= rng << 13
		rng ~= rng >> 17
		rng ~= rng << 5
		data[i] = u8(rng >> 16)
	}
	return data
}

make_temp_file :: proc(data: []u8) -> (path: string, ok: bool) {
	dir, derr := os.temp_directory(context.allocator)
	if derr != nil {
		return "", false
	}
	defer delete(dir)
	f, cerr := os.create_temp_file(dir, "onaz-zstd-test-*")
	if cerr != nil {
		return "", false
	}
	path = strings.clone(os.name(f), context.allocator)
	sent := 0
	for sent < len(data) {
		n, werr := os.write(f, data[sent:])
		if werr != nil || n <= 0 {
			os.close(f)
			delete(path)
			return "", false
		}
		sent += n
	}
	if os.close(f) != nil {
		delete(path)
		return "", false
	}
	return path, true
}

remove_temp :: proc(path: string) {
	_ = os.remove(path)
}

zstd_compress_cli :: proc(data: []u8, extra_args: []string) -> (out: []u8, ok: bool) {
	path, mok := make_temp_file(data)
	if !mok {
		return nil, false
	}
	defer {
		remove_temp(path)
		delete(path)
	}
	cmd := make([dynamic]string, context.allocator)
	defer delete(cmd)
	append(&cmd, "/usr/bin/zstd", "-q", "-c")
	for arg in extra_args {
		append(&cmd, arg)
	}
	append(&cmd, path)
	state, stdout, stderr, perr := os.process_exec(os.Process_Desc{command = cmd[:]}, context.allocator)
	delete(stderr)
	if perr != nil || state.exit_code != 0 {
		delete(stdout)
		return nil, false
	}
	return stdout, true
}

zstd_compress_dict_cli :: proc(data, dict: []u8, extra_args: []string) -> (out: []u8, ok: bool) {
	data_path, dok := make_temp_file(data)
	if !dok {
		return nil, false
	}
	defer {
		remove_temp(data_path)
		delete(data_path)
	}
	dict_path, k_ok := make_temp_file(dict)
	if !k_ok {
		return nil, false
	}
	defer {
		remove_temp(dict_path)
		delete(dict_path)
	}
	cmd := make([dynamic]string, context.allocator)
	defer delete(cmd)
	append(&cmd, "/usr/bin/zstd", "-q", "-c")
	for arg in extra_args {
		append(&cmd, arg)
	}
	append(&cmd, "-D", dict_path, data_path)
	state, stdout, stderr, perr := os.process_exec(os.Process_Desc{command = cmd[:]}, context.allocator)
	delete(stderr)
	if perr != nil || state.exit_code != 0 {
		delete(stdout)
		return nil, false
	}
	return stdout, true
}

train_dictionary_cli :: proc() -> (dict: []u8, ok: bool) {
	dir, derr := os.make_directory_temp("", "onaz-zstd-dict-*", context.allocator)
	if derr != nil {
		return nil, false
	}
	defer {
		_ = os.remove_all(dir)
		delete(dir)
	}
	dict_path := fmt.aprintf("%s/dict", dir)
	defer delete(dict_path)
	cmd := make([dynamic]string, context.allocator)
	defer delete(cmd)
	append(&cmd, "/usr/bin/zstd", "--train", "-q", "-f", "-o", dict_path)
	paths := make([dynamic]string, context.allocator)
	defer {
		for p in paths {
			delete(p)
		}
		delete(paths)
	}
	for i in 0..<40 {
		p := fmt.aprintf("%s/s%02d.txt", dir, i)
		append(&paths, p)
		sample := make_text(2400, u32(i + 1))
		defer delete(sample)
		if werr := os.write_entire_file(p, sample); werr != nil {
			return nil, false
		}
		append(&cmd, p)
	}
	state, stdout, stderr, perr := os.process_exec(os.Process_Desc{command = cmd[:]}, context.allocator)
	delete(stdout)
	delete(stderr)
	if perr != nil || state.exit_code != 0 {
		return nil, false
	}
	data, rerr := os.read_entire_file(dict_path, context.allocator)
	if rerr != nil {
		return nil, false
	}
	return data, true
}

expect_bytes :: proc(t: ^testing.T, got, want: []u8, label: string) {
	if len(got) != len(want) {
		testing.expectf(t, false, "%s: length %d != %d", label, len(got), len(want))
		return
	}
	same := true
	for i in 0..<len(got) {
		if got[i] != want[i] {
			same = false
			break
		}
	}
	testing.expectf(t, same, "%s: byte mismatch", label)
}

stream_case :: proc(
	t: ^testing.T,
	compressed, expected, dict: []u8,
	in_chunk, out_chunk: int,
	label: string,
) -> bool {
	d: Decoder
	decoder_init(&d, Decoder_Config{max_window_size = 16 * 1024 * 1024}, context.allocator)
	defer decoder_destroy(&d)
	if len(dict) > 0 {
		if err := decoder_set_dict(&d, dict); err != .None {
			testing.expectf(t, false, "%s: set_dict %v", label, err)
			return false
		}
	}
out := make([]u8, len(expected) + out_chunk * 2 + 64, context.allocator)
	defer delete(out)
	in_pos, out_pos := 0, 0
	done := false
	steps := 0
	for steps < 2000000 {
		steps += 1
		src_chunk: []u8
		if in_pos < len(compressed) {
			n := min(in_chunk, len(compressed) - in_pos)
			src_chunk = compressed[in_pos:in_pos + n]
		}
		dst_chunk := out[out_pos:min(out_pos + out_chunk, len(out))]
		read, written, finished, err := decompress_stream(&d, dst_chunk, src_chunk)
		if err != .None {
			testing.expectf(t, false, "%s: stream error %v", label, err)
			return false
		}
		in_pos += read
		out_pos += written
		if finished {
			if in_pos >= len(compressed) {
				done = true
				break
			}
		} else if read == 0 && written == 0 && in_pos >= len(compressed) {
			break
		}
	}
	if !done {
		testing.expectf(t, false, "%s: stream did not finish", label)
		return false
	}
	if out_pos != len(expected) {
		testing.expectf(t, false, "%s: stream length %d != %d", label, out_pos, len(expected))
		return false
	}
	same := true
	for i in 0..<len(expected) {
		if out[i] != expected[i] {
			same = false
			break
		}
	}
	testing.expectf(t, same, "%s: stream mismatch", label)
	return same
}

@(test)
test_cli_levels_and_checksum :: proc(t: ^testing.T) {
	data := make_text(9000, 11)
	defer delete(data)
	levels := []string{"-1", "-3", "-9", "-19"}
	for lvl in levels {
		comp, ok := zstd_compress_cli(data, []string{lvl})
		if !ok {
			testing.expectf(t, false, "zstd %s compression failed", lvl)
			return
		}
		defer delete(comp)
		out, err := decompress(comp, context.allocator)
		if err != .None {
			testing.expectf(t, false, "level %s decompress: %v", lvl, err)
			continue
		}
		defer delete(out)
		expect_bytes(t, out, data, lvl)
		d: Decoder
		decoder_init(&d, allocator = context.allocator)
		defer decoder_destroy(&d)
		into := make([]u8, len(data), context.allocator)
		defer delete(into)
		w, ierr := decompress_into(&d, into, comp)
		testing.expect_value(t, ierr, Error.None)
		testing.expect_value(t, w, len(data))
		expect_bytes(t, into, data, lvl)
	}

	nochk, ok := zstd_compress_cli(data, []string{"--no-check", "-3"})
	if !ok {
		testing.expect(t, false, "no-check compression failed")
		return
	}
	defer delete(nochk)
	out, err := decompress(nochk, context.allocator)
	if err != .None {
		testing.expectf(t, false, "no-check decompress: %v", err)
	} else {
		defer delete(out)
		expect_bytes(t, out, data, "no-check")
	}

	withchk, ok2 := zstd_compress_cli(data, []string{"-3"})
	if !ok2 {
		testing.expect(t, false, "checksum compression failed")
		return
	}
	defer delete(withchk)
	bad := make([]u8, len(withchk), context.allocator)
	defer delete(bad)
	copy(bad, withchk)
	bad[len(bad) - 1] ~= 0x40
	_, cerr := decompress(bad, context.allocator)
	testing.expect_value(t, cerr, Error.Checksum_Mismatch)

	small := make([]u8, 8, context.allocator)
	defer delete(small)
	d2: Decoder
	decoder_init(&d2, allocator = context.allocator)
	defer decoder_destroy(&d2)
	_, serr := decompress_into(&d2, small, withchk)
	testing.expect_value(t, serr, Error.Output_Too_Small)
}

append_u32le :: proc(buf: ^[dynamic]u8, v: u32) {
	append(buf, u8(v))
	append(buf, u8(v >> 8))
	append(buf, u8(v >> 16))
	append(buf, u8(v >> 24))
}

append_u24le :: proc(buf: ^[dynamic]u8, v: u32) {
	append(buf, u8(v))
	append(buf, u8(v >> 8))
	append(buf, u8(v >> 16))
}

@(test)
test_frames_skippable_and_crafted_blocks :: proc(t: ^testing.T) {
	a := make_text(3500, 21)
	b := make_text(4200, 22)
	defer delete(a)
	defer delete(b)
	ca, oka := zstd_compress_cli(a, []string{"-3"})
	if !oka {
		testing.expect(t, false, "compress a")
		return
	}
	defer delete(ca)
	cb, okb := zstd_compress_cli(b, []string{"-3", "--no-check"})
	if !okb {
		testing.expect(t, false, "compress b")
		return
	}
	defer delete(cb)

	payload := []u8{'s','k','i','p','-','m','e','-','1','2','3'}
	multi: [dynamic]u8
	defer delete(multi)
	append(&multi, ..ca)
	append_u32le(&multi, 0x184D2A53)
	append_u32le(&multi, u32(len(payload)))
	append(&multi, ..payload)
	append(&multi, ..cb)

	expected := make([]u8, len(a) + len(b), context.allocator)
	defer delete(expected)
	copy(expected, a)
	copy(expected[len(a):], b)
	out, err := decompress(multi[:], context.allocator)
	if err != .None {
		testing.expectf(t, false, "multi decompress: %v", err)
	} else {
		defer delete(out)
		expect_bytes(t, out, expected, "multi")
	}

	d: Decoder
	decoder_init(&d, allocator = context.allocator)
	defer decoder_destroy(&d)
	buf := make([]u8, len(expected), context.allocator)
	defer delete(buf)
	w, ierr := decompress_into(&d, buf, multi[:])
	testing.expect_value(t, ierr, Error.None)
	testing.expect_value(t, w, len(expected))
	expect_bytes(t, buf, expected, "multi into")

	size, known, ferr := frame_content_size(ca)
	testing.expect_value(t, ferr, Error.None)
	testing.expect(t, known, "frame_content_size known")
	testing.expect_value(t, size, u64(len(a)))
	sk_only: [dynamic]u8
	defer delete(sk_only)
	append_u32le(&sk_only, 0x184D2A57)
	append_u32le(&sk_only, u32(len(payload)))
	append(&sk_only, ..payload)
	_, sk_known, sk_err := frame_content_size(sk_only[:])
	testing.expect_value(t, sk_err, Error.None)
	testing.expect(t, !sk_known, "skippable content size unknown")
	sk_dec: Decoder
	decoder_init(&sk_dec, allocator = context.allocator)
	defer decoder_destroy(&sk_dec)
	sk_out := make([]u8, 8, context.allocator)
	defer delete(sk_out)
	sk_written, sk_derr := decompress_into(&sk_dec, sk_out, sk_only[:])
	testing.expect_value(t, sk_derr, Error.None)
	testing.expect_value(t, sk_written, 0)

	stream_case(t, multi[:], expected, nil, 1, 4096, "multi chunk 1")
	stream_case(t, multi[:], expected, nil, 7, 13, "multi chunk 7 out 13")

	// Raw, RLE, and no-FCS frames made by hand.
	raw_payload := []u8{'a','b','c','d','e'}
	raw_frame: [dynamic]u8
	defer delete(raw_frame)
	append_u32le(&raw_frame, ZSTD_MAGIC)
	append(&raw_frame, 0x20, u8(len(raw_payload)))
	bh := u32(len(raw_payload)) << 3 | 1
	append_u24le(&raw_frame, bh)
	append(&raw_frame, ..raw_payload)
	raw_out, rerr := decompress(raw_frame[:], context.allocator)
	if rerr != .None {
		testing.expectf(t, false, "raw frame: %v", rerr)
	} else {
		defer delete(raw_out)
		expect_bytes(t, raw_out, raw_payload, "raw block")
	}

	rle_frame: [dynamic]u8
	defer delete(rle_frame)
	append_u32le(&rle_frame, ZSTD_MAGIC)
	append(&rle_frame, 0x20, u8(200))
	rbh := u32(200) << 3 | (1 << 1) | 1
	append_u24le(&rle_frame, rbh)
	append(&rle_frame, 'Z')
	rle_out, rerr2 := decompress(rle_frame[:], context.allocator)
	if rerr2 != .None {
		testing.expectf(t, false, "rle frame: %v", rerr2)
	} else {
		defer delete(rle_out)
		testing.expect_value(t, len(rle_out), 200)
		ok := true
		for byte in rle_out {
			if byte != 'Z' {
				ok = false
			}
		}
		testing.expect(t, ok, "rle fill")
	}

	nofcs: [dynamic]u8
	defer delete(nofcs)
	append_u32le(&nofcs, ZSTD_MAGIC)
	append(&nofcs, 0x00, 0x00)
	nbh := u32(len(raw_payload)) << 3 | 1
	append_u24le(&nofcs, nbh)
	append(&nofcs, ..raw_payload)
	nsize, nknown, nerr := frame_content_size(nofcs[:])
	testing.expect_value(t, nerr, Error.None)
	testing.expect(t, !nknown && nsize == 0, "no fcs header")
	nout, nerr2 := decompress(nofcs[:], context.allocator)
	if nerr2 != .None {
		testing.expectf(t, false, "no fcs frame: %v", nerr2)
	} else {
		defer delete(nout)
		expect_bytes(t, nout, raw_payload, "no fcs")
	}

	// Error cases.
	_, e0 := decompress_into(&d, buf, nil)
	testing.expect_value(t, e0, Error.Truncated)
	_, e1 := decompress_into(&d, buf, []u8{1, 2, 3, 4})
	testing.expect_value(t, e1, Error.Bad_Magic)
	_, _, e2 := frame_content_size([]u8{0x28, 0xb5})
	testing.expect_value(t, e2, Error.Truncated)
	bad_reserved := []u8{0x28, 0xb5, 0x2f, 0xfd, 0x08, 0x00, 0x01, 0x00, 0x00}
	_, e3 := decompress_into(&d, buf, bad_reserved)
	testing.expect_value(t, e3, Error.Corrupt_Frame)
	bigwin: [dynamic]u8
	defer delete(bigwin)
	append_u32le(&bigwin, ZSTD_MAGIC)
	append(&bigwin, 0xA0)
	append_u32le(&bigwin, 9 * 1024 * 1024)
	_, e4 := decompress_into(&d, buf, bigwin[:])
	testing.expect_value(t, e4, Error.Window_Too_Large)
}

@(test)
test_streaming_chunks :: proc(t: ^testing.T) {
	data := make_text(7000, 31)
	defer delete(data)
	comp, ok := zstd_compress_cli(data, []string{"-3"})
	if !ok {
		testing.expect(t, false, "stream compression")
		return
	}
	defer delete(comp)
	chunks := []int{1, 7, 64, 4096}
	for chunk in chunks {
		label := fmt.aprintf("chunk %d", chunk)
		defer delete(label)
		_stream_ok := stream_case(t, comp, data, nil, chunk, 4096, label)
		_ = _stream_ok
	}
	stream_case(t, comp, data, nil, 7, 5, "small output chunks")
	stream_case(t, comp, data, nil, 1, 1, "one byte both sides")

	nochk, ok2 := zstd_compress_cli(data, []string{"--no-check", "-3"})
	if !ok2 {
		testing.expect(t, false, "stream no-check compression")
		return
	}
	defer delete(nochk)
	stream_case(t, nochk, data, nil, 7, 64, "stream no-check")

	// Decoder reuse after reset.
	d: Decoder
	decoder_init(&d, allocator = context.allocator)
	defer decoder_destroy(&d)
	out := make([]u8, len(data), context.allocator)
	defer delete(out)
	w1, e1 := decompress_into(&d, out, comp)
	testing.expect_value(t, e1, Error.None)
	testing.expect_value(t, w1, len(data))
	decoder_reset(&d)
	w2, e2 := decompress_into(&d, out, comp)
	testing.expect_value(t, e2, Error.None)
	testing.expect_value(t, w2, len(data))

	zero: Decoder
	defer decoder_destroy(&zero)
	w3, e3 := decompress_into(&zero, out, comp)
	testing.expect_value(t, e3, Error.None)
	testing.expect_value(t, w3, len(data))
}

@(test)
test_dictionary_frames :: proc(t: ^testing.T) {
	dict, dok := train_dictionary_cli()
	if !dok {
		testing.expect(t, false, "dictionary training failed")
		return
	}
	defer delete(dict)
	data_a := make_text(1400, 6)
	data_b := make_text(1400, 7)
	defer delete(data_a)
	defer delete(data_b)
	input := make([]u8, len(data_a) + len(data_b), context.allocator)
	defer delete(input)
	copy(input, data_a)
	copy(input[len(data_a):], data_b)

	comp, ok := zstd_compress_dict_cli(input, dict, []string{"-3"})
	if !ok {
		testing.expect(t, false, "dict compression failed")
		return
	}
	defer delete(comp)
	out, err := decompress_with_dict(comp, dict, context.allocator)
	if err != .None {
		testing.expectf(t, false, "decompress_with_dict: %v", err)
	} else {
		defer delete(out)
		expect_bytes(t, out, input, "formatted dict")
	}
	_, miss_err := decompress(comp, context.allocator)
	testing.expect_value(t, miss_err, Error.Dictionary_Mismatch)

	d: Decoder
	decoder_init(&d, allocator = context.allocator)
	defer decoder_destroy(&d)
	if serr := decoder_set_dict(&d, dict); serr != .None {
		testing.expectf(t, false, "set_dict: %v", serr)
		return
	}
	buf := make([]u8, len(input), context.allocator)
	defer delete(buf)
	w, ierr := decompress_into(&d, buf, comp)
	testing.expect_value(t, ierr, Error.None)
	testing.expect_value(t, w, len(input))
	expect_bytes(t, buf, input, "formatted dict into")
	stream_case(t, comp, input, dict, 7, 64, "formatted dict stream")

	raw_dict := make_text(700, 88)
	defer delete(raw_dict)
	raw_input := make([]u8, 500, context.allocator)
	defer delete(raw_input)
	copy(raw_input, raw_dict[:250])
	raw_tail := make_text(250, 89)
	defer delete(raw_tail)
	copy(raw_input[250:], raw_tail)
	raw_comp, rok := zstd_compress_dict_cli(raw_input, raw_dict, []string{"-3"})
	if !rok {
		testing.expect(t, false, "raw dict compression failed")
		return
	}
	defer delete(raw_comp)
	raw_out, rerr := decompress_with_dict(raw_comp, raw_dict, context.allocator)
	if rerr != .None {
		testing.expectf(t, false, "raw dict decompress: %v", rerr)
	} else {
		defer delete(raw_out)
		expect_bytes(t, raw_out, raw_input, "raw dict")
	}

	testing.expect_value(t, decoder_set_dict(&d, []u8{1, 2, 3}), Error.Invalid_Dictionary)
	bad_dict := make([]u8, 16, context.allocator)
	defer delete(bad_dict)
	bad_dict[0] = 0x37
	bad_dict[1] = 0xa4
	bad_dict[2] = 0x30
	bad_dict[3] = 0xec
	testing.expect_value(t, decoder_set_dict(&d, bad_dict), Error.Invalid_Dictionary)
}

@(test)
test_cli_repetitive_incompressible_and_large :: proc(t: ^testing.T) {
	rep := make([]u8, 300 * 1024, context.allocator)
	defer delete(rep)
	pattern := []u8{'z', 's', 't', 'd', '-', 'r', 'e', 'p', 'e', 'a', 't', '-', 'o', 'k', '!', '\n'}
	for i in 0..<len(rep) {
		rep[i] = pattern[i % len(pattern)]
	}
	comp_rep, ok := zstd_compress_cli(rep, []string{"-3"})
	if !ok {
		testing.expect(t, false, "repetitive compression failed")
		return
	}
	defer delete(comp_rep)
	size, known, ferr := frame_content_size(comp_rep)
	testing.expect_value(t, ferr, Error.None)
	testing.expect(t, known, "large content size known")
	testing.expect_value(t, size, u64(len(rep)))
	rep_out, rerr := decompress(comp_rep, context.allocator)
	if rerr != .None {
		testing.expectf(t, false, "repetitive decompress: %v", rerr)
	} else {
		defer delete(rep_out)
		expect_bytes(t, rep_out, rep, "large repetitive")
	}
	stream_case(t, comp_rep, rep, nil, 7, 4096, "large repetitive stream")
	stream_case(t, comp_rep, rep, nil, 64, 4096, "large repetitive stream 64")

	run := make([]u8, 150000, context.allocator)
	defer delete(run)
	for i in 0..<len(run) {
		run[i] = 'Q'
	}
	comp_run, ok_run := zstd_compress_cli(run, []string{"-1"})
	if !ok_run {
		testing.expect(t, false, "run compression failed")
		return
	}
	defer delete(comp_run)
	run_out, err_run := decompress(comp_run, context.allocator)
	if err_run != .None {
		testing.expectf(t, false, "run decompress: %v", err_run)
	} else {
		defer delete(run_out)
		expect_bytes(t, run_out, run, "rle run")
	}

	rnd := make_random_bytes(60000, 77)
	defer delete(rnd)
	comp_rnd, ok_rnd := zstd_compress_cli(rnd, []string{"-1"})
	if !ok_rnd {
		testing.expect(t, false, "incompressible compression failed")
		return
	}
	defer delete(comp_rnd)
	rnd_out, err_rnd := decompress(comp_rnd, context.allocator)
	if err_rnd != .None {
		testing.expectf(t, false, "incompressible decompress: %v", err_rnd)
	} else {
		defer delete(rnd_out)
		expect_bytes(t, rnd_out, rnd, "incompressible")
	}
	stream_case(t, comp_rnd, rnd, nil, 64, 4096, "incompressible stream")
}

next_rand :: proc(state: ^u32) -> u32 {
	x := state^
	x ~= x << 13
	x ~= x >> 17
	x ~= x << 5
	state^ = x
	return x
}

@(test)
test_fuzz_malformed_inputs :: proc(t: ^testing.T) {
	data := make_text(2500, 44)
	defer delete(data)
	base, ok := zstd_compress_cli(data, []string{"-3"})
	if !ok {
		testing.expect(t, false, "fuzz base compression")
		return
	}
	defer delete(base)
	rng: u32 = 0x9E3779B9
	for iter in 0..<240 {
		if iter < 60 {
			n := int(next_rand(&rng) % 96)
			buf := make([]u8, n, context.allocator)
			for i in 0..<n {
				buf[i] = u8(next_rand(&rng) >> 8)
			}
			out, err := decompress(buf, context.allocator)
			if err == .None && out != nil {
				delete(out, context.allocator)
			}
			delete(buf)
			continue
		}

		mut := make([]u8, len(base), context.allocator)
		copy(mut, base)
		muts := 1 + int(next_rand(&rng) % 4)
		for _ in 0..<muts {
			idx := int(next_rand(&rng) % u32(len(mut)))
			switch next_rand(&rng) % 3 {
			case 0:
				mut[idx] = u8(next_rand(&rng) >> 8)
			case 1:
				mut[idx] ~= u8(1 << (next_rand(&rng) % 8))
			case 2:
				mut[idx] = 0xFF
			}
		}
		trim := int(next_rand(&rng) % u32(len(mut) + 1))
		input := mut[:trim]

		out, err := decompress(input, context.allocator)
		if err == .None && out != nil {
			delete(out, context.allocator)
		}

		d: Decoder
		decoder_init(&d, Decoder_Config{max_window_size = 256 * 1024}, context.allocator)
		into := make([]u8, 2048, context.allocator)
		_, _ = decompress_into(&d, into, input)
		if iter % 5 == 0 {
			stream_out := make([]u8, 1024, context.allocator)
			_, _, _, _ = decompress_stream(&d, stream_out, input)
			delete(stream_out)
		}
		decoder_destroy(&d)
		delete(into)
		delete(mut)
	}
}

find_fuzz_corpus_dir :: proc() -> (string, bool) {
	for cand in ([3]string{"lib/compress/zstd/testdata/fuzz", "compress/zstd/testdata/fuzz", "testdata/fuzz"}) {
		fi, err := os.stat(cand, context.allocator)
		if err == nil {
			ok := fi.type == .Directory
			os.file_info_delete(fi, context.allocator)
			if ok { return cand, true }
		}
	}
	return "", false
}

@(test)
test_fuzz_corpus_regression :: proc(t: ^testing.T) {
	dir, found := find_fuzz_corpus_dir()
	if !found { testing.expect(t, false, "fuzz corpus directory not found"); return }
	infos, derr := os.read_all_directory_by_path(dir, context.allocator)
	if derr != nil { testing.expectf(t, false, "read fuzz dir: %v", derr); return }
	defer os.file_info_slice_delete(infos, context.allocator)
	seen := 0
	d: Decoder
	decoder_init(&d, Decoder_Config{max_window_size = 256 * 1024}, context.allocator)
	defer decoder_destroy(&d)
	small := make([]u8, 4096, context.allocator); defer delete(small)
	sbuf := make([]u8, 1024, context.allocator); defer delete(sbuf)
	for fi in infos {
		if fi.type != .Regular { continue }
		path := fmt.aprintf("%s/%s", dir, fi.name)
		data, rerr := os.read_entire_file(path, context.allocator)
		delete(path)
		if rerr != nil { testing.expectf(t, false, "read seed %s: %v", fi.name, rerr); continue }
		seen += 1
		_, _, _ = frame_content_size(data)
		if out, oerr := decompress(data, context.allocator); oerr == .None && out != nil { delete(out, context.allocator) }
		decoder_reset(&d)
		_, _ = decompress_into(&d, small, data)
		decoder_reset(&d)
		in_pos := 0
		for _ in 0..<20000 {
			src: []u8
			if in_pos < len(data) {
				src = data[in_pos:in_pos + min(7, len(data) - in_pos)]
			}
			rd, wr, finished, serr := decompress_stream(&d, sbuf, src)
			if serr != .None { break }
			in_pos += rd
			if finished || (rd == 0 && wr == 0 && in_pos >= len(data)) { break }
		}
		delete(data)
	}
	testing.expectf(t, seen >= 15 && seen <= 30, "unexpected fuzz corpus count %d", seen)
}
