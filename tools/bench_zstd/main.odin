package main

import "core:fmt"
import "core:os"
import "core:time"
import "onaz:compress/zstd"

INPUT_BYTES :: 4 * 1024 * 1024
SEGMENT_BYTES :: INPUT_BYTES / 4
ENCODE_ITERS :: 20
DECODE_ITERS :: 20
ZSTD_RUNS :: 7

Tool_Result :: struct {
	enc_cpu_ms: f64,
	enc_mbs:    f64,
	dec_cpu_ms: f64,
	dec_mbs:    f64,
	ratio:      f64,
	peak_mb:    f64,
}

fill_text :: proc(buf: []u8, seed: u32) {
	words := []string{
		"zstandard ", "compression ", "decoder ", "encoder ", "frame ",
		"literals ", "sequence ", "huffman ", "checksum ", "repeat-offset ",
		"pure-odin ", "benchmark ", "throughput ", "entropy ", "window ",
	}
	rng := seed * 2654435761 + 12345
	pos := 0
	for pos < len(buf) {
		rng = rng * 1664525 + 1013904223
		word := words[int(rng >> 16) % len(words)]
		n := min(len(word), len(buf) - pos)
		copy(buf[pos:pos + n], word[:n])
		pos += n
		if pos < len(buf) && (rng & 15) == 0 {
			buf[pos] = u8('0' + int(rng >> 8) % 10)
			pos += 1
		}
	}
}

fill_json :: proc(buf: []u8, seed: u32) {
	lines := []string{
		"{\"id\": 1024, \"name\": \"zstandard\", \"ok\": true, \"tags\": [\"odin\", \"fast\"]},\n",
		"{\"id\": 1025, \"name\": \"decoder\", \"ok\": true, \"tags\": [\"pure\", \"frame\"]},\n",
		"{\"id\": 1026, \"name\": \"encoder\", \"ok\": false, \"tags\": [\"fast\", \"dfast\"]},\n",
		"{\"id\": 1027, \"name\": \"huffman\", \"ok\": true, \"tags\": [\"full\", \"byte\"]},\n",
	}
	pos := 0
	idx := int(seed)
	for pos < len(buf) {
		line := lines[idx % len(lines)]
		n := min(len(line), len(buf) - pos)
		copy(buf[pos:pos + n], line[:n])
		pos += n
		idx += 1
	}
}

fill_code :: proc(buf: []u8, seed: u32) {
	lines := []string{
		"proc encode_block(e: ^Encoder, dst: []u8) -> (int, Error) {\n",
		"\tif e == nil { return 0, .Invalid_Argument }\n",
		"\tfor i in 0..<len(e.seqs) { e.seqs[i].lit_len = 0 }\n",
		"\treturn compress_frame(e, dst, 128 * 1024)\n",
		"}\n",
	}
	pos := 0
	idx := int(seed)
	for pos < len(buf) {
		line := lines[idx % len(lines)]
		n := min(len(line), len(buf) - pos)
		copy(buf[pos:pos + n], line[:n])
		pos += n
		idx += 1
	}
}

fill_binary :: proc(buf: []u8, seed: u32) {
	rng := seed * 747796405 + 2891336453
	for i in 0..<len(buf) {
		rng ~= rng << 13
		rng ~= rng >> 17
		rng ~= rng << 5
		b := u8(rng >> 16)
		if (i / 257) % 3 == 0 {
			b = u8(0x80 + int(rng >> 24) % 128)
		}
		if i % 1000 < 40 {
			b = 0xFF
		}
		if i >= 256 && (i / 4096) % 4 == 3 {
			b = u8(i & 0xff)
		}
		buf[i] = b
	}
}

make_corpus :: proc() -> []u8 {
	buf := make([]u8, INPUT_BYTES, context.allocator)
	fill_text(buf[0:SEGMENT_BYTES], 11)
	fill_json(buf[SEGMENT_BYTES:SEGMENT_BYTES * 2], 22)
	fill_code(buf[SEGMENT_BYTES * 2:SEGMENT_BYTES * 3], 33)
	fill_binary(buf[SEGMENT_BYTES * 3:SEGMENT_BYTES * 4], 44)
	return buf
}

