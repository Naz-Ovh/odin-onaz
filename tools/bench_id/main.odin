// Pure-CPU throughput benchmark for onaz ID packages (nuuid, ulid, nanoid)
// against Odin's core:encoding/uuid. Each loop indexes a mutable 64-entry
// input pool filled at startup and mixes several output bytes into a sink,
// so no CSPRNG syscall enters the loop and -o:speed cannot fold iterations.
package main

import "core:encoding/uuid"
import "core:fmt"
import "core:time"
import nanoid "onaz:id/nanoid"
import nuuid "onaz:id/nuuid"
import ulid "onaz:id/ulid"

ITERS :: 1_000_000
POOL_ITERS :: 200_000
WARMUP :: 1_000

// Packs three output bytes with a one-cycle add dependency into the sink.
@(private)
sink_pack :: #force_inline proc(a, b, c: u8) -> u64 {
	return u64(a) | (u64(b) << 8) | (u64(c) << 16)
}

@(private)
report_row :: proc(label: string, iters: int, elapsed: time.Duration, sink: u64) {
	secs := time.duration_seconds(elapsed)
	ns_op := (secs * 1.0e9) / f64(iters) if secs > 0 else 0
	mops := 1000.0 / ns_op if ns_op > 0 else 0
	fmt.printfln("%-36s %9.2f %10.1f   sink=%016x", label, ns_op, mops, sink)
}

@(private)
run_bench :: proc(label: string, iters: int, fn: proc(int) -> u64) {
	_ = fn(WARMUP)
	t0 := time.tick_now()
	sink := fn(iters)
	elapsed := time.tick_since(t0)
	report_row(label, iters, elapsed, sink)
}

// Mutable pools prevent constant folding of the benchmark inputs.
pool_raw: [64][16]u8
pool_ent10: [64][10]u8
pool_entropy: [64][128]u8
pool_uuid_text: [64]string
pool_ulid_text: [64]string
pool_nano_text: [64]string
uuid_text_buf: [64][36]u8
ulid_text_buf: [64][26]u8
nano_text_buf: [64][21]u8

@(private)
init_pools :: proc() {
	for i in 0 ..< 64 {
		for k in 0 ..< 16 {
			pool_raw[i][k] = u8(i * 37 + k * 13 + 7)
		}
		for k in 0 ..< 10 {
			pool_ent10[i][k] = u8(i * 29 + k * 17 + 3)
		}
		for k in 0 ..< 128 {
			pool_entropy[i][k] = u8(i * 11 + k * 5 + 1)
		}
		_, ferr := nuuid.format_into(pool_raw[i], uuid_text_buf[i][:])
		assert(ferr == .None)
		u_text, uerr := ulid.encode_into(ulid.Ulid(pool_raw[i]), ulid_text_buf[i][:])
		assert(uerr == .None)
		_, nerr := nanoid.from_entropy_into(nano_text_buf[i][:], pool_entropy[i][:21])
		assert(nerr == .None)
		pool_uuid_text[i] = string(uuid_text_buf[i][:])
		pool_ulid_text[i] = u_text
		pool_nano_text[i] = string(nano_text_buf[i][:])
	}
}

@(private)
bench_nuuid_format :: proc(iters: int) -> u64 {
	buf: [36]u8
	sink: u64
	for i in 0 ..< iters {
		s, err := nuuid.format_into(pool_raw[i & 63], buf[:])
		assert(err == .None)
		sink += sink_pack(s[0], s[17], s[35])
	}
	return sink
}

@(private)
bench_nuuid_format_compact :: proc(iters: int) -> u64 {
	buf: [32]u8
	sink: u64
	for i in 0 ..< iters {
		s, err := nuuid.format_compact_into(pool_raw[i & 63], buf[:])
		assert(err == .None)
		sink += sink_pack(s[0], s[15], s[31])
	}
	return sink
}

@(private)
bench_uuid_format :: proc(iters: int) -> u64 {
	buf: [36]u8
	sink: u64
	for i in 0 ..< iters {
		s := uuid.to_string_buffer(uuid.Identifier(pool_raw[i & 63]), buf[:])
		sink += sink_pack(s[0], s[17], s[35])
	}
	return sink
}

