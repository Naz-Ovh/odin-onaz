package main

import "core:fmt"
import "core:mem"
import "core:mem/virtual"
import "core:time"
import "onaz:compress/zstd"

SMALL_SIZES :: [6]int{256, 1024, 4096, 16384, 65536, 1024 * 1024}
SMALL_SAMPLES :: 5
SMALL_SAMPLE_SECONDS :: 0.004

// Small_Mode is how a row calls the encoder.
Small_Mode :: enum {
	One_Shot_Heap,
	One_Shot_Arena,
	Reused_Encoder,
}

// fill_records writes JSON records with varying numbers, like a web answer.
fill_records :: proc(buf: []u8, seed: u32) {
	rng := seed * 2654435761 + 1
	line: [128]u8
	pos := 0
	for i := 0; pos < len(buf); i += 1 {
		rng = rng * 1664525 + 1013904223
		text := fmt.bprintf(
			line[:],
			"{{\"id\":%d,\"name\":\"item%02d\",\"qty\":%d,\"ok\":%v}},",
			1000 + i, (rng >> 8) % 100, (rng >> 16) % 10, rng & (1 << 24) != 0,
		)
		pos += copy(buf[pos:], text)
	}
}

small_clock :: proc(start: time.Tick) -> f64 {
	when ODIN_OS == .Linux {
		return self_cpu_seconds()
	} else {
		return time.duration_seconds(time.tick_since(start))
	}
}

// small_call compresses src once and returns the compressed length, or 0 on failure.
small_call :: proc(mode: Small_Mode, e: ^zstd.Encoder, arena: ^virtual.Arena, dst, src: []u8, level: int) -> int {
	switch mode {
	case .One_Shot_Heap:
		out, err := zstd.compress(src, level, false, context.allocator)
		if err != .None {
			return 0
		}
		defer delete(out)
		return len(out)
	case .One_Shot_Arena:
		out, err := zstd.compress(src, level, false, virtual.arena_allocator(arena))
		defer virtual.arena_free_all(arena)
		return len(out) if err == .None else 0
	case .Reused_Encoder:
		n, err := zstd.compress_into(e, dst, src)
		return n if err == .None else 0
	}
	return 0
}

// small_time returns the median nanoseconds of one call.
small_time :: proc(mode: Small_Mode, e: ^zstd.Encoder, arena: ^virtual.Arena, dst, src: []u8, level: int) -> f64 {
	start := time.tick_now()
	calls := 1
	for {
		t0 := small_clock(start)
		for _ in 0..<calls {
			_ = small_call(mode, e, arena, dst, src, level)
		}
		if small_clock(start) - t0 >= SMALL_SAMPLE_SECONDS {
			break
		}
		calls *= 2
	}
	samples: [SMALL_SAMPLES]f64
	for &s in samples {
		t0 := small_clock(start)
		for _ in 0..<calls {
			_ = small_call(mode, e, arena, dst, src, level)
		}
		s = (small_clock(start) - t0) / f64(calls) * 1.0e9
	}
	for i in 1..<len(samples) {
		for j := i; j > 0 && samples[j] < samples[j - 1]; j -= 1 {
			samples[j], samples[j - 1] = samples[j - 1], samples[j]
		}
	}
	return samples[len(samples) / 2]
}

// small_peak returns the most bytes one one-shot call holds, output included.
small_peak :: proc(src: []u8, level: int) -> int {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	alloc := mem.tracking_allocator(&track)
	out, err := zstd.compress(src, level, false, alloc)
	if err == .None {
		delete(out, alloc)
	}
	return int(track.peak_memory_allocated)
}

// Small_Row holds what one size and level measured.
Small_Row :: struct {
	ns:    [Small_Mode]f64,
	bytes: int,
}

// small_pass times the given modes for every size and level.
small_pass :: proc(rows: []Small_Row, modes: bit_set[Small_Mode], arena: ^virtual.Arena) {
	row := 0
	for size in SMALL_SIZES {
		src := make([]u8, size)
		defer delete(src)
		fill_records(src, u32(size))
		dst := make([]u8, zstd.compress_bound(size))
		defer delete(dst)
		for level in zstd.MIN_LEVEL..=zstd.MAX_LEVEL {
			e: zstd.Encoder
			if zstd.encoder_init(&e, zstd.Encoder_Config{level = level}) != .None {
				fmt.eprintln("encoder_init failed")
				return
			}
			defer zstd.encoder_destroy(&e)
			for mode in Small_Mode {
				if mode in modes {
					rows[row].ns[mode] = small_time(mode, &e, arena, dst, src, level)
				}
			}
			rows[row].bytes = small_call(.Reused_Encoder, &e, arena, dst, src, level)
			row += 1
		}
	}
}

bench_small :: proc() {
	arena: virtual.Arena
	if virtual.arena_init_growing(&arena) != .None {
		fmt.eprintln("arena init failed")
		return
	}
	defer virtual.arena_destroy(&arena)
	rows: [len(SMALL_SIZES) * zstd.MAX_LEVEL]Small_Row
	// The reused Encoder goes first: one-shot calls change the heap its tables are placed in.
	small_pass(rows[:], {.Reused_Encoder}, &arena)
	small_pass(rows[:], {.One_Shot_Heap, .One_Shot_Arena}, &arena)

	fmt.println("\nSmall inputs: JSON records, no checksum, ns per call")
	fmt.println("  Size  Level   one-shot heap  one-shot arena  reused Encoder    Bytes  one-shot peak bytes")
	sizes := SMALL_SIZES
	for r, i in rows {
		size := sizes[i / zstd.MAX_LEVEL]
		level := i % zstd.MAX_LEVEL + zstd.MIN_LEVEL
		src := make([]u8, size)
		defer delete(src)
		fill_records(src, u32(size))
		fmt.printfln(
			"%6d  %5d  %14.0f  %14.0f  %14.0f  %7d  %19d",
			size, level, r.ns[.One_Shot_Heap], r.ns[.One_Shot_Arena], r.ns[.Reused_Encoder],
			r.bytes, small_peak(src, level),
		)
	}
}