current_peak_rss_kb :: proc() -> int {
	when ODIN_OS == .Linux {
		data, err := os.read_entire_file("/proc/self/status", context.allocator)
		if err != nil || len(data) == 0 {
			return 0
		}
		defer delete(data)
		needle := "VmHWM:"
		for i := 0; i + len(needle) <= len(data); i += 1 {
			match := true
			for j in 0..<len(needle) {
				if data[i + j] != needle[j] {
					match = false
					break
				}
			}
			if !match {
				continue
			}
			k := i + len(needle)
			for k < len(data) && (data[k] == ' ' || data[k] == '\t') {
				k += 1
			}
			v := 0
			for k < len(data) && data[k] >= '0' && data[k] <= '9' {
				v = v * 10 + int(data[k] - '0')
				k += 1
			}
			return v
		}
		return 0
	} else {
		return 0
	}
}

reset_peak_rss :: proc() {
	when ODIN_OS == .Linux {
		_ = os.write_entire_file("/proc/self/clear_refs", []u8{'5', '\n'})
	}
}

bench_onaz_encode :: proc(
	corpus: []u8,
	level: int,
) -> (comp: []u8, cpu_ms, mbs, ratio: f64, peak_kb: int, ok: bool) {
	bound := zstd.compress_bound(len(corpus))
	comp_buf := make([]u8, bound, context.allocator)
	defer delete(comp_buf)
	reset_peak_rss()
	e: zstd.Encoder
	if err := zstd.encoder_init(
		&e,
		zstd.Encoder_Config{level = level, checksum = true},
		context.allocator,
	); err != .None {
		fmt.eprintln("encoder_init failed:", err)
		return nil, 0, 0, 0, 0, false
	}
	defer zstd.encoder_destroy(&e)
	warmup_n, warmup_err := zstd.compress_into(&e, comp_buf, corpus)
	if warmup_err != .None || warmup_n <= 0 {
		fmt.eprintln("onaz encode warmup failed:", warmup_err)
		return nil, 0, 0, 0, 0, false
	}
	cpu0 := self_cpu_seconds()
	sw := time.tick_now()
	written := warmup_n
	for _ in 0..<ENCODE_ITERS {
		n, err := zstd.compress_into(&e, comp_buf, corpus)
		if err != .None {
			fmt.eprintln("onaz encode failed:", err)
			return nil, 0, 0, 0, 0, false
		}
		written = n
	}
	wall := time.duration_seconds(time.tick_diff(sw, time.tick_now()))
	cpu_ms = (self_cpu_seconds() - cpu0) * 1000.0
	mbs = f64(len(corpus)) * f64(ENCODE_ITERS) / wall / 1.0e6
	ratio = f64(written) / f64(len(corpus))
	peak_kb = current_peak_rss_kb()
	out := make([]u8, written, context.allocator)
	copy(out, comp_buf[:written])
	return out, cpu_ms, mbs, ratio, peak_kb, true
}

bench_onaz_decode :: proc(
	corpus_len: int,
	comp: []u8,
) -> (cpu_ms, mbs: f64, peak_kb: int, ok: bool) {
	plain := make([]u8, corpus_len, context.allocator)
	defer delete(plain)
	reset_peak_rss()
	d: zstd.Decoder
	zstd.decoder_init(&d, zstd.Decoder_Config{}, context.allocator)
	defer zstd.decoder_destroy(&d)
	wn, werr := zstd.decompress_into(&d, plain, comp)
	if werr != .None || wn != corpus_len {
		fmt.eprintln("onaz decode warmup failed:", werr)
		return 0, 0, 0, false
	}
	cpu0 := self_cpu_seconds()
	sw := time.tick_now()
	for _ in 0..<DECODE_ITERS {
		n, err := zstd.decompress_into(&d, plain, comp)
		if err != .None || n != corpus_len {
			fmt.eprintln("onaz decode failed:", err)
			return 0, 0, 0, false
		}
	}
	wall := time.duration_seconds(time.tick_diff(sw, time.tick_now()))
	cpu_ms = (self_cpu_seconds() - cpu0) * 1000.0
	mbs = f64(corpus_len) * f64(DECODE_ITERS) / wall / 1.0e6
	peak_kb = current_peak_rss_kb()
	return cpu_ms, mbs, peak_kb, true
}