@(private)
bench_nuuid_parse_canonical :: proc(iters: int) -> u64 {
	sink: u64
	for i in 0 ..< iters {
		u, err := nuuid.parse_canonical(pool_uuid_text[i & 63])
		assert(err == .None)
		sink += sink_pack(u[0], u[7], u[15])
	}
	return sink
}

@(private)
bench_nuuid_parse :: proc(iters: int) -> u64 {
	sink: u64
	for i in 0 ..< iters {
		u, err := nuuid.parse(pool_uuid_text[i & 63])
		assert(err == .None)
		sink += sink_pack(u[0], u[7], u[15])
	}
	return sink
}

@(private)
bench_uuid_read :: proc(iters: int) -> u64 {
	sink: u64
	for i in 0 ..< iters {
		u, err := uuid.read(pool_uuid_text[i & 63])
		assert(err == nil)
		sink += sink_pack(u[0], u[7], u[15])
	}
	return sink
}

@(private)
bench_nuuid_v4 :: proc(iters: int) -> u64 {
	sink: u64
	for i in 0 ..< iters {
		u := nuuid.v4_from_bytes(pool_raw[i & 63])
		sink += sink_pack(u[0], u[8], u[15])
	}
	return sink
}

@(private)
bench_nuuid_v7 :: proc(iters: int) -> u64 {
	g: nuuid.V7_Generator
	sink: u64
	for i in 0 ..< iters {
		ms := u64(1_700_000_000_000) + u64(i & 63)
		u, err := nuuid.v7_gen_next(&g, ms, pool_ent10[i & 63])
		assert(err == .None)
		sink += sink_pack(u[0], u[8], u[15])
	}
	return sink
}

@(private)
bench_nuuid_v5 :: proc(iters: int) -> u64 {
	sink: u64
	for i in 0 ..< iters {
		name := pool_raw[i & 63][:]
		u := nuuid.v5(nuuid.NS_DNS, name)
		sink += sink_pack(u[0], u[8], u[15])
	}
	return sink
}

@(private)
bench_ulid_encode :: proc(iters: int) -> u64 {
	buf: [26]u8
	sink: u64
	for i in 0 ..< iters {
		s, err := ulid.encode_into(ulid.Ulid(pool_raw[i & 63]), buf[:])
		assert(err == .None)
		sink += sink_pack(s[0], s[13], s[25])
	}
	return sink
}

@(private)
bench_ulid_parse :: proc(iters: int) -> u64 {
	sink: u64
	for i in 0 ..< iters {
		u, err := ulid.parse(pool_ulid_text[i & 63])
		assert(err == .None)
		sink += sink_pack(u[0], u[7], u[15])
	}
	return sink
}

@(private)
bench_ulid_parse_strict :: proc(iters: int) -> u64 {
	sink: u64
	for i in 0 ..< iters {
		u, err := ulid.parse_strict(pool_ulid_text[i & 63])
		assert(err == .None)
		sink += sink_pack(u[0], u[7], u[15])
	}
	return sink
}

@(private)
bench_ulid_gen_next :: proc(iters: int) -> u64 {
	g: ulid.Generator
	sink: u64
	for i in 0 ..< iters {
		ms := u64(1_700_000_000_000) + u64(i & 63)
		u, err := ulid.gen_next(&g, ms, pool_ent10[i & 63])
		assert(err == .None)
		sink += sink_pack(u[0], u[7], u[15])
	}
	return sink
}

@(private)
bench_nanoid_default :: proc(iters: int) -> u64 {
	dst: [21]u8
	sink: u64
	for i in 0 ..< iters {
		s, err := nanoid.from_entropy_into(dst[:], pool_entropy[i & 63][:21])
		assert(err == .None)
		sink += sink_pack(s[0], s[10], s[20])
	}
	return sink
}

