// Benchmark for onaz:crypto/blake3 and core:crypto/sha2.
// Default: table for sizes up to 16 MiB, one-shot and 64 KiB streamed.
// --ops N --size S [--mode oneshot|stream] [--impl blake3|sha256] runs
// exactly N operations for exact instruction counts via a step counter.
package main

import "core:crypto/sha2"
import "core:fmt"
import "core:os"
import "core:strconv"
import "core:time"
import blake3 "onaz:crypto/blake3"

SIZES := [?]int{0, 64, 1024, 8 * 1024, 64 * 1024, 1 << 20, 16 << 20}
STREAM_PIECE :: 64 * 1024

sink: u64

@(private)
fill_data :: proc(buf: []u8) {
	x: u64 = 0x9e3779b97f4a7c15
	for &b in buf {
		x ~= x << 13
		x ~= x >> 7
		x ~= x << 17
		b = u8(x >> 24)
	}
}

@(private)
hash_blake3_oneshot :: proc(data: []u8) -> u64 {
	d := blake3.hash(data)
	return u64(d[0]) | (u64(d[7]) << 8) | (u64(d[19]) << 16) | (u64(d[31]) << 24)
}

@(private)
hash_blake3_stream_ctx :: proc(ctx: ^blake3.Context, data: []u8) -> u64 {
	blake3.init(ctx)
	for off := 0; off < len(data); off += STREAM_PIECE {
		end := min(off + STREAM_PIECE, len(data))
			blake3.update(ctx, data[off:end])
	}
	d: blake3.Digest
	blake3.finalize(ctx, d[:])
	return u64(d[0]) | (u64(d[7]) << 8) | (u64(d[19]) << 16) | (u64(d[31]) << 24)
}

@(private)
hash_sha256_oneshot :: proc(data: []u8) -> u64 {
	ctx: sha2.Context_256
	sha2.init_256(&ctx)
	sha2.update(&ctx, data)
	d: [32]u8
	sha2.final(&ctx, d[:])
	return u64(d[0]) | (u64(d[7]) << 8) | (u64(d[19]) << 16) | (u64(d[31]) << 24)
}

@(private)
hash_sha256_stream_ctx :: proc(ctx: ^sha2.Context_256, data: []u8) -> u64 {
	sha2.init_256(ctx)
	for off := 0; off < len(data); off += STREAM_PIECE {
		end := min(off + STREAM_PIECE, len(data))
		sha2.update(ctx, data[off:end])
	}
	d: [32]u8
	sha2.final(ctx, d[:])
	return u64(d[0]) | (u64(d[7]) << 8) | (u64(d[19]) << 16) | (u64(d[31]) << 24)
}

@(private)
run_ops :: proc(impl, mode: string, data: []u8, ops: int) -> u64 {
	s: u64
	switch impl {
	case "blake3":
		if mode == "oneshot" {
			for _ in 0 ..< ops {
				s += hash_blake3_oneshot(data)
			}
		} else {
			ctx: blake3.Context
			for _ in 0 ..< ops {
				s += hash_blake3_stream_ctx(&ctx, data)
			}
		}
	case "sha256":
		if mode == "oneshot" {
			for _ in 0 ..< ops {
				s += hash_sha256_oneshot(data)
			}
		} else {
			ctx: sha2.Context_256
			for _ in 0 ..< ops {
				s += hash_sha256_stream_ctx(&ctx, data)
			}
		}
	}
	return s
}

@(private)
bench_row :: proc(impl, mode: string, data: []u8) {
	t_one0 := time.tick_now()
	sink = run_ops(impl, mode, data, 1)
	ns_one := max(time.duration_nanoseconds(time.tick_since(t_one0)), 1)
	// Target a short measurement window; small inputs use more operations.
	target_ns :: 120_000_000
	ops := max(int(target_ns / ns_one), 1)
	ops = min(ops, 20_000_000)
	sink = run_ops(impl, mode, data, ops)
	t0 := time.tick_now()
	s := run_ops(impl, mode, data, ops)
	elapsed := time.tick_since(t0)
	ns := time.duration_nanoseconds(elapsed)
	ns_op := f64(ns) / f64(ops)
	gbps := f64(len(data)) / ns_op if ns_op > 0 else 0
	sink ~= s
	fmt.printfln("%-6s %-7s %9d %11.2f %9.3f", impl, mode, len(data), ns_op, gbps)
}

main :: proc() {
	size := -1
	mode := ""
	impl := ""
	ops := -1
	for i := 1; i < len(os.args); i += 1 {
		switch os.args[i] {
		case "--size":
			i += 1
			size, _ = strconv.parse_int(os.args[i])
		case "--mode":
			i += 1
			mode = os.args[i]
		case "--impl":
			i += 1
			impl = os.args[i]
		case "--ops":
			i += 1
			ops, _ = strconv.parse_int(os.args[i])
		}
	}
	if ops >= 0 {
		if size < 0 {
			size = 1024
		}
		if mode == "" {
			mode = "oneshot"
		}
		if impl == "" {
			impl = "blake3"
		}
		buf := make([]u8, max(size, 1))
		defer delete(buf)
		fill_data(buf)
		fmt.println(run_ops(impl, mode, buf[:size], ops))
		return
	}
	max_size := 16 << 20
	if size > max_size {
		max_size = size
	}
	buf := make([]u8, max_size)
	defer delete(buf)
	fill_data(buf)
	// Warm up code and caches on a small buffer before the measured rows.
	sink = run_ops("blake3", "oneshot", buf[:1024], 10)
	sink = run_ops("sha256", "oneshot", buf[:1024], 10)
	if size >= 0 {
		modes := [2]string{"oneshot", "stream"}
		impls := [2]string{"blake3", "sha256"}
		for im in impls {
			if impl != "" && im != impl {
				continue
			}
			for md in modes {
				if mode != "" && mode != md {
					continue
				}
				bench_row(im, md, buf[:size])
			}
		}
		return
	}
	for n in SIZES {
		for im in ([2]string{"blake3", "sha256"}) {
			if impl != "" && impl != im {
				continue
			}
			for md in ([2]string{"oneshot", "stream"}) {
				if mode != "" && mode != md {
					continue
				}
				bench_row(im, md, buf[:n])
			}
		}
	}
	_ = sink
}