run_process_to_file :: proc(
	cmd: []string,
	stdout_file: ^os.File,
) -> (state: os.Process_State, ok: bool) {
	p, perr := os.process_start(os.Process_Desc{command = cmd, stdout = stdout_file})
	if perr != nil {
		return state, false
	}
	st, werr := os.process_wait(p)
	if werr != nil || !st.success || st.exit_code != 0 {
		return st, false
	}
	return st, true
}

open_null_output :: proc(fallback_dir: string) -> (^os.File, bool) {
	if f, err := os.open("/dev/null", {.Write}); err == nil {
		return f, true
	}
	path := fmt.aprintf("%s/discard.bin", fallback_dir)
	defer delete(path)
	if f, err := os.create(path); err == nil {
		return f, true
	}
	return nil, false
}

parse_maxrss_kb :: proc(path: string) -> int {
	data, err := os.read_entire_file(path, context.allocator)
	if err != nil {
		return 0
	}
	defer delete(data)
	v := 0
	for b in data {
		if b >= '0' && b <= '9' {
			v = v * 10 + int(b - '0')
		}
	}
	return v
}

measure_zstd_peak_rss :: proc(
	args: []string,
	time_path: string,
	out_file: ^os.File,
) -> int {
	cmd: [dynamic]string
	defer delete(cmd)
	append(&cmd, "/usr/bin/time", "-f", "%M", "-o", time_path)
	append(&cmd, ..args)
	_, ok := run_process_to_file(cmd[:], out_file)
	if !ok {
		return 0
	}
	return parse_maxrss_kb(time_path)
}

bench_zstd_level :: proc(
	input_path, comp_path, time_path, null_dir: string,
	corpus_len: int,
	level: int,
) -> Tool_Result {
	res: Tool_Result
	lvl := fmt.aprintf("-%d", level)
	defer delete(lvl)
	null_file, nok := open_null_output(null_dir)
	if !nok {
		fmt.eprintln("failed to open discard output")
		return res
	}
	defer os.close(null_file)
	enc_wall: [ZSTD_RUNS]f64
	dec_wall: [ZSTD_RUNS]f64
	enc_cpu: [ZSTD_RUNS]f64
	dec_cpu: [ZSTD_RUNS]f64
	for r in 0..<ZSTD_RUNS {
		cmd := []string{
			"/usr/bin/zstd", "-q", "-c", "-T1", lvl, input_path,
		}
		out: ^os.File = null_file
		var_out: ^os.File
		if r == 0 {
			vf, cerr := os.create(comp_path)
			if cerr != nil {
				fmt.eprintln("create compressed failed:", cerr)
				return res
			}
			var_out = vf
			out = vf
		}
		cpu0 := children_cpu_seconds()
		sw := time.tick_now()
		_, ok := run_process_to_file(cmd, out)
		enc_wall[r] = time.duration_seconds(time.tick_diff(sw, time.tick_now()))
		enc_cpu[r] = max(children_cpu_seconds() - cpu0, 0)
		if var_out != nil {
			_ = os.close(var_out)
		}
		if !ok {
			fmt.eprintln("zstd encode failed level", level)
			return res
		}
	}
	fi, serr := os.stat(comp_path, context.allocator)
	if serr != nil {
		fmt.eprintln("stat compressed failed:", serr)
		return res
	}
	defer os.file_info_delete(fi, context.allocator)
	res.ratio = f64(fi.size) / f64(corpus_len)
	enc_rss := measure_zstd_peak_rss(
		[]string{"/usr/bin/zstd", "-q", "-c", "-T1", lvl, input_path},
		time_path,
		null_file,
	)
	for r in 0..<ZSTD_RUNS {
		cmd := []string{
			"/usr/bin/zstd", "-q", "-d", "-c", comp_path,
		}
		cpu0 := children_cpu_seconds()
		sw := time.tick_now()
		_, ok := run_process_to_file(cmd, null_file)
		dec_wall[r] = time.duration_seconds(time.tick_diff(sw, time.tick_now()))
		dec_cpu[r] = max(children_cpu_seconds() - cpu0, 0)
		if !ok {
			fmt.eprintln("zstd decode failed level", level)
			return res
		}
	}
	dec_rss := measure_zstd_peak_rss(
		[]string{"/usr/bin/zstd", "-q", "-d", "-c", comp_path},
		time_path,
		null_file,
	)
	enc_med := median_f64(enc_wall[:])
	dec_med := median_f64(dec_wall[:])
	res.enc_cpu_ms = median_f64(enc_cpu[:]) * 1000.0
	res.dec_cpu_ms = median_f64(dec_cpu[:]) * 1000.0
	res.enc_mbs = f64(corpus_len) / enc_med / 1.0e6
	res.dec_mbs = f64(corpus_len) / dec_med / 1.0e6
	res.peak_mb = f64(max(enc_rss, dec_rss)) / 1024.0
	return res
}