@(private)
bench_nanoid_custom :: proc(iters: int) -> u64 {
	alpha, aerr := nanoid.alphabet_init("0123456789abcdefghijklmnopqrstuvwxyz")
	assert(aerr == .None)
	dst: [36]u8
	sink: u64
	for i in 0 ..< iters {
		s, consumed, err := nanoid.from_entropy_custom_into(dst[:], alpha, pool_entropy[i & 63][:])
		assert(err == .None && consumed > 0)
		sink += sink_pack(s[0], s[18], s[35])
	}
	return sink
}

@(private)
bench_nanoid_valid :: proc(iters: int) -> u64 {
	sink: u64
	for i in 0 ..< iters {
		text := pool_nano_text[i & 63]
		ok := nanoid.is_valid_default(text)
		sink += sink_pack(u8(int(ok)), u8(i), 0)
	}
	return sink
}

@(private)
bench_nuuid_pool_v4 :: proc(iters: int) -> u64 {
	p: nuuid.Rng_Pool
	sink: u64
	for _ in 0 ..< iters {
		u := nuuid.pool_new_v4(&p)
		sink += sink_pack(u[0], u[8], u[15])
	}
	return sink
}

@(private)
bench_nuuid_pool_v7_gen :: proc(iters: int) -> u64 {
	p: nuuid.Rng_Pool
	g: nuuid.V7_Generator
	sink: u64
	for _ in 0 ..< iters {
		u, err := nuuid.pool_v7_gen_new(&p, &g)
		assert(err == .None)
		sink += sink_pack(u[0], u[8], u[15])
	}
	return sink
}

@(private)
bench_ulid_pool_gen :: proc(iters: int) -> u64 {
	p: ulid.Rng_Pool
	g: ulid.Generator
	sink: u64
	for _ in 0 ..< iters {
		u, err := ulid.pool_gen_new(&p, &g)
		assert(err == .None)
		sink += sink_pack(u[0], u[7], u[15])
	}
	return sink
}

@(private)
bench_nanoid_pool_fixed :: proc(iters: int) -> u64 {
	p: nanoid.Rng_Pool
	sink: u64
	for _ in 0 ..< iters {
		u := nanoid.pool_new_fixed(&p)
		sink += sink_pack(u[0], u[10], u[20])
	}
	return sink
}

main :: proc() {
	init_pools()
	fmt.printfln("=== ID CPU Benchmark (%d iters, -o:speed) ===", ITERS)
	fmt.printfln("%-36s %9s %10s", "Benchmark", "ns/op", "Mops/s")
	run_bench("nuuid.format_into", ITERS, bench_nuuid_format)
	run_bench("nuuid.format_compact_into", ITERS, bench_nuuid_format_compact)
	run_bench("core:uuid.to_string_buffer", ITERS, bench_uuid_format)
	run_bench("nuuid.parse_canonical", ITERS, bench_nuuid_parse_canonical)
	run_bench("nuuid.parse", ITERS, bench_nuuid_parse)
	run_bench("core:uuid.read", ITERS, bench_uuid_read)
	run_bench("nuuid.v4_from_bytes", ITERS, bench_nuuid_v4)
	run_bench("nuuid.v7_gen_next", ITERS, bench_nuuid_v7)
	run_bench("nuuid.v5 (SHA-1)", ITERS, bench_nuuid_v5)
	run_bench("ulid.encode_into", ITERS, bench_ulid_encode)
	run_bench("ulid.parse", ITERS, bench_ulid_parse)
	run_bench("ulid.parse_strict", ITERS, bench_ulid_parse_strict)
	run_bench("ulid.gen_next", ITERS, bench_ulid_gen_next)
	run_bench("nanoid.from_entropy_into (21)", ITERS, bench_nanoid_default)
	run_bench("nanoid.from_entropy_custom (36)", ITERS, bench_nanoid_custom)
	run_bench("nanoid.is_valid_default", ITERS, bench_nanoid_valid)
	run_bench("nuuid.pool_new_v4", POOL_ITERS, bench_nuuid_pool_v4)
	run_bench("nuuid.pool_v7_gen_new", POOL_ITERS, bench_nuuid_pool_v7_gen)
	run_bench("ulid.pool_gen_new", POOL_ITERS, bench_ulid_pool_gen)
	run_bench("nanoid.pool_new_fixed", POOL_ITERS, bench_nanoid_pool_fixed)
}