median_f64 :: proc(vals: []f64) -> f64 {
	tmp: [ZSTD_RUNS]f64
	for i in 0..<len(vals) {
		tmp[i] = vals[i]
	}
	for i in 1..<len(vals) {
		v := tmp[i]
		j := i - 1
		for j >= 0 && tmp[j] > v {
			tmp[j + 1] = tmp[j]
			j -= 1
		}
		tmp[j + 1] = v
	}
	return tmp[len(vals) / 2]
}

print_row :: proc(level: int, tool: string, r: Tool_Result) {
	fmt.printfln(
		"%5d  %-8s  %10.2f  %9.1f  %10.2f  %9.1f  %7.4f  %10.1f",
		level,
		tool,
		r.enc_cpu_ms,
		r.enc_mbs,
		r.dec_cpu_ms,
		r.dec_mbs,
		r.ratio,
		r.peak_mb,
	)
}

main :: proc() {
	if len(os.args) > 1 && os.args[1] == "small" {
		bench_small()
		return
	}
	corpus := make_corpus()
	defer delete(corpus)
	dir, derr := os.make_directory_temp("", "onaz-zstd-bench-*", context.allocator)
	if derr != nil {
		fmt.eprintln("temp dir failed:", derr)
		os.exit(1)
	}
	defer {
		_ = os.remove_all(dir)
		delete(dir)
	}
	input_path := fmt.aprintf("%s/corpus.bin", dir)
	defer delete(input_path)
	if werr := os.write_entire_file(input_path, corpus); werr != nil {
		fmt.eprintln("corpus write failed:", werr)
		os.exit(1)
	}
	comp_path := fmt.aprintf("%s/corpus.zst", dir)
	defer delete(comp_path)
	time_path := fmt.aprintf("%s/time.txt", dir)
	defer delete(time_path)

	fmt.printfln(
		"zstd benchmark: %d bytes (text/JSON/source/binary), checksum on, median of %d CLI runs / %d in-memory iterations",
		len(corpus),
		ZSTD_RUNS,
		ENCODE_ITERS,
	)
	fmt.println("Level  Tool       Enc CPU ms  Enc MB/s   Dec CPU ms  Dec MB/s    Ratio  Peak RSS MB")
	fmt.println("-----  --------   ----------  --------   ----------  --------  -------  -----------")
	for level in ([3]int{1, 3, 4}) {
		comp, ecpu, embs, ratio, epeak, eok := bench_onaz_encode(corpus, level)
		if eok {
			dcpu, dmbs, dpeak, dok := bench_onaz_decode(len(corpus), comp)
			if dok {
				print_row(level, "onaz", Tool_Result{
					enc_cpu_ms = ecpu,
					enc_mbs    = embs,
					dec_cpu_ms = dcpu,
					dec_mbs    = dmbs,
					ratio      = ratio,
					peak_mb    = f64(max(epeak, dpeak)) / 1024.0,
				})
			}
		}
		delete(comp)
		cli := bench_zstd_level(input_path, comp_path, time_path, dir, len(corpus), level)
		print_row(level, "zstd-cli", cli)
	}
	bench_small()
}
